# frozen_string_literal: true

module YamiMUD
  module Warfare
    # The warfare system (engine.warfare). One responsibility per module:
    #
    #   Store          persistence, history, audit
    #   Organizations  factions, members, ranks, recruitment, treasury, headquarters
    #   Diplomacy      states between factions, proposals, treaties
    #   Wars           declarations, phases, sides, victory, surrender, endings
    #   Objectives     capture, siege, repair, territory capture, construction hooks
    #   Contribution   what each participant did, anti-farming, eligibility, rankings
    #   Logistics      supplies, depots, upkeep, shortages
    #   Forces         NPC garrisons, patrols, assaults, retreat, targeting
    #   Outcomes       rewards and consequences
    #   Integration    territory, combat, movement, sessions, GMCP
    #   Views          what players, GMCP and the Studio see
    #
    # Dormant without definitions (no pack or record declares warfare) or
    # with warfare.enabled false: no command works, nothing is saved, and
    # the territory and combat systems behave exactly as without it.
    class System
      include Store
      include Organizations
      include Diplomacy
      include Wars
      include Objectives
      include Contribution
      include Logistics
      include Forces
      include Outcomes
      include Integration
      include Views

      attr_reader :defs, :engine
      attr_writer :clock

      def initialize(engine)
        @engine = engine
        @pack_ops = {}
        @pack_hooks = {}
        @defs = Registry.empty
        @enabled = false
        @started = false
        @factions = {}
        @wars = {}
        @state = { "seq" => 0, "diplomacy" => {}, "proposals" => {}, "cooldowns" => {}, "objectives" => {}, "units" => {} }
        @history = []
        @audit = []
        @member_idx = Hash.new { |h, k| h[k] = [] }
        @obj_rooms = {}
        @gone = {}
        @proto_dirty = Set.new
        @acting = {}
        @ticks = 0
      end

      def world = @engine.world
      def api = @engine.api
      def territories = @engine.territories
      def config(key, default = nil) = @engine.config["warfare.#{key}"].then { |v| v.nil? ? default : v }
      def enabled? = @enabled
      def active? = @enabled && @running == true
      def policy(key) = @defs.policy[key.to_s]
      def protection(key) = policy("protection")[key.to_s]
      def now = @clock ? @clock.call : Time.now.to_f
      def publish(name, **payload) = @engine.events.publish(name, **payload)

      def active!
        raise ValidationError, "There is no warfare in this world." unless active?
      end

      def guarded(what)
        yield
      rescue StandardError, ScriptError => e
        Log.exception(e, what)
        nil
      end

      def role_of(c) = territories.role_of(c)

      def staff?(c)
        c.is_a?(Character) && Permissions.rank(role_of(c).to_s) >= Permissions.rank(policy("staff_role").to_s)
      end

      # Who is in the game, by id (worked out once per tick while one runs).
      def online_index
        return @tick_online if @tick_online

        world ? world.players.to_h { |p| [p.id, p] } : {}
      end

      def online(cid) = online_index[cid.to_s]

      def tell(c, text)
        Presentation::Categories.about("faction") { c.send_text(text) } if c.respond_to?(:send_text)
      end

      # The first refusal a pack's hooks give (a String; false means no).
      def hook_refusal(kind, a, b, what, only: nil)
        hooks = @defs.hooks[kind] || {}
        hooks = hooks.slice(only) if only
        hooks.each do |id, hook|
          v = guarded("warfare #{kind} #{id}") { hook.call(a, b, what, api) }
          return v if v.is_a?(String)
          return "That isn't allowed (#{id})." if v == false
        end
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

      def live_records = world ? world.geography.records : {}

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
        @defs.problems.each { |p| Log.warn("warfare: #{p}") }
        reindex_objectives!
        @paths = {}
        Log.info("warfare: #{@defs.ids(:faction).size} factions, #{@defs.ids(:rule).size} war rules, #{@defs.ids(:objective).size} objectives") if @enabled && !was
        if @started
          @enabled ? start : stop
        end
        @defs
      end

      def definitions_changed! = rebuild!

      def with_defs(defs)
        was = @defs
        @defs = defs
        yield
      ensure
        @defs = was
      end

      # -- running ---------------------------------------------------------------------------------

      def start
        stop if @running
        @started = true
        return unless @enabled

        unless @loaded
          load_states!
          @loaded = true
        end
        sync_content_factions!
        reindex_objectives!
        @running = true
        @last_tick = now
        subscribe!
        @engine.scheduler.every(policy("tick").to_f, owner: :warfare, name: "warfare.tick") { guarded("warfare tick") { tick! } }
      end

      def stop
        @running = false
        @engine.scheduler.cancel_owner(:warfare)
        unsubscribe!
      end

      # Everything that moves with time: diplomacy lapsing, wars' phases
      # and victories, objectives, supplies, NPC forces, reparations; only
      # wars in progress and their objectives are looked at.
      def tick!
        return unless active?

        tick_body!
      ensure
        @tick_online = nil
        @tick_sides = nil
        @tick_counts = nil
      end

      def tick_body!

        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        t = now
        dt = (t - (@last_tick || t)).clamp(0.0, policy("tick").to_f * 3)
        @last_tick = t
        @tick_online = online_index
        @tick_sides = {}
        @tick_counts = {}
        diplomacy_tick!
        live_wars.each do |w|
          guarded("warfare war #{w['id']}") do
            war_tick!(w)
            next unless live_war?(w)

            objectives_tick!(w, dt)
            pending_territories_tick!(w)
            war_tick!(w) # (victory as soon as it is earned)
          end
        end
        guarded("warfare logistics") { logistics_tick!(dt) }
        guarded("warfare forces") { forces_tick!(dt) }
        guarded("warfare reparations") { reparations_tick! }
        guarded("warfare settlements") { settle_pending! }
        guarded("warfare pending rewards") { retry_pending_online! } if (@ticks % 12).zero?
        flush_protocols!
        @tick_online = nil
        @ticks += 1
        @last_tick_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000).round(3)
      end

      # Staff: validation of what is in force (definitions and live state).
      def validate
        out = @defs.problems.map { |p| { "level" => "error", "text" => p } }
        (@defs.all(:objective).values + structure_defs).each do |d|
          out << { "level" => "error", "text" => "war_objective #{d.id}: room #{d['room']} doesn't exist" } unless world&.room(d["room"].to_s)
          if d["territory"] && territories.active? && !territories.holding(d["territory"].to_s)
            out << { "level" => "warning", "text" => "war_objective #{d.id}: territory #{d['territory']} doesn't exist" }
          end
          if d["exit"] && (r = world&.room(d["room"].to_s)) && !r.exits.key?(d["exit"].to_s) && !r.exits.values.any? { |x| x.direction.to_s == d["exit"].to_s }
            out << { "level" => "warning", "text" => "war_objective #{d.id}: no exit #{d['exit']} in #{d['room']}" }
          end
          g = d["garrison"]
          out << { "level" => "error", "text" => "war_objective #{d.id}: garrison prototype #{g['proto']} doesn't exist" } if g && !world&.prototype(g["proto"].to_s)
        end
        @defs.all(:supply).each_value do |s|
          (s["items"] || {}).each_key { |ref| out << { "level" => "warning", "text" => "war_supply #{s.id}: no prototype #{ref}" } unless world&.prototype(ref) }
        end
        @factions.each_value do |f|
          next if f["dissolved"]

          f["members"].each { |cid, m| out << { "level" => "warning", "text" => "#{f['id']}: #{m['name']} has no rank" } unless rank_def(f, m["rank"]) }
          out << { "level" => "warning", "text" => "#{f['id']}: player faction without a leader" } if f["origin"] == "player" && !f["members"].empty? && !f["leader"]
        end
        out
      end

      # The Studio's simulation: how long a capture would take under given
      # numbers, with this world's formulas (nothing changes).
      def simulate(objective_id, attackers: 1, defenders_online: 0, durability: nil, supplied: true, stability: nil, seconds: 3600)
        d = objective_def(objective_id) or raise ValidationError, "There is no objective #{objective_id}."
        w = live_wars.find { |x| Array(x["objectives"]).include?(d.id) } ||
            { "id" => "sim", "rule" => policy("default_rule") || default_rule.id, "sides" => { "attackers" => { "leader" => "a", "factions" => ["a"] }, "defenders" => { "leader" => "d", "factions" => ["d"] } } }
        st = { "durability" => (durability || d["durability"]).to_i, "max" => d["durability"].to_i }
        rule = rule_of(w)
        cap = rule["capture"] || {}
        base = 1.0 / [d["capture_seconds"].to_f, 1.0].max
        f = 1.0
        f *= [1.0 + (cap.fetch("presence", 0.25).to_f * (attackers.to_i - 1)), 1.0 + cap.fetch("presence", 0.25).to_f * 4].min if attackers.to_i > 1
        f *= 0.5 if st["max"].positive? && st["durability"].positive? && cap.fetch("structures", true)
        f *= logistics_factor(supplied) if cap.fetch("supply", true)
        if stability && cap.fetch("stability", true)
          max = territories.policy("stat_max").to_f
          f *= (1.5 - (stability.to_f / max)).clamp(0.5, 1.5)
        end
        f *= Math.sqrt((defenders_online.to_f + 1) / (attackers.to_f + 1)).clamp(0.5, 1.5) if protection("imbalance")
        rate = base * f
        offline = protection("offline") && defenders_online.to_i.zero? && d["owner"] && !faction(d["owner"])&.[]("npc")
        blocked = []
        blocked << "offline protection: no defender online" if offline
        blocked << "the structure must be breached first" if Array(d["requires"]).include?("combat") && st["durability"].positive?
        secs = rate.positive? && blocked.empty? ? (1.0 / rate) : nil
        { "objective" => d.id, "rate_per_second" => rate.round(6), "seconds_to_capture" => secs&.round(1),
          "captured_within" => secs ? secs <= seconds.to_f : false, "factor" => f.round(3), "blocked" => blocked }
      end
    end
  end
end
