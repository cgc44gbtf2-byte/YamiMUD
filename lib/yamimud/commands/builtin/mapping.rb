# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Maps, time and weather for players; environment control for builders.
      module Mapping
        module_function

        def register(r)
          r.register("map", category: "information",
                            usage: "map [radius] | map floor <+n|-n> | map area [area] [z]",
                            help: "Show a map of your surroundings (rooms you have explored).") do |ctx|
            room = ctx.room or ctx.fail!("You are nowhere.")
            ctx.fail!("You cannot make out a map here.") if room.flag?("no_map") && !ctx.builder?
            renderer = YamiMUD::Mapping::Renderer.new(ctx.world)
            case ctx.arg(0)&.downcase
            when "floor"
              floor = Integer(ctx.arg(1).to_s, exception: false) or ctx.usage!
              ctx.reply(renderer.local_map(room, viewer: ctx.actor, floor: floor, builder: ctx.builder?))
            when "area"
              ctx.require!("build")
              area = ctx.arg(1) ? ctx.world.areas[ctx.arg(1).downcase] : room.area
              ctx.fail!("No such area.") unless area
              ctx.reply(renderer.area_map(area, z: Integer(ctx.arg(2).to_s, exception: false) || 0))
            when nil
              ctx.reply(renderer.local_map(room, viewer: ctx.actor, builder: ctx.builder?))
            else
              radius = Integer(ctx.arg(0), exception: false) or ctx.usage!
              ctx.reply(renderer.local_map(room, viewer: ctx.actor, radius: radius, builder: ctx.builder?))
            end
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
