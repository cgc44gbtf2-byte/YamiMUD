# frozen_string_literal: true

module YamiMUD
  module Gear
    # engine.gear: the equipment, crafting and item set system. Dormant
    # (every item behaves as before 0.13.0) until a content pack declares
    # gear definitions. See docs/EQUIPMENT.md.
    class System
      include Equipment
      include Inventory
      include Crafting
      include Workshop
      include Loot
      include Market
      include Protocols
      include Uniques
      include Advancement
      include Resonance
      include Ranks
      include Ascension

      attr_reader :defs, :stats, :engine

      # Where crafting, loot, workshop and advancement/ascension
      # rolls take their seeds when no seed is given: nil (the default) is
      # the clock, as in play. Tests and simulations set a callable for
      # controlled, repeatable outcomes; chances themselves are unchanged.
      attr_accessor :seed_source

      def initialize(engine)
        @engine = engine
        @pack_ops = {}
        @pack_hooks = {}
        @defs = Registry.empty
        @enabled = false
        @stats = Hash.new(0)
        @pending_actors = {}.compare_by_identity
        init_protocols
        init_crafting
      end

      # ->(actor) { factor on the weight carried }, or nil
      attr_accessor :weight_hook

      def world = @engine.world
      def api = @engine.api
      def rpg = @engine.rpg
      def events = @engine.events
      def config(key, default = nil) = @engine.config["gear.#{key}"].then { |v| v.nil? ? default : v }
      def enabled? = @enabled
      def pack_enabled? = @pack_ops.any? { |_, ops| !ops.empty? }
      def policy(key) = @defs.policy[key.to_s]
      def now = rpg.now

      # -- definitions -------------------------------------------------------------------

      def pack_loaded(pack, ops, hooks)
        @pack_ops[pack] = ops
        @pack_hooks[pack] = hooks
      end

      def pack_unloaded(pack)
        @pack_ops.delete(pack)
        @pack_hooks.delete(pack)
      end

      def flat_ops(pack_ops = @pack_ops)
        rpg.ordered_packs(pack_ops.keys).flat_map { |p| pack_ops[p].map { |op| [p, op] } }
      end

      def merged_hooks(pack_hooks = @pack_hooks)
        out = PackDSL::HOOK_KINDS.to_h { |k| [k, []] }.merge(requirements: {}, conditions: {}, formulas: {}, ascension: {})
        rpg.ordered_packs(pack_hooks.keys).each do |p|
          pack_hooks[p].each { |k, v| v.is_a?(Hash) ? out[k].merge!(v) : out[k].concat(v) }
        end
        out
      end

      NO_HOOKS = [].freeze
      def property_rules = @defs.hooks[:property] || NO_HOOKS
      def capacity_rules = @defs.hooks[:capacity] || NO_HOOKS
      def craft_score_rules = @defs.hooks[:craft_score] || NO_HOOKS
      def requirement_types = @defs.hooks[:requirements] || {}
      def conditions = @defs.hooks[:conditions] || {}
      def formula_rules = @defs.hooks[:formulas] || {}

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
        was = @defs
        @defs = Registry.build(flat_ops, live_records, hooks: merged_hooks)
        @enabled = config("enabled", true) != false && pack_enabled? && !@defs.empty?
        @builder = ViewBuilder.new(self, @defs)
        @defs.problems.each { |p| Log.warn("gear: #{p}") }
        unless @defs.empty? && was.empty?
          Log.info("gear: #{@defs.ids(:category).size} item categories, #{@defs.ids(:slot).size} slots, " \
                   "#{@defs.ids(:material).size} materials, #{@defs.ids(:set).size} sets, #{@defs.ids(:recipe).size} recipes")
        end
        refresh_all_online if was.version != @defs.version && world && @started
        @defs
      end

      def definitions_changed! = rebuild!

      # The Studio's previews under other definitions (a draft): swapped in
      # for the block, on the one thread the game runs on; views made meanwhile
      # are of throwaway items, cached under the draft's own version.
      def with_defs(reg)
        was = @defs
        wb = @builder
        @defs = reg
        @builder = ViewBuilder.new(self, reg)
        yield
      ensure
        @defs = was
        @builder = wb
      end

      # -- item views (cached) ----------------------------------------------------------

      # The item's effective properties (Gear::View), cached on the item.
      # Item state keys that change what an item is. Items with none of them
      # (most items: fresh from a prototype, merely worn, owned or reserved)
      # share one view per prototype, so 100,000 such items cost one view
      # each per prototype instead of ~20 objects each.
      VIEW_KEYS = %w[o n dur dloss enh sock comp aff name advr spec].freeze # ("ld", loaded ammunition, changes no view)

      def view(item)
        pdata = item.proto_id && world&.prototype(item.proto_id)&.data
        if shareable?(item)
          c = (@shared_views ||= {})[item.proto_id]
          if c && c[0] == @defs.version && c[1].equal?(pdata) && c[2] == item.name
            @stats[:view_hits] += 1
            return c[3]
          end
          @stats[:view_builds] += 1
          v = (@builder ||= ViewBuilder.new(self, @defs)).build(item, pdata || {}, 0, shared: true)
          @shared_views[item.proto_id] = [@defs.version, pdata, item.name, v]
          item.remove_instance_variable(:@gear_view) if item.instance_variable_defined?(:@gear_view)
          return v
        end
        c = item.instance_variable_get(:@gear_view)
        if c && c[0] == @defs.version && c[1].equal?(pdata) && c[2] == item.gear_gen
          @stats[:view_hits] += 1
          return c[3]
        end
        @stats[:view_builds] += 1
        v = (@builder ||= ViewBuilder.new(self, @defs)).build(item, pdata || {})
        item.instance_variable_set(:@gear_view, [@defs.version, pdata, item.gear_gen, v])
        v
      end

      def shareable?(item)
        return false unless item.proto_id && property_rules.empty?

        g = item.gear
        g.nil? || VIEW_KEYS.none? { |k| g.key?(k) }
      end

      # Does this item take part in the system (a gear prototype or state)?
      def gear?(item)
        return false unless item.is_a?(Item)
        return true if item.gear

        p = item.proto_id && world&.prototype(item.proto_id)
        !p.nil? && p.data.key?("gear")
      end

      # Changes an item's state (Gear::ItemData.change) and what depends on it.
      def change_item(item, history: nil, &blk)
        ItemData.change(item, history: history, &blk)
        item_changed(item)
        item
      end

      # What depends on an item after it changed: what it gives (if worn)
      # and the holder's load (only if the encumbrance state moves).
      def item_changed(item)
        @engine.economy.coin_changed(item) if item.proto_id && @engine.economy.defs.coin?(item.proto_id)
        app = @engine.appearance
        app.fx_item_changed(item) if item["appearance"] && app&.respond_to?(:effects_on?) && app.effects_on? # (a temporary effect's timer)
        holder = carrier_of(item) or return
        inventory_changed(holder)
        if ItemData.worn?(item)
          refresh(holder)
        else
          encumbrance_check(holder)
          appearance_effects_check(holder) # (a carried item's effects: an advanced sword in the pack)
        end
      end

      # The actor carrying an item, through containers.
      def carrier_of(entity)
        node = entity.location
        while node
          return node if Gear.holder?(node)

          node = node.location
        end
        nil
      end

      # -- lifecycle --------------------------------------------------------------------

      # The world's transfer and spawn guards, and the unique-item registry
      # (loaded, or prototypes made world-unique since the last run scanned).
      def install_guards
        world.transfer_guard = enabled? ? method(:transfer_guard) : nil
        world.spawn_guard = enabled? ? method(:spawn_guard) : nil
        world.move_time_hook = enabled? && encumbrance_relevant? ? method(:move_time) : nil
        @engine.events.unsubscribe_owner(:gear_unique)
        return unless enabled?

        @uniques ? scan_new_uniques : load_uniques
        @engine.events.subscribe(:entity_spawned, owner: :gear_unique) { |e| claim_unique(e[:entity]) }
        @engine.events.subscribe(:entity_destroyed, owner: :gear_unique) { |e| entity_gone(e[:entity]) }
      end

      def start
        @engine.scheduler.cancel_owner(:gear)
        @engine.events.unsubscribe_owner(:gear)
        @started = true
        operations.load! # (1.0.0: operation ids already carried out)
        install_guards
        return unless enabled?

        ev = @engine.events
        ev.subscribe(:transferred, owner: :gear, priority: -20) { |e| transferred(e) }
        ev.subscribe(:entity_spawned, owner: :gear, priority: -20) { |e| spawned(e) }
        ev.subscribe(:entity_destroying, owner: :gear) { |e| destroying(e[:entity]) }
        ev.subscribe(:character_login, owner: :gear) do |e|
          refresh(e[:character])
          resume_jobs(e[:character], login: true)
          send_all(e[:session], force: true)
        end
        ev.subscribe(:character_reconnect, owner: :gear) { |e| send_all(e[:session], force: true) }
        # After a copyover: what is worn, and running jobs, carry on.
        ev.subscribe(:character_restored, owner: :gear) do |e|
          refresh(e[:character])
          resume_jobs(e[:character])
          send_all(e[:session], force: true) if e[:session]
        end
        ev.subscribe(:character_leaving, owner: :gear) { |e| interrupt_jobs(e[:character], "logout") }
        ev.subscribe(:actor_entered, owner: :gear) { |e| moved(e[:actor]) }
        ev.subscribe(:stat_changed, owner: :gear) { |e| requirements_may_have_changed(e[:entity]) }
        ev.subscribe(:before_move, owner: :gear, priority: -5) { |e| check_move(e) }
        ev.subscribe(:saving_all, owner: :gear) { save_rank_board(force: true) }
        @engine.scheduler.every(config("protocol_interval", 0.5).to_f.clamp(0.1, 10), owner: :gear, name: "gear updates") { flush_protocols }
        # Equipment modifiers are not saved (they are derived from what is
        # worn): actors loaded wearing something are refreshed once, a few
        # milliseconds' worth per tick so a large world boots at once and
        # stays responsive (players are refreshed as they log in).
        world.each_entity { |i| @pending_actors[i.location] = true if i.is_a?(Item) && i.gear && ItemData.worn?(i) && Gear.holder?(i.location) }
        @boot_refresh = @pending_actors.keys
        @pending_actors.clear
        # Until its turn comes, an actor is refreshed the moment anything
        # reads its statistics or equipment (rpg.before_read, state), so
        # nothing ever sees it without its equipment bonuses.
        @boot_refresh.each { |a| a.instance_variable_set(:@gear_pending, true) }
        rpg.before_read = method(:settle)
        unless @boot_refresh.empty?
          @engine.scheduler.every(0.05, owner: :gear, name: "equipment after boot") do |task|
            budget = now_mono + config("boot_refresh_ms", 8).to_f / 1000
            while (a = @boot_refresh.shift)
              refresh(a) if a.instance_variable_get(:@gear_pending)
              break if now_mono > budget
            end
            @engine.scheduler.cancel(task) if @boot_refresh.empty? && task
          end
        end
        resume_all_jobs
      end

      # Derives an actor's equipment bonuses now if it is still waiting for
      # its turn after boot.
      def settle(actor)
        return unless actor.instance_variable_get(:@gear_pending)

        actor.instance_variable_set(:@gear_pending, false)
        actor.world ? refresh(actor) : nil
      end

      def now_mono = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      def boot_refresh_pending = @boot_refresh&.size || 0

      def refresh_all_online
        world.players.each { |c| refresh(c) }
      end

      def summary
        { "enabled" => enabled?, "version" => @defs.version, "problems" => @defs.problems.size,
          "jobs" => @job_index.size, "stats" => @stats.dup }
      end

      def guarded(what, &) = rpg.guarded(what, &)
    end
  end
end
