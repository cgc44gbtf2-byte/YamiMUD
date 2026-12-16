# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Equipment appearance effects (0.24.0, docs/EFFECTS.md), mixed into
    # Appearance::System: flames along a blade, inscriptions that glow, an
    # aura around someone whose equipment resonates, a reactor's light.
    #
    # Everything is data. An `appearance_effect` has texts (short, text,
    # detail, worn, room, vague, sound, covered, activate, deactivate,
    # combat), colours, activation conditions, priority, stacking, a
    # visibility rule and customization permissions. Effects come from:
    #
    # - an item prototype's appearance "effects";
    # - an item instance (its appearance "fx": added, removed, temporary,
    #   customized, hidden): one sword's flames are that sword's;
    # - automatic effects (auto: true) on every item, or every wearer, that
    #   meets their conditions (rarity, quality, advancement, attributes,
    #   sockets, condition, sets, resonance, transformations, environment,
    #   quests, pack predicates);
    # - appearance scores (`appearance_score`) whose thresholds name effects.
    #
    # Effects are cosmetic: none deals damage, lights a room or changes a
    # statistic. Conditions read what other systems decided (the item view,
    # advancement levels, the equipment system's sets and resonance, the
    # environment); nothing here recomputes them.
    #
    # What an observer sees follows perception (light, distance, blindness,
    # invisibility), clothing coverage and the effect's visibility rule.
    # Text, listings and GMCP all draw on the same filtered list.
    module Effects
      TEXT_KEYS = %w[short text detail worn room vague sound covered activate deactivate combat
                     missing concealed damaged move summon dismiss].freeze
      CUSTOM_KEYS = %w[colors styles text hide fee intensity attach].freeze
      UNLOCK_KEYS = %w[track level npcs fee item when].freeze
      POINT_KEYS = %w[base quality rarity per_level tracks per_tier sockets socket_types materials tags categories props resonance].freeze
      # points of a score for entities (0.25.0): characters, NPCs, mounts,
      # companions, vehicles
      ENTITY_POINT_KEYS = %w[base entity_props resources transformations templates item_scores resonance roles].freeze
      # conditions about an entity itself (0.25.0)
      ENTITY_CONDS = %w[role template trait feature status powered occupied entity_prop vital motion].freeze
      INTENSITY_FROM = %w[score track prop resource level].freeze
      ITEM_CONDS = %w[proto rarity min_rarity quality min_quality category tag material track tier enhanced level attribute socketed
                      item_condition durability broken item_prop item_flag score worn slot ascension specialization].freeze
      WEARER_CONDS = %w[set resonance ability transformation unlocked equipped equipment_rank].freeze
      ENV_CONDS = %w[light weather outdoors].freeze
      GEAR_CONDS = %w[stat rank resource flag prop faction reputation quest permission terrain indoors room_flag time condition achievement].freeze
      LOGIC = %w[all any not predicate].freeze
      MAX_TEXT = 400
      PLACEHOLDER = /\{(?:send:|\/send)/i

      # One effect in force: its definition, the item (nil: the wearer),
      # where it came from, the item's customization of it, and when a
      # temporary one ends.
      # 0.25.0: its intensity (1..10), where it is attached (an anatomical
      # or structural point) and in what state (:ok, :damaged, :missing),
      # and the entity state its text is chosen for (flying, mounted, ...).
      Active = Struct.new(:defn, :item, :sources, :custom, :until, :hidden, :intensity, :part, :part_state, :state, keyword_init: true) do
        def id = defn.id
        def key = item ? "i:#{item.id}:#{defn.id}" : "w:#{defn.id}"
      end

      def self.entity_scope?(d) = %w[wearer entity].include?(d["scope"])

      # -- validation (Registry) -----------------------------------------------------------------

      def self.check_text!(v, what)
        s = v.to_s
        raise ValidationError, "#{what}: at most #{MAX_TEXT} characters" if s.length > MAX_TEXT
        raise ValidationError, "#{what}: no control characters" if s.match?(ANSI::CONTROL) || s.include?("\e")
        raise ValidationError, "#{what}: no {send:} links" if s.match?(PLACEHOLDER)
        raise ValidationError, "#{what}: no person references" if s.match?(/[#{MARK_CHARS}]/o)

        s
      end

      def self.check_texts!(d, what = nil)
        TEXT_KEYS.each { |k| check_text!(d[k], "#{what}#{k}") if d[k] }
        d
      end

      def self.ansi_ok?(code) = ANSI::CODES.key?(code.to_s) || code.to_s.match?(/\A(bg)?#[0-9a-fA-F]{6}\z|\A(bg)?c\d{1,3}\z/)

      def self.check_effect!(_id, d, defs)
        check_texts!(d)
        Array(d["ansi"]).each { |c| ansi_ok?(c) || raise(ValidationError, "ansi: #{c} is not a colour code (red, bblue, #ff8800, c202)") }
        Array(d["style"]).each { |c| %w[bold dim italic underline].include?(c) || raise(ValidationError, "style: bold, dim, italic or underline") }
        %w[when off_when].each { |k| check_cond!(d[k], k) if d[k] }
        (d["styles"] || {}).each do |sid, st|
          Gear.id!(sid, "styles")
          raise ValidationError, "styles.#{sid} must be an object" unless st.is_a?(Hash)

          bad = st.keys - TEXT_KEYS - %w[name colors]
          raise ValidationError, "styles.#{sid}: unknown fields #{bad.join(', ')}" unless bad.empty?

          check_texts!(st, "styles.#{sid}.")
        end
        if (c = d["customize"])
          bad = c.keys - CUSTOM_KEYS
          raise ValidationError, "customize: unknown fields #{bad.join(', ')} (fields: #{CUSTOM_KEYS.join(', ')})" unless bad.empty?

          Gear::Advancement.check_money!(c["fee"], "customize.fee") if c["fee"]
          Array(c["colors"]).each { |x| Gear.id!(x, "customize.colors") } if c["colors"].is_a?(Array)
        end
        if (u = d["unlock"])
          bad = u.keys - UNLOCK_KEYS
          raise ValidationError, "unlock: unknown fields #{bad.join(', ')} (fields: #{UNLOCK_KEYS.join(', ')})" unless bad.empty?

          Gear::Advancement.check_money!(u["fee"], "unlock.fee") if u["fee"]
          Array(u["npcs"]).each { |r| Gear.field("unlock.npcs", { type: :ref }, r) }
        end
        if entity_scope?(d) && d["visibility"] && %w[exposed transparent opaque].include?(d["visibility"]) && Array(d["attach"]).empty?
          raise ValidationError, "visibility #{d['visibility']} needs something to cover: an item, or an entity effect's attach points"
        end
        check_entity_fields!(d)
        if d["visibility"] == "senses" && Array(d["senses"]).empty?
          raise ValidationError, "visibility senses needs senses: [...]"
        end
        raise ValidationError, "visibility audible needs a sound text" if d["visibility"] == "audible" && !d["sound"]
        raise ValidationError, "visibility observer needs observers: {conditions}" if d["visibility"] == "observer" && !d["observers"]
        _ = defs
        d
      end

      # Entity effects, attachment, intensity, states, movement and actions
      # (0.25.0).
      def self.check_entity_fields!(d)
        check_cond!(d["observers"], "observers") if d["observers"]
        Array(d["attach"]).each { |p| Gear.id!(p, "attach") }
        if (c = d["customize"]) && c["attach"].is_a?(Array)
          c["attach"].each { |p| Gear.id!(p, "customize.attach") }
        end
        if (f = d["intensity_from"])
          raise ValidationError, "intensity_from.from: #{INTENSITY_FROM.join(', ')}" unless INTENSITY_FROM.include?(f["from"].to_s)

          steps = Array(f["steps"])
          raise ValidationError, "intensity_from.steps: a rising list of numbers" if steps.empty? || steps.size > 9
          steps.each { |s| Gear.number(s, "intensity_from.steps") }
          raise ValidationError, "intensity_from.steps must rise" unless steps.each_cons(2).all? { |a, b| b.to_f > a.to_f }
        end
        (d["stages"] || {}).each do |lvl, texts|
          raise ValidationError, "stages: keys are intensities 1 to 10" unless lvl.to_s.match?(/\A([1-9]|10)\z/)
          raise ValidationError, "stages.#{lvl} must be an object of texts" unless texts.is_a?(Hash)

          bad = texts.keys - TEXT_KEYS - %w[colors]
          raise ValidationError, "stages.#{lvl}: unknown fields #{bad.join(', ')}" unless bad.empty?

          check_texts!(texts, "stages.#{lvl}.")
        end
        (d["state_text"] || {}).each do |st, t|
          Gear.id!(st, "state_text")
          check_text!(t, "state_text.#{st}")
        end
        (d["actions"] || {}).each do |act, t|
          Gear.id!(act, "actions")
          check_text!(t, "actions.#{act}")
        end
      end

      def self.check_score!(d, defs)
        pts = d["points"] || {}
        keys = d["entities"] ? ENTITY_POINT_KEYS : POINT_KEYS
        bad = pts.keys - keys
        raise ValidationError, "points: unknown fields #{bad.join(', ')} (fields: #{keys.join(', ')})" unless bad.empty?
        raise ValidationError, "a score is for items (applies) or entities (entities), not both" if d["entities"] && d["applies"]

        %w[base per_level per_tier sockets].each { |k| Gear.number(pts[k], "points.#{k}") if pts[k] }
        %w[quality rarity tracks socket_types materials tags categories props resonance entity_props resources transformations templates
           item_scores roles].each do |k|
          next unless pts[k]
          raise ValidationError, "points.#{k} must be an object" unless pts[k].is_a?(Hash)

          pts[k].each { |id, n| Gear.id!(id, "points.#{k}") && Gear.number(n, "points.#{k}.#{id}") }
        end
        th = d["thresholds"] || {}
        raise ValidationError, "needs thresholds" if th.empty?

        th.each do |k, ids|
          n = Gear.number(k, "thresholds key")
          raise ValidationError, "thresholds: #{k} must be above 0" unless n.positive?

          Array(ids).each { |e| defs.nil? || defs[:effect]&.key?(e.to_s) || raise(ValidationError, "thresholds.#{k}: unknown appearance_effect #{e}") }
        end
        d
      end

      def self.check_cond!(c, what, depth = 0)
        raise ValidationError, "#{what}: nested too deeply" if depth > 8
        raise ValidationError, "#{what} must be an object" unless c.is_a?(Hash)

        c.each do |k, v|
          case k
          when "all", "any"
            raise ValidationError, "#{what}.#{k} must be a list" unless v.is_a?(Array)

            v.each_with_index { |x, i| check_cond!(x, "#{what}.#{k}[#{i}]", depth + 1) }
          when "not" then check_cond!(v, "#{what}.not", depth + 1)
          when "predicate" then Gear.id!(v, "#{what}.predicate")
          when *ITEM_CONDS, *WEARER_CONDS, *ENV_CONDS, *GEAR_CONDS, *ENTITY_CONDS, "min", "max", "of", "state", "eq", "id", "pieces",
               "threshold", "path", "type", "proto", "key", "track", "in", "attribute", "part"
            nil
          else raise ValidationError, "#{what}: unknown condition #{k}"
          end
        end
      end
    end
  end
end
