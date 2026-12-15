# frozen_string_literal: true

module YamiMUD
  # Player construction and base building (1.0.0): blueprints that players
  # plan as projects on a site, build in stages with materials, money,
  # labour and time, and that stand as structures: rooms and exits of their
  # own, fixtures, doors and locks, functions (a workshop's station, a
  # warehouse's storage, a farm's produce, a generator's power), durability,
  # upkeep, upgrades and, for military works, objectives of the warfare
  # system.
  #
  # It owns no land, no money and no fighting. Who may build where is the
  # property system's (a structure on a property is part of it: its owners,
  # roles, leases and keys are the property's) and the territory system's
  # (its construction policy and permits); materials are items held in the
  # economy's escrow until a stage uses them; money is ledger operations
  # with one-time ids; rooms are the world's own rooms, saved with their
  # area; a wall under siege is a warfare objective (register_structure!).
  #
  # Genre-independent and classless: categories, blueprints, zones,
  # utilities, workers, functions and every limit are data from content
  # packs (Construction::PackDSL) and builders' records. Without
  # definitions, or with construction.enabled false, the system is dormant
  # (docs/CONSTRUCTION.md).
  module Construction
    # What a blueprint makes.
    #   building   rooms of its own, joined to the site by an entrance
    #   expansion  more rooms for a structure that stands (floors, cellars, corridors)
    #   fixture    something in a room that is there already (a workbench, a generator, a tower)
    #   barrier    something on an exit of the site (a wall, a gate, a barricade)
    #   link       a way between two rooms that are there already (a road, a bridge, a tunnel)
    KINDS_OF_WORK = %w[building expansion fixture barrier link].freeze

    PROJECT_STATES = %w[planned active completed cancelled].freeze
    PROJECT_KINDS = %w[build upgrade rebuild].freeze
    STRUCTURE_STATES = %w[standing damaged ruined abandoned].freeze

    # Who may own what is built (the property system's owner references).
    OWNER_KINDS = %w[c faction org biz gov].freeze
    # Where a blueprint may stand.
    PLACES = %w[property wilderness public].freeze

    # What a role may do at a structure that is not part of a property (one
    # that is asks the property: PROPERTY_PERM).
    PERMISSIONS = %w[enter use storage collect build manage demolish].freeze
    ROLES = %w[owner co_owner tenant employee faction party guest public].freeze
    DEFAULT_ROLES = {
      "owner" => PERMISSIONS,
      "co_owner" => PERMISSIONS - %w[demolish],
      "tenant" => %w[enter use storage collect],
      "employee" => %w[enter use storage],
      "faction" => %w[enter use],
      "party" => %w[enter],
      "guest" => %w[enter],
      "public" => []
    }.freeze
    # A structure on a property: the property's own permissions decide.
    PROPERTY_PERM = { "enter" => "enter", "use" => "enter", "storage" => "storage", "collect" => "withdraw", "build" => "remodel",
                      "manage" => "remodel", "demolish" => "remodel" }.freeze

    # Functions the engine carries out itself (a pack's construction_function
    # hooks add their own, under any other name).
    #   flags       room flags (what the other systems read: premises, repair, stable, infirmary, safe...)
    #   props       room properties (a crafting station: {station: {type: "forge"}})
    #   storage     {capacity:} items kept in its rooms
    #   healing     {amount:, every:, resource:} restores those inside
    #   production  {item:, count:, every:, max:, inputs: {item: n}} makes goods to collect
    #   housing     {proto:, count:, respawn_seconds:} NPC personnel
    #   research    {level:} a facility level scripts read (facility_level)
    #   headquarters  the owning faction's headquarters
    #   facility    {kind: level} named facility levels scripts read
    BUILTIN_FUNCTIONS = %w[flags props storage healing production housing research headquarters facility].freeze

    ID = Gear::ID
    MAX_NAME = 60
    MAX_DESCRIPTION = 2000
    MAX_BLUEPRINT_ROOMS = 24
    MAX_STAGES = 12

    KINDS = {
      category: { record: "construction_category", dsl: :construction_category, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "military" => { type: :bool },
        "max_per_owner" => { type: :int, min: 0, max: 100_000 }, "tags" => { type: :ids }, "order" => { type: :int }
      } },
      blueprint: { record: "construction_blueprint", dsl: :construction_blueprint, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "category" => { type: :id },
        "kind" => { type: :choice, in: KINDS_OF_WORK }, "materials" => { type: :hash }, "cost" => { type: :hash },
        "seconds" => { type: :num, min: 0, max: 31_536_000 }, "work" => { type: :num, min: 0, max: 1_000_000 },
        "tools" => { type: :list }, "requires" => { type: :json }, "stages" => { type: :json },
        "upgrade_stages" => { type: :json }, "site" => { type: :hash },
        "rooms" => { type: :json }, "entrance" => { type: :id }, "directions" => { type: :list },
        "max_rooms" => { type: :int, min: 0, max: 200 }, "size" => { type: :int, min: 0, max: 1000 },
        "durability" => { type: :int, min: 1, max: 100_000_000 }, "material" => { type: :string },
        "resistances" => { type: :hash }, "decay" => { type: :hash }, "ownership" => { type: :hash },
        "upgrades" => { type: :ids }, "maintenance" => { type: :hash }, "tax" => { type: :hash }, "repair" => { type: :hash },
        "functions" => { type: :hash }, "utilities" => { type: :hash }, "warfare" => { type: :hash },
        "fixtures" => { type: :json }, "recover" => { type: :num, min: 0, max: 100 }, "workers" => { type: :ids },
        "access" => { type: :hash }, "door" => { type: :hash }, "room_functions" => { type: :hash }, "appearance" => { type: :text }, "expands" => { type: :ids },
        "tags" => { type: :ids }, "order" => { type: :int }
      } },
      zone: { record: "construction_zone", dsl: :construction_zone, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "areas" => { type: :ids }, "rooms" => { type: :list },
        "room_flag" => { type: :id }, "categories" => { type: :ids }, "deny_categories" => { type: :ids },
        "owners" => { type: :list }, "wilderness" => { type: :bool }, "public" => { type: :bool }, "barriers" => { type: :bool },
        "links" => { type: :bool }, "max_structures" => { type: :int, min: 0, max: 1_000_000 },
        "max_rooms" => { type: :int, min: 0, max: 1_000_000 }, "order" => { type: :int }
      } },
      utility: { record: "construction_utility", dsl: :construction_utility, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "unit" => { type: :string }, "order" => { type: :int }
      } },
      worker: { record: "construction_worker", dsl: :construction_worker, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "kind" => { type: :choice, in: %w[npc contractor equipment] },
        "rate" => { type: :num, min: 0.01, max: 1_000_000 }, "wage" => { type: :hash }, "item" => { type: :ref },
        "max_per_project" => { type: :int, min: 1, max: 1000 }, "max_hours" => { type: :num, min: 0.01, max: 8760 },
        "requires" => { type: :json }, "categories" => { type: :ids }, "order" => { type: :int }
      } },
      policy: { record: "construction_policy", dsl: nil, fields: {
        "enabled" => { type: :bool }, "tick" => { type: :num, min: 1, max: 3600 },
        "staff_role" => { type: :choice, in: Permissions::ROLES }, "unzoned" => { type: :choice, in: %w[deny allow] },
        "property_building" => { type: :bool }, "max_projects_per_character" => { type: :int, min: 1, max: 1000 },
        "max_structures_per_owner" => { type: :int, min: 1, max: 100_000 },
        "max_structures_per_site" => { type: :int, min: 1, max: 1000 }, "max_rooms_per_structure" => { type: :int, min: 1, max: 200 },
        "max_rooms_per_area" => { type: :int, min: 0, max: 1_000_000 }, "max_rooms_total" => { type: :int, min: 0, max: 10_000_000 },
        "work_seconds" => { type: :num, min: 0, max: 86_400 }, "work_amount" => { type: :num, min: 0.01, max: 10_000 },
        "project_idle_days" => { type: :num, min: 0, max: 3650 }, "abandon_days" => { type: :num, min: 0, max: 3650 },
        "claim_days" => { type: :num, min: 0, max: 3650 }, "demolish_days" => { type: :num, min: 0, max: 3650 },
        "recover_percent" => { type: :num, min: 0, max: 100 }, "repair_step" => { type: :num, min: 1, max: 100 },
        "reinforce_max" => { type: :num, min: 1, max: 10 }, "rebuild_percent" => { type: :num, min: 0, max: 100 },
        "descriptions" => { type: :choice, in: %w[free approval off] }, "utility_scope" => { type: :choice, in: %w[area property owner] },
        "war" => { type: :hash }, "keys" => { type: :int, min: 0, max: 100 }, "key" => { type: :ref }, "guest_hours" => { type: :num, min: 0.01, max: 8760 },
        "max_contributors" => { type: :int, min: 1, max: 10_000 }, "announce" => { type: :bool }, "protocol" => { type: :bool },
        "audit_size" => { type: :int, min: 0, max: 100_000 }, "history_size" => { type: :int, min: 0, max: 10_000 },
        "max_catchup" => { type: :int, min: 1, max: 1000 }
      } }
    }.freeze

    # war: what a conquest does to military structures (never to others).
    #   transfer  categories (or "military") whose structures pass to whoever takes their objective
    #   destroy   categories whose structures fall into ruin when their objective is taken
    DEFAULT_WAR = { "transfer" => [], "destroy" => [] }.freeze

    DEFAULT_POLICY = {
      "enabled" => true, "tick" => 30.0, "staff_role" => "admin", "unzoned" => "deny", "property_building" => true,
      "max_projects_per_character" => 3, "max_structures_per_owner" => 12, "max_structures_per_site" => 4,
      "max_rooms_per_structure" => 12, "max_rooms_per_area" => 300, "max_rooms_total" => 5000, "work_seconds" => 10.0,
      "work_amount" => 1.0, "project_idle_days" => 14.0, "abandon_days" => 30.0, "claim_days" => 7.0, "demolish_days" => 0.0,
      "recover_percent" => 50.0, "repair_step" => 10.0, "reinforce_max" => 1.5, "rebuild_percent" => 50.0,
      "descriptions" => "free", "utility_scope" => "area", "war" => DEFAULT_WAR, "keys" => 5, "key" => nil, "guest_hours" => 24.0,
      "max_contributors" => 50, "announce" => true, "protocol" => true, "audit_size" => 5000, "history_size" => 100,
      "max_catchup" => 10
    }.freeze

    BLUEPRINT_DEFAULTS = { "kind" => "building", "durability" => 100, "size" => 1 }.freeze

    KIND_BY_RECORD = KINDS.to_h { |k, v| [v[:record], k] }.freeze
    RECORD_TYPES = KINDS.to_h do |_k, v|
      fields = v[:fields].transform_values do |f|
        case f[:type]
        when :string, :choice then :string
        when :text then :text
        when :num then :num
        when :int then :int
        when :bool then :bool
        when :id then :id
        when :ids, :list then :list
        when :ref then :ref
        when :hash then :hash
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    module_function

    def field(name, spec, v) = Gear.field(name, spec, v)
    def num!(v, what, min: nil, max: nil) = Extraction.num!(v, what, min: min, max: max)
    def keys!(h, allowed, what) = Extraction.keys!(h, allowed, what)
    def money!(h, what) = Territory.money!(h, what)
    def materials!(h, what) = Territory.materials!(h, what)

    def id!(v, what)
      s = v.to_s.downcase
      raise ValidationError, "#{what} must be an id (lowercase letters, digits, _)" unless ID.match?(s)

      s
    end

    # A name players give (a structure, a room): plain text, no colour or
    # control codes, 2 to MAX_NAME characters.
    def name!(v, what = "name")
      s = v.to_s.strip.gsub(/\s+/, " ")
      raise ValidationError, "#{what} must be 2 to #{MAX_NAME} characters" unless s.length.between?(2, MAX_NAME)
      raise ValidationError, "#{what} may use letters, digits, spaces and - ' , ." unless s.match?(/\A[\p{L}\p{N}][\p{L}\p{N} ',.-]*\z/)

      s
    end

    # A description players write: printable text, no colour codes (braces)
    # or control characters, 10 to MAX_DESCRIPTION characters.
    def description!(v, what = "description")
      s = v.to_s.strip.gsub(/[ \t]+/, " ")
      raise ValidationError, "#{what} must be 10 to #{MAX_DESCRIPTION} characters" unless s.length.between?(10, MAX_DESCRIPTION)
      raise ValidationError, "#{what} may not use colour codes or control characters" if s.match?(/[{}\e\x00-\x09\x0b-\x1f\x7f]/)

      s
    end

    # tools: prototype ids, or "tag:<tag>" (an item whose construction_tool
    # property or prototype property names the tag).
    def tools!(list, what)
      raise ValidationError, "#{what} is a list of prototype ids or tag:<name>" unless list.is_a?(Array)

      list.map do |t|
        s = t.to_s
        next s if s.match?(/\Atag:[a-z][a-z0-9_]{0,39}\z/) || YamiMUD::ID.ref?(s)

        raise ValidationError, "#{what}: #{s} must be a prototype id like area:key, or tag:<name>"
      end
    end

    STAGE_KEYS = %w[id name description materials cost seconds work tools requires].freeze

    def stages!(list, what = "stages")
      raise ValidationError, "#{what} is a list of stages" unless list.is_a?(Array) && !list.empty?
      raise ValidationError, "#{what}: at most #{MAX_STAGES} stages" if list.size > MAX_STAGES

      seen = {}
      list.map do |s|
        raise ValidationError, "#{what}: each stage is an object" unless s.is_a?(Hash)

        keys!(s, STAGE_KEYS, what)
        id = id!(s["id"] || s["name"].to_s.downcase.gsub(/[^a-z0-9]+/, "_").sub(/\A_+/, "")[0, 40], "#{what}.id")
        raise ValidationError, "#{what}: #{id} twice" if seen[id]

        seen[id] = true
        w = "#{what}.#{id}"
        out = { "id" => id, "name" => (s["name"] || id.tr("_", " ").capitalize).to_s[0, 60] }
        out["description"] = s["description"].to_s[0, 400] if s["description"]
        out["materials"] = materials!(s["materials"], "#{w}.materials").to_h { |k, n| [k.to_s, n.to_i] } if s["materials"]
        out["cost"] = money!(s["cost"], "#{w}.cost") if s["cost"]
        out["seconds"] = num!(s["seconds"], "#{w}.seconds", min: 0, max: 31_536_000).to_f if s["seconds"]
        out["work"] = num!(s["work"], "#{w}.work", min: 0, max: 1_000_000).to_f if s["work"]
        out["tools"] = tools!(s["tools"], "#{w}.tools") if s["tools"]
        out["requires"] = s["requires"] if s["requires"]
        out
      end
    end

    ROOM_KEYS = %w[key name description attrs flags props function exits restricted fixtures].freeze

    # rooms: [{key, name, description, attrs, flags, props, function, restricted, fixtures,
    #          exits: {direction: key | {to: key, door: "name", locked: bool}}}]
    def rooms!(list, what = "rooms")
      raise ValidationError, "#{what} is a list of rooms" unless list.is_a?(Array)
      raise ValidationError, "#{what}: at most #{MAX_BLUEPRINT_ROOMS} rooms" if list.size > MAX_BLUEPRINT_ROOMS

      keys = list.map { |r| r.is_a?(Hash) ? r["key"].to_s : "" }
      raise ValidationError, "#{what}: each room needs a key of its own" unless keys.all? { |k| ID.match?(k) } && keys.uniq.size == keys.size

      list.each do |r|
        w = "#{what}.#{r['key']}"
        keys!(r, ROOM_KEYS, w)
        raise ValidationError, "#{w} needs a name" if r["name"].to_s.strip.empty?
        raise ValidationError, "#{w}.attrs is an object" if r["attrs"] && !r["attrs"].is_a?(Hash)

        (r["attrs"] || {}).each { |k, v| Attributes.check(k, v) }
        raise ValidationError, "#{w}.restricted: #{ROLES.join(', ')}" if r["restricted"] && !ROLES.include?(r["restricted"].to_s)

        (r["exits"] || {}).each do |dir, to|
          d = Directions.normalize(dir.to_s)
          raise ValidationError, "#{w}.exits: #{dir} is not a direction with a way back" unless d && Directions.reverse(d)

          t = to.is_a?(Hash) ? to["to"].to_s : to.to_s
          raise ValidationError, "#{w}.exits.#{dir}: no room #{t} in this blueprint" unless keys.include?(t) && t != r["key"]

          keys!(to, %w[to door locked], "#{w}.exits.#{dir}") if to.is_a?(Hash)
        end
        fixtures!(r["fixtures"], "#{w}.fixtures") if r["fixtures"]
      end
      list
    end

    def fixtures!(list, what)
      raise ValidationError, "#{what} is a list of prototype ids" unless list.is_a?(Array) && list.all? { |f| YamiMUD::ID.ref?(f.to_s) }

      list
    end

    CHARGE_KEYS = %w[amount currency every grace to materials decay].freeze

    # maintenance / tax: {amount, currency, every (hours), grace (hours), to, materials, decay (durability lost when unpaid)}
    def charge!(h, what)
      raise ValidationError, "#{what} is an object" unless h.is_a?(Hash)

      keys!(h, CHARGE_KEYS, what)
      num!(h["amount"], "#{what}.amount", min: 0, max: 1_000_000_000) if h.key?("amount")
      num!(h["every"] || 24, "#{what}.every", min: 0.01, max: 8760)
      num!(h["grace"], "#{what}.grace", min: 0, max: 8760) if h.key?("grace")
      num!(h["decay"], "#{what}.decay", min: 0, max: 100_000_000) if h.key?("decay")
      materials!(h["materials"], "#{what}.materials") if h["materials"]
      h
    end

    def check_record(type, rec)
      kind = KIND_BY_RECORD[type] or return rec
      spec = KINDS[kind][:fields]
      rec.each do |k, v|
        next if %w[enabled notes].include?(k)

        f = spec[k] or raise ValidationError, "#{type}: unknown field #{k}"
        field(k, f, v) unless v.nil?
      end
      Registry.check_shape!(kind, rec) unless kind == :policy
      rec
    end
  end
end
