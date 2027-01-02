# frozen_string_literal: true

module YamiMUD
  module Building
    # Checks an area (live or draft) before publishing. Errors block
    # publishing; warnings are advice. Exit targets may be in the area
    # itself or anywhere in the live world.
    class Validator
      # infos: unusual but fine, worth a look (they never fail anything).
      Report = Struct.new(:errors, :warnings, :infos) do
        def initialize(errors, warnings, infos = []) = super
        def ok? = errors.empty?

        def lines
          errors.map { |e| "{red}error{x}   #{e}" } + warnings.map { |w| "{yellow}warning{x} #{w}" } + infos.map { |i| "{dim}note{x}    #{i}" }
        end
      end

      BUILTIN_ROOM_FLAGS = %w[dark safe private solitary no_npc no_teleport no_recall no_map no_weather no_build
                              indoors no_entry isolated vehicle_interior].freeze

      # also: areas that come along with the one checked (an import), which
      # it may refer to though the game does not have them yet.
      def initialize(engine, also: [])
        @also = also
        @engine = engine
        @world = engine.world
        @content = engine.content
      end

      # Flags a room may have: the engine's own, those packs declare
      # (room_flag), and (0.29.0) those the loaded systems read: combat's
      # pvp and arena, economy's premises, companions' crafting stations.
      # Before, the room editor refused these and validation warned.
      def self.room_flags(content, engine = nil)
        sys = %i[combat economy companions construction].flat_map do |name|
          s = engine.respond_to?(name) ? engine.public_send(name) : nil
          s.respond_to?(:room_flags) ? Array(s.room_flags).map(&:to_s) : []
        end
        # (1.1.4: a marker type's flags put its marker on the map: "inn", "dock")
        marks = engine.respond_to?(:mapping) ? engine.mapping.defs.flag_types.keys : []
        (BUILTIN_ROOM_FLAGS + content.ids(:room_flag).map(&:to_s) + sys + marks).uniq
      end

      def validate(area)
        @errors = []
        @warnings = []
        @infos = []
        @area = area
        @known = nil
        limit = (@engine.config["world.max_draft_rooms"] || 5000).to_i
        @errors << "#{area.rooms.size} rooms exceed world.max_draft_rooms (#{limit})" if area.rooms.size > limit
        @errors << "parent zone '#{area.parent}' does not exist" if area.parent && !@world.geography.key?(area.parent)
        # (an area of prototypes or records alone is fine: packs keep item
        # and NPC definitions in one)
        @warnings << "area has no rooms" if area.rooms.empty? && area.prototypes.empty? && area.records.to_h.empty?
        check_env(area.env, "area")
        check_rooms
        check_prototypes
        check_resets
        check_records
        check_reachability
        check_map
        sort_findings(Environs::Checks.new(@engine).area(@area))
        Report.new(@errors, @warnings, @infos)
      end

      # The maps of an area (Mapping::Checks), and its map records.
      def check_map
        checks = Mapping::Checks.new(@world, @engine.mapping.defs, lookup: ->(id) { @area.rooms[id] || @world.room(id) })
        sort_findings(checks.area(@area))
        (@area.records || {}).each do |type, recs|
          next unless Mapping::Schema::RECORD_TYPES.key?(type) && recs.is_a?(Hash)

          recs.each { |id, rec| sort_findings(checks.record(type, id, Records.check(type, rec))) if rec.is_a?(Hash) }
        rescue ValidationError
          next # (said by check_records)
        end
      end

      def sort_findings(list)
        list.each { |sev, msg| { "error" => @errors, "warning" => @warnings }.fetch(sev, @infos) << msg }
      end

      # A geography (draft or revision) about to become live: the zone tree,
      # the zones live areas sit in, builder terrains and records.
      def validate_geography(geo)
        @errors = []
        @warnings = []
        @geo = geo
        @area = Area.new(key: "geography", name: "geography") # record checks look up prototypes here
        @known = nil
        geo.zones.each_value do |z|
          @errors << "zone #{z.key}: unknown level '#{z.level}' (levels: #{geo.levels.join(', ')})" unless geo.level_index(z.level)
          check_env(z.env, "zone #{z.key}")
          check_records(z.records, "zone #{z.key}: ")
          next unless z.parent

          pz = geo[z.parent]
          unless pz
            @errors << "zone #{z.key}: parent #{z.parent} does not exist"
            next
          end
          li = geo.level_index(z.level)
          pi = geo.level_index(pz.level)
          @errors << "zone #{z.key}: a #{z.level} cannot be inside a #{pz.level}" if li && pi && pi >= li
          seen = { z.key => true }
          walk = pz
          while walk
            if seen[walk.key]
              @errors << "zone #{z.key}: its parents loop back to #{walk.key}"
              break
            end
            seen[walk.key] = true
            walk = geo[walk.parent]
          end
        end
        @world.areas.each_value do |a|
          @errors << "area #{a.key} is in zone #{a.parent}, which would no longer exist" if a.parent && !geo.key?(a.parent)
        end
        @engine.workspace&.drafts&.each_value do |d|
          next unless d.area.parent && !geo.key?(d.area.parent)

          @warnings << "the draft of #{d.key} is in zone #{d.area.parent}, which would no longer exist"
        end
        geo.terrains.each do |id, data|
          Terrain.check_data(id, data)
          @warnings << "terrain #{id} is also defined by a content pack (the pack's wins)" if @content.get(:terrain, id)
        rescue ValidationError => e
          @errors << "terrain #{id}: #{e.message}"
        end
        check_records(geo.records, "global ")
        checks = Mapping::Checks.new(@world, @engine.mapping.defs)
        @infos = []
        [["global ", geo.records], *geo.zones.each_value.map { |z| ["zone #{z.key}: ", z.records] }].each do |where, recs|
          Mapping::Schema::KINDS.each { |t| (recs[t] || {}).each { |id, rec| sort_findings(checks.record(t, id, Records.check(t, rec), where)) } }
        rescue ValidationError
          next # (said by check_records)
        end
        rpg_types = RPG::RECORD_TYPES.keys
        if geo.records.any? { |t, recs| rpg_types.include?(t) && recs.is_a?(Hash) && !recs.empty? }
          @engine.rpg.check_records(geo.records).each { |p| @errors << "statistics: #{p}" }
          unless @engine.rpg.pack_enabled?
            @warnings << "statistics records have no effect: no content pack enables the statistics library"
          end
        end
        gear_types = Gear::RECORD_TYPES.keys
        if geo.records.any? { |t, recs| gear_types.include?(t) && recs.is_a?(Hash) && !recs.empty? }
          @engine.gear.check_records(geo.records).each { |p| @errors << "equipment: #{p}" }
          @warnings << "equipment records have no effect: no content pack declares equipment definitions" unless @engine.gear.pack_enabled?
        end
        combat_types = Combat::RECORD_TYPES.keys
        if geo.records.any? { |t, recs| combat_types.include?(t) && recs.is_a?(Hash) && !recs.empty? }
          @engine.combat.check_records(geo.records).each { |p| @errors << "combat: #{p}" }
          @warnings << "combat records have no effect: no content pack declares combat definitions" unless @engine.combat.pack_enabled?
        end
        vehicle_types = Vehicles::RECORD_TYPES.keys
        if geo.records.any? { |t, recs| vehicle_types.include?(t) && recs.is_a?(Hash) && !recs.empty? }
          @engine.vehicles.check_records(geo.records).each { |p| @errors << "vehicles: #{p}" }
          @warnings << "vehicle records have no effect: no content pack declares vehicle definitions" unless @engine.vehicles.pack_enabled?
        end
        economy_types = Economy::RECORD_TYPES.keys
        if geo.records.any? { |t, recs| economy_types.include?(t) && recs.is_a?(Hash) && !recs.empty? }
          @engine.economy.check_records(geo.records).each { |p| @errors << "economy: #{p}" }
        end
        Report.new(@errors, @warnings, @infos)
      ensure
        @geo = nil
      end

      private

      # References inside shop, quest and faction records (Records.check
      # already validated their form).
      def check_gameplay(type, id, rec, where)
        label = "#{where}#{type} #{id}"
        case type
        when "shop"
          Array(rec["sells"]).each do |ref|
            p = @area.prototypes[ref] || @world.prototype(ref)
            if p.nil? then @warnings << "#{label}: sells #{ref}, which is not a known prototype"
            # dealers sell vehicle prototypes (docs/VEHICLES.md, "vehicle buy")
            elsif p.kind != "item" && p.kind != "vehicle" then @errors << "#{label}: sells #{ref}, which is not an item or a vehicle"
            elsif (p.kind == "vehicle" ? p["vehicle"]&.[]("price") : p["value"]).to_i.zero? then @warnings << "#{label}: #{ref} has no value (it would be free)"
            end
          end
          @warnings << "#{label}: room #{rec['room']} does not exist" if rec["room"] && !room?(rec["room"])
          @errors << "#{label}: needs a room or a keeper" unless rec["room"] || rec["keeper"]
        when "quest"
          @warnings << "#{label}: has no objectives (it completes at once)" if Array(rec["objectives"]).empty?
          Array(rec["objectives"]).each do |text|
            o = Gameplay::Rules.objective(text)
            case o.kind
            when "visit" then @warnings << "#{label}: #{text}: no such room" unless room?(o.ref)
            when "talk", "collect", "deliver" then @warnings << "#{label}: #{text}: no such prototype" unless proto?(o.ref)
            end
          end
          Array(rec.dig("rewards", "items")).each { |r| @warnings << "#{label}: reward #{r} is not a known prototype" unless proto?(r) }
        when "trigger", "timer"
          own = where ? nil : @area # (a zone's or a global one may name anything)
          defn = type == "trigger" ? Triggers.check(rec, area: own&.key) : Timers.check(rec, area: own&.key)
          Triggers::Checks.references(defn, known).each { |w| @warnings << "#{label}: #{w}" } if @engine
        when "condition"
          c = Conditions.compile(rec["when"].to_s)
          Triggers::Checks.condition(c, known).each { |w| @warnings << "#{label}: #{w}" } if @engine
        end
      end

      # "item:keep:badge or role:builder": what each part of it names.
      def check_combined(text, where)
        Triggers::Checks.condition(Conditions.compile(text), known).each { |w| @warnings << "#{where}: requires #{w}" }
      rescue ValidationError => e
        @errors << "#{where}: requires #{text}: #{e.message}"
      end

      # What the area checked may refer to (see Triggers::Checks).
      def known = @known ||= Triggers::Checks.known_in(@engine, area: @area, also: @also)

      def room?(ref) = @area.rooms.key?(ref) || !@world.room(ref).nil? || @also.any? { |a| a.rooms.key?(ref) }
      def proto?(ref) = @area.prototypes.key?(ref) || !@world.prototype(ref).nil? || @also.any? { |a| a.prototypes.key?(ref) }

      def check_env(env, where)
        if (t = env["terrain"]) && !terrain?(t)
          @warnings << "#{where}: unknown terrain '#{t}' (behaves as default)"
        end
        { "climate" => :climate, "calendar" => :calendar }.each do |key, kind|
          v = env[key] or next
          next if v == "default" || @content.get(kind, v)

          @warnings << "#{where}: no #{kind} '#{v}' is defined (#{key == 'calendar' ? 'default calendar used' : 'generic weather used'})"
        end
      end

      def terrain?(id) = id == "default" || @content.get(:terrain, id) || (@geo || @world.geography).terrains.key?(id)

      def check_rooms
        flags = Validator.room_flags(@content, @engine)
        @area.rooms.values.each_with_index do |r, i|
          Jobs.checkpoint if (i & 63).zero?
          @errors << "#{r.id}: room has no name" if r.name.strip.empty?
          check_env(r.attrs, r.id)
          unknown = r.flags.to_a - flags
          @warnings << "#{r.id}: unknown room flags #{unknown.join(', ')}" unless unknown.empty?
          r.exits.each_value { |ex| check_exit(r, ex) }
        end
      end

      def check_exit(room, ex)
        where = "#{room.id} #{ex.direction}"
        @errors << "#{where}: leads to missing room #{ex.to}" unless room?(ex.to)
        ex.targets.each { |t| @errors << "#{where}: dynamic target #{t} does not exist" unless room?(t) }
        if ex.mode.to_s.start_with?("resolver:") && !@content.get(:exit_resolver, ex.mode.split(":", 2).last)
          @warnings << "#{where}: no exit_resolver '#{ex.mode.split(':', 2).last}' is defined"
        end
        @warnings << "#{where}: locked but not a closed door" if ex.flag?("locked") && !(ex.door? && ex.flag?("closed"))
        @warnings << "#{where}: key #{ex.key} is not a known prototype" if ex.key && !proto?(ex.key)
        @warnings << "#{where}: destructible exits should be doors" if ex.destructible? && !ex.door?
        @warnings << "#{where}: temporary exit has already expired" if ex.expired?
        ex.requires.each do |c|
          next check_combined(c, where) if Exit.combined?(c)

          kind, value = c.delete_prefix("!").split(":", 2)
          value = value.delete_prefix("!")
          case kind
          when "condition" then @warnings << "#{where}: no condition '#{value}' is defined" unless @content.get(:exit_condition, value) || known.condition.(value)
          when "item" then @warnings << "#{where}: requires unknown prototype #{value}" unless proto?(value)
          when "role" then @errors << "#{where}: unknown role #{value}" unless Permissions.valid_role?(value)
          end
        end
        return if ex.one_way? || ex.dynamic?

        target = @area.rooms[ex.to] || @world.room(ex.to)
        return unless target
        return if target.exits.each_value.any? { |back| back.to == room.id }

        @warnings << "#{where}: no way back from #{ex.to} (flag the exit one_way if intended)"
      end

      def check_prototypes
        @area.prototypes.each_value do |p|
          Array(p["behaviors"]).each do |b|
            @warnings << "#{p.id}: unknown behaviour '#{b}'" unless @content.get(:behavior, b)
          end
          Array(p["routine"]).each do |step|
            @errors << "#{p.id}: routine goes to missing room #{step['goto']}" if step["goto"] && !room?(step["goto"])
          end
          Array(p.dig("route", "rooms")).each { |r| @errors << "#{p.id}: route room #{r} does not exist" unless room?(r) }
          check_proto_stats(p) if p["stats"]
          check_proto_resources(p) if p["resources"]
          check_proto_gear(p) if p["gear"] || p["layout"] || p["loot"] || p["equip"]
          (p["reactions"] || {}).each_value do |map|
            map.each_value do |step|
              @errors << "#{p.id}: reaction goes to missing room #{step['goto']}" if step["goto"] && !room?(step["goto"])
            end
          end
        end
      end

      # Statistic defaults against the definitions in force (warnings: the
      # library may simply not be enabled in this game).
      def check_proto_stats(p)
        defs = @engine.rpg.defs
        unless @engine.rpg.enabled?
          @warnings << "#{p.id}: has statistics, but no content pack enables the statistics library"
          return
        end
        p["stats"].each do |id, v|
          s = defs.stat(id)
          if s.nil?
            @warnings << "#{p.id}: stats: unknown statistic #{id}"
          elsif v && !v.between?(s.min, s.max)
            @errors << "#{p.id}: stats: #{s.name} #{v} is outside #{s.min}..#{s.max}"
          end
        end
      end

      # Equipment fields against the definitions in force.
      def check_proto_gear(p)
        g = @engine.gear
        d = g.defs
        unless g.pack_enabled?
          @warnings << "#{p.id}: has equipment data, but no content pack declares equipment definitions"
          return
        end
        if (gear = p["gear"])
          { "category" => :category, "quality" => :quality, "rarity" => :rarity, "teaches" => :recipe, "loot" => :loot }.each do |k, kind|
            @errors << "#{p.id}: gear.#{k}: unknown #{Gear::KINDS[kind][:record]} #{gear[k]}" if gear[k] && !d.get(kind, gear[k])
          end
          mats = gear["material"].is_a?(Hash) ? gear["material"].values : [gear["material"]].compact
          mats.each { |m| @errors << "#{p.id}: gear.material: unknown material #{m}" unless d.material(m) }
          Array(gear["slots"]).flatten.each { |s| @errors << "#{p.id}: gear.slots: unknown equip_slot #{s}" unless d.slot(s) }
          Array(gear["sets"]).each { |s| @errors << "#{p.id}: gear.sets: unknown item_set #{s}" unless d.set(s) }
          if (wc = gear.dig("weapon", "class")) && !d.weapon_class(wc)
            @errors << "#{p.id}: gear.weapon.class: unknown weapon_class #{wc}"
          end
          (gear.dig("armor", "resist") || {}).each_key { |dt| @warnings << "#{p.id}: gear.armor.resist: unknown damage_type #{dt}" unless d.damage(dt) }
          (gear["sockets"] || {}).each_key { |t| @warnings << "#{p.id}: gear.sockets: unknown attachment_type #{t}" unless d.attachment(t) }
          if (st = gear.dig("station", "type")) && !d.station(st)
            @errors << "#{p.id}: gear.station.type: unknown station_type #{st}"
          end
        end
        @errors << "#{p.id}: layout: unknown body_layout #{p['layout']}" if p["layout"] && !d.layout(p["layout"])
        @errors << "#{p.id}: loot: unknown loot_table #{p['loot']}" if p["loot"] && !d.loot(p["loot"])
        Array(p["equip"]).each { |r| @warnings << "#{p.id}: equip: no item prototype #{r}" unless @engine.world.prototype(r) || @area_protos&.key?(r) }
      end

      def check_proto_resources(p)
        defs = @engine.rpg.defs
        unless @engine.rpg.enabled?
          @warnings << "#{p.id}: has resources, but no content pack enables the RPG library"
          return
        end
        p["resources"].each do |id, v|
          d = defs.resource(id)
          next @warnings << "#{p.id}: resources: unknown resource #{id}" if d.nil?

          m = v.is_a?(Hash) ? v["max"] : v
          @errors << "#{p.id}: resources: #{d.name} maximum #{m} is outside #{d.min}..#{d.limit}" if m.is_a?(Numeric) && !(m > d.min && m <= d.limit)
        end
      end

      def check_resets
        @area.resets.each do |r|
          @errors << "reset #{r['id']}: unknown prototype #{r['proto']}" unless proto?(r["proto"].to_s)
          @errors << "reset #{r['id']}: unknown room #{r['room']}" unless room?(r["room"].to_s)
        end
      end

      def check_records(records = @area.records, where = nil)
        records.each do |type, recs|
          unless Records.type?(type)
            @warnings << "#{where}records of unknown type '#{type}' (no content pack defines it)"
            next
          end
          recs.each do |id, rec|
            Records.check(type, rec)
            if type == "event"
              WorldEvents.parse_schedule(rec["schedule"]) if rec["schedule"]
              @errors << "event #{id}: needs a schedule" unless rec["schedule"]
              @errors << "event #{id}: action must be one of #{WorldEvents::ACTIONS.join(', ')}" unless WorldEvents::ACTIONS.include?(rec["action"].to_s)
            end
            @warnings << "shop #{id}: keeper #{rec['keeper']} is not a known prototype" if type == "shop" && rec["keeper"] && !proto?(rec["keeper"])
            @warnings << "quest #{id}: giver #{rec['giver']} is not a known prototype" if type == "quest" && rec["giver"] && !proto?(rec["giver"])
            check_gameplay(type, id, rec, where)
          rescue ValidationError => e
            @errors << "#{where}#{type} #{id}: #{e.message}"
          end
        end
      end

      # Rooms nothing leads to (in this area or from the live world), other
      # than the first room. One pass over exits: only run when validating.
      def check_reachability
        return if @area.rooms.size < 2

        incoming = {}
        @area.rooms.values.each_with_index do |r, i|
          Jobs.checkpoint if (i & 255).zero?
          r.exits.each_value { |ex| incoming[ex.to] = true }
        end
        first = @area.rooms.keys.min
        # (no_entry rooms are meant to be out of reach: holding rooms)
        # and an "isolated" one, reached by other means than a way, is so on purpose)
        orphans = @area.rooms.keys.reject { |id| id == first || incoming[id] || @area.rooms[id].flag?("no_entry") || @area.rooms[id].flag?("isolated") }
        return if orphans.empty?

        # Only rooms with no way in from their own area need the (larger)
        # look at exits from other areas.
        wanted = orphans.to_h { |id| [id, true] }
        prefix = "#{@area.key}:"
        @world.areas.values.each do |a|
          next if a.key == @area.key

          a.rooms.values.each_with_index do |r, i|
            Jobs.checkpoint if (i & 255).zero?
            r.exits.each_value { |ex| wanted.delete(ex.to) if ex.to.start_with?(prefix) }
          end
          break if wanted.empty?
        end
        orphans = orphans.select { |id| wanted.key?(id) }
        return if orphans.empty?

        @warnings << "#{orphans.size} room(s) nothing leads to: #{orphans.first(8).join(', ')}#{' ...' if orphans.size > 8}"
      end
    end
  end
end
