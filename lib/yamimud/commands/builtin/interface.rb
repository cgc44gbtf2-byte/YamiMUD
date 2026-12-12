# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Help, preferences, prompts, themes and paging (1.0.0): how the game
      # is shown to a player, through engine.presentation.
      module Interface
        module_function

        def register(r)
          r.register("help", aliases: %w[?], priority: 10, category: "general",
                             usage: "help [topic | command | category | search <words> | topics]",
                             help: "The help index, a topic, a command, a category, or a search of all help.") do |ctx|
            show(ctx, ctx.engine.presentation.help.page(fmt(ctx), ctx.args, ctx.role))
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
                              help: "List the colour themes, or use one.") do |ctx|
            theme(ctx)
          end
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

        def theme(ctx)
          engine = ctx.engine
          name = ctx.args.strip.downcase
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
