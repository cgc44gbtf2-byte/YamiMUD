# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Conditions, triggers and timers for builders and administrators
      # (docs/CONDITIONS.md, docs/TRIGGERS.md, docs/TIMERS.md). Definitions
      # are records, so drafts, revisions, permissions and the Studio apply
      # to them as to shops and quests; `recedit trigger <id>` edits the same.
      module TriggerCommands
        TRIGGER_USAGE = "trigger [list | show <id> | create <id> <event> <target> | set <id> <field> <value> | add <id> <action> | drop <id> <n> | " \
                        "delete <id> | on <id> | off <id> | test <id> [player] | reset <id> [player] | trace <what> [minutes] | trace stop | log | events | actions]"
        TIMER_USAGE = "timer [list | show <id> | create <id> every|after <seconds> <target> | set <id> <field> <value> | add <id> <action> | " \
                      "drop <id> <n> | delete <id> | start <id> | stop <id> | pause <id> | resume <id> | orphans [clear]]"
        CONDITION_USAGE = "condition [list | show <name> | create <name> <condition> | set <name> <field> <value> | delete <name> | test <condition> [for <player>] | kinds [word]]"

        module_function

        def register(r)
          opts = { capability: "build", category: "building", abbrev: false }
          r.register("trigger", **opts, aliases: %w[triggers], usage: TRIGGER_USAGE,
                                        help: "Things that happen by themselves: when this happens here, if that holds, do these things.") { |ctx| trigger(ctx) }
          r.register("timer", **opts, aliases: %w[timers], usage: TIMER_USAGE,
                                      help: "Timers that outlive the server: what is done again and again, or once after a while.") { |ctx| timer(ctx) }
          r.register("condition", **opts, aliases: %w[conditions], usage: CONDITION_USAGE,
                                          help: "Conditions with a name, and what any condition says about you right now.") { |ctx| condition(ctx) }
        end

        # -- records ---------------------------------------------------------------------------------

        # "town:alarm" is in the area town; "alarm" in the area one stands in
        # (or drafts); "global alarm" and "zone:hills alarm" say where.
        def place(ctx, words)
          if words.first == "global" || words.first.to_s.start_with?("zone:")
            where = words.shift
            id = words.shift
          else
            id = words.shift
            where, id = id.split(":", 2) if id.to_s.include?(":")
          end
          ctx.usage! if id.to_s.empty?
          [where&.downcase, id.to_s.downcase]
        end

        def container(ctx, type, where)
          recs, label, changed = WorldBuilding.record_container(ctx, where, type)
          [(recs[type] ||= {}), label, changed]
        end

        # Changes a record with the block and tells the game. What is wrong
        # with it as a whole is said, and kept: it is work in progress.
        def change(ctx, type, where, id, create: false)
          list, label, changed = container(ctx, type, where)
          ctx.fail!("#{type.capitalize} #{id} already exists in #{label}.") if create && list.key?(id)
          ctx.fail!("There is no #{type} #{id} in #{label}.") unless create || list.key?(id)
          ctx.fail!("Ids are small letters, digits and _.") unless Attributes::ID.match?(id)
          data = (list[id] || { "owner" => ctx.account&.name.to_s.downcase }.reject { |k, v| v.empty? || type == "condition" }).dup
          begin
            data = Records.check(type, yield(data))
          rescue ValidationError => e
            ctx.fail!(e.message.sub(/\A./, &:upcase))
          end
          list[id] = data
          changed.call
          [data, label]
        end

        def delete(ctx, type, where, id)
          list, label, changed = container(ctx, type, where)
          list.delete(id) or ctx.fail!("There is no #{type} #{id} in #{label}.")
          changed.call
          ctx.reply("#{type.capitalize} #{id} is gone from #{label}.")
        end

        def area_key(ctx, where) = where && !%w[global].include?(where) && !where.start_with?("zone:") ? where : (where ? nil : WorldBuilding.current_area_key(ctx))

        # What is still wrong or missing, for the line after a change.
        def verdict(ctx, type, where, data)
          area = area_key(ctx, where)
          case type
          when "trigger" then YamiMUD::Triggers.check(data, area: area)
          when "timer" then YamiMUD::Timers.check(data, area: area)
          when "condition" then Conditions.compile(data["when"].to_s)
          end
          "{green}It is complete.{x}"
        rescue ValidationError => e
          "{yellow}Not yet:{x} #{e.message}"
        end

        FIELDS = { "trigger" => "target on match who if require deny do priority chance cooldown limit per enabled name owner notes",
                   "timer" => "target every after times jitter start if do downtime catch_up enabled name owner notes",
                   "condition" => "when message hidden name notes" }.freeze

        def set_field(ctx, type, words)
          where, id = place(ctx, words)
          field = words.shift&.downcase or ctx.usage!
          ctx.fail!("Its fields are #{FIELDS[type].tr(' ', ', ').gsub(',', ', ').squeeze(' ')}.") unless FIELDS[type].split.include?(field)
          ctx.require!("admin") if field == "owner"
          value = after_words(ctx, field)
          data, label = change(ctx, type, where, id) do |d|
            YamiMUD::Building::Forms.none?(value) ? d.except(field) : d.merge(field => field == "match" ? match(value) : value)
          end
          ctx.reply("#{type.capitalize} #{id} in #{label}: #{field} = #{show_value(data[field])}\n#{verdict(ctx, type, where, data)}")
        end

        # Everything that was typed after the word `word`, spacing kept.
        def after_words(ctx, word) = ctx.args[/\A\S+\s+.*?\b#{Regexp.escape(word)}\b\s*(.*)\z/mi, 1].to_s

        # "state=on verb=pull" or JSON
        def match(text)
          return text if text.strip.start_with?("{")

          text.split(/[\s,]+/).to_h do |pair|
            k, v = pair.split("=", 2)
            raise ValidationError, "match is written as state=on, or several with spaces between" if v.nil?

            [k, { "true" => true, "false" => false }.fetch(v, v)]
          end
        end

        def show_value(v)
          case v
          when nil then "(none)"
          when Array then v.empty? ? "(none)" : "\n" + v.each_with_index.map { |x, i| "  #{i + 1}. #{ANSI.escape(x.to_s)}" }.join("\n")
          when Hash then v.map { |k, x| "#{k}=#{x}" }.join(" ")
          else ANSI.escape(v.to_s)
          end
        end

        def add_action(ctx, type, words)
          where, id = place(ctx, words)
          ctx.usage! if words.empty?
          text = ctx.args[/\A\S+\s+(?:(?:global|zone:\S+)\s+)?\S+\s+(.*)\z/m, 1].to_s
          data, label = change(ctx, type, where, id) { |d| d.merge("do" => Array(d["do"]) + YamiMUD::Triggers::Actions.parse(text, area: :any).map { |h| YamiMUD::Triggers::Actions.write(h) }) }
          ctx.reply("#{type.capitalize} #{id} in #{label} does:#{show_value(data['do'])}\n#{verdict(ctx, type, where, data)}")
        end

        def drop_action(ctx, type, words)
          where, id = place(ctx, words)
          n = words.shift.to_i
          data, label = change(ctx, type, where, id) do |d|
            list = Array(d["do"]).dup
            raise ValidationError, "which one? 1 to #{list.size}" unless n.between?(1, list.size)

            list.delete_at(n - 1)
            d.merge("do" => list)
          end
          ctx.reply("#{type.capitalize} #{id} in #{label} does:#{show_value(data['do'])}\n#{verdict(ctx, type, where, data)}")
        end

        # -- who may see and touch what ------------------------------------------------------------------

        # The area a definition belongs to, if it belongs to one.
        def own_area(ctx, where) = ctx.world.areas[where.to_s]

        def may?(ctx, where)
          return true if ctx.can?("admin")

          kind, key = where.to_s.split(":", 2)
          return (z = ctx.world.geography[key]) ? ctx.world.can_build_zone?(ctx.account, z, ctx.world.geography) : false if kind == "zone"

          (a = own_area(ctx, where)) ? ctx.world.can_build?(ctx.account, a) : false
        end

        def may!(ctx, where) = may?(ctx, where) || ctx.fail!("That is not in an area you build in.")

        def find!(ctx, system, id, what)
          ctx.usage! if id.to_s.empty?
          key = id.include?(":") || ctx.room.nil? ? id.downcase : id.downcase
          t = system.call("#{ctx.room&.area&.key}:#{key}") || system.call(key) or ctx.fail!("There is no #{what} #{id}. ('#{what} list')")
          may!(ctx, t.where)
          t
        end

        def person(ctx, name)
          return ctx.actor if name.nil? || %w[me self].include?(name.downcase)

          ctx.require!("admin")
          ctx.world.players.find { |c| c.name.casecmp?(name) } or ctx.fail!("#{name} is not in the game.")
        end

        # -- trigger --------------------------------------------------------------------------------------------

        def trigger(ctx)
          words = ctx.argv.dup
          sub = words.shift.to_s.downcase
          sys = ctx.engine.triggers
          case sub
          when "", "list" then list_triggers(ctx, sys, words)
          when "events" then ctx.reply(events_text(ctx))
          when "actions" then ctx.reply(actions_text(ctx))
          when "show" then show_trigger(ctx, sys, find!(ctx, sys.method(:find), words.first, "trigger"))
          when "create"
            where, id = place(ctx, words)
            ctx.fail!("trigger create <id> <event> <target>, e.g. trigger create bell after_enter room:#{ctx.room&.id || 'town:gate'}") if words.size < 2
            data, label = change(ctx, "trigger", where, id, create: true) { |d| d.merge("on" => words[0].downcase, "target" => words[1].downcase) }
            ctx.reply("Trigger #{id} is made in #{label}.\n#{verdict(ctx, 'trigger', where, data)}\nGive it something to do: trigger add #{id} message The bell rings.")
          when "set" then set_field(ctx, "trigger", words)
          when "add" then add_action(ctx, "trigger", words)
          when "drop" then drop_action(ctx, "trigger", words)
          when "delete"
            where, id = place(ctx, words)
            delete(ctx, "trigger", where, id)
          when "on", "off"
            t = find!(ctx, sys.method(:find), words.first, "trigger")
            ctx.fail!("It is switched off in its definition: trigger set #{t.id} enabled yes") if sub == "on" && !t.enabled?
            sys.switch(t, sub == "on", by: ctx.account&.name || ctx.actor.name)
            Log.audit("TRIGGER #{t.id} #{sub.upcase} by #{ctx.actor.name}")
            ctx.reply("Trigger #{t.id} is #{sys.on?(t) ? 'on' : 'off'}#{" ({red}#{t.error}{x})" if t.error}.")
          when "test", "preview"
            t = find!(ctx, sys.method(:find), words.first, "trigger")
            who = person(ctx, words[1])
            ctx.reply(["{bwhite}If #{who.name} did it now: #{t.id}{x}", *sys.preview(t, actor: who, room: who.room)].join("\n"))
          when "reset"
            t = find!(ctx, sys.method(:find), words.first, "trigger")
            n = sys.reset!(t, actor: words[1] && person(ctx, words[1]))
            Log.audit("TRIGGER #{t.id} RESET by #{ctx.actor.name}")
            ctx.reply("#{n.zero? ? 'There was nothing to forget' : "Forgotten: #{n} count#{'s' if n > 1}"} (limits and cooldowns of #{t.id}).")
          when "trace" then trace(ctx, sys, words)
          when "log" then trace_log(ctx, sys)
          else ctx.usage!
          end
        end

        def list_triggers(ctx, sys, words)
          filter = words.first.to_s.downcase
          here = ctx.room
          list = sys.all.select { |t| may?(ctx, t.where) }
          list = case filter
                 when "all" then list
                 when "broken" then list.select(&:error)
                 when "off" then list.reject { |t| sys.on?(t) }
                 when "here", ""
                   keys = here ? [YamiMUD::Triggers::Events.room_key(here)] + here.exits.values.map { |x| YamiMUD::Triggers::Events.exit_key(here, x) } + here.contents.flat_map { |e| sys.keys_for(e) } + ["area:#{here.area&.key}"] : []
                   found = list.select { |t| keys.include?(t.target) }
                   filter.empty? && found.empty? ? list : found
                 else
                   target = here && ctx.find_target(words.join(" "))
                   target ? list.select { |t| sys.keys_for(target).include?(t.target) } : list.select { |t| t.where == filter || t.id.include?(filter) || t.target.include?(filter) || t.on == filter }
                 end
          return ctx.reply("No triggers#{" (#{filter})" unless filter.empty?}. 'trigger create <id> <event> <target>' makes one; 'trigger events' and 'trigger actions' list what there is.") if list.empty?

          rows = list.sort_by { |t| [t.target, t.on, -t.priority, t.id] }.first(200).map do |t|
            [t.id, t.on, t.target, t.priority, t.error ? "{red}broken{x}" : (sys.on?(t) ? "on" : "{yellow}off{x}"), t.stats.fired, t.stats.last ? "#{Views.duration(sys.now - t.stats.last)} ago" : "-"]
          end
          ctx.reply(Views.table(rows, %w[id when on order state ran last], viewer: ctx.actor) + (list.size > 200 ? "\n(the first 200 of #{list.size})" : ""))
        end

        def show_trigger(ctx, sys, t)
          s = t.stats
          d = t.data
          line = ->(k, v) { v.nil? || v == "" ? nil : "  #{k.ljust(10)} #{v}" }
          off = sys.off_since(t)
          state = if t.error then "{red}broken: #{t.error}{x}"
                  elsif off then "{yellow}switched off by #{off['by']}{x}"
                  elsif !t.enabled? then "{yellow}off (enabled: no){x}"
                  else "{green}on{x}"
                  end
          out = ["{bwhite}Trigger #{t.id}{x}#{" \"#{d['name']}\"" if d['name']}", line.("state", state), line.("defined in", t.where), line.("owner", t.owner),
                 line.("when", "#{t.on} {dim}(#{YamiMUD::Triggers::Events.help(t.on)}){x}"), line.("on", t.target), line.("match", d["match"] && show_value(d["match"])),
                 line.("for", t.who), line.("if", d["if"] && ANSI.escape(d["if"])), line.("require", d["require"] && ANSI.escape(d["require"])), line.("deny", d["deny"]),
                 line.("order", t.priority), line.("chance", d["chance"] && "#{d['chance']}%"),
                 line.("limits", [(("at most #{d['limit']}") if d["limit"]), (("again after #{Views.duration(d['cooldown'].to_f)}") if d["cooldown"]), (("per #{t.per}") if t.limited?)].compact.join(", "))]
          out << "  does:" << show_value(d["do"].is_a?(Array) ? d["do"].map { |a| a.is_a?(String) ? a : YamiMUD::Triggers::Actions.write(a) } : nil).delete_prefix("\n") unless Array(d["do"]).empty?
          same = sys.on(t.target).select { |x| x.on == t.on }
          out << line.("runs", "#{same.index(t).to_i + 1} of #{same.size} there: #{same.map(&:id).join(', ')}") if same.size > 1
          out << line.("so far", "ran #{s.fired}, refused #{s.refused}, skipped #{s.skipped}, errors #{s.errors}#{", last #{Views.duration(sys.now - s.last)} ago" if s.last}#{", #{s.last_ms.round(2)} ms (most #{s.max_ms.round(2)})" if s.last}")
          out << line.("last error", "#{ANSI.escape(s.last_error['text'])} (incident #{s.last_error['incident']}, #{Views.duration(sys.now - s.last_error['at'])} ago)") if s.last_error
          uses = sys.uses(t)
          out << line.("counted", "#{uses.size} count#{'s' if uses.size != 1} kept") unless uses.empty?
          out << line.("notes", d["notes"])
          ctx.reply(out.compact.join("\n"))
        end

        def events_text(ctx)
          rows = YamiMUD::Triggers::Events::LIST.keys.map { |id| [id, YamiMUD::Triggers::Events.help(id), YamiMUD::Triggers::Events.facts(id).join(" ")] }
          Views.table(rows, ["event", "when", "match"], viewer: ctx.actor) +
            "\nThose that begin with before_ can still be refused (require, deny). Targets: #{YamiMUD::Triggers::TARGETS.map { |t| "#{t}:" }.join(' ')} or area."
        end

        def actions_text(ctx)
          rows = YamiMUD::Triggers::Actions::LIST.values.map { |k| [k.usage, k.help] }
          Views.table(rows, %w[action what], viewer: ctx.actor)
        end

        # -- trace ------------------------------------------------------------------------------------------------

        def trace(ctx, sys, words)
          account = ctx.account&.name.to_s
          what = words.shift.to_s.downcase
          if %w[stop off].include?(what)
            w = sys.unwatch!(account)
            return ctx.reply(w ? "You stop watching (#{w.lines.size} line#{'s' if w.lines.size != 1} seen; they are gone now)." : "You were not watching.")
          end
          if what.empty?
            w = sys.watch_of(account)
            return ctx.reply(w ? "You are watching #{trace_words(w.what)} for another #{Views.duration(w.until - sys.now)}. 'trigger log' shows it, 'trigger trace stop' ends it." : "trigger trace here | me | <id> | <thing> | event <event> | player <name> | all  [minutes]")
          end
          minutes = words.last.to_s.match?(/\A\d+\z/) ? words.pop.to_i : YamiMUD::Triggers::Tracing::DEFAULT_MINUTES
          spec = case what
                 when "here"
                   ctx.fail!("You are nowhere.") unless ctx.room
                   { "keys" => [YamiMUD::Triggers::Events.room_key(ctx.room)] }
                 when "me" then { "actor" => ctx.actor.id }
                 when "player" then { "actor" => person(ctx, words.first || ctx.usage!).id }
                 when "event"
                   ctx.fail!("Which event? ('trigger events')") unless YamiMUD::Triggers::Events.known?(words.first)
                   { "event" => words.first }
                 when "all"
                   ctx.require!("admin")
                   {}
                 else
                   if (t = sys.find("#{ctx.room&.area&.key}:#{what}") || sys.find(what))
                     may!(ctx, t.where)
                     { "trigger" => t.id }
                   else
                     e = ctx.find_target(([what] + words).join(" ")) or ctx.fail!("There is no trigger and nothing here called #{what}.")
                     keys = sys.keys_for(e)
                     ctx.fail!("Nothing can be attached to that.") if keys.empty?
                     { "keys" => keys }
                   end
                 end
          # builders see what happens where they build, and nowhere else
          spec["areas"] = ctx.world.areas.values.select { |a| ctx.world.can_build?(ctx.account, a) }.map(&:key) unless ctx.can?("admin")
          begin
            sys.watch!(account, ctx.session, spec, minutes: minutes)
          rescue ValidationError => e
            ctx.fail!(e.message)
          end
          Log.audit("TRIGGER TRACE #{trace_words(spec)} by #{ctx.actor.name}")
          ctx.reply("You are watching #{trace_words(spec)} for #{minutes.clamp(1, YamiMUD::Triggers::Tracing::MAX_MINUTES)} minutes. 'trigger trace stop' ends it.")
        end

        def trace_words(what)
          words = what.filter_map do |k, v|
            case k
            when "trigger" then "the trigger #{v}"
            when "event" then "every #{v}"
            when "keys" then v.first.to_s.sub(":", " ")
            when "actor" then "what one person sets off"
            end
          end
          words.empty? ? "every trigger" : words.join(", ")
        end

        def trace_log(ctx, sys)
          w = sys.watch_of(ctx.account&.name.to_s) or return ctx.reply("You are not watching anything ('trigger trace here').")
          lines = w.lines.last(60).map { |at, text| "{dim}#{Time.at(at).strftime('%H:%M:%S')}{x} #{text}" }
          ctx.reply((["{bwhite}Triggers, as you watched#{" (#{w.dropped} older lines are gone)" if w.dropped.positive?}{x}"] + (lines.empty? ? ["  Nothing yet."] : lines)).join("\n"))
        end

        # -- timer ---------------------------------------------------------------------------------------------------

        def timer(ctx)
          words = ctx.argv.dup
          sub = words.shift.to_s.downcase
          sys = ctx.engine.timers
          case sub
          when "", "list" then list_timers(ctx, sys, words.first.to_s.downcase)
          when "show" then show_timer(ctx, sys, find!(ctx, sys.method(:definition), words.first, "timer"))
          when "create"
            where, id = place(ctx, words)
            ctx.fail!("timer create <id> every|after <seconds> [target], e.g. timer create drip every 60 room:#{ctx.room&.id || 'town:well'}") unless %w[every after].include?(words[0].to_s.downcase) && words[1]
            data, label = change(ctx, "timer", where, id, create: true) do |d|
              d.merge(words[0].downcase => words[1], "target" => words[2]&.downcase || "room:#{ctx.room&.id}")
            end
            ctx.reply("Timer #{id} is made in #{label}.\n#{verdict(ctx, 'timer', where, data)}\nGive it something to do: timer add #{id} message Water drips.")
          when "set" then set_field(ctx, "timer", words)
          when "add" then add_action(ctx, "timer", words)
          when "drop" then drop_action(ctx, "timer", words)
          when "delete"
            where, id = place(ctx, words)
            delete(ctx, "timer", where, id)
          when "start", "stop", "pause", "resume" then run_timer(ctx, sys, sub, words)
          when "orphans"
            ctx.require!("admin")
            list = sys.orphans(fix: words.first == "clear")
            ctx.reply(list.empty? ? "Every timer is on something that is there." : "#{words.first == 'clear' ? 'Taken away' : "On something that is gone ('timer orphans clear' takes them away)"}:\n  #{list.join("\n  ")}")
          else ctx.usage!
          end
        end

        def run_timer(ctx, sys, verb, words)
          t = find!(ctx, sys.method(:definition), words.shift, "timer")
          owner = t.target && !t.each? ? t.target : (words.empty? ? ctx.room : (ctx.find_target(words.join(" ")) || ctx.fail!("You don't see that here.")))
          ok = begin
            verb == "start" ? sys.start_timer(t.id, owner: owner, room: ctx.room) : sys.public_send("#{verb}_timer", t.id, owner: owner)
          rescue ValidationError => e
            ctx.fail!(e.message.sub(/\A./, &:upcase))
          end
          Log.audit("TIMER #{t.id} #{verb.upcase} by #{ctx.actor.name}") if ok
          ctx.reply(ok ? "Timer #{t.id}: #{{ 'start' => 'started', 'stop' => 'ended', 'pause' => 'held', 'resume' => 'goes on' }[verb]}." : "Timer #{t.id} is not #{verb == 'resume' ? 'held' : 'running'} there.")
        end

        def list_timers(ctx, sys, filter)
          defs = sys.definitions.select { |t| may?(ctx, t.where) }
          defs = defs.select { |t| t.where == filter || t.id.include?(filter) || t.target.to_s.include?(filter) } unless filter.empty? || filter == "all"
          return ctx.reply("No timers#{" (#{filter})" unless filter.empty?}. 'timer create <id> every 60 room:<area:key>' makes one.") if defs.empty?

          live = sys.entries.values.group_by { |e| e["id"] }
          rows = defs.sort_by(&:id).first(200).map do |t|
            mine = Array(live[t.id])
            nxt = mine.filter_map { |e| e["at"] }.min
            held = mine.count { |e| e["left"] }
            [t.id, t.target || "-", (t.repeats? ? "every " : "once after ") + Views.duration(t.seconds),
             t.error ? "{red}broken{x}" : (t.enabled? ? "#{mine.count { |e| e['at'] }} running#{", #{held} held" if held.positive?}" : "off"),
             nxt ? "in #{Views.duration([nxt - sys.now, 0].max)}" : "-", mine.sum { |e| e["n"].to_i }]
          end
          ctx.reply(Views.table(rows, %w[id on when state next ran], viewer: ctx.actor))
        end

        def show_timer(ctx, sys, t)
          d = t.data
          line = ->(k, v) { v.nil? || v == "" ? nil : "  #{k.ljust(10)} #{v}" }
          out = ["{bwhite}Timer #{t.id}{x}#{" \"#{d['name']}\"" if d['name']}", (line.("state", "{red}broken: #{t.error}{x}") if t.error), line.("defined in", t.where), line.("owner", t.owner),
                 line.("on", t.target || "whatever starts it"), line.("when", "#{t.repeats? ? 'every' : 'once after'} #{Views.duration(t.seconds)}#{", #{t.times} times" if t.repeats? && t.times.positive?}#{", up to #{d['jitter']} s later" if d['jitter']}"),
                 line.("starts", t.auto? ? "by itself" : "when something starts it"), line.("if", d["if"] && ANSI.escape(d["if"])),
                 line.("downtime", "#{t.downtime} {dim}(#{YamiMUD::Timers::DOWNTIME[t.downtime]}#{" #{t.catch_up}" if t.downtime == 'catch_up'}){x}")]
          out << "  does:" << show_value(Array(d["do"]).map { |a| a.is_a?(String) ? a : YamiMUD::Triggers::Actions.write(a) }).delete_prefix("\n") unless Array(d["do"]).empty?
          mine = sys.entries.select { |_, e| e["id"] == t.id }
          mine.first(20).each do |k, e|
            at = if e["at"] then "next in #{Views.duration([e['at'] - sys.now, 0].max)}"
                 elsif e["left"] then "{yellow}held{x} with #{Views.duration(e['left'])} left#{" (#{e['held']})" if e['held']}"
                 else "ended"
                 end
            err = sys.error_of(k)
            out << line.("·", "#{e['owner']}: #{at}, ran #{e['n']}#{", {red}#{ANSI.escape(err['text'])}{x} (incident #{err['incident']})" if err}")
          end
          out << "  (and #{mine.size - 20} more)" if mine.size > 20
          out << line.("notes", d["notes"])
          ctx.reply(out.compact.join("\n"))
        end

        # -- condition ------------------------------------------------------------------------------------------------

        def condition(ctx)
          words = ctx.argv.dup
          sub = words.shift.to_s.downcase
          sys = ctx.engine.conditions
          case sub
          when "", "list"
            rows = sys.all_named.select { |n| may?(ctx, n.where) || n.where.start_with?("pack") }.sort_by(&:id).map { |n| [n.id, n.where, n.error ? "{red}#{n.error}{x}" : n.compiled.to_s] }
            ctx.reply(rows.empty? ? "No condition has a name yet. 'condition create <name> <condition>' gives one; 'condition kinds' lists what can be asked." : Views.table(rows, %w[name where when], viewer: ctx.actor))
          when "kinds"
            w = words.first.to_s.downcase
            list = Conditions.all_kinds.select { |k| w.empty? || k.id.include?(w) || k.help.downcase.include?(w) }
            ctx.reply(list.empty? ? "Nothing of that sort." : Views.table(list.map { |k| [k.usage, k.help + (k.quiet ? " {dim}(players are not told){x}" : "")] }, %w[condition what], viewer: ctx.actor) +
                      "\nTogether: and, or, not, and brackets. 'and' binds before 'or'.")
          when "show"
            n = sys.find("#{ctx.room&.area&.key}:#{words.first}") || sys.find(words.first.to_s) or ctx.fail!("No condition is called #{words.first}.")
            may!(ctx, n.where) unless n.where.start_with?("pack")
            ctx.reply(["{bwhite}Condition #{n.id}{x} (#{n.where})", n.error ? "  {red}#{n.error}{x}" : "  #{ANSI.escape(n.compiled.to_s)}", ("  says: #{n.message}" if n.message),
                       ("  (players are not told what it asks)" if n.hidden?), *(n.error ? [] : sys.preview(sys.ask("condition:#{n.id}", actor: ctx.actor, room: ctx.room), 1))].compact.join("\n"))
          when "create"
            where, id = place(ctx, words)
            text = ctx.args[/\A\S+\s+(?:(?:global|zone:\S+)\s+)?\S+\s+(.*)\z/m, 1].to_s
            ctx.fail!("condition create <name> <condition>, e.g. condition create trusted flag:sworn or faction:guild>=200") if text.empty?
            data, label = change(ctx, "condition", where, id, create: true) { |d| d.merge("when" => text) }
            ctx.reply("Condition #{id} is made in #{label}: #{ANSI.escape(Conditions.compile(data['when']).to_s)}\nUse it as condition:#{area_key(ctx, where) ? "#{area_key(ctx, where)}:" : ''}#{id}.")
          when "set" then set_field(ctx, "condition", words)
          when "delete"
            where, id = place(ctx, words)
            delete(ctx, "condition", where, id)
          when "test"
            text = ctx.args[/\A\S+\s+(.*)\z/m, 1].to_s
            who = ctx.actor
            if (m = text.match(/\A(.*)\s+for\s+(\w+)\s*\z/m))
              text = m[1]
              who = person(ctx, m[2])
            end
            ctx.usage! if text.strip.empty?
            begin
              c = Conditions.compile(text)
            rescue ValidationError => e
              ctx.fail!(e.message.sub(/\A./, &:upcase))
            end
            r = sys.ask(c, actor: who, room: who.room)
            told = sys.refusal(r)
            ctx.reply(["{bwhite}#{ANSI.escape(c.to_s)}{x}", *sys.preview(r, 1), ("  {dim}a player would read:{x} #{told || "You can't do that."}" unless r.met)].compact.join("\n"))
          else ctx.usage!
          end
        end
      end
    end
  end
end
