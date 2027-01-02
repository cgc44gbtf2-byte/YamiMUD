# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Local speech, emotes, private tells and channel management.
      module Communication
        module_function

        def register(r)
          r.register("say", priority: 60, category: "communication", usage: "say <message>  (or ' <message>)",
                            help: "Speak to everyone in the room.") do |ctx|
            ctx.require_args!
            hear(ctx, "say") do
              ctx.reply("{yellow}You say, '#{ctx.args}'{x}")
              ctx.room.broadcast("{yellow}#{ctx.actor.pn} says, '#{ctx.args}'{x}", except: ctx.actor)
            end
            ctx.room.characters.each do |c|
              line = c.equal?(ctx.actor) ? "You say, '#{ctx.args}'" : "#{ctx.actor.pn} says, '#{ctx.args}'"
              ctx.engine.gmcp_channel_text(c, "say", ctx.actor.pn, line)
            end
            ctx.engine.events.publish(:said, actor: ctx.actor, room: ctx.room, message: ctx.args)
          end

          r.register("emote", aliases: %w[me], category: "communication", usage: "emote <action>  (or : <action>)",
                              help: "Show what your character does, for example ': waves.'") do |ctx|
            ctx.require_args!
            text = "#{ctx.actor.pn} #{ctx.args}"
            hear(ctx, "emote") do
              ctx.reply(text)
              ctx.room.broadcast(text, except: ctx.actor)
            end
            # (a channel of the web client's: other clients have no "emote")
            ctx.room.characters.each { |c| ctx.engine.gmcp_channel_text(c, "emote", ctx.actor.pn, text) if c.web_client? }
            ctx.engine.events.publish(:emoted, actor: ctx.actor, room: ctx.room, message: ctx.args)
          end

          r.register("tell", priority: 20, category: "communication", usage: "tell <player> <message>",
                             help: "Send a private message to a player anywhere in the game.") do |ctx|
            ctx.require_args!(2)
            tell(ctx, ctx.arg(0), ctx.rest(1))
          end

          r.register("reply", category: "communication", usage: "reply <message>",
                              help: "Reply to the last player who sent you a tell.") do |ctx|
            ctx.require_args!
            ctx.fail!("Nobody has sent you a tell yet.") unless ctx.actor.reply_to
            tell(ctx, ctx.actor.reply_to, ctx.args)
          end

          r.register("channels", category: "communication", usage: "channels [<name> on|off]",
                                 help: "List channels or mute/unmute one.") do |ctx|
            chans = ctx.engine.channels
            if ctx.argv.empty?
              lines = chans.all.select { |c| ctx.can?(c.capability) }.map do |c|
                "  #{c.name.ljust(12)} #{chans.muted?(ctx.actor, c) ? '{red}muted{x}' : '{green}on{x}'}  #{c.description}"
              end
              next ctx.reply((["{bwhite}Channels:{x}"] + lines).join("\n"))
            end
            ch = chans[ctx.arg(0)]
            ctx.fail!("No such channel.") unless ch && ctx.can?(ch.capability)
            muted = Array(ctx.actor.setting("muted_channels", [])) - [ch.name]
            case ctx.arg(1)&.downcase
            when "off" then muted << ch.name
            when "on" then nil
            else ctx.usage!
            end
            ctx.actor.set_setting("muted_channels", muted)
            ctx.reply("Channel #{ch.name} is now #{muted.include?(ch.name) ? 'muted' : 'on'}.")
          end
        end

        # Everyone here is told what the block says as a line of `channel`
        # (Session#tagged; only web clients notice).
        def hear(ctx, channel, &)
          tag = { "c" => "chat", "ch" => channel }
          ctx.room.characters.select(&:line_labels?).reduce(-> { yield }) { |inner, c| -> { c.tagged(tag, &inner) } }.call
        end

        def tell(ctx, name, message)
          target = ctx.world.character(name)
          ctx.fail!("No player named '#{name}' is online.") unless target&.online?
          ctx.fail!("Talking to yourself?") if target.equal?(ctx.actor)

          tag = { "c" => "chat", "ch" => "tell" }
          target.tagged(tag) { target.send_text("{magenta}#{ctx.actor.name} tells you, '#{message}'{x}") }
          target.reply_to = ctx.actor.name
          ctx.actor.tagged(tag) { ctx.reply("{magenta}You tell #{target.name}, '#{message}'{x}") }
          ctx.engine.gmcp_channel_text(target, "tell", ctx.actor.name, "#{ctx.actor.name} tells you, '#{message}'")
          ctx.engine.gmcp_channel_text(ctx.actor, "tell", ctx.actor.name, "You tell #{target.name}, '#{message}'")
          ctx.engine.events.publish(:told, actor: ctx.actor, target: target, message: message)
        end
      end
    end
  end
end
