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

          r.register("drop", priority: 40, category: "objects", usage: "drop [n] <item|all|all.item>",
                             help: "Drop something you are carrying (a number first: part of a stack).") do |ctx|
            ctx.require_args!
            items = units(ctx, held(ctx), ctx.args)
            if items.empty? && (worn = Targeting.find(ctx.actor.items, ctx.args))
              ctx.fail!("You must remove #{worn.name} first.")
            end
            ctx.fail!("You aren't carrying that.") if items.empty?
            items.each do |item|
              next unless allowed?(ctx, :before_drop, item: item)

              next unless moved?(ctx, item) { ctx.world.transfer(item, ctx.room, actor: ctx.actor, reason: :drop) }
              ctx.reply("You drop #{label(item)}.")
              ctx.room.broadcast("#{ctx.actor.name} drops #{label(item)}.", except: ctx.actor)
            end
          end

          r.register("put", category: "objects", usage: "put [n] <item|all> in <container>",
                            help: "Put something into a container.") do |ctx|
            m = ctx.args.match(/\A(.+?)\s+(?:in|into|inside)\s+(.+)\z/i) or ctx.usage!
            container = ctx.find_target(m[2]) or ctx.fail!("You don't see that container.")
            ctx.fail!("That is not a container.") unless container.is_a?(Item) && container.container?
            ctx.fail!("It is closed.") if container.closed?
            items = units(ctx, held(ctx).reject { |i| i.equal?(container) }, m[1])
            ctx.fail!("You aren't carrying that.") if items.empty?
            items.each do |item|
              next unless allowed?(ctx, :before_put, item: item, container: container)

              begin
                ctx.world.transfer(item, container, actor: ctx.actor, reason: :put)
              rescue ValidationError => e
                rejoin(ctx, item)
                ctx.reply(e.message.include?(item.name) || e.message.include?(container.name) ? e.message : "#{item.name} won't fit in #{container.name}.")
                next
              end
              ctx.reply("You put #{label(item)} in #{container.name}.")
              ctx.room&.broadcast("#{ctx.actor.name} puts #{label(item)} in #{container.name}.", except: ctx.actor)
            end
          end

          r.register("give", category: "objects", usage: "give [n] <item> to <someone>",
                             help: "Hand something to another character (a number first: part of a stack).") do |ctx|
            m = ctx.args.match(/\A(.+?)\s+to\s+(.+)\z/i) or ctx.usage!
            target = Targeting.find(ctx.room.actors.reject { |a| a.equal?(ctx.actor) }, m[2])
            ctx.fail!("They aren't here.") unless target
            # Looked up once: units splits stacks. "give 10 gold to Bram" is
            # money when no carried item answers to it.
            failure = nil
            begin
              items = units(ctx, held(ctx), m[1], single: true)
            rescue CommandError => e
              failure = e
              items = []
            end
            if items.empty? && m[1].match?(/\d/) && (money = ctx.engine.economy.parse_money(m[1], at: ctx.actor))
              cur, amount = money
              begin
                ctx.engine.economy.pay(from: ctx.actor, to: target, cur: cur.id, amount: amount, type: "transfer",
                                       by: ctx.actor, meta: { "to" => target.name, "via" => "give" })
              rescue ValidationError => e
                ctx.fail!(e.message)
              end
              ctx.reply("You give #{cur.format(amount)} to #{target.name}.")
              target.send_text("#{ctx.actor.name} gives you #{cur.format(amount)}.")
              ctx.room.broadcast("#{ctx.actor.name} gives some money to #{target.name}.", except: [ctx.actor, target])
              next
            end
            raise failure if failure

            ctx.fail!("You aren't carrying that.") if items.empty?
            items.each do |item|
              unless allowed?(ctx, :before_give, item: item, target: target)
                rejoin(ctx, item)
                next
              end
              next unless moved?(ctx, item) { ctx.world.transfer(item, target, actor: ctx.actor, reason: :give) }
              ctx.reply("You give #{label(item)} to #{target.name}.")
              target.send_text("#{ctx.actor.name} gives you #{label(item)}.")
              ctx.room.broadcast("#{ctx.actor.name} gives #{label(item)} to #{target.name}.", except: [ctx.actor, target])
              ctx.engine.events.publish(:given, actor: ctx.actor, target: target, item: item, room: ctx.room)
            end
          end
        end

        # What can be dropped, put away or given: not what is worn (Gear).
        def held(ctx)
          g = ctx.engine.gear
          g.enabled? ? g.loose_items(ctx.actor) : ctx.actor.items
        end

        # Runs a transfer; a refusal (bound, reserved, full...) is reported,
        # and a stack split off for it joins its stack again.
        def moved?(ctx, item = nil)
          yield
          item.remove_instance_variable(:@split_from) if item&.instance_variable_defined?(:@split_from)
          true
        rescue ValidationError => e
          rejoin(ctx, item) if item
          ctx.reply(e.message)
          false
        end

        # "5 ingot": 5 units (split off a stack, or the first 5 matches);
        # otherwise the usual item/all/all.item. single: one item only (give).
        def units(ctx, pool, spec, single: false, missing: "You aren't carrying that.")
          m = spec.match(/\A(\d+)\s+(.+)\z/)
          return single ? [Targeting.find(pool, spec)].compact : Targeting.find_all(pool, spec) unless m

          n = m[1].to_i
          ctx.fail!("How many?") unless n.positive?
          g = ctx.engine.gear
          item = Targeting.find(pool, m[2]) or ctx.fail!(missing)
          q = g.enabled? ? Gear::ItemData.qty(item) : 1
          if q > 1
            ctx.fail!("There are only #{q} of #{item.name}.") if n > q
            return [item] if n == q

            piece = g.split_stack(item, n)
            piece.instance_variable_set(:@split_from, true)
            return [piece]
          end
          matches = Targeting.find_all(pool, "all.#{m[2]}")
          ctx.fail!("There are only #{matches.size} of #{item.name}.") if n > matches.size
          matches.first(n)
        end

        # A split-off piece that could not go: back into its stack.
        def rejoin(ctx, item)
          return unless item.instance_variable_get(:@split_from) && item.world && item.location

          item.remove_instance_variable(:@split_from)
          ctx.engine.gear.merge_stack(item.location, item)
        end

        def label(item)
          q = Gear::ItemData.qty(item)
          q > 1 ? "#{item.name} (x#{q})" : item.name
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
          items = units(ctx, source, spec, missing: container ? "#{container.name} doesn't contain that." : "You don't see that here.")
          ctx.fail!(container ? "#{container.name} doesn't contain that." : "You don't see that here.") if items.empty?

          items.each do |item|
            unless item.takeable?
              ctx.reply("You can't take #{item.name}.")
              next
            end
            next unless allowed?(ctx, :before_get, item: item, container: container)

            next unless moved?(ctx, item) { ctx.world.transfer(item, ctx.actor, actor: ctx.actor, reason: :get) }
            from = container ? " from #{container.name}" : ""
            ctx.reply("You get #{label(item)}#{from}.")
            ctx.room.broadcast("#{ctx.actor.name} gets #{label(item)}#{from}.", except: ctx.actor)
          end
        end
      end
    end
  end
end
