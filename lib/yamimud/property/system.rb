# frozen_string_literal: true

module YamiMUD
  module Property
    # The property system (engine.properties). One responsibility per module:
    #
    #   Store        properties, their state, where they are; persistence, history, audit
    #   Access       owners, roles, permissions, keys, codes, guests
    #   Market       buying, listings, offers, auctions, transfers, grants
    #   Leasing      leases, rent, eviction, belongings held for their owners
    #   Furnishing   furniture and storage
    #   Remodel      remodelling, extensions, tiers
    #   Upkeep       taxes, maintenance, services, the account, the sweep
    #   Integration  movement, items, doors, crafting, extraction, businesses, rooms
    #   Views        what players and the Studio see; validation, repair, deletion
    #
    # Dormant without definitions (no pack or record mentions property) or
    # with property.enabled false: no command works, no permission applies,
    # nothing is saved (docs/PROPERTY.md).
    class System
      include Store
      include Access
      include Market
      include Leasing
      include Furnishing
      include Remodel
      include Upkeep
      include Integration
      include Views
      include Transactions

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
        @global = { "held" => {} }
        @audit = []
        @estates = {}
        @room_idx = {}
      end

      def world = @engine.world
      def api = @engine.api
      def config(key, default = nil) = @engine.config["property.#{key}"].then { |v| v.nil? ? default : v }
      def enabled? = @enabled
      def active? = @enabled && @running == true
      def policy(key) = @defs.policy[key.to_s]
      def now = @clock ? @clock.call : Time.now.to_f

      def active!
        raise ValidationError, "There is no property in this world." unless active?
      end


      def guarded(what)
        yield
      rescue StandardError, ScriptError => e
        Log.exception(e, what)
        nil
      end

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
        @defs.problems.each { |p| Log.warn("property: #{p}") }
        build_estates! if @loaded
        Log.info("property: #{@defs.ids(:property).size} properties, #{@defs.ids(:type).size} types") if @enabled && !was
        if @started
          @enabled ? start : stop
        end
        @defs
      end

      def definitions_changed! = rebuild!

      def start
        stop if @running
        @started = true
        subscribe_held! # (held belongings stay protected even while properties are off)
        return unless @enabled

        unless @loaded
          load_states!
          @loaded = true
        end
        build_estates!
        catch_up_downtime!
        @running = true
        subscribe!
        @engine.scheduler.every(policy("sweep").to_f, owner: :property, name: "property.sweep") { guarded("property sweep") { sweep! } }
        guarded("property sweep") { sweep! }
      end

      def stop
        @running = false
        @engine.scheduler.cancel_owner(:property)
        unsubscribe!
      end

      # -- the scripting API (api.properties) --------------------------------------------------------

      def property(id) = estate(id)
      def property_at(room) = at(room)
      def owners_of(id) = estate(id)&.owners || {}
      def owned_by(ref) = estates.select { |p| p.owners.key?(ref.to_s) }
      def owns?(c, id) = (p = estate(id)) ? share_of(c, p).positive? : false

      def stats_h
        { "enabled" => @enabled, "properties" => @estates.size, "owned" => estates.count(&:owned?), "leased" => estates.count(&:leased?),
          "for_sale" => estates.count { |p| asking(p) }, "auctions" => estates.count { |p| p.st["auction"] }, "indexed_rooms" => @room_idx.size,
          "held_for" => @global["held"].size }
      end
    end
  end
end
