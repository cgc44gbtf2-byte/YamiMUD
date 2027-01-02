# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Movement and doors.
      module Movement
        module_function

        def register(r)
          Directions::LIST.each do |dir|
            short = Directions::ABBREV.key(dir)
            r.register(dir, aliases: [short], priority: 200, category: "movement", help: "Walk #{dir}.") do |ctx|
              move(ctx, dir)
            end
          end

          r.register("go", aliases: %w[enter], category: "movement", usage: "go <exit>",
                           help: "Walk through any exit, including named ones like 'portal'.") do |ctx|
            ctx.require_args!
            move(ctx, Directions.normalize(ctx.args))
          end

          %w[open close].each do |verb|
            r.register(verb, category: "movement", usage: "#{verb} <door|direction|container>",
                             help: "#{verb.capitalize} a door or container.") do |ctx|
              toggle(ctx, verb == "close" ? :close : :open)
            end
          end

          r.register("search", category: "movement",
                               help: "Search the room for secret exits.") do |ctx|
            search(ctx)
          end

          %w[lock unlock].each do |verb|
            r.register(verb, category: "movement", usage: "#{verb} <door|direction|container>",
                             help: "#{verb.capitalize} a door or container (requires its key).") do |ctx|
              toggle(ctx, verb.to_sym)
            end
          end
        end

        # Walks through an exit: World#plan_move checks every rule (doors,
        # conditions, capacity, terrain), :before_move lets content packs
        # veto or charge the cost, and slow terrain or long exits make the
        # trip take time.
        def move(ctx, dir)
          room = ctx.room or ctx.fail!("You are nowhere.")
          world = ctx.world
          # At a vehicle's controls (or riding): the vehicle moves.
          if ctx.actor.aboard || world.vehicle_index
            vs = ctx.engine.vehicles
            return if vs.enabled? && vs.intercept_move(ctx, dir)
          end
          ctx.fail!("You are already on your way.") if world.travelling?(ctx.actor)
          plan = begin
            world.plan_move(ctx.actor, room, room.get_exit(dir))
          rescue ValidationError => e
            ctx.fail!(e.message)
          end
          ev = ctx.engine.events.publish(:before_move, actor: ctx.actor, from: room, to: plan.to, exit: plan.exit,
                                                       cost: plan.cost, duration: plan.duration)
          ctx.fail!(ev.cancel_reason || "You can't go that way.") if ev.cancelled?

          if plan.duration >= 0.5
            start_travel(ctx.engine, ctx.actor, plan, ctx.builder?)
            service = ctx.engine.mapping.service_for(room, plan.exit.direction)
            aboard = service && "You go on board #{service.name}. It arrives in #{YamiMUD::Mapping.seconds(plan.duration)}."
            ctx.reply(aboard || "You set off #{plan.exit.direction}#{" through the #{plan.terrain.name.downcase}" if plan.terrain.id != "default"}...")
          else
            arrive(ctx.engine, ctx.actor, plan, ctx.builder?)
          end
        end

        def arrive(engine, actor, plan, builder)
          world = engine.world
          ex = plan.exit
          world.move_actor(actor, plan.to, direction: ex.direction, leave_msg: ex.leave_msg, arrive_msg: ex.arrive_msg)
          engine.events.publish(:after_move, actor: actor, from: plan.from, to: plan.to, exit: ex, cost: plan.cost)
          actor.send_text(Views.arrival(plan.to, actor, builder: builder, engine: engine)) if actor.is_a?(Character)
        end

        # Timed travel: the actor stays in place until arrival, cannot start
        # another move, and the trip is re-checked on arrival (a door may
        # have closed meanwhile).
        def start_travel(engine, actor, plan, builder)
          world = engine.world
          task = engine.scheduler.after(plan.duration, owner: actor, name: "travel #{actor.name}") do
            world.travelling.delete(actor)
            next if actor.world.nil? || !actor.room.equal?(plan.from)

            begin
              replan = world.plan_move(actor, plan.from, plan.from.get_exit(plan.exit.direction))
              arrive(engine, actor, replan, builder)
            rescue ValidationError => e
              actor.send_text("Your way is blocked: #{e.message}") if actor.is_a?(Character)
            end
          end
          world.travelling[actor] = task
        end

        def search(ctx)
          room = ctx.room or ctx.fail!("You are nowhere.")
          hidden = room.exits.values.select { |ex| ex.secret? && !ctx.world.discovered?(ctx.actor, room, ex) }
          found = hidden.dup
          ev = ctx.engine.events.publish(:search, actor: ctx.actor, room: room, found: found)
          ctx.fail!(ev.cancel_reason || "You find nothing.") if ev.cancelled?

          found &= hidden # content may remove (never add) discoveries
          ctx.fail!("You find nothing special.") if found.empty?

          found.each { |ex| ctx.actor.discover!(room.id, ex.direction) if ctx.actor.is_a?(Character) }
          ctx.reply("You discover #{found.map { |ex| "a way #{ex.direction}" }.join(' and ')}!")
          room.broadcast("#{ctx.actor.pn} searches the area carefully.", except: ctx.actor)
        end

        def find_door(ctx, word)
          room = ctx.room
          ex = room.get_exit(Directions.normalize(word))
          return ex if ex&.door?

          room.exits.values.find { |e| e.door? && e.door_name.to_s.downcase.split.any? { |w| w.start_with?(word.downcase) } }
        end

        def toggle(ctx, action)
          ctx.require_args!
          word = ctx.args
          if (ex = find_door(ctx, word))
            toggle_door(ctx, ex, action)
          elsif (item = ctx.find_target(word)) && item.is_a?(Item) && item.container?
            toggle_container(ctx, item, action)
          else
            ctx.fail!("You see nothing like that to #{action}.")
          end
        end

        def has_key?(actor, key) = key && actor.items.any? { |i| i.proto_id == key }

        # :before_door lets other systems refuse (a property's doors)
        # or vouch for a key (has_key: a property's own keys, its owners).
        def toggle_door(ctx, ex, action)
          name = ex.name
          ev = ctx.engine.events.publish(:before_door, actor: ctx.actor, room: ctx.room, exit: ex, action: action,
                                                       has_key: %i[lock unlock].include?(action) ? has_key?(ctx.actor, ex.key) : nil)
          ctx.fail!(ev.cancel_reason || "You can't do that.") if ev.cancelled?

          keyed = ev[:has_key]
          case action
          when :open
            ctx.fail!("The #{name} is already open.") unless ex.closed?
            ctx.fail!("The #{name} is locked.") if ex.locked?
            set_door(ctx, ex) { |e| e.clear_flag("closed") }
          when :close
            ctx.fail!("The #{name} is already closed.") if ex.closed?
            set_door(ctx, ex) { |e| e.set_flag("closed") }
          when :lock
            ctx.fail!("You must close the #{name} first.") unless ex.closed?
            ctx.fail!("The #{name} is already locked.") if ex.locked?
            ctx.fail!("You lack the key.") unless keyed
            set_door(ctx, ex) { |e| e.set_flag("locked") }
          when :unlock
            ctx.fail!("The #{name} is not locked.") unless ex.locked?
            ctx.fail!("You lack the key.") unless keyed
            set_door(ctx, ex) { |e| e.clear_flag("locked") }
          end
          ctx.reply("You #{action} the #{name}.")
          ctx.room.broadcast("#{ctx.actor.pn} #{action}s the #{name}.", except: ctx.actor)
        end

        # Applies a change to a door and mirrors it on the other side.
        def set_door(ctx, ex, &change)
          change.call(ex)
          other = ctx.world.reverse_exit(ctx.room, ex)
          if other&.door?
            change.call(other)
            ctx.world.room(ex.to)&.broadcast("The #{other.name} #{ex.closed? ? 'closes' : 'opens'}.")
            (target = ctx.world.room(ex.to)) && target.area&.room_changed(target)
          end
          ctx.room.area&.room_changed(ctx.room)
          ctx.engine.events.publish(:door_changed, room: ctx.room, exit: ex, actor: ctx.actor)
        end

        def toggle_container(ctx, item, action)
          case action
          when :open
            ctx.fail!("It is already open.") unless item.closed?
            ctx.fail!("It is locked.") if item.locked?
            item.clear_flag("closed")
          when :close
            ctx.fail!("It is already closed.") if item.closed?
            item.set_flag("closed")
          when :lock
            ctx.fail!("Close it first.") unless item.closed?
            ctx.fail!("You lack the key.") unless has_key?(ctx.actor, item.key)
            item.set_flag("locked")
          when :unlock
            ctx.fail!("It is not locked.") unless item.locked?
            ctx.fail!("You lack the key.") unless has_key?(ctx.actor, item.key)
            item.clear_flag("locked")
          end
          ctx.reply("You #{action} #{item.name}.")
          ctx.room&.broadcast("#{ctx.actor.pn} #{action}s #{item.name}.", except: ctx.actor)
        end
      end
    end
  end
end
