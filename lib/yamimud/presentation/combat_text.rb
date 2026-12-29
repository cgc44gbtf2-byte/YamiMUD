# frozen_string_literal: true

module YamiMUD
  module Presentation
    # (1.0.12) How combat reads (docs/PRESENTATION.md#combat-presentation):
    # display modes, filters, glyphs with their ASCII and screen-reader
    # forms, and the per-reader options combat lines are rendered with.
    #
    # Combat builds each line once, with {@role} colour tags and {!glyph}
    # marks; every reader then gets it in their own theme, character set
    # and mode. Nothing here decides an outcome: lines are words for what
    # the combat system already resolved.
    module CombatText
      # The modes, from least to most said. technical (1.0.0) is detailed
      # plus what your own side may know; minimal is the old name of compact.
      MODES = %w[compact standard cinematic detailed technical].freeze
      ALIASES = { "minimal" => "compact" }.freeze

      # What a player may filter. Important events are never filtered:
      # critical hits, abilities, telegraphs, defeats, interruptions,
      # incapacitation and changes to the reader's own states.
      FILTERS = {
        "allies" => { values: %w[auto show condense hide], default: "auto",
                      help: "allies' basic attacks (auto: condensed while four or more allies fight with you)" },
        "companions" => { values: %w[show condense hide], default: "show", help: "companions' basic attacks" },
        "misses" => { values: %w[show hide], default: "show", help: "attacks that miss" },
        "environment" => { values: %w[show hide], default: "show", help: "damage from the surroundings" },
        "ticks" => { values: %w[show hide], default: "show", help: "damage over time (bleeding and the like)" },
        "regen" => { values: %w[show hide], default: "show", help: "resources restored over time" },
        "healing" => { values: %w[show hide], default: "show", help: "healing" },
        "cooldowns" => { values: %w[show hide], default: "show", help: "abilities ready again" },
        # (1.0.14) "A raptor swings at you!" before every plain blow doubled a
        # fight's lines; a foe's own warnings (heavy blows, telegraphs) still show
        "warnings" => { values: %w[show hide], default: "hide", help: "the warning before each plain attack at you ('... swings at you!')" }
      }.freeze

      # The preference each filter is kept in.
      def self.filter_pref(name) = "combat_#{name}"

      SUMMARY = %w[off boss on].freeze

      # [Unicode, ASCII]. Screen readers get no mark: the words carry it.
      GLYPHS = {
        "result" => ["↳", "->"], "ability" => ["◆", "<>"], "enemy" => ["◇", "<>"], "telegraph" => ["⚠", "!!"],
        "crit" => ["✦", "*"], "heal" => ["✚", "+"], "effect" => ["●", "o"], "fade" => ["○", "o"],
        "transform" => ["✧", "**"], "interrupt" => ["✖", "x"], "defeat" => ["†", "+"], "victory" => ["★", "*"],
        "environment" => ["≈", "~"], "opening" => ["◎", "@"], "party" => ["≡", "="], "companion" => ["◦", "o"],
        "vehicle" => ["▣", "#"], "ready" => ["◇", "<>"], "dot" => ["·", "."], "area" => ["✷", "*"]
      }.freeze
      RULES = { "heavy" => %w[━ =], "light" => %w[─ -] }.freeze

      GLYPH = /\{!([a-z_]+)\}/

      # A reader's options: what combat shows them, and how.
      Reader = Struct.new(:mode, :unicode, :sr, :width, :filters, :summary, :hud, :theme, :spacing, :rounds, keyword_init: true) do
        def compact? = mode == "compact"
        # (1.0.12) blank lines around major events: tight, normal or roomy
        def space
          s = spacing.to_s
          return s if %w[tight normal roomy].include?(s)

          { "compact" => "tight", "cinematic" => "roomy" }.fetch(mode.to_s, "normal")
        end
        def cinematic? = mode == "cinematic"
        def detailed? = %w[detailed technical].include?(mode)
        def technical? = mode == "technical"
        def filter(name) = (filters || {})[name.to_s] || FILTERS.dig(name.to_s, :default)
        def glyph(name)
          return "" if sr

          g = GLYPHS[name.to_s] or return ""
          unicode ? g[0] : g[1]
        end

        def rule(n = width, kind = "heavy") = sr ? "" : (unicode ? RULES[kind][0] : RULES[kind][1]) * [n.to_i, 1].max
      end

      DEFAULT_READER = Reader.new(mode: "standard", unicode: true, sr: false, width: 80, filters: {}, summary: "boss", hud: "off",
                                  spacing: "auto").freeze

      module_function

      def mode(value)
        v = ALIASES.fetch(value.to_s, value.to_s)
        MODES.include?(v) ? v : "standard"
      end

      # Punctuation of combat lines, for ASCII readers and screen readers.
      ASCII = { "—" => "-", "·" => "|", "→" => "->", "×" => "x", "…" => "...", "━" => "=", "─" => "-", "█" => "#", "░" => "-",
                "⚔" => ">" }.freeze
      SPOKEN = { "→" => "=", "·" => ",", "×" => "times " }.freeze
      PUNCT = Regexp.union(ASCII.keys)

      # {!glyph} marks for one reader; a screen reader also loses the space
      # after a mark. ASCII readers get ASCII punctuation (-, |, ->).
      def glyphs(text, reader)
        if text.include?("{!")
          text = text.gsub(reader.sr ? /\{!([a-z_]+)\} ?/ : GLYPH) { reader.glyph(Regexp.last_match(1)) }
        end
        return text if reader.unicode && !reader.sr
        return text.gsub(PUNCT) { |c| SPOKEN[c] || c } if reader.sr && reader.unicode

        text.gsub(PUNCT) { |c| ASCII[c] }
      end

      # "27 slashing" + " + 9 fire": damage by type, largest first.
      def damage_words(comps, total)
        parts = Array(comps).select { |c| c.is_a?(Hash) && c["type"] && c["final"].to_f.round.positive? }
                            .sort_by { |c| -c["final"].to_f }
                            .map { |c| "#{c['final'].round} #{c['type'].to_s.tr('_', ' ')}" }
        return "#{total.round}" if parts.empty?
        return parts.first if parts.size == 1

        parts.join(" + ")
      end

      # Numbers with thousands separators (4,281).
      def num(n)
        i = n.to_f.round
        i.abs.to_s.reverse.scan(/\d{1,3}/).join(",").reverse.then { |s| i.negative? ? "-#{s}" : s }
      end

      def duration(seconds)
        s = seconds.to_f.round
        return "#{s}s" if s < 60

        m, s = s.divmod(60)
        return "#{m}m #{s}s" if m < 60

        h, m = m.divmod(60)
        "#{h}h #{m}m"
      end

      # A bar for combat blocks: cells in the reader's character set, or the
      # percentage alone for a screen reader.
      def bar(pct, size, reader, role: "health")
        pct = pct.to_f.clamp(0.0, 100.0)
        return "#{pct.round}%" if reader.sr

        full = (pct / 100.0 * size).round
        on, off = reader.unicode ? %w[█ ░] : %w[# -]
        "{@#{role}}#{on * full}{x}{@dim}#{off * (size - full)}{x}"
      end

      CONFIG_KEYS = %w[labels terms defaults bosses effects notes severity_health].freeze

      # A pack's combat_presentation settings or a Studio record, checked:
      #   labels:   words for headers: technique, spell, tech, ultimate,
      #             ability, defense, transformation, elite, boss,
      #             world_boss, and categories: { <action category> => kind }
      #   terms:    the feed's own words ("damage", "Party damage", "VICTORY"...)
      #   defaults: display defaults for players who haven't chosen
      #             (combat, combat_summary, combat_hud, combat_<filter>)
      #   bosses:   { <prototype id> => { announce:, victory: } }
      #   effects:  { <state, technique or source id> => a description }
      def check_config!(h, where = "combat_presentation")
        raise ValidationError, "#{where}: a hash" unless h.is_a?(Hash)

        h = h.to_h { |k, v| [k.to_s, v] }
        bad = h.keys - CONFIG_KEYS - %w[id]
        raise ValidationError, "#{where}: unknown setting #{bad.join(', ')} (settings: #{CONFIG_KEYS.join(', ')})" unless bad.empty?

        out = {}
        if (l = h["labels"])
          raise ValidationError, "#{where}: labels must be a hash" unless l.is_a?(Hash)

          out["labels"] = l.to_h do |k, v|
            if k.to_s == "categories"
              raise ValidationError, "#{where}: labels.categories must be a hash" unless v.is_a?(Hash)

              next ["categories", v.to_h { |c, kind| [c.to_s, short!(kind, "#{where}: labels.categories.#{c}", 30)] }]
            end
            [k.to_s, short!(v, "#{where}: labels.#{k}", 40)]
          end
        end
        if (t = h["terms"])
          raise ValidationError, "#{where}: terms must be a hash" unless t.is_a?(Hash)

          known = ::YamiMUD::Combat::Feed::TERMS.keys
          out["terms"] = t.to_h do |k, v|
            raise ValidationError, "#{where}: unknown term #{k} (terms: #{known.join(', ')})" unless known.include?(k.to_s)

            [k.to_s, short!(v, "#{where}: terms.#{k}", 60)]
          end
        end
        if (d = h["defaults"])
          raise ValidationError, "#{where}: defaults must be a hash" unless d.is_a?(Hash)

          out["defaults"] = d.to_h do |k, v|
            spec = Prefs::SPEC[k.to_s]
            ok = spec && (k.to_s.start_with?("combat") || k.to_s == "combat") && spec[:values]&.include?(v.to_s)
            raise ValidationError, "#{where}: defaults.#{k}: a combat preference and one of its values" unless ok

            [k.to_s, v.to_s]
          end
        end
        if (b = h["bosses"])
          raise ValidationError, "#{where}: bosses must be a hash" unless b.is_a?(Hash)

          out["bosses"] = b.to_h do |proto, spec|
            raise ValidationError, "#{where}: bosses.#{proto} must be a hash" unless spec.is_a?(Hash)

            [proto.to_s, spec.to_h do |k, v|
              raise ValidationError, "#{where}: bosses.#{proto}: announce or victory" unless %w[announce victory].include?(k.to_s)

              [k.to_s, Messages.check!(short!(v, "#{where}: bosses.#{proto}.#{k}", 300))]
            end]
          end
        end
        if (e = h["effects"])
          raise ValidationError, "#{where}: effects must be a hash" unless e.is_a?(Hash)

          out["effects"] = e.to_h { |k, v| [k.to_s, short!(v, "#{where}: effects.#{k}", 120)] }
        end
        if h.key?("severity_health")
          v = h["severity_health"]
          unless v.is_a?(Numeric) && v.to_f >= 1 && v.to_f <= 1_000_000
            raise ValidationError, "#{where}: severity_health is a health amount, 1 to 1,000,000 (how much health a blow is told against at most)"
          end

          out["severity_health"] = v.to_f
        end
        out
      end

      def short!(v, where, max)
        v = v.to_s
        raise ValidationError, "#{where}: at most #{max} characters" if v.length > max
        raise ValidationError, "#{where}: no colour codes or braces" if v.match?(/[{}]/) && max < 300
        raise ValidationError, "#{where}: can't contain links" if v.match?(/\{\/?send/i)

        v
      end

      ROMAN = %w[0 I II III IV V VI VII VIII IX X].freeze
      def roman(n) = ROMAN[n.to_i] || n.to_s
    end
  end
end
