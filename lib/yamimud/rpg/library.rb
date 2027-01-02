# frozen_string_literal: true

module YamiMUD
  module RPG
    # The engine service behind the statistics: definitions (rebuilt when
    # content packs or builders' records change), each entity's StatBlock,
    # transactional changes with events, the modifier expiry queue and the
    # client protocol updates. `engine.rpg`; content packs reach it as
    # `api.rpg`.
    #
    # Dormant unless a content pack declares statistics: then no entity is
    # given statistics, saved ones are kept untouched, and nothing runs.
    class Library
      include ResourceService
      include SkillService

      HOOK_DEPTH = 8

      attr_reader :defs, :lineage, :stats, :engine
      # Called before an entity's statistics are read when the entity is
      # marked @gear_pending (equipment bonuses not yet derived after boot).
      attr_accessor :before_read

      def settle(entity)
        @before_read&.call(entity) if entity.instance_variable_get(:@gear_pending)
      end

      def initialize(engine)
        @engine = engine
        @pack_ops = {}   # pack => [[kind, verb, id, attrs], ...]
        @pack_hooks = {} # pack => {progression: [...], starting: [...], migrate: [...]}
        @defs = Registry.empty
        @enabled = false
        @expiry = World::MinHeap.new
        @changed_players = {}.compare_by_identity
        @sent = {}.compare_by_identity # session => last Char.Stats payload
        @depth = 0
        @lineage = SecureRandom.hex(8)
        @stats = Hash.new(0)
        @proto_cache = {}
        @proto_res_cache = {}
        @threshold_heap = World::MinHeap.new
        @regenerating = {}.compare_by_identity # connected players whose resources are moving
        @regen_queue = []
        @changed_vitals = {}.compare_by_identity
        @sent_vitals = {}.compare_by_identity
        @stat_linked = false
        @move_costs = []
        @vitals_ids = []
      end

      def world = @engine.world
      def api = @engine.api
      def config(key, default = nil) = @engine.config["rpg.#{key}"].then { |v| v.nil? ? default : v }
      # Decided when the definitions are built (every read asks).
      def enabled? = @enabled

      # Only content packs switch the library on (builders' records refine
      # what a pack enabled; on their own they do nothing).
      def pack_enabled? = @pack_ops.any? { |_, ops| !ops.empty? }
      # Wall-clock seconds (saved values are compared across restarts).
      # CLOCK_REALTIME avoids allocating a Time per read. Tests may set a
      # clock (a callable) to control time.
      def now = @clock ? @clock.call : Process.clock_gettime(Process::CLOCK_REALTIME)
      attr_writer :clock

      # -- definitions -------------------------------------------------------------

      def pack_loaded(pack, ops, hooks)
        @pack_ops[pack] = ops
        @pack_hooks[pack] = hooks
      end

      def pack_unloaded(pack)
        @pack_ops.delete(pack)
        @pack_hooks.delete(pack)
      end

      # Content packs in game.content_packs order, then the rest by name.
      def ordered_packs(names = @pack_ops.keys)
        order = Array(@engine.config["game.content_packs"]).map(&:to_s)
        names.sort_by { |n| [order.index(n) || order.size, n] }
      end

      def flat_ops(pack_ops = @pack_ops)
        ordered_packs(pack_ops.keys).flat_map { |p| pack_ops[p].map { |op| [p, op] } }
      end

      def merged_hooks(pack_hooks = @pack_hooks)
        out = PackDSL::HOOK_KINDS.to_h { |k| [k, []] }.merge(conditions: {}, skill_sources: {}, practice_events: {}, source_labels: {})
        ordered_packs(pack_hooks.keys).each do |p|
          pack_hooks[p].each do |k, list|
            list.is_a?(Hash) ? (out[k] ||= {}).merge!(list) : (out[k] ||= []).concat(list)
          end
        end
        out
      end

      NO_HOOKS = [].freeze
      def hooks(kind) = @defs.hooks[kind] || NO_HOOKS
      def capacity_rules = hooks(:capacity)
      def regen_rules = hooks(:regen)
      def cost_rules = hooks(:cost)
      def conditions = @defs.hooks[:conditions] || {}

      def live_records = world ? world.geography.records : {}

      # Rebuilds the definitions in force (content changed, records published).
      def rebuild!
        was = @defs
        @defs = Registry.build(flat_ops, live_records, hooks: merged_hooks)
        @enabled = config("enabled", true) != false && pack_enabled? && !@defs.empty?
        @max_modifiers = config("max_modifiers", 256).to_i
        @expiry_budget = config("expiry_budget_ms", 5).to_f
        @defs.problems.each { |p| Log.warn("rpg: #{p}") }
        @proto_cache.clear
        @proto_res_cache&.clear
        resources_rebuilt
        Log.info("rpg: #{@defs.stats.size} statistics, #{@defs.ladders.size} rank ladders, " \
                 "#{@defs.modifiers.size} modifier definitions, #{@defs.resources.size} resources") unless @defs.empty? && was.empty?
        mark_all_players if was.version != @defs.version && world
        @defs
      end

      # Problems a pack (as staged in ctx) would introduce: loader validation.
      def check_pack(name, ops, hooks)
        trial = @pack_ops.merge(name => ops)
        before = Registry.build(flat_ops(@pack_ops.except(name)), {}).problems
        after = Registry.build(flat_ops(trial), {}, hooks: merged_hooks(@pack_hooks.merge(name => hooks))).problems
        after - before
      end

      # Problems the given global records (a geography draft) would introduce.
      def check_records(records)
        base = Registry.build(flat_ops, {}).problems
        Registry.build(flat_ops, records).problems - base
      end

      # A prototype's statistic defaults: its statistic profile's (absent
      # ones nil when the profile is exclusive) with the prototype's own
      # "stats" on top. Kept per prototype until definitions change.
      def prototype_stats(proto_id)
        @proto_cache.fetch(proto_id) do
          @proto_cache.clear if @proto_cache.size > 50_000
          data = world&.prototype(proto_id)&.data
          own = data&.[]("stats")
          pf = profile_of_proto(data)
          @proto_cache[proto_id] = if pf
                                     h = {}
                                     @defs.stats.each_key { |id| h[id] = nil } if pf.exclusive
                                     pf.stats.each { |id, v| h[id] = v.nil? ? @defs.stat(id).start : v }
                                     h.merge!(own) if own
                                     h.freeze
                                   else
                                     own
                                   end
        end
      end

      def profile_of_proto(data)
        id = data&.[]("stat_profile") or return nil
        @defs.profile(id)
      end

      # The statistic profile of an entity (its prototype's), or nil.
      def profile_of(entity)
        return nil unless entity.respond_to?(:proto_id) && entity.proto_id

        profile_of_proto(world&.prototype(entity.proto_id)&.data)
      end

      # Narrower ranges from the entity's profile: {stat => [min, max]} or nil.
      def caps_for(entity)
        pf = profile_of(entity)
        pf && !pf.caps.empty? ? pf.caps : nil
      end

      # training | upgrades | none ("training" without a profile).
      def progression_policy(entity) = profile_of(entity)&.progression || "training"

      # Builders published prototypes or records.
      def definitions_changed!
        @proto_cache.clear
        @proto_res_cache.clear
        rebuild!
        start_skills if @skills_started # (practice from the new definitions' events)
      end

      def start
        @engine.scheduler.cancel_owner(:rpg)
        @engine.events.unsubscribe_owner(:rpg)
        rebuild!
        return unless world

        @engine.events.subscribe(:character_created, owner: :rpg) { |e| ensure_stats(e[:character]) }
        @engine.events.subscribe(:character_login, owner: :rpg) do |e|
          ensure_stats(e[:character])
          offline_recovery(e[:character]) if resources?
          send_gmcp(e[:session], force: true)
          send_vitals(e[:session], force: true)
        end
        @engine.events.subscribe(:character_reconnect, owner: :rpg) do |e|
          send_gmcp(e[:session], force: true)
          send_vitals(e[:session], force: true)
          b = resources? && e[:character].stats.is_a?(StatBlock) ? e[:character].stats : nil
          resources_moved(e[:character], b) if b
        end
        @engine.events.subscribe(:character_logout, owner: :rpg) do |e|
          @changed_players.delete(e[:character])
          forget_expiries(e[:character])
        end
        @engine.events.subscribe(:entity_destroyed, owner: :rpg) { |e| forget_expiries(e[:entity]) if e[:entity].is_a?(Actor) }
        @engine.scheduler.every(config("expiry_tick", 0.25).to_f.clamp(0.1, 60), owner: :rpg, name: "stat expiries") do
          expire_due
        end
        @engine.scheduler.every(config("protocol_interval", 0.5).to_f.clamp(0.1, 60), owner: :rpg, name: "stat updates") do
          flush_protocols
          flush_skill_protocols
        end
        start_resources_service
        queue_saved_expiries
        start_skills # (1.0.0: docs/SKILLS.md)
        @skills_started = true
      end

      # A copyover hands its lineage to the new process, so "session"
      # modifiers survive copyover but not a cold start.
      def adopt_lineage(value) = (@lineage = value.to_s if value.to_s.match?(/\A\h{16}\z/))

      # -- entity access -----------------------------------------------------------

      # The entity's StatBlock, wrapping saved data on first use; nil if it
      # has no statistics (or the library is dormant).
      def block(entity)
        return nil unless enabled? && entity

        settle(entity)
        return entity.stats if entity.stats.is_a?(StatBlock)

        data = entity.stats
        if data.nil?
          return nil unless (entity.respond_to?(:proto_id) && entity.proto_id && prototype_stats(entity.proto_id)) || npc_resources?(entity)

          data = {}
        end
        wrap(entity, data)
      end

      def stats?(entity) = !block(entity).nil?

      # Saved with the world (players and NPCs in it). A character edited
      # offline is written by RPG::Offline instead.
      def dirty(entity, soft:)
        world.mark_dirty(entity, soft: soft) if world && entity.world
      end

      # Gives an entity statistics (no-op if it has them). Players get
      # starting values when they first log in under the library.
      def ensure_stats(entity, values = nil)
        return nil unless enabled? && entity
        b = block(entity)
        # A character's block can be opened empty before its first
        # ensure (when NPCs get resources by default, reading any entity
        # opens one). A character with no base values of its own has never
        # been given its starting values: give them now.
        if b && !values && !(entity.is_a?(Character) && b.base_empty?)
          start_resources(entity, b) if resources?
          return b
        end

        transaction(entity, reason: :initialized) do |tx|
          tx.mark_statistics unless entity.is_a?(Character)
          start = starting_values(entity)
          start.merge!(values.transform_keys(&:to_s)) if values
          start.each { |id, v| tx.set_base(id, v) }
        end
        start_resources(entity) if resources?
        block(entity)
      end

      def starting_values(entity)
        out = {}
        if entity.is_a?(Character)
          # a character's own statistics: a profile-only one (a
          # vehicle's) is never a character's, and a skill starts when learned
          @defs.stats.each_value { |s| out[s.id] = s.start unless s.profile_only? || s.skill? }
        end
        hooks(:starting).each do |hook|
          extra = guarded("starting_stats") { hook.call(entity, api) }
          extra.each { |k, v| out[k.to_s] = v if @defs.stat(k) } if extra.is_a?(Hash)
        end
        out
      end

      # Every value of an entity's statistics.
      def sheet(entity)
        b = block(entity) or return nil
        t = now
        # (skills have their own sheet: Char.Skills, 'skills')
        b.ids.reject { |id| @defs.stat(id)&.skill? }.map { |id| b.row(id, now: t) }
      end

      def value(entity, stat, kind = :effective) = block(entity)&.value(stat_id(stat), kind)
      def rank(entity, stat, kind = :effective) = block(entity)&.rank(stat_id(stat), kind)

      # How the effective value of one statistic comes about (studio, admins).
      def explain(entity, stat)
        b = block(entity) or return nil
        id = stat_id(stat)
        s = @defs.stat(id) or return nil
        trace = []
        live = b.modifiers(id).reject { |m| m.expired?(now) }
        n = b.natural(id)
        e = Calculator.effective(s, n, live, @defs, trace: trace)
        { "stat" => id, "base" => b.base(id), "progression" => b.progression(id), "natural" => n, "effective" => e,
          "trace" => trace }
      end

      def stat_id(stat)
        s = stat.is_a?(Statistic) ? stat : @defs.stat(stat) || @defs.find(stat)
        s&.id or raise ValidationError, "unknown statistic #{stat.inspect}"
      end

      # -- changes -----------------------------------------------------------------

      # All changes to one entity's statistics go through a transaction:
      # every operation is checked, and if any raises, none of them happened.
      # On success the entity is saved (players: before their command's output
      # is released), events are published and protocols refreshed.
      #
      #   rpg.transaction(npc, by: "admin:alice") do |tx|
      #     tx.set_base(:strength, 40)
      #     tx.apply(stat: :speed, op: "percent", value: -20, source: "spell:slow", duration: 30)
      #   end
      #
      # A failed first change gives no statistics; op_id makes the change
      # at-most-once (see ResourceService#atomic, which also spans entities).
      def transaction(entity, by: nil, reason: :changed, soft: false, op_id: nil)
        tx = nil
        atomic(by: by, reason: reason, soft: soft, op_id: op_id) do |a|
          tx = a.on(entity)
          yield tx
        end
        tx.result
      end

      def set_base(entity, stat, value, **kw) = transaction(entity, **kw) { |t| t.set_base(stat, value) }
      # via: :upgrade for improvements that come from modifications and
      # upgrades (allowed by a profile whose progression is "upgrades").
      def progress(entity, stat, amount, via: :training, **kw)
        transaction(entity, **kw) { |t| t.progress(stat, amount, via: via) }
      end
      # spec as a hash or keywords: apply_modifier(npc, stat: :speed, op: "percent", value: -20, ...)
      def apply_modifier(entity, spec = nil, by: nil, reason: :changed, soft: false, **attrs)
        transaction(entity, by: by, reason: reason, soft: soft) { |t| t.apply((spec || {}).to_h.merge(attrs)) }
      end
      def remove_modifier(entity, id, **kw) = transaction(entity, **kw) { |t| t.remove(id) }
      def remove_modifiers(entity, **filter) = transaction(entity) { |t| t.remove_where(**filter) }
      def reset(entity, what = :all, stat: nil, **kw) = transaction(entity, **kw) { |t| t.reset(what, stat: stat) }

      # The same changes for many entities (e.g. a world-wide blessing):
      # one transaction each; returns [done, [[entity, error], ...]].
      def bulk(entities, **kw, &block)
        done = 0
        failed = []
        entities.each do |e|
          transaction(e, **kw) { |tx| block.call(tx, e) }
          done += 1
        rescue ValidationError => err
          failed << [e, err.message]
        end
        [done, failed]
      end

      # -- internals ------------------------------------------------------------

      def wrap(entity, data)
        data = migrate(entity, data)
        b = StatBlock.new(self, entity, data)
        t = now
        dropped = b.modifiers.select do |m|
          m.expired?(t) || (m.persistence == "session" && m.lineage != @lineage)
        end
        dropped.each { |m| b.delete_mod!(m.id) }
        entity.stats = b
        dirty(entity, soft: true) unless dropped.empty?
        start_resources(entity, b) if resources? && entity.world && !entity.is_a?(Character)
        b.expiries.each { |exp, id| queue_expiry(exp, entity, id) }
        @stats[:wrapped] += 1
        b
      end

      # Saved data from older libraries, or legacy content data (via the
      # packs' migrate_stats hooks), brought to the current format.
      def migrate(entity, data)
        data = data.dup
        v = data["v"].to_i
        if v < StatBlock::VERSION
          # v1 had no flag: statistics data of its own means statistics.
          data["st"] = 1 if v < 2 && %w[base prog mods omit].any? { |k| data.key?(k) }
          hooks(:migrate).each do |hook|
            out = guarded("migrate_stats") { hook.call(entity, data, v, api) }
            data = out if out.is_a?(Hash)
          end
          data["v"] = StatBlock::VERSION
          @stats[:migrated] += 1
        end
        data
      end

      def commit(entity, block, tx, by:, reason:, soft:)
        tx.new_expiries.each { |exp, id| queue_expiry(exp, entity, id) }
        unless tx.touched.empty?
          # Players' statistics, and changes someone made (an admin, the
          # studio), are durable before the change is acknowledged; NPCs'
          # own changes (content code, expiries) go with the next snapshot.
          dirty(entity, soft: soft || (by.nil? && !entity.is_a?(Character)))
          @changed_players[entity] = true if entity.is_a?(Character)
          @stats[:changes] += 1
          Log.audit("STATS #{entity.is_a?(Character) ? entity.name : entity.id} #{tx.summary} by #{by}") if by
          publish_changes(entity, block, tx, reason)
        end
        return if tx.rtouched.empty?

        dirty(entity, soft: soft || (by.nil? && !entity.is_a?(Character))) if tx.touched.empty?
        @stats[:resource_changes] += 1
        Log.audit("RESOURCES #{entity.is_a?(Character) ? entity.name : entity.id} #{tx.summary} by #{by}") if by && tx.touched.empty?
        publish_resource_changes(entity, block, tx, reason, by)
      end

      # Are before/after values needed (someone listens for changes)?
      def tracking?(_entity)
        ev = @engine.events
        ev.subscribed?(:stat_changed) || ev.subscribed?(:stat_rank_changed)
      end

      def publish_changes(entity, block, tx, reason)
        events = @engine.events
        want_change = events.subscribed?(:stat_changed)
        want_rank = events.subscribed?(:stat_rank_changed)
        return unless want_change || want_rank

        tx.touched.each do |id, before|
          next unless before # a listener subscribed during the transaction

          after = [block.natural(id), block.effective(id)]
          next if after == before[0, 2]

          if want_change
            events.publish(:stat_changed, entity: entity, stat: id, natural: after[0], effective: after[1],
                                          was_natural: before[0], was_effective: before[1], reason: reason)
          end
          next unless want_rank

          %i[natural effective].each_with_index do |kind, i|
            was = before[2 + i]
            now_rank = block.rank(id, kind)&.name
            next if was == now_rank

            events.publish(:stat_rank_changed, entity: entity, stat: id, kind: kind, from: was, to: now_rank,
                                               promoted: rank_index(id, now_rank) > rank_index(id, was))
          end
        end
      end

      def rank_index(stat, name)
        ladder = @defs.ladder_for(@defs.stat(stat)) or return -1
        return -1 if name.nil?

        ladder.kind == "levels" ? name[/\d+/].to_i : ladder.ranks.index { |(n, _)| n == name } || -1
      end

      def progression_hooks = hooks(:progression)

      def guarded(what)
        yield
      rescue StandardError, ScriptError => e
        Log.exception(e, "rpg #{what} hook")
        nil
      end

      # -- expiry --------------------------------------------------------------

      # Saved modifiers with an expiry, queued once at boot without wrapping
      # every NPC (wrapping happens when one is due or used).
      def queue_saved_expiries
        n = 0
        world.npcs.each do |npc|
          data = npc.stats
          next unless data.is_a?(Hash)

          Array(data["mods"]).each do |m|
            exp = m.is_a?(Hash) && Float(m["exp"], exception: false)
            next unless exp

            id = m["id"] || "#{m['def'] || m['cat']}:#{m['src']}:#{m['stat']}"
            queue_expiry(exp, npc, id.to_s)
            n += 1
          end
        end
        Log.info("rpg: #{n} saved modifier expiries queued") if n.positive?
      end

      # Removes modifiers whose time is up: only those due are looked at,
      # never every entity. At most `budget_ms` per call (many modifiers
      # expiring together are spread over the next ticks; reads already
      # ignore them, see StatBlock#entry).
      attr_reader :max_modifiers

      def expire_due(t = now, budget_ms: @expiry_budget || 5.0)
        removed = 0
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + (budget_ms / 1000.0)
        while (top = @expiry.peek) && top[0] <= t
          break if removed.positive? && (removed & 31).zero? && Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

          @expiry.pop
          _, ref, id = top
          entity = ref[0]
          next unless entity&.world # destroyed, or a player who logged out

          b = block(entity) or next
          m = b.modifier(id)
          next unless m&.expires_at && m.expires_at <= t

          transaction(entity, reason: :expired, soft: true) { |tx| tx.remove(id) }
          removed += 1
          ended_effect(entity, m, b)
        end
        @stats[:expired] += removed
        removed
      end

      def queued_expiries = @expiry.size

      # An entry may wait for hours or days. It knows whom it is about only
      # as long as they are there: who logs out is let go (an effect of a
      # day kept everyone who had it, once for each login, until then).
      def queue_expiry(exp, entity, id)
        ref = entity.instance_variable_get(:@expiry_ref) || entity.instance_variable_set(:@expiry_ref, [entity])
        @expiry.push(exp, [exp, ref, id])
        @expiry.trim { |_, r, _| r[0] }
      end

      def forget_expiries(entity)
        return unless entity&.instance_variable_defined?(:@expiry_ref)

        entity.instance_variable_get(:@expiry_ref)&.clear
        entity.instance_variable_set(:@expiry_ref, nil)
      end

      # A player's timed effect from a technique or an item ended:
      # told once (Combat::Feed gathers what ends together into one line),
      # when nothing else from the same source is left on them.
      def ended_effect(entity, m, b)
        return unless entity.is_a?(Character)

        src = m.source.to_s
        return unless src.start_with?("technique:", "tech:", "item:", "spell:", "potion:", "consumable:")
        return if b.modifiers.any? { |x| x.source.to_s == src }

        c = @engine.combat
        return unless c.respond_to?(:effects_ended) && c.enabled?

        c.effects_ended(entity, [Presentation::Sources.label(@engine, src, entity: entity, modifier_id: m.id).sub(/\A./, &:upcase)])
      rescue StandardError => e
        Log.exception(e, "rpg: effect ended")
      end

      # -- client protocols ------------------------------------------------------

      def mark_all_players = world.players.each { |c| @changed_players[c] = true }

      # GMCP Char.Stats for a player's own character (never anyone else's).
      def gmcp_payload(char)
        rows = sheet(char) or return nil
        show = config("show_sources", true)
        { "stats" => rows.map do |r|
          h = r.slice("id", "name", "abbrev", "category", "natural", "effective", "natural_rank", "effective_rank")
          h["progression"] = r["progression"] if config("show_progression", true)
          h["modifiers"] = r["modifiers"].size
          h["sources"] = r["modifiers"].map { |m| m["source"] }.uniq if show
          h
        end, "categories" => @defs.categories.values.reject(&:skill).map { |c| { "id" => c.id, "name" => c.name } } }
      end

      # (Char.Vitals and Char.Resources: ResourceService; Char.Skills: SkillService)
      def register_gmcp
        { "Char.Stats" => -> { enabled? }, "Char.Vitals" => -> { resources? }, "Char.Resources" => -> { resources? },
          "Char.Skills" => -> { skills? } }.each do |n, on|
          @engine.register_gmcp_package(n, owner: :rpg) { config("gmcp", true) && on.call }
        end
      end

      def send_gmcp(session, force: false)
        return unless session && config("gmcp", true) && session.character

        payload = gmcp_payload(session.character) or return
        return if !force && @sent[session] == payload

        @sent[session] = payload
        session.gmcp("Char.Stats", payload)
      end

      # Players whose statistics changed: one Char.Stats each, only if what
      # they would see differs from what was last sent.
      def flush_protocols
        @sent.delete_if { |s, _| s.closed? }
        return if @changed_players.empty?

        changed = @changed_players.keys
        @changed_players.clear
        changed.each do |char|
          s = char.session or next
          send_gmcp(s)
          s.protocols&.msdp_update! if config("msdp", true)
        end
      end

      # MSDP "STATS": {ABBREV: {"NAME", "NATURAL", "EFFECTIVE", "RANK", "NATURAL_RANK"}}.
      def msdp_value(session)
        rows = sheet(session.character) or return {}
        rows.to_h do |r|
          [r["abbrev"], { "NAME" => r["name"], "NATURAL" => r["natural"].to_s, "EFFECTIVE" => r["effective"].to_s,
                          "RANK" => r["effective_rank"].to_s, "NATURAL_RANK" => r["natural_rank"].to_s }]
        end
      end

      def metrics_calculated = @stats[:calculations] += 1

      def summary
        players = world ? world.players.count { |c| c.stats.is_a?(StatBlock) } : 0
        { "enabled" => enabled?, "statistics" => @defs.stats.size, "resources" => @defs.resources.size,
          "regenerating_players" => @regenerating.size, "queued_thresholds" => @threshold_heap.size, "version" => @defs.version,
          "players_with_stats" => players, "queued_expiries" => @expiry.size, "lineage" => @lineage,
          "counters" => @stats.dup }
      end
    end
  end
end
