# frozen_string_literal: true

module YamiMUD
  module Companions
    # The companion system (engine.companions). One responsibility per
    # module:
    #
    #   Core          definitions, index of owners, data, requirements, costs, events
    #   Ownership     owners, limits, binding, transfers, release, temporary control
    #   Acquisition   taming, capture, hatching, purchase, recruiting, quests, admin
    #   Care          needs that fall with time (lazily), feeding, maintenance
    #   Bonding       bond, milestones and what they unlock
    #   Progression   experience, levels, growth, training, abilities, mastery
    #   Evolution     evolution, rebirth, ascension, fusion, augmentation, breeding
    #   Behavior      modes, following, commands, scouting, patrols, combat assistance
    #   Summoning     temporary companions, upkeep, expiry
    #   Synchronization  bonded empowerment for a while
    #   Recovery      defeat outcomes and recovery
    #   Storage       stables, kennels, hangars; stowing while the owner is away
    #   Protocol      Companion.* GMCP
    #
    # Companions are world entities (NPCs, and mounts through the vehicle
    # system), saved with the world as every NPC is; their companion data
    # (entity.companion_data) is the authority on ownership and progress. An
    # owner keeps no copy: the index of who owns what is built from the world.
    class System
      include Core
      include Ownership
      include Acquisition
      include Care
      include Bonding
      include Progression
      include Evolution
      include Behavior
      include Summoning
      include Synchronization
      include Recovery
      include Storage
      include Protocol

      attr_reader :defs, :stats, :engine
      attr_writer :rng

      def initialize(engine)
        @engine = engine
        @pack_ops = {}
        @pack_hooks = {}
        @defs = Registry.empty
        @enabled = false
        @stats = Hash.new(0)
        @by_owner = Hash.new { |h, k| h[k] = {} }
        @offers = {}
        @attempts = {}.compare_by_identity
        @started = false
      end

      def world = @engine.world
      def rpg = @engine.rpg
      def gear = @engine.gear
      def combat = @engine.combat
      def eco = @engine.economy
      def config(key, default = nil) = @engine.config["companions.#{key}"].then { |v| v.nil? ? default : v }
      def enabled? = @enabled
      def active? = @enabled
      def policy(key) = @defs.policy[key.to_s]

      # Room flags companions read: the stations crafted and manufactured
      # companions are made at (Building::Validator.room_flags).
      def room_flags
        @defs.all(:acquisition).values.filter_map { |a| a["station"] if %w[craft manufacture].include?(a["method"].to_s) }.uniq
      end
      def wall_now = @engine.rpg.now.to_f
      def rng = (@rng ||= Random.new)

      # -- definitions -------------------------------------------------------------------------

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
        out = { growth_rules: {}, conditions: {} }
        @engine.rpg.ordered_packs(pack_hooks.keys).each { |p| pack_hooks[p].each { |k, v| out[k].merge!(v) } }
        out
      end

      def live_records = world ? world.geography.records : {}

      def check_pack(name, ops, hooks)
        before = Registry.build(flat_ops(@pack_ops.except(name)), {}).problems
        after = Registry.build(flat_ops(@pack_ops.merge(name => ops)), {}, hooks: merged_hooks(@pack_hooks.merge(name => hooks))).problems
        after - before
      end

      def check_records(records)
        base = Registry.build(flat_ops, {}).problems
        Registry.build(flat_ops, records).problems - base
      end

      def rebuild!
        @defs = Registry.build(flat_ops, live_records, hooks: merged_hooks)
        @enabled = config("enabled", true) != false && policy("enabled") != false && !@defs.empty?
        @defs.problems.each { |p| Log.warn("companions: #{p}") }
        Log.info("companions: #{@defs.ids(:template).size} templates, #{@defs.ids(:category).size} categories") unless @defs.empty?
        start if @started && world
        @defs
      end

      def definitions_changed! = rebuild!

      # Previews (Studio) against draft definitions.
      def with_defs(defs)
        was = @defs
        @defs = defs
        yield
      ensure
        @defs = was
      end

      # -- lifecycle -----------------------------------------------------------------------------

      def start
        @engine.scheduler.cancel_owner(:companions)
        @engine.events.unsubscribe_owner(:companions)
        @started = true
        @timers&.clear
        combat.remove_extension(@combat_ext) if @combat_ext
        @combat_ext = nil
        return unless active?

        @combat_ext = CombatLink.new(self)
        combat.extend_with(@combat_ext) if combat.enabled?
        reindex!
        subscribe!
        restore_timers!
        start_protocol
      end

      def subscribe!
        ev = @engine.events
        ev.subscribe(:character_login, owner: :companions) { |e| owner_arrived(e[:character]) }
        ev.subscribe(:character_restored, owner: :companions) { |e| owner_arrived(e[:character]) }
        ev.subscribe(:character_leaving, owner: :companions) { |e| owner_leaving(e[:character]) }
        ev.subscribe(:after_move, owner: :companions) { |e| owner_moved(e[:actor], e[:from], e[:exit]) }
        ev.subscribe(:vehicle_moved, owner: :companions) { |e| owners_carried(e[:vehicle], e[:from], e[:direction]) }
        ev.subscribe(:combat_hostility, owner: :companions) { |e| hostility(e[:attacker], e[:target]) }
        ev.subscribe(:combat_character_defeated, owner: :companions) { |e| defeated_someone(e[:entity], e[:by], e[:defeat]) }
        ev.subscribe(:combat_action_completed, owner: :companions) { |e| practiced(e[:actor], e[:act]) }
        ev.subscribe(:entity_destroyed, owner: :companions) { |e| destroyed(e[:entity]) }
        ev.subscribe(:combat_character_recovered, owner: :companions) { |e| recovered_in_combat(e[:entity]) }
      end

      def stats_h = @stats.dup
    end
  end
end
