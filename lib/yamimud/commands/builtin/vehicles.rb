# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Mount, vehicle and mech commands (Vehicles::System). They exist in
      # every world but answer "There are no vehicles in this world." until
      # a content pack defines vehicle categories. None of them can be
      # abbreviated, so they never take over a shorter word of an existing
      # command.
      #
      # "shutdown" is the server command; vehicles are switched off with
      # "powerdown" (or "vehicle shutdown"). Buying and renting go through
      # "vehicle buy" / "vehicle rent" (the shop's "buy" stays for items).
      module Vehicles
        module_function

        COMMANDS = {
          "mount" => [%w[ride], "mount <mount|vehicle> [position]", "Get on a mount (or a vehicle you ride on top of) and take the reins."],
          "dismount" => [%w[disembark exit], "dismount", "Get off or out of what you are on or in."],
          "board" => [%w[embark], "board <vehicle> [position]", "Get aboard a vehicle (as a passenger, or at a named position)."],
          "pilot" => [%w[drive], "pilot <vehicle> | pilot", "Take the controls of a vehicle (aboard: take them back from your own seat, or move to a free control position)."],
          "start" => [%w[ignition], "start [vehicle]", "Power up a vehicle."],
          "powerdown" => [%w[shutoff], "powerdown [vehicle]", "Switch a vehicle off."],
          "accelerate" => [%w[throttle], "accelerate [percent]", "Go faster, or set the speed in percent (accelerate 80)."],
          "brake" => [%w[], "brake", "Slow down; at a standstill, stop the autopilot."],
          "steer" => [%w[], "steer <direction>", "Drive the vehicle you control one step (a direction alone does the same)."],
          "navigate" => [%w[autopilot], "navigate <room> [room...] | navigate stop | navigate resume", "Plot a route and let the autopilot drive it."],
          "dock" => [%w[], "dock <carrier>", "Dock in a carrier's bay (hangar, cargo hold, garage)."],
          "undock" => [%w[launch], "undock", "Leave the carrier you are docked in."],
          "land" => [%w[], "land", "Land (back to ground movement)."],
          "takeoff" => [%w[], "takeoff", "Take off (to the vehicle's air movement)."],
          "eject" => [%w[bail], "eject", "Eject: leave at once, wherever the vehicle is."],
          "sensors" => [%w[contacts], "sensors", "What the vehicle's sensors show."],
          "lockon" => [%w[], "lockon <contact>", "Lock the sensors on a contact: attacks at it are easier, and possible where nobody can see it."],
          "gun" => [%w[fireat], "gun <target> [hardpoint] [at <part>]", "Fire a mounted weapon at a target (gunners: your own station's weapon), or at one part of it."],
          "ram" => [%w[], "ram <target>", "Ram someone or something with the vehicle you control."],
          "vehicle" => [%w[veh], "vehicle [status|history|mode <m>|move <mode>|shutdown|list|buy <x>|rent <x> <days>|sell|share <who> <access>|" \
                                       "revoke <who>|transfer <who>|register|repair [part]|salvage <wreck>] [vehicle]",
                        "Your vehicle: status, history and ownership."],
          "crew" => [%w[positions seat], "crew [position]", "Who is where aboard (or move to a position)."],
          "cargo" => [%w[], "cargo [put <item> | get <item>]", "The vehicle's cargo."],
          "refuel" => [%w[], "refuel [resource] [item]", "Refuel at a station (or from a can you carry)."],
          "recharge" => [%w[], "recharge [resource]", "Recharge batteries or energy at a charging station."],
          "install" => [%w[], "install <component> [slot]", "Install a component on the vehicle (at a workshop)."],
          "uninstall" => [%w[], "uninstall <component>", "Remove an installed component."],
          "components" => [%w[loadout], "components", "Installed components, mass, power, heat and cargo."],
          "power" => [%w[], "power [channel percent]", "Power allocation (engines, weapons, shields, sensors...)."],
          "diagnostics" => [%w[diag], "diagnostics", "Damage report: components, parts, effects."],
          "tow" => [%w[], "tow <vehicle> | tow release", "Tow another vehicle (it moves with yours)."],
          "park" => [%w[stable garage], "park | park out", "Store the vehicle (garage, stable, hangar) or take it out."],
          "tame" => [%w[], "tame <animal>", "Try to tame an animal (it becomes yours)."],
          "mounted" => [%w[mountedcombat], "mounted [auto|rider|mount]",
                        "Who fights when you ride: auto (you if you hold a weapon when the fight starts, else your mount; " \
                        "your spells and kicks are always yours), rider (always you, armed or not), mount (always your mount)."],
          "feed" => [%w[], "feed <mount> <food>", "Feed a mount (trust and hunger)."],
          "order" => [%w[command], "order <vehicle> <hold|follow|escort|pursue|patrol|guard|return|wander> [whom | rooms...]",
                      "Give orders to an autonomous vehicle or drone."],
          "remote" => [%w[], "remote <vehicle> | remote release", "Operate a vehicle remotely."],
          "construct" => [%w[build_vehicle], "construct <blueprint> | construct continue | construct status | construct cancel | construct list", "Build a vehicle from a blueprint."]
        }.freeze

        def register(r)
          COMMANDS.each do |name, (aliases, usage, help)|
            r.register(name, aliases: aliases, priority: 0, abbrev: false, category: "vehicles", usage: usage, help: help) do |ctx|
              run(ctx, name)
            end
          end
          r.register("vehicleadmin", aliases: %w[vadmin], capability: "build", abbrev: false, category: "building",
                                     usage: "vehicleadmin [list|show <id>|spawn <prototype>|owner <id> <player|none> [override]|repair <id>|" \
                                            "wreck <id>|destroy <id>|power <id> on|off|stats]",
                                     help: "Inspect and manage vehicles (audited).") do |ctx|
            staff(ctx)
          end
        end

        def sys(ctx)
          s = ctx.engine.vehicles
          ctx.fail!("There are no vehicles in this world.") unless s.enabled?
          s
        end

        def run(ctx, name)
          # (tame and feed: a companion acquisition's creature, or a companion, is the companion system's)
          return if %w[tame feed].include?(name) && CompanionCommands.intercept(ctx, name)

          s = sys(ctx)
          send(:"cmd_#{name}", ctx, s, ctx.actor)
        rescue ValidationError, RPG::InsufficientResource => e
          ctx.fail!(e.message)
        end

        # -- finding vehicles ------------------------------------------------------------------

        def nearby(s, me)
          room = me.room or return []
          list = room.vehicles + room.npcs.select { |n| s.controllable?(n) }
          if (v = s.vehicle_of_room(room))
            list << v
          end
          list.uniq
        end

        def find(ctx, s, me, words, need: true)
          name = Array(words).join(" ").strip
          return current(ctx, s, me, need: need) if name.empty?

          hit = Targeting.find(nearby(s, me), name) || by_name(nearby(s, me), name.split)
          # (the one they are aboard needs no light to be found)
          hit ||= [s.vehicle_of(me), s.vehicle_of_room(me.room)].compact.find { |v| v.matches?(name) }
          ctx.fail!("You don't see #{name} here.") if need && !hit
          hit
        end

        # The one every word given belongs to.
        def by_name(list, words)
          want = words.map(&:downcase) - %w[a an the]
          want.size > 1 ? list.find { |v| v.respond_to?(:matches?) && want.all? { |w| v.matches?(w) } } : nil
        end

        def current(ctx, s, me, need: true)
          v = s.vehicle_of(me) || s.vd_remote_of(me) || s.vehicle_of_room(me.room)
          ctx.fail!("You aren't aboard anything.") if need && !v
          v
        end

        def find_actor(ctx, me, words)
          name = Array(words).join(" ")
          hit = Targeting.find(me.room.contents.select { |c| c.is_a?(Actor) || c.is_a?(Vehicle) } - [me], name)
          hit || ctx.fail!("You don't see #{name} here.")
        end

        def my_item(ctx, me, name)
          Targeting.find(me.items, name) || ctx.fail!("You aren't carrying #{name}.")
        end

        # -- getting on and off ------------------------------------------------------------------

        def cmd_mount(ctx, s, me)
          ctx.require_args!
          v = find(ctx, s, me, [ctx.arg(0)])
          pos = s.board(me, v, position: ctx.argv[1], want: "control")
          ctx.reply("{dim}(#{s.position_name(v, pos)}){x}") if s.positions(v).size > 1 && ctx.argv[1]
        end

        def cmd_dismount(ctx, s, me)
          if (v = s.vehicle_of(me))
            s.leave(me)
          elsif s.vehicle_of_room(me.room)
            s.exit_interior(me)
          elsif ctx.verb.to_s.downcase == "exit" && (ex = ctx.engine.commands.find("exits"))
            ex.handler.call(ctx) # "exit" outside a vehicle: the exits, as before
          else
            ctx.fail!("You aren't on or in anything.")
          end
          v
        end

        def cmd_board(ctx, s, me)
          ctx.require_args!
          words = ctx.argv.dup
          # its whole name first ("board training mech"), else the
          # last words are a position ("board mech gunner")
          v = by_name(nearby(s, me), words)
          v ? words.clear : v = find(ctx, s, me, [words.shift])
          if words.size > 1 && s.role(v, words.last)
            words = [words.last] # ("board training mech pilot")
          end
          if s.vehicle_of(me).nil? && s.combat.enabled? && s.combat.engaged?(me) && s.hatch_room(v) && !s.allowed?(me, v, "board")
            return s.board_hostile(me, v)
          end

          s.board(me, v, position: words.first)
        end

        def cmd_pilot(ctx, s, me)
          if ctx.argv.empty?
            v = current(ctx, s, me)
            if s.controls?(v, s.position_of(me).to_s) && !s.controller(v).equal?(me)
              s.retake_control(me)
              return ctx.reply("You take the controls of #{v.name}.")
            end
            pos = s.choose_position(me, v, nil, "control")
            return s.change_position(me, v, pos)
          end
          v = find(ctx, s, me, ctx.argv)
          s.board(me, v, want: "control")
        end

        # -- running ------------------------------------------------------------------------------

        def controlled(ctx, s, me, words = [])
          v = words.empty? ? current(ctx, s, me) : find(ctx, s, me, words)
          ctx.fail!("You don't control #{v.name}.") unless s.controller(v).equal?(me) || s.allowed?(me, v, "drive") && !s.vehicle_of(me)
          v
        end

        def cmd_start(ctx, s, me)
          v = ctx.argv.empty? ? current(ctx, s, me) : find(ctx, s, me, ctx.argv)
          s.check_access!(me, v, "drive")
          ctx.fail!("#{v.name} is already running.") if s.powered?(v) && !s.biological?(v)
          ctx.fail!("#{v.name} has no engine to start.") if s.biological?(v)
          s.power_on(v, by: me)
          ctx.reply("#{v.name} powers up.")
        end

        def cmd_powerdown(ctx, s, me)
          v = ctx.argv.empty? ? current(ctx, s, me) : find(ctx, s, me, ctx.argv)
          s.check_access!(me, v, "drive")
          ctx.fail!("#{v.name} isn't running.") unless s.powered?(v) && !s.biological?(v)
          s.power_off(v, by: me)
          ctx.reply("#{v.name} powers down.")
        end

        def cmd_accelerate(ctx, s, me)
          v = controlled(ctx, s, me)
          t = ctx.arg(0) ? s.throttle(v, to: ctx.arg(0).to_f / 100.0) : s.throttle(v, delta: 0.2)
          ctx.reply("Throttle #{(t * 100).round}%.")
        end

        def cmd_brake(ctx, s, me)
          v = controlled(ctx, s, me)
          t = s.brake(v)
          ctx.reply(t <= 0.0001 ? "#{v.name} comes to a stop." : "You brake (throttle #{(t * 100).round}%).")
        end

        def cmd_steer(ctx, s, me)
          ctx.require_args!
          dir = Directions.normalize(ctx.arg(0))
          ctx.fail!("You aren't at the controls of anything.") unless s.intercept_move(ctx, dir)
        end

        def cmd_navigate(ctx, s, me)
          ctx.require_args!
          v = controlled(ctx, s, me)
          case ctx.arg(0).downcase
          when "stop", "off"
            s.stop_route(v)
            ctx.reply("Autopilot off.")
          when "resume", "on"
            ctx.fail!("No route to resume.") unless s.vd(v)["nav"]
            s.resume_route(v)
            ctx.reply("Autopilot resumed.")
          else
            rooms = ctx.argv.map do |w|
              ctx.world.room(w) || ctx.world.room(ID.qualify(w.downcase, me.room.area&.key.to_s)) || ctx.fail!("There is no room #{w}.")
            end
            s.navigate(v, rooms, by: me)
            ctx.reply("Autopilot engaged: #{rooms.last.name}.")
          end
        end

        def cmd_dock(ctx, s, me)
          ctx.require_args!
          v = controlled(ctx, s, me)
          carrier = find(ctx, s, me, ctx.argv)
          s.dock(v, carrier, by: me)
        end

        def cmd_undock(ctx, s, me) = s.undock(controlled(ctx, s, me), by: me)
        def cmd_land(ctx, s, me) = s.land(controlled(ctx, s, me), by: me)
        def cmd_takeoff(ctx, s, me) = s.takeoff(controlled(ctx, s, me), by: me)

        def cmd_eject(ctx, s, me)
          ctx.fail!("You aren't aboard anything.") unless s.vehicle_of(me)
          s.eject(me)
        end

        # -- sensors and weapons ------------------------------------------------------------------

        def cmd_mounted(ctx, s, me)
          s.set_mounted_mode(me, ctx.arg(0)) if ctx.arg(0)
          ctx.reply(s.mounted_report(me))
        end

        def cmd_sensors(ctx, s, me)
          v = current(ctx, s, me)
          if (why = s.restriction(v, "sensors"))
            ctx.fail!("#{v.name}'s sensors are #{why}.")
          end
          ctx.reply(s.sensors_text(v, me))
        end

        def cmd_lockon(ctx, s, me)
          ctx.require_args!
          v = current(ctx, s, me)
          name = ctx.args
          c = s.sensor_find(v, me, name) or ctx.fail!("#{v.name}'s sensors don't show #{name}.")
          s.lockon(me, v, c.entity)
        end

        def cmd_gun(ctx, s, me)
          ctx.require_args!
          v = current(ctx, s, me)
          words = ctx.argv.dup
          at = words.rindex { |w| w.casecmp?("at") }
          part = words.slice!(at..).drop(1).join("_").downcase if at && at.positive? && at < words.size - 1 # (its engines, its weapons)
          hp = words.size > 1 && s.installed(v).any? { |_, ks| ks.any? { |k| k.start_with?(words.last.downcase) } } ? words.pop.downcase : nil
          name = words.join(" ")
          t = Targeting.find(v.room.contents.select { |c| c.is_a?(Actor) || c.is_a?(Vehicle) } - [v, me] - s.occupants_of(v), name)
          t ||= s.sensor_find(v, me, name)&.entity
          ctx.fail!("#{v.name} has nothing called #{name} in range.") unless t
          if part
            parts = ctx.engine.combat.parts_of(t).keys
            ctx.fail!("#{t.pn} has no part called #{part}#{" (#{parts.map { |x| x.tr('_', ' ') }.join(', ')})" unless parts.empty?}.") unless parts.include?(part)
          end
          s.gun(me, t, hardpoint: hp, part: part)
          ctx.reply("You open fire on #{t.pn}#{", aiming for the #{part.tr('_', ' ')}" if part}.")
        end

        def cmd_ram(ctx, s, me)
          ctx.require_args!
          v = controlled(ctx, s, me)
          t = Targeting.find(v.room.contents.select { |c| c.is_a?(Actor) || c.is_a?(Vehicle) } - [v, me] - s.occupants_of(v), ctx.args)
          ctx.fail!("There is no #{ctx.args} here.") unless t
          s.ram(me, v, t)
        end

        # -- the vehicle --------------------------------------------------------------------------

        def cmd_vehicle(ctx, s, me)
          sub = ctx.arg(0)&.downcase
          rest = ctx.argv[1..] || []
          case sub
          when nil, "status" then ctx.reply(s.status_text(current_or(ctx, s, me, rest), me))
          when "history"
            v = current_or(ctx, s, me, rest)
            s.check_access!(me, v, "board")
            h = Array(s.vd(v)["hist"]).last(15)
            ctx.reply(h.empty? ? "No history." : h.map { |t, by, what| "  #{Time.at(t.to_i).utc.strftime('%Y-%m-%d %H:%M')} #{by}: #{what}" }.join("\n"))
          when "mode"
            v = current(ctx, s, me)
            s.check_access!(me, v, "drive")
            ctx.reply("Mode: #{s.set_mode(v, rest.first.to_s, by: me)}.")
          when "move", "movement"
            v = controlled(ctx, s, me)
            ctx.reply("Moving: #{s.set_movement_mode(v, rest.first.to_s, by: me)}.")
          when "shutdown" then cmd_powerdown(ctx, s, me)
          when "list"
            offers = s.dealer_offers(me)
            mine = s.vehicles.select { |v| s.owner?(me, v) || s.renter?(me, v) }
            lines = offers.map { |p, price, rent| format("  %-30s %8d%s", p.name, price, rent.positive? ? "  (rent #{rent}/day)" : "") }
            lines.unshift("{bwhite}For sale here:{x}") unless lines.empty?
            unless mine.empty?
              lines << "{bwhite}Yours:{x}"
              mine.each { |v| lines << "  #{v.name} - #{v.room&.name || 'nowhere'}#{s.parked?(v) ? ' (parked)' : ''}" }
            end
            ctx.reply(lines.empty? ? "Nothing for sale here, and you own no vehicles." : lines.join("\n"))
          when "buy"
            ctx.fail!("Buy what? ('vehicle list' shows what is for sale here.)") if rest.empty?
            v, cost, cur = s.purchase(me, rest.join(" "))
            ctx.reply("You buy #{v.name} for #{cost} #{cur}. It waits for you in #{v.room.name}.")
          when "rent"
            ctx.fail!("Usage: vehicle rent <vehicle> <days>") if rest.size < 2
            v, cost, cur = s.purchase(me, rest[0..-2].join(" "), rent_days: rest.last.to_i)
            ctx.reply("You rent #{v.name} for #{rest.last.to_i} days (#{cost} #{cur}).")
          when "sell"
            v = find(ctx, s, me, rest)
            value = s.sell(me, v)
            ctx.reply("You sell it for #{value}.")
          when "share", "revoke", "transfer"
            ctx.fail!("Usage: vehicle #{sub} <player>#{' <access>' if sub == 'share'}") if rest.empty?
            v = current(ctx, s, me)
            who = ctx.world.character(rest[0].downcase)
            ctx.fail!("#{rest[0].capitalize} isn't here.") if sub == "transfer" && !who
            who ||= "c:#{rest[0].downcase}"
            case sub
            when "share" then s.share(v, me, who, rest[1] || "board", co_owner: rest[1] == "owner")
            when "revoke" then s.revoke(v, me, who)
            else s.transfer(v, me, who)
            end
            ctx.reply("Done.")
          when "register"
            v = current(ctx, s, me)
            s.check_access!(me, v, "transfer")
            ctx.reply("#{v.name} is registered as #{s.register!(v)}.")
          when "repair"
            v = current_or(ctx, s, me, [])
            item = rest.empty? ? nil : (Targeting.find(s.installed(v).keys, rest.join(" ")) || ctx.fail!("#{v.name} has no #{rest.join(' ')}."))
            ctx.reply(s.repair(me, v, item: item).to_s)
          when "salvage"
            v = find(ctx, s, me, rest)
            got = s.salvage(me, v)
            ctx.reply("You salvage #{Array(got).map(&:name).join(', ').then { |t| t.empty? ? 'nothing useful' : t }}.")
          else
            ctx.usage!
          end
        end

        def current_or(ctx, s, me, words)
          words.empty? ? current(ctx, s, me) : find(ctx, s, me, words)
        end

        def cmd_crew(ctx, s, me)
          v = current(ctx, s, me)
          return ctx.reply(s.crew_text(v)) if ctx.argv.empty?

          pos = s.choose_position(me, v, ctx.args, nil)
          s.change_position(me, v, pos)
        end

        def cmd_cargo(ctx, s, me)
          v = current(ctx, s, me)
          case ctx.arg(0)&.downcase
          when nil
            items = s.cargo_items(v)
            e = s.engineering(v)
            ctx.reply(["{bwhite}#{v.name}: cargo (#{e['cargo'].round}/#{e['cargo_capacity'].round}){x}",
                       *items.map { |i| "  #{i.name}" }].join("\n"))
          when "put", "load"
            ctx.require_args!(2)
            s.cargo_put(me, v, my_item(ctx, me, ctx.rest(1)))
            ctx.reply("Stowed.")
          when "get", "take", "unload"
            ctx.require_args!(2)
            item = Targeting.find(s.cargo_items(v), ctx.rest(1)) || ctx.fail!("There is no #{ctx.rest(1)} in the hold.")
            s.cargo_get(me, v, item)
            ctx.reply("You take #{item.name}.")
          else ctx.usage!
          end
        end

        def cmd_refuel(ctx, s, me)
          v = current(ctx, s, me)
          words = ctx.argv.dup
          item = nil
          if words.any?
            cand = Targeting.find(me.items, words.join(" "))
            if cand
              item = cand
              words = []
            end
          end
          ctx.reply(s.refuel(me, v, resource: words.first, item: item).to_s)
        end

        def cmd_recharge(ctx, s, me)
          v = current(ctx, s, me)
          res = ctx.arg(0) || %w[battery energy charge power].find { |r| s.rpg.block(v)&.has_resource?(r) }
          ctx.reply(s.refuel(me, v, resource: res).to_s)
        end

        def cmd_install(ctx, s, me)
          ctx.require_args!
          v = current(ctx, s, me)
          words = ctx.argv.dup
          slot = words.size > 1 && s.gear.enabled? && s.gear.slots_of(v).key?(words.last.downcase) ? words.pop.downcase : nil
          item = my_item(ctx, me, words.join(" "))
          s.install(me, v, item, at: slot)
          ctx.reply("You install #{item.name} on #{v.name}.")
        end

        def cmd_uninstall(ctx, s, me)
          ctx.require_args!
          v = current(ctx, s, me)
          item = Targeting.find(s.installed(v).keys, ctx.args) || ctx.fail!("#{v.name} has no #{ctx.args} installed.")
          s.uninstall(me, v, item)
          ctx.reply("You remove #{item.name} from #{v.name}.")
        end

        def cmd_components(ctx, s, me) = ctx.reply(s.components_text(current(ctx, s, me)))
        def cmd_diagnostics(ctx, s, me) = ctx.reply(s.diagnostics_text(current(ctx, s, me)))

        def cmd_power(ctx, s, me)
          v = current(ctx, s, me)
          if ctx.argv.size >= 2
            s.allocate(me, v, ctx.arg(0).downcase, ctx.arg(1).to_f)
          elsif !ctx.argv.empty?
            ctx.usage!
          end
          ctx.fail!("#{v.name} has no power allocation.") if s.channels(v).empty?
          ctx.reply("Power: #{s.allocation(v).map { |c, n| "#{c} #{n.round}%" }.join(', ')} (balance #{(s.power_balance(v) * 100).round}%).")
        end

        def cmd_tow(ctx, s, me)
          ctx.require_args!
          v = controlled(ctx, s, me)
          if %w[release off stop].include?(ctx.arg(0).downcase)
            t = s.towed(v) or ctx.fail!("You aren't towing anything.")
            s.untow(v)
            return ctx.reply("You release #{t.pn}.")
          end
          other = find(ctx, s, me, ctx.argv)
          s.tow(me, v, other)
        end

        def cmd_park(ctx, s, me)
          if %w[out unpark retrieve].include?(ctx.arg(0).to_s.downcase)
            words = ctx.argv[1..]
            v = words.empty? ? s.vehicles.find { |x| x.room.equal?(me.room) && s.parked?(x) && s.allowed?(me, x, "drive") } : find(ctx, s, me, words)
            ctx.fail!("You have nothing parked here.") unless v
            s.unpark(me, v)
            return ctx.reply("You take #{v.name} out.")
          end
          v = ctx.argv.empty? ? current(ctx, s, me) : find(ctx, s, me, ctx.argv)
          s.park(me, v)
          ctx.reply("#{v.name} is stored here.")
        end

        # -- mounts and drones ----------------------------------------------------------------------

        def cmd_tame(ctx, s, me)
          ctx.require_args!
          s.tame(me, find(ctx, s, me, ctx.argv))
        end

        def cmd_feed(ctx, s, me)
          ctx.require_args!(2)
          v = find(ctx, s, me, [ctx.arg(0)])
          s.feed(me, v, my_item(ctx, me, ctx.rest(1)))
        end

        def cmd_order(ctx, s, me)
          ctx.require_args!(2)
          v = find(ctx, s, me, [ctx.arg(0)], need: false) || s.vd_remote_of(me) ||
              s.vehicles.find { |x| x.matches?(ctx.arg(0)) && s.owner?(me, x) } || ctx.fail!("You don't see #{ctx.arg(0)}.")
          what = ctx.arg(1).downcase
          rest = ctx.argv[2..] || []
          target = %w[follow escort pursue].include?(what) ? (rest.empty? ? me : find_actor(ctx, me, rest)) : nil
          rooms = what == "patrol" ? rest.map { |w| ctx.world.room(w) || ctx.world.room(ID.qualify(w.downcase, me.room.area&.key.to_s)) || ctx.fail!("There is no room #{w}.") } : nil
          s.order(me, v, what, target: target, rooms: rooms)
          ctx.reply("#{v.name} acknowledges: #{what}#{target ? " #{target.equal?(me) ? 'you' : target.name}" : ''}.")
        end

        def cmd_remote(ctx, s, me)
          ctx.require_args!
          if %w[release off stop].include?(ctx.arg(0).downcase)
            v = s.release_remote(me) or ctx.fail!("You aren't operating anything remotely.")
            return ctx.reply("You release #{v.name}.")
          end
          v = s.vehicles.find { |x| x.matches?(ctx.args) && s.allowed?(me, x, "drive") } || ctx.fail!("You have no #{ctx.args} to operate.")
          s.remote_control(me, v)
        end

        def cmd_construct(ctx, s, me)
          ctx.require_args!
          case ctx.arg(0).downcase
          when "continue" then s.continue_project(me)
          when "cancel", "stop" then s.cancel_project(me)
          when "status"
            p = s.active_project(me) or return ctx.reply("You aren't building anything.")
            bp = s.blueprint(p["bp"])
            ctx.reply("#{bp&.name || p['bp']}: stage #{p['stage'].to_i + 1} of #{bp ? s.stages_of(bp).size : '?'} (#{p['state']}).")
          when "list"
            bps = s.defs.all(:blueprint).values.select { |b| s.unmet(me, nil, b["requires"]).nil? }
            ctx.reply(bps.empty? ? "You know no blueprints." : bps.map { |b| "  #{b.id.ljust(20)} #{b.name}" }.join("\n"))
          else s.start_project(me, ctx.arg(0).downcase)
          end
        end

        # -- staff --------------------------------------------------------------------------------------

        def staff(ctx)
          s = sys(ctx)
          me = ctx.actor
          find = ->(id) { s.vehicle(id.to_s) || s.vehicles.find { |x| x.matches?(id.to_s) } || ctx.fail!("No vehicle #{id}.") }
          # (a player's vehicle: admins; any other: its area's builders; see StaffAccess)
          v = ->(id) { find.(id).tap { |x| StaffAccess.vehicle!(ctx, x) } }
          sub = ctx.arg(0)&.downcase
          ctx.require!("admin") if [nil, "list", "owner"].include?(sub) # (every vehicle and its owner; ownership: admins, as in the Studio)
          case sub
          when nil, "list"
            ctx.reply(s.vehicles.first(100).map { |x| format("  %-14s %-26s %-24s %s", x.id, x.name, x.room&.id, s.owner_name(x)) }
                      .unshift("#{s.count} vehicle#{'s' unless s.count == 1}").join("\n"))
          when "show" then ctx.reply("#{s.status_text(v.(ctx.arg(1)), nil)}\n#{s.diagnostics_text(v.(ctx.arg(1)))}")
          when "spawn"
            # 1.0.0: both the prototype's own area and the room's (as 'spawn'): a builder can't copy another
            # area's vehicle into theirs, nor put their own into someone else's
            ctx.fail!("Usage: vehicleadmin spawn <prototype>") if ctx.arg(1).to_s.empty?
            proto = ctx.world.prototype(ID.qualify(ctx.arg(1).to_s, me.room&.area&.key || "limbo")) or ctx.fail!("No such prototype '#{ctx.arg(1)}'.")
            ctx.fail!("#{proto.id} is not a vehicle or mount.") unless proto.data.is_a?(Hash) && proto.data["vehicle"].is_a?(Hash)
            ctx.fail!("You don't build the area of #{proto.id} (#{proto.area_key}).") unless StaffAccess.can_build_area?(ctx, ctx.world.areas[proto.area_key])
            ctx.fail!("You don't build this area.") unless StaffAccess.can_build_area?(ctx, me.room&.area)
            x = ctx.world.spawn(proto.id, into: me.room, spawned_by: "staff:#{me.name}")
            s.prepare(x)
            Log.audit("VEHICLE spawn #{x.id} by #{me.name}")
            ctx.reply("Spawned #{x.name} (#{x.id}).")
          when "owner"
            x = v.(ctx.arg(1))
            # a pledged vehicle changes owner only with an explicit, audited override
            force = ctx.arg(3).to_s.downcase == "override"
            if (l = s.lien(x)) && !force
              ctx.fail!("#{x.name} is pledged as collateral (#{l['for']}). Add 'override' to take it from the loan anyway (audited).")
            end
            if ctx.arg(2).to_s.downcase == "none"
              s.clear_owner(x, by: me, force: force)
            else
              s.set_owner(x, ctx.world.character(ctx.arg(2).to_s.downcase) || (ctx.arg(2).to_s.include?(":") ? ctx.arg(2).to_s : "c:#{ctx.arg(2).to_s.downcase}"), by: me, force: force)
            end
            Log.audit("VEHICLE owner #{x.id} -> #{ctx.arg(2)} by #{me.name}")
            ctx.reply("#{x.name}: owner #{s.owner_name(x)}.")
          when "repair"
            x = v.(ctx.arg(1))
            s.staff_restore(x, by: me)
            Log.audit("VEHICLE restore #{x.id} by #{me.name}")
            ctx.reply("#{x.name} is restored.")
          when "wreck"
            x = v.(ctx.arg(1))
            s.wreck!(x, by: me)
            Log.audit("VEHICLE wreck #{x.id} by #{me.name}")
          when "destroy"
            x = v.(ctx.arg(1))
            StaffAccess.destroy!(ctx, x, x.name) # (with whoever and whatever is aboard)
            Log.audit("VEHICLE destroy #{x.id} by #{me.name}")
            ctx.world.destroy(x)
            ctx.reply("Destroyed.")
          when "power"
            x = v.(ctx.arg(1))
            ctx.arg(2) == "off" ? s.power_off(x, by: me) : s.power_on(x, by: me)
            ctx.reply("#{x.name}: #{s.powered?(x) ? 'on' : 'off'}.")
          when "stats" then ctx.reply(s.summary.map { |k, val| "  #{k}: #{val}" }.join("\n"))
          else ctx.usage!
          end
        rescue ValidationError, RPG::InsufficientResource => e
          ctx.fail!(e.message)
        end
      end
    end
  end
end
