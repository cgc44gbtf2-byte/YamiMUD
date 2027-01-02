# frozen_string_literal: true

module YamiMUD
  module Environs
    # engine.environs: environments, exposure, getting about in water, air and
    # space, hulls and life support (docs/ENVIRONMENTS.md).
    #
    #   Places        what a room or compartment is like
    #   Body          what someone and their equipment bring
    #   Capabilities  how they can move there (World::Movement asks)
    #   Exposure      what a place does to them
    #   Motion        falling, sinking, rising, drifting
    #   Vessels       hulls, breaches, water, sinking, anchors, ballast
    #   Support       life support, bulkheads, airlocks, a vessel's own time
    #   Drives        jumps
    #   CombatLink    weapons under water and without weight
    #   Links         companions, extraction, construction, maps
    #   Views         words and GMCP
    #   Apart         older areas that stay as they were
    #
    # Dormant without definitions: nothing is asked, no timer runs, moving
    # costs one comparison more.
    class System
      include Places
      include Body
      include Capabilities
      include Exposure
      include Motion
      include Vessels
      include Support
      include Drives
      include CombatLink
      include Links
      include Views
      include Apart

      OWNER = :environs

      attr_reader :engine, :defs, :tracks
      attr_writer :clock

      def initialize(engine)
        @engine = engine
        @defs = Registry.new(nil, nil)
        @active = false
        @still = {}
        @plain = {}
        @ground = {}
        @turn = 0.0
        @candidates = {}
        @outfits = {}.compare_by_identity
        @tracks = {}.compare_by_identity
        @ships = {}.compare_by_identity
        @ship_last = {}.compare_by_identity
        @ship_told = {}.compare_by_identity
        @jumps = {}.compare_by_identity
        @marked = {}.compare_by_identity
        @sent = {}.compare_by_identity
      end

      def world = @engine.world
      def events = @engine.events
      def policy(key) = @defs.policy[key.to_s]
      def config(key, default = nil) = @engine.config["environments.#{key}"].then { |v| v.nil? ? default : v }
      def clock = @clock ? @clock.call : @engine.scheduler.now
      def wall = @engine.rpg.now
      def active? = @active
      def problems = @defs.problems

      # Is this mechanic switched on? (each environments.<name>: false turns one off)
      def on?(system) = @active && (@switches ||= {}).fetch(system.to_s) { |k| @switches[k] = config(k, true) != false }

      def publish(name, data = {}) = events.publish(name, data)

      # -- definitions ----------------------------------------------------------------------------------------

      def rebuild!
        was = @active
        @defs = Registry.new(@engine.content, world)
        @active = config("enabled", true) != false && !@defs.empty?
        @switches = nil
        @defs.problems.each { |p| Log.warn("environments: #{p}") }
        forget_everything!
        # (a pack loaded or removed while the game runs)
        start if @started && was != @active
        @defs
      end

      # Other definitions for a moment (a draft's: Preview).
      def with_defs(defs)
        was = @defs
        @defs = defs
        forget_everything!
        yield
      ensure
        @defs = was
        forget_everything!
      end

      def definitions_changed!
        rebuild!
        look_at_all if @started
      end

      def forget_everything!
        @still.clear
        @plain.clear
        @ground.clear
        @candidates.clear
        @outfits.clear
        @geo = world&.geo_version
      end

      # The world's structure changed: what was worked out about its rooms is
      # not so any more (asked wherever it is used: one comparison).
      def still(room)
        forget_everything! if @geo != world.geo_version
        super
      end

      def candidates(place)
        forget_everything! if @geo != world.geo_version
        super
      end

      # -- running ----------------------------------------------------------------------------------------------

      def start
        stop
        rebuild!
        @started = true
        load_apart
        world.passage = self
        @engine.gear.weight_hook = @active ? method(:weight_factor) : nil
        @engine.commands.unregister_owner(OWNER)
        return unless @active

        Commands::Builtin::Environs.register(@engine.commands, owner: OWNER)

        on = ->(name, **o, &blk) { events.subscribe(name, owner: OWNER, **o) { |e| YamiMUD.best_effort("environments: #{name}") { blk.call(e) } } }
        on.call(:actor_entered, priority: -60) { |e| entered(e[:actor], e[:from], e[:room]) }
        on.call(:after_move) { |e| pay_way(e[:actor], e[:to]) if subject?(e[:actor]) }
        %i[character_login character_restored character_reconnect].each { |n| on.call(n, priority: -60) { |e| arrived(e[:character]) } }
        on.call(:character_linkdead) { |e| look(e[:character]) }
        on.call(:character_leaving) { |e| forget(e[:character]) }
        on.call(:entity_destroying) { |e| gone(e[:entity]) }
        %i[item_equipped item_unequipped item_broken item_repaired].each { |n| on.call(n) { |e| e[:actor].is_a?(Vehicle) ? touch_ship(e[:actor]) : (changed(e[:actor]) if e[:actor]) } }
        on.call(:combat_character_defeated) { |e| clear_exposures(e[:entity]) if e[:entity].is_a?(Actor) }
        on.call(:combat_character_recovered) { |e| look(e[:entity]) if e[:entity].is_a?(Actor) }
        on.call(:weather_changed) { |_e| look_at_outdoors }
        on.call(:game_hour) { |_e| look_at_outdoors }
        on.call(:condition_changed) { |_e| look_at_outdoors }
        on.call(:door_changed) { |e| (v = vessel_of_room(e[:room])) && touch_ship(v) }
        on.call(:combat_damage_applied) { |e| (v = e[:target]).is_a?(Vehicle) && hull_hurt(v) && nil }
        on.call(:vehicle_moved) { |e| ship_moved(e[:vehicle], e[:direction]) }
        %i[vehicle_powered vehicle_throttled vehicle_docked vehicle_undocked vehicle_refuelled vehicle_power_allocated vehicle_component_installed vehicle_component_removed].each { |n| on.call(n) { |e| touch_ship(e[:vehicle]) } }
        %i[vehicle_boarded vehicle_left vehicle_entered vehicle_exited].each do |n|
          on.call(n) do |e|
            changed(e[:actor]) if e[:actor]
            hatch_used(e[:vehicle]) if %i[vehicle_entered vehicle_exited].include?(n)
            touch_ship(e[:vehicle])
          end
        end
        on.call(:vehicle_departing, priority: 80) { |e| departing(e) }
        on.call(:vehicle_repaired) { |e| mended(e[:vehicle]) }
        on.call(:vehicle_destroyed) { |e| wrecked(e[:vehicle]) }
        on.call(:vehicle_state_changed) { |e| breach!(e[:vehicle]) if e[:active] && e[:state] == "hull_breach" && vessel?(e[:vehicle]) && breaches(e[:vehicle]).empty? }
        on.call(:combat_participant_joined) { |e| break_off(e[:actor], "there is fighting") if e[:actor].is_a?(Vehicle) }
        resume
      end

      def stop
        events.unsubscribe_owner(OWNER)
        @engine.scheduler.cancel_owner(OWNER)
        @flushing = nil
        @tracks.keys.each { |e| forget(e) }
        @ships.each_value(&:cancel!)
        [@ships, @ship_last, @ship_told, @marked, @sent].each(&:clear)
        @jumps.each_value(&:cancel!)
        @jumps.clear
        @started = false
      end

      # After a restart: a drive that was charging stops (nothing was spent),
      # vessels in need are looked after again.
      def resume
        if vehicles.enabled?
          vehicles.vehicles.each do |v|
            next if vehicles.vd(v)["env"].nil? && !vessel?(v)

            change_ship(v) { |s| s.delete("jump") } if ship(v)["jump"]
            touch_ship(v)
          end
        end
        look_at_all
      end

      def look_at_all
        world.players.each { |c| changed(c) if c.session }
      end

      def look_at_outdoors
        return if @weather_task

        # (many places change their weather at the same hour: once is enough)
        @weather_task = @engine.scheduler.after(0.1, owner: OWNER, name: "environment: weather") do
          @weather_task = nil
          world.players.each { |c| look(c) if c.session && c.room && !still(c.room)["indoors"] }
        end
      end

      def entered(actor, from, room)
        return if @quiet || !subject?(actor)

        came_up(actor, from, room) if from && at(room).water?
        set_stance_quietly(actor) if stance(actor) && !at(room).water?
        look(actor)
        @engine.gear.encumbrance_check(actor) if from && on?("gravity") && @engine.gear.enabled? && at(from)["gravity"] != at(room)["gravity"]
      end

      def set_stance_quietly(actor) = change_mine(actor) { |h| h.delete("stance") }

      def arrived(char)
        return unless char

        look(char)
        send_environment(char.session, force: true) if char.session
      end

      def gone(entity)
        forget(entity) if entity.is_a?(Actor)
        calm(entity) if entity.is_a?(Vehicle)
        @outfits.delete(entity)
      end

      def ship_moved(v, dir = nil)
        return unless vessel?(v)

        change_ship(v) { |s| s["hd"] = dir } if CombatLink::BEARINGS.include?(dir) && ship(v)["hd"] != dir
        touch_ship(v)
      end

      # Before a vessel leaves: anchored, sunk, charging.
      def departing(e)
        return if e.cancelled? || !vessel?(e[:vehicle])

        why = hold_problem(e[:vehicle])
        e.cancel!("#{e[:vehicle].name} cannot leave: #{why}.") if why
      end

      # Repaired in a workshop: the holes are closed.
      def mended(v)
        # (a wreck somebody raised is a ship again once its hull is mended)
        return vehicles.staff_restore(v, by: "shipyard") if vessel?(v) && ship(v)["raised"] && vehicles.destroyed?(v)
        return unless vessel?(v) && ship(v)["c"]

        breaches(v).each { |k| set_cell(v, k, b: 0) }
        touch_ship(v)
      end

      def summary
        { "active" => active?, "version" => @defs.version, "problems" => @defs.problems.size, "definitions" => Schema::KINDS.to_h { |k| [k, @defs.all(k).size] },
          "exposed" => @tracks.size, "vessels" => @ships.size, "charging" => @jumps.size, "places" => @still.size }
      end
      alias stats_h summary
    end
  end
end
