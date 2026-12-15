# frozen_string_literal: true

module YamiMUD
  module Presentation
    # Player preferences (1.0.0), kept in the character's settings (saved
    # with the character, like 'color'). Each has a default from the
    # server's configuration (presentation.*).
    #
    #   theme         a colour theme (Theme::BUILTIN, packs', the Studio's)
    #   width         auto (the client's window, else 80) or 40-250 columns
    #   detail        compact | standard | detailed: how much commands show
    #   prompt        off | classic | minimal | standard | detailed | custom
    #   prompt_custom the custom prompt's template (Presentation::Prompt)
    #   combat        compact | standard | detailed: combat messages
    #   charset       auto | unicode | ascii: lines, bars and symbols
    #   page          0 (off) or 10-200: lines per page of long output
    #   screenreader  auto (the client says) | on | off
    #   autolook      on | off: the room when you arrive
    #   brief         on | off: rooms you arrive in without their description
    #   (1.0.0, 'display') hud, map, bars, slots, notices, room, gap
    module Prefs
      SPEC = {
        "theme" => { kind: :theme, default: "default", help: "colour theme" },
        "width" => { kind: :width, default: "auto", help: "columns: auto (your client's window) or 40-250" },
        "detail" => { kind: :choice, values: %w[compact standard detailed], default: "standard", help: "how much commands show" },
        "prompt" => { kind: :choice, values: %w[off classic minimal standard detailed custom], default: "classic", help: "prompt preset" },
        "prompt_custom" => { kind: :template, default: "", help: "your own prompt (prompt custom <template>)" },
        "combat" => { kind: :choice, values: %w[minimal compact standard detailed technical], default: "standard",
                      help: "combat messages: minimal (compact), standard, detailed, technical" },
        "charset" => { kind: :choice, values: %w[auto unicode ascii], default: "auto", help: "lines, bars and symbols" },
        "page" => { kind: :page, default: "0", help: "lines per page of long output (0: no paging)" },
        "screenreader" => { kind: :choice, values: %w[auto on off], default: "auto", help: "output for screen readers" },
        "autolook" => { kind: :choice, values: %w[on off], default: "on", help: "see the room when you arrive" },
        "brief" => { kind: :choice, values: %w[on off], default: "off", help: "arriving shows rooms without their description" },
        # (1.0.0) display: what else is shown, and how
        "hud" => { kind: :choice, values: %w[off compact full], default: "off", help: "a status line above your prompt (off, compact, full)" },
        "map" => { kind: :choice, values: %w[off on], default: "off", help: "a small map with the room when you look or arrive" },
        "bars" => { kind: :choice, values: %w[theme blocks shades dots ascii brackets], default: "theme", help: "progress bar style (theme: the theme's)" },
        "slots" => { kind: :choice, values: %w[filled all], default: "filled", help: "equipment: only filled slots, or every slot" },
        "notices" => { kind: :choice, values: %w[theme symbols words brackets], default: "theme", help: "how success, warnings and errors are marked" },
        "room" => { kind: :choice, values: %w[classic sections], default: "classic", help: "rooms: classic lines, or grouped by kind" },
        "gap" => { kind: :choice, values: %w[on off], default: "on", help: "a blank line between output and your prompt" }
      }.freeze

      # Combat modes before 1.0.0 had other names.
      COMBAT_ALIASES = { "minimal" => "compact" }.freeze

      KEY = "prefs"

      module_function

      def all(char)
        stored = char.respond_to?(:setting) ? (char.setting(KEY) || {}) : {}
        stored.is_a?(Hash) ? stored : {}
      end

      def default(engine, name)
        v = engine&.config&.[]("presentation.#{name}")
        v.nil? ? SPEC.fetch(name)[:default] : v.to_s
      end

      # Whether the player chose this preference (rather than the default).
      def explicit?(char, name) = !char.nil? && all(char).key?(name.to_s)

      def get(engine, char, name)
        name = name.to_s
        v = char ? all(char)[name] : nil
        v.nil? ? default(engine, name) : v.to_s
      end

      # Checks and stores one preference; returns the stored value.
      def set(engine, char, name, value)
        name = name.to_s
        spec = SPEC[name] or raise ValidationError, "No preference '#{name}'. Preferences: #{SPEC.keys.join(', ')}."
        v = check(engine, name, spec, value.to_s.strip)
        prefs = all(char).merge(name => v)
        prefs.delete(name) if v == default(engine, name) && name != "prompt_custom"
        char.set_setting(KEY, prefs)
        v
      end

      def check(engine, name, spec, v)
        case spec[:kind]
        when :choice
          v = v.downcase
          raise ValidationError, "#{name}: one of #{spec[:values].join(', ')}." unless spec[:values].include?(v)
        when :theme
          v = v.downcase
          names = engine ? engine.presentation.theme_names : Theme::BUILTIN.keys
          raise ValidationError, "theme: one of #{names.join(', ')}." unless names.include?(v)
        when :width
          v = v.downcase
          unless v == "auto" || (v.match?(/\A\d+\z/) && v.to_i.between?(40, 250))
            raise ValidationError, "width: auto, or a number from 40 to 250."
          end
        when :page
          raise ValidationError, "page: 0 (off) or 10 to 200 lines." unless v.match?(/\A\d+\z/) && (v.to_i.zero? || v.to_i.between?(10, 200))

          v = v.to_i.to_s
        when :template
          Prompt.check!(v)
        end
        v
      end
    end
  end
end
