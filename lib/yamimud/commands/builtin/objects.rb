# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Picking up, dropping, storing and giving objects.
      module Objects
        module_function

        def register(r)
          r.register("get", aliases: %w[take], priority: 50, category: "objects",
                            usage: "get <item|all|all.item> [from <container>]",
                            help: "Pick something up, optionally from a container.") do |ctx|
            get(ctx)
          end

          r.register("drop", priority: 40, category: "objects", usage: "drop <item|all|all.item>",
                             help: "Drop something you are carrying.") do |ctx|
            ctx.require_args!
            items = Targeting.find_all(ctx.actor.items, ctx.args)
            ctx.fail!("You aren't carrying that.") if items.empty?
            items.each do |item|
              next unless allowed?(ctx, :before_drop, item: item)

              ctx.world.transfer(item, ctx.room, actor: ctx.actor, reason: :drop)
              ctx.reply("You drop #{item.name}.")
              ctx.room.broadcast("#{ctx.actor.name} drops #{item.name}.", except: ctx.actor)
            end
          end

          r.register("put", category: "objects", usage: "put <item|all> in <container>",
                            help: "Put something into a container.") do |ctx|
            m = ctx.args.match(/\A(.+?)\s+(?:in|into|inside)\s+(.+)\z/i) or ctx.usage!
            container = ctx.find_target(m[2]) or ctx.fail!("You don't see that container.")
            ctx.fail!("That is not a container.") unless container.is_a?(Item) && container.container?
            ctx.fail!("It is closed.") if container.closed?
            items = Targeting.find_all(ctx.actor.items, m[1]).reject { |i| i.equal?(container) }
            ctx.fail!("You aren't carrying that.") if items.empty?
            items.each do |item|
              next unless allowed?(ctx, :before_put, item: item, container: container)

              begin
                ctx.world.transfer(item, container, actor: ctx.actor, reason: :put)
              rescue ValidationError
                ctx.reply("#{item.name} won't fit in #{container.name}.")
                next
              end
              ctx.reply("You put #{item.name} in #{container.name}.")
              ctx.room&.broadcast("#{ctx.actor.name} puts #{item.name} in #{container.name}.", except: ctx.actor)
            end
          end

          r.register("give", category: "objects", usage: "give <item> to <someone>",
                             help: "Hand something to another character.") do |ctx|
            m = ctx.args.match(/\A(.+?)\s+to\s+(.+)\z/i) or ctx.usage!
            item = Targeting.find(ctx.actor.items, m[1]) or ctx.fail!("You aren't carrying that.")
            target = Targeting.find(ctx.room.actors.reject { |a| a.equal?(ctx.actor) }, m[2])
            ctx.fail!("They aren't here.") unless target
            next unless allowed?(ctx, :before_give, item: item, target: target)

            ctx.world.transfer(item, target, actor: ctx.actor, reason: :give)
            ctx.reply("You give #{item.name} to #{target.name}.")
            target.send_text("#{ctx.actor.name} gives you #{item.name}.")
            ctx.room.broadcast("#{ctx.actor.name} gives #{item.name} to #{target.name}.", except: [ctx.actor, target])
            ctx.engine.events.publish(:given, actor: ctx.actor, target: target, item: item, room: ctx.room)
          end
        end

        def allowed?(ctx, event, **data)
          ev = ctx.engine.events.publish(event, actor: ctx.actor, room: ctx.room, **data)
          ctx.reply(ev.cancel_reason || "You can't do that.") if ev.cancelled?
          !ev.cancelled?
        end

        def get(ctx)
          ctx.require_args!
          if (m = ctx.args.match(/\A(.+?)\s+(?:from|in|out of)\s+(.+)\z/i))
            container = ctx.find_target(m[2]) or ctx.fail!("You don't see that container.")
            ctx.fail!("That is not a container.") unless container.is_a?(Item) && container.container?
            ctx.fail!("It is closed.") if container.closed?
            source = container.items
            spec = m[1]
          else
            container = nil
            source = ctx.room.items
            spec = ctx.args
          end
          items = Targeting.find_all(source, spec)
          ctx.fail!(container ? "#{container.name} doesn't contain that." : "You don't see that here.") if items.empty?

          items.each do |item|
            unless item.takeable?
              ctx.reply("You can't take #{item.name}.")
              next
            end
            next unless allowed?(ctx, :before_get, item: item, container: container)

            ctx.world.transfer(item, ctx.actor, actor: ctx.actor, reason: :get)
            from = container ? " from #{container.name}" : ""
            ctx.reply("You get #{item.name}#{from}.")
            ctx.room.broadcast("#{ctx.actor.name} gets #{item.name}#{from}.", except: ctx.actor)
          end
        end
      end
    end
  end
end
