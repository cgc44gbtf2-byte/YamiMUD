# frozen_string_literal: true

module YamiMUD
  module RPG
    # The resources side of RPG::Library (mixed in): atomic operations on
    # one or several entities, recovery triggers, offline recovery,
    # thresholds, exertion costs, command restrictions and the client
    # protocols (GMCP Char.Vitals / Char.Resources, MSDP, prompt bars).
    #
    # Nothing here runs per tick over every entity: values are computed
    # from rates when read, written back only when they change or a rate
    # changes, and only players whose values are moving are refreshed for
    # their clients.
    module ResourceService
      # One change across several entities: all of it happens or none.
      #
      #   rpg.atomic(by: "spell:drain", op_id: "drain-1234") do |a|
      #     a.on(caster).consume(:energy, 20)
      #     a.on(target).consume(:health, 5)
      #   end
      class Atomic
        attr_reader :txs

        def initialize(lib, by, op_id)
          @lib = lib
          @by = by
          @op_id = op_id
          @txs = {}.compare_by_identity
        end

        def on(entity)
          raise ValidationError, "no entity" unless entity

          @txs[entity] ||= begin
            fresh = @lib.block(entity).nil?
            b = fresh ? @lib.wrap(entity, {}) : @lib.block(entity)
            raise DuplicateOperation, "operation #{@op_id} was already applied" if @op_id && b.op_seen?(@op_id)

            b.record_undo
            b.note_op!(@op_id) if @op_id
            tx = Transaction.new(@lib, b, track: @lib.tracking?(entity), notes: !@by.nil?)
            tx.fresh = fresh
            tx
          end
        end

        def rollback
          @txs.each do |entity, tx|
            tx.block.rollback_undo
            entity.stats = nil if tx.fresh
          end
        end
      end

      class DuplicateOperation < ValidationError; end

      # -- definitions -----------------------------------------------------------

      def resource_id(res)
        d = res.is_a?(ResourceDef) ? res : @defs.resource(res) || @defs.find_resource(res)
        d&.id or raise ValidationError, "unknown resource #{res.inspect}"
      end

      def resources? = enabled? && !@defs.resources.empty?

      # Do capacity or regeneration rules (which may read statistics) exist?
      def stat_linked_resources? = @stat_linked

      def prototype_resources(proto_id)
        @proto_res_cache.fetch(proto_id) do
          @proto_res_cache.clear if @proto_res_cache.size > 50_000
          data = world&.prototype(proto_id)&.data
          r = data&.[]("resources")
          r = nil unless r.is_a?(Hash)
          # A statistic profile lists the resources of its kind (a mech's
          # hull and reactor energy instead of health and stamina).
          if (pf = profile_of_proto(data)) && (!pf.resources.empty? || pf.exclusive)
            h = {}
            @defs.resource_ids.each { |id| h[id] = nil } if pf.exclusive
            pf.resources.each { |id, v| h[id] = v.nil? ? @defs.resource(id).max : v }
            h.merge!(r) if r
            r = h.freeze
          end
          @proto_res_cache[proto_id] = r.is_a?(Hash) && !r.empty? ? r : nil
        end
      end

      def resources_rebuilt
        @proto_res_cache = {}
        @stat_linked = !(capacity_rules.empty? && regen_rules.empty?)
        @npc_default_res = @defs.resources.values.any?(&:npcs)
        regens = @defs.regens
        sensitive = ->(&f) { @defs.resources.values.any? { |r| (p = r.regen && regens[r.regen]) && f.(p) } }
        @place_sensitive = sensitive.() { |p| !p.environment.empty? || p.requires.any? { |q| !q.match?(/\A!?resting\z/) } }
        @posture_sensitive = sensitive.() { |p| !p.rest.empty? || p.requires.any? { |q| q.match?(/\A!?resting\z/) } }
        @move_costs = @defs.resources.values.select { |r| r.costs.key?("move") }
        @vitals_ids = Array(config("vitals", %w[health stamina energy])).map(&:to_s)
        register_resource_msdp
      end

      # Could this NPC have resources without saved data of its own?
      def npc_resources?(entity)
        return false unless resources?
        return true if @npc_default_res

        entity.respond_to?(:proto_id) && entity.proto_id && !prototype_resources(entity.proto_id).nil?
      end

      # -- operations --------------------------------------------------------------

      # The transaction behind every change: one entity or several, all or
      # nothing. op_id makes it at-most-once (a retry of the same operation
      # is refused with DuplicateOperation and changes nothing).
      def atomic(by: nil, reason: :changed, soft: false, op_id: nil)
        raise ValidationError, "the RPG library is not enabled" unless enabled?
        raise ValidationError, "changes are nested too deeply (a hook keeps changing values)" if @depth >= self.class::HOOK_DEPTH
        raise ValidationError, "bad operation id" if op_id && !Modifier::TOKEN.match?(op_id.to_s)

        a = Atomic.new(self, by, op_id&.to_s)
        @depth += 1
        begin
          begin
            out = yield a
            a.txs.each_value(&:validate!)
          rescue StandardError
            a.rollback
            raise
          end
          a.txs.each_value { |tx| tx.block.stop_undo }
          a.txs.each { |entity, tx| commit(entity, tx.block, tx, by: by, reason: reason, soft: soft) }
        ensure
          @depth -= 1
        end
        out
      end

      def consume(entity, res, amount, partial: false, **kw) = one(entity, **kw) { |t| t.consume(res, amount, partial: partial) }
      def restore(entity, res, amount, **kw) = one(entity, **kw) { |t| t.restore(res, amount) }
      def set_resource(entity, res, value, **kw) = one(entity, **kw) { |t| t.set_resource(res, value) }
      def reserve(entity, res, amount, token:, ttl: nil, **kw) = one(entity, **kw) { |t| t.reserve(res, amount, token: token, ttl: ttl) }
      def release(entity, res, token, **kw) = one(entity, **kw) { |t| t.release(res, token) }
      def commit_reservation(entity, res, token, amount = nil, **kw) = one(entity, **kw) { |t| t.commit_reservation(res, token, amount) }
      def modify_max(entity, res, base: nil, progression: nil, add_progression: nil, **kw)
        one(entity, **kw) { |t| t.modify_max(res, base: base, progression: progression, add_progression: add_progression) }
      end
      def apply_regeneration(entity, res, seconds, **kw) = one(entity, **kw) { |t| t.apply_regeneration(res, seconds) }
      def apply_decay(entity, res, seconds, **kw) = one(entity, **kw) { |t| t.apply_decay(res, seconds) }

      # Moves `amount` from one entity's resource to another's. Nothing is
      # created: the receiver gets amount × rate (0 < rate <= 1); if it
      # cannot hold all of it, only what fits is taken (exact: true refuses
      # instead). Returns the amount received.
      def transfer(from, to, res, amount, to_resource: nil, rate: 1.0, exact: false, **kw)
        rate = RPG.number(rate, "rate")
        raise ValidationError, "a transfer rate is above 0 and at most 1 (resources are never created)" unless rate.positive? && rate <= 1
        raise ValidationError, "transfer to the same resource of the same entity" if from.equal?(to) && resource_id(res) == resource_id(to_resource || res)

        atomic(**kw) do |a|
          src = a.on(from)
          dst = a.on(to)
          rid = resource_id(to_resource || res)
          amt = RPG.number(amount, "amount")
          raise ValidationError, "amount cannot be negative" if amt.negative?

          dst.settle(rid)
          room = dst.block.max(rid) - dst.block.current(rid)
          if amt * rate > room + 1e-9
            raise ValidationError, "#{to.name} cannot hold that much" if exact

            amt = [room / rate, 0].max
          end
          taken = src.consume(res, amt)
          dst.restore(rid, taken * rate)
        end
      end

      # Pays an activity's costs (resource definitions' `costs`, times
      # `scale`) from every resource that charges for it, atomically.
      # Packs' cost rules may change each amount. Returns {resource => amount}.
      # soft: true for a cost that need not be durably acknowledged (the
      # stamina a step takes: the step itself is a soft change).
      def exert(entity, activity, scale: 1.0, partial: false, soft: nil, **kw)
        return {} unless resources?

        b = block(entity) || (npc_resources?(entity) ? wrap(entity, {}) : nil)
        return {} unless b || entity.is_a?(Character)

        costs = exertion_costs(entity, activity, scale)
        return {} if costs.empty?

        one(entity, soft: soft.nil? ? !entity.is_a?(Character) : soft, reason: :exertion, **kw) do |t|
          costs.to_h { |id, amt| [id, t.consume(id, amt, partial: partial)] }
        end
      end

      def exertion_costs(entity, activity, scale = 1.0)
        b = block(entity) || (entity.is_a?(Character) || npc_resources?(entity) ? wrap(entity, {}) : nil)
        return {} unless b

        act = activity.to_s
        out = {}
        @defs.resources.each_value do |d|
          base = d.costs[act] or next
          next unless b.has_resource?(d.id)

          amt = base * scale.to_f
          cost_rules.each do |hook|
            r = guarded("resource cost") { hook.call(entity, d.id, act, amt, api) }
            amt = r.to_f if r.is_a?(Numeric) && r.finite?
          end
          out[d.id] = amt if amt.positive?
        end
        out
      end

      # Could the entity pay these costs now?
      def can_afford?(entity, costs)
        b = block(entity) or return true
        t = now
        costs.all? { |id, amt| b.available(id, t) - @defs.resource(id).min + 1e-9 >= amt }
      end

      # -- reading -----------------------------------------------------------------

      def resource_value(entity, res) = (b = block(entity)) && b.has_resource?(id = resource_id(res)) ? b.current(id) : nil
      def resource_max(entity, res) = (b = block(entity)) && b.has_resource?(id = resource_id(res)) ? b.max(id) : nil

      def resource_sheet(entity)
        b = block(entity) or return nil
        t = now
        b.resource_ids.filter_map { |id| b.resource_row(id, now: t) }
      end

      # Thresholds the entity is inside now: [[resource, Threshold], ...].
      def thresholds_of(entity)
        b = block(entity) or return []
        t = now
        b.resource_ids.flat_map do |id|
          d = @defs.resource(id)
          next [] if d.thresholds.empty?

          v = b.current(id, t)
          m = b.max(id)
          d.thresholds.select { |th| th.inside?(v, m) }.map { |th| [id, th] }
        end
      end

      # Flags from thresholds the entity is in (e.g. "exhausted").
      def resource_flags(entity) = thresholds_of(entity).flat_map { |(_, th)| th.flags }.uniq
      def resource_flag?(entity, flag) = resource_flags(entity).include?(flag.to_s)

      # The threshold (if any) that forbids an activity or command now.
      def restriction(entity, activity)
        return nil unless resources? && @defs.restricting?

        return nil unless entity.stats.is_a?(StatBlock)

        # the same answer as thresholds_of(...).find, in the same
        # order, but values are worked out only for a resource with a
        # threshold that restricts this activity: most commands, most
        # resources, none (was ~60 µs on every command with all packs)
        act = activity.to_s
        free = nil
        b = block(entity) or return nil
        t = nil
        b.resource_ids.each do |id|
          ths = restricting_thresholds(id) or next
          cand = ths.select do |th|
            th.restrict.include?(act) || (th.restrict.include?("all") && !(free = free.nil? ? free_command?(act) : free))
          end
          next if cand.empty?

          t ||= now
          v = b.current(id, t)
          m = b.max(id)
          th = cand.find { |x| x.inside?(v, m) } and return [id, th]
        end
        nil
      end

      # A resource's thresholds that restrict anything, or nil (per set of
      # definitions: a reload makes a new one).
      def restricting_thresholds(id)
        memo = (@restricting_memo = {} unless @restricting_memo_for.equal?(@defs)) || @restricting_memo
        @restricting_memo_for = @defs
        return memo[id] if memo.key?(id)

        d = @defs.resource(id)
        ths = d ? d.thresholds.reject { |th| Array(th.restrict).empty? } : []
        memo[id] = ths.empty? ? nil : ths
      end

      def free_command?(name) = Array(config("unrestricted_commands", %w[look quit help resources stats score who save stand])).include?(name)

      # -- recovery: rate changes and logins ----------------------------------------

      # Brings every resource of an entity up to now and re-decides its rates
      # (it moved, sat down, a condition changed). Packs call this through
      # api.rpg.resettle when a regen condition of theirs changes.
      def resettle(entity)
        entity && settle(entity)
        b = entity && entity.stats.is_a?(StatBlock) ? entity.stats : nil
        return unless b && resources?

        t = now
        ids = b.resource_ids.select { |id| b.resource_state(id)&.key?("v") }
        return if ids.empty?

        ids.each do |id|
          b.settle!(id, t)
          b.refresh_rates!(id)
        end
        dirty(entity, soft: true)
        resources_moved(entity, b)
        @stats[:resettled] += 1
      end

      # Offline recovery at login: the time away counts at the policy's
      # offline factor (offline: false: not at all).
      def offline_recovery(char)
        b = block(char) or return
        t = now
        changed = false
        b.resource_ids.each do |id|
          st = b.resource_state(id)
          next unless st&.key?("t")

          away = t - st["t"]
          next unless away.positive?

          d = @defs.resource(id)
          pol = d.regen && @defs.regens[d.regen]
          if pol.nil? || pol.offline
            b.settle!(id, t, factor: pol ? pol.offline_factor : 1.0)
          else
            b.skip_time!(id, away)
            b.settle!(id, t)
          end
          b.refresh_rates!(id) # from now on: where the character is now
          changed = true
        end
        start_resources(char, b)
        dirty(char, soft: true) if changed
        b.thr_state = nil # thresholds re-read without announcing what happened offline
        resources_moved(char, b)
      end

      # Starts the clocks of resources that begin below their maximum (or
      # decay), so they recover from the start.
      def start_resources(entity, b = block(entity))
        return unless b

        t = now
        started = false
        b.resource_ids.each do |id|
          next if b.resource_state(id)&.key?("v")

          d = @defs.resource(id)
          next unless b.start_value(id) < b.max(id) || (d.regen && @defs.regens[d.regen]&.decay&.positive?)

          b.settle!(id, t)
          started = true
        end
        dirty(entity, soft: true) if started
      end

      # Recovery multiplier for where the entity is and what it is doing.
      def regen_factor(entity, _d, pol)
        room = entity.respond_to?(:room) ? entity.room : nil
        pol.requires.each do |r|
          neg = r.start_with?("!")
          return 0.0 if place_condition(entity, room, neg ? r[1..] : r) == neg
        end
        f = 1.0
        unless pol.rest.empty?
          pos = posture(entity)
          f *= ground_factor(entity, room, pol.rest[pos]) if pos && pol.rest.key?(pos)
        end
        pol.environment.each { |k, x| f *= x if place_condition(entity, room, k) }
        f
      end

      # The ground gives half of what furniture adds, unless there
      # is a bed in the room (flag "bed").
      GROUND_SHARE = 0.5
      def ground_factor(entity, room, x)
        return x if x <= 1 || room&.flag?("bed") || !world.interactions.on_ground?(entity)

        1 + ((x - 1) * GROUND_SHARE)
      end

      def posture(entity) = world&.interactions&.using(entity)&.[](1)

      def place_condition(entity, room, key)
        case key
        when "resting" then !posture(entity).nil?
        when "indoors" then room ? world.env(room)["indoors"] == true : false
        else
          kind, val = key.split(":", 2)
          case kind
          when "terrain" then room ? world.terrain_of(room).id == val : false
          when "flag" then room ? room.flag?(val) || entity.flag?(val) : entity.flag?(val)
          when "condition"
            hook = conditions[val]
            hook ? guarded("regen condition #{val}") { hook.call(entity, api) } ? true : false : false
          else false
          end
        end
      end

      # -- thresholds and client refreshes --------------------------------------------

      # After a change or a settle: threshold crossings (events, messages),
      # the next crossing scheduled, and live client refreshes.
      def resources_moved(entity, b, ids = nil)
        check_thresholds(entity, b, ids)
        # Only connected players have a client to update (a link-dead or
        # unconnected one gets everything when a session attaches).
        return unless entity.is_a?(Character) && entity.session

        @changed_vitals[entity] = true
        regenerating?(b) ? @regenerating[entity] = true : @regenerating.delete(entity)
      end

      def regenerating?(b)
        t = now
        b.resource_ids.any? do |id|
          r = b.net_rate(id)
          next false if r.zero?

          v = b.current(id, t)
          r.positive? ? v < b.max(id) : v > @defs.resource(id).min
        end
      end

      def wants_thresholds?(entity)
        @engine.events.subscribed?(:resource_threshold) || (@threshold_messages && entity.is_a?(Character) && !entity.session.nil?)
      end

      def check_thresholds(entity, b, ids = nil)
        return if @defs.resources.values.all? { |d| d.thresholds.empty? }
        return unless wants_thresholds?(entity)

        t = now
        state = (b.thr_state ||= {})
        soonest = nil
        (ids || b.resource_ids).each do |id|
          d = @defs.resource(id) or next
          next if d.thresholds.empty?

          v = b.current(id, t)
          m = b.max(id)
          # Which thresholds it is inside, as bits (no allocation per check).
          inside = 0
          d.thresholds.each_with_index { |th, i| inside |= (1 << i) if th.inside?(v, m) }
          was = state[id]
          state[id] = inside
          if was && was != inside
            d.thresholds.each_with_index do |th, i|
              bit = 1 << i
              threshold_crossed(entity, d, th, true, v, m) if inside & bit != 0 && was & bit == 0
              threshold_crossed(entity, d, th, false, v, m) if was & bit != 0 && inside & bit == 0
            end
          end
          wait = next_crossing(b, id, d, v, m, t)
          soonest = wait if wait && (soonest.nil? || wait < soonest)
        end
        return unless soonest

        # (1.0.37) One look ahead per character. The one already queued will
        # do when it comes no later: it looks again then. (Every change used
        # to queue its own, and each waited out its hours holding the
        # character, long after they had left.)
        at = t + [soonest, 0.25].max
        queued = b.thr_next
        return if queued && queued[0] <= at

        queued[1] = nil if queued
        @threshold_heap.push(at, b.thr_next = [at, entity])
      end

      # Nothing more to look out for: they left, or are gone.
      def forget_thresholds(entity)
        b = entity.stats
        return unless b.is_a?(StatBlock) && b.thr_next

        b.thr_next[1] = nil
        b.thr_next = nil
      end

      def next_crossing(b, id, d, v, m, t)
        rate = b.net_rate(id)
        return nil if rate.zero?

        st = b.resource_state(id)
        u = st && st["u"]
        delay = u && rate.positive? ? [(u + b.rates(id)[4]) - t, 0].max : 0
        best = nil
        d.thresholds.each do |th|
          edge = th.value(m)
          dist = edge - v
          next if dist.zero? || (dist.positive? != rate.positive?)
          next if rate.positive? ? edge > m : edge < d.min

          w = delay + (dist / rate) + 0.01
          best = w if best.nil? || w < best
        end
        best
      end

      def threshold_crossed(entity, d, th, entered, v, m)
        @stats[:thresholds] += 1
        if entered && th.message && entity.is_a?(Character)
          c = @engine.combat
          if !th.below && c.respond_to?(:engaged?) && c.enabled? && c.engaged?(entity)
            # recovering in a fight: a regeneration line players may filter (combat_regen)
            c.tell(entity, { "standard" => "{#{d.color}}#{th.message}{x}", cat: :regen })
          else
            entity.send_text("{#{d.color}}#{th.message}{x}")
          end
        end
        return unless @engine.events.subscribed?(:resource_threshold)

        @engine.events.publish(:resource_threshold, entity: entity, resource: d.id, threshold: th.id,
                                                    entered: entered, value: v, max: m)
      end

      def fire_thresholds(t = now, budget: 200)
        n = 0
        while (top = @threshold_heap.peek) && top[0] <= t && n < budget
          @threshold_heap.pop
          entity = top[1] or next
          b = entity.stats
          next unless b.is_a?(StatBlock) && b.thr_next.equal?(top)

          b.thr_next = nil
          next unless entity.world

          check_thresholds(entity, b)
          if entity.is_a?(Character)
            @changed_vitals[entity] = true
          end
          n += 1
        end
        n
      end

      # Change events and threshold checks after a transaction.
      # (1.0.0: `by`, who made the change when the caller said: a healer is
      # credited with a party's healing)
      def publish_resource_changes(entity, b, tx, reason, by = nil)
        return if tx.rtouched.empty?

        if @engine.events.subscribed?(:resource_changed)
          tx.rtouched.each do |id, before|
            next unless b.has_resource?(id)

            after = b.current(id)
            next if (after - before).abs < 1e-9

            @engine.events.publish(:resource_changed, entity: entity, resource: id, value: after, was: before,
                                                      max: b.max(id), reason: reason, by: by)
          end
        end
        resources_moved(entity, b, tx.rtouched.keys)
      end

      # -- clients ---------------------------------------------------------------------

      def vitals_payload(char)
        b = block(char) or return nil
        t = now
        out = {}
        b.resource_ids.each do |id|
          d = @defs.resource(id)
          key = @vitals_ids.include?(id) ? id : nil
          next unless key || config("vitals_all", true)

          out[id] = round_res(d, b.current(id, t))
          out["#{id}_max"] = round_res(d, b.max(id))
        end
        out
      end

      def resources_payload(char)
        rows = resource_sheet(char) or return nil
        { "resources" => rows.map do |r|
          d = @defs.resource(r["id"])
          { "id" => r["id"], "name" => r["name"], "abbrev" => r["abbrev"], "color" => r["color"],
            "value" => round_res(d, r["value"]), "max" => round_res(d, r["max"]), "min" => r["min"],
            "reserved" => round_res(d, r["reserved"]), "per_second" => r["regen"]["per_second"].round(3),
            "thresholds" => r["thresholds"], "modifiers" => r["modifiers"].size, "load" => (true if d.start.to_s == "0") }.compact
        end }
      end

      def round_res(d, v) = d.decimals.zero? ? v.floor : v.round(d.decimals)

      # periodic: a refresh of a recovering player: only Char.Vitals (the
      # values); Char.Resources (everything else) follows actual changes.
      def send_vitals(session, force: false, periodic: false)
        return unless session && config("gmcp", true) && session.character && resources?
        # nothing is built for a client that would drop it
        return unless Session.wants_gmcp?(session, "Char.Vitals") || Session.wants_gmcp?(session, "Char.Resources")

        char = session.character
        vit = vitals_payload(char) or return
        sent = (@sent_vitals[session] ||= [])
        moved = sent[0] != vit
        if force || moved
          sent[0] = vit
          session.gmcp("Char.Vitals", vit)
        end
        return if periodic

        res = resources_payload(char)
        if force || sent[1] != res
          sent[1] = res
          session.gmcp("Char.Resources", res)
        end
      end

      # Players whose resources changed, and those whose values are
      # recovering or decaying: one update each, only when what they would
      # see differs from what was last sent.
      def flush_vitals
        return unless resources?

        @sent_vitals.delete_if { |s, _| s.closed? }
        # Recovering players are refreshed round-robin: a tenth of them per
        # run (ten runs per vitals_interval), so the work is spread out
        # instead of arriving as one burst.
        periodic = []
        if @regen_queue.empty? && !@regenerating.empty?
          @regen_queue = @regenerating.keys
          @regen_batch = (@regen_queue.size / 10.0).ceil
        end
        @regen_queue.pop(@regen_batch.to_i).each do |c|
          if c.world.nil? || c.session.nil? || !(b = c.stats).is_a?(StatBlock) || !regenerating?(b)
            @regenerating.delete(c)
            next if c.world.nil? || c.session.nil?
          end
          periodic << c unless @changed_vitals.key?(c)
        end
        msdp = config("msdp", true)
        unless @changed_vitals.empty?
          list = @changed_vitals.keys
          @changed_vitals.clear
          list.each do |c|
            s = c.session or next
            send_vitals(s)
            s.protocols&.msdp_update! if msdp
          end
        end
        periodic.each do |c|
          s = c.session or next
          send_vitals(s, periodic: true)
          s.protocols&.msdp_update! if msdp
        end
      end

      def register_resource_msdp
        return unless @engine.respond_to?(:register_msdp_variable)

        @engine.unregister_msdp_owner(:rpg_resources)
        return unless resources? && config("msdp", true)

        @defs.resources.each_value do |d|
          name = d.id.upcase
          next if name.length > 40

          @engine.register_msdp_variable(name, owner: :rpg_resources) { |s| msdp_res(s, d.id, :value) }
          @engine.register_msdp_variable("#{name}_MAX", owner: :rpg_resources) { |s| msdp_res(s, d.id, :max) }
        end
        @engine.register_msdp_variable("RESOURCES", owner: :rpg_resources) do |s|
          (resources_payload(s.character) || { "resources" => [] })["resources"].to_h do |r|
            [r["abbrev"], { "NAME" => r["name"], "VALUE" => r["value"].to_s, "MAX" => r["max"].to_s }]
          end
        end
      rescue ContentError => e
        Log.warn("rpg: MSDP resource variables: #{e.message}")
      end

      def msdp_res(session, id, which)
        c = session.character or return ""
        v = which == :max ? resource_max(c, id) : resource_value(c, id)
        v ? round_res(@defs.resource(id), v).to_s : ""
      end

      # Prompt bars ("rpg.prompt": off, numbers or bars).
      def prompt_for(char)
        style = config("prompt", "numbers").to_s
        return "" if style == "off" || !resources? || char.nil?

        b = block(char) or return ""
        t = now
        ids = Array(config("prompt_resources", @vitals_ids)).map(&:to_s).select { |id| b.has_resource?(id) }
        return "" if ids.empty?

        parts = ids.map do |id|
          d = @defs.resource(id)
          v = b.current(id, t)
          m = b.max(id)
          style == "bars" ? "{#{d.color}}#{d.abbrev} #{bar(v, m, config('bar_width', 10).to_i)}{x}" : "{#{d.color}}#{d.abbrev} #{round_res(d, v)}/#{round_res(d, m)}{x}"
        end
        "<#{parts.join(' ')}> "
      end

      def bar(v, m, width)
        width = width.clamp(3, 40)
        filled = m.positive? ? ((v / m) * width).round.clamp(0, width) : 0
        "[#{'#' * filled}#{'-' * (width - filled)}]"
      end

      # -- engine hooks --------------------------------------------------------------

      def start_resources_service
        @threshold_messages = @defs.resources.values.any? { |d| d.thresholds.any?(&:message) }
        return unless resources?

        ev = @engine.events
        ev.subscribe(:actor_entered, owner: :rpg) { |e| resettle(e[:actor]) } if @place_sensitive
        if @posture_sensitive
          ev.subscribe(:posture_changed, owner: :rpg) { |e| resettle(e[:actor]) }
        end
        # Logout: values brought up to the moment of leaving, then saved.
        ev.subscribe(:character_leaving, owner: :rpg) { |e| leaving(e[:character]) }
        ev.subscribe(:character_logout, owner: :rpg) do |e|
          @regenerating.delete(e[:character])
          @changed_vitals.delete(e[:character])
          forget_thresholds(e[:character])
        end
        ev.subscribe(:entity_destroyed, owner: :rpg) { |e| forget_thresholds(e[:entity]) if e[:entity].is_a?(Mobile) }
        if @defs.restricting?
          ev.subscribe(:command, owner: :rpg, priority: -10) do |e|
            next if e.cancelled?

            hit = restriction(e[:actor], e[:command])
            e.cancel!(restricted_message(hit)) if hit
          end
        end
        if @move_costs.any? || @defs.restricting?
          ev.subscribe(:before_move, owner: :rpg, priority: -10) { |e| check_move(e) }
          ev.subscribe(:after_move, owner: :rpg, priority: -10) { |e| pay_move(e) }
        end
        @engine.scheduler.every(config("vitals_interval", 1.0).to_f.clamp(0.2, 60) / 10, owner: :rpg, name: "resource updates") do
          fire_thresholds
          flush_vitals
        end
      end

      def leaving(char)
        b = char.stats
        return unless b.is_a?(StatBlock)

        t = now
        b.resource_ids.each { |id| b.settle!(id, t) if b.resource_state(id)&.key?("v") }
      end

      def restricted_message(hit)
        id, th = hit
        th.message || "You are too #{th.name.downcase} (#{@defs.resource(id).name.downcase}) to do that."
      end

      def move_scale(e)
        c = e[:cost]
        s = c.is_a?(Numeric) && c.positive? ? c.to_f : 1.0
        # Encumbrance may make moving cost more (Gear).
        s * (@engine.gear.enabled? ? @engine.gear.move_cost_factor(e[:actor]) : 1.0)
      end

      def check_move(e)
        return if e.cancelled?

        actor = e[:actor]
        if (hit = restriction(actor, "move"))
          return e.cancel!(restricted_message(hit))
        end
        return if @move_costs.empty?

        costs = exertion_costs(actor, "move", move_scale(e))
        return if costs.empty? || can_afford?(actor, costs)

        id = costs.keys.find { |r| (block(actor).available(r) - @defs.resource(r).min) < costs[r] } || costs.keys.first
        e.cancel!("You are too tired to go on (#{@defs.resource(id).name.downcase}).")
      end

      def pay_move(e)
        return if @move_costs.empty?

        # soft, like the move it pays for: saved with the next
        # snapshot, never holding the player's output for a disk write.
        # Before, every step with a stamina cost was a hard change: a durable
        # commit, an fsync, and the mover's output held until it was done.
        exert(e[:actor], "move", scale: move_scale(e), partial: true, soft: true)
      rescue ValidationError => err
        Log.debug("rpg: movement cost for #{e[:actor].name}: #{err.message}")
      end

      private

      def one(entity, by: nil, reason: :changed, soft: nil, op_id: nil, &blk)
        soft = by.nil? && !entity.is_a?(Character) if soft.nil?
        atomic(by: by, reason: reason, soft: soft, op_id: op_id) { |a| blk.call(a.on(entity)) }
      end
    end
  end
end
