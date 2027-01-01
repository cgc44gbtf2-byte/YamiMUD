# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Help, preferences, prompts, themes and paging (1.0.0): how the game
      # is shown to a player, through engine.presentation.
      module Interface
        module_function

        def register(r)
          r.register("policies", owner: :about, aliases: %w[rules tos], abbrev: false, category: "general", usage: "policies [number | words of a title | all]",
                                 help: "Read the policies and terms of service of this game.") do |ctx|
            show(ctx, ctx.engine.presentation.policies.text(fmt(ctx), ctx.args, word: ctx.verb.to_s.empty? ? "policies" : ctx.verb.downcase))
          end

          r.register("help", aliases: %w[?], priority: 10, category: "general",
                             usage: "help [topic | command | category | search <words> | topics]",
                             help: "The help index, a topic, a command, a category, or a search of all help.") do |ctx|
            show(ctx, ctx.engine.presentation.help.page(fmt(ctx), ctx.args, ctx.role, (ctx.actor if ctx.actor.is_a?(Character))))
          end

          r.register("commands", category: "general", usage: "commands [category]",
                                 help: "List the commands available to you, by category.") do |ctx|
            show(ctx, command_list(ctx))
          end

          r.register("more", category: "general", usage: "more [stop]", help: "The next page of long output.") do |ctx|
            p = ctx.engine.presentation
            if ctx.args.strip.casecmp?("stop")
              p.stop_paging(ctx.actor)
              next ctx.reply(fmt(ctx).success("Paging stopped."))
            end
            text = p.more(ctx.actor) or ctx.fail!("There is nothing more to show.")
            ctx.reply(text)
          end

          r.register("prefs", aliases: %w[preferences], category: "general",
                              usage: "prefs [<preference> [<value> | default]]",
                              help: "Show or change how the game is shown to you: theme, width, detail, prompt, " \
                                    "combat messages, symbols, paging, screen reader, arriving in rooms.") do |ctx|
            prefs(ctx)
          end

          r.register("prompt", category: "general", usage: "prompt [off | classic | minimal | standard | detailed | custom <template> | preview <template> | tokens]",
                               help: "Choose your prompt: a preset, or your own template of tokens.") do |ctx|
            prompt(ctx)
          end

          r.register("theme", aliases: %w[themes], category: "general", usage: "theme [<name>]",
                              help: "List the color themes, or use one.") do |ctx|
            theme(ctx)
          end

          # Every display choice in one place (the same preferences
          # 'prefs', 'theme', 'prompt' and 'color' set).
          r.register("display", category: "general",
                                usage: "display [themes | theme <name> | mode <compact|standard|detailed> | color [auto|off|16|256|truecolor] | " \
                                       "unicode [on|off|auto] | width <n|auto> | hud [off|compact|full] | map [on|off] | bars <style> | " \
                                       "slots <filled|all> | notices <style> | room <classic|sections> | combat <mode> | prompt <preset> | reset]",
                                help: "See and change how the game looks to you: theme, colours, detail, symbols, width, HUD, map and more.") do |ctx|
            display(ctx)
          end

          r.register("hud", category: "general", usage: "hud",
                            help: "Your status at a glance: where you are, resources, combat, states, mount, companions, party, " \
                                  "equipment ranks, sets and load. 'display hud compact' keeps a line above your prompt.") do |ctx|
            ctx.reply(ctx.engine.presentation.hud.block(ctx.actor, fmt(ctx)))
          end
        end

        # -- display (1.0.0) ------------------------------------------------------------------------------

        DISPLAY_PREFS = { "mode" => "detail", "density" => "detail", "width" => "width", "hud" => "hud", "map" => "map", "bars" => "bars",
                          "slots" => "slots", "notices" => "notices", "room" => "room", "combat" => "combat", "prompt" => "prompt",
                          "theme" => "theme", "screenreader" => "screenreader", "page" => "page", "gap" => "gap" }.freeze

        def display(ctx)
          engine = ctx.engine
          word, value = ctx.args.strip.split(/\s+/, 2)
          word = word.to_s.downcase
          case word
          when "" then ctx.reply(display_page(ctx))
          when "themes" then theme_list(ctx)
          when "reset"
            ctx.actor.set_setting(Presentation::Prefs::KEY, {})
            ctx.session.color_setting = "auto" if ctx.session.respond_to?(:color_setting=)
            ctx.actor.set_setting("color", "auto")
            ctx.reply(fmt(ctx).success("Display reset to the game's defaults."))
          when "color", "colour", "colors", "colours"
            display_color(ctx, value)
          when "unicode", "charset"
            v = { "on" => "unicode", "off" => "ascii", "unicode" => "unicode", "ascii" => "ascii", "auto" => "auto" }[value.to_s.downcase]
            ctx.fail!("Usage: display unicode on|off|auto") unless v
            set_pref(ctx, "charset", v)
          else
            name = DISPLAY_PREFS[word] or ctx.fail!("Nothing called '#{word}' to display. Type 'display' for the choices.")
            if value.to_s.strip.empty?
              f = fmt(ctx)
              spec = Presentation::Prefs::SPEC[name]
              choices = spec[:values] ? spec[:values].join(", ") : (name == "theme" ? engine.presentation.theme_names.join(", ") : spec[:help])
              return ctx.reply(f.kv([[word, Presentation::Prefs.get(engine, ctx.actor, name)], ["Choices", choices]], indent: 0))
            end
            value = Presentation::Prefs.default(engine, name) if value.casecmp?("default")
            set_pref(ctx, name, value.strip)
          end
        end

        def set_pref(ctx, name, value)
          Presentation::Prefs.set(ctx.engine, ctx.actor, name, value)
          shown = Presentation::Prefs.get(ctx.engine, ctx.actor, name)
          ctx.reply(fmt(ctx).success(ctx.engine.presentation.message("prefs.set", { name: name, value: shown })))
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def display_color(ctx, value)
          v = value.to_s.downcase
          v = "auto" if %w[on yes].include?(v)
          return ctx.reply(fmt(ctx).kv([["color", ctx.actor.setting("color") || "auto"], ["Choices", "auto, off, 16, 256, truecolor"]], indent: 0)) if v.empty?

          ctx.fail!("Usage: display color auto|off|16|256|truecolor") unless %w[auto off 16 256 truecolor].include?(v)
          live = ctx.session.respond_to?(:color_setting=)
          ctx.session.color_setting = v if live
          ctx.actor.set_setting("color", v)
          ctx.reply(fmt(ctx).success("Colour: #{v}#{live ? " (your client gets #{ctx.session.color_mode})" : ''}."))
        end

        def theme_list(ctx) = theme_table(ctx)

        # Every display choice, what it is now, and a sample in the result.
        def display_page(ctx)
          f = fmt(ctx)
          engine = ctx.engine
          get = ->(k) { Presentation::Prefs.get(engine, ctx.actor, k) }
          st = f.style
          color = ctx.actor.respond_to?(:setting) ? (ctx.actor.setting("color") || "auto") : "auto"
          depth = ctx.session.respond_to?(:color_mode) ? ctx.session.color_mode.to_s.sub("xterm256", "256").sub("ansi", "16").sub("mono", "none, bold and underline only (theme)") : "client"
          rows = [
            ["theme", get.("theme"), "colours and layout"],
            ["color", "#{color} (#{depth})", "auto, off, 16, 256, truecolor"],
            ["mode", st.detail, "compact, standard, detailed"],
            ["unicode", st.unicode ? "on" : "off", "lines, bars and symbols (#{get.('charset')})"],
            ["width", "#{st.width}#{get.('width') == 'auto' ? ' (auto)' : ''}", "auto, or 40-250 columns"],
            ["prompt", get.("prompt"), "off, classic, minimal, standard, detailed, custom"],
            ["combat", get.("combat"), "compact, standard, cinematic, detailed (combat settings)"],
            ["hud", get.("hud"), "off, compact, full"],
            ["map", get.("map"), "a small map with the room"],
            ["room", get.("room"), "classic, sections"],
            ["gap", get.("gap"), "a blank line before the prompt"],
            ["bars", st.look("bars"), "blocks, shades, dots, ascii, brackets"],
            ["slots", get.("slots"), "equipment: filled or all slots"],
            ["notices", st.look("notices"), "symbols, words, brackets"],
            ["screenreader", st.screen_reader ? "on" : "off", "words instead of frames and bars"]
          ].map { |k, v, about| [f.command(k), f.c(:value, v), f.c(:dim, about)] }
          sample = f.fit(f.lines(f.bar(42, 60, label: "Sample"), "  #{f.success('done')}   #{f.warning('careful')}   #{f.error('failed')}"))
          f.lines(f.header("Display", "#{st.width} columns#{st.unicode ? ', Unicode' : ', ASCII'}"), f.table(rows, headers: %w[Setting Now Choices]),
                  "", f.subheader("Sample"), sample, "",
                  f.suggest(["display theme modern_dark", "display mode compact", "display hud compact", "display themes"]),
                  f.hint("'display <setting> <value>' to change one; 'display reset' for the game's defaults."))
        end

        def fmt(ctx)
          (ctx.respond_to?(:format_override) && ctx.format_override) || ctx.engine.presentation.format_for(ctx.session || ctx.actor)
        end

        def show(ctx, text)
          ctx.reply(ctx.session ? ctx.engine.presentation.paged(ctx.session, text) : text)
        end

        # -- commands ---------------------------------------------------------------------------------

        def command_list(ctx)
          f = fmt(ctx)
          help = ctx.engine.presentation.help
          want = ctx.args.strip.downcase
          cat_filter = want.empty? ? nil : help.category_for(want)
          ctx.fail!("No category '#{want}'. Type 'help' for the categories.") if !want.empty? && cat_filter.nil?

          groups = ctx.engine.commands.available_to(ctx.role).group_by { |c| help.category_of_command(c) }
          parts = [f.header("Commands", "#{groups.values.sum(&:size)} available")]
          help.categories.each do |id, c|
            next if cat_filter && id != cat_filter
            next unless (cmds = groups[id])

            names = cmds.map(&:name).sort
            parts += ["", f.subheader(c["title"])]
            parts << if f.style.screen_reader
                       names.join(", ")
                     else
                       w = names.map(&:length).max + 2
                       per = [(f.width - 2) / w, 1].max
                       names.each_slice(per).map { |s| "  #{s.map { |n| f.command(n) + (' ' * (w - n.length)) }.join.rstrip}" }.join("\n")
                     end
          end
          parts += ["", f.hint("'help <command>' for how to use one.")]
          f.lines(*parts)
        end

        # -- preferences ------------------------------------------------------------------------------

        def prefs(ctx)
          engine = ctx.engine
          name, value = ctx.args.strip.split(/\s+/, 2)
          return ctx.reply(prefs_page(ctx)) if name.nil?

          name = name.downcase
          ctx.fail!("No preference '#{name}'. Type 'prefs' for the list.") unless Presentation::Prefs::SPEC.key?(name)
          if value.nil?
            f = fmt(ctx)
            spec = Presentation::Prefs::SPEC[name]
            choices = spec[:values] ? spec[:values].join(", ") : (name == "theme" ? engine.presentation.theme_names.join(", ") : spec[:help])
            return ctx.reply(f.lines(f.kv([[name, Presentation::Prefs.get(engine, ctx.actor, name)], ["Choices", choices]], indent: 0)))
          end

          value = Presentation::Prefs.default(engine, name) if value.casecmp?("default")
          begin
            Presentation::Prefs.set(engine, ctx.actor, name, value)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end
          ctx.reply(fmt(ctx).success(engine.presentation.message("prefs.set", { name: name, value: Presentation::Prefs.get(engine, ctx.actor, name) })))
        end

        def prefs_page(ctx)
          f = fmt(ctx)
          engine = ctx.engine
          rows = Presentation::Prefs::SPEC.filter_map do |k, spec|
            next if k == "prompt_custom"

            v = Presentation::Prefs.get(engine, ctx.actor, k)
            shown = v == Presentation::Prefs.default(engine, k) ? f.c(:value, v) : f.c(:emphasis, v)
            [f.command(k), shown, f.c(:dim, spec[:help])]
          end
          st = f.style
          now = "#{st.width} columns, #{st.unicode ? 'Unicode' : 'ASCII'}#{st.screen_reader ? ', screen reader' : ''}"
          f.lines(f.header("Preferences", now), f.table(rows, headers: %w[Preference Setting About]),
                  "", f.hint("'prefs <name> <value>' to change one, 'prefs <name> default' to reset it."))
        end

        # -- prompt -------------------------------------------------------------------------------------

        def prompt(ctx)
          engine = ctx.engine
          f = fmt(ctx)
          word, rest = ctx.args.strip.split(/\s+/, 2)
          word = word.to_s.downcase
          case word
          when ""
            cur = Presentation::Prefs.get(engine, ctx.actor, "prompt")
            rows = [["Preset", cur]]
            rows << ["Template", ANSI.escape(Presentation::Prefs.get(engine, ctx.actor, 'prompt_custom'))] if cur == "custom"
            rows << ["Preview", preview(ctx)]
            ctx.reply(f.lines(f.header("Prompt"), f.kv(rows, indent: 0), "",
                              f.hint("'prompt <preset>' (#{Presentation::Prefs::SPEC['prompt'][:values].join(', ')}), " \
                                     "'prompt custom <template>', 'prompt tokens'.")))
          when "tokens"
            rows = Presentation::Prompt::TOKEN_HELP.map { |k, v| [f.command("%{#{k}}"), v] }
            ctx.reply(f.lines(f.header("Prompt tokens"), f.table(rows),
                              "", f.wrap("Sections show only when their token has something to say: " \
                                         "#{f.command('%{?combat}[%{combat}]%{/}')}. Colours: #{f.command('{@good}')}, " \
                                         "#{f.command('{@warn}')}... or any colour tag. Resources by id: #{f.command('%{res:health}')}.")))
          when "preview"
            ctx.fail!("Usage: prompt preview <template>") if rest.to_s.strip.empty?
            begin
              Presentation::Prompt.check!(rest.to_s)
            rescue ValidationError => e
              ctx.fail!(e.message)
            end
            ctx.reply("#{f.c(:label, 'Preview:')} #{ctx.session ? Presentation::Prompt.new(engine.presentation).preview(ctx.session, rest.to_s) : '(no session)'}")
          when "custom"
            begin
              Presentation::Prefs.set(engine, ctx.actor, "prompt_custom", rest.to_s) if rest
              Presentation::Prefs.set(engine, ctx.actor, "prompt", "custom")
            rescue ValidationError => e
              ctx.fail!(e.message)
            end
            ctx.reply(f.lines(f.success("Your prompt is now your own."), "#{f.c(:label, 'Preview:')} #{preview(ctx)}"))
          else
            begin
              Presentation::Prefs.set(engine, ctx.actor, "prompt", word)
            rescue ValidationError => e
              ctx.fail!(e.message)
            end
            ctx.reply(f.lines(f.success("Prompt: #{word}."), "#{f.c(:label, 'Preview:')} #{preview(ctx)}"))
          end
        end

        def preview(ctx)
          return "(no session)" unless ctx.session

          ctx.engine.presentation.prompt(ctx.session)
        end

        # -- themes ---------------------------------------------------------------------------------------

        def theme(ctx) = theme_named(ctx, ctx.args.strip.downcase)

        def theme_table(ctx) = theme_named(ctx, "")

        def theme_named(ctx, name)
          engine = ctx.engine
          if name.empty?
            f = fmt(ctx)
            cur = Presentation::Prefs.get(engine, ctx.actor, "theme")
            rows = engine.presentation.theme_names.map do |n|
              t = engine.presentation.theme(n)
              sample = %w[heading good warn bad you_hit hit_you].map { |r| "#{t[r]}#{r.tr('_', ' ')}{x}" }.join(" ")
              [n == cur ? f.c(:emphasis, "#{n} *") : f.command(n), sample]
            end
            return ctx.reply(f.lines(f.header("Themes", "yours: #{cur}"), f.table(rows), "", f.hint("'theme <name>' to use one.")))
          end
          ctx.fail!("No theme '#{name}'. Type 'theme' for the list.") unless engine.presentation.themes.key?(name)
          Presentation::Prefs.set(engine, ctx.actor, "theme", name)
          ctx.reply(fmt(ctx).success("Theme: #{name}."))
        end
      end
    end
  end
end
