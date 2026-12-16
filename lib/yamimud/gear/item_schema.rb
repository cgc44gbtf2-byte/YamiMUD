# frozen_string_literal: true

module YamiMUD
  module Gear
    # The "gear" field of an item prototype (shared by every instance), and
    # the same fields as an instance's own overrides (Item#gear["o"]).
    #
    #   {"category": "weapon", "subcategory": "sword", "material": "steel",
    #    "quality": "standard", "rarity": "common", "weight": 3, "volume": 2, "value": 120,
    #    "durability": 100, "slots": [["primary_hand"], ["secondary_hand"]],
    #    "weapon": {"class": "sword", "profiles": {"slash": {"damage": [4, 9], "types": ["slashing"]}}},
    #    "mods": [{"stat": "strength", "op": "add", "value": 2}],
    #    "requires": {"stat": "strength", "min": 12}, "bind": {"mode": "character", "on": "equip"}}
    #
    # Validated when a prototype is saved (shape), and by the building
    # validator against the definitions in force (references).
    ITEM_FIELDS = {
      "category" => { type: :id }, "subcategory" => { type: :id }, "material" => { type: :json },
      "composition" => { type: :hash }, "quality" => { type: :id }, "rarity" => { type: :id },
      "weight" => { type: :num, min: 0, max: 1_000_000 }, "volume" => { type: :num, min: 0, max: 1_000_000 },
      "value" => { type: :num, min: 0, max: 1_000_000_000 }, "durability" => { type: :num, min: 0, max: 1_000_000 },
      "stackable" => { type: :bool }, "stack_limit" => { type: :int, min: 1, max: 1_000_000 },
      "slots" => { type: :list }, "layer" => { type: :int, min: 0, max: 9 }, "covers" => { type: :ids },
      "conceal" => { type: :bool }, "excludes" => { type: :ids }, "tags" => { type: :ids },
      "requires" => { type: :json }, "on_unmet" => { type: :choice, in: %w[disable unequip block] },
      "mods" => { type: :list }, "effects" => { type: :list }, "weapon" => { type: :hash }, "armor" => { type: :hash },
      "shield" => { type: :hash }, "container" => { type: :hash }, "station" => { type: :hash }, "tool" => { type: :hash },
      "component" => { type: :hash }, "attachment" => { type: :hash }, "sockets" => { type: :hash },
      "teaches" => { type: :id }, "bind" => { type: :hash }, "no_trade" => { type: :bool }, "no_drop" => { type: :bool },
      "no_destroy" => { type: :bool }, "unique" => { type: :choice, in: %w[owner world] }, "salvage" => { type: :list },
      "props" => { type: :hash }, "broken" => { type: :choice, in: %w[disable partial destroy] }, "sets" => { type: :ids },
      "enhance" => { type: :bool }, "capacity" => { type: :int, min: 0, max: 64 }, "loot" => { type: :id },
      "name_template" => { type: :string }, "description_template" => { type: :text }, "layout" => { type: :id },
      # ammunition: {"type": "arrow", "damage": 1 (added to the shot), "recover": 0.5 (chance), "projectile": "arrow"}
      "ammo" => { type: :hash },
      # vehicle component data (docs/VEHICLES.md): {"kind": "reactor", "mass": 800, "power": 120,
      # "draw": 10, "heat": 4, "cooling": 6, "sensor": {...}, "size": "medium", ...}
      "vehicle" => { type: :hash },
      # equipment advancement (docs/ADVANCEMENT.md): {"store": {"essence": 500}
      # (resources it can hold), "grants": {"essence": 25} (a consumable),
      # "tracks": [...] / "exclude": [...] (which tracks it takes),
      # "resonance": {"attunement": 3} (special points), "transfer": false}
      "advancement" => { type: :hash },
      # (1.0.0) ascension (docs/ASCENSION.md): {"tracks": [...], "exclude": [...],
      # "capacity": {"attributes": 5}, "tiers": {"2": {bonuses}}, "specializations": [...]}
      "ascension" => { type: :hash },
      # (1.0.0) skills (docs/SKILLS.md): "skills" {"swordsmanship": 100} access
      # while worn and working; "teaches_skill" {"skill", "technique", "xp",
      # "start", "kind": book|scroll, "consume", "requires"}; "training"
      # {"skills": {"swordsmanship": 5}} (training equipment for 'practice')
      "skills" => { type: :hash }, "teaches_skill" => { type: :hash }, "training" => { type: :hash }
    }.freeze

    EFFECT_KINDS = %w[passive temporary environmental custom triggered].freeze
    TRIGGERS = %w[equip unequip attack defense damage healing resource use].freeze

    module_function

    # Shape checks of a gear hash (prototype field or instance override).
    def check_item!(h, what = "gear")
      raise ValidationError, "#{what} must be an object" unless h.is_a?(Hash)

      out = {}
      h.each do |k, v|
        k = k.to_s
        f = ITEM_FIELDS[k] or raise ValidationError, "#{what}: unknown field #{k} (fields: #{ITEM_FIELDS.keys.join(', ')})"
        val = field("#{what}.#{k}", f, v)
        out[k] = val unless val.nil?
      end
      check_material_field!(out["material"], what) if out.key?("material")
      out["slots"] = Array(out["slots"]).map { |alt| Array(alt).map { |s| id!(s, "#{what}.slots") } } if out["slots"]
      check_mods!(out["mods"], "#{what}.mods") if out["mods"]
      check_effects!(out["effects"], "#{what}.effects") if out["effects"]
      if (w = out["weapon"])
        (w["profiles"] || {}).each { |n, p| check_profile!(p, "#{what}.weapon.profiles.#{n}", {}) }
        %w[hands capacity].each { |k| number(w[k], "#{what}.weapon.#{k}") if w[k] }
      end
      if (a = out["armor"])
        bad = a.keys - %w[protection resist mobility environment layer conditional effects notes]
        raise ValidationError, "#{what}.armor: unknown fields #{bad.join(', ')}" unless bad.empty?

        (a["protection"] || {}).each { |part, n| number(n, "#{what}.armor.protection.#{part}") }
        (a["resist"] || {}).each { |dt, n| number(n, "#{what}.armor.resist.#{dt}") }
      end
      if (s = out["shield"])
        bad = s.keys - %w[block coverage absorb resist hands effects passive active notes]
        raise ValidationError, "#{what}.shield: unknown fields #{bad.join(', ')}" unless bad.empty?
      end
      if (c = out["container"])
        bad = c.keys - %w[volume weight reduction accepts items]
        raise ValidationError, "#{what}.container: unknown fields #{bad.join(', ')}" unless bad.empty?

        r = c["reduction"] && number(c["reduction"], "#{what}.container.reduction")
        raise ValidationError, "#{what}.container.reduction is 0-1 (the share of contents' weight removed)" if r && !r.between?(0, 1)
      end
      if (st = out["station"])
        raise ValidationError, "#{what}.station needs type:" unless st["type"]

        bad = st.keys - %w[type quality capacity access owner fuel disciplines]
        raise ValidationError, "#{what}.station: unknown fields #{bad.join(', ')}" unless bad.empty?
      end
      if (t = out["tool"])
        bad = t.keys - %w[tags quality bonus uses wear extraction]
        raise ValidationError, "#{what}.tool: unknown fields #{bad.join(', ')}" unless bad.empty?

        # (what it does for resource extraction, docs/EXTRACTION.md#tools)
        Extraction.check_tool!(t["extraction"], "#{what}.tool.extraction") if t["extraction"]
      end
      if (c = out["component"])
        raise ValidationError, "#{what}.component needs type:" unless c["type"]
      end
      Vehicles.check_component!(out["vehicle"], "#{what}.vehicle") if out["vehicle"]
      if (at = out["attachment"])
        raise ValidationError, "#{what}.attachment needs type:" unless at["type"]

        check_mods!(at["mods"], "#{what}.attachment.mods") if at["mods"]
      end
      (out["sockets"] || {}).each do |type, n|
        id!(type, "#{what}.sockets type")
        c = Integer(n.to_s, exception: false)
        raise ValidationError, "#{what}.sockets.#{type}: a count 0-16" unless c&.between?(0, 16)
      end
      if (b = out["bind"])
        bad = b.keys - %w[mode on]
        raise ValidationError, "#{what}.bind: unknown fields #{bad.join(', ')}" unless bad.empty?
        raise ValidationError, "#{what}.bind.mode: account, character, faction or quest" unless %w[account character faction quest].include?(b["mode"].to_s)
        raise ValidationError, "#{what}.bind.on: acquire, equip or craft" if b["on"] && !%w[acquire equip craft].include?(b["on"].to_s)
      end
      Array(out["salvage"]).each_with_index { |o, i| check_output!(o, "#{what}.salvage[#{i}]") }
      Advancement.check_item_field!(out["advancement"], "#{what}.advancement") if out["advancement"]
      Ascension.check_item_field!(out["ascension"], "#{what}.ascension") if out["ascension"]
      out
    end

    def check_material_field!(m, what)
      case m
      when String then id!(m, "#{what}.material")
      when Hash then m.each { |part, mat| id!(part, "#{what}.material part") && id!(mat, "#{what}.material") }
      else raise ValidationError, "#{what}.material is a material id or {\"blade\": \"steel\", ...}"
      end
    end

    def check_effects!(list, what)
      raise ValidationError, "#{what} must be a list" unless list.is_a?(Array)

      list.each_with_index do |e, i|
        raise ValidationError, "#{what}[#{i}] must be an object" unless e.is_a?(Hash)

        kind = (e["kind"] || "passive").to_s
        raise ValidationError, "#{what}[#{i}].kind: one of #{EFFECT_KINDS.join(', ')}" unless EFFECT_KINDS.include?(kind)
        raise ValidationError, "#{what}[#{i}].on: one of #{TRIGGERS.join(', ')}" if e["on"] && !TRIGGERS.include?(e["on"].to_s)

        id!(e["id"], "#{what}[#{i}].id") if e["id"]
        check_mods!(e["mods"], "#{what}[#{i}].mods") if e["mods"]
        number(e["duration"], "#{what}[#{i}].duration") if e["duration"]
      end
    end
  end
end
