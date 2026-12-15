# frozen_string_literal: true

module YamiMUD
  module Territory
    # The territory system (engine.territories). One responsibility per module:
    #
    #   Store        territories, their state, where they are; persistence, history, audit
    #   Relations    membership, who acts for a controller, diplomacy
    #   Access       policies and their precedence; permits
    #   Claims       claiming, founding, boundaries, transfers, states
    #   Upkeep       upkeep, statistics, the treasury, the sweep
    #   Integration  movement, extraction, combat, commerce, rooms, prompts
    #   Views        what players and the Studio see
    #
    # Dormant without definitions (no pack or record mentions territory)
    # or with territory.enabled false: no command works, no policy applies,
    # nothing is saved. Removing the territory pack leaves a game exactly
    # as it was (docs/TERRITORY.md).
    class System
      include Store
      include Relations
      include Access
      include Claims
      include Upkeep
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
        @states = {}
        @global = { "seq" => 0, "diplomacy" => {} }
        @audit = []
        @holdings = {}
        @dormant = []
        @room_idx = {}
        @area_idx = {}
        @zone_idx = {}
        @at_cache = {}
      end

      def world = @engine.world
      def api = @engine.api
      def config(key, default = nil) = @engine.config["territory.#{key}"].then { |v| v.nil? ? default : v }
      def enabled? = @enabled
      def active? = @enabled && @running == true
      def policy(key) = @defs.policy[key.to_s]
      def now = @clock ? @clock.call : Time.now.to_f
      def dormant = @dormant.dup

      def active!
        raise ValidationError, "There are no territories in this world." unless active?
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
        @defs.problems.each { |p| Log.warn("territory: #{p}") }
        build_holdings! if @loaded
        Log.info("territory: #{@defs.ids(:territory).size} territories, #{@defs.ids(:type).size} types") if @enabled && !was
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
        build_holdings!
        catch_up_downtime!
        @running = true
        subscribe!
        register_commands!
        @engine.scheduler.every(policy("sweep").to_f, owner: :territory, name: "territory.sweep") { guarded("territory sweep") { sweep! } }
        guarded("territory sweep") { sweep! }
      end

      def stop
        @running = false
        @engine.scheduler.cancel_owner(:territory)
        unsubscribe!
      end

      def register_commands! = nil

      # -- the scripting API (api.territories) ------------------------------------------------------

      def territory(id) = holding(id)
      def territories_at(room) = at(room.is_a?(String) ? world.room(room) : room)
      def controller_of(id) = holding(id)&.controller
      def state_of(id) = holding(id)&.state
      def transitions(state) = Array(TRANSITIONS[state.to_s]).dup

      # Every territory a controller holds.
      def held_by(ctrl) = @holdings.values.select { |h| h.controller == ctrl.to_s }

      def stats_h
        { "enabled" => @enabled, "territories" => @holdings.size, "held" => @holdings.values.count(&:held?),
          "founded" => @holdings.values.count(&:founded?), "dormant" => @dormant.size, "types" => @defs.ids(:type).size,
          "indexed_rooms" => @room_idx.size, "indexed_areas" => @area_idx.size, "indexed_zones" => @zone_idx.size }
      end
    end
  end
end
