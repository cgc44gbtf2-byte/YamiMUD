# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Presentation tab (public/studio/studio.js, viewPresentation;
      # docs/PRESENTATION.md#the-studio).
      #
      # Help files, help categories, colour themes and message templates
      # are records (help_topic, help_category, presentation_theme,
      # message_template), edited, drafted, published and rolled back like
      # every record. This tab lists what is in force and where each comes
      # from (engine, pack or Studio), and previews, live and touching
      # nothing:
      #   text     any text with colour tags, in a theme
      #   theme    a sample screen in a theme (or in unsaved roles)
      #   help     a help page as a player would see it ('help <words>')
      #   entry    an unsaved help_topic record as its page
      #   prompt   a prompt template filled with sample values
      #   message  a message template with sample values
      #   command  the output of a read-only screen: help, commands
      # Each in a chosen width, character set, detail and screen-reader
      # mode, returned as text with tags, as plain text and as HTML.
      module Presentation
        ROUTES = [
          ["GET", "/api/presentation/defs", :presentation_defs],
          ["POST", "/api/presentation/preview", :presentation_preview]
        ].freeze

        PreviewCtx = Struct.new(:engine, :args, :role, :format_override, keyword_init: true) do
          def session = nil
          def actor = nil
          def fail!(message) = raise(ValidationError, message)
        end

        def pres = @engine.presentation

        def presentation_defs(ctx, _p)
          ctx.require!("build")
          p = pres
          help = p.help
          role = ctx.role.to_s
          seen = help.visible(role) # (1.0.0: the index as this role may read it, as in the game)
          {
            "can_edit" => ctx.can?("admin"),
            "record_types" => YamiMUD::Presentation::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
            "categories" => help.categories.select { |id, _| seen.any? { |x| x.category == id } || ctx.can?("admin") },
            "help" => seen.sort_by(&:id).map do |e|
              { "id" => e.id, "title" => e.title.to_s, "category" => e.category, "kind" => e.kind.to_s, "source" => e.source,
                "permission" => e.permission.to_s, "summary" => e.summary.to_s }
            end,
            "roles" => YamiMUD::Presentation::Theme::ROLES,
            # what a theme lays out besides colour, and the sample screens
            "styles" => YamiMUD::Presentation::Theme::STYLE.transform_values { |x| { "values" => x[:values], "default" => x[:default], "help" => x[:help] }.compact },
            "samples" => YamiMUD::Presentation::Sample::SCREENS,
            "themes" => p.themes.transform_values(&:to_h),
            "messages" => p.messages.ids.to_h do |id|
              text, from = p.messages.template(id)
              [id, { "text" => text, "source" => from, "default" => YamiMUD::Presentation::Messages::DEFAULTS[id],
                     "record" => YamiMUD::Presentation::Messages.record_id(id) }]
            end,
            "prompt" => { "presets" => YamiMUD::Presentation::Prompt::PRESETS, "tokens" => YamiMUD::Presentation::Prompt::TOKEN_HELP },
            "prefs" => YamiMUD::Presentation::Prefs::SPEC.to_h do |k, s|
              [k, { "default" => YamiMUD::Presentation::Prefs.default(@engine, k), "values" => s[:values], "help" => s[:help] }]
            end,
            "combat" => combat_presentation_defs # (1.0.12)
          }
        end

        # Combat presentation: the narration templates in force and
        # where each comes from, the merged settings (packs', then the
        # Studio's record), the feed's own words, modes and filters.
        def combat_presentation_defs
          c = @engine.combat
          cfg = c.respond_to?(:presentation_config) && c.enabled? ? c.presentation_config : {}
          { "templates" => pres.narration.templates.map { |t| t.slice("id", "when", "text", "source") },
            "config" => cfg, "terms" => YamiMUD::Combat::Feed::TERMS, "kinds" => YamiMUD::Combat::Feed::KIND_LABELS,
            "ranks" => YamiMUD::Combat::Feed::RANK_LABELS, "modes" => YamiMUD::Presentation::CombatText::MODES,
            "filters" => YamiMUD::Presentation::CombatText::FILTERS.transform_values { |f| { "values" => f[:values], "default" => f[:default], "help" => f[:help] } },
            "tokens" => YamiMUD::Presentation::Narration::TOKENS, "conditions" => YamiMUD::Presentation::Narration::WHEN_KEYS,
            "contacts" => YamiMUD::Presentation::Narration::CONTACTS }
        end

        # {kind, theme | roles, width, charset, screenreader, detail, text | query | record | template | id | vars | command}
        def presentation_preview(ctx, p)
          ctx.require!("build")
          f = preview_format(p)
          role = ctx.role.to_s
          text = case str(p, "kind")
                 when "text" then YamiMUD::Presentation::Messages.check!(str(p, "text", required: false).to_s)
                 when "theme" then YamiMUD::Presentation::Sample.screen(f)
                 when "sample" then YamiMUD::Presentation::Sample.sample_screen(str(p, "screen"), f) # (1.0.0)
                 when "help" then pres.help.page(f, str(p, "query", required: false).to_s, role)
                 when "entry"
                   rec = p["record"].is_a?(Hash) ? p["record"] : raise(BadRequest, "record: a help_topic record")
                   YamiMUD::Presentation.check_record("help_topic", rec)
                   e = pres.help.send(:topic_entry, rec["id"] || "preview", rec.transform_keys(&:to_sym), "preview")
                   pres.help.entry_page(f, e, role)
                 when "prompt"
                   tpl = YamiMUD::Presentation::Prompt.check!(str(p, "template", required: false).to_s)
                   YamiMUD::Presentation::Sample.prompt(@engine, tpl, f)
                 when "message"
                   tpl = p["text"] ? YamiMUD::Presentation::Messages.check!(p["text"].to_s) : pres.messages.text(str(p, "id")).to_s
                   YamiMUD::Presentation::Sample.message(tpl, p["vars"].is_a?(Hash) ? p["vars"] : {}, f)
                 when "command"
                   word, args = str(p, "command").strip.split(/\s+/, 2)
                   c = PreviewCtx.new(engine: @engine, args: args.to_s, role: role, format_override: f)
                   case word.to_s.downcase
                   when "help" then pres.help.page(f, args.to_s, role)
                   when "commands" then Commands::Builtin::Interface.command_list(c)
                   else raise BadRequest, "command previews: help, commands"
                   end
                 else raise BadRequest, "kind: text, theme, sample, help, entry, prompt, message or command"
                 end
          text = text.to_s
          mode = YamiMUD::Presentation::HTML.mode_for(f) # (1.0.0: monochrome previews without colour, as players see them)
          palette = YamiMUD::Presentation::HTML.palette_for(f)
          # a client's colour depth: true colour, 256, 16 or none
          mode = PREVIEW_COLOURS.fetch(p["color"].to_s, mode) if mode != :mono && p["color"]
          { "text" => text, "plain" => ANSI.strip(text), "html" => YamiMUD::Presentation::HTML.from_tags(text, mode: mode, palette: palette),
            "segments" => YamiMUD::Presentation::HTML.segments(text, mode: mode, palette: palette), "width" => f.width }
        end

        PREVIEW_COLOURS = { "truecolor" => :truecolor, "256" => :xterm256, "16" => :ansi, "none" => :mono }.freeze

        def preview_format(p)
          base = pres.theme(str(p, "theme", required: false) || "default")
          theme = p["roles"].is_a?(Hash) ? base.merge(YamiMUD::Presentation::Theme.check!(p["roles"], "theme")) : base
          # a theme's layout, unsaved: header, borders, bars, spacing...
          theme = theme.merge(YamiMUD::Presentation::Theme.check_style!(p["style"], "theme")) if p["style"].is_a?(Hash)
          width = int(p, "width", 80).clamp(40, 250)
          YamiMUD::Presentation::Format.new(
            YamiMUD::Presentation::Style.new(theme: theme, width: width, unicode: str(p, "charset", required: false) != "ascii",
                                             screen_reader: p["screenreader"] == true || p["screenreader"] == "on",
                                             detail: %w[compact standard detailed].include?(p["detail"]) ? p["detail"] : "standard",
                                             page: 0, options: {})
          )
        end
      end
    end
  end
end
