# frozen_string_literal: true

module YamiMUD
  module WebUI
    # What a game may say about how the web client looks and names things
    # (web_theme and web_client in content packs, `webclient` in the
    # configuration). Everything is checked here and is plain data: colours
    # as "#rrggbb", fonts and bases by name, words as short text. A pack can
    # restyle the whole client and can't put markup, style sheets, addresses
    # or scripts into it.
    module Theme
      PRESETS = %w[yamimud dark_fantasy classic_terminal high_contrast science_fiction minimalist].freeze
      FONTS = %w[clean angular system sans serif mono rounded].freeze
      COLORS = %w[background surface panel raised border border_strong text muted accent accent_text button button_text link
                  good warn bad info terminal terminal_text input focus].freeze
      # The plain colours of the game's text ({cyan}, {bgreen}...).
      TEXT = (ANSI::BASE + ANSI::BASE.map { |c| "b#{c}" }).freeze
      COMBAT = %w[you_hit hit_you companion ally hostile others heal critical miss dodge parry block absorb interrupt
                  ability enemy_ability telegraph boss environment vehicle status transform defeat reward].freeze
      # Panel and control names a game may call something else.
      TERMS = %w[resources statistics effects equipment inventory map occupants target party companions vehicle environment
                 journal quests achievements proficiencies techniques round settings wallet].freeze
      TABS = %w[general tells party faction trade roleplay system].freeze
      COLOR = /\A#[0-9a-fA-F]{6}\z/
      ID = /\A[a-z][a-z0-9_]{0,31}\z/

      module_function

      def check_theme!(id, attrs)
        where = "web_theme #{id}"
        a = attrs.transform_keys(&:to_s)
        unknown!(where, a.keys, %w[name base description colors text combat rarity resources font title_font text_font default])
        { name: words(where, "name", a["name"] || id.to_s.tr("_", " ").split.map(&:capitalize).join(" "), 40),
          description: a["description"] && words(where, "description", a["description"], 200),
          base: one_of(where, "base", a["base"] || "dark_fantasy", PRESETS),
          colors: colors(where, "colors", a["colors"], COLORS), combat: colors(where, "combat", a["combat"], COMBAT),
          text: colors(where, "text", a["text"], TEXT),
          resources: colors(where, "resources", a["resources"], nil), rarity: palette(where, a["rarity"]),
          font: a["font"] && one_of(where, "font", a["font"], FONTS),
          title_font: a["title_font"] && one_of(where, "title_font", a["title_font"], FONTS),
          text_font: a["text_font"] && one_of(where, "text_font", a["text_font"], FONTS),
          default: a["default"] == true }.compact
      end

      def check_client!(attrs)
        where = "web_client"
        a = attrs.transform_keys(&:to_s)
        unknown!(where, a.keys, %w[title tagline emblem welcome terms channels])
        { title: a["title"] && words(where, "title", a["title"], 60), tagline: a["tagline"] && words(where, "tagline", a["tagline"], 120),
          emblem: a["emblem"] && words(where, "emblem", a["emblem"], 3), welcome: a["welcome"] && words(where, "welcome", a["welcome"], 400),
          terms: terms(where, a["terms"]), channels: channels(where, a["channels"]) }.compact
      end

      def terms(where, h)
        hash!(where, "terms", h).to_h do |k, v|
          one_of(where, "terms", k, TERMS)
          [k.to_s, words(where, "terms.#{k}", v, 32)]
        end
      end

      # Which communication tab a channel belongs to: { market: :trade }.
      def channels(where, h)
        hash!(where, "channels", h).to_h do |k, v|
          raise ContentError, "#{where}: channels: #{k.inspect} is no channel name" unless k.to_s.match?(ID)

          [k.to_s, one_of(where, "channels.#{k}", v, TABS)]
        end
      end

      def colors(where, field, h, allowed)
        hash!(where, field, h).to_h do |k, v|
          if allowed ? !allowed.include?(k.to_s) : !k.to_s.match?(ID)
            raise ContentError, "#{where}: #{field}: unknown name #{k}#{" (one of #{allowed.join(', ')})" if allowed}"
          end

          [k.to_s, color(where, "#{field}.#{k}", v)]
        end
      end

      def palette(where, list)
        return [] if list.nil?
        raise ContentError, "#{where}: rarity must be a list of up to 12 colours" unless list.is_a?(Array) && list.size <= 12

        list.map { |c| color(where, "rarity", c) }
      end

      def color(where, field, value)
        raise ContentError, "#{where}: #{field} must be a colour like \"#c9a227\"" unless value.to_s.match?(COLOR)

        value.to_s.downcase
      end

      def one_of(where, field, value, list)
        raise ContentError, "#{where}: #{field} must be one of #{list.join(', ')}" unless list.include?(value.to_s)

        value.to_s
      end

      def words(where, field, value, max)
        text = ANSI.strip(value.to_s).gsub(/[[:cntrl:][:space:]]+/, " ").strip
        raise ContentError, "#{where}: #{field} must be 1 to #{max} characters" if text.empty? || text.length > max

        text
      end

      def hash!(where, field, value)
        return {} if value.nil?
        raise ContentError, "#{where}: #{field} must be { name => value }" unless value.is_a?(Hash) && value.size <= 60

        value
      end

      def unknown!(where, given, known)
        bad = given - known
        raise ContentError, "#{where}: unknown setting #{bad.join(', ')} (known: #{known.join(', ')})" unless bad.empty?
      end
    end
  end
end
