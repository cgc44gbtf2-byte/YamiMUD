# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Maps, time and weather for players; environment control for builders.
      module Mapping
        module_function

        SUBCOMMANDS = {
          "area" => :show_area, "world" => :show_world, "floor" => :show_floor, "layer" => :show_layer, "find" => :find, "search" => :find,
          "legend" => :legend, "key" => :legend, "markers" => :markers, "marks" => :markers, "mark" => :mark, "unmark" => :unmark, "note" => :note, "notes" => :bookmarks,
          "bookmark" => :bookmark, "unbookmark" => :unbookmark, "bookmarks" => :bookmarks, "transport" => :transport, "share" => :share, "unshare" => :unshare,
          "compact" => :style, "expanded" => :style, "text" => :style
        }.freeze

        # The words after the first n, as typed.
        def rest(ctx, n) = ctx.args.to_s.strip.split(/\s+/, n + 1)[n].to_s

        def around(ctx, radius: nil, floor: 0, style: nil)
          ctx.fail!("You cannot make out a map here.") if ctx.room.flag?("no_map") && !ctx.builder?
          ctx.reply(ctx.engine.mapping.around_text(ctx.actor, radius: radius, floor: floor, builder: ctx.builder?, style: style))
        end

        def style(ctx, _m, _rest)
          s = ctx.arg(0).downcase
          ctx.actor.set_setting("map_style", s)
          around(ctx, style: s)
        end

        # A relative floor (+1, -1) of the map around you, or one by its number.
        def show_floor(ctx, m, text)
          n = Integer(text, exception: false) or ctx.fail!("Which floor? 'map floor +1' is the one above you, 'map floor 0' the ground floor.")
          return around(ctx, floor: n) if text.match?(/\A[+-]/) || m.place_of(ctx.room).nil?

          ctx.reply(m.area_text(ctx.actor, ctx.room.area, z: n))
        end

        # Builders see whole areas (and may name a floor); players what they know.
        def show_area(ctx, m, text)
          words = text.split
          z = words.size > 1 || words.first&.match?(/\A-?\d+\z/) ? Integer(words.last, exception: false) : nil
          words.pop if z
          key = words.join(" ")
          area = if key.empty? then ctx.room.area
                 elsif ctx.builder? && ctx.world.areas[key.downcase] then ctx.world.areas[key.downcase]
                 else m.area_named(ctx.actor, key)
                 end
          ctx.fail!("You do not know an area called #{key}. 'map world' lists those you know.") unless area
          return ctx.reply(YamiMUD::Mapping::Renderer.new(ctx.world, places: m).area_map(area, z: z || 0)) if ctx.builder?

          ctx.reply(m.area_text(ctx.actor, area, z: z))
        end

        def show_world(ctx, m, _) = ctx.reply(m.world_text(ctx.actor))

        def show_layer(ctx, m, text)
          here = m.known_in(ctx.actor, ctx.room.area).map { |r| m.layer_id(r) }.uniq
          names = here.map { |id| m.layer(id).name }
          ctx.fail!("Which layer? You know of these here: #{names.join(', ')}.") if text.empty?
          w = text.downcase
          id = here.find { |i| i == w.tr(" ", "_") || m.layer(i).name.downcase == w } || here.find { |i| m.layer(i).name.downcase.include?(w) || i.include?(w) }
          ctx.fail!("You know nothing on that layer in this area. You know of: #{names.join(', ')}.") unless id
          ctx.reply(m.area_text(ctx.actor, ctx.room.area, only: ->(r) { m.layer_id(r) == id }, title: "#{ctx.room.area.name}: #{m.layer(id).name}"))
        end

        def find(ctx, m, text)
          ctx.fail!("Find what? 'map find bank'") if text.empty?
          ctx.reply(m.found_text(ctx.actor, text))
        end

        def legend(ctx, m, _) = ctx.reply(m.legend_text(ctx.actor))
        def markers(ctx, m, text) = ctx.reply(m.markers_text(ctx.actor, all: text.downcase == "all"))
        def bookmarks(ctx, m, _) = ctx.reply(m.bookmarks_text(ctx.actor))
        def transport(ctx, m, _) = ctx.reply(m.services_text(ctx.actor))

        # map mark <name> [kind] [at <place>]: a last word that is a kind of
        # marker is its kind; the place is where you are unless you name one.
        def mark(ctx, m, text)
          ctx.fail!("What do you want to call it? 'map mark old camp'") if text.empty?
          room = ctx.room
          if (at = text.match(/\A(.+?)\s+at\s+(#\d+|".+")\z/i))
            text = at[1]
            room = m.place!(ctx.actor, at[2].delete('"')).room
          end
          words = text.split
          kind = words.size > 1 && m.defs.get("map_marker_type", words.last.downcase) ? words.pop.downcase : nil
          name = m.mark!(ctx.actor, words.join(" "), room, kind: kind)
          ctx.reply("You mark #{room.equal?(ctx.room) ? 'this place' : m.label(ctx.actor, room)} on your map as #{name}#{" (#{m.marker_name(kind).downcase})" if kind}. 'travel #{name.downcase}' brings you back.")
        end

        def unmark(ctx, m, text)
          ctx.fail!("Which marker? 'map markers' lists yours.") if text.empty?
          ctx.reply("You remove the marker #{m.unmark!(ctx.actor, text)} from your map.")
        end

        # map note <place> <text>: the place is "here", a #number, a name in
        # quotes, or the longest beginning that names one.
        def note(ctx, m, text)
          ctx.fail!("'map note here <text>' keeps a note about this place. 'map note here clear' removes it.") if text.empty?
          room, words = place_and_text(ctx, m, text)
          if words.empty?
            t = m.notes(ctx.actor).find { |r, _| r.equal?(room) }&.last
            return ctx.reply(t ? "Your note about #{m.label(ctx.actor, room)}: #{t}" : "You have no note about #{m.label(ctx.actor, room)}.")
          end
          t = m.note!(ctx.actor, room, words.casecmp?("clear") ? "" : words)
          ctx.reply(t.empty? ? "You remove your note about #{m.label(ctx.actor, room)}." : "You note about #{m.label(ctx.actor, room)}: #{t}")
        end

        def place_and_text(ctx, m, text)
          if (q = text.match(/\A"([^"]+)"\s*(.*)\z/m))
            return [m.place!(ctx.actor, q[1]).room, q[2]]
          end

          words = text.split(/\s+/)
          words.size.downto(1) do |n|
            place = begin
              m.place!(ctx.actor, words.first(n).join(" "))
            rescue ValidationError
              next
            end
            return [place.room, words.drop(n).join(" ")]
          end
          m.place!(ctx.actor, words.first)
        end

        def bookmark(ctx, m, text)
          room = m.place!(ctx.actor, text.empty? ? "here" : text).room
          m.bookmark!(ctx.actor, room)
          ctx.reply("You bookmark #{m.label(ctx.actor, room)}. 'map bookmarks' lists them.")
        end

        def unbookmark(ctx, m, text)
          t = text.empty? ? "here" : text
          room = m.place!(ctx.actor, t.match?(/\A\d+\z/) ? "bookmark #{t}" : t).room
          m.unbookmark!(ctx.actor, room)
          ctx.reply("You take #{m.label(ctx.actor, room)} off your bookmarks.")
        end

        # "map share on" and "off": whether your party sees you on their maps
        # (the party's own privacy setting). "map share <marker>": one of yours.
        def share(ctx, m, text)
          unless text.empty? || %w[on off].include?(text.downcase)
            n = m.share_mark!(ctx.actor, text, true)
            return ctx.reply("Members of your party see your marker #{n} on their maps, if they know the place. 'map unshare #{n.downcase}' ends that.")
          end
          ps = ctx.engine.parties
          member = ps.active? && ps.member_of(ctx.actor) or ctx.fail!("You are in no party. Only party members can see where you are, and only if you let them.")
          case text.downcase
          when "" then nil
          when "on" then member.privacy.delete("location")
          when "off" then member.privacy["location"] = false
          end
          unless text.empty?
            ps.dirty!(ps.party_of(ctx.actor))
          end
          ctx.reply(m.sharing?(ctx.actor) ? "Your party sees where you are on their maps. 'map share off' stops that." : "Your party does not see where you are. 'map share on' lets them.")
        end

        def unshare(ctx, m, text)
          ctx.fail!("Which marker? 'map unshare old camp'") if text.empty?
          ctx.reply("Only you see your marker #{m.share_mark!(ctx.actor, text, false)} now.")
        end

        # -- routes ------------------------------------------------------------------------------

        # "<place> [mode] [pay] [avoid x y]" => [Place, options]
        def destination(ctx, m, text)
          words = text.to_s.strip.split(/\s+/)
          avoid = nil
          if (i = words.index { |w| w.casecmp?("avoid") }) && i.positive?
            avoid = words.drop(i + 1).flat_map { |w| w.downcase.split(",") }
            words = words.first(i)
            ctx.fail!("Avoid what? A terrain, a hazard or 'hostile'.") if avoid.empty?
          end
          mode = nil
          pay = false
          while words.size > 1
            w = words.last.downcase
            if w == "pay" then pay = true
            elsif mode.nil? && YamiMUD::Mapping::Routes::MODE_WORDS.key?(w) then mode = w
            else break
            end
            words.pop
          end
          place = m.place!(ctx.actor, words.join(" "))
          [place, m.route_options(mode: mode || place.mode, avoid: avoid, pay: pay)]
        end

        def preview(ctx, m)
          place, options = destination(ctx, m, ctx.args)
          char = ctx.actor
          m.request_route(char, place.rooms, options) do |route, err|
            next unless char.session

            char.send_text(err ? "{yellow}#{err.message}{x}" : m.route_text(char, route, place.name))
          end
        end

        def save_route(ctx, m)
          ctx.require_args!(3)
          place, options = destination(ctx, m, rest(ctx, 2))
          name = m.save_route!(ctx.actor, ctx.arg(1), place.stops || [place.room], mode: options[:mode])
          ctx.reply("You save the route #{name} to #{place.name}. 'travel #{name.downcase}' takes it.")
        end

        def register(r)
          r.register("map", category: "information",
                            usage: "map [radius | compact | expanded | text] | map area [area] | map world | map floor <n> | map layer <name> | map find <words> | " \
                                   "map legend | map markers [all] | map mark <name> [kind] | map unmark <name> | map note <place> <text> | " \
                                   "map bookmark <place> | map unbookmark <place> | map bookmarks | map transport | map share [on|off|<marker>] | map unshare <marker>",
                            help: "Show a map of your surroundings (rooms you have explored).") do |ctx|
            ctx.room or ctx.fail!("You are nowhere.")
            sub = ctx.arg(0)&.downcase
            name = SUBCOMMANDS[sub]
            if name
              send(name, ctx, ctx.engine.mapping, rest(ctx, 1))
            elsif sub.nil? || Integer(sub, exception: false)
              around(ctx, radius: sub && sub.to_i)
            else
              ctx.usage!
            end
          end

          r.register("route", category: "movement", aliases: %w[directions], abbrev: false,
                              usage: "route <place> [short|safe|fast|economical] [pay] [avoid <terrain or hazard>...] | route save <name> <place> | route list | route forget <name>",
                              help: "Work out the way to a place you know, without going.") do |ctx|
            ctx.require_args!
            sub = ctx.arg(0).downcase
            m = ctx.engine.mapping
            case sub
            when "list" then ctx.reply(m.saved_routes_text(ctx.actor))
            when "save" then save_route(ctx, m)
            when "forget", "delete"
              ctx.require_args!(2)
              ctx.reply("You forget the route #{m.forget_route!(ctx.actor, rest(ctx, 1))}.")
            else preview(ctx, m)
            end
          end

          r.register("travel", category: "movement", aliases: %w[walkto], abbrev: false,
                               usage: "travel <place> [short|safe|fast|economical] [pay] [avoid <terrain or hazard>...] | travel pause | travel resume | travel stop | travel status",
                               help: "Walk to a place you know, room by room, by yourself.") do |ctx|
            m = ctx.engine.mapping
            c = ctx.actor
            sub = ctx.arg(0)&.downcase
            if %w[pause resume stop status].include?(sub) && ctx.argv.size == 1
              case sub
              when "pause" then ctx.reply("You stop on the way to #{m.pause_travel!(c).name}. Type 'travel resume' to go on.")
              when "resume" then m.resume_travel!(c)
              when "stop" then ctx.reply("You give up the journey to #{m.stop_travel!(c).name}.")
              else ctx.reply(m.travel_status(c))
              end
              next
            end
            next ctx.reply(m.travel_status(c)) if sub.nil?

            ctx.fail!("Automatic travel is switched off in this game. 'route' still tells you the way.") if m.config("travel") == false
            place, options = destination(ctx, m, ctx.args)
            m.travel!(c, place.stops || [place.rooms], options, name: place.name)
          end

          r.register("time", category: "information", help: "The time, date and season where you are.") do |ctx|
            env = ctx.engine.environment
            c = env.clock_for(ctx.room)
            lines = ["It is #{c.time_string} (#{c.phase}), #{c.weekday ? "#{c.weekday}, " : ''}#{c.date_string}. Season: #{c.season}."]
            ctx.reply(lines.join("\n"))
          end

          r.register("weather", category: "information", help: "Weather and conditions where you are.") do |ctx|
            env = ctx.engine.environment
            room = ctx.room or ctx.fail!("You are nowhere.")
            ctx.fail!("You are indoors.") if env.env_indoors?(room)
            line = env.sky_line(room) || "Nothing remarkable about the weather here."
            conds = env.conditions(room).keys
            ctx.reply("#{line} It is about #{env.temperature(room).round} degrees.#{" (#{conds.join(', ')})" unless conds.empty?}")
          end

          r.register("envinfo", capability: "build", category: "building", usage: "envinfo [room]",
                                help: "Effective environment of a room: inherited attributes, rules, light, weather.") do |ctx|
            room = ctx.arg(0) ? ctx.world.room(ID.qualify(ctx.arg(0), ctx.room.area.key)) : ctx.room
            ctx.fail!("No such room.") unless room
            env = ctx.engine.environment
            w = ctx.world
            chain = w.zone_chain(room.area).reverse.map { |z| "#{z.level} #{z.key}" } + ["area #{room.area.key}"]
            lines = ["{bwhite}#{room.id}{x} in #{chain.join(' > ')}",
                     "env:          #{w.env(room).inspect}",
                     "terrain:      #{w.terrain_of(room).to_h.except(:definition).compact.inspect}",
                     "rules:        #{w.rules(room).inspect}",
                     "restrictions: #{w.restrictions(room).inspect}",
                     "light #{env.light(room)}, temperature #{env.temperature(room)}, weather #{env.weather(room)} " \
                     "(region #{env.weather_scope(room) || 'none'}), time #{env.clock_for(room).time_string} " \
                     "(#{env.calendar_for(room).id}), conditions #{env.conditions(room).inspect}"]
            ctx.reply(lines.join("\n"))
          end

          r.register("envset", capability: "build", category: "building",
                               usage: "envset <weather <region> <state> | condition <scope> <name> [seconds] | clear <scope> <name> | time [calendar] <hour> [day] [month] [year] | regions>",
                               help: "Change the environment: weather in a region, persistent conditions, the time.") do |ctx|
            env = ctx.engine.environment
            sub = ctx.arg(0)&.downcase or ctx.usage!
            begin
              case sub
              when "regions"
                rows = env.weather_regions.map { |s| e = env.weather_entry(s); [s, e["state"], e["climate"], e["calendar"]] }
                ctx.reply(rows.empty? ? "No weather regions (set a climate on a zone, area or room)." : Views.table(rows, %w[region weather climate calendar]))
              when "weather"
                ctx.require_args!(3)
                env.set_weather(ctx.arg(1), ctx.arg(2).downcase)
                ctx.reply("Weather in #{ctx.arg(1)} is now #{ctx.arg(2)}.")
              when "condition"
                ctx.require_args!(3)
                secs = ctx.arg(3) && Float(ctx.arg(3), exception: false)
                env.set_condition(ctx.arg(1), ctx.arg(2).downcase, true, seconds: secs)
                ctx.reply("Condition #{ctx.arg(2)} set on #{ctx.arg(1)}#{" for #{secs.round}s" if secs}.")
              when "clear"
                ctx.require_args!(3)
                env.clear_condition(ctx.arg(1), ctx.arg(2).downcase) or ctx.fail!("No such condition.")
                ctx.reply("Condition #{ctx.arg(2)} cleared from #{ctx.arg(1)}.")
              when "time"
                ctx.require!("admin")
                nums = ctx.argv.drop(1)
                cal = nums.first&.match?(/\A\d+\z/) ? "default" : nums.shift
                hour, day, month, year = nums.map { |n| Integer(n, exception: false) || ctx.usage! }
                ctx.usage! unless hour
                c = env.set_time(cal || "default", hour: hour, day: day, month: month, year: year)
                ctx.reply("Time is now #{c.time_string}, #{c.date_string} (#{c.season}, #{c.phase}).")
              else ctx.usage!
              end
            rescue ValidationError => e
              ctx.fail!(e.message)
            end
          end

          r.register("wevent", capability: "build", category: "building", usage: "wevent <list|fire <id>>",
                               help: "Scheduled world events: list them or run one now.") do |ctx|
            we = ctx.engine.world_events
            case ctx.arg(0)&.downcase
            when "fire"
              ctx.require!("admin")
              begin
                we.fire(ctx.arg(1).to_s)
              rescue ValidationError => e
                ctx.fail!(e.message)
              end
              ctx.reply("Event #{ctx.arg(1)} fired.")
            else
              rows = we.entries.map { |e| [e.id, e.record["schedule"], e.record["action"], e.scope || "global", we.fired[e.id]] }
              ctx.reply(rows.empty? ? "No world events. Create one with: eedit <id> create" : Views.table(rows, %w[id schedule action scope fired]))
            end
          end
        end
      end
    end
  end
end
