# frozen_string_literal: true

module YamiMUD
  module Presentation
    # Records builders edit in the Studio (Presentation section).
    RECORD_TYPES = {
      "help_topic" => { "title" => :string, "aliases" => :list, "category" => :id, "summary" => :string, "text" => :text,
                        "syntax" => :list, "arguments" => :hash, "requirements" => :text, "examples" => :list,
                        "related" => :list, "keywords" => :list, "permission" => :id, "notes" => :text },
      "help_category" => { "title" => :string, "order" => :int, "description" => :text, "notes" => :text },
      "presentation_theme" => { "base" => :id, "roles" => :hash, "style" => :hash, "palette" => :hash, "description" => :text, "notes" => :text },
      "message_template" => { "text" => :text, "notes" => :text },
      # combat presentation: narration templates, and labels,
      # terms, display defaults, boss announcements and effect descriptions
      "combat_narration" => { "when" => :hash, "text" => :list, "notes" => :text },
      "combat_presentation" => { "labels" => :hash, "terms" => :hash, "defaults" => :hash, "bosses" => :hash, "effects" => :hash,
                                 "notes" => :text }
    }.freeze

    module_function

    def check_record(type, rec)
      case type
      when "presentation_theme"
        Theme.check!(rec["roles"] || {}, "theme")
        Theme.check_style!(rec["style"], "theme")
        ANSI.check_palette!(rec["palette"], "theme") if rec["palette"]
      when "message_template" then Messages.check!(rec["text"].to_s)
      when "combat_narration" then Narration.check!(rec, "combat_narration")
      when "combat_presentation" then CombatText.check_config!(rec.reject { |k, _| k.to_s == "notes" }, "combat_presentation")
      when "help_topic"
        raise ValidationError, "help: a text or a summary" if rec["text"].to_s.strip.empty? && rec["summary"].to_s.strip.empty?
        if rec["permission"] && !Permissions::CAPABILITIES.values.flatten.include?(rec["permission"].to_s)
          raise ValidationError, "help: permission must be a capability (play, build, admin, owner)"
        end
      end
      rec
    end

    # The engine's presentation (engine.presentation, 1.0.0): formatters
    # for viewers, themes, message templates, the help index and prompts.
    class System
      attr_reader :engine

      def initialize(engine)
        @engine = engine
      end

      def config(key) = @engine.config["presentation.#{key}"]
      # The world's records (the gameplay system's index; without one, our
      # own, rebuilt when records change).
      def records = (@engine.gameplay&.index || (@own_index ||= Gameplay::RecordIndex.new(@engine.world)))

      def records_changed!
        @own_index = nil
        @themes = nil
      end

      # A character's theme (their preference, else the server's).
      def theme_of(char) = theme(Prefs.get(@engine, char, "theme"))

      # -- themes ------------------------------------------------------------------------------------

      # Name => roles: built in, then packs', then the Studio's records (each
      # on top of its base).
      # (Kept until records or packs change: records_changed!.)
      def themes
        sig = records.object_id
        return @themes[1] if @themes && @themes[0] == sig

        out = Theme::BUILTIN.dup
        add = lambda do |id, base, roles, style, palette|
          parent = out[base.to_s] || Theme::CLASSIC
          out[id.to_s.downcase] = parent.merge(Theme.check!(roles || {}, "theme #{id}"))
                                        .merge(style.is_a?(Hash) && style.keys.all? { |k| k.to_s.start_with?("style.") } ? style : Theme.check_style!(style, "theme #{id}"))
                                        .merge(palette ? { "palette" => (parent["palette"] || {}).merge(ANSI.check_palette!(palette, "theme #{id}")).freeze } : {}).freeze
        rescue ValidationError => e
          Log.warn("presentation: #{e.message}")
        end
        @engine.content.all(:presentation_theme).each { |d| add.(d.id, d[:base] || "default", d[:roles], d[:style], d[:palette]) }
        records.all("presentation_theme").each { |r| add.(r.id, r["base"] || "default", r["roles"], r["style"], r["palette"]) }
        # The game's own default (presentation_theme default: true;
        # the last pack's), else the engine's colours while the game goes by
        # its name. Set last: a theme's base "default" is the engine's.
        own = @engine.content.all(:presentation_theme).reverse.find { |d| d[:default] }&.id
        own ||= "yamimud" if WebUI::StateView.new(@engine).logo
        out["default"] = out[own.to_s.downcase] || out["default"] if own
        @themes = [sig, out.freeze]
        out
      end

      def theme_names = themes.keys.sort
      def theme(name) = themes[name.to_s] || themes[config("theme").to_s] || Theme::CLASSIC

      # -- viewers ------------------------------------------------------------------------------------

      # The viewer's style: a session, a character, or nil (the defaults).
      def style_for(viewer)
        session = viewer.respond_to?(:connection) ? viewer : (viewer.respond_to?(:session) ? viewer.session : nil)
        char = session.respond_to?(:character) ? session.character : (viewer.is_a?(Character) ? viewer : nil)
        char ||= viewer if viewer.respond_to?(:setting)
        pref = ->(k) { Prefs.get(@engine, char, k) }
        proto = session.respond_to?(:protocols) ? session.protocols : nil
        width = pref.("width")
        fallback = (config("fallback_width") || 80).to_i.clamp(40, 250)
        width = width == "auto" ? (proto&.width.to_i >= 40 ? proto.width.to_i.clamp(40, 250) : fallback) : width.to_i
        unicode = case pref.("charset")
                  when "unicode" then true
                  when "ascii" then false
                  else proto.nil? || !proto.respond_to?(:utf8?) || proto.utf8?
                  end
        sr = case pref.("screenreader")
             when "on" then true
             when "off" then false
             else proto.respond_to?(:screen_reader?) && proto.screen_reader?
             end
        th = theme(pref.("theme"))
        Style.new(theme: th, width: width, unicode: unicode, screen_reader: sr, detail: default_by_theme(char, "detail", th, "density"),
                  page: pref.("page").to_i, options: DISPLAY_OPTIONS.to_h { |k| [k, pref.(k)] })
      end

      # Whether the viewer's width is known (their client reported
      # its window, or they chose a number), not the server's fallback: only
      # then is prose wrapped that a client could wrap better itself.
      def width_known?(viewer)
        session = viewer.respond_to?(:connection) ? viewer : (viewer.respond_to?(:session) ? viewer.session : nil)
        char = viewer.respond_to?(:connection) ? (viewer.character if viewer.respond_to?(:character)) : viewer
        return true unless Prefs.get(@engine, char, "width") == "auto"
        # (the web client wraps its own lines, whatever size it has by then)
        return false if session.respond_to?(:web_ui) && session.web_ui

        proto = session.respond_to?(:protocols) ? session.protocols : nil
        proto.respond_to?(:width) && proto.width.to_i >= 40
      end

      DISPLAY_OPTIONS = %w[bars notices slots room hud map].freeze

      # A preference the theme suggests (its density, its prompt) for players
      # who haven't chosen: theirs, else the theme's when it differs from the
      # engine's default, else the server's.
      def default_by_theme(char, pref, theme, style_key)
        return Prefs.get(@engine, char, pref) if Prefs.explicit?(char, pref)

        t = theme["style.#{style_key}"]
        t && t != Theme::STYLE.dig(style_key, :default) ? t : Prefs.get(@engine, char, pref)
      end

      def format_for(viewer) = Format.new(style_for(viewer))

      # -- messages ------------------------------------------------------------------------------------

      def messages = (@messages ||= Messages.new(self))
      # combat narration (Presentation::Narration)
      def narration = (@narration ||= Narration.new(self))
      def message(id, vars = {}) = messages.render(id, vars)

      # -- help and prompts ------------------------------------------------------------------------------

      def help = (@help ||= Help.new(self))
      # the game's policies and terms of service
      def policies = (@policies ||= Policies.new(@engine))
      # the character score sheet
      def score = (@score ||= Score.new(@engine))
      def prompt(session) = Prompt.new(self).render(session)
      def hud = (@hud ||= Hud.new(self))

      # Long output in pages (the viewer's page length): the first page now,
      # the rest with 'more'. Returns the first page.
      def paged(session, text)
        f = format_for(session)
        pages = f.pages(text)
        return text if pages.size <= 1 || !session.respond_to?(:character) || session.character.nil?

        session.character.instance_variable_set(:@pager, { "pages" => pages[1..], "total" => pages.size })
        "#{pages.first}\n#{f.hint("-- page 1 of #{pages.size}: 'more' for the next, 'more stop' to stop --")}"
      end

      def more(char)
        p = char.instance_variable_get(:@pager) or return nil
        page = p["pages"].shift
        char.instance_variable_set(:@pager, nil) if p["pages"].empty?
        n = p["total"] - p["pages"].size
        left = p["pages"].empty? ? "" : "\n-- page #{n} of #{p['total']}: 'more' for the next --"
        "#{page}#{left}"
      end

      def stop_paging(char) = char.instance_variable_set(:@pager, nil)
    end
  end
end
