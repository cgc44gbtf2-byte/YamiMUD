# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Resource extraction (docs/EXTRACTION.md#commands): resources,
      # extract, extraction, stop, machine, `inspect deposit`, and for staff
      # `deposit`. Activity commands (mine, fish, gather, survey...) come
      # from content (extraction_activity command:) and are registered by
      # the extraction system itself. Names and extra aliases are config
      # (extraction.commands, extraction.aliases). Every check is the
      # extraction system's own: these commands only parse and show.
      module ExtractionCommands
        module_function

        DEFAULTS = { "resources" => %w[resource-deposits], "extract" => [], "extraction" => [], "stop" => [], "machine" => %w[machines],
                     "deposit" => [] }.freeze
        # (the staff command: `deposit` is the economy's bank deposit)
        STAFF_DEFAULT = "depositadmin"

        def register(r, config = {})
          names = DEFAULTS.keys.to_h { |k| [k, (config.dig("commands", k) || k).to_s] }
          # (the deposits command; `resources` itself is the RPG resources
          # command, which it shares: 'resources here' and its words come here)
          names["resources"] = (config.dig("commands", "resources") || "deposits").to_s
          names["deposit"] = (config.dig("commands", "deposit") || STAFF_DEFAULT).to_s
          al = ->(k) { (DEFAULTS[k] + Array(config.dig("aliases", k))).map(&:to_s).uniq }
          @names = names
          r.register(names["resources"], aliases: al.("resources"), priority: 0, category: "extraction",
                                         usage: "#{names['resources']} [inspect <deposit> | share <deposit> | study <item>]",
                                         help: "The resource deposits you know of here and how much they hold; 'inspect <deposit>' for one; " \
                                               "'share <deposit>' tells your party where it is; 'study <map>' learns what a map or report shows.") { |ctx| resources(ctx) }
          r.register(names["extract"], aliases: al.("extract"), priority: 0, abbrev: false, category: "extraction",
                                       usage: "#{names['extract']} <deposit> [with <activity>] [x<times>]",
                                       help: "Take resources from a deposit here with whatever activity suits it.") { |ctx| extract(ctx) }
          r.register(names["extraction"], aliases: al.("extraction"), priority: 0, category: "extraction",
                                          usage: "#{names['extraction']} [status | stop]",
                                          help: "What you are extracting, and how long until the next result; 'extraction stop' stops.") { |ctx| status(ctx) }
          shared_res = r.find("resources")
          if shared_res && names["resources"] != "resources"
            r.register("resources", aliases: shared_res.aliases, priority: shared_res.priority, category: shared_res.category,
                                    capability: shared_res.capability, usage: "#{shared_res.usage} | resources here",
                                    help: "#{shared_res.help} 'resources here' lists the resource deposits here (#{names['resources']}).") do |ctx|
              shared_resources(ctx, shared_res)
            end
          end
          shared_stop = r.find(names["stop"])
          r.register(names["stop"], aliases: al.("stop"), priority: -10, abbrev: false, category: "extraction", usage: "#{names['stop']} [extraction]",
                                    help: "Stop extracting.#{shared_stop ? " Anything else goes to '#{shared_stop.usage || shared_stop.name}'." : ''}") do |ctx|
            stop(ctx, shared_stop)
          end
          shared_inspect = r.find("inspect")
          if shared_inspect
            r.register("inspect", aliases: shared_inspect.aliases, priority: shared_inspect.priority, category: shared_inspect.category,
                                  usage: "#{shared_inspect.usage} | inspect deposit <deposit>",
                                  help: "#{shared_inspect.help} 'inspect deposit <deposit>' looks at a resource deposit.") do |ctx|
              inspect(ctx, shared_inspect)
            end
          end
          r.register(names["machine"], aliases: al.("machine"), priority: 0, abbrev: false, category: "extraction",
                                       usage: "#{names['machine']} <install|start|stop|refuel|repair|collect|status|uninstall> <machine> [deposit]",
                                       help: "Run an extraction machine: install it on a deposit here, start and stop it, refuel and repair it, " \
                                             "collect what it has taken.") { |ctx| machine(ctx) }
          r.register(names["deposit"], aliases: al.("deposit"), priority: 0, abbrev: false, category: "staff", capability: "admin",
                                       usage: "#{names['deposit']} <list [area]|info <id>|set <id> <n>|reset|refill|exhaust|clear <id>|reveal <id> <player>|log>",
                                       help: "Deposits as staff: exact amounts and state, and changes (each one logged).") { |ctx| deposit(ctx) }
        end

        def cmd_name(k) = (@names || {})[k] || k

        def sys(ctx)
          s = ctx.engine.extraction
          ctx.fail!("There is nothing to extract in this world.") unless s.active?
          s
        end

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def show(ctx, text) = ctx.reply(ctx.engine.presentation.paged(ctx.session || ctx.actor, text))

        # "vein x3" -> ["vein", 3]
        def times(words)
          w = words.to_s.strip
          n = nil
          if (m = w.match(/\s*\bx(\d{1,4})\z/i))
            n = m[1].to_i
            w = w[0, m.begin(0)].strip
          end
          [w, n]
        end

        def item_near(ctx, word)
          found = Targeting.find(ctx.actor.contents, word)
          found || (ctx.room && Targeting.find(ctx.room.contents.reject { |e| e.equal?(ctx.actor) }, word))
        end

        def deposit_here!(ctx, s, word)
          list = s.visible_deposits(ctx.actor)
          w = word.to_s.strip.downcase
          ctx.fail!("Which deposit?") if w.empty?
          dep = list.find { |d| d.name.downcase == w || d.id == w } ||
                list.find { |d| d.name.downcase.split(/\s+/).any? { |p| p.start_with?(w) } || d["type"].to_s == w }
          ctx.fail!("There is no #{w} here.") unless dep
          dep
        end

        # -- players ----------------------------------------------------------------------------------

        def resources(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.argv
          guarded(ctx) do
            case w.first.to_s.downcase
            when "", "here", "list" then show(ctx, s.view_resources(ctx.session || me, me))
            when "inspect", "look", "info" then show(ctx, s.view_deposit(ctx.session || me, me, deposit_here!(ctx, s, w.drop(1).join(" "))))
            when "share"
              dep = deposit_here!(ctx, s, w.drop(1).join(" "))
              n = s.share(me, dep)
              ctx.reply(n.zero? ? "Your party already knows of #{dep.name}." : "You tell your party where to find #{dep.name}.")
            when "study", "read"
              item = item_near(ctx, w.drop(1).join(" ")) or ctx.fail!("You don't see that.")
              found = s.study(me, item)
              ctx.reply(found.empty? ? "You learn nothing new from #{item.name}." : "From #{item.name} you learn of: #{found.map(&:name).join(', ')}.")
            else show(ctx, s.view_deposit(ctx.session || me, me, deposit_here!(ctx, s, w.join(" "))))
            end
          end
        end

        RESOURCE_WORDS = %w[here deposits deposit inspect share study].freeze

        def shared_resources(ctx, shared)
          s = ctx.engine.extraction
          w = ctx.argv.first.to_s.downcase
          return shared.call(ctx) unless s.active? && RESOURCE_WORDS.include?(w)

          ctx.argv.shift if %w[deposits deposit here].include?(w) && ctx.argv.size > 1 && w != "here"
          resources(ctx)
        end

        def extract(ctx)
          s = sys(ctx)
          ctx.require_args!
          words, n = times(ctx.args)
          act = nil
          if (m = words.match(/\A(.*?)\s+with\s+(.+)\z/i))
            words = m[1]
            act = s.activity!(m[2])
          end
          guarded(ctx) do
            act ||= s.defs.all(:activity).values.find do |a|
              a["mode"] == "extract" && YamiMUD.best_effort("extraction: pick") { s.pick_deposit(ctx.actor, a, words) }
            rescue ValidationError
              false
            end
            ctx.fail!("You can't extract anything like that here.") unless act
            s.begin_activity(ctx.actor, act, words, cycles: n)
          end
        end

        # An activity command (from content): the first of its activities
        # that fits what is here; else the command it shares its name with.
        def activity(ctx, name, shared)
          s = ctx.engine.extraction
          return shared.call(ctx) if shared && !s.active?

          s = sys(ctx)
          words, n = times(ctx.args)
          acts = s.activities_for_command(name)
          acts = s.activities_for_command(ctx.verb.to_s.downcase) if acts.empty?
          first_error = nil
          acts.each do |act|
            begin
              s.begin_activity(ctx.actor, act, words, cycles: n)
              return
            rescue ValidationError => e
              first_error ||= e.message
              next if %w[extract restore].include?(act["mode"]) && e.message.start_with?("There is no", "There is nothing here")

              ctx.fail!(e.message)
            end
          end
          return shared.call(ctx) if shared

          ctx.fail!(first_error || "You can't do that here.")
        end

        def status(ctx)
          s = sys(ctx)
          if ctx.argv.first.to_s.casecmp?("stop")
            ctx.fail!("You aren't working anything.") unless s.busy?(ctx.actor)
            return s.stop_project(ctx.actor)
          end
          show(ctx, s.view_status(ctx.session || ctx.actor, ctx.actor))
        end

        def stop(ctx, shared)
          s = ctx.engine.extraction
          return s.stop_project(ctx.actor) if s.active? && s.busy?(ctx.actor)
          return shared.call(ctx) if shared

          ctx.fail!("You aren't doing anything to stop.")
        end

        def inspect(ctx, shared)
          s = ctx.engine.extraction
          w = ctx.argv
          if s.active? && %w[deposit deposits].include?(w.first.to_s.downcase)
            return guarded(ctx) { show(ctx, s.view_deposit(ctx.session || ctx.actor, ctx.actor, deposit_here!(ctx, s, w.drop(1).join(' ')))) }
          end

          shared.call(ctx)
        end

        def machine(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.argv
          sub = w.first.to_s.downcase
          ctx.fail!("Usage: #{cmd_name('machine')} <install|start|stop|refuel|repair|collect|status|uninstall> <machine> [deposit]") if w.size < 2
          rest = w.drop(1)
          dep_words = ""
          if (i = rest.index { |x| x.casecmp?("on") })
            dep_words = rest[(i + 1)..].join(" ")
            rest = rest[0...i]
          end
          item = item_near(ctx, rest.join(" ")) or ctx.fail!("You don't see that.")
          guarded(ctx) do
            case sub
            when "install"
              dep = s.install_machine(me, item, dep_words)
              ctx.reply("You install #{item.name} on #{dep.name}.")
            when "uninstall", "remove"
              s.uninstall_machine(me, item)
              ctx.reply("You take #{item.name} off its deposit.")
            when "start", "on"
              s.start_machine(me, item)
              ctx.reply("#{item.name.sub(/\A./, &:upcase)} starts up.")
            when "stop", "off"
              s.stop_machine(me, item)
              ctx.reply("#{item.name.sub(/\A./, &:upcase)} stops.")
            when "refuel", "fuel" then ctx.reply("You add #{s.refuel_machine(me, item)} fuel to #{item.name}.")
            when "repair"
              s.repair_machine(me, item)
              ctx.reply("You repair #{item.name}.")
            when "collect", "empty"
              n = s.collect_machine(me, item)
              ctx.reply("You collect #{n} from #{item.name}.")
            when "status", "look" then show(ctx, s.view_machine(ctx.session || me, item))
            else ctx.fail!("#{cmd_name('machine')} install|start|stop|refuel|repair|collect|status|uninstall")
            end
          end
        end

        # -- staff --------------------------------------------------------------------------------

        def deposit(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.argv
          f = s.fmt_for(ctx.session || me)
          guarded(ctx) do
            case w.first.to_s.downcase
            when "", "list"
              rows = s.monitor(area: w[1]).first(200).map do |d|
                [d["id"], d["name"], d["place"], "#{d['quantity']}/#{d['capacity']}", d["regen"], d["working"].to_s]
              end
              show(ctx, [f.header("Deposits"), f.table(rows, headers: %w[Id Name Where Amount Regrowth Working])].join("\n"))
            when "info"
              dep = s.deposit_by_id(w[1]) or ctx.fail!("No deposit #{w[1]}.")
              show(ctx, s.view_deposit(ctx.session || me, me, dep, staff: true))
            when "set", "reset", "refill", "exhaust", "clear"
              action = w.first.downcase == "clear" ? "clear_effects" : w.first.downcase
              dep = s.admin(me.name, w[1], action, w[2])
              ctx.reply("#{dep.name}: #{action.tr('_', ' ')} done (#{dep.remaining.round(2)} of #{dep.capacity.round(2)}).")
            when "reveal"
              dep = s.deposit_by_id(w[1]) or ctx.fail!("No deposit #{w[1]}.")
              who = ctx.engine.world.character(w[2].to_s) or ctx.fail!("No one called #{w[2]} is here.")
              s.reveal(who, dep, by: "staff")
              s.log(me.name, "reveal", deposit: dep.id, why: who.name)
              ctx.reply("#{who.name} now knows of #{dep.name}.")
            when "log"
              rows = s.admin_log((w[1] || 30).to_i).map { |e| [s.now.then { Time.at(e['t']).utc.strftime('%Y-%m-%d %H:%M') }, e["by"], e["action"], e["deposit"].to_s, e["why"].to_s] }
              ctx.reply(rows.empty? ? "Nothing logged." : [f.header("Deposit log"), f.table(rows, headers: %w[When By Action Deposit Why])].join("\n"))
            else ctx.fail!("deposit list [area]|info <id>|set <id> <n>|reset|refill|exhaust|clear <id>|reveal <id> <player>|log")
            end
          end
        end
      end
    end
  end
end
