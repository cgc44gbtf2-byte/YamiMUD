# frozen_string_literal: true

module YamiMUD
  module Presentation
    # Colour themes (1.0.0): semantic roles mapped to the engine's colour
    # tags. Output asks for a role ("heading", "good", "you_hit"), never a
    # colour, so a player's theme, a pack's theme or no colour at all
    # changes every command at once. ANSI.render still decides how the tags
    # reach the client (16, 256 or true colour, or none).
    #
    # Packs add themes with `presentation_theme :name, base: :default,
    # roles: { heading: "{bmagenta}" }`; builders with presentation_theme
    # records in the Studio. A theme names only the roles it changes.
    module Theme
      ROLES = {
        # layout
        "heading" => "titles of a screen", "subheading" => "titles of a section", "border" => "rules and frames",
        "label" => "names in name: value pairs and table headings", "value" => "values", "dim" => "secondary text",
        "emphasis" => "stressed words", "accent" => "names and highlights", "link" => "commands to type",
        # state
        "good" => "success, full, ready", "warn" => "warnings, half", "bad" => "errors, low, danger",
        "info" => "notes and hints",
        # combat (Presentation::CombatText)
        "you_hit" => "your attacks", "hit_you" => "attacks on you", "others" => "other combatants",
        "companion" => "your companions' actions", "critical" => "critical hits", "avoid" => "dodges, blocks and parries",
        "status" => "states and conditions", "heal" => "healing", "defeat" => "defeat and recovery",
        # combat presentation (docs/PRESENTATION.md#combat-presentation)
        "dmg_out" => "damage you deal (the numbers)", "dmg_in" => "damage you take (the numbers)",
        "ally" => "your party's and allies' attacks", "miss" => "attacks that miss", "dodge" => "dodges", "parry" => "parries",
        "block" => "blocks", "absorb" => "damage absorbed", "environment" => "damage from the surroundings",
        "ability" => "your abilities", "enemy_ability" => "enemies' abilities", "telegraph" => "boss telegraphs and warnings",
        "transform" => "transformations", "interrupt" => "interruptions", "reward" => "victories and rewards",
        "boss" => "bosses and elites", "vehicle" => "vehicles and mechs",
        # game meanings: every system colours the same thing the same way
        "text" => "ordinary text", "error" => "errors (bad is also danger and low)", "command" => "commands in help and hints",
        "health" => "health", "stamina" => "stamina", "energy" => "energy and other reserves",
        "physical" => "physical damage", "magical" => "energy, elemental and other non-physical damage",
        "positive" => "beneficial effects and bonuses", "negative" => "harmful effects and penalties",
        "friendly" => "allies, party members, your own", "neutral" => "the indifferent", "hostile" => "enemies",
        "exit" => "exits and directions", "currency" => "money",
        # tiers, lowest to highest: equipment rarity, statistic ranks and equipment ranks
        "tier_0" => "the lowest tier (common, ranks at the bottom)", "tier_1" => "tier 1", "tier_2" => "tier 2",
        "tier_3" => "tier 3", "tier_4" => "tier 4", "tier_5" => "tier 5", "tier_6" => "the highest tier (unique, top ranks)"
      }.freeze

      TIERS = 7

      DEFAULT = {
        "heading" => "{bwhite}", "subheading" => "{bcyan}", "border" => "{blue}", "label" => "{cyan}", "value" => "",
        "dim" => "{bblack}", "emphasis" => "{bold}", "accent" => "{byellow}", "link" => "{bgreen}",
        "good" => "{green}", "warn" => "{yellow}", "bad" => "{red}", "info" => "{bcyan}",
        # (1.0.12: combat in the readable base colours, not the bright ones)
        "you_hit" => "{green}", "hit_you" => "{red}", "others" => "{white}", "companion" => "{cyan}",
        "critical" => "{bold}{yellow}", "avoid" => "{cyan}", "status" => "{magenta}", "heal" => "{green}",
        "defeat" => "{bold}{red}",
        "dmg_out" => "{green}", "dmg_in" => "{red}", "ally" => "{cyan}", "miss" => "{bblack}", "dodge" => "{cyan}",
        "parry" => "{cyan}", "block" => "{cyan}", "absorb" => "{blue}", "environment" => "{yellow}", "ability" => "{magenta}",
        "enemy_ability" => "{yellow}", "telegraph" => "{bold}{yellow}", "transform" => "{magenta}", "interrupt" => "{yellow}",
        "reward" => "{yellow}", "boss" => "{bold}{red}", "vehicle" => "{blue}",
        "text" => "", "error" => "{bred}", "command" => "{bgreen}", "health" => "{red}", "stamina" => "{yellow}", "energy" => "{cyan}",
        "physical" => "{white}", "magical" => "{bmagenta}", "positive" => "{green}", "negative" => "{red}",
        "friendly" => "{bgreen}", "neutral" => "{white}", "hostile" => "{bred}", "exit" => "{green}", "currency" => "{byellow}",
        "tier_0" => "{white}", "tier_1" => "{green}", "tier_2" => "{blue}", "tier_3" => "{magenta}", "tier_4" => "{byellow}",
        "tier_5" => "{bred}", "tier_6" => "{bcyan}"
      }.freeze

      # What a theme lays out besides colour. Each theme may set
      # any of these ("style" in packs and records); unset, the default.
      STYLE = {
        "header" => { values: %w[rule box underline bracket plain], default: "rule", help: "how screen titles are drawn" },
        "border" => { values: %w[single double heavy ascii none], default: "single", help: "rules and frames" },
        "bars" => { values: %w[blocks shades dots ascii brackets], default: "blocks", help: "progress bar characters" },
        "spacing" => { values: %w[compact normal relaxed], default: "normal", help: "space between columns and sections" },
        "table_rule" => { values: %w[on off], default: "off", help: "a rule under table headings" },
        "notices" => { values: %w[symbols words brackets], default: "symbols", help: "how success, warnings and errors are marked" },
        "density" => { values: %w[compact standard detailed], default: "standard", help: "detail for players who have not chosen" },
        "prompt" => { values: %w[classic minimal standard detailed], default: "classic", help: "prompt for players who have not chosen" },
        "separator" => { pattern: /\A[^{}\n]{1,5}\z/, default: " | ", help: "between parts of a line (prompts, HUD)" },
        # none: no colour reaches the player at all, from the theme or
        # from anything else (prompts, messages, content); weight and
        # underline still do
        "colour" => { values: %w[full none], default: "full", help: "full colour, or none at all (bold and underline only)" }
      }.freeze

      def self.style_defaults = STYLE.to_h { |k, v| ["style.#{k}", v[:default]] }

      CLASSIC = DEFAULT.merge(style_defaults).freeze

      MODERN = CLASSIC.merge(
        "heading" => "{bold}{#e6e9ef}", "subheading" => "{#8fbcbb}", "border" => "{#4c566a}", "label" => "{#88c0d0}",
        "value" => "{#d8dee9}", "dim" => "{#6b7385}", "emphasis" => "{bold}", "accent" => "{#ebcb8b}", "link" => "{#a3be8c}",
        "good" => "{#a3be8c}", "warn" => "{#ebcb8b}", "bad" => "{#bf616a}", "info" => "{#81a1c1}", "you_hit" => "{#a3be8c}",
        "hit_you" => "{#d08770}", "others" => "{#b9bfca}", "companion" => "{#88c0d0}", "critical" => "{bold}{#ebcb8b}",
        "avoid" => "{#81a1c1}", "status" => "{#b48ead}", "heal" => "{#a3be8c}", "defeat" => "{bold}{#bf616a}",
        "dmg_out" => "{#a3be8c}", "dmg_in" => "{#d08770}", "ally" => "{#88c0d0}", "miss" => "{#6b7385}", "dodge" => "{#81a1c1}",
        "parry" => "{#81a1c1}", "block" => "{#81a1c1}", "absorb" => "{#5e81ac}", "environment" => "{#d8b46a}",
        "ability" => "{#b48ead}", "enemy_ability" => "{#ebcb8b}", "telegraph" => "{bold}{#ebcb8b}", "transform" => "{#c895c0}",
        "interrupt" => "{#ebcb8b}", "reward" => "{#ebcb8b}", "boss" => "{bold}{#bf616a}", "vehicle" => "{#81a1c1}",
        "text" => "", "error" => "{#bf616a}", "command" => "{#a3be8c}", "health" => "{#bf616a}", "stamina" => "{#ebcb8b}",
        "energy" => "{#88c0d0}", "physical" => "{#d8dee9}", "magical" => "{#b48ead}", "positive" => "{#a3be8c}",
        "negative" => "{#d08770}", "friendly" => "{#a3be8c}", "neutral" => "{#d8dee9}", "hostile" => "{#bf616a}",
        "exit" => "{#8fbcbb}", "currency" => "{#ebcb8b}", "tier_0" => "{#c0c5ce}", "tier_1" => "{#a3be8c}", "tier_2" => "{#81a1c1}",
        "tier_3" => "{#b48ead}", "tier_4" => "{#ebcb8b}", "tier_5" => "{#d08770}", "tier_6" => "{#88e0e8}",
        "style.header" => "rule", "style.border" => "single", "style.bars" => "shades", "style.table_rule" => "on",
        "style.prompt" => "standard"
      ).freeze

      # The sixteen plain colours beside the black, white and ruby of the
      # YamiMUD logo: the cyans of titles and commands become its ruby and
      # rose, the others stay what they are called. The web client's
      # yamimud theme has the same (public/client/js/settings.js).
      YAMIMUD_PALETTE = {
        "black" => "#3a3a42", "red" => "#ff7a63", "green" => "#86cf95", "yellow" => "#e2c48d", "blue" => "#86a9dc",
        "magenta" => "#cfa3e6", "cyan" => "#ff9fae", "white" => "#bcbcc6", "bblack" => "#85858f", "bred" => "#ff6a45",
        "bgreen" => "#a9e5b4", "byellow" => "#ffcf5c", "bblue" => "#a9c6f2", "bmagenta" => "#e3c2f5", "bcyan" => "#ff3b57",
        "bwhite" => "#ffffff",
        # with sixteen colours: red for ruby, white for rose, no dark blue
        basic: { "bcyan" => "bred", "cyan" => "bwhite", "blue" => "bblue" }.freeze
      }.freeze

      BUILTIN = {
        # the engine's own look: white titles, ruby headings, rose commands.
        # Its colours are plain names, so that a client that has its own
        # sixteen (the web client's themes) shows it in them.
        "yamimud" => CLASSIC.merge(
          "border" => "{dim}{bcyan}", "label" => "{white}", "link" => "{cyan}", "command" => "{cyan}", "exit" => "{cyan}",
          "energy" => "{blue}", "avoid" => "{blue}", "dodge" => "{blue}", "parry" => "{blue}", "block" => "{blue}",
          "companion" => "{bblue}", "ally" => "{bblue}", "info" => "{bblue}", "palette" => YAMIMUD_PALETTE
        ).freeze,
        # the five named themes
        "classic" => CLASSIC,
        "modern_dark" => MODERN,
        "minimal" => CLASSIC.merge(DEFAULT.keys.to_h { |k| [k, ""] }).merge(
          "heading" => "{bold}", "subheading" => "{bold}", "label" => "{bblack}", "dim" => "{bblack}", "warn" => "{yellow}",
          "bad" => "{red}", "error" => "{red}", "hit_you" => "{red}", "critical" => "{bold}", "accent" => "{bold}",
          "style.header" => "plain", "style.border" => "none", "style.bars" => "ascii", "style.spacing" => "compact",
          "style.density" => "compact", "style.prompt" => "minimal"
        ).freeze,
        # Before 1.0.0 "default": kept as a name for characters who chose it.
        "default" => CLASSIC,
        # quieter: brightness and weight, little hue
        "muted" => CLASSIC.merge("heading" => "{bold}", "subheading" => "{bold}", "border" => "{bblack}", "label" => "{white}",
                                 "accent" => "{bold}", "link" => "{underline}", "info" => "{white}", "others" => "{bblack}",
                                 "companion" => "{white}", "you_hit" => "{bwhite}", "hit_you" => "{bold}{white}",
                                 "status" => "{white}", "avoid" => "{white}"),
        # for low vision and bright screens: bold, bright, no dim text
        "high_contrast" => CLASSIC.merge("heading" => "{bold}{bwhite}", "subheading" => "{bold}{byellow}", "border" => "{bwhite}",
                                         "label" => "{bold}{bcyan}", "dim" => "{white}", "good" => "{bold}{bgreen}",
                                         "warn" => "{bold}{byellow}", "bad" => "{bold}{bred}", "others" => "{bwhite}",
                                         "error" => "{bold}{bred}", "negative" => "{bold}{bred}", "positive" => "{bold}{bgreen}",
                                         "hostile" => "{bold}{bred}", "friendly" => "{bold}{bgreen}", "tier_0" => "{bwhite}",
                                         "you_hit" => "{bold}{bgreen}", "hit_you" => "{bold}{bred}", "dmg_in" => "{bold}{bred}",
                                         "dmg_out" => "{bold}{bgreen}", "telegraph" => "{bold}{byellow}", "miss" => "{white}",
                                         "style.border" => "heavy", "style.notices" => "words"),
        # no colour, but weight and underline still mark what matters
        "monochrome" => CLASSIC.merge(DEFAULT.keys.to_h { |k| [k, ""] }).merge(
          "heading" => "{bold}", "subheading" => "{bold}", "emphasis" => "{bold}", "accent" => "{bold}", "link" => "{underline}",
          "command" => "{underline}", "warn" => "{bold}", "bad" => "{bold}", "error" => "{bold}", "hit_you" => "{bold}",
          "critical" => "{bold}{underline}", "defeat" => "{bold}", "hostile" => "{bold}", "tier_4" => "{bold}", "tier_5" => "{bold}",
          "telegraph" => "{bold}{underline}", "boss" => "{bold}", "ability" => "{bold}", "dmg_in" => "{bold}", "interrupt" => "{bold}",
          "reward" => "{bold}", "miss" => "", "absorb" => "{underline}",
          "tier_6" => "{bold}{underline}", "style.notices" => "words", "style.bars" => "ascii", "style.colour" => "none"
        ).freeze,
        # for colour-blind players: the Okabe-Ito palette (blue and
        # orange, never red against green); every combat line also says in
        # words what its colour means
        "colorblind" => CLASSIC.merge(
          "you_hit" => "{#56b4e9}", "hit_you" => "{#e69f00}", "dmg_out" => "{#56b4e9}", "dmg_in" => "{#e69f00}",
          "others" => "{white}", "ally" => "{#009e73}", "companion" => "{#009e73}", "hostile" => "{#d55e00}",
          "friendly" => "{#56b4e9}", "critical" => "{bold}{#f0e442}", "heal" => "{#009e73}", "defeat" => "{bold}{#d55e00}",
          "good" => "{#56b4e9}", "bad" => "{#d55e00}", "error" => "{#d55e00}", "warn" => "{#f0e442}", "positive" => "{#56b4e9}",
          "negative" => "{#e69f00}", "health" => "{#e69f00}", "telegraph" => "{bold}{#f0e442}", "boss" => "{bold}{#d55e00}",
          "ability" => "{#cc79a7}", "enemy_ability" => "{#e69f00}", "status" => "{#cc79a7}", "absorb" => "{#0072b2}",
          "reward" => "{#f0e442}", "miss" => "{bblack}", "dodge" => "{#0072b2}", "parry" => "{#0072b2}", "block" => "{#0072b2}",
          "avoid" => "{#0072b2}", "interrupt" => "{#f0e442}", "style.notices" => "words"
        ).freeze,
        # no colour from the theme (the player's colour setting is untouched)
        "plain" => CLASSIC.merge(DEFAULT.keys.to_h { |k| [k, ""] }).freeze
      }.freeze

      # Tags a role may use: the engine's colours and styles, hex and
      # 256-colour codes; never links or anything else.
      SAFE = /\A(?:\{(?:x|reset|bold|dim|italic|underline|u|reverse|b?(?:black|red|green|yellow|blue|magenta|cyan|white)|bg_(?:black|red|green|yellow|blue|magenta|cyan|white)|(?:bg)?#\h{6}|(?:bg)?c\d{1,3})\})*\z/

      module_function

      # A theme's layout ("style"), checked: {"header" => "box"} becomes
      # {"style.header" => "box"}.
      def check_style!(style, where = "theme")
        return {} if style.nil?
        raise ValidationError, "#{where}: style must be a hash" unless style.is_a?(Hash)

        style.to_h do |k, v|
          k = k.to_s
          spec = STYLE[k] or raise ValidationError, "#{where}: unknown style #{k} (styles: #{STYLE.keys.join(', ')})"
          v = v.to_s
          ok = spec[:values] ? spec[:values].include?(v) : spec[:pattern].match?(v)
          raise ValidationError, "#{where}: style #{k} is one of #{spec[:values]&.join(', ') || 'up to 5 characters, no braces'}" unless ok

          ["style.#{k}", v]
        end
      end

      # A theme's roles, checked: unknown roles and unsafe tags are refused.
      def check!(roles, where = "theme")
        raise ValidationError, "#{where}: roles must be a hash" unless roles.is_a?(Hash)

        roles.to_h do |k, v|
          k = k.to_s
          raise ValidationError, "#{where}: unknown role #{k} (roles: #{ROLES.keys.join(', ')})" unless ROLES.key?(k)

          v = v.to_s
          raise ValidationError, "#{where}: #{k} must be colour tags such as {bold}{red} (got #{v.inspect})" unless SAFE.match?(v)

          [k, v]
        end
      end
    end
  end
end
