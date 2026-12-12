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
        "status" => "states and conditions", "heal" => "healing", "defeat" => "defeat and recovery"
      }.freeze

      DEFAULT = {
        "heading" => "{bwhite}", "subheading" => "{bcyan}", "border" => "{blue}", "label" => "{cyan}", "value" => "",
        "dim" => "{bblack}", "emphasis" => "{bold}", "accent" => "{byellow}", "link" => "{bgreen}",
        "good" => "{green}", "warn" => "{yellow}", "bad" => "{red}", "info" => "{bcyan}",
        "you_hit" => "{bgreen}", "hit_you" => "{bred}", "others" => "{white}", "companion" => "{bcyan}",
        "critical" => "{bold}{byellow}", "avoid" => "{cyan}", "status" => "{magenta}", "heal" => "{bgreen}",
        "defeat" => "{bold}{bred}"
      }.freeze

      BUILTIN = {
        "default" => DEFAULT,
        # quieter: brightness and weight, little hue
        "muted" => DEFAULT.merge("heading" => "{bold}", "subheading" => "{bold}", "border" => "{bblack}", "label" => "{white}",
                                 "accent" => "{bold}", "link" => "{underline}", "info" => "{white}", "others" => "{bblack}",
                                 "companion" => "{white}", "you_hit" => "{bwhite}", "hit_you" => "{bold}{white}",
                                 "status" => "{white}", "avoid" => "{white}"),
        # for low vision and bright screens: bold, bright, no dim text
        "high_contrast" => DEFAULT.merge("heading" => "{bold}{bwhite}", "subheading" => "{bold}{byellow}", "border" => "{bwhite}",
                                         "label" => "{bold}{bcyan}", "dim" => "{white}", "good" => "{bold}{bgreen}",
                                         "warn" => "{bold}{byellow}", "bad" => "{bold}{bred}", "others" => "{bwhite}"),
        # no colour from the theme (the player's colour setting is untouched)
        "plain" => DEFAULT.transform_values { "" }
      }.freeze

      # Tags a role may use: the engine's colours and styles, hex and
      # 256-colour codes; never links or anything else.
      SAFE = /\A(?:\{(?:x|reset|bold|dim|italic|underline|u|reverse|b?(?:black|red|green|yellow|blue|magenta|cyan|white)|bg_(?:black|red|green|yellow|blue|magenta|cyan|white)|(?:bg)?#\h{6}|(?:bg)?c\d{1,3})\})*\z/

      module_function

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
