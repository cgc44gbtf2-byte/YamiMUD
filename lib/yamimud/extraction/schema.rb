# frozen_string_literal: true

module YamiMUD
  # Resource extraction and regeneration (1.0.0): resources that can be
  # taken from the world (ore, timber, fish, herbs, stone, scrap, or
  # anything a game names), the deposits that hold them in rooms, areas and
  # objects, the activities that take them (mining, logging, fishing,
  # gathering, quarrying, drilling, salvaging, restoring, surveying,
  # prospecting...), the qualities they come in, and automated machines.
  # Genre-independent and classless: every resource, category, quality,
  # activity, deposit type, machine and the policy are definitions declared
  # by content packs (Extraction::PackDSL) and refined by builders as global
  # records; nothing names a profession. Without definitions the system is
  # dormant (docs/EXTRACTION.md).
  #
  # It is not the 0.9.0 resource nodes (items with "resource" data and the
  # `gather` command, Interact::System), which keep working as they were;
  # nor the RPG resources (Health, Stamina...), which it only spends.
  module Extraction
    REGEN_MODELS = %w[none continuous interval percent seasonal environmental assisted conditional].freeze
    DEPOSIT_KINDS = %w[renewable nonrenewable exhaustible].freeze
    VISIBILITY = %w[visible hidden concealed].freeze
    MODES = %w[extract survey prospect restore].freeze
    OVERFLOW = %w[drop refuse container].freeze
    SHARE = %w[private party].freeze
    HAZARD_ON = %w[any success failure critical].freeze

    # Requirement keys of an access spec (docs/EXTRACTION.md#ownership-and-access).
    ACCESS_KEYS = %w[public owners characters accounts flags props standing role license rules any].freeze

    REGEN_KEYS = %w[model rate every amount percent delay seasons weather conditions requires rule max].freeze
    ENV_KEYS = %w[seasons weather time terrain indoors conditions without modifiers].freeze
    DISCOVERY_KEYS = %w[difficulty methods tools flags requires message].freeze
    FEE_KEYS = %w[amount currency per to].freeze
    EFFECT_KEYS = %w[below clear_above condition scope intensity message quality_decline].freeze
    TOOL_KEYS = %w[activities resources categories power speed efficiency max_yield wear costs requires].freeze
    MACHINE_STATE_KEYS = %w[dep on t fuel store hp by cycle out].freeze

    KINDS = {
      category: { record: "extraction_category", dsl: :extraction_category, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "order" => { type: :int }
      } },
      quality: { record: "extraction_quality", dsl: :extraction_quality, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "rank" => { type: :int, min: -100, max: 100 },
        "value" => { type: :num, min: 0, max: 1000 }, "gear" => { type: :id }, "color" => { type: :id }, "order" => { type: :int }
      } },
      resource: { record: "extraction_resource", dsl: :extraction_resource, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "category" => { type: :id },
        "rarity" => { type: :id }, "item" => { type: :ref }, "items" => { type: :hash }, "qualities" => { type: :hash },
        "purity" => { type: :list }, "weight" => { type: :num, min: 0, max: 1_000_000 }, "volume" => { type: :num, min: 0, max: 1_000_000 },
        "value" => { type: :num, min: 0, max: 1_000_000_000 }, "tools" => { type: :ids }, "requires" => { type: :json },
        "difficulty" => { type: :num, min: 0, max: 1000 }, "environment" => { type: :hash }, "regen" => { type: :hash },
        "yield" => { type: :list }, "byproducts" => { type: :list }, "rare" => { type: :list }, "hazards" => { type: :list },
        "contamination" => { type: :hash }, "processing" => { type: :hash }, "order" => { type: :int }
      } },
      activity: { record: "extraction_activity", dsl: :extraction_activity, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "mode" => { type: :choice, in: MODES },
        "command" => { type: :id }, "aliases" => { type: :ids }, "verb" => { type: :string },
        "resources" => { type: :ids }, "categories" => { type: :ids }, "tools" => { type: :ids }, "held" => { type: :bool },
        "skill" => { type: :id }, "requires" => { type: :json }, "seconds" => { type: :num, min: 0, max: 86_400 },
        "repeat" => { type: :int, min: 1, max: 1000 }, "costs" => { type: :hash }, "consumes" => { type: :hash },
        "wear" => { type: :num, min: 0, max: 1000 }, "mounted" => { type: :bool }, "vehicle" => { type: :bool },
        "difficulty" => { type: :num, min: -1000, max: 1000 }, "advance" => { type: :hash }, "restores" => { type: :list },
        "message" => { type: :string }, "room_message" => { type: :string }, "done" => { type: :string },
        "help" => { type: :text }, "formula" => { type: :id }, "order" => { type: :int }
      } },
      deposit_type: { record: "deposit_type", dsl: :deposit_type, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "kind" => { type: :choice, in: DEPOSIT_KINDS },
        "resources" => { type: :hash }, "capacity" => { type: :num, min: 0, max: 1_000_000_000 },
        "initial" => { type: :num, min: 0, max: 1_000_000_000 }, "quality" => { type: :hash },
        "difficulty" => { type: :num, min: 0, max: 1000 }, "visibility" => { type: :choice, in: VISIBILITY },
        "discovery" => { type: :hash }, "regen" => { type: :hash }, "low" => { type: :num, min: 0, max: 1 },
        "extractors" => { type: :int, min: 0, max: 1000 }, "environment" => { type: :hash }, "access" => { type: :hash },
        "owner" => { type: :string }, "fee" => { type: :hash }, "effects" => { type: :list },
        "restorable" => { type: :bool }, "machines" => { type: :bool }, "order" => { type: :int }
      } },
      deposit: { record: "extraction_deposit", dsl: :deposit, fields: {
        "type" => { type: :id }, "name" => { type: :string }, "description" => { type: :text },
        "room" => { type: :ref }, "area" => { type: :id }, "resources" => { type: :hash },
        "capacity" => { type: :num, min: 0, max: 1_000_000_000 }, "initial" => { type: :num, min: 0, max: 1_000_000_000 },
        "quality" => { type: :hash }, "difficulty" => { type: :num, min: 0, max: 1000 }, "kind" => { type: :choice, in: DEPOSIT_KINDS },
        "visibility" => { type: :choice, in: VISIBILITY }, "discovery" => { type: :hash }, "regen" => { type: :hash },
        "low" => { type: :num, min: 0, max: 1 }, "extractors" => { type: :int, min: 0, max: 1000 },
        "environment" => { type: :hash }, "access" => { type: :hash }, "owner" => { type: :string }, "fee" => { type: :hash },
        "effects" => { type: :list }, "restorable" => { type: :bool }, "machines" => { type: :bool }, "order" => { type: :int }
      } },
      machine: { record: "extraction_machine", dsl: :extraction_machine, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "items" => { type: :refs },
        "activity" => { type: :id }, "resources" => { type: :ids }, "categories" => { type: :ids },
        "rate" => { type: :num, min: 0, max: 1_000_000 }, "storage" => { type: :int, min: 1, max: 1_000_000 },
        "fuel" => { type: :hash }, "cost" => { type: :hash }, "install" => { type: :hash },
        "wear" => { type: :num, min: 0, max: 1_000_000 }, "durability" => { type: :num, min: 1, max: 1_000_000 },
        "repair" => { type: :hash }, "quality" => { type: :num, min: -10, max: 10 }, "skill" => { type: :num, min: 0, max: 1000 },
        "order" => { type: :int }
      } },
      policy: { record: "extraction_policy", dsl: nil, fields: {
        "enabled" => { type: :bool }, "overflow" => { type: :choice, in: OVERFLOW }, "downtime_regen" => { type: :bool },
        "max_elapsed_hours" => { type: :num, min: 0, max: 1_000_000 }, "machine_tick" => { type: :num, min: 5, max: 86_400 },
        "base_chance" => { type: :num, min: 0, max: 1 }, "min_chance" => { type: :num, min: 0, max: 1 },
        "max_chance" => { type: :num, min: 0, max: 1 }, "crit_chance" => { type: :num, min: 0, max: 1 },
        "crit_multiplier" => { type: :num, min: 1, max: 100 }, "skill_yield" => { type: :num, min: 0, max: 100 },
        "quality_skill" => { type: :num, min: 1, max: 10_000 }, "degradation" => { type: :num, min: 0, max: 1 },
        "estimate_skill" => { type: :id }, "estimate_error" => { type: :num, min: 0, max: 1 },
        "share" => { type: :choice, in: SHARE }, "max_items" => { type: :int, min: 1, max: 1000 },
        "staff_role" => { type: :choice, in: Permissions::ROLES }, "protocol" => { type: :bool },
        "log_size" => { type: :int, min: 0, max: 100_000 }, "knowledge" => { type: :int, min: 0, max: 100_000 },
        "seconds" => { type: :num, min: 0, max: 86_400 }
      } }
    }.freeze

    DEFAULT_POLICY = {
      "enabled" => true, "overflow" => "drop", "downtime_regen" => true, "max_elapsed_hours" => 24.0 * 365,
      "machine_tick" => 60.0, "base_chance" => 0.75, "min_chance" => 0.05, "max_chance" => 0.98, "crit_chance" => 0.05,
      "crit_multiplier" => 2.0, "skill_yield" => 1.0, "quality_skill" => 50.0, "degradation" => 0.0,
      "estimate_skill" => nil, "estimate_error" => 0.5, "share" => "party", "max_items" => 50, "staff_role" => "admin",
      "protocol" => true, "log_size" => 2000, "knowledge" => 2000, "seconds" => 5.0
    }.freeze

    # What a deposit is when its type and its own definition say nothing.
    DEPOSIT_DEFAULTS = {
      "kind" => "renewable", "capacity" => 100.0, "difficulty" => 0.0, "visibility" => "visible", "low" => 0.25,
      "extractors" => 0, "restorable" => false, "machines" => true
    }.freeze

    ACTIVITY_DEFAULTS = { "mode" => "extract", "held" => false, "repeat" => 1, "wear" => 1.0, "mounted" => false, "vehicle" => false }.freeze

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
        when :ids, :refs then :list
        when :ref then :ref
        when :hash then :hash
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    module_function

    def field(name, spec, v)
      return Gear.json_value(v, name) if spec[:type] == :json

      Gear.field(name, spec, v)
    end

    # Studio record form checks (shape only; references when the draft is built).
    def check_record(type, rec)
      kind = KIND_BY_RECORD[type] or return rec
      spec = KINDS[kind][:fields]
      rec.each do |k, v|
        next if %w[enabled notes].include?(k)

        f = spec[k] or next
        field(k, f, v)
      end
      Registry.check_shape!(kind, rec)
      rec
    end

    def num!(v, what, min: nil, max: nil)
      f = Float(v.to_s, exception: false)
      raise ValidationError, "#{what} must be a number" unless f&.finite?
      raise ValidationError, "#{what} must be at least #{min}" if min && f < min
      raise ValidationError, "#{what} must be at most #{max}" if max && f > max

      f
    end

    def keys!(h, allowed, what)
      raise ValidationError, "#{what} must be an object" unless h.is_a?(Hash)

      bad = h.keys.map(&:to_s) - allowed
      raise ValidationError, "#{what}: unknown fields #{bad.join(', ')} (fields: #{allowed.join(', ')})" unless bad.empty?

      h
    end

    # [min, max] from a number or a two-number list.
    def range!(v, what, min: 0, max: 1_000_000)
      list = v.is_a?(Array) ? v : [v, v]
      raise ValidationError, "#{what} is a number or [min, max]" unless list.size == 2

      a, b = list.map { |x| num!(x, what, min: min, max: max) }
      raise ValidationError, "#{what}: min above max" if a > b

      [a, b]
    end

    def check_regen!(r, what)
      keys!(r, REGEN_KEYS, what)
      model = (r["model"] || "continuous").to_s
      raise ValidationError, "#{what}.model: #{REGEN_MODELS.join(', ')}" unless REGEN_MODELS.include?(model)

      num!(r["rate"], "#{what}.rate", min: 0) if r.key?("rate")
      num!(r["every"], "#{what}.every", min: 1) if r.key?("every")
      num!(r["amount"], "#{what}.amount", min: 0) if r.key?("amount")
      num!(r["percent"], "#{what}.percent", min: 0, max: 100) if r.key?("percent")
      num!(r["delay"], "#{what}.delay", min: 0) if r.key?("delay")
      num!(r["max"], "#{what}.max", min: 0, max: 1) if r.key?("max")
      %w[seasons weather conditions].each do |k|
        next unless r.key?(k)

        raise ValidationError, "#{what}.#{k} is {name: multiplier}" unless r[k].is_a?(Hash)

        r[k].each { |n, m| num!(m, "#{what}.#{k}.#{n}", min: 0, max: 100) }
      end
      case model
      when "interval" then raise ValidationError, "#{what}: interval regeneration needs every and amount" unless r["every"] && r["amount"]
      when "percent" then raise ValidationError, "#{what}: percent regeneration needs every and percent" unless r["every"] && r["percent"]
      when "seasonal" then raise ValidationError, "#{what}: seasonal regeneration needs seasons" unless r["seasons"].is_a?(Hash)
      when "environmental"
        raise ValidationError, "#{what}: environmental regeneration needs weather or conditions" unless r["weather"] || r["conditions"]
      when "conditional" then raise ValidationError, "#{what}: conditional regeneration needs requires or rule" unless r["requires"] || r["rule"]
      end
      r
    end

    def check_environment!(e, what)
      keys!(e, ENV_KEYS, what)
      %w[seasons weather terrain conditions without].each do |k|
        raise ValidationError, "#{what}.#{k} must be a list of names" if e.key?(k) && !e[k].is_a?(Array)
      end
      raise ValidationError, "#{what}.indoors must be yes or no" if e.key?("indoors") && ![true, false].include?(e["indoors"])
      raise ValidationError, "#{what}.time is like 6-18" if e.key?("time") && !e["time"].to_s.match?(/\A\d{1,2}-\d{1,2}\z/)
      (e["modifiers"] || {}).each do |k, map|
        raise ValidationError, "#{what}.modifiers: seasons, weather or conditions" unless %w[seasons weather conditions].include?(k.to_s)
        raise ValidationError, "#{what}.modifiers.#{k} is {name: multiplier}" unless map.is_a?(Hash)

        map.each { |n, m| num!(m, "#{what}.modifiers.#{k}.#{n}", min: 0, max: 100) }
      end
      e
    end

    def check_access!(spec, what)
      raise ValidationError, "#{what} must be an object" unless spec.is_a?(Hash)

      spec.each do |k, v|
        raise ValidationError, "#{what}: unknown requirement #{k} (#{ACCESS_KEYS.join(', ')})" unless ACCESS_KEYS.include?(k.to_s)

        case k.to_s
        when "public" then raise ValidationError, "#{what}.public must be yes or no" unless [true, false].include?(v)
        when "role" then raise ValidationError, "#{what}.role: #{Permissions::ROLES.join(', ')}" unless Permissions.valid_role?(v)
        when "owners", "characters", "accounts", "flags", "rules"
          raise ValidationError, "#{what}.#{k} must be a list of names" unless v.is_a?(Array) && v.all? { |x| x.is_a?(String) || x.is_a?(Symbol) }
        when "license"
          raise ValidationError, "#{what}.license is a prototype id or a flag" unless v.is_a?(String) || v.is_a?(Symbol)
        when "props", "standing" then raise ValidationError, "#{what}.#{k} must be an object" unless v.is_a?(Hash)
        when "any"
          raise ValidationError, "#{what}.any must be a list of access specs" unless v.is_a?(Array)

          v.each_with_index { |s, i| check_access!(s, "#{what}.any[#{i}]") }
        end
      end
      spec
    end

    # The "extraction" field of a gear tool ({"tags": [...], "extraction": {...}})
    # and of a vehicle component.
    def check_tool!(t, what)
      keys!(t, TOOL_KEYS, what)
      %w[power speed efficiency].each { |k| num!(t[k], "#{what}.#{k}", min: 0, max: 100) if t.key?(k) }
      num!(t["max_yield"], "#{what}.max_yield", min: 1) if t.key?("max_yield")
      num!(t["wear"], "#{what}.wear", min: 0) if t.key?("wear")
      %w[activities resources categories].each do |k|
        raise ValidationError, "#{what}.#{k} must be a list of ids" if t.key?(k) && !(t[k].is_a?(Array) && t[k].all? { |x| Gear::ID.match?(x.to_s) })
      end
      (t["costs"] || {}).each { |r, n| num!(n, "#{what}.costs.#{r}", min: 0) }
      t
    end

    # An item prototype's "deposit" data (an object that is a deposit):
    # {"type": "oak_grove", ...deposit fields}.
    def check_object_deposit!(d, what = "deposit")
      raise ValidationError, "#{what} must be an object with a type" unless d.is_a?(Hash) && d["type"]

      spec = KINDS[:deposit][:fields]
      out = {}
      d.each do |k, v|
        f = spec[k.to_s] or raise ValidationError, "#{what}: unknown field #{k}"
        raise ValidationError, "#{what}: an object deposit is where the object is (no #{k})" if %w[room area].include?(k.to_s)

        out[k.to_s] = field("#{what}.#{k}", f, v)
      end
      Registry.check_shape!(:deposit, out, object: true)
      out
    end

    # An item prototype's "reveals" data (a map, a survey report, research):
    # {"deposits": [ids], "types": [ids], "areas": [keys]}.
    def check_reveals!(r, what = "reveals")
      keys!(r, %w[deposits types areas message], what)
      %w[deposits types areas].each do |k|
        raise ValidationError, "#{what}.#{k} must be a list of ids" if r.key?(k) && !(r[k].is_a?(Array) && r[k].all? { |x| x.to_s.match?(/\A[a-z0-9_:-]{1,80}\z/) })
      end
      r
    end
  end
end
