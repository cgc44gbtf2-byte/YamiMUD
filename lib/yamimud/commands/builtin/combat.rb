# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Combat commands (Combat::System). Names and aliases are configurable
      # (config combat.commands: {"attack": ["hit"], "flee": []}); a command
      # given an empty list keeps only its name. Every command declares an
      # action through the combat system, which decides when it happens:
      # typing faster never makes anything happen faster.
      #
      # A player controlling another combatant (a mount, a machine) acts
      # through it: these commands operate the combatant.
      module Combat
        module_function

        COMMANDS = {
          "attack" => [%w[kill k hit], "attack <who> [part] | attack <who> <dir>", "Start fighting someone (or switch to them), here or in sight along a direction."],
          "target" => [%w[tar], "target <who> [dir]", "Choose whom your attacks go to, here or in sight along a direction."],
          "assist" => [%w[], "assist <ally>", "Join an ally's fight against the one they are fighting."],
          "defend" => [%w[stance], "defend dodge|block|parry|guard|none | defend <ally>", "Choose how you defend (kept until changed), or guard an ally (intercept)."],
          "block" => [%w[], "block", "Block the attack coming at you (needs a shield)."],
          "parry" => [%w[], "parry", "Parry the attack coming at you (needs a weapon that parries)."],
          "dodge" => [%w[], "dodge", "Dodge the attack coming at you."],
          "counter" => [%w[riposte], "counter", "Strike back through the opening a parry or dodge gave you."],
          "grapple" => [%w[grab], "grapple <who>", "Seize someone close to you."],
          "escape" => [%w[struggle], "escape", "Break free of a hold (or let go of one)."],
          "approach" => [%w[advance], "approach [who]", "Close the distance to your target."],
          "retreat" => [%w[backoff], "retreat [who]", "Back away from your target."],
          "flee" => [%w[], "flee [dir]", "Run from the fight through an exit."],
          "disengage" => [%w[], "disengage", "Stop fighting without leaving, if no one is on top of you."],
          "scan" => [%w[], "scan [dir] [rooms]", "Look along directions for who you can see."],
          "aim" => [%w[], "aim <who> [dir] [part]", "Take careful aim: the next shot or blow at them is more accurate."],
          "shoot" => [%w[], "shoot <who> [dir]", "Shoot at someone, here or in sight along a direction."],
          "fire" => [%w[], "fire <dir>", "Shoot along a direction at whatever is in the way."],
          "throw" => [%w[], "throw <item> [at] <who|dir>", "Throw a weapon at someone or along a direction."],
          # ("reload" is the staff command that reloads content packs; a game can
          # still name this one "reload" for players through combat.commands.)
          "load" => [%w[reloadweapon], "load", "Load (reload) your weapon."],
          "takecover" => [%w[cover], "takecover", "Use cover where you are."],
          "surrender" => [%w[yield], "surrender", "Give up the fight."],
          "perform" => [%w[pf technique], "perform <action> [who] [dir]", "Use a combat action by name (heavy, quick, kick, firebolt...)."],
          "combat" => [%w[cstatus fight], "combat [history|log|actions|mode <mode>]", "Your fight: opponents, distance, actions, states, recent history."],
          "consider" => [%w[con], "consider <who>", "Size up someone: what you can see of their condition and gear."],
          "injuries" => [%w[wounds], "injuries [who]", "Your injuries (or what you can see of someone else's)."],
          "duel" => [%w[], "duel <player>", "Challenge a player to a duel, or accept their challenge."],
          "spar" => [%w[], "spar <player>", "Challenge a player to a friendly spar, or accept."]
        }.freeze

        def register(r, config = {})
          COMMANDS.each do |name, (aliases, usage, help)|
            extra = config.is_a?(Hash) ? config[name] : nil
            al = extra.nil? ? aliases : Array(extra).map(&:to_s)
            r.register(name, aliases: al, priority: 25, category: "combat", usage: usage, help: help) do |ctx|
              run(ctx, name)
            end
          end
          r.register("combatadmin", aliases: %w[cadmin], capability: "build", category: "building",
                                    usage: "combatadmin [engagements|show <id>|log [id]|peace <who|here>|mode <who> <mode>|injure <who> <injury> [part]|" \
                                           "heal <who>|state <who> <state> [seconds]|state <who> clear <state>|stats|sim <scenario> [n]]",
                                    help: "Inspect and intervene in fights: engagements, full logs, stopping a fight (audited).") do |ctx|
            staff(ctx)
          end
        end

        def sys(ctx)
          s = ctx.engine.combat
          ctx.fail!("There is no combat in this world.") unless s.enabled?
          s
        end

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def run(ctx, name)
          s = sys(ctx)
          me = ctx.actor
          guarded(ctx) { send(:"cmd_#{name}", ctx, s, me) }
        end

        # -- finding targets -------------------------------------------------------------

        # "guard", "guard east", "2.guard north": here, or the nearest one
        # visible along a direction (players never learn more than they see).
        def find(ctx, s, words, me, need: true)
          words = Array(words).dup
          dir = nil
          if words.size > 1 && (d = dir_word(words.last))
            dir = d
            words.pop
          end
          name = words.join(" ")
          return nil if name.empty? && !need

          cb = s.combatant_of(me)
          if dir
            s.scan(me, dir).each do |_, _, seen, _|
              hit = Targeting.find(seen, name)
              return hit if hit
            end
            ctx.fail!("You see no #{name} to the #{dir}.") if need
            return nil
          end
          hit = Targeting.find(cb.room.contents.select { |c| c.is_a?(Actor) && !c.equal?(cb) && !c.equal?(me) }, name)
          ctx.fail!("You don't see #{name} here.") if need && !hit
          hit
        end

        def dir_word(w)
          d = Directions.normalize(w)
          Directions.standard?(d) ? d : nil
        end

        def action_id(s, category, fallback)
          s.defs.actions_in(category).first&.id || (s.defs.action(fallback) ? fallback : nil) || ctx_fail(category)
        end

        def ctx_fail(category) = raise(ValidationError, "This game has no #{category.tr('_', ' ')} action.")

        # -- commands ----------------------------------------------------------------------

        def cmd_attack(ctx, s, me)
          ctx.require_args!
          words = ctx.argv.dup
          part = nil
          parts = s.parts_of(find_part_owner(ctx, s, me, words) || s.combatant_of(me)).keys
          part = words.pop if words.size > 1 && parts.include?(words.last.downcase)
          t = find(ctx, s, words, me)
          # (a switch the rider's mode still owes is made now, if it can be)
          cb = s.ready_combatant(me, s.action_def(s.policy("basic_action")), target: t)
          s.engage(me, t) unless s.hostile?(cb, t)
          s.set_target(cb, t)
          a = nil
          unless s.fighter(cb).busy?
            id = t.room.equal?(cb.room) ? s.policy("basic_action") : action_id(s, "ranged_attack", "shoot")
            a = s.act(me, id, target: t, data: part ? { part: part } : nil)
          end
          ctx.reply("You attack #{t.pn}#{part ? " (aiming for the #{part})" : ''}!") if a || part.nil?
          s.tell_room(cb.room, "#{cb.pn} attacks #{t.pn}!", except: s.listeners(cb) + s.listeners(t)) if t.room.equal?(cb.room)
        end

        def find_part_owner(ctx, s, me, words)
          return nil if words.size < 2

          find(ctx, s, words[0..-2], me, need: false)
        rescue CommandError
          nil
        end

        def cmd_target(ctx, s, me)
          ctx.require_args!
          t = find(ctx, s, ctx.argv, me)
          s.set_target(s.combatant_of(me), t)
          ctx.reply("You turn your attention to #{t.pn}.")
        end

        def cmd_assist(ctx, s, me)
          ctx.require_args!
          ally = find(ctx, s, ctx.argv, me)
          foe = ally.fighter&.target
          ctx.fail!("#{ally.pn} isn't fighting anyone.") unless foe && s.hostile?(ally, foe)
          s.engage(me, foe)
          ctx.reply("You join #{ally.pn} against #{foe.pn}!")
        end

        def cmd_defend(ctx, s, me)
          f = s.fighter(s.combatant_of(me))
          word = ctx.arg(0)&.downcase
          if word.nil?
            return ctx.reply("You defend by #{f.stance ? "#{f.stance}ing" : 'not defending'}#{f.guarding ? " and guard #{f.guarding.name}" : ''}.")
          end

          case word
          when "dodge", "block", "parry"
            f.stance = word
            me.combat_data["stance"] = word
            ctx.reply("You will #{word} when attacked.")
          when "none", "off"
            f.stance = nil
            f.guarding = nil
            me.combat_data.delete("stance")
            ctx.reply("You stop defending.")
          when "guard"
            s.act(me, action_id(s, "defend", "guard"))
          else
            ally = find(ctx, s, ctx.argv, me)
            s.act(me, action_id(s, "intercept", "intercept"), target: ally)
          end
        end

        def cmd_block(ctx, s, me) = s.act(me, action_id(s, "block", "block"))
        def cmd_parry(ctx, s, me) = s.act(me, action_id(s, "parry", "parry"))
        def cmd_dodge(ctx, s, me) = s.act(me, action_id(s, "dodge", "dodge"))

        def cmd_counter(ctx, s, me)
          f = s.fighter(s.combatant_of(me))
          t = f.counter_against
          ctx.fail!("There is no opening to counter.") unless t && f.counter_until.to_f >= s.clock_now
          s.act(me, action_id(s, "counter", "counter"), target: t, data: { counter: true })
        end

        def cmd_grapple(ctx, s, me)
          ctx.require_args!
          t = find(ctx, s, ctx.argv, me)
          s.engage(me, t) unless s.hostile?(s.combatant_of(me), t)
          s.act(me, action_id(s, "grapple", "grapple"), target: t)
        end

        def cmd_escape(ctx, s, me)
          g = s.fighter(s.combatant_of(me)).grapple or ctx.fail!("Nobody is holding you, and you hold nobody.")
          id = g[:role] == "holder" ? (s.defs.action("release") ? "release" : action_id(s, "escape", "escape")) : action_id(s, "escape", "escape")
          s.act(me, id)
        end

        def cmd_approach(ctx, s, me) = move(ctx, s, me, -1)
        def cmd_retreat(ctx, s, me) = move(ctx, s, me, 1)

        def move(ctx, s, me, sign)
          t = ctx.arg(0) ? find(ctx, s, ctx.argv, me) : s.fighter(s.combatant_of(me)).target
          ctx.fail!("Move relative to whom?") unless t
          d = s.defs.all(:action).values.find { |x| x["move"].to_i * sign > 0 } or ctx.fail!("This game has no such movement.")
          s.act(me, d.id, target: t)
        end

        def cmd_flee(ctx, s, me)
          s.act(me, s.flee_action, dir: ctx.arg(0) && dir_word(ctx.arg(0)))
        end

        def cmd_disengage(ctx, s, me) = s.act(me, action_id(s, "disengage", "disengage"))

        def cmd_scan(ctx, s, me)
          cb = s.combatant_of(me)
          dirs = ctx.arg(0) ? [dir_word(ctx.arg(0)) || ctx.fail!("Scan which way?")] : cb.room.visible_exits.map(&:direction)
          depth = ctx.arg(1)&.to_i
          lines = []
          dirs.each do |dir|
            s.scan(me, dir, depth).each do |n, room, seen, _|
              next if seen.empty?

              where = n == 1 ? "Close by #{dir}" : "#{n} rooms #{dir}"
              lines << "#{where} (#{room.name}): #{seen.map(&:name).join(', ')}"
            end
          end
          ctx.reply(lines.empty? ? "You see no one nearby." : lines.join("\n"))
        end

        def cmd_aim(ctx, s, me)
          ctx.require_args!
          words = ctx.argv.dup
          part = words.size > 1 && !dir_word(words.last) && words.last.match?(/\A[a-z_]+\z/) ? words.pop : nil
          t = find(ctx, s, words, me)
          s.set_target(s.combatant_of(me), t, quiet: true)
          s.act(me, action_id(s, "aim", "aim"), target: t, data: part ? { part: part } : nil)
        end

        def cmd_shoot(ctx, s, me)
          ctx.require_args!
          t = find(ctx, s, ctx.argv, me)
          cb = s.combatant_of(me)
          s.engage(me, t) unless s.hostile?(cb, t)
          s.act(me, action_id(s, "ranged_attack", "shoot"), target: t)
        end

        def cmd_fire(ctx, s, me)
          dir = ctx.arg(0) && dir_word(ctx.arg(0)) or ctx.fail!("Fire which way?")
          s.act(me, action_id(s, "ranged_attack", "shoot"), dir: dir)
        end

        def cmd_throw(ctx, s, me)
          ctx.require_args!(2)
          words = ctx.argv.reject { |w| w.casecmp?("at") }
          cb = s.combatant_of(me)
          item = Targeting.find(cb.items, words.first) or ctx.fail!("You aren't carrying #{words.first}.")
          rest = words.drop(1)
          if rest.size == 1 && (dir = dir_word(rest.first))
            return s.act(me, action_id(s, "throw", "throw"), dir: dir, item: item)
          end

          t = find(ctx, s, rest, me)
          s.engage(me, t) unless s.hostile?(cb, t)
          s.act(me, action_id(s, "throw", "throw"), target: t, item: item)
        end

        def cmd_load(ctx, s, me) = s.act(me, action_id(s, "reload", "reload"))
        def cmd_takecover(ctx, s, me) = s.act(me, action_id(s, "take_cover", "take_cover"))
        def cmd_surrender(ctx, s, me) = s.act(me, action_id(s, "surrender", "surrender"))

        def cmd_perform(ctx, s, me)
          ctx.require_args!
          d = s.defs.find(:action, ctx.arg(0)) or ctx.fail!("You know no action called #{ctx.arg(0)}.")
          rest = ctx.argv.drop(1)
          if rest.size == 1 && (dir = dir_word(rest.first)) && d["kind"] == "attack"
            return s.act(me, d, dir: dir)
          end

          t = rest.empty? ? nil : find(ctx, s, rest, me)
          # who performs it (a rider's own spell, the mount's bite) joins the
          # fight, not whoever was fighting a moment ago
          cb = s.ready_combatant(me, d, target: t)
          t ||= s.fighter(cb).target
          s.engage(me, t) if t && d["kind"] == "attack" && !s.hostile?(cb, t)
          s.act(me, d, target: t)
        end

        def cmd_combat(ctx, s, me)
          cb = s.combatant_of(me)
          case ctx.arg(0)&.downcase
          when "history", "log"
            list = s.history(cb, 12)
            return ctx.reply("No recent fighting.") if list.empty?

            ctx.reply(list.map { |e| history_line(s, e, cb) }.join("\n"))
          when "actions"
            ctx.reply(s.available_actions(cb).map { |d| "#{d.id} (#{d['category']})" }.join(", "))
          when "mode"
            eng = s.engagement_of(cb) or ctx.fail!("You aren't fighting.")
            ctx.require!("build")
            s.set_mode(eng, ctx.arg(1).to_s)
            ctx.reply("This fight is now #{s.defs.mode(eng.mode).name.downcase}.")
          else
            ctx.reply(status(s, cb, me))
          end
        end

        def history_line(s, e, me)
          who = ->(id) { id == me.id ? "you" : (ctx_name(s, id) || "someone") }
          dmg = e["final"].to_f.positive? ? " (#{e['final'].round})" : ""
          "#{who.(e['combatant'])} -> #{who.(e['target'])}: #{e['action']} #{e['contact']}#{dmg}"
        end

        # A person reference (each reader sees the name they know), not the
        # real name (0.22.2).
        def ctx_name(s, id) = s.engine.world.find(id)&.pn

        def status(s, cb, me)
          f = s.fighter(cb)
          eng = f.engagement
          lines = [Views.heading(me, "Combat", eng ? (s.defs.mode(eng.mode)&.name || eng.mode).to_s : nil)]
          lines << "You control #{cb.name}." unless cb.equal?(me)
          if eng
            lines << "Fighting (#{s.defs.mode(eng.mode)&.name || eng.mode}):"
            s.opponents(cb).each do |o|
              mark = o.equal?(f.target) ? " (target)" : ""
              rooms = o.room.equal?(cb.room) ? 0 : s.distance_rooms(cb, o)
              level = s.target_view(me, cb, o, rooms)
              next lines << "  someone#{mark} (out of sight)" if level == :none

              where = o.room.equal?(cb.room) ? (s.bands? ? s.band_name(cb, o) : "here") : "away"
              name = s.target_label(me, o, level, rooms)
              lines << (level == :full ? "  #{name}#{mark}: #{s.condition_word(o)}, #{where}" : "  #{name}#{mark}: #{where}")
            end
          else
            lines << "You aren't fighting."
          end
          if (a = f.current)
            lines << "Doing: #{a.name} (#{a.phase})"
          end
          lines << "Queued: #{f.queue.map(&:name).join(', ')}" unless f.queue.empty?
          lines << "Defending: #{f.stance || 'not'}#{f.guarding ? ", guarding #{f.guarding.name}" : ''}"
          st = s.state_words(cb)
          lines << "States: #{st.join(', ')}" unless st.empty?
          inj = s.injuries(cb)
          lines << "Injuries: #{inj.map { |i| "#{s.defs.injury(i['type'])&.name || i['type']}#{i['part'] ? " (#{i['part']})" : ''}" }.join(', ')}" unless inj.empty?
          lines.join("\n")
        end

        def cmd_consider(ctx, s, me)
          ctx.require_args!
          t = find(ctx, s, ctx.argv, me)
          cb = s.combatant_of(me)
          level = s.target_view(me, cb, t)
          return ctx.reply("#{s.target_label(me, t, level, t.room.equal?(cb.room) ? 0 : 1)} is too indistinct to size up.") unless level == :full

          weapons = s.wielded_weapons(t).map(&:name)
          lines = ["#{t.pn} looks #{s.condition_word(t)}."]
          lines << "Wielding #{weapons.join(' and ')}." unless weapons.empty?
          sh = s.shields(t)
          lines << "Carrying a shield." unless sh.empty?
          inj = s.injuries(t).select { |i| %w[severe critical].include?(i["sev"]) }
          lines << "Visibly hurt: #{inj.map { |i| s.defs.injury(i['type'])&.name&.downcase }.join(', ')}." unless inj.empty?
          lines << "#{t.pn} is fighting." if s.engaged?(t)
          ctx.reply(lines.join("\n"))
        end

        def cmd_injuries(ctx, s, me)
          cb = s.combatant_of(me)
          if ctx.arg(0)
            t = find(ctx, s, ctx.argv, me)
            vis = s.injuries(t).select { |i| %w[moderate severe critical].include?(i["sev"]) }
            return ctx.reply(vis.empty? ? "#{t.pn} has no injuries you can see." : "#{t.pn}: #{vis.map { |i| s.defs.injury(i['type'])&.name&.downcase }.join(', ')}.")
          end
          inj = s.injuries(cb)
          return ctx.reply("You are unhurt.") if inj.empty?

          now = s.wall_now
          ctx.reply(inj.map do |i|
            d = s.defs.injury(i["type"])
            heal = i["heal"] ? " (heals in #{((i['heal'] - now) / 60).ceil} min)" : ""
            "#{d&.name || i['type']} (#{i['sev']})#{i['part'] ? " to your #{s.part_name(cb, i['part'])}" : ''}#{heal}"
          end.join("\n"))
        end

        def cmd_duel(ctx, s, me) = consent(ctx, s, me, "duel")
        def cmd_spar(ctx, s, me) = consent(ctx, s, me, "spar")

        def consent(ctx, s, me, kind)
          ctx.require_args!
          other = ctx.world.character(ctx.arg(0).capitalize)
          ctx.fail!("#{ctx.arg(0)} isn't here.") unless other && other.room.equal?(me.room)
          if s.instance_variable_get(:@offers).key?([me, other])
            s.accept(me, other, kind)
            ctx.reply("You accept #{other.pn_s} #{kind}!")
            other.send_text("#{me.pn} accepts your #{kind}!")
          else
            s.offer(me, other, kind)
          end
        end

        # -- staff ------------------------------------------------------------------------

        # Here, yourself ("me"), or a player online anywhere.
        def staff_target(ctx)
          w = ctx.arg(1).to_s
          ctx.usage! if w.empty?
          me = ctx.actor
          t = if me && (%w[me self].include?(w.downcase) || me.name.casecmp?(w))
                me
              else
                ctx.find_target(w) || ctx.engine.world.players.find { |c| c.name.casecmp?(w) } || ctx.fail!("No #{w} here.")
              end
          StaffAccess.entity!(ctx, t, t.name) # (players and what they carry: admins; NPCs: their area's builders)
          t
        end

        def staff(ctx)
          s = sys(ctx)
          by = "#{ctx.account&.name || 'system'} (#{ctx.role})"
          sub = ctx.arg(0)&.downcase
          # (who may: StaffAccess; fights as a whole are admins', as in the Studio)
          ctx.require!("admin") if [nil, "engagements", "show", "log", "sim"].include?(sub)
          guarded(ctx) do
            case sub
            when nil, "engagements"
              list = s.engagements
              ctx.reply(list.empty? ? "No fights." : list.map { |e| "#{e.id} #{e.kind} #{e.mode}: #{e.actors.map { |a| "#{a.name}[#{a.room&.id}]" }.join(', ')}" }.join("\n"))
            when "show"
              e = s.engagements.find { |x| x.id == ctx.arg(1) } or ctx.fail!("No engagement #{ctx.arg(1)}.")
              ctx.reply(JSON.pretty_generate(e.to_h.merge("log" => e.log.last(10))))
            when "log"
              ctx.reply(s.export_log(ctx.arg(1)).lines.last(20).join)
            when "peace"
              targets = ctx.arg(1) == "here" || ctx.arg(1).nil? ? ctx.room.contents.select { |c| c.is_a?(Actor) } : [ctx.find_target(ctx.arg(1)) || ctx.fail!("No #{ctx.arg(1)} here.")]
              targets.select { |t| s.engaged?(t) }.each { |t| StaffAccess.entity!(ctx, t, t.name) }
              n = 0
              targets.each do |t|
                next unless s.engaged?(t)

                s.leave(t, reason: :peace)
                n += 1
              end
              Log.audit("COMBAT peace #{ctx.arg(1) || 'here'} (#{n}) by #{by}")
              ctx.reply("Peace (#{n}).")
            when "mode"
              t = staff_target(ctx)
              eng = s.engagement_of(t) or ctx.fail!("#{t.name} isn't fighting.")
              # (the mode is the whole engagement's: everyone in it is checked)
              eng.actors.each { |m| StaffAccess.entity!(ctx, m, m.name) }
              s.set_mode(eng, ctx.arg(2).to_s)
              Log.audit("COMBAT mode #{eng.id}=#{ctx.arg(2)} by #{by}")
              ctx.reply("#{eng.id} is now #{ctx.arg(2)}.")
            when "injure"
              # combatadmin injure <who> <injury> [part]
              t = staff_target(ctx)
              inj = s.defs.injury(ctx.arg(2).to_s) or ctx.fail!("No injury type #{ctx.arg(2)}.")
              part = ctx.arg(3)
              ctx.fail!("#{t.name} has no #{part}.") if part && !s.parts_of(t).key?(part)
              rec = s.apply_injury(t, inj, part: part, by: ctx.actor)
              ctx.engine.world.mark_dirty(t) # a staff change is acknowledged only once saved
              Log.audit("COMBAT injure #{t.id} #{inj.id} #{part} by #{by}")
              ctx.reply("#{t.name}: #{inj.name || inj.id}#{part ? " (#{part})" : ''} [#{rec['id']}].")
            when "heal"
              t = staff_target(ctx)
              n = s.injuries(t).size
              s.injuries(t).each { |i| s.treat(t, i["id"], by: ctx.actor) }
              ctx.engine.world.mark_dirty(t)
              Log.audit("COMBAT heal #{t.id} (#{n} injuries) by #{by}")
              ctx.reply("#{t.name}: #{n} injur#{n == 1 ? 'y' : 'ies'} healed.")
            when "state"
              # combatadmin state <who> <state> [seconds] | combatadmin state <who> clear <state>
              t = staff_target(ctx)
              if ctx.arg(2) == "clear"
                s.clear_state(t, ctx.arg(3).to_s)
                ctx.reply("#{t.name}: #{ctx.arg(3)} cleared.")
              else
                ok = s.set_state(t, ctx.arg(2).to_s, source: "staff", duration: ctx.arg(3)&.to_f)
                ctx.fail!("Could not set #{ctx.arg(2)} on #{t.name}.") unless ok
                ctx.reply("#{t.name}: #{ctx.arg(2)}#{ctx.arg(3) ? " for #{ctx.arg(3)}s" : ''}.")
              end
              ctx.engine.world.mark_dirty(t)
              Log.audit("COMBAT state #{t.id} #{ctx.argv[2..].join(' ')} by #{by}")
            when "stats"
              ctx.reply(JSON.pretty_generate(s.summary))
            when "sim"
              ctx.require!("admin")
              sc = ctx.arg(1) or ctx.usage!
              n = (ctx.arg(2) || 100).to_i.clamp(1, 1000)
              ctx.reply("Running #{n} battles of #{sc} (in the background)...")
              session = ctx.session
              YamiMUD::Combat::Simulation.run_async(ctx.engine, sc, battles: n) do |report, err|
                session&.send_line(err ? "Simulation failed: #{err}" : YamiMUD::Combat::Simulation.summary_text(report))
              end
            else ctx.usage!
            end
          end
        end
      end
    end
  end
end
