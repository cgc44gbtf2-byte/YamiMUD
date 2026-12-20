# frozen_string_literal: true

module YamiMUD
  # Appearance and Identity (0.22.0): what people and things look like, who
  # they are taken for, and what each observer can tell.
  #
  # Every attribute, template, body feature, disguise, transformation,
  # modification and visible condition is a definition: declared by content
  # packs (Appearance::PackDSL) and refined by builders as global records in
  # the World Building Studio. The engine defines none; without a pack
  # declaring any, the system is dormant and every entity is shown by its
  # name, as before. See docs/APPEARANCE.md.
  #
  # Appearance is description only. Nothing here changes statistics, skills
  # or progression: a muscular build is words, not Strength.
  module Appearance
    # Field specs use Gear's types (Gear.field): string, text, num, int,
    # bool, id, ids, ref, hash, list, json, choice.
    COND = { type: :json }.freeze
    # Who can see an effect (docs/EFFECTS.md): exposed (the item uncovered by
    # anything), transparent (through clear layers, as worn items are seen),
    # opaque (even through opaque layers: its "covered" text), senses (only
    # with one of its senses), audible (heard: its "sound"), projected
    # (around the wearer, seen whenever they are), owner (the wearer only),
    # equipment (1.0.0: an entity effect borne by equipment, seen only while
    # some of that equipment is; an equipment rank's: the items it counts).
    EFFECT_VISIBILITY = %w[exposed transparent opaque senses audible projected owner observer equipment].freeze
    EFFECT_MODES = %w[full simple color text off].freeze

    KINDS = {
      attribute: { record: "appearance_attribute", dsl: :appearance_attribute, fields: {
        "name" => { type: :string }, "description" => { type: :text },
        "type" => { type: :choice, in: %w[choice text number marks bool] },
        "options" => { type: :list }, "min" => { type: :num }, "max" => { type: :num }, "unit" => { type: :string },
        "bands" => { type: :list }, "group" => { type: :id }, "part" => { type: :id },
        "editable" => { type: :choice, in: %w[player creation staff none] }, "required" => { type: :bool },
        "default" => { type: :any }, "short" => { type: :string }, "short_rank" => { type: :int, min: 0, max: 100 },
        "phrase" => { type: :string }, "noun" => { type: :string },
        "section" => { type: :choice, in: %w[lead body voice marks detail hidden] },
        "max_length" => { type: :int, min: 1, max: 200 }, "max_marks" => { type: :int, min: 1, max: 50 },
        "order" => { type: :int }, "tags" => { type: :ids }
      } },
      template: { record: "appearance_template", dsl: :appearance_template, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "inherits" => { type: :id, ref: :template },
        "applies" => { type: :ids }, "attributes" => { type: :hash }, "only" => { type: :ids },
        "anatomy" => { type: :id }, "features" => { type: :hash }, "noun" => { type: :string },
        "noun_attribute" => { type: :id }, "nouns" => { type: :hash }, "pronoun" => { type: :choice, in: %w[he she they it] },
        "pronouns" => { type: :hash }, "short" => { type: :string }, "lead" => { type: :string },
        "max_adjectives" => { type: :int, min: 0, max: 4 }, "max_length" => { type: :int, min: 80, max: 8000 },
        "rules" => { type: :list }, "enclosure" => { type: :choice, in: %w[open windowed tinted sealed] },
        "identity_parts" => { type: :ids }, "noun_parts" => { type: :ids }, "unknown_noun" => { type: :string },
        "fx" => { type: :ids }, "order" => { type: :int }
      } },
      feature: { record: "body_feature", dsl: :body_feature, fields: {
        "name" => { type: :string }, "description" => { type: :text },
        "kind" => { type: :choice, in: %w[natural limb prosthetic implant organ] }, "part" => { type: :id },
        "replaces" => { type: :bool }, "adds_part" => { type: :hash }, "phrase" => { type: :string },
        "visible" => { type: :choice, in: %w[always covered internal] }, "tags" => { type: :ids }, "order" => { type: :int }
      } },
      disguise: { record: "disguise_template", dsl: :disguise_template, fields: {
        "name" => { type: :string }, "description" => { type: :text },
        "kind" => { type: :choice, in: %w[mask helmet hood wig makeup prosthetic voice illusion ability device transformation other] },
        "conceals" => { type: :ids }, "identity" => { type: :bool }, "overrides" => { type: :hash },
        "adjectives" => { type: :ids }, "noun" => { type: :string }, "voice" => { type: :string },
        "difficulty" => { type: :num, min: 0, max: 1000 }, "defeated_by" => { type: :ids }, "detect" => { type: :hash },
        "requires" => COND, "item" => { type: :ref }, "consumes" => { type: :bool },
        "duration" => { type: :num, min: 0, max: 31_536_000 }, "order" => { type: :int }
      } },
      transformation: { record: "appearance_transformation", dsl: :appearance_transformation, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "template" => { type: :id, ref: :template },
        "overrides" => { type: :hash }, "conceals" => { type: :ids }, "features" => { type: :hash },
        "adjectives" => { type: :ids }, "noun" => { type: :string }, "voice" => { type: :string },
        "effects" => { type: :list }, "senses" => { type: :ids },
        "recognition" => { type: :choice, in: %w[normal harder unrecognizable] }, "difficulty" => { type: :num, min: 0, max: 1000 },
        "priority" => { type: :int, min: -100, max: 100 }, "group" => { type: :id },
        "conflict" => { type: :choice, in: %w[replace refuse stack] }, "duration" => { type: :num, min: 0, max: 31_536_000 },
        "permanent" => { type: :bool }, "message_on" => { type: :string }, "message_off" => { type: :string },
        "fx" => { type: :ids }, "order" => { type: :int },
        "skills" => { type: :hash }, # (1.0.0) skill access while transformed {"flying": 0} (docs/SKILLS.md)
        # (1.0.12) words in a fight: "In wolf form" before narrated blows, and
        # its announcement when it takes hold during one (presentation only)
        "combat_phrase" => { type: :string }, "combat_announce" => { type: :string }
      } },
      modification: { record: "appearance_mod", dsl: :appearance_mod, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "kind" => { type: :id },
        "set" => { type: :hash }, "choose" => { type: :id }, "choices" => { type: :list },
        "add_mark" => { type: :hash }, "remove_mark" => { type: :id }, "features" => { type: :hash },
        "transformation" => { type: :id, ref: :transformation }, "permanent" => { type: :bool },
        "duration" => { type: :num, min: 0, max: 31_536_000 }, "requires" => COND, "cost" => { type: :hash },
        "permission" => { type: :choice, in: %w[play build admin] }, "sources" => { type: :ids },
        "message" => { type: :string }, "room_message" => { type: :string }, "order" => { type: :int }
      } },
      condition: { record: "visible_condition", dsl: :visible_condition, fields: {
        "name" => { type: :string },
        "source" => { type: :choice, in: %w[injury bleeding disabled state health resource environment flag prop] },
        "ids" => { type: :ids }, "parts" => { type: :ids }, "below" => { type: :num, min: 0, max: 100 },
        "weather" => { type: :ids }, "outdoors" => { type: :bool }, "text" => { type: :string },
        "group" => { type: :id }, "priority" => { type: :int }, "applies" => { type: :ids }, "order" => { type: :int }
      } },
      # Equipment appearance effects (0.24.0, docs/EFFECTS.md): text and
      # colour shown on and around equipment. Cosmetic only: an effect
      # changes no damage, light or statistic; it may describe mechanics
      # other systems provide (its conditions can read them).
      effect_category: { record: "effect_category", dsl: :effect_category, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "visibility" => { type: :choice, in: EFFECT_VISIBILITY },
        "colors" => { type: :ids }, "short" => { type: :string }, "order" => { type: :int }
      } },
      effect: { record: "appearance_effect", dsl: :appearance_effect, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "category" => { type: :id, ref: :effect_category },
        "scope" => { type: :choice, in: %w[item wearer entity] }, "auto" => { type: :bool }, "applies" => { type: :ids },
        "entities" => { type: :ids }, "attach" => { type: :ids }, "when_missing" => { type: :choice, in: %w[hide text] },
        "when_covered" => { type: :choice, in: %w[follow hide text show] }, "when_damaged" => { type: :choice, in: %w[show hide text] },
        "missing" => { type: :string }, "concealed" => { type: :string }, "damaged" => { type: :string },
        "intensity" => { type: :int, min: 1, max: 10 }, "intensity_from" => { type: :hash }, "stages" => { type: :hash },
        "states" => { type: :ids }, "not_states" => { type: :ids }, "state_text" => { type: :hash },
        "move" => { type: :string }, "actions" => { type: :hash }, "summon" => { type: :string }, "dismiss" => { type: :string },
        "identifying" => { type: :bool }, "observers" => COND,
        "colors" => { type: :ids }, "ansi" => { type: :list }, "style" => { type: :ids },
        "short" => { type: :string }, "text" => { type: :text }, "detail" => { type: :text }, "worn" => { type: :text },
        "room" => { type: :string }, "vague" => { type: :string }, "sound" => { type: :string }, "covered" => { type: :string },
        "activate" => { type: :string }, "deactivate" => { type: :string }, "combat" => { type: :string },
        "when" => COND, "off_when" => COND, "priority" => { type: :int, min: -1000, max: 1000 },
        "duration" => { type: :num, min: 0, max: 31_536_000 }, "stacking" => { type: :choice, in: %w[unique stack] },
        "group" => { type: :id }, "replaces" => { type: :ids }, "suppressed_by" => { type: :ids }, "override" => { type: :bool },
        "visibility" => { type: :choice, in: EFFECT_VISIBILITY }, "senses" => { type: :ids },
        "suppressible" => { type: :bool }, "customize" => { type: :hash }, "styles" => { type: :hash },
        "unlock" => { type: :hash }, "tags" => { type: :ids }, "order" => { type: :int }
      } },
      score: { record: "appearance_score", dsl: :appearance_score, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "applies" => { type: :ids }, "entities" => { type: :ids },
        "points" => { type: :hash }, "thresholds" => { type: :hash }, "mode" => { type: :choice, in: %w[cumulative replace] },
        "visible" => { type: :bool }, "order" => { type: :int }
      } },
      policy: { record: "appearance_policy", dsl: nil, fields: {
        "recognition" => { type: :choice, in: %w[names introductions] },
        "npc_names" => { type: :choice, in: %w[visible introductions] }, "who_names" => { type: :bool },
        "default_template" => { type: :id }, "npc_template" => { type: :id }, "mount_template" => { type: :id },
        "vehicle_template" => { type: :id }, "max_known" => { type: :int, min: 10, max: 10_000 },
        "max_custom" => { type: :int, min: 0, max: 8000 }, "custom_descriptions" => { type: :bool },
        "description_mode" => { type: :choice, in: %w[generated custom hybrid] },
        "detect" => { type: :hash }, "dim_light" => { type: :int, min: 0, max: 100 },
        "opaque_below" => { type: :num, min: 0, max: 1 }, "layer_names" => { type: :hash },
        "identity_parts" => { type: :ids }, "cover_difficulty" => { type: :num, min: 0, max: 1000 },
        "max_equipment" => { type: :int, min: 1, max: 40 }, "unlock_flag" => { type: :id },
        "cache" => { type: :bool }, "cache_size" => { type: :int, min: 0, max: 1_000_000 },
        "recognize_cooldown" => { type: :num, min: 0, max: 86_400 }, "senses" => { type: :hash },
        "effects" => { type: :bool }, "max_item_effects" => { type: :int, min: 1, max: 20 },
        "max_wearer_effects" => { type: :int, min: 1, max: 40 }, "max_effect_sentences" => { type: :int, min: 0, max: 10 },
        "effect_display" => { type: :choice, in: EFFECT_MODES }, "palette" => { type: :hash },
        "customization" => { type: :bool }, "custom_text_max" => { type: :int, min: 0, max: 300 },
        "combat_flourish" => { type: :num, min: 0, max: 86_400 }, "max_unlocked" => { type: :int, min: 0, max: 10_000 },
        "role_flags" => { type: :ids }, "motion_window" => { type: :num, min: 0, max: 3600 }, "run_modes" => { type: :ids },
        "flying_terrains" => { type: :ids }, "swimming_terrains" => { type: :ids }, "injured_below" => { type: :num, min: 0, max: 100 },
        "exhausted_below" => { type: :num, min: 0, max: 100 }, "movement_flourish" => { type: :num, min: 0, max: 86_400 },
        "action_flourish" => { type: :num, min: 0, max: 86_400 }, "disguise_hides_effects" => { type: :bool },
        # (1.0.12) how effects are laid out: "lines" (each on a line of its
        # own, in its colour, under a divider) or "prose" (in the paragraph)
        "effect_layout" => { type: :choice, in: %w[lines prose] }, "max_effect_lines" => { type: :int, min: 0, max: 20 },
        "room_effect_people" => { type: :int, min: 0, max: 20 }, "room_effect_lines" => { type: :int, min: 0, max: 6 }
      } }
    }.freeze

    DEFAULT_POLICY = {
      "recognition" => "names", "npc_names" => "visible", "who_names" => true,
      "default_template" => nil, "npc_template" => nil, "mount_template" => nil, "vehicle_template" => nil,
      "max_known" => 500, "max_custom" => 2000, "custom_descriptions" => true, "description_mode" => "hybrid",
      # Disguise and hidden-person detection: a chance from the observer's
      # and the target's statistics (any the game defines; missing ones
      # count 0) against the disguise's difficulty.
      "detect" => { "observer" => { "perception" => 1.0 }, "target" => {}, "base" => 0.1, "scale" => 200.0,
                    "min" => 0.0, "max" => 0.95 },
      "dim_light" => 40, "opaque_below" => 0.5,
      "layer_names" => { "0" => "undergarment", "1" => "clothing", "2" => "armor", "3" => "outerwear", "4" => "accessory" },
      "identity_parts" => %w[face], "cover_difficulty" => 40.0, "max_equipment" => 8, "unlock_flag" => "appearance_unlocked",
      "cache" => true, "cache_size" => 20_000, "recognize_cooldown" => 60.0,
      # Senses entities can have (entity flags "sense_<id>", transformation
      # senses): what each lets an observer do.
      "senses" => { "darkvision" => { "dark" => true }, "thermal" => { "dark" => true, "enclosed" => true },
                    "truesight" => { "invisible" => true, "illusion" => true },
                    "scent" => { "identity" => true }, "sensor" => { "enclosed" => true } },
      # Equipment appearance effects (docs/EFFECTS.md).
      "effects" => true, "max_item_effects" => 3, "max_wearer_effects" => 6, "max_effect_sentences" => 2,
      "effect_display" => "full", "palette" => {}, "customization" => true, "custom_text_max" => 120,
      "combat_flourish" => 10.0, "max_unlocked" => 500,
      # (1.0.12) effects each on a line of their own, in their colour; in a
      # room, the people with effects get their lines indented under them
      # while there are this few of them (more: one coloured line each)
      "effect_layout" => "lines", "max_effect_lines" => 6, "room_effect_people" => 3, "room_effect_lines" => 3,
      # Entity effects (0.25.0): roles from flags, movement and condition
      # states, flourish limits, disguises.
      "role_flags" => %w[companion pet familiar summon construct mount], "motion_window" => 10.0, "run_modes" => %w[run running gallop galloping sprint charge],
      "flying_terrains" => %w[air sky orbit space], "swimming_terrains" => %w[water river lake sea ocean underwater],
      "injured_below" => 50.0, "exhausted_below" => 20.0, "movement_flourish" => 20.0, "action_flourish" => 10.0,
      "disguise_hides_effects" => true
    }.freeze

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
        when :ids then :list
        when :ref then :ref
        when :hash then :hash
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    # Keys of the "appearance" field of prototypes (NPCs, vehicles, items).
    PROTO_KEYS = %w[template attributes features short description mode known enclosure
                    name worn layer covers transparency visibility conceals closable closed_covers material
                    colors conditions adjective disguise services effects unlocks].freeze

    # Person references in text ("\uE000<id>\uE001", possessive with a
    # trailing "'" before the close): resolved for each reader when the text
    # is written to them (Identity#resolve). Private-use characters; player
    # input never contains them (ANSI.clean_input removes them).
    EMPTY = {}.freeze
    MARK_OPEN = "\uE000"
    MARK_CLOSE = "\uE001"
    MARK_CHARS = "\uE000\uE001"
    MARK_RE = /\uE000([^\uE000\uE001]{1,80})\uE001/

    module_function

    # One field (Gear's types, plus :any: any plain JSON value).
    def field(name, spec, v)
      spec[:type] == :any ? Gear.json_value(v, name) : Gear.field(name, spec, v)
    end

    # Studio record form checks (shape only).
    def check_record(type, rec)
      kind = KIND_BY_RECORD[type] or return rec
      spec = KINDS[kind][:fields]
      rec.each do |k, v|
        next if %w[enabled notes].include?(k)

        f = spec[k] or next
        field(k, f, v)
      end
      # (effects: texts, colours and conditions checked as the record is
      # saved; references to other records when the draft is built)
      case kind
      when :effect_category then Effects.check_texts!(rec)
      when :effect then Effects.check_effect!(nil, rec, nil)
      when :score then Effects.check_score!(rec, nil)
      end
      rec
    end

    # A prototype's "appearance": plain data with known keys.
    def check_proto!(value)
      raise ValidationError, "appearance must be an object" unless value.is_a?(Hash)

      v = Gear.json_value(value, "appearance")
      bad = v.keys - PROTO_KEYS
      raise ValidationError, "appearance: unknown keys #{bad.join(', ')} (known: #{PROTO_KEYS.join(', ')})" unless bad.empty?
      if v.key?("transparency")
        t = Gear.number(v["transparency"], "appearance transparency")
        raise ValidationError, "appearance transparency must be 0 to 1" unless t.between?(0, 1)
      end
      %w[attributes features conditions].each do |k|
        raise ValidationError, "appearance #{k} must be an object" if v.key?(k) && !v[k].is_a?(Hash)
      end
      %w[covers conceals closed_covers colors effects unlocks].each do |k|
        raise ValidationError, "appearance #{k} must be a list" if v.key?(k) && !v[k].is_a?(Array)
      end
      v
    end
  end
end
