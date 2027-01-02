# frozen_string_literal: true

module YamiMUD
  module Building
    # Field definitions for every editor. The same fields drive the menu
    # editor (numbered fields) and the command form
    # (`redit set terrain forest`). Values are always data: no field
    # evaluates code.
    #
    # Field kinds and input syntax:
    #   text/string  the new value ("" or "none" clears where allowed)
    #   list         "+a -b" adds/removes; "= a b" replaces; "none" clears
    #   json         a JSON value ({"a": 1} or [..])
    #   attr         an attribute value (see Attributes::SCHEMA); "none" unsets
    module Forms
      # kind: the record field's declared type (Records::FIELD_TYPES),
      # for editors that show a fitting control; nil where it is implied
      Field = Struct.new(:name, :help, :get, :set, :kind, keyword_init: true)

      NONE = %w[none - unset].freeze

      module_function

      def none?(v) = v.nil? || NONE.include?(v.to_s.strip.downcase) || v.to_s.strip.empty?

      # "+a -b" / "= a b" / "a b" (replace) against a current list.
      def edit_list(current, input)
        input = input.to_s.strip
        return [] if NONE.include?(input.downcase)

        tokens = input.split(/[\s,]+/)
        if tokens.all? { |t| t.start_with?("+", "-") }
          list = current.dup
          tokens.each { |t| t.start_with?("+") ? list |= [t[1..].downcase] : list.delete(t[1..].downcase) }
          list
        else
          tokens.reject { |t| t == "=" }.map(&:downcase)
        end
      end

      # The same for conditions (docs/CONDITIONS.md): a combined one, with
      # its spaces and brackets, is one entry. "+ <condition>" and
      # "- <condition>" add and remove it.
      def edit_conditions(current, input)
        input = input.to_s.strip.sub(/\A=\s+/, "").gsub(/\s*(>=|<=|!=|=|>|<)\s*/, '\1').gsub(/\s+/, " ")
        sign, one = input.match(/\A([+-])?\s*(.*)\z/m).captures
        return edit_list(current, input) unless Conditions::Expression.compound?(one)

        one = one.downcase
        case sign
        when "+" then current | [one]
        when "-" then current - [one]
        else [one]
        end
      end

      # As it is shown and may be written back: several of them, one of them
      # combined, as one.
      def conditions(list)
        return list if list.size < 2 || list.none? { |c| Conditions::Expression.compound?(c) }

        [list.map { |c| Conditions::Expression.compound?(c) ? "(#{c})" : c }.join(" and ")]
      end

      # Appearance (docs/APPEARANCE.md): NPCs, mounts and vehicles (template,
      # attributes, features, descriptions, known, enclosure, services) and
      # worn items (look, layer, coverage, transparency, colours, disguise).
      APPEARANCE_FIELD = Field.new(name: "appearance", help: 'appearance: {"template":"human","attributes":{"hair_color":"red"}} or, worn, {"worn":"a black coat","layer":3,"covers":["chest"]} (docs/APPEARANCE.md)',
                                   get: ->(p) { p["appearance"] },
                                   set: ->(p, v, _c) { p["appearance"] = none?(v) ? nil : Appearance.check_proto!(v.is_a?(Hash) ? v : json(v)) })

      def json(text)
        JSON.parse(text.to_s, max_nesting: 16)
      rescue JSON::ParserError => e
        raise ValidationError, "not valid JSON: #{e.message[0, 80]}"
      end

      def text(v, max) = v.to_s.gsub(/[\r\n]+/, " ").strip[0, max]

      def fmt(v)
        case v
        when nil then "{dim}(none){x}"
        when Array then v.empty? ? "{dim}(none){x}" : v.join(" ")
        when Hash then v.empty? ? "{dim}(none){x}" : JSON.generate(v)[0, 120]
        else v.to_s[0, 120]
        end
      end

      def attr_fields(inheritable_only: false, reader:, writer:)
        Attributes::SCHEMA.filter_map do |key, spec|
          next if inheritable_only && !spec[:inherit]

          Field.new(name: key, help: spec[:doc],
                    get: ->(t) { reader.(t)[key] },
                    set: ->(t, v, _c) { writer.(t, key, none?(v) ? nil : v) })
        end
      end

      def rules_field
        Field.new(name: "rules", help: "world rules: 'key=value' sets, 'key=' removes (e.g. pvp=no)",
                  get: ->(t) { t.rules },
                  set: lambda do |t, v, _c|
                    k, val = v.to_s.split("=", 2)
                    raise ValidationError, "use key=value (key= removes)" unless val
                    h = t.rules.dup
                    val.strip.empty? ? h.delete(k.strip) : h[k.strip] = Attributes.parse_rule_value(val.strip)
                    t.replace_rules(h)
                  end)
      end

      def restrictions_field
        Field.new(name: "restrictions", help: "inherited restrictions (+no_teleport -no_build ...)",
                  get: ->(t) { t.restrictions }, set: ->(t, v, _c) { t.replace_restrictions(edit_list(t.restrictions, v)) })
      end

      def zone
        [
          Field.new(name: "name", help: "display name", get: ->(z) { z.name }, set: ->(z, v, _c) { z.name = text(v, Entity::MAX_NAME) }),
          Field.new(name: "description", help: "description", get: ->(z) { z.description },
                    set: ->(z, v, _c) { z.description = text(v, Entity::MAX_DESCRIPTION) }),
          Field.new(name: "level", help: "hierarchy level (fixed)", get: ->(z) { z.level },
                    set: ->(*) { raise ValidationError, "a zone's level cannot change; create a new zone" }),
          Field.new(name: "parent", help: "enclosing zone key, or none",
                    get: ->(z) { z.parent },
                    set: ->(z, v, c) { c.geo.reparent(z, none?(v) ? nil : v.to_s.downcase) }),
          Field.new(name: "owners", help: "accounts that may build anywhere inside (+name -name)",
                    get: ->(z) { z.owners },
                    set: lambda do |z, v, c|
                      c.require_zone_admin!(z)
                      z.replace_owners(edit_list(z.owners, v))
                    end),
          rules_field, restrictions_field,
          *attr_fields(inheritable_only: true, reader: ->(z) { z.env },
                       writer: ->(z, k, v) { z.replace_env(z.env.merge(k => v).compact) })
        ]
      end

      def area
        [
          Field.new(name: "name", help: "display name", get: ->(a) { a.name }, set: ->(a, v, _c) { a.name = text(v, Entity::MAX_NAME) }),
          Field.new(name: "description", help: "notes / description", get: ->(a) { a.description },
                    set: ->(a, v, _c) { a.description = text(v, Entity::MAX_DESCRIPTION) }),
          Field.new(name: "parent", help: "zone this area belongs to, or none",
                    get: ->(a) { a.parent },
                    set: lambda do |a, v, c|
                      key = none?(v) ? nil : v.to_s.downcase
                      raise ValidationError, "no zone '#{key}'" if key && !c.world.geography.key?(key)
                      c.require_zone_build!(c.world.geography[key]) if key
                      a.parent = key
                    end),
          Field.new(name: "reset_interval", help: "seconds between resets (10..86400)", get: ->(a) { a.reset_interval },
                    set: ->(a, v, _c) { a.reset_interval = Integer(v.to_s, exception: false)&.clamp(10, 86_400) || raise(ValidationError, "a number") }),
          Field.new(name: "builders", help: "accounts that may build here (+name -name; admins only)",
                    get: ->(a) { a.builders },
                    set: lambda do |a, v, c|
                      c.require!("admin")
                      a.builders.replace(edit_list(a.builders.map(&:downcase), v))
                    end),
          Field.new(name: "flags", help: "area flags (+x -y)", get: ->(a) { a.flags.to_a.sort },
                    set: ->(a, v, _c) { a.flags.replace(Attributes.check_flags(edit_list(a.flags.to_a, v))) }),
          rules_field, restrictions_field,
          *attr_fields(inheritable_only: true, reader: ->(a) { a.env },
                       writer: ->(a, k, v) { a.replace_env(a.env.merge(k => v).compact) })
        ]
      end

      def room
        [
          Field.new(name: "name", help: "room title", get: ->(r) { r.name }, set: ->(r, v, _c) { r.name = text(v, Entity::MAX_NAME) }),
          Field.new(name: "description", help: "room description", get: ->(r) { r.description },
                    set: ->(r, v, _c) { r.description = v.to_s[0, Entity::MAX_DESCRIPTION] }),
          Field.new(name: "keywords", help: "words that refer to the room", get: ->(r) { r.keywords },
                    set: ->(r, v, _c) { r.keywords = edit_list(r.keywords, v) }),
          Field.new(name: "flags", help: "room flags (+dark -safe); see 'redit flags'",
                    get: ->(r) { r.flags.to_a.sort },
                    set: lambda do |r, v, c|
                      list = Attributes.check_flags(edit_list(r.flags.to_a, v))
                      known = Validator.room_flags(c.engine.content, c.engine)
                      unknown = list - known
                      raise ValidationError, "unknown room flags #{unknown.join(', ')} (known: #{known.join(', ')})" unless unknown.empty?
                      r.replace_flags(list)
                    end),
          Field.new(name: "coords", help: "map coordinates 'x y [z]', or none",
                    get: ->(r) { r.coords }, set: ->(r, v, _c) { r.world ? r.coords = (none?(v) ? nil : v) : r.load_coords(none?(v) ? nil : v) }),
          Field.new(name: "props", help: "JSON properties for content packs",
                    get: ->(r) { r.props }, set: ->(r, v, _c) { r.replace_props(Props.check!(json(v))) }),
          *attr_fields(reader: ->(r) { r.attrs }, writer: ->(r, k, v) { r.set_attr(k, v) })
        ]
      end

      def exit
        [
          Field.new(name: "to", help: "destination room id", get: ->(e) { e.to },
                    set: lambda do |e, v, c|
                      ref = ID.qualify(v.to_s.downcase, c.scope.area.key)
                      raise ValidationError, "no room #{ref}" unless c.scope.find_room(ref)
                      e.to = ref
                    end),
          Field.new(name: "description", help: "what 'look <dir>' shows", get: ->(e) { e.description },
                    set: ->(e, v, _c) { e.description = text(v, 500) }),
          Field.new(name: "flags", help: "+door +closed +locked +hidden +secret +one_way (and -)",
                    get: ->(e) { e.flags.to_a.sort },
                    set: lambda do |e, v, _c|
                      wanted = edit_list(e.flags.to_a, v)
                      bad = wanted - Exit::FLAGS
                      raise ValidationError, "unknown exit flags #{bad.join(', ')} (#{Exit::FLAGS.join(', ')})" unless bad.empty?
                      (e.flags.to_a - wanted).each { |f| e.clear_flag(f) }
                      wanted.each { |f| e.set_flag(f) }
                    end),
          Field.new(name: "door_name", help: "name of the door (gate, hatch...)", get: ->(e) { e.door_name },
                    set: ->(e, v, _c) { e.door_name = none?(v) ? nil : text(v, 40) }),
          Field.new(name: "key", help: "item prototype id that locks/unlocks it", get: ->(e) { e.key },
                    set: ->(e, v, c) { e.key = none?(v) ? nil : ID.qualify(v.to_s.downcase, c.scope.area.key) }),
          Field.new(name: "requires", help: "conditions, e.g. time:night season:!winter item:keep:badge, or a combined one: item:keep:badge or role:builder",
                    get: ->(e) { conditions(e.requires) }, set: ->(e, v, _c) { e.requires = none?(v) ? [] : edit_conditions(e.requires, v) }),
          Field.new(name: "cost", help: "extra movement cost", get: ->(e) { e.cost },
                    set: ->(e, v, _c) { e.cost = none?(v) ? nil : num(v, 0, 1000) }),
          Field.new(name: "duration", help: "extra travel seconds (0..60)", get: ->(e) { e.duration },
                    set: ->(e, v, _c) { e.duration = none?(v) ? nil : num(v, 0, 60) }),
          Field.new(name: "expires", help: "seconds until the exit vanishes, or none (permanent)",
                    get: ->(e) { e.expires_at && "#{(e.expires_at - Time.now.to_f).round}s left" },
                    set: ->(e, v, _c) { e.expires_at = none?(v) ? nil : (Time.now.to_f + num(v, 1, 31_536_000)).round(3) }),
          Field.new(name: "durability", help: "damage it takes to break (destructible doors), or none",
                    get: ->(e) { e.durability }, set: ->(e, v, _c) { e.durability = none?(v) ? nil : num(v, 1, 1_000_000).to_i }),
          Field.new(name: "damage", help: "current damage (0 repairs)", get: ->(e) { e.damage },
                    set: lambda do |e, v, _c|
                      e.damage = num(v, 0, 1_000_000).to_i
                      e.damage >= e.durability.to_i && e.destructible? ? e.set_flag("destroyed") : e.clear_flag("destroyed")
                    end),
          Field.new(name: "targets", help: "dynamic destinations (room ids); with mode", get: ->(e) { e.targets },
                    set: ->(e, v, c) { e.targets = none?(v) ? [] : edit_list(e.targets, v).map { |t| ID.qualify(t, c.scope.area.key) } }),
          Field.new(name: "mode", help: "dynamic choice: random, hourly, daily, resolver:<id>", get: ->(e) { e.mode },
                    set: ->(e, v, _c) { e.mode = Exit.check_mode(none?(v) ? nil : v) }),
          Field.new(name: "leave_msg", help: "shown when someone leaves ($n = name)", get: ->(e) { e.leave_msg },
                    set: ->(e, v, _c) { e.leave_msg = none?(v) ? nil : text(v, 200) }),
          Field.new(name: "arrive_msg", help: "shown when someone arrives ($n = name)", get: ->(e) { e.arrive_msg },
                    set: ->(e, v, _c) { e.arrive_msg = none?(v) ? nil : text(v, 200) })
        ]
      end

      def json_or_id(v)
        s = v.to_s.strip
        s.start_with?("{") ? json(s) : s.downcase
      end

      def num(v, min, max)
        f = Float(v.to_s, exception: false) or raise ValidationError, "a number between #{min} and #{max}"
        raise ValidationError, "between #{min} and #{max}" unless f.between?(min, max)

        f == f.to_i ? f.to_i : f
      end

      def prototype(kind)
        common = [
          Field.new(name: "name", help: "short name (a brass lantern)", get: ->(p) { p["name"] },
                    set: ->(p, v, _c) { p["name"] = text(v, Entity::MAX_NAME) }),
          Field.new(name: "description", help: "long description", get: ->(p) { p["description"] },
                    set: ->(p, v, _c) { p["description"] = v.to_s[0, Entity::MAX_DESCRIPTION] }),
          Field.new(name: "keywords", help: "words that refer to it", get: ->(p) { p["keywords"] },
                    set: ->(p, v, _c) { p["keywords"] = edit_list(Array(p["keywords"]), v) }),
          Field.new(name: "flags", help: "flags (+light -ephemeral)", get: ->(p) { p["flags"] },
                    set: ->(p, v, _c) { p["flags"] = Attributes.check_flags(edit_list(Array(p["flags"]), v)) }),
          Field.new(name: "props", help: "JSON properties for content packs", get: ->(p) { p["props"] },
                    set: ->(p, v, _c) { p["props"] = json(v) })
        ]
        if kind == "npc"
          common + [
            Field.new(name: "behaviors", help: "behaviour names from content packs (+a -b)", get: ->(p) { p["behaviors"] },
                      set: ->(p, v, _c) { p["behaviors"] = edit_list(Array(p["behaviors"]), v) }),
            Field.new(name: "routine", help: 'JSON list: [{"at":"06:00","goto":"town:market","say":"..."}]',
                      get: ->(p) { p["routine"] }, set: ->(p, v, _c) { p["routine"] = none?(v) ? [] : json(v) }),
            Field.new(name: "route", help: '{"rooms":["a:x","a:y"],"interval":20,"mode":"loop","hours":"8-18"}',
                      get: ->(p) { p["route"] }, set: ->(p, v, _c) { none?(v) ? p.data.delete("route") : p["route"] = json(v) }),
            Field.new(name: "reactions", help: '{"weather":{"rain":{"goto":"town:inn"}},"phase":{"night":{"emote":"yawns."}}}',
                      get: ->(p) { p["reactions"] }, set: ->(p, v, _c) { none?(v) ? p.data.delete("reactions") : p["reactions"] = json(v) }),
            Field.new(name: "speed", help: "seconds per step when walking (0.5-60; none = world default)",
                      get: ->(p) { p["speed"] }, set: ->(p, v, _c) { p["speed"] = none?(v) ? nil : v.to_s }),
            Field.new(name: "faction", help: "faction record id this NPC belongs to (none to clear)",
                      get: ->(p) { p["faction"] }, set: ->(p, v, _c) { p["faction"] = none?(v) ? nil : v.to_s.downcase }),
            Field.new(name: "greeting", help: "what the NPC says when talked to",
                      get: ->(p) { p["greeting"] }, set: ->(p, v, _c) { p["greeting"] = none?(v) ? nil : v.to_s }),
            Field.new(name: "mind", help: 'autonomy: {"home":"a:r","work":"a:r","occupation":"baker","traits":{"sociability":0.8},...}',
                      get: ->(p) { p["mind"] }, set: ->(p, v, _c) { p["mind"] = none?(v) ? nil : json(v) }),
            Field.new(name: "stats", help: 'statistic defaults: {"strength":40,"intelligence":null} (null = lacks it; none = no statistics)',
                      get: ->(p) { p["stats"] }, set: ->(p, v, _c) { p["stats"] = none?(v) ? nil : json(v) }),
            Field.new(name: "resources", help: 'resources: {"health":{"max":200,"start":"full"},"stamina":50,"energy":null} (null = lacks it; none = defaults)',
                      get: ->(p) { p["resources"] }, set: ->(p, v, _c) { p["resources"] = none?(v) ? nil : json(v) }),
            Field.new(name: "layout", help: "body layout id (equipment slots); none = the default",
                      get: ->(p) { p["layout"] }, set: ->(p, v, _c) { p["layout"] = none?(v) ? nil : v.to_s.downcase }),
            Field.new(name: "loot", help: "loot table id (what it would yield; used by later systems)",
                      get: ->(p) { p["loot"] }, set: ->(p, v, _c) { p["loot"] = none?(v) ? nil : v.to_s.downcase }),
            Field.new(name: "equip", help: "item prototypes it is spawned wearing: area:sword area:helm",
                      get: ->(p) { p["equip"] }, set: ->(p, v, c) { p["equip"] = none?(v) ? nil : v.to_s.split(/[\s,]+/).map { |r| ID.qualify(r.downcase, c.scope.area.key) } }),
            Field.new(name: "dialogue", help: "dialogue id (record or content pack) used by talk",
                      get: ->(p) { p["dialogue"] }, set: ->(p, v, _c) { p["dialogue"] = none?(v) ? nil : v.to_s.downcase }),
            APPEARANCE_FIELD
          ]
        else
          common + [
            Field.new(name: "capacity", help: "container capacity (0 = not a container)", get: ->(p) { p["capacity"] },
                      set: ->(p, v, _c) { p["capacity"] = num(v, 0, 10_000).to_i }),
            Field.new(name: "key", help: "prototype id of the key that opens it", get: ->(p) { p["key"] },
                      set: ->(p, v, c) { p["key"] = none?(v) ? nil : ID.qualify(v.to_s.downcase, c.scope.area.key) }),
            Field.new(name: "value", help: "base price in the world currency (shops add markup)",
                      get: ->(p) { p["value"] }, set: ->(p, v, _c) { p["value"] = none?(v) ? nil : v.to_s }),
            Field.new(name: "mechanism", help: 'states, actions, effects, links, durability, furniture (JSON or a content id)',
                      get: ->(p) { p["mechanism"] }, set: ->(p, v, _c) { p["mechanism"] = none?(v) ? nil : json_or_id(v) }),
            Field.new(name: "resource", help: '{"yields":"a:ore","quantity":10,"regen":{"amount":1,"every":300},...} or a content id',
                      get: ->(p) { p["resource"] }, set: ->(p, v, _c) { p["resource"] = none?(v) ? nil : json_or_id(v) }),
            Field.new(name: "gear", help: 'equipment and crafting data: {"category":"weapon","material":"steel","weapon":{"class":"sword"},...} (docs/EQUIPMENT.md)',
                      get: ->(p) { p["gear"] }, set: ->(p, v, _c) { p["gear"] = none?(v) ? nil : json(v) }),
            APPEARANCE_FIELD
          ]
        end
      end

      def terrain
        Terrain::FIELDS.map do |key, type|
          Field.new(name: key, help: "terrain #{key} (#{type})", get: ->(t) { t[:data][key] },
                    set: lambda do |t, v, _c|
                      data = t[:data].dup
                      if none?(v)
                        data.delete(key)
                      else
                        data[key] = Terrain.coerce(type, key, type == :list ? edit_list(Array(data[key]), v) : v)
                      end
                      t[:data] = Terrain.check_data(t[:id], data)
                    end)
        end
      end

      def record(type)
        Records.fields(type).map do |key, ftype|
          Field.new(name: key, help: "#{type} #{key} (#{ftype})", kind: ftype, get: ->(r) { r[:data][key] },
                    set: lambda do |r, v, _c|
                      data = r[:data].dup
                      if none?(v)
                        data.delete(key)
                      else
                        value = %i[list refs].include?(ftype) ? edit_list(Array(data[key]), v) : v
                        value = json(v) if ftype == :hash && !v.is_a?(Hash)
                        data[key] = value
                      end
                      checked = Records.check(type, data)
                      WorldEvents.parse_schedule(checked["schedule"]) if type == "event" && checked["schedule"]
                      r[:data] = checked
                    end)
        end
      end
    end
  end
end
