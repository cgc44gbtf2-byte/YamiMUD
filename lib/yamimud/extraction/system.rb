# frozen_string_literal: true

module YamiMUD
  module Extraction
    # The extraction system (engine.extraction). One responsibility per module:
    #
    #   Store       deposits by place, their state, what characters know; persistence
    #   Regen       regeneration (worked out when looked at) and environmental effects
    #   Access      the world's permissions, ownership, licences and fees
    #   Discovery   visibility, surveying, prospecting, sharing, maps, estimates
    #   Extracting  timed projects, outcomes, delivery, hazards, byproducts
    #   Machines    automated extraction
    #   Views       how it looks, and the Extraction.* GMCP packages
    #
    # Dormant without definitions (no pack or record mentions extraction)
    # or with extraction.enabled false: no command works, nothing is saved
    # or changed. Removing the extraction pack leaves a game exactly as it
    # was (docs/EXTRACTION.md).
    class System
      include Store
      include Regen
      include Access
      include Discovery
      include Extracting
      include Machines
      include Views

      attr_reader :defs, :stats, :engine
      attr_writer :clock, :rng

      def initialize(engine)
        @engine = engine
        @pack_ops = {}
        @pack_hooks = {}
        @defs = Registry.empty
        @enabled = false
        @started = false
        @stats = Hash.new(0)
        @states = {}
        @state_shard = {}
        @queued_shards = Set.new
        @people = {}
        @projects = {}
        @running = Set.new
        @deps = {}
        @obj_deps = {}
        @by_room = Hash.new { |h, k| h[k] = [] }
        @by_area = Hash.new { |h, k| h[k] = [] }
        @seq = 0
        @log = []
      end

      def world = @engine.world
      def api = @engine.api
      def config(key, default = nil) = @engine.config["extraction.#{key}"].then { |v| v.nil? ? default : v }
      def enabled? = @enabled
      def active? = @enabled && @running_flag == true
      def policy(key) = @defs.policy[key.to_s]
      def now = @clock ? @clock.call : Time.now.to_f
      def rng = (@rng ||= Random.new)

      def active!
        raise ValidationError, "There is nothing to extract in this world." unless active?
      end

      def publish(name, **payload) = @engine.events.publish(name, **payload)

      def guarded(what)
        yield
      rescue StandardError, ScriptError => e
        Log.exception(e, what)
        nil
      end

      # -- definitions -----------------------------------------------------------------------------

      def pack_loaded(pack, ops, hooks)
        @pack_ops[pack] = ops
        @pack_hooks[pack] = hooks
      end

      def pack_unloaded(pack)
        @pack_ops.delete(pack)
        @pack_hooks.delete(pack)
      end

      def flat_ops(pack_ops = @pack_ops)
        @engine.rpg.ordered_packs(pack_ops.keys).flat_map { |p| pack_ops[p].map { |op| [p, op] } }
      end

      def merged_hooks(pack_hooks = @pack_hooks)
        out = Registry::HOOK_KINDS.to_h { |k| [k, {}] }
        @engine.rpg.ordered_packs(pack_hooks.keys).each { |p| pack_hooks[p].each { |k, v| out[k]&.merge!(v) } }
        out
      end

      # Global records, and the deposits in areas' own records.
      def live_records
        return {} unless world

        area = world.areas.each_value.each_with_object({}) do |a, h|
          recs = a.respond_to?(:records) && a.records.is_a?(Hash) && a.records["extraction_deposit"]
          h[a.key] = recs if recs.is_a?(Hash) && !recs.empty?
        end
        area.empty? ? world.geography.records : world.geography.records.merge(Registry::AREA_DEPOSITS => area)
      end

      def check_pack(name, ops, hooks)
        before = Registry.build(flat_ops(@pack_ops.except(name)), {}, hooks: merged_hooks(@pack_hooks.except(name))).problems
        after = Registry.build(flat_ops(@pack_ops.merge(name => ops)), {}, hooks: merged_hooks(@pack_hooks.merge(name => hooks))).problems
        after - before
      end

      def check_records(records)
        base = Registry.build(flat_ops, {}, hooks: merged_hooks).problems
        Registry.build(flat_ops, records, hooks: merged_hooks).problems - base
      end

      def rebuild!
        was = @enabled
        @defs = Registry.build(flat_ops, live_records, hooks: merged_hooks)
        @enabled = config("enabled", true) != false && policy("enabled") != false && !@defs.empty?
        @defs.problems.each { |p| Log.warn("extraction: #{p}") }
        index_deposits!
        Log.info("extraction: #{@deps.size} deposits, #{@defs.ids(:resource).size} resources") if @enabled && !was
        if @started
          @enabled ? start : stop
        end
        @defs
      end

      def definitions_changed! = rebuild!

      # Previews (Studio) against other definitions.
      def with_defs(defs)
        was = @defs
        @defs = defs
        yield
      ensure
        @defs = was
      end

      # -- running ---------------------------------------------------------------------------------

      def start
        stop if @running_flag
        @started = true
        return unless @enabled

        unless @loaded
          load_states!
          @loaded = true
        end
        @states.each { |id, s| @deps[id]&.state = s }
        @running_flag = true
        find_running_machines!
        subscribe!
        register_commands!
        ensure_machine_tick
        world&.players&.each { |c| protocol_dirty(c) }
      end

      def stop
        @running_flag = false
        @engine.scheduler.cancel_owner(:extraction)
        @engine.events.unsubscribe_owner(:extraction)
        @machine_task = nil
        @projects.each_value { |p| p.task&.cancel! }
        @projects.clear
        unregister_commands!
      end

      def subscribe!
        ev = @engine.events
        o = :extraction
        ev.subscribe(:after_move, owner: o) do |e|
          a = e[:actor]
          guarded("extraction move") do
            (p = project_of(a)) && a.room&.id != p.room && interrupt(a, "you moved away")
            send_deposits(a) if a.is_a?(Character)
          end
        end
        ev.subscribe(:combat_started, owner: o) do |e|
          guarded("extraction combat") { combatants(e[:engagement]).each { |a| interrupt(a, "you are in a fight") } }
        end
        %i[character_logout character_linkdead].each do |n|
          ev.subscribe(n, owner: o) { |e| guarded("extraction logout") { stop_project(e[:character], reason: :disconnected, quiet: true) } }
        end
        ev.subscribe(:character_login, owner: o) { |e| guarded("extraction login") { resume(e[:character], copyover: false) } }
        ev.subscribe(:character_restored, owner: o) { |e| guarded("extraction restore") { resume(e[:character], copyover: true) } }
        ev.subscribe(:entity_destroyed, owner: o) do |e|
          ent = e[:entity]
          guarded("extraction destroyed") do
            next unless ent.is_a?(Item)

            forget_object(ent) if item_deposit_data(ent)
            @running.delete(ent.id)
          end
        end
      end

      def combatants(eng)
        return [] unless eng.respond_to?(:members)

        m = eng.members
        list = m.respond_to?(:values) ? m.values : Array(m)
        list.map { |x| x.respond_to?(:actor) ? x.actor : x }.select { |a| a.respond_to?(:id) }
      end

      # Activity commands come from content (extraction_activity command:
      # and aliases:). Each is registered over any command of the same name
      # (the 0.9.0 `gather`), which keeps what isn't about deposits.
      def register_commands!
        r = @engine.respond_to?(:commands) && @engine.commands or return
        unregister_commands!
        names = {}
        @defs.all(:activity).each_value do |a|
          next unless a["command"]

          (names[a["command"]] ||= { aliases: [], help: [] })[:help] << "#{a.name}#{a['help'] ? ": #{a['help']}" : ''}"
          names[a["command"]][:aliases] |= Array(a["aliases"])
        end
        names.each do |name, info|
          shared = r.find(name)
          shared = nil if shared&.owner == :extraction
          extra = shared ? " Anything else goes to '#{shared.usage || shared.name}'." : ""
          r.register(name, override: true, owner: :extraction, aliases: info[:aliases], priority: 0, category: "extraction",
                           usage: "#{name} [<deposit>] [x<times>]", help: "#{info[:help].join('; ')}.#{extra}") do |ctx|
            Commands::Builtin::ExtractionCommands.activity(ctx, name, shared)
          end
        end
        @commands_registered = names.keys
      end

      def unregister_commands!
        r = @engine.respond_to?(:commands) && @engine.commands or return
        r.unregister_owner(:extraction)
        @commands_registered = []
      end

      # -- for other systems (api.extraction) -------------------------------------------------------

      def deposit(id) = deposit_by_id(id)
      def deposits_here(room) = deposits_in(room)

      # What is left (worked out to now).
      def quantity(id)
        dep = deposit_by_id(id) or return nil
        settle(dep)
        dep.remaining
      end

      # Takes units out of a deposit for a system of its own (a quest, an
      # NPC, a construction site): no items, the same accounting.
      def withdraw(id, units, by: "api")
        dep = deposit_by_id(id) or raise ValidationError, "no deposit #{id}"
        settle(dep)
        n = [units.to_f.floor, dep.remaining.floor].min
        consume!(dep, n, by: by) if n.positive?
        n
      end

      # Puts units back (restoration by another system).
      def restore(id, units, by: "api")
        dep = deposit_by_id(id) or raise ValidationError, "no deposit #{id}"
        s = state!(dep)
        settle(dep)
        add = [[units.to_f, dep.capacity - s.q].min, 0].max
        s.q += add
        s.in += add
        environment_effects(dep)
        dirty_deposit!(dep)
        publish(:deposit_restored, character: by, deposit: dep.id, amount: add)
        add
      end

      def stats_h
        { "enabled" => @enabled, "deposits" => @deps.size, "states" => @states.size, "projects" => @projects.size,
          "machines_running" => @running.size, "extracted" => @stats[:extracted].round(2), "resources" => @defs.ids(:resource).size }
      end

      # -- staff ----------------------------------------------------------------------------------

      def log(by, action, deposit: nil, why: nil)
        entry = { "t" => now.round, "by" => by.to_s, "action" => action.to_s, "deposit" => deposit, "why" => why&.to_s&.slice(0, 200) }.compact
        @log << entry
        @log.shift while @log.size > policy("log_size").to_i
        Log.audit("EXTRACTION #{action} #{deposit} by #{by}#{why ? " (#{why})" : ''}")
        world&.queue_write("extraction/log.json", -> { { "format" => 1, "log" => @log } })
        publish(:extraction_admin, by: by.to_s, action: action.to_s, deposit: deposit)
        entry
      end

      def admin_log(n = 100) = @log.last(n.to_i).reverse

      # quantity:, reset:, regenerate:, exhaust:, clear_effects:
      def admin(by, id, action, value = nil, why: nil)
        dep = deposit_by_id(id) or raise ValidationError, "no deposit #{id}"
        s = state!(dep)
        settle(dep)
        case action.to_s
        when "set"
          q = Extraction.num!(value, "quantity", min: 0, max: dep.capacity)
          s.q = q
          s.x = false if q >= 1
        when "reset"
          s.q = (dep["initial"] || dep.capacity).to_f.clamp(0.0, dep.capacity)
          s.x = false
          s.deg = 0.0
          s.c = 0.0
        when "refill" then s.q = dep.capacity
        when "exhaust"
          s.q = 0.0
          s.x = true if dep.kind == "exhaustible"
        when "clear_effects"
          s.fx.dup.each do |key|
            e = Array(dep["effects"]).find { |x| x["condition"].to_s == key } || {}
            apply_effect(dep, e, false) if e["condition"]
          end
          s.fx.clear
          s.deg = 0.0
        else raise ValidationError, "action: set, reset, refill, exhaust or clear_effects"
        end
        s.t = now
        environment_effects(dep)
        dirty_deposit!(dep)
        log(by, action, deposit: dep.id, why: why || (value && "quantity #{value}"))
        dep
      end

      # -- simulation (Studio) -----------------------------------------------------------------------

      # Outcomes of `trials` cycles for given numbers, without touching any
      # deposit: success, criticals, units, quality and time.
      def simulate(activity:, deposit:, skill: 0, power: 1, efficiency: 1, rank: 0, speed: 1, trials: 200, seed: 1)
        act = @defs.activity(activity) or raise ValidationError, "no activity #{activity}"
        dep = deposit.is_a?(Deposit) ? deposit : deposit_by_id(deposit)
        dep ||= (t = @defs.deposit_type(deposit)) && Deposit.new("sim", merged_spec(t.data.merge("type" => t.id)), [:area, "sim"], "_sim")
        raise ValidationError, "no deposit or deposit type #{deposit}" unless dep

        pairs = eligible_resources(act, dep)
        raise ValidationError, "#{act.name} takes nothing from #{dep.name}" if pairs.empty?

        was_rng = @rng
        @rng = Random.new(seed.to_i)
        tool = [nil, { "rank" => rank.to_f, "tags" => [], "extraction" => { "power" => power.to_f, "efficiency" => efficiency.to_f } }, nil]
        stat = { skill: skill.to_f }
        res_out = Hash.new(0)
        qual = Hash.new(0)
        units = []
        ok = crits = 0
        trials.to_i.clamp(1, 10_000).times do
          res = pick_weighted(pairs)
          vals = sim_values(act, dep, res, tool, stat[:skill])
          next unless rng.rand < vals["chance"]

          ok += 1
          crit = rng.rand < vals["crit"]
          crits += 1 if crit
          n = [round_random(vals["amount"] * (crit ? policy("crit_multiplier").to_f : 1)), 1].max
          units << n
          res_out[res.id] += n
          q = roll_quality(dep, res, vals["quality_shift"] + (crit ? 1 : 0))
          qual[q&.id || "-"] += n
        end
        secs = (act["seconds"] || policy("seconds")).to_f / [speed.to_f, 0.05].max *
               (1 + ([dep["difficulty"].to_f + act["difficulty"].to_f - skill.to_f, 0].max / 200.0))
        total = units.sum
        { "trials" => trials.to_i, "success" => ok, "critical" => crits, "units" => total,
          "per_cycle" => (total.to_f / trials.to_i).round(3), "per_success" => units.empty? ? 0 : (total.to_f / units.size).round(3),
          "seconds" => secs.round(2), "per_hour" => secs.positive? ? (total.to_f / trials.to_i * 3600 / secs).round(1) : nil,
          "resources" => res_out, "qualities" => qual, "cycles_to_empty" => total.positive? ? (dep.capacity / (total.to_f / trials.to_i)).ceil : nil }
      ensure
        @rng = was_rng
      end

      def sim_values(act, dep, res, tool, skill)
        x = tool[1]["extraction"]
        diff = dep["difficulty"].to_f + res["difficulty"].to_f + act["difficulty"].to_f
        p = policy("base_chance").to_f + ((skill - diff) / 100.0) + ((x["power"].to_f - 1) * 0.1) + (tool[1]["rank"].to_f * 0.02)
        lo, hi = Array(res["yield"] || [1, 1]).map(&:to_f)
        amount = (lo + (rng.rand * (hi - lo))) * x["efficiency"].to_f * (1 + ([skill - diff, 0].max / 200.0 * policy("skill_yield").to_f))
        { "chance" => p.clamp(policy("min_chance").to_f, policy("max_chance").to_f),
          "crit" => (policy("crit_chance").to_f + ([skill - diff, 0].max / 400.0)).clamp(0.0, 0.5),
          "amount" => amount, "quality_shift" => ((skill - diff) / policy("quality_skill").to_f) + (tool[1]["rank"].to_f * 0.5) }
      end

      # Every deposit's state, for monitoring (staff).
      def monitor(area: nil)
        all = @deps.values + @obj_deps.values
        all = all.select { |d| d.shard == area.to_s } if area
        all.map do |d|
          settle(d)
          s = d.state
          { "id" => d.id, "name" => d.name, "type" => d["type"], "place" => d.place.join(":"), "kind" => d.kind,
            "visibility" => d.visibility, "quantity" => d.remaining.round(2), "capacity" => d.capacity,
            "fraction" => d.fraction.round(4), "degradation" => s&.deg.to_f.round(4), "effects" => s ? s.fx : [],
            "exhausted" => d.exhausted?, "extracted" => s&.out.to_f.round(2), "regenerated" => s&.in.to_f.round(2),
            "extractions" => s&.n.to_i, "working" => extractors_on(d), "regen" => regen_model(d) }
        end
      end
    end
  end
end
