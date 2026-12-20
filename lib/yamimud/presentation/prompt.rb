# frozen_string_literal: true

module YamiMUD
  module Presentation
    # Players' prompts (1.0.0, docs/PRESENTATION.md#prompts). A prompt is a
    # template of text, colour tags and tokens; each token is filled in from
    # the engine's systems as they are defined in this game: resources
    # come from the game's definitions (no game is assumed to have health
    # or mana), and a token of a system that is off is simply empty.
    #
    #   %{resources}       the resources this game shows in prompts
    #   %{res:ID} %{max:ID} %{pct:ID} %{bar:ID}   one resource (id or abbreviation)
    #   %{combat}          "fighting" (and against how many), or nothing
    #   %{target}          your opponent's condition
    #   %{move}            riding, aboard, or nothing when on foot
    #   %{weapon}          what you wield
    #   %{effects}         states you are in (hidden, stunned...)
    #   %{companion}       your active companions' condition
    #   %{mount}           your mount's or vehicle's resources
    #   %{env}             time of day and weather, where simulated
    #   %{room} %{exits}   where you are and the ways out
    #   %{territory}       the territory you are in, and who holds it
    #   %{name}            your name (1.0.0)
    #   %{hud}             the HUD's line (1.0.0, Presentation::Hud)
    #   %{sep}             the theme's separator (1.0.0)
    #   %{n}               a new line: prompts of several lines (1.0.0)
    #
    #   %{?TOKEN}...%{/}   only when TOKEN has something to show
    class Prompt
      PRESETS = {
        "minimal" => "%{resources}> ",
        "standard" => "%{resources}%{?combat}[%{combat}%{?target} %{target}%{/}] %{/}%{?mount}%{mount} %{/}> ",
        "detailed" => "%{resources}%{?combat}[%{combat}%{?target} %{target}%{/}] %{/}%{?weapon}{@dim}%{weapon}{x} %{/}" \
                      "%{?effects}(%{effects}) %{/}%{?companion}%{companion} %{/}%{?mount}%{mount} %{/}%{?env}{@dim}%{env}{x} %{/}> "
      }.freeze
      TOKEN_HELP = {
        "resources" => "the resources this game shows in prompts", "res" => "one resource's value: %{res:ID}",
        "max" => "one resource's maximum: %{max:ID}", "pct" => "one resource's percentage: %{pct:ID}",
        "bar" => "one resource as a bar: %{bar:ID}", "combat" => "whether you are fighting, and how many",
        "target" => "your opponent's condition", "move" => "riding, aboard, or nothing on foot",
        "weapon" => "what you wield", "effects" => "states you are in", "companion" => "your companions' condition",
        "mount" => "your mount's or vehicle's resources", "env" => "time of day and weather, where simulated",
        "room" => "the room you are in", "exits" => "the ways out",
        "territory" => "the territory you are in, and who holds it",
        "name" => "your name", "hud" => "the HUD's status line (see 'hud')", "sep" => "the theme's separator",
        "n" => "a new line (a prompt of several lines)"
      }.freeze
      TOKENS = TOKEN_HELP.keys.freeze
      TOKEN = /%\{([a-z]+)(?::([A-Za-z0-9_]+))?\}/
      SECTION = %r{%\{\?([a-z]+(?::[A-Za-z0-9_]+)?)\}((?:(?!%\{\?).)*?)%\{/\}}m

      def self.check!(tpl)
        raise ValidationError, "a prompt is at most 300 characters" if tpl.length > 300
        raise ValidationError, "prompts can't contain links" if tpl.match?(/\{\/?send/i)

        bad = tpl.scan(/%\{\??([a-z]+)/).flatten.uniq - TOKENS
        raise ValidationError, "unknown prompt tokens: #{bad.join(', ')} (tokens: #{TOKENS.join(', ')})" unless bad.empty?

        opens = tpl.scan("%{?").size
        raise ValidationError, "every %{?token} needs a %{/}" unless opens == tpl.scan("%{/}").size

        tpl
      end

      def initialize(presentation)
        @p = presentation
        @engine = presentation.engine
      end

      # The prompt for a session, as text with colour tags. (1.0.0) With the
      # HUD on, its line comes first; a player who hasn't chosen a prompt
      # gets their theme's.
      def render(session)
        char = session.character
        text = fit(render_prompt(session), @p.format_for(session))
        text = with_combat_line(char, session, text) # (1.0.12)
        return text if Prefs.get(@engine, char, "hud") == "off"
        return text if Prefs.get(@engine, char, "prompt") == "custom" && Prefs.get(@engine, char, "prompt_custom").include?("%{hud}")

        "#{@p.hud.line(char, @p.format_for(session))}\n#{text}"
      end

      NBSP = "\u00A0"
      GLUE = / (?=(?:\{[^{}\s]*\})*[+-]?\d)/

      # (1.0.0) A prompt wider than the screen wraps between its parts (never
      # inside a number), the rest indented under it, and still ends in its
      # space for typing. Prompts that fit are left exactly as they are.
      def fit(text, f)
        return text if text.split("\n").all? { |l| f.visible(l) <= f.width }

        tail = text[/ +\z/].to_s
        # a label stays with the number after it ("HP 100/100", "cub 50%"):
        # joined for the wrap, then given back its plain space
        body = text.rstrip.gsub(GLUE, NBSP)
        # (the typing space counts too: lines are fitted that much narrower,
        # so the last one never ends a column past the width)
        "#{f.fit(body, [f.width - tail.length, 1].max).tr(NBSP, ' ')}#{tail}"
      end

      # (1.0.12) display combat_hud on: a combat line above the prompt
      # while fighting (Combat::Presentation#hud_line).
      def with_combat_line(char, session, text)
        return text unless char && Prefs.get(@engine, char, "combat_hud") == "on"

        c = @engine.combat
        return text unless c.respond_to?(:hud_line) && c.enabled?

        line = YamiMUD.best_effort("prompt: combat line") { c.hud_line(char, @p.format_for(session)) }
        line ? "#{c.themed(char, line)}\n#{text}" : text
      end

      def render_prompt(session)
        char = session.character
        preset = @p.default_by_theme(char, "prompt", @p.theme_of(char), "prompt")
        case preset
        when "off" then "> "
        when "classic" then "#{@engine.rpg.prompt_for(char)}{x}> "
        when "custom"
          tpl = Prefs.get(@engine, char, "prompt_custom")
          # (a space after it, as after every prompt: commands' arguments lose trailing spaces)
          tpl.to_s.strip.empty? ? "> " : "#{fill(tpl, char, @p.format_for(session)).rstrip} "
        else fill(PRESETS.fetch(preset, PRESETS["minimal"]), char, @p.format_for(session))
        end
      end

      # A template filled in for a session's character, as it would show
      # (nothing is kept).
      def preview(session, tpl) = "#{fill(Prompt.check!(tpl), session.character, @p.format_for(session)).rstrip} "

      # (1.0.0) One token's value for a character (the HUD reads these).
      def value(name, char, f, arg = nil) = token(name, arg, char, f).to_s

      # A template filled in for a character.
      def fill(tpl, char, f)
        cache = {}
        get = ->(name, arg) { cache[[name, arg]] ||= YamiMUD.best_effort("prompt #{name}") { token(name, arg, char, f).to_s } || "" }
        text = tpl.dup
        8.times do
          break unless text.match?(SECTION)

          text = text.gsub(SECTION) do
            name, arg = Regexp.last_match(1).split(":", 2)
            body = Regexp.last_match(2)
            get.(name, arg).empty? ? "" : body
          end
        end
        text.gsub(TOKEN) { get.(Regexp.last_match(1), Regexp.last_match(2)) }
            .gsub(Messages::ROLE) { f.style.theme[Regexp.last_match(1)].to_s }
      end

      private

      def rpg = @engine.rpg

      def resource_def(arg)
        return nil unless arg && rpg.resources?

        a = arg.downcase
        rpg.defs.resources.values.find { |d| d.id == a || d.abbrev.to_s.downcase == a }
      end

      def token(name, arg, char, f)
        case name
        when "resources" then resources(char, f)
        when "res", "max", "pct", "bar"
          d = resource_def(arg) or return ""
          v = rpg.resource_value(char, d.id) or return ""
          m = rpg.resource_max(char, d.id).to_f
          case name
          when "res" then rpg.send(:round_res, d, v).to_s
          when "max" then rpg.send(:round_res, d, m).to_s
          when "pct" then "#{f.percent(v, m)}%"
          else f.bar(v, m, size: 8)
          end
        when "combat" then combat(char)
        when "target" then target(char, f)
        when "move" then move(char)
        when "weapon" then weapon(char)
        when "effects" then effects(char)
        when "companion" then companions(char, f)
        when "mount" then mount(char, f)
        when "env" then env(char)
        when "room" then char.room ? ANSI.strip(char.room.name) : ""
        when "territory" then @engine.respond_to?(:territories) ? (@engine.territories.prompt_label(char) || "") : ""
        when "name" then char.name.to_s
        when "hud" then @p.hud.line(char, f)
        when "sep" then f.separator
        when "n" then "\n"
        when "exits" then char.room ? "[#{char.room.visible_exits.map { |e| Directions::ABBREV.key(e.direction) || e.direction }.join(' ')}]" : ""
        else ""
        end
      end

      def prompt_ids(entity)
        return [] unless rpg.resources? && (b = rpg.block(entity))

        ids = Array(rpg.config("prompt_resources", rpg.instance_variable_get(:@vitals_ids))).map(&:to_s)
        ids = b.resource_ids if entity.is_a?(Vehicle) || !entity.is_a?(Character)
        ids.select { |id| b.has_resource?(id) }
      end

      def resources(entity, f)
        prompt_ids(entity).map do |id|
          d = rpg.defs.resource(id)
          v = rpg.send(:round_res, d, rpg.resource_value(entity, id))
          m = rpg.send(:round_res, d, rpg.resource_max(entity, id))
          f.sr? ? "#{d.name} #{v} of #{m}" : "{#{d.color}}#{d.abbrev} #{v}/#{m}{x}"
        end.join(f.sr? ? ", " : " ").then { |s| s.empty? ? "" : "#{s} " }
      end

      # Who fights for a character: themselves, or the mount or vehicle they
      # ride and control.
      def fighter(char)
        c = @engine.combat
        return char if c.engaged?(char)

        vs = @engine.vehicles
        v = vs.enabled? && vs.vehicle_of(char)
        v && c.engaged?(v) ? v : char
      end

      def combat(char)
        c = @engine.combat
        return "" unless c.enabled? && c.engaged?(char = fighter(char))

        n = Array(c.opponents(char)).size
        n > 1 ? "fighting #{n}" : "fighting"
      end

      # How an opponent looks, as the combat system lets this player see
      # them (1.0.0): the same perception as 'combat' (sight, distance,
      # concealment, disguises, a vehicle's sensors): a name and a condition
      # word only at full view, a shape or "a contact" when only glimpsed,
      # "someone" out of sight. Condition is the combat system's own vital
      # resource for that opponent, never a fixed "health".
      def target(char, f)
        c = @engine.combat
        return "" unless c.enabled?

        cb = fighter(char)
        return "" unless c.engaged?(cb)

        t = c.fighter(cb).target || Array(c.opponents(cb)).first or return ""
        rooms = t.room.equal?(cb.room) ? 0 : c.distance_rooms(cb, t)
        level = c.target_view(char, cb, t, rooms)
        return "someone" if level == :none

        name = c.target_label(char, t, level, rooms).to_s
        app = @engine.appearance
        name = app.resolve("x #{name}", char)[2..] if app.respond_to?(:resolve) # (a person reference: the name this player knows them by; mid-line, not capitalised)
        name = ANSI.strip(name)
        return name unless level == :full

        "#{name}: #{f.c(condition_role(c.health_pct(t)), c.condition_word(t))}"
      rescue NoMethodError
        ""
      end

      def condition_role(pct) = pct >= 70 ? :good : (pct >= 45 ? :warn : :bad)

      def move(char)
        vs = @engine.vehicles
        return "" unless vs.enabled? && (v = vs.vehicle_of(char))

        v.is_a?(Vehicle) ? "aboard #{v.name}" : "riding #{v.name}"
      end

      def weapon(char)
        g = @engine.gear
        return "" unless g.enabled?

        w = g.worn_items(char).keys.find { |i| (v = g.view(i)) && v.weapon }
        w ? w.name : ""
      end

      def effects(char)
        c = @engine.combat
        return "" unless c.enabled? && char.respond_to?(:combat_data?) && char.combat_data?

        c.states(char).keys.map { |s| s.tr("_", " ") }.first(4).join(", ")
      end

      def companions(char, f)
        cs = @engine.companions
        return "" unless cs.enabled?

        ridden = @engine.vehicles.enabled? ? @engine.vehicles.vehicle_of(char) : nil
        cs.companions_of(char, %w[active]).reject { |c| c.equal?(ridden) }.first(3).map do |c|
          pct = vital_pct(c)
          pct ? "#{c.name.split.last} #{pct}%" : c.name.split.last
        end.join(", ")
      end

      # A creature's, mount's, vehicle's or mech's condition in percent (1.0.0):
      # the combat system's vital resource for it (combat.vital, or what a
      # pack's extension names for it, such as structure or integrity), else
      # the first resource it shows in prompts; nil when it has none.
      def vital_pct(e)
        c = @engine.combat
        if c.enabled?
          id = c.vital_id(e).to_s
          b = rpg.resources? ? rpg.block(e) : nil
          if b&.has_resource?(id)
            m = rpg.resource_max(e, id).to_f
            return m.positive? ? (100.0 * rpg.resource_value(e, id).to_f / m).round : nil
          end
        end
        id = prompt_ids(e).first or return nil
        m = rpg.resource_max(e, id).to_f
        m.positive? ? (100.0 * rpg.resource_value(e, id).to_f / m).round : nil
      end

      def mount(char, f)
        vs = @engine.vehicles
        return "" unless vs.enabled? && (v = vs.vehicle_of(char))

        res = resources(v, f).strip
        res.empty? ? v.name : "#{v.name.split.last}: #{res}"
      end

      def env(char)
        e = @engine.world.environment
        room = char.room
        return "" unless e && room && e.simulated?(room)

        [e.phase(room), e.weather(room)].compact.map(&:to_s).reject { |s| s.empty? || s == "clear" }.join(", ")
      end
    end
  end
end
