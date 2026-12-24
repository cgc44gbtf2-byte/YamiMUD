# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # (1.0.16) 'alias': a player's own short words for techniques
      # (Combat::Shortcuts). The list of every technique with its shortcuts
      # is 'abilities aliases' (and 'alias all').
      module Shortcuts
        module_function

        def register(r)
          r.register("alias", aliases: %w[aliases], category: "combat",
                              usage: "alias | alias <word> <technique> | alias remove <word> | alias reset <word|all> | alias all",
                              help: "Your own short words for techniques ('alias ss shadow strike', then 'ss bandit'). " \
                                    "Defaults come with the game: 'abilities aliases' lists every technique with its shortcuts.") do |ctx|
            sc = ctx.engine.shortcuts
            ctx.fail!("There are no techniques to give shortcuts to here.") unless sc.enabled?
            me = ctx.actor
            ctx.fail!("Only a character can have shortcuts.") unless me.is_a?(Character)

            case (w = ctx.arg(0)&.downcase)
            when nil, "list" then ctx.reply(own_list(sc, me))
            when "all" then ctx.reply(all_list(sc, me))
            when "remove", "delete", "unset"
              ctx.fail!("Usage: alias remove <word>") unless ctx.arg(1)
              ctx.reply(sc.remove(me, ctx.arg(1)))
            when "reset"
              ctx.fail!("Usage: alias reset <word> | alias reset all") unless ctx.arg(1)
              ctx.reply(sc.reset(me, ctx.arg(1)))
            else
              ctx.fail!("Usage: alias <word> <technique> (as 'alias tf twin fang')") if ctx.argv.size < 2
              ctx.reply(sc.set(me, w, ctx.argv.drop(1).join(" ")))
            end
          ensure
            YamiMUD.best_effort("techniques protocol") { ctx.engine.autotech.send_techniques(ctx.actor) } if ctx.actor.is_a?(Character)
          end
        end

        def own_list(sc, me)
          rows = sc.own_rows(me)
          lines = ["{bwhite}Your shortcuts{x}"]
          if rows.empty?
            lines << "  None of your own yet: 'alias <word> <technique>' makes one."
          else
            w = rows.map { |k, _| k.size }.max
            rows.each { |k, v| lines << "  {bold}#{k.ljust(w)}{x}  #{v}" }
          end
          lines << "Every technique with its shortcuts, defaults too: 'abilities aliases'."
          lines.join("\n")
        end

        def all_list(sc, me)
          rows = sc.all_rows(me)
          return "You know no techniques yet." if rows.empty?

          w = rows.map { |d, _, _| d.name.size }.max
          lines = ["{bwhite}Techniques and their shortcuts{x}"]
          rows.each do |d, words, why|
            state = why.nil? ? "" : " {dim}(#{why == :unknown ? 'not yours' : 'unavailable now'}){x}"
            lines << "  #{d.name.ljust(w)}  #{words.empty? ? '{dim}-{x}' : "{bold}#{words.join(', ')}{x}"}#{state}"
          end
          lines << "Type a shortcut, or a technique's name, then whom: 'tf bandit'. 'alias <word> <technique>' makes your own."
          lines.join("\n")
        end
      end
    end
  end
end
