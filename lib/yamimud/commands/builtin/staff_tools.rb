# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # (1.0.14) Staff travel and care: 'goto' anything by name, 'where' to
      # find people and things, 'rooms' to search rooms by name, 'restore'
      # to put someone back on their feet. Rooms have no numbers: a search
      # that finds several things numbers them, and 'goto #2' goes to the
      # second. Every list is staff-only, so it may show room ids.
      module StaffTools
        PICKS = {} # actor id => [entity, ...] from the last numbered list
        MAX_LIST = 20
        KINDS = { "room" => :room, "rooms" => :room, "player" => :player, "pc" => :player,
                  "npc" => :npc, "mob" => :npc, "mobile" => :npc, "item" => :item, "object" => :item, "obj" => :item }.freeze

        module_function

        def register(r)
          r.register("goto", capability: "build", category: "building",
                             usage: "goto <room id | room name | player | npc | object | #n> (or goto room|player|npc|item <name>)",
                             help: "Travel to a room, a player, an NPC or an object, found by id or by name; several matches are numbered for 'goto #n'.") do |ctx|
            ctx.require_args!
            dest, label = destination(ctx, ctx.args.to_s.strip)
            next unless dest

            travel(ctx, dest)
            ctx.reply("{dim}(#{label}){x}") if label
          end

          r.register("where", capability: "build", category: "building", usage: "where [name]",
                              help: "Where everyone online is; or every player, NPC and object matching a name, numbered for 'goto #n'.") do |ctx|
            text = ctx.args.to_s.strip
            if text.empty?
              players = ctx.world.players.sort_by(&:name)
              next ctx.reply("Nobody is online.") if players.empty?

              remember(ctx, players)
              rows = players.each_with_index.map { |c, i| "  ##{(i + 1).to_s.ljust(3)}#{c.name.ljust(16)} #{place(c.room)}" }
              next ctx.reply((["{bwhite}Players online{x}"] + rows + ["'goto #n' goes to one."]).join("\n"))
            end
            found = matches(ctx, text, nil, rooms: false)
            ctx.fail!("Nothing called '#{text}' anywhere.") if found.empty?

            ctx.reply(numbered(ctx, found, "Found"))
          end

          r.register("rooms", capability: "build", category: "building", usage: "rooms <words | area key>",
                              help: "Rooms whose name or id contains the words (or every room of an area), numbered for 'goto #n'.") do |ctx|
            ctx.require_args!
            text = ctx.args.to_s.strip.downcase
            area = ctx.world.areas[text]
            list = area ? area.rooms.values.sort_by(&:id) : room_matches(ctx, text)
            ctx.fail!("No room matches '#{text}'.") if list.empty?

            ctx.reply(numbered(ctx, list, area ? "Rooms of #{area.name}" : "Rooms"))
          end

          r.register("restore", capability: "admin", category: "admin", usage: "restore [me | <player> | here | all]",
                                help: "Refill health and every resource, heal injuries, clear combat states and every cooldown, for them and their companions (audited).") do |ctx|
            spec = ctx.args.to_s.strip.downcase
            targets = case spec
                      when "", "me", "self" then [ctx.actor]
                      when "here" then ctx.room.contents.select { |e| e.is_a?(Actor) }
                      when "all" then ctx.world.players.to_a
                      else [ctx.world.character(spec) || ctx.world.players.find { |c| c.name.downcase.start_with?(spec) } ||
                            ctx.find_target(spec) || ctx.fail!("No #{spec} online or here.")]
                      end
            targets = targets.compact.select { |t| t.is_a?(Actor) }
            targets.each { |t| StaffAccess.entity!(ctx, t, t.name) }
            # a player's companions too, so two fighters start a test even
            comps = targets.select { |t| t.is_a?(Character) }.flat_map { |t| Array(YamiMUD.best_effort("restore: companions") { ctx.engine.companions.companions_of(t) }) }
            (targets | comps).each { |t| restore!(ctx, t) }
            Log.audit("RESTORE #{spec.empty? ? 'self' : spec} (#{targets.size}) by #{ctx.account&.name || 'system'} (#{ctx.role})")
            ctx.reply(targets.size == 1 ? "#{targets.first.name} is restored." : "#{targets.size} restored.")
          end
        end

        # -- finding ---------------------------------------------------------------------------------------

        # [room, label] or nil (after replying with a numbered list or failing)
        def destination(ctx, text)
          if (m = text.match(/\A#\s*(\d+)\z/))
            list = Array(PICKS[ctx.actor.id])
            n = m[1].to_i
            # (#0 used to wrap round to the last entry)
            ctx.fail!("No list to choose from: 'where', 'rooms' or 'goto <name>' make one.") if list.empty?
            ctx.fail!("Choose #1 to ##{list.size} from your last list.") unless n.between?(1, list.size)
            e = list[n - 1]
            room = e.is_a?(Room) ? ctx.world.room(e.id) : (live?(ctx, e) ? e.room : nil)
            ctx.fail!("#{e.name} is no longer there.") unless room
            return [room, e.is_a?(Room) ? nil : "to #{e.name}"]
          end
          first, rest = text.split(/\s+/, 2)
          kind = rest && KINDS[first.downcase]
          text = rest if kind
          # an exact room id, then a player by name: no search needed
          if [nil, :room].include?(kind) && (room = ctx.world.room(ID.qualify(text, ctx.room&.area&.key || "limbo")))
            return [room, nil]
          end
          if [nil, :player].include?(kind)
            c = ctx.world.character(text)
            starts = ctx.world.players.select { |p| p.room && p.name.downcase.start_with?(text.downcase) }
            c ||= starts.first if starts.size == 1 # (a player by the start of their name comes first)
            return [c.room, "to #{c.name}"] if c&.room
          end

          found = matches(ctx, text, kind)
          ctx.fail!("Nothing called '#{text}': no room, player, NPC or object. 'rooms <words>' searches rooms.") if found.empty?
          if found.size == 1
            e = found.first
            return [e.is_a?(Room) ? e : e.room, e.is_a?(Room) ? nil : "to #{e.name}"]
          end
          ctx.reply(numbered(ctx, found, "Several match '#{text}'"))
          nil
        end

        # Players, NPCs, objects lying in a room or carried, then rooms. A
        # numbered spec ("2.guard") picks among the NPCs (or objects).
        def matches(ctx, text, kind, rooms: true)
          n, word = Targeting.parse(text)
          word = text.downcase if n == :all
          out = []
          out.concat(ctx.world.players.sort_by(&:name).select { |c| c.room && c.name.downcase.start_with?(word) }) if [nil, :player].include?(kind)
          if [nil, :npc].include?(kind)
            npcs = ctx.world.npcs.select { |m| m.room && staff_match?(m, word) }.sort_by { |m| [m.room.id, m.name] }
            out.concat(n.is_a?(Integer) && n > 1 ? [npcs[n - 1]].compact : npcs)
          end
          if [nil, :item].include?(kind) && (kind || out.empty? || n.is_a?(Integer))
            items = []
            ctx.world.each_item { |i| items << i if i.room && staff_match?(i, word) }
            items.sort_by! { |i| [i.room.id, i.name] }
            out.concat(n.is_a?(Integer) && n > 1 ? [items[n - 1]].compact : items)
          end
          out.concat(room_matches(ctx, word)) if rooms && [nil, :room].include?(kind) && (kind || out.empty?)
          out.uniq
        end

        def room_matches(ctx, text)
          t = text.downcase
          ctx.world.rooms.select { |rm| rm.name.downcase.include?(t) || rm.id.downcase.include?(t) }
             .sort_by { |rm| [rm.name.downcase.start_with?(t) ? 0 : 1, rm.id] }
        end

        def staff_match?(e, word)
          name = e.name.to_s.downcase
          return true if name.include?(word)

          words = word.split
          !words.empty? && words.all? { |w| e.matches?(w) }
        end

        def live?(ctx, e) = ctx.world.find(e.id).equal?(e)

        def remember(ctx, list)
          PICKS.clear if PICKS.size > 500
          PICKS[ctx.actor.id] = list.first(MAX_LIST)
        end

        def numbered(ctx, list, title)
          shown = list.first(MAX_LIST)
          remember(ctx, shown)
          lines = ["{bwhite}#{title}{x} (#{list.size}):"]
          shown.each_with_index do |e, i|
            what = case e
                   when Room then "room"
                   when Character then "player"
                   when Mobile then "npc"
                   else "object"
                   end
            where = e.is_a?(Room) ? "{dim}#{e.id}{x}" : place(e.room) + (e.is_a?(Item) && e.carrier ? " {dim}(carried by #{e.carrier.name}){x}" : "")
            lines << "  ##{(i + 1).to_s.ljust(3)}{dim}#{what.ljust(7)}{x}#{e.name}  #{where}"
          end
          lines << "  ...and #{list.size - shown.size} more: narrow the search." if list.size > shown.size
          lines << "'goto #n' goes to one."
          lines.join("\n")
        end

        def place(room) = room ? "#{room.name} {dim}#{room.id}{x}" : "{dim}nowhere{x}"

        def travel(ctx, dest)
          ctx.room&.broadcast("#{ctx.actor.pn} vanishes.", except: ctx.actor)
          ctx.world.move_actor(ctx.actor, dest, silent: true)
          dest.broadcast("#{ctx.actor.pn} appears.", except: ctx.actor)
          ctx.reply(Views.room(dest, ctx.actor, builder: true))
        end

        # -- restoring -------------------------------------------------------------------------------------

        def restore!(ctx, t)
          eng = ctx.engine
          rpg = eng.rpg
          if rpg.respond_to?(:resources?) && rpg.resources?
            rpg.defs.resource_ids.each do |res|
              max = YamiMUD.best_effort("restore: resource") { rpg.resource_max(t, res) }
              YamiMUD.best_effort("restore: resource") { rpg.set_resource(t, res, max) } if max
            end
          end
          cb = eng.combat
          if cb.respond_to?(:enabled?) && cb.enabled?
            cb.injuries(t).each { |i| cb.treat(t, i["id"], by: ctx.actor) } if t.respond_to?(:combat_data)
            cb.states(t).each_key { |sid| cb.clear_state(t, sid) }
          end
          # every action's and technique's cooldown (saved with the actor,
          # and any carried over in a fight)
          t.combat_data.delete("cd") if t.respond_to?(:combat_data) && t.combat_data.is_a?(Hash)
          t.fighter&.clear_inherited! if t.respond_to?(:fighter)
          # a game's own timers (Ashen Dominion: set powers, companion habits)
          eng.events.publish(:staff_restored, entity: t, by: ctx.actor)
          ctx.world.mark_dirty(t)
          t.send_text("{bgreen}You feel restored.{x}") unless t.equal?(ctx.actor) || !t.respond_to?(:send_text)
        end
      end
    end
  end
end
