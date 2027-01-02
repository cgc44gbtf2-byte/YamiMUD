# frozen_string_literal: true

module YamiMUD
  class Engine
    # Wiring of the 0.7.0 world-building systems: content-defined world data
    # (terrains, record types, calendars, climates), the environment
    # simulation, world events and NPC routines.
    module WorldSystems
      # Called after any content pack is applied or unloaded.
      # The Universal RPG Library (statistics); dormant without definitions.
      def rpg = (@rpg ||= RPG::Library.new(self))
      # Offline character statistics and resources (RPG::Offline).
      def offline = (@offline ||= RPG::Offline.new(self))
      # Equipment, crafting and item sets (Gear::System); dormant without definitions.
      def gear = (@gear ||= Gear::System.new(self))
      # Combat and projectiles (Combat::System); dormant without definitions.
      def combat = (@combat ||= Combat::System.new(self))
      # technique shortcuts (aliases, names as commands)
      def shortcuts = (@shortcuts ||= Combat::Shortcuts.new(self))
      # automatic techniques
      def autotech = (@autotech ||= Combat::AutoTech.new(self))
      # Mounts, vehicles and mechanical entities (Vehicles::System); dormant without definitions.
      def vehicles = (@vehicles ||= Vehicles::System.new(self))
      # Money: currencies, the ledger, banks and every payment (Economy::System).
      def economy = (@economy ||= Economy::System.new(self))
      # Appearance, descriptions, identity and recognition (Appearance::System); dormant without definitions.
      def appearance = (@appearance ||= Appearance::System.new(self))
      # Companions, pets and summons (Companions::System); dormant without definitions.
      def companions = (@companions ||= Companions::System.new(self))
      # Parties: grouping, party chat, moving and sharing together (Parties::System); dormant without definitions.
      def parties = (@parties ||= Parties::System.new(self))
      # Notes, bulletin boards, journals, letters and written items (Notes::System); dormant without definitions.
      def notes = (@notes ||= Notes::System.new(self))
      # Resource extraction: deposits, regeneration, activities, machines (Extraction::System); dormant without definitions.
      def extraction = (@extraction ||= Extraction::System.new(self))
      # Territorial claims and sovereignty: territories, controllers, policies, upkeep (Territory::System); dormant without definitions.
      def territories = (@territories ||= Territory::System.new(self))
      # Property ownership and real estate: properties, owners, leases, permissions (Property::System); dormant without definitions.
      def properties = (@properties ||= Property::System.new(self))
      # Faction warfare: organisations, diplomacy, wars, objectives, supplies (Warfare::System); dormant without definitions.
      def warfare = (@warfare ||= Warfare::System.new(self))
      # Player construction: blueprints, projects, structures, utilities (Construction::System); dormant without definitions.
      def construction = (@construction ||= Construction::System.new(self))
      # Achievements, titles, records and leaderboards (Achievements::System); dormant without definitions.
      def achievements = (@achievements ||= Achievements::System.new(self))
      # Themes, formatting, preferences, help, prompts and message templates (Presentation::System).
      def presentation = (@presentation ||= Presentation::System.new(self))
      # Maps, routes, markers and automatic travel (Mapping::System).
      def mapping = (@mapping ||= Mapping::System.new(self))
      # Environments, exposure, swimming, flying, hulls and life support (Environs::System); dormant without definitions.
      def environs = (@environs ||= Environs::System.new(self))
      # What the web client needs besides GMCP (WebUI::System).
      def webui = (@webui ||= WebUI::System.new(self))
      # Conditions that can be combined, and named (Conditions::System).
      def conditions = (@conditions ||= Conditions::System.new(self))
      # "When this happens here, do that", as data (Triggers::System).
      def triggers = (@triggers ||= Triggers::System.new(self))
      # Timers that outlive the server (Timers::System).
      def timers = (@timers ||= Timers::System.new(self))
      # What the server holds and does, for administrators (Diagnostics::System).
      def diagnostics = (@diagnostics ||= Diagnostics::System.new(self))
      # live updates and deployments (Deployment::System).
      def deployment = (@deployment ||= Deployment::System.new(self))

      def content_changed
        Records.custom = @content.all(:record_type).to_h { |d| [d.id, record_fields(d)] }
        rpg.rebuild!
        gear.rebuild!
        combat.rebuild!
        vehicles.rebuild!
        economy.rebuild!
        appearance.rebuild!
        companions.rebuild!
        parties.rebuild!
        notes.rebuild!
        extraction.rebuild!
        territories.rebuild!
        properties.rebuild!
        warfare.rebuild!
        construction.rebuild!
        achievements.rebuild!
        @world&.geo_changed! # terrain definitions may have changed
        mapping.rebuild!
        environs.rebuild!
        @gameplay&.records_changed! # record types may have changed
        @presentation&.records_changed!
        return conditions.rebuild! unless @world_systems_ready

        restart_world_systems
        rebuild_triggers
      end

      def record_fields(defn)
        fields = defn[:fields] || {}
        fields = fields.to_h { |k, v| [k.to_s, v.to_sym] }
        bad = fields.reject { |_, t| (Records::FIELD_TYPES + [:list_text]).include?(t) }
        Log.warn("record_type #{defn.id}: unknown field types #{bad.inspect}") unless bad.empty?
        fields.except(*bad.keys)
      end

      attr_reader :environment, :world_events, :routines, :workspace, :gameplay, :brain, :interactions, :dynamics

      # Started once the world is loaded (boot) and after content changes.
      def start_world_systems
        @environment = Environment.new(self)
        @world.environment = @environment
        @world.script_api = api
        @world.conditions = conditions
        @world.role_of = ->(char) { @accounts.find(char.account_name)&.role }
        @world.schedule_all_exit_expiries
        @world.jobs = @jobs
        @workspace = Building::Workspace.new(self).load!
        @workspace.note_geo_baseline!
        @world_events = WorldEvents.new(self)
        @routines = RoutineRunner.new(self)
        @gameplay = config["world.gameplay"] == false ? nil : Gameplay::System.new(self)
        @interactions = Interact::System.new(self)
        @world.interactions = @interactions
        @dynamics = Interact::Dynamics.new(self)
        @brain = config["ai.enabled"] == false ? nil : AI::Brain.new(self)
        @world.brain = @brain
        rpg.start
        gear.start
        gear.register_msdp
        combat.start
        combat.register_msdp
        vehicles.start
        vehicles.register_msdp
        economy.start
        appearance.start
        companions.start
        parties.start
        notes.start
        extraction.start
        territories.start
        properties.start
        warfare.start
        construction.start
        achievements.start
        mapping.start
        environs.start
        @world_systems_ready = true
        restart_world_systems
        @world.routine_runner = @routines if config["world.routines"] != false
        conditions.rebuild!
        triggers.start
        timers.start
        diagnostics.start
      end

      # After definitions changed: conditions first, the others read them.
      def rebuild_triggers
        conditions.rebuild!
        triggers.rebuild!
        timers.rebuild!
      end

      # After a trigger, a timer or a named condition was edited, and nothing else.
      def triggers_changed
        @gameplay&.records_changed!
        @presentation&.records_changed!
        rebuild_triggers if @world_systems_ready
      end

      # (Re)reads calendars and climates from content and restarts the
      # environment timers. State (weather, conditions, time offsets) is kept.
      def restart_world_systems
        @environment.start
        @world_events.start
        @routines.start if config["world.routines"] != false
        @interactions.start
        @dynamics.start
        @brain&.start
      end

      # After builders publish or edit records/prototypes.
      def world_definitions_changed
        @gameplay&.records_changed!
        @presentation&.records_changed!
        @rpg&.definitions_changed!
        @gear&.definitions_changed!
        @combat&.definitions_changed!
        @vehicles&.definitions_changed!
        @economy&.definitions_changed!
        @appearance&.definitions_changed!
        @companions&.definitions_changed!
        @parties&.definitions_changed!
        @notes&.definitions_changed!
        @extraction&.definitions_changed!
        @territories&.definitions_changed!
        @properties&.definitions_changed!
        @warfare&.definitions_changed!
        @construction&.definitions_changed!
        @achievements&.definitions_changed!
        @mapping&.definitions_changed!
        @environs&.definitions_changed!
        return unless @world_systems_ready

        @world_events.start
        @routines.refresh if config["world.routines"] != false
        @interactions&.definitions_changed!
        @dynamics&.load_types
        @brain && @world.npcs.each { |n| @brain.attach(n) }
        rebuild_triggers
      end
    end
  end
end
