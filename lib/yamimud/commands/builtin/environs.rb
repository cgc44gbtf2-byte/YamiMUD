# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Water, air and space for players, and a vessel's own systems for its
      # crew (docs/ENVIRONMENTS.md#commands). Full names only: no shorter form
      # of another command changes.
      module Environs
        module_function

        PERSONAL = {
          "environment" => [%w[surroundings], "environment", "What this place is like, and what it does to you."],
          "swim" => [%w[], "swim <direction>", "Swim that way."],
          "dive" => [%w[submerge], "dive", "Go under water, or deeper. At the controls of a vessel that can, it dives."],
          "surface" => [%w[], "surface [fast]", "Go up toward the surface. 'fast' lets you shoot up without stopping."],
          "float" => [%w[], "float", "Lie still in the water and let it carry you."],
          "sink" => [%w[], "sink", "Let yourself sink."],
          "depth" => [%w[altitude], "depth", "How deep or how high you are."],
          "water" => [%w[], "water", "What the water here is like, and whether you float."],
          "gait" => [%w[movement_style], "gait [name | normal]", "How you move: the ways you have, and which one you prefer."],
          "refill" => [%w[], "refill <tank>", "Fill an air tank at an air station or aboard."]
        }.freeze
        VESSEL = {
          "anchor" => [%w[], "anchor [down | up]", "Drop or raise the anchor of your vessel."],
          "heading" => [%w[], "heading [direction]", "Where the bow points. Give a direction to turn it, for guns that do not turn all around."],
          "ballast" => [%w[], "ballast <percent>", "Fill or empty the ballast tanks."],
          "pumps" => [%w[], "pumps on | off", "Switch the pumps that keep water out."],
          "bulkheads" => [%w[], "bulkheads close | open", "Close or open every door between compartments."],
          "vent" => [%w[], "vent <compartment>", "Let the air of a compartment out."],
          "patch" => [%w[], "patch [compartment]", "Close a breach in the hull of the compartment you are in."],
          "lifesupport" => [%w[], "lifesupport [on | off]", "Air, warmth and gravity aboard."],
          "jump" => [%w[], "jump [<place> | stop]", "Use the vessel's long-distance drive. Alone it lists where you could go."],
          "override" => [%w[], "override on | off", "Switch off the safety limits for depth, weather and hatches. The hull may not stand it."],
          "abandon" => [%w[abandonship], "abandon ship", "Everyone aboard leaves the vessel at once."],
          "refloat" => [%w[], "refloat <wreck>", "Bring up a sunken vessel from a vessel that can tow."]
        }.freeze

        # They are there only while the system is (Environs::System#start). A
        # pack that has a command of that name keeps it, and one that is loaded
        # later may take it over without a word (Registry::YIELDING).
        def register(r, owner: :environs)
          PERSONAL.each { |name, spec| add(r, name, spec, "movement", owner) }
          VESSEL.each { |name, spec| add(r, name, spec, "vehicles", owner) }
        end

        def add(r, name, (aliases, usage, help), category, owner)
          return if (c = r.find(name)) && c.owner != owner

          r.register(name, owner: owner, aliases: aliases, priority: 0, abbrev: false, category: category, usage: usage, help: help) do |ctx|
            s = ctx.engine.environs
            ctx.fail!("Nothing in this world needs that.") unless s.active?
            begin
              send(:"cmd_#{name}", ctx, s, ctx.actor)
            rescue ValidationError, RPG::InsufficientResource => e
              ctx.fail!(e.message)
            end
          end
        end

        # -- in person ------------------------------------------------------------------------------------------

        def cmd_environment(ctx, s, me)
          return areas(ctx, s, me) if ctx.arg(0).to_s.casecmp?("areas") && ctx.can?("admin")

          ctx.reply(s.environment_text(me))
        end

        # Staff: which areas environments apply to (Environs::Apart).
        def areas(ctx, s, me)
          word = ctx.arg(1).to_s.downcase
          if word.empty?
            list = s.ordinary_areas.keys.filter_map { |k| ctx.world.areas[k] }.sort_by(&:key)
            return ctx.reply("Environments apply to every area.") if list.empty?

            rows = list.map do |a|
              u = s.unusual_in(a)
              "  #{a.key}: #{u.empty? ? 'nothing would change' : u.map { |k, n| "#{n} #{k.downcase}" }.join(', ')}"
            end
            return ctx.reply("These areas are older than the environments here. All their rooms stay ordinary ones:\n#{rows.join("\n")}\n" \
                             "'environment areas on <area | all>' switches one on, 'environment areas off <area>' off.")
          end
          ctx.fail!("Use 'environment areas on <area | all>' or 'environment areas off <area | all>'.") unless %w[on off].include?(word) && ctx.arg(2)
          which = ctx.arg(2).to_s.downcase
          area = which == "all" ? :all : (ctx.world.areas[which] or ctx.fail!("There is no area #{which}."))
          keys = s.set_environments(area, word == "on", by: me)
          ctx.reply("Environments #{word == 'on' ? 'apply' : 'no longer apply'} in #{keys.size == 1 ? keys.first : "#{keys.size} areas"} now.")
        end
        def cmd_depth(ctx, s, me) = ctx.reply(s.depth_text(me))
        def cmd_water(ctx, s, me) = ctx.reply(s.water_text(me))

        def water!(ctx, s, me)
          ctx.fail!("You are aboard #{s.seat(me).name}.") if s.seat(me)
          place = s.place_of(me)
          ctx.fail!("There is no water here to swim in.") unless place.water?
          place
        end

        def cmd_swim(ctx, s, me)
          ctx.require_args!
          dir = Directions.normalize(ctx.arg(0))
          ex = me.room.get_exit(dir)
          to = ex && ctx.world.room(ex.to)
          ctx.fail!("There is no water to swim in.") unless s.place_of(me).water? || (to && s.at(to).water?)
          s.set_stance(me, nil) if s.stance(me)
          Movement.move(ctx, dir)
        end

        # At a vessel's controls these steer it.
        def steered(s, me)
          v = s.vehicles.enabled? && s.vehicles.operated_by(me, "steer")
          v && s.hull_of(v) ? v : nil
        end

        def cmd_dive(ctx, s, me)
          if (v = steered(s, me))
            return ship_goes(ctx, s, me, v, "down")
          end
          water!(ctx, s, me)
          dir = s.water_way(me, "down") or ctx.fail!("You cannot go deeper here.")
          s.set_stance(me, nil) if s.stance(me)
          Movement.move(ctx, dir)
        end

        def cmd_surface(ctx, s, me)
          if (v = steered(s, me))
            return ship_goes(ctx, s, me, v, "up")
          end
          place = water!(ctx, s, me)
          ctx.fail!("You are at the surface.") if place.medium == "water"
          if ctx.arg(0).to_s.downcase == "fast"
            s.set_stance(me, "rise")
            return ctx.reply("{yellow}You kick off and shoot upward!{x}")
          end
          dir = s.water_way(me, "up") or ctx.fail!("There is no way up from here.")
          s.set_stance(me, nil) if s.stance(me)
          Movement.move(ctx, dir)
        end

        def ship_goes(ctx, s, me, v, dir)
          vs = s.vehicles
          here = s.truly(v.room)
          to = (ex = v.room.get_exit(dir)) && ctx.world.room(ex.to)
          ctx.fail!("There is no way #{dir} from here.") unless to
          there = s.truly(to)
          want = there.medium == "underwater" ? %w[underwater] : (there.medium == "water" ? %w[water underwater] : [there.medium == "ground" ? "ground" : there.medium])
          ctx.fail!("#{v.name} is at the surface.") if dir == "up" && here.medium == "water" && there.medium == "ground"
          mode = vs.modes(v).keys.find { |m| (d = vs.defs.mode(m)) && want.include?(d["medium"]) && vs.mode_problem(v, d, to).nil? }
          vs.set_movement_mode(v, mode, by: me) if mode && mode != vs.current_mode(v) && vs.mode_problem(v, vs.defs.mode(mode), v.room).nil?
          vs.stop_route(v) if vs.vd(v)["nav"]
          vs.drive(v, dir, by: me)
          ctx.reply(dir == "down" ? "You take #{v.name} down." : "You take #{v.name} up.")
        end

        def cmd_float(ctx, s, me)
          place = water!(ctx, s, me)
          ctx.fail!("You are too heavy to float.") unless s.buoyancy(me).positive?
          s.set_stance(me, "float")
          ctx.reply(place.medium == "water" ? "You lie on your back and let the water carry you." : "You stop moving and slowly rise.")
        end

        def cmd_sink(ctx, s, me)
          water!(ctx, s, me)
          s.set_stance(me, "sink")
          ctx.reply("You let yourself sink.")
        end

        def cmd_gait(ctx, s, me)
          list = s.capabilities_of(me)
          if ctx.args.to_s.strip.empty?
            mine = s.mine(me)["gait"]
            place = s.place_of(me)
            rows = list.map do |c|
              why = s.problem(me, c, place)
              "  #{c.name}#{' {green}(chosen){x}' if c.id == mine}#{" {dim}not here: #{why}{x}" if why}"
            end
            return ctx.reply("Ways you can move:\n#{rows.join("\n")}\n'gait <name>' chooses one, 'gait normal' leaves it to the place.")
          end
          word = ctx.args.to_s.strip.downcase
          return (s.set_gait(me, nil) && nil) || ctx.reply("You move as the place asks for.") if %w[normal none off].include?(word)

          c = s.set_gait(me, word)
          ctx.reply("You prefer this way of moving now: #{c.name.downcase}.")
        end

        def cmd_refill(ctx, s, me)
          ctx.require_args!
          item = Targeting.find(me.items, ctx.args) or ctx.fail!("You have no #{ctx.args}.")
          cap = s.air_capacity(item)
          ctx.fail!("#{item.name} holds no air.") unless cap.positive?
          ctx.fail!("#{item.name} is full.") if s.air_left(item) >= cap - 1
          s.refill(me, item)
          ctx.reply("You fill #{item.name}.")
        end

        # -- aboard ------------------------------------------------------------------------------------------------

        def vessel!(ctx, s, me)
          v = s.vehicles.enabled? && (s.vehicles.vehicle_of(me) || s.vehicles.vehicle_of_room(me.room) || s.vehicles.operated_by(me, "steer"))
          ctx.fail!("You are not aboard a vessel.") unless v
          ctx.fail!("#{v.name} has nothing like that.") unless s.vessel?(v)
          v
        end

        def switch(ctx, yes, no)
          w = ctx.arg(0).to_s.downcase
          return true if yes.include?(w)
          return false if no.include?(w)

          ctx.fail!("Use '#{ctx.verb} #{yes.first}' or '#{ctx.verb} #{no.first}'.")
        end

        def cmd_anchor(ctx, s, me)
          v = vessel!(ctx, s, me)
          s.crew!(me, v, "steer", "control")
          down = ctx.arg(0).to_s.empty? ? !s.ship(v)["anc"] : switch(ctx, %w[down drop], %w[up raise weigh])
          s.anchor(v, down, by: me)
          ctx.reply(down ? "You drop the anchor." : "You raise the anchor.")
        end

        def cmd_heading(ctx, s, me)
          v = vessel!(ctx, s, me)
          return ctx.reply(s.heading(v) ? "#{v.name.sub(/\A./, &:upcase)} heads #{s.heading(v)}." : "It lies as it was built. Move or turn it first.") if ctx.arg(0).to_s.empty?

          s.crew!(me, v, "steer", "control")
          wait = s.turn(v, Directions.normalize(ctx.arg(0)), by: me)
          ctx.reply("You turn #{v.name}: #{YamiMUD::Mapping.seconds(wait)}.")
        end

        def cmd_ballast(ctx, s, me)
          v = vessel!(ctx, s, me)
          s.crew!(me, v, "steer", "engineer")
          n = Float(ctx.arg(0).to_s.delete("%"), exception: false) or ctx.fail!("Give a percentage. The tanks are #{s.ship(v)['bal'].to_i}% full; lift #{s.lift(v).round}.")
          s.ballast(v, n, by: me)
          ctx.reply("The ballast tanks are #{n.clamp(0, 100).round}% full. Lift: #{s.lift(v).round}.")
        end

        def cmd_pumps(ctx, s, me)
          v = vessel!(ctx, s, me)
          s.crew!(me, v, "engineer", "control")
          on = switch(ctx, %w[on start], %w[off stop])
          s.pumps(v, on, by: me)
          ctx.reply(if !on then "The pumps are off."
                    elsif !s.vehicles.powered?(v) then "The pumps are on. They work when #{v.name} has power."
                    elsif s.pump_rate(v).zero? then "The pumps are on, but life support has no power for them. 'power life_support 20' gives it some."
                    else "The pumps are on."
                    end)
        end

        def cmd_bulkheads(ctx, s, me)
          v = vessel!(ctx, s, me)
          s.crew!(me, v, "engineer", "control", "command")
          close = switch(ctx, %w[close shut], %w[open])
          n = s.bulkheads(v, close, by: me)
          ctx.reply(n.zero? ? "They are #{close ? 'closed' : 'open'} already." : "You #{close ? 'close' : 'open'} #{n} door#{'s' unless n == 1}.")
        end

        def cmd_vent(ctx, s, me)
          v = vessel!(ctx, s, me)
          s.crew!(me, v, "engineer", "control")
          ctx.require_args!
          key = s.find_cell(v, ctx.args) or ctx.fail!("There is no compartment #{ctx.args}.")
          s.vent(v, key, by: me)
          ctx.reply("You vent #{s.cell_name(v, key)}.")
        end

        def cmd_patch(ctx, s, me)
          v = vessel!(ctx, s, me)
          key = ctx.args.to_s.strip.empty? ? s.cell_of(me, v) : s.find_cell(v, ctx.args)
          ctx.fail!("There is no compartment #{ctx.args}.") unless key
          s.patch(me, v, key)
          ctx.reply("You start to patch the hull. Stay here for #{YamiMUD::Mapping.seconds(s.patch_seconds)}.")
        end

        def cmd_lifesupport(ctx, s, me)
          v = vessel!(ctx, s, me)
          return ctx.reply(s.vessel_text(v).join("\n")) if ctx.arg(0).to_s.empty?

          s.crew!(me, v, "engineer", "control", "medical")
          on = switch(ctx, %w[on start], %w[off stop])
          s.life_support(v, on, by: me)
        end

        def cmd_jump(ctx, s, me)
          v = vessel!(ctx, s, me)
          d = s.drive_of(v) or ctx.fail!("#{v.name} has no drive for long distances.")
          word = ctx.args.to_s.strip
          if word.empty?
            list = s.jump_targets(v, me)
            return ctx.reply("#{d.name}: you know no place it can reach from here.") if list.empty?

            return ctx.reply("#{d.name} can take you to:\n#{list.map { |r| "  #{ANSI.strip(r.name)}" }.join("\n")}")
          end
          s.crew!(me, v, "steer", "navigate")
          return ctx.fail!("The drive is not charging.") if word.casecmp?("stop") && !s.break_off(v, "stopped by hand")
          return ctx.reply("You stop the drive.") if word.casecmp?("stop")

          w = word.downcase
          named = ->(list) { list.find { |r| ANSI.strip(r.name).downcase == w } || list.find { |r| ANSI.strip(r.name).downcase.start_with?(w) } || list.find { |r| ANSI.strip(r.name).downcase.include?(w) } }
          unless (dest = named.(s.jump_targets(v, me)))
            other = named.(s.places_known(v, me).select { |r| s.jump_barrier(d, v.room, r).is_a?(String) })
            why = other && s.jump_problem(v, me, d, other)
            ctx.fail!(why ? "#{why} 'jump' lists the places it can reach." : "#{d.name} cannot reach '#{word}' from here. 'jump' lists the places it can.")
          end
          s.jump(v, me, dest)
          ctx.reply("You set a course for #{ANSI.strip(dest.name)}.")
        end

        def cmd_override(ctx, s, me)
          v = vessel!(ctx, s, me)
          s.crew!(me, v, "control", "command")
          on = switch(ctx, %w[on], %w[off])
          s.override(v, on, by: me)
          ctx.reply(on ? "{red}The safety limits are off. Mind the hull.{x}" : "The safety limits are back on.")
        end

        def cmd_abandon(ctx, s, me)
          v = vessel!(ctx, s, me)
          ctx.fail!("Type 'abandon ship' to leave the vessel with everyone aboard.") unless ctx.arg(0).to_s.casecmp?("ship") || ctx.verb.to_s == "abandonship"
          s.crew!(me, v, "command", "control")
          n = s.abandon(v)
          ctx.reply("#{n} aboard leave #{v.name}.")
        end

        def cmd_refloat(ctx, s, me)
          ctx.require_args!
          s.refloat(me, ctx.args)
        end
      end
    end
  end
end
