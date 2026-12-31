# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Player construction (docs/CONSTRUCTION.md#commands): `build`,
      # `structures`, and for staff `buildadmin`. Names and extra aliases
      # are config (construction.commands, construction.aliases). Every
      # check is the construction system's own: these commands only parse
      # and show.
      module ConstructionCommands
        module_function

        DEFAULTS = { "build" => [], "structures" => %w[structure], "buildadmin" => [] }.freeze

        BUILD_WORDS = %w[blueprints inspect plan start contribute work hire dismiss workers status projects cancel takeover allow disallow upgrade
                         repair reinforce renovate rebuild dismantle claim permissions role invite revoke lock unlock key rekey name
                         describe function door undoor restrict rename supply collect give reclaim].freeze

        def register(r, config = {})
          names = DEFAULTS.keys.to_h { |k| [k, (config.dig("commands", k) || k).to_s] }
          al = ->(k) { (DEFAULTS[k] + Array(config.dig("aliases", k))).map(&:to_s).uniq }
          @names = names
          r.register(names["build"], aliases: al.("build"), priority: 0, category: "construction",
                                     usage: "#{names['build']} [#{BUILD_WORDS.join('|')}] ...",
                                     help: "Construction: blueprints, planning a project where you stand, starting it, contributing materials, " \
                                           "money and work, hiring workers, and looking after what stands: upgrades, repairs, access, " \
                                           "locks and keys, rooms. '#{names['build']}' alone shows what is here and what is yours.") { |ctx| build(ctx) }
          r.register(names["structures"], aliases: al.("structures"), priority: 0, category: "construction",
                                          usage: "#{names['structures']} [here|inspect <structure>]",
                                          help: "Structures: yours, those where you stand, or one in detail.") { |ctx| structures(ctx) }
          r.register(names["buildadmin"], aliases: al.("buildadmin"), priority: 0, abbrev: false, category: "staff", capability: "admin",
                                          usage: "#{names['buildadmin']} <list|projects|validate|audit [n]|complete <project>|cancel <project>|" \
                                                 "remove <structure>|protect <structure>|unprotect <structure>|durability <structure> <n>|" \
                                                 "damage <structure> <n> [type]|owner <structure> <owner>|texts|approve <id>|reject <id>|tick>",
                                          help: "Construction as staff: every structure and project, validation, the audit, finishing or " \
                                                "cancelling projects, removing, protecting and re-owning structures, reviewing room texts " \
                                                "(each change audited).") { |ctx| admin(ctx) }
        end

        def cmd(k) = (@names || {})[k] || k

        def sys(ctx)
          s = ctx.engine.construction
          ctx.fail!("Nothing is built in this world.") unless s.active?
          s
        end

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def show(ctx, text) = ctx.reply(ctx.engine.presentation.paged(ctx.session || ctx.actor, text))

        def online!(ctx, name)
          c = ctx.world.character(name.to_s)
          c&.online? ? c : ctx.fail!("#{name} isn't in the game.")
        end

        def blueprint!(ctx, s, word)
          s.defs.find(:blueprint, word) || ctx.fail!("There is no blueprint called #{word} ('#{cmd('build')} blueprints').")
        end

        # The project named, or the only one here.
        def project!(ctx, s, word, mine: false)
          if word.to_s.strip.empty?
            here = s.projects_at(ctx.room.id)
            here = s.live_projects.select { |p| s.manages_project?(ctx.actor, p) } if here.empty? && mine
            return here.first if here.size == 1

            ctx.fail!(here.empty? ? "No project is under way here ('#{cmd('build')} projects')." : "Which project? (#{here.map { |p| p['id'] }.join(', ')})")
          end
          s.find_project(word, ctx.room) || ctx.fail!("There is no project called #{word}.")
        end

        # The structure named, or the only one here.
        def structure!(ctx, s, word)
          if word.to_s.strip.empty?
            near = s.structures_near(ctx.room)
            return near.first if near.size == 1

            ctx.fail!(near.empty? ? "No structure stands here." : "Which structure? (#{near.map { |x| "#{x['name']} [#{x['id']}]" }.join(', ')})")
          end
          s.find_structure(word, ctx.room) || ctx.fail!("There is no structure called #{word}.")
        end

        # A prototype named by a player: one the stage (or structure) wants, else something they carry.
        def proto!(ctx, s, word, wanted)
          w = word.to_s.downcase
          hit = wanted.find { |ref| ref == w || ref.split(":").last == w.tr(" ", "_") } ||
                wanted.find { |ref| s.proto_name(ref).downcase.include?(w) }
          return hit if hit

          item = Targeting.find(ctx.actor.items, word.to_s)
          item ? item.proto_id : ctx.fail!("You carry no #{word}.")
        end

        # Splits "a b for x as y" style options off a word list.
        def take_opt(words, key)
          i = words.index(key) or return nil
          rest = words[(i + 1)..]
          stop = rest.index { |x| %w[for as to public].include?(x) } || rest.size
          val = rest[0...stop].join(" ")
          words.slice!(i, stop + 1)
          val.empty? ? nil : val
        end

        def build(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.args.to_s.split
          verb = (w.shift || "").downcase
          guarded(ctx) do
            case verb
            when "" then overview(ctx, s)
            when "blueprints", "list"
              cat = w.empty? ? nil : (s.defs.find(:category, w.join(" "))&.id || ctx.fail!("There is no category called #{w.join(' ')}."))
              show(ctx, s.blueprints_text(me, category: cat))
            when "inspect", "info" then show(ctx, s.blueprint_text(me, blueprint!(ctx, s, w.join(" "))))
            when "plan" then plan(ctx, s, w)
            when "start"
              p = project!(ctx, s, w.join(" "), mine: true)
              s.start!(me, p)
              ctx.reply("Work on #{p['name']} begins. ('#{cmd('build')} status' shows what it needs.)")
            when "contribute", "give_materials" then contribute(ctx, s, w)
            when "work"
              p = project!(ctx, s, w.join(" "))
              n = s.work!(me, p)
              done = p["status"] == "completed"
              ctx.reply(done ? "You finish the work: #{p['name']} is complete." : "You work on #{p['name']} (#{n.round(1)}; #{(s.progress_of(p) * 100).round}% built).")
            when "workers"
              list = s.defs.all(:worker).values
              return ctx.reply("Nobody hires out here.") if list.empty?

              show(ctx, (["{bold}Workers for hire{x}"] + list.map do |d|
                wage = (d.dig("wage", "amount") || 0).to_f
                format("  %-22s %-10s %s work an hour%s", d.name, { "npc" => "people", "contractor" => "crew" }.fetch(d["kind"] || "npc", d["kind"].to_s), d["rate"], d["kind"] == "equipment" ? " (needs #{s.proto_name(d['item'])})" : (wage.positive? ? ", #{s.money(s.currency_at(ctx.room, d.dig('wage', 'currency')), wage)} an hour" : ""))
              end).join("\n"))
            when "hire"
              hours = w.last.to_s.match?(/\A\d+(\.\d+)?\z/) ? w.pop.to_f : nil
              # (1.0.37) their whole name too: "build hire shed hired hands"
              n = [3, 2, 1].find { |k| w.size > k && (s.defs.all(:worker).values.any? { |d| d.name.casecmp?(w.last(k).join(" ")) }) } || 1
              wd = s.defs.find(:worker, w.pop(n).join(" ")) or ctx.fail!("Hire whom? ('#{cmd('build')} workers')")
              p = project!(ctx, s, w.join(" "), mine: true)
              e = s.hire!(me, p, wd, hours: hours)
              ctx.reply(e["kind"] == "equipment" ? "You set #{wd.name} to work on #{p['name']}." : "You hire #{wd.name} for #{p['name']}#{e['wage'].to_i.positive? ? " (#{s.money(s.currency_at(ctx.room, wd.dig('wage', 'currency')), e['wage'])})" : ''}.")
            when "dismiss"
              who = w.pop.to_s
              p = project!(ctx, s, w.join(" "), mine: true)
              x = s.dismiss!(me, p, who)
              ctx.reply("#{x['name']} leaves #{p['name']}.")
            when "status"
              p = project!(ctx, s, w.join(" "), mine: true)
              show(ctx, s.project_text(me, p))
            when "projects"
              mine = s.live_projects.select { |p| s.manages_project?(me, p) || p["contrib"].key?(me.id) || p["contributors"].key?(me.id) }
              show(ctx, s.projects_text(mine, "Your projects"))
            when "cancel"
              p = project!(ctx, s, w.join(" "), mine: true)
              s.cancel!(me, p, "cancelled by #{me.name}")
              ctx.reply("#{p['name']} is cancelled. What its unfinished stage held goes back to those who gave it.")
            when "takeover"
              p = project!(ctx, s, w.join(" "), mine: true)
              s.take_over!(me, p)
              ctx.reply("You answer for #{p['name']} now.#{p['status'] == 'completed' ? ' It is complete.' : ''}")
            when "allow", "disallow"
              who = w.pop.to_s
              p = project!(ctx, s, w.join(" "), mine: true)
              if verb == "allow"
                t = online!(ctx, who)
                s.add_contributor!(me, p, t)
                ctx.reply("#{t.name} may contribute to #{p['name']}.")
              else
                cid = p["contributors"].find { |_, n| n.downcase.start_with?(who.downcase) }&.first or ctx.fail!("#{who} isn't a contributor.")
                s.remove_contributor!(me, p, cid)
                ctx.reply("#{who} may no longer contribute to #{p['name']}.")
              end
            when "upgrade"
              st, bp = upgrade_args(ctx, s, w)
              p = s.plan_upgrade!(me, st, bp)
              ctx.reply("You plan to make #{st['name']} #{bp.name} (project #{p['id']}). '#{cmd('build')} start #{p['id']}' begins it.")
            when "rebuild"
              st = structure!(ctx, s, w.join(" "))
              p = s.plan_rebuild!(me, st)
              ctx.reply("You plan to rebuild #{st['name']} (project #{p['id']}). '#{cmd('build')} start #{p['id']}' begins it.")
            when "repair"
              st = structure!(ctx, s, w.join(" "))
              n = s.repair!(me, st)
              ctx.reply("You repair #{st['name']} (+#{n}; #{st['durability']}/#{st['max']}).")
            when "reinforce", "fortify"
              st = structure!(ctx, s, w.join(" "))
              ctx.reply("You reinforce #{st['name']} (now #{s.reinforce!(me, st)} at most).")
            when "renovate"
              st = structure!(ctx, s, w.join(" "))
              s.renovate!(me, st)
              ctx.reply("You renovate #{st['name']}: it is as good as new.")
            when "dismantle", "demolish"
              st = structure!(ctx, s, w.join(" "))
              back = s.dismantle!(me, st)
              ctx.reply("You take down #{st['name']}.#{back.empty? ? '' : " You recover #{s.mats_text(back)}."}")
            when "claim"
              st = structure!(ctx, s, w.join(" "))
              s.claim!(me, st)
              ctx.reply("#{st['name']} is yours now.")
            when "permissions", "access" then permissions(ctx, s, w)
            when "role"
              role = w.pop.to_s
              who = online!(ctx, w.pop.to_s)
              st = structure!(ctx, s, w.join(" "))
              r = s.set_role!(me, st, who, role)
              ctx.reply(r == "none" ? "#{who.name} has no role at #{st['name']} now." : "#{who.name} is a #{r.tr('_', ' ')} of #{st['name']}.")
            when "invite"
              hours = w.last.to_s.match?(/\A\d+(\.\d+)?\z/) ? w.pop.to_f : nil
              who = online!(ctx, w.pop.to_s)
              st = structure!(ctx, s, w.join(" "))
              s.invite!(me, st, who, hours: hours)
              ctx.reply("#{who.name} is a guest at #{st['name']}.")
            when "revoke"
              who = w.pop.to_s
              st = structure!(ctx, s, w.join(" "))
              cid = (st["guests"] || {}).find { |_, g| g["name"].downcase.start_with?(who.downcase) }&.first or ctx.fail!("#{who} isn't a guest there.")
              s.revoke!(me, st, cid)
              ctx.reply("#{who} is no longer a guest at #{st['name']}.")
            when "lock", "unlock"
              st = structure!(ctx, s, w.join(" "))
              s.set_locked!(me, st, verb == "lock")
              ctx.reply("You #{verb} #{st['name']}.")
            when "key"
              st = structure!(ctx, s, w.join(" "))
              k = s.make_key!(me, st)
              ctx.reply("You have #{k.name}.")
            when "rekey"
              st = structure!(ctx, s, w.join(" "))
              s.rekey!(me, st)
              ctx.reply("You change the locks of #{st['name']}: its old keys open nothing.")
            when "name", "describe"
              st = s.structure_at(ctx.room)
              r = s.set_room_text!(me, st, ctx.room, verb == "name" ? "name" : "description", w.join(" "))
              ctx.reply(r == :pending ? "Your text waits for staff to approve it." : "Done.")
            when "function"
              st = s.structure_at(ctx.room)
              fn = s.set_room_function!(me, st, ctx.room, w.join(" "))
              ctx.reply(fn == "none" ? "This room has no particular function now." : "This room is a #{fn.tr('_', ' ')} now.")
            when "door", "undoor"
              st = s.structure_at(ctx.room)
              s.set_door!(me, st, ctx.room, w.shift.to_s, name: w.join(" "), remove: verb == "undoor")
              ctx.reply(verb == "door" ? "You hang a door there." : "You take the door down.")
            when "restrict"
              st = s.structure_at(ctx.room) or ctx.fail!("You aren't in a room of a structure.")
              role = s.set_restricted!(me, st, ctx.room, w.join(" "))
              ctx.reply(%w[none public].include?(role) ? "Anyone who may enter #{st['name']} may come in here." : "This room is kept for #{role.tr('_', ' ')}s.")
            when "rename"
              word = w.shift.to_s
              st = structure!(ctx, s, word)
              s.rename_structure!(me, st, w.join(" "))
              ctx.reply("It is called #{st['name']} now.")
            when "supply"
              qty = w.last.to_s.match?(/\A\d+\z/) ? w.pop.to_i : 1
              item = w.pop.to_s
              st = structure!(ctx, s, w.join(" "))
              bp = s.blueprint_for(st)
              wanted = ((bp&.dig("maintenance", "materials") || {}).keys + (bp&.dig("functions", "production", "inputs") || {}).keys).map(&:to_s)
              ref = proto!(ctx, s, item, wanted)
              n = s.supply!(me, st, ref, qty)
              ctx.reply("You stock #{st['name']} with #{n} x #{s.proto_name(ref)}.")
            when "collect"
              st = structure!(ctx, s, w.join(" "))
              got = s.collect!(me, st)
              ctx.reply("You collect #{s.mats_text(got)} from #{st['name']}.")
            when "give"
              ref = take_opt(w, "to") or ctx.fail!("Give it to whom? (#{cmd('build')} give <structure> to <player|faction:<id>|...>)")
              st = structure!(ctx, s, w.join(" "))
              ref = "c:#{online!(ctx, ref).id}" unless ref.include?(":")
              s.transfer!(me, st, ref)
              ctx.reply("#{st['name']} belongs to #{s.owner_name(ref)} now.")
            when "reclaim"
              got = s.reclaim!(me)
              ctx.reply(got.empty? ? "Nothing is waiting for you." : "You take back #{got.map(&:name).join(', ')}.")
            else ctx.fail!("Usage: #{cmd('build')} [#{BUILD_WORDS.first(12).join('|')}|...] ('help #{cmd('build')}')")
            end
          end
        end

        def overview(ctx, s)
          me = ctx.actor
          out = []
          near = s.structures_near(ctx.room)
          out << s.structures_text(me, near, "Here") unless near.empty?
          here = s.projects_at(ctx.room.id)
          out << s.projects_text(here, "Being built here") unless here.empty?
          mine = s.live_projects.select { |p| s.manages_project?(me, p) } - here
          out << s.projects_text(mine, "Your other projects") unless mine.empty?
          own = s.owned_by("c:#{me.id}") - near
          out << s.structures_text(me, own, "Your structures") unless own.empty?
          out << "Nothing is built or being built here. '#{cmd('build')} blueprints' lists what can be." if out.empty?
          show(ctx, out.join("\n"))
        end

        # build plan <blueprint> [direction] [to <room>] [for <owner>] [public] [as <name>]
        def plan(ctx, s, w)
          name = take_opt(w, "as")
          owner = take_opt(w, "for")
          target = take_opt(w, "to")
          pub = !w.delete("public").nil?
          dir = w.size > 1 && (Directions.standard?(Directions.normalize(w.last)) || Directions::ABBREV.key?(w.last)) ? w.pop : nil
          bp = blueprint!(ctx, s, w.join(" "))
          p = s.plan!(ctx.actor, bp, ctx.room, dir: dir, owner: owner, target: target, public: pub, name: name)
          ctx.reply("You plan #{p['name']}#{p['dir'] ? " to the #{p['dir']}" : ''} (project #{p['id']}#{p['owner'].start_with?('c:') ? '' : ", for #{s.owner_name(p['owner'])}"}). " \
                    "'#{cmd('build')} start #{p['id']}' begins it.")
        end

        # build contribute [<project>] [<material> [qty] | money [amount] | all]
        def contribute(ctx, s, w)
          me = ctx.actor
          p = s.find_project(w.first.to_s, ctx.room) if w.first && (w.first.match?(/\Ap\d+\z/) || s.projects_at(ctx.room.id).size != 1)
          w.shift if p
          p ||= project!(ctx, s, "")
          qty = w.last.to_s.match?(/\A\d+\z/) ? w.pop.to_i : nil
          word = w.join(" ").downcase
          st = s.current_stage(p)
          gave = if word.empty? || word == "all" then s.contribute!(me, p)
                 elsif %w[money coins cash funds].include?(word) then s.contribute!(me, p, money: qty || s.stage_owed(st))
                 else s.contribute!(me, p, proto: proto!(ctx, s, word, st ? (st["materials"] || {}).keys : []), qty: qty)
                 end
          bits = []
          bits << s.mats_text(gave["materials"]) unless gave["materials"].empty?
          bits << s.money(s.currency_at(ctx.room, st&.dig("cost", "currency")), gave["money"]) if gave["money"].positive?
          tail = p["status"] == "completed" ? " #{p['name']} is complete." : ""
          ctx.reply("You give #{bits.join(' and ')} to #{p['name']}.#{tail}")
        end

        def upgrade_args(ctx, s, w)
          near = s.structures_near(ctx.room)
          bp = w.size.positive? ? s.defs.find(:blueprint, w.last) : nil
          if bp && (w.size > 1 || near.size == 1)
            w.pop
          else
            bp = nil
          end
          st = structure!(ctx, s, w.join(" "))
          ups = Array(s.blueprint_for(st)&.[]("upgrades")).filter_map { |id| s.defs.blueprint(id) }
          ctx.fail!("#{st['name']} can't be upgraded.") if ups.empty?
          bp ||= ups.first if ups.size == 1
          ctx.fail!("Upgrade it to which? (#{ups.map(&:id).join(', ')})") unless bp
          [st, bp]
        end

        # build permissions <structure> [<role> <perms|default>]
        def permissions(ctx, s, w)
          if w.size >= 2 && YamiMUD::Construction::ROLES.include?(w[-2].to_s.downcase)
            perms = w.pop
            role = w.pop
            st = structure!(ctx, s, w.join(" "))
            list = s.set_perms!(ctx.actor, st, role, perms == "none" ? [] : perms)
            return ctx.reply("#{role.capitalize}s of #{st['name']} may: #{list.empty? ? 'nothing' : list.join(', ')}.")
          end
          show(ctx, s.permissions_text(structure!(ctx, s, w.join(" "))))
        end

        def structures(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.args.to_s.split
          verb = (w.shift || "").downcase
          guarded(ctx) do
            case verb
            when "", "mine"
              mine = s.owned_by("c:#{me.id}")
              mine += s.structures.select { |st| !mine.include?(st) && s.owners_of(st).any? { |ref| !ref.start_with?("c:") && s.acts_for?(me, ref) } }
              show(ctx, s.structures_text(me, mine, "Your structures"))
            when "here" then show(ctx, s.structures_text(me, s.structures_near(ctx.room), "Here"))
            when "inspect", "info", "show" then show(ctx, s.structure_text(me, structure!(ctx, s, w.join(" "))))
            else show(ctx, s.structure_text(me, structure!(ctx, s, ([verb] + w).join(" "))))
            end
          end
        end

        def admin(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.args.to_s.split
          verb = (w.shift || "list").downcase
          guarded(ctx) do
            case verb
            when "list" then show(ctx, s.structures_text(me, s.structures, "All structures (#{s.made_rooms_total} rooms made)"))
            when "projects" then show(ctx, s.projects_text(s.live_projects, "All projects"))
            when "validate"
              v = s.validate
              show(ctx, v.empty? ? "Construction: no problems." : v.map { |x| "#{x['level']}: #{x['text']}" }.join("\n"))
            when "audit"
              log = s.audit_log((w.first || 30).to_i)
              show(ctx, log.empty? ? "The audit is empty." : log.map { |e| "#{Time.at(e['t']).utc.strftime('%m-%d %H:%M')} #{e['event']} by #{e['by']} #{e.except('t', 'event', 'by').map { |k, x| "#{k}=#{x}" }.join(' ')}" }.join("\n"))
            when "complete"
              p = project!(ctx, s, w.join(" "))
              s.admin_complete!(me, p)
              ctx.reply(p["status"] == "completed" ? "#{p['name']} is complete." : "#{p['name']} is held up: #{p['blocked']}.")
            when "cancel"
              p = project!(ctx, s, w.join(" "))
              s.cancel!(nil, p, "cancelled by #{me.name}")
              s.audit!(:project_cancelled_by_staff, by: me, project: p["id"])
              ctx.reply("#{p['name']} is cancelled.")
            when "remove"
              st = structure!(ctx, s, w.join(" "))
              s.admin_remove!(me, st)
              ctx.reply("#{st['name']} is removed.")
            when "protect", "unprotect"
              st = structure!(ctx, s, w.join(" "))
              s.admin_protect!(me, st, verb == "protect")
              ctx.reply("#{st['name']} is #{verb == 'protect' ? 'protected: it can be neither damaged nor taken down' : 'no longer protected'}.")
            when "durability"
              n = w.pop.to_i
              st = structure!(ctx, s, w.join(" "))
              ctx.reply("#{st['name']}: #{s.admin_set_durability!(me, st, n)}/#{st['max']}.")
            when "damage"
              type = w.last.to_s.match?(/\A\d+\z/) ? "physical" : w.pop.to_s
              n = w.pop.to_i
              st = structure!(ctx, s, w.join(" "))
              lost = s.damage!(st, n, type: type, by: me, source: "staff")
              s.audit!(:structure_damaged, by: me, structure: st["id"], amount: lost, type: type)
              ctx.reply("#{st['name']} loses #{lost} (#{st['durability']}/#{st['max']}).")
            when "owner"
              ref = w.pop.to_s
              st = structure!(ctx, s, w.join(" "))
              s.admin_owner!(me, st, ref)
              ctx.reply("#{st['name']} belongs to #{s.owner_name(ref)} now.")
            when "texts"
              list = s.pending_texts
              show(ctx, list.empty? ? "No texts wait for review." : list.map { |t| "#{t['id']} #{t['name']} (#{t['what']} of #{t['room']}): #{t['text'][0, 200]}" }.join("\n"))
            when "approve", "reject"
              t = s.review_text!(me, w.first.to_s, verb == "approve")
              ctx.reply("#{t['name']}'s #{t['what']} is #{verb == 'approve' ? 'approved' : 'turned down'}.")
            when "tick"
              s.tick!
              ctx.reply("Construction ticked (#{s.stats_h['last_tick_ms']} ms).")
            else ctx.fail!("Usage: #{cmd('buildadmin')} <list|projects|validate|audit|complete|cancel|remove|protect|unprotect|durability|damage|owner|texts|approve|reject|tick>")
            end
          end
        end
      end
    end
  end
end
