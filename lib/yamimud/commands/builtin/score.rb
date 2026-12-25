# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # (1.0.19) The character score sheet (Presentation::Score):
      #
      #   score                         your overview: the sections you chose
      #   score full                    every section that applies
      #   score compact | detailed      the overview in that mode, this once
      #   score <section>               one section in full
      #   score customize [...]         choose sections, their order and the mode
      #   score reset                   back to the defaults
      module ScoreSheet
        module_function

        def register(r)
          r.register("score", aliases: %w[sheet], priority: 20, category: "character",
                              usage: "score [full | compact | detailed | <section> | customize [hide|show <section> | move <section> <n> | " \
                                     "compact|standard|detailed] | reset]",
                              help: "Your character at a glance: identity, vitals, statistics, combat, progression, equipment, " \
                                    "companions and what this game adds. 'score full' shows every section; 'score <section>' " \
                                    "one in full; 'score customize' chooses what 'score' shows, in what order and how much.") do |ctx|
            run(ctx)
          end
        end

        def sc(ctx) = ctx.engine.presentation.score
        def fmt(ctx) = ctx.engine.presentation.format_for(ctx.session || ctx.actor)

        def api(ctx) = ctx.respond_to?(:api) ? ctx.api : nil

        def run(ctx)
          me = ctx.actor
          ctx.fail!("Only characters have a score sheet.") unless me.is_a?(Character)
          words = ctx.argv.map(&:to_s)
          s = sc(ctx)
          f = fmt(ctx)
          case words.first&.downcase
          when nil then ctx.reply(s.sheet(me, f, api: api(ctx)))
          when "full", "all" then ctx.reply(s.sheet(me, f, which: :full, api: api(ctx)))
          when "compact", "standard", "detailed" then ctx.reply(s.sheet(me, f, mode: words.first.downcase, api: api(ctx)))
          when "customize", "customise", "config" then customize(ctx, s, me, f, words.drop(1))
          when "reset"
            s.reset(me)
            ctx.reply("Your score sheet is back to its defaults.")
          else
            sec = find!(ctx, s, words.join(" ")) || ctx.fail!("There is no score section called #{words.join(' ')}. 'score customize' lists them.")
            ctx.reply(s.one(me, f, sec, api: api(ctx)))
          end
        end

        def customize(ctx, s, me, f, words)
          verb = words.first&.downcase
          case verb
          when nil then ctx.reply(choices(s, me, f))
          when "hide", "show"
            sec = find!(ctx, s, words.drop(1).join(" "))
            verb == "hide" ? s.hide!(me, sec) : s.show!(me, sec)
            ctx.reply("#{sec.title} is #{verb == 'hide' ? 'hidden' : 'shown'} on your score sheet.")
          when "move"
            n = words.last
            ctx.fail!("Usage: score customize move <section> <place>") unless words.size >= 3 && n.match?(/\A-?\d+\z/)
            sec = find!(ctx, s, words[1..-2].join(" "))
            place = guarded(ctx) { s.move!(me, sec, n.to_i) }
            ctx.reply("#{sec.title} is now #{ordinal(place)} on your score sheet.")
          when "compact", "standard", "detailed"
            s.mode!(me, verb)
            ctx.reply("'score' now shows the #{verb} sheet.")
          when "reset"
            s.reset(me)
            ctx.reply("Your score sheet is back to its defaults.")
          else
            ctx.fail!("Usage: score customize [hide <section> | show <section> | move <section> <place> | compact | standard | detailed]")
          end
        end

        def find!(ctx, s, word)
          guarded(ctx) { s.find(word) } or ctx.fail!("There is no score section called #{word}.")
        end

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def ordinal(n) = "#{n}#{n % 100 / 10 == 1 ? 'th' : { 1 => 'st', 2 => 'nd', 3 => 'rd' }.fetch(n % 10, 'th')}"

        # The sections in your order, shown or hidden, and the mode.
        def choices(s, me, f)
          p = s.prefs(me)
          rows = s.ordered(p).each_with_index.map do |sec, i|
            on = s.shown?(sec, p)
            ["#{i + 1}.", f.command("{send:score #{sec.id}}#{sec.id}{/send}"), sec.title, on ? f.c(:success, "shown") : f.c(:dim, "hidden")]
          end
          f.lines(f.header("Your score sheet", "#{p['mode']} mode"), f.table(rows),
                  "", f.hint("score customize hide|show <section>  ·  move <section> <place>  ·  compact|standard|detailed  ·  score reset"))
        end
      end
    end
  end
end
