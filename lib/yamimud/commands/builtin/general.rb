# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Information, help, settings and session commands.
      module General
        module_function

        def register(r)
          r.register("look", aliases: %w[l], priority: 100, usage: "look [target | direction | in <container> | outside]",
                             help: "Describe your surroundings, an exit, or something nearby.") do |ctx|
            look(ctx)
          end

          r.register("examine", aliases: %w[exa], priority: 50, usage: "examine <target>",
                                help: "Look closely at something.") do |ctx|
            ctx.require_args!
            target = ctx.find_target(ctx.args) or ctx.fail!("You don't see that here.")
            ctx.reply(Views.entity(target, ctx.actor, detail: :examine))
          end

          r.register("exits", priority: 20, help: "List the exits from this room.") do |ctx|
            ctx.reply(Views.exits(ctx.room, ctx.builder?, ctx.actor))
          end

          r.register("inventory", aliases: %w[i inv], priority: 100, help: "List what you are carrying.") do |ctx|
            ctx.reply(Views.inventory(ctx.actor))
          end

          r.register("who", priority: 10, help: "List players in the game.") do |ctx|
            players = ctx.world.players.sort_by(&:name)
            app = ctx.engine.appearance
            if app.active? && app.policy("who_names") == false && !ctx.builder?
              # (introductions: who is online is no way to learn names)
              next ctx.reply("#{players.size} player#{'s' unless players.size == 1} online.")
            end
            lines = ["{bwhite}Players online:{x}"]
            players.each do |c|
              role = c.session&.account&.role
              badge = role && role != "player" ? " {cyan}[#{role}]{x}" : ""
              ld = c.linkdead? ? " {dim}(link-dead){x}" : ""
              lines << "  #{c.name}#{badge}#{ld}"
            end
            lines << "#{players.size} player#{'s' unless players.size == 1} online."
            ctx.reply(lines.join("\n"))
          end

          r.register("help", aliases: %w[?], priority: 10, usage: "help [command | topic]",
                             help: "Show available commands or help on a command or topic.") do |ctx|
            help(ctx)
          end

          r.register("commands", help: "List the commands available to you.") do |ctx|
            help(ctx, list_only: true)
          end

          r.register("color", aliases: %w[colour], usage: "color [on|off|auto|16|256|truecolor]",
                              help: "Set colour: auto-detected from your client, or forced to 16, 256 or truecolor.") do |ctx|
            s = ctx.session
            want = case ctx.arg(0)&.downcase
                   when "on", "auto" then "auto"
                   when "off" then "off"
                   when "16", "256", "truecolor" then ctx.arg(0).downcase
                   when nil then s.color ? "off" : "auto"
                   else ctx.usage!
                   end
            s.color_setting = want
            ctx.actor.set_setting("color", want)
            if s.color
              ctx.reply("{green}Colour enabled{x} (#{want}, using #{s.color_mode}). " \
                        "{#ff5f00}t{#ffaf00}r{#d7ff00}u{#5fff00}e{#00ffaf}c{#00afff}o{#5f5fff}l{#af5fff}o{#ff5fd7}r{x}")
            else
              ctx.reply("Colour disabled.")
            end
          end

          r.register("client", aliases: %w[protocols], help: "Show what YamiMUD detected about your MUD client.") do |ctx|
            info = ctx.session.protocols&.info or ctx.fail!("No protocol information.")
            opts = info.delete(:options)
            lines = ["{bwhite}Client information:{x}"]
            info.each { |k, v| lines << "  #{k.to_s.ljust(9)} #{v.nil? ? '-' : ANSI.escape(v.to_s)}" }
            lines << "  server   #{opts[:local].join(' ')}"
            lines << "  client   #{opts[:remote].join(' ')}"
            ctx.reply(lines.join("\n"))
          end

          r.register("save", help: "Save your character.") do |ctx|
            ctx.reply("Saving...")
            ctx.engine.save_character(ctx.actor) { |ok| ctx.reply(ok ? "Saved." : "{red}Save FAILED; staff have been notified.{x}") }
          end

          r.register("bootstrap", abbrev: false, hidden: true, usage: "bootstrap <token>",
                                  help: "Claim the owner role with the one-time token shown in the server log.") do |ctx|
            tries = (ctx.session.instance_variable_get(:@bootstrap_tries) || 0) + 1
            ctx.session.instance_variable_set(:@bootstrap_tries, tries)
            ctx.fail!("Too many attempts.") if tries > 3
            unless ctx.engine.claim_bootstrap(ctx.session, ctx.args)
              Log.audit("BOOTSTRAP failed attempt by #{ctx.account&.name} from #{ctx.session.host}")
              ctx.fail!("Invalid or expired token.")
            end
            ctx.reply("{bgreen}You are now the server owner.{x}")
          end

          r.register("password", help: "Change your account password.") do |ctx|
            ctx.session.push_handler(Session::Handlers::PasswordChange.new)
          end

          r.register("quit", abbrev: false, help: "Save and leave the game.") do |ctx|
            ctx.engine.quit(ctx.session)
          end

          r.register("uptime", help: "Show how long the server has been running.") do |ctx|
            ctx.reply("YamiMUD #{VERSION} has been up for #{Views.duration(Time.now - ctx.engine.started_at)}.")
          end
        end

        def look(ctx)
          a = ctx.args
          return ctx.reply(Views.room(ctx.room, ctx.actor, builder: ctx.builder?)) if a.empty?

          a = a.sub(/\Aat\s+/i, "")
          if (m = a.match(/\A(?:in|inside)\s+(.+)\z/i))
            target = ctx.find_target(m[1]) or ctx.fail!("You don't see that here.")
            ctx.fail!("That is not a container.") unless target.is_a?(Item) && target.container?
            return ctx.reply(Views.entity(target, ctx.actor))
          end
          target = ctx.find_target(a)
          return ctx.reply(Views.entity(target, ctx.actor)) if target

          # From inside a vehicle (a ship's bridge, a carrier's bay): the
          # room it is in.
          if a.match?(/\A(?:out|outside)\z/i) && (vs = ctx.engine.vehicles)&.enabled? && vs.vehicle_of_room(ctx.room)
            return ctx.reply(vs.outside_view(ctx.actor))
          end

          ex = ctx.room&.get_exit(Directions.normalize(a))
          ctx.fail!("You don't see that here.") unless ex && (ctx.builder? || ctx.world.exit_visible?(ctx.room, ex, ctx.actor))
          text = ex.description.empty? ? "You see nothing special that way." : ex.description
          text += "\nThe #{ex.name} is #{ex.closed? ? 'closed' : 'open'}." if ex.door?
          ctx.reply(text)
        end

        CATEGORY_TITLES = {
          "general" => "General", "character" => "Your character", "movement" => "Movement", "objects" => "Objects",
          "communication" => "Communication", "information" => "The world", "gameplay" => "Shops, factions and quests",
          "equipment" => "Equipment and crafting", "combat" => "Combat", "vehicles" => "Mounts and vehicles",
          "building" => "Building", "admin" => "Administration"
        }.freeze

        # help                 commands by category, then help topics
        # help <topic>         a topic (and the command of that name, if any)
        # help <command>       usage, help and aliases
        # help <word>          otherwise: topics and commands that mention it
        def help(ctx, list_only: false)
          word = ctx.args.downcase.strip
          return help_index(ctx, list_only) if word.empty? || list_only
          return help_topics(ctx) if word == "topics"

          cmd = ctx.engine.commands.lookup(word, ctx.role)
          topic = ctx.engine.content.get(:help_topic, word.tr(" ", "_"))
          parts = []
          parts << "{bwhite}#{word.upcase}{x}\n#{topic[:text].to_s.rstrip}" if topic
          if cmd
            aliases = cmd.aliases.empty? ? "" : "\nAliases: #{cmd.aliases.join(', ')}"
            parts << "{bwhite}#{cmd.usage}{x}\n#{cmd.help}#{aliases}"
          end
          return ctx.reply(parts.join("\n\n")) unless parts.empty?

          hits = help_search(ctx, word)
          ctx.fail!("No help found for '#{word}'. Type 'help' for commands, 'help topics' for topics.") if hits.empty?
          ctx.reply("No help on '#{word}' itself. Related: #{hits.first(15).join(', ')}.")
        end

        def help_index(ctx, list_only)
          lines = []
          ctx.engine.commands.available_to(ctx.role).group_by(&:category)
             .sort_by { |cat, _| [CATEGORY_TITLES.keys.index(cat) || 99, cat] }.each do |cat, cmds|
            lines << "{bwhite}#{CATEGORY_TITLES[cat] || cat.tr('_', ' ').capitalize}:{x}"
            cmds.map(&:name).sort.each_slice(6) { |slice| lines << "  #{slice.map { |n| n.ljust(12) }.join.rstrip}" }
          end
          unless list_only
            topics = ctx.engine.content.ids(:help_topic).map(&:to_s).sort
            lines << "{bwhite}Topics:{x} #{topics.join(', ')}" unless topics.empty?
          end
          lines << "Type 'help <command>' or 'help <topic>'#{list_only ? '' : ", 'help topics' for summaries"}."
          ctx.reply(lines.join("\n"))
        end

        def help_topics(ctx)
          content = ctx.engine.content
          ids = content.ids(:help_topic).map(&:to_s).sort
          return ctx.reply("There are no help topics.") if ids.empty?

          lines = ["{bwhite}Help topics:{x}"]
          ids.each do |id|
            d = content.get(:help_topic, id)
            first = d[:summary] || d[:text].to_s.strip.split(/(?<=[.!?])\s/, 2).first.to_s.tr("\n", " ").squeeze(" ")
            lines << format("  %-14s %s", id, first.length > 64 ? "#{first[0, 61]}..." : first)
          end
          ctx.reply(lines.join("\n"))
        end

        def help_search(ctx, word)
          content = ctx.engine.content
          topics = content.ids(:help_topic).map(&:to_s).select do |id|
            id.include?(word) || content.get(:help_topic, id)[:text].to_s.downcase.include?(word)
          end
          cmds = ctx.engine.commands.available_to(ctx.role).select do |c|
            c.name.include?(word) || c.aliases.any? { |a| a.include?(word) } || c.help.downcase.include?(word)
          end
          topics.map { |t| "#{t} (topic)" } + cmds.map(&:name).sort
        end
      end
    end
  end
end
