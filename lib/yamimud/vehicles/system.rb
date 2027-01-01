# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # engine.vehicles: mounts, vehicles, mechs, drones and ships.
    #
    # A controllable entity is a Vehicle (mechanical: a wagon, a tank, a
    # mech, a ship) or an NPC whose prototype has "vehicle" data (a living
    # mount: a horse, a griffin). Either way it is its own persistent world
    # entity with its own statistics (its statistic profile's), resources,
    # equipment (components and hardpoint weapons in its component layout),
    # combat data and vehicle data; riders, pilots, crews and remote
    # operators are separate entities related to it by positions, and
    # nothing of one becomes the other's.
    #
    # Nothing runs per tick over all vehicles: powered vehicles have one
    # scheduled resource tick each, moving ones one scheduled step, AI ones
    # one think task; everything else reacts to commands and events.
    class System
      include Occupancy
      include Ownership
      include Components
      include Power
      include Shields
      include Movement
      include Interiors
      include Sensors
      include CombatLink
      include Mounted
      include Behavior
      include Autonomy
      include Construction
      include Presentation
      include Designer

      attr_reader :engine, :defs, :stats

      def initialize(engine)
        @engine = engine
        @pack_ops = {}
        @pack_hooks = {}
        @defs = Registry.empty
        @enabled = false
        @stats = Hash.new(0)
        @vehicles = {} # id => entity (every controllable entity registered in the world)
        @aboard = {}.compare_by_identity # occupant => vehicle
        @spec_cache = {}
        @moving = {}.compare_by_identity
        @powered = {}.compare_by_identity
        @thinking = {}.compare_by_identity
        @changed = {}.compare_by_identity
        @sent = {}.compare_by_identity
        @interiors = {} # interior area key => vehicle id
      end

      def world = @engine.world
      def api = @engine.api
      def rpg = @engine.rpg
      def gear = @engine.gear
      def combat = @engine.combat
      def events = @engine.events
      def config(key, default = nil) = @engine.config["vehicles.#{key}"].then { |v| v.nil? ? default : v }
      def enabled? = @enabled
      def pack_enabled? = @pack_ops.any? { |_, ops| !ops.empty? }
      def policy(key) = @defs.policy[key.to_s]
      def now = @engine.scheduler.now
      def wall_now = rpg.now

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
        out = { formulas: PackDSL::FORMULAS.to_h { |k| [k, []] }, requirements: {} }
        rpg.ordered_packs(pack_hooks.keys).each do |p|
          h = pack_hooks[p]
          h[:formulas].each { |k, v| out[:formulas][k].concat(v) }
          out[:requirements].merge!(h[:requirements])
        end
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
        was = @defs
        @defs = Registry.build(flat_ops, live_records, hooks: merged_hooks)
        @spec_cache.clear
        @enabled = config("enabled", true) != false && pack_enabled? && !@defs.empty?
        @defs.problems.each { |p| Log.warn("vehicles: #{p}") }
        return if @defs.empty? && was.empty?

        Log.info("vehicles: #{@defs.ids(:category).size} categories, #{@defs.ids(:mode).size} movement modes, " \
                 "#{@defs.ids(:role).size} crew roles, #{@defs.ids(:interior).size} interiors")
      end

      def definitions_changed!
        rebuild!
        @spec_cache.clear
      end

      # A pack's formula hook (each returns the possibly changed value).
      def formula(stage, value, *args)
        list = @defs.hooks.dig(:formulas, stage)
        return value if list.nil? || list.empty?

        list.reduce(value) do |v, hook|
          r = guarded("vehicle_formula #{stage}") { hook.call(v, *args, api) }
          r.is_a?(Numeric) && r.to_f.finite? ? r : v
        end
      end

      def guarded(what)
        yield
      rescue StandardError => e
        Log.exception(e, "vehicles: #{what}")
        nil
      end

      # -- lifecycle --------------------------------------------------------------------

      def start
        @engine.scheduler.cancel_owner(:vehicles)
        @engine.events.unsubscribe_owner(:vehicles)
        combat.remove_extension(self)
        gear.unregister_reservation_owner(:vehicles) if gear.respond_to?(:unregister_reservation_owner)
        world.vehicle_index = nil
        @moving.clear
        mounted_latches.clear
        @powered.clear
        @thinking.clear
        return unless enabled?

        world.vehicle_index = self
        rebuild_index!
        combat.extend_with(self)
        ev = @engine.events
        ev.subscribe(:character_login, owner: :vehicles) do |e|
          reconcile(e[:character])
          resume_projects(e[:character])
        end
        # Construction: recipe stages follow their crafting job by id, and
        # stage materials are reservations the Equipment System honours.
        ev.subscribe(:item_crafted, owner: :vehicles) { |e| crafted(e) }
        ev.subscribe(:craft_cancelled, owner: :vehicles) { |e| craft_cancelled(e) }
        gear.register_reservation_owner(:vehicles,
                                        live: ->(actor, id) { construction_reservation_live?(actor, id) },
                                        cancel: lambda { |actor, id, reason|
                                          cancel_project(actor, reason: reason) if active_project(actor)&.[]("rsv") == id
                                        })
        ev.subscribe(:character_restored, owner: :vehicles) do |e|
          reconcile(e[:character])
          reclaim_remote(e[:character], e[:session])
          resume_projects(e[:character])
        end
        ev.subscribe(:boot, owner: :vehicles) { |_e| lapse_pending_remotes }
        ev.subscribe(:character_reconnect, owner: :vehicles) { |e| send_vehicle(e[:session], force: true) }
        ev.subscribe(:character_leaving, owner: :vehicles) { |e| occupant_leaving(e[:character]) }
        ev.subscribe(:character_linkdead, owner: :vehicles) { |e| linkdead(e[:character]) }
        ev.subscribe(:entity_destroying, owner: :vehicles) { |e| destroying(e[:entity]) }
        ev.subscribe(:before_move, owner: :vehicles, priority: -20) { |e| occupant_walks(e) }
        ev.subscribe(:actor_entered, owner: :vehicles) { |e| entered_room(e[:actor], e[:room]) }
        ev.subscribe(:combat_damage_applied, owner: :vehicles) { |e| damage_applied(e) }
        ev.subscribe(:combat_character_defeated, owner: :vehicles) { |e| occupant_defeated(e[:entity]) }
        ev.subscribe(:combat_participant_joined, owner: :vehicles) { |e| mounted_joined(e[:actor]) }
        ev.subscribe(:combat_participant_left, owner: :vehicles) { |e| mounted_fight_over(e[:actor]) }
        ev.subscribe(:combat_ended, owner: :vehicles) { |_e| mounted_fight_over(nil) }
        %i[before_equip before_unequip].each { |n| ev.subscribe(n, owner: :vehicles) { |e| component_change(e) } }
        %i[item_equipped item_unequipped item_broken item_repaired].each do |n|
          ev.subscribe(n, owner: :vehicles) { |e| components_changed(e[:actor]) if e[:actor] && controllable?(e[:actor]) }
        end
        world.view_extension = self
        @engine.scheduler.every(policy("protocol_interval").to_f.clamp(0.1, 60), owner: :vehicles, name: "vehicle protocols") do
          flush_protocols
        end
        resume_all
        world.players.each { |c| resume_projects(c) if c.online? }
      end

      # Runs `action`; if the game refuses it (a ValidationError), runs the
      # fallback instead. Anything else is a bug and is raised, not hidden.
      def refused_then(action)
        action.call
      rescue ValidationError
        yield
      end

      def lapse_remote(v, r)
        return unless vd(v)["rem"] == r

        vd(v).delete("rem")
        vd(v).delete("ctl") if vd(v)["ctl"] == r
        vd(v)["mode"] = autonomy_def(v) && allowed_modes(v).include?("autonomous") ? "autonomous" : "manual"
        dirty(v, soft: true)
      end

      # A character restored by a copyover takes back the vehicle they were
      # operating remotely (a link-dead one, without a session, doesn't).
      def reclaim_remote(char, session)
        r = ref(char)
        v = @pending_remote&.delete(r) or return
        return lapse_remote(v, r) unless session && v.world && !destroyed?(v) && vd(v)["rem"] == r

        @remote[char] = v
        begin
          take_control(char, v)
        rescue ValidationError
          @remote.delete(char)
          lapse_remote(v, r)
        end
      end

      # Copyover restoration is over: links nobody came back for lapse.
      def lapse_pending_remotes
        (@pending_remote || {}).each { |r, v| lapse_remote(v, r) if v.world }
        @pending_remote = {}
      end

      # Indexes what is already in the world (boot, and after a restart of
      # the system): controllable entities and the occupants they list.
      def rebuild_index!
        @vehicles.clear
        @aboard.clear
        @interiors.clear
        crew = []
        world.each_entity do |e|
          attach(e) if e.vehicle? || e.vehicle_data? || (e.is_a?(Mobile) && spec(e))
          crew << e if e.aboard && !e.is_a?(Character)
        end
        # NPC crews and riders saved with their vehicles: the lists must agree.
        crew.each do |npc|
          v = vehicle(npc.aboard["v"])
          if v && Array(vd(v).dig("occ", npc.aboard["p"])).include?(ref(npc))
            @aboard[npc] = v
            YamiMUD.best_effort("vehicles: NPC retakes controls") { take_control(npc, v) } if controls?(v, npc.aboard["p"]) && combat.enabled?
          else
            npc.aboard = nil
            dirty(npc, soft: true)
          end
        end
        # Remote operation: an NPC operator resumes; a character (offline
        # at start) has let go, and the vehicle falls back to its autonomy.
        # Through a copyover the operator's session carries on: the link
        # waits for them, and lapses if they don't come back with it.
        @remote = {}.compare_by_identity
        @pending_remote = {}
        copyover = @engine.respond_to?(:resuming_copyover?) && @engine.resuming_copyover?
        @vehicles.each_value do |v|
          r = vd(v)["rem"] or next
          op = resolve(r)
          if op.is_a?(Mobile)
            @remote[op] = v
            YamiMUD.best_effort("vehicles: NPC resumes remote") { take_control(op, v) }
          elsif copyover && r.start_with?("c:")
            @pending_remote[r] = v
          else
            lapse_remote(v, r)
          end
        end
        # Characters are offline at start: their seats wait for them (restore)
        # or are given up (release).
        @vehicles.each_value do |v|
          refs = occupant_refs(v).select { |r| r.start_with?("c:") }
          next if refs.empty?

          if policy("control")["restore"] == "release"
            (vd(v)["occ"] || {}).each_value { |l| l.reject! { |r| r.start_with?("c:") && world.character(r[2..]).nil? } }
            vd(v)["occ"]&.delete_if { |_, l| l.empty? }
          end
          vd(v).delete("ctl") if vd(v)["ctl"].to_s.start_with?("c:") && world.character(vd(v)["ctl"][2..]).nil?
        end
      end

      # World#register / #unregister (the index needs no world scan).
      def attach(entity)
        if controllable?(entity)
          @vehicles[entity.id] = entity
          if (key = entity.vehicle_data["int"])
            @interiors[key] = entity.id
          end
        end
        nil
      end

      def detach(entity)
        @vehicles.delete(entity.id) if @vehicles[entity.id].equal?(entity)
        @aboard.delete(entity)
        @moving.delete(entity)&.cancel!
        @powered.delete(entity)&.cancel!
        @thinking.delete(entity)&.cancel!
        nil
      end

      def vehicles = @vehicles.values
      def vehicle(id) = @vehicles[id.to_s]
      def count = @vehicles.size

      # -- what an entity is ------------------------------------------------------------------

      def controllable?(e) = e.is_a?(Vehicle) || (e.is_a?(Mobile) && !spec(e).nil?)

      # A prototype's vehicle data with category defaults: positions,
      # scale, nature (cached per prototype and definitions version).
      def spec(e)
        pid = e.respond_to?(:proto_id) ? e.proto_id : nil
        return nil unless pid

        key = pid
        hit = @spec_cache[key]
        return hit[1] if hit && hit[0] == @defs.version

        @spec_cache.clear if @spec_cache.size > 20_000
        raw = world.prototype(pid)&.data&.[]("vehicle")
        out = if raw.nil?
                e.is_a?(Vehicle) ? Gear.deep_freeze({ "positions" => { "driver" => { "role" => "driver" } } }) : nil
              else
                build_spec(raw)
              end
        @spec_cache[key] = [@defs.version, out]
        out
      end

      def build_spec(raw)
        h = raw.dup
        cat = @defs.category(h["category"])
        h["nature"] ||= cat&.[]("nature") || "mechanical"
        h["scale"] ||= cat&.[]("scale") || policy("scale")["default"]
        h["positions"] = { "rider" => { "role" => "rider" } } if h["positions"].nil? || h["positions"].empty?
        Gear.deep_freeze(h)
      end

      def category(e) = @defs.category(spec(e)&.[]("category"))
      def nature(e) = spec(e)&.[]("nature") || "mechanical"
      def biological?(e) = %w[biological hybrid].include?(nature(e))
      def scale_def(e) = @defs.scale(spec(e)&.[]("scale"))

      def noun(e) = spec(e)&.[]("noun") || category(e)&.[]("noun") || (biological?(e) ? "mount" : "vehicle")

      # -- persistence helpers ------------------------------------------------------------

      def vd(e) = e.vehicle_data
      def dirty(e, soft: false) = e.world&.mark_dirty(e, soft: soft)

      # Modification history (installed, removed, repaired, renamed,
      # ownership...), bounded.
      def history!(e, by, what)
        n = policy("history").to_i
        return if n.zero?

        list = (vd(e)["hist"] ||= [])
        list << [wall_now.round, by.respond_to?(:name) ? by.name : by.to_s, what.to_s[0, 200]]
        list.shift while list.size > n
        dirty(e)
      end

      # Inside an economy unit (a trade, a loan), events wait for it to
      # succeed and are dropped if it fails.
      def publish(name, data = {})
        eco = @engine.economy
        return eco.after_commit { @engine.events.publish(:"vehicle_#{name}", data) } if eco.respond_to?(:in_unit?) && eco.in_unit?

        @engine.events.publish(:"vehicle_#{name}", data)
      end

      def audit(text)
        eco = @engine.economy
        return eco.after_commit { Log.audit(text) } if eco.respond_to?(:in_unit?) && eco.in_unit?

        Log.audit(text)
      end

      # -- requirements (classless: statistics, items, flags, factions...) -----------------

      # The first unmet requirement's description, or nil.
      def unmet(actor, vehicle, list)
        Array(list).each do |r|
          m = REQUIREMENT.match(r.to_s) or return r.to_s
          ok = requirement_met?(actor, vehicle, m[:kind], m[:value], m[:op], m[:num])
          return describe_requirement(m) unless ok
        end
        nil
      end

      def requirement_met?(actor, vehicle, kind, value, op, num)
        if (hook = @defs.hooks.dig(:requirements, kind))
          r = guarded("vehicle_requirement #{kind}") { hook.call(actor, vehicle, value, op, num&.to_f, api) }
          return r == true unless r.nil?
        end
        case kind
        when "stat", "proficiency", "skill"
          compare(rpg.value(actor, value).to_f, op || ">=", num.to_f)
        when "resource" then compare(rpg.resource_value(actor, value).to_f, op || ">=", num.to_f)
        when "flag", "license", "interface" then actor.flag?(value) || actor.flag?("#{kind}_#{value}") || item_flag?(actor, value)
        when "item" then actor.respond_to?(:items) && actor.items.any? { |i| i.proto_id == value }
        when "faction" then actor.respond_to?(:standing) && compare(actor.standing(value).to_f, op || ">=", num.to_f)
        when "quest" then actor.respond_to?(:quest_log) && Array(actor.quest_log["completed"]).include?(value)
        when "role" then actor.is_a?(Character) && world.role_of&.call(actor).to_s == value
        when "nature" then actor.is_a?(Mobile) ? biological?(actor) == (value == "biological") : value == "biological"
        else false
        end
      rescue StandardError
        false
      end

      def item_flag?(actor, value) = actor.respond_to?(:items) && actor.items.any? { |i| i.flag?(value) }

      def compare(a, op, b)
        case op
        when ">=" then a >= b
        when "<=" then a <= b
        when ">" then a > b
        when "<" then a < b
        when "=" then a == b
        else a >= b
        end
      end

      def describe_requirement(m)
        what = m[:value].tr("_", " ")
        case m[:kind]
        when "stat", "proficiency", "skill" then "#{rpg.defs.stat(m[:value])&.name || what} #{m[:op] || '>='} #{m[:num]}"
        when "item" then "#{world.prototype(m[:value])&.name || what}"
        when "faction" then "standing with #{what} #{m[:op]} #{m[:num]}"
        when "quest" then "having completed #{what}"
        when "license" then "a #{what} license"
        when "interface" then "a #{what} interface"
        else what
        end
      end

      def summary
        { "enabled" => enabled?, "version" => @defs.version, "problems" => @defs.problems.size, "vehicles" => @vehicles.size,
          "aboard" => @aboard.size, "moving" => @moving.size, "powered" => @powered.size, "thinking" => @thinking.size,
          "interiors" => @interiors.size, "stats" => @stats.dup }
      end
    end
  end
end
