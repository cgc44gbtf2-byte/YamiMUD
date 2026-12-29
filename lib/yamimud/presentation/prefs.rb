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
    #   (1.0.12) combat_summary, combat_hud, combat_<filter> (CombatText::FILTERS)
    module Prefs
      SPEC = {
        "theme" => { kind: :theme, default: "default", help: "colour theme" },
        "width" => { kind: :width, default: "auto", help: "columns: auto (your client's window) or 40-250" },
        "detail" => { kind: :choice, values: %w[compact standard detailed], default: "standard", help: "how much commands show" },
        "prompt" => { kind: :choice, values: %w[off classic minimal standard detailed custom], default: "classic", help: "prompt preset" },
        "prompt_custom" => { kind: :template, default: "", help: "your own prompt (prompt custom <template>)" },
        "combat" => { kind: :choice, values: %w[minimal compact standard cinematic detailed technical], default: "standard",
                      help: "combat messages: compact, standard, cinematic, detailed, technical" },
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
        "gap" => { kind: :choice, values: %w[on off], default: "on", help: "a blank line between output and your prompt" },
        # (1.0.12) combat presentation: summaries, a combat line above the prompt, and filters
        "combat_summary" => { kind: :choice, values: %w[off boss on], default: "boss",
                              help: "a summary when a fight ends: on, after bosses and elites only (boss), or off" },
        "combat_hud" => { kind: :choice, values: %w[off on], default: "off", help: "a combat line above your prompt while you fight" },
        "combat_rounds" => { kind: :choice, values: %w[on off], default: "on", help: "in round-based fights, a heading for each round" }, # (1.0.35)
        # (1.0.12) spacing, apart from how much is told: tight (no blank
        # lines), normal (one before each ability, telegraph, phase and
        # victory), roomy (one before and after); auto: by the display mode
        "combat_spacing" => { kind: :choice, values: %w[auto tight normal roomy], default: "auto",
                              help: "blank lines around major combat events: auto (by display mode), tight, normal or roomy" }
      }.merge(CombatText::FILTERS.to_h do |k, f|
        [CombatText.filter_pref(k), { kind: :choice, values: f[:values], default: f[:default], help: "combat filter: #{f[:help]}" }]
      end).freeze

      # Combat modes before 1.0.0 had other names.
      COMBAT_ALIASES = { "minimal" => "compact" }.freeze

      KEY = "prefs"

      module_function

      def all(char)
        stored = char.respond_to?(:setting) ? (char.setting(KEY) || {}) : {}
        stored.is_a?(Hash) ? stored : {}
      end

      # The server's configuration, else (1.0.12) a pack's combat display
      # defaults (combat_presentation defaults:), else the engine's.
      def default(engine, name)
        v = engine&.config&.[]("presentation.#{name}")
        return v.to_s unless v.nil?

        pack = YamiMUD.best_effort("prefs: pack defaults") do
          c = engine&.combat
          c.respond_to?(:presentation_config) && c.enabled? ? c.presentation_config.dig("defaults", name.to_s) : nil
        end
        pack.nil? || !valid_default?(name, pack.to_s) ? SPEC.fetch(name)[:default] : pack.to_s
      end

      def valid_default?(name, v)
        spec = SPEC[name.to_s] or return false
        spec[:values].nil? || spec[:values].include?(v)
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
