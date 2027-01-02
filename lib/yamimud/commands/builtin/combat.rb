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
          "attack" => [%w[kill k hit], "attack <who> [part] | attack <who> <dir>", "Start a fight with someone, or attack someone else in the same fight. Add a direction to attack someone in another room."],
          "target" => [%w[tar], "target [<who> [dir]]", "Choose whom you attack. Without a name, it shows whom you are fighting."],
          "assist" => [%w[], "assist <ally>", "Join an ally's fight against the one they are fighting."],
          "defend" => [%w[stance], "defend dodge|block|parry|guard|none | defend <ally>", "Choose how you defend (kept until changed), or guard an ally (intercept)."],
          "block" => [%w[], "block", "Block the attack coming at you (needs a shield)."],
          "parry" => [%w[], "parry", "Parry the attack coming at you (needs a weapon that parries)."],
          "dodge" => [%w[], "dodge", "Dodge the attack coming at you."],
          "counter" => [%w[riposte], "counter", "Hit back right after you parry or dodge an attack."],
          "grapple" => [%w[grab], "grapple <who>", "Grab someone who is close to you and hold them."],
          "escape" => [%w[struggle], "escape", "Get free when someone is holding you, or let go of someone you hold."],
          "approach" => [%w[advance], "approach [who]", "Move closer to your opponent."],
          "retreat" => [%w[backoff], "retreat [who]", "Move away from your opponent."],
          "flee" => [%w[], "flee [dir]", "Run away from a fight through an exit."],
          "disengage" => [%w[], "disengage", "Stop fighting without leaving the room, if no opponent is close to you."],
          "scan" => [%w[], "scan [dir] [rooms]", "Look into the rooms around you to see who is there."],
          "aim" => [%w[], "aim <who> [dir] [part]", "Aim carefully, so that your next attack on them is more accurate."],
          "shoot" => [%w[], "shoot <who> [dir]", "Shoot at someone here, or add a direction to shoot at someone in another room."],
          "fire" => [%w[], "fire <dir>", "Shoot in a direction at whoever is there."],
          "throw" => [%w[], "throw <item> [at] <who|dir>", "Throw a weapon at someone or along a direction."],
          # ("reload" is the staff command that reloads content packs; a game can
          # still name this one "reload" for players through combat.commands.)
          "load" => [%w[reloadweapon], "load", "Load (reload) a weapon with a magazine. One that fires straight from the ammunition you carry needs none, and says so."],
          "takecover" => [%w[cover], "takecover", "Hide behind something in the room to be harder to hit."],
          "surrender" => [%w[yield], "surrender", "Give up the fight."],
          "perform" => [%w[pf technique], "perform <action> [who] [dir]", "Use a combat action by name (heavy, quick, kick, firebolt...)."],
          "combat" => [%w[cstatus fight], "combat [history|actions|settings|compact|standard|cinematic|detailed|spacing auto|tight|normal|roomy|filter [<what> <how>]|summary [on|off|boss]|hud [on|off]|effects|cooldowns]",
                       "Your fight: opponents, distance, actions, states, recent history; how fights are told to you (modes, filters, summaries, a combat line)."],
          # (1.0.35)
          "queue" => [%w[], "queue <action> [who] | queue list | queue clear", "Choose what you do next, once what you are doing is over."],
          "cancel" => [%w[], "cancel [action | queue]", "Break off what you are preparing (what you paid is lost), or forget what is next."],
          # (1.0.12)
          "cooldowns" => [%w[cds], "cooldowns", "Your abilities on cooldown, and those ready."],
          "affects" => [%w[buffs], "affects", "Shows the effects, states and injuries you have, and how long they last."],
          "consider" => [%w[con], "consider <who>", "Look at someone to see how strong, how armed and how hurt they are."],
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
            id = t.room.equal?(cb.room) ? s.ai_basic_action(cb, t) || s.policy("basic_action") : action_id(s, "ranged_attack", "shoot") # (1.0.35: with the gun in hand, as every blow after it)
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
          return ctx.reply(target_status(ctx, s, me)) if ctx.argv.empty? # (1.0.12)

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
            return ctx.reply("You are not defending#{f.guarding ? ", but guard #{f.guarding.name}" : ''}. 'defend dodge', 'defend block' or 'defend parry' chooses how.") unless f.stance

            return ctx.reply("You defend by #{{ 'dodge' => 'dodging', 'parry' => 'parrying' }.fetch(f.stance, "#{f.stance}ing")}#{f.guarding ? " and guard #{f.guarding.name}" : ''}.")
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
          d, rest = action_words(ctx, s, me)
          d or ctx.fail!("You know no action called #{ctx.arg(0)}. ('#{ctx.command.name} ' and an action's name: 'combat actions' lists yours.)")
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

        # The action named by the longest run of leading words
        # ("perform rampart stance bandit": Rampart Stance, at the bandit),
        # by its display name or id, among the actions the actor may use
        # (so no internal id is needed); any action by id as before. Returns [definition, the
        # remaining words].
        def action_words(ctx, s, me)
          words = ctx.argv
          mine = s.usable_actions(s.combatant_of(me))
          words.size.downto(1) do |n|
            phrase = words.first(n).join(" ").downcase
            under = phrase.tr(" ", "_")
            d = mine.find { |x| x.name.downcase == phrase || x.id == under }
            unless d
              # the start of a name only when it is one action's: a
              # partial name never runs the wrong technique
              # (among everything they know, usable now or not: "twin" with
              # Twin Storm cooling must not throw Twin Fang)
              known = ctx.engine.respond_to?(:shortcuts) && me.is_a?(Character) ? (ctx.engine.shortcuts.candidates(me) | mine) : mine
              starts = known.select { |x| x.name.downcase.start_with?(phrase) }
              if starts.size > 1
                if ctx.engine.respond_to?(:shortcuts)
                  ctx.fail!(ctx.engine.shortcuts.ambiguous(phrase, starts))
                else
                  ctx.fail!("'#{phrase}' could be #{starts.map(&:name).first(8).join(', ')}: say more of the name.")
                end
              end
              d = starts.first if starts.first && mine.include?(starts.first)
            end
            # a shortcut ('perform tf'), the player's own or a default
            if !d && n == 1 && ctx.engine.respond_to?(:shortcuts) && me.is_a?(Character)
              r = ctx.engine.shortcuts.resolve(me, phrase)
              d = r.first if r && mine.include?(r.first)
            end
            d ||= (n == 1 ? s.defs.find(:action, phrase) : nil)
            return [d, words.drop(n)] if d
          end
          [nil, words.drop(1)]
        end

        # What to do next.
        def cmd_queue(ctx, s, me)
          cb = s.combatant_of(me)
          q = s.fighter(cb).queue
          case ctx.arg(0)&.downcase
          when nil, "list"
            now = s.fighter(cb).current
            ctx.reply([now && "Now: #{now.name}.", q.empty? ? "Nothing chosen yet: type a technique's name or shortcut, and it comes as soon as you are free." : "Next: #{q.map(&:name).join(', ')}."].compact.join(" "))
          when "clear", "none" then clear_queue(ctx, s, cb)
          else
            ctx.fail!("You aren't fighting anyone: just use it.") unless s.engaged?(cb)
            cmd_perform(ctx, s, me)
          end
        end

        def clear_queue(ctx, s, cb)
          gone = s.clear_queue(cb)
          ctx.reply(gone.empty? ? "Nothing was queued." : "You think better of #{gone.map(&:name).join(', ')}.")
        end

        # Whether 'cancel' is about a fight, not a trade.
        def cancel_meant?(ctx)
          s = ctx.engine.combat
          s.enabled? && (%w[action queue].include?(ctx.arg(0).to_s.downcase) || (s.engaged?(s.combatant_of(ctx.actor)) && !ctx.engine.economy.trades.of(ctx.actor)))
        end

        def cmd_cancel(ctx, s, me)
          cb = s.combatant_of(me)
          return clear_queue(ctx, s, cb) if ctx.arg(0).to_s.downcase == "queue"

          a = s.withdraw_action(cb)
          ctx.reply("You break off your #{a.name}.")
        end

        def cmd_combat(ctx, s, me)
          cb = s.combatant_of(me)
          case ctx.arg(0)&.downcase
          when "history", "log"
            list = s.history(cb, 12)
            return ctx.reply("No recent fighting.") if list.empty?

            ctx.reply(list.map { |e| history_line(s, e, cb) }.join("\n"))
          when "actions"
            # what you can use, by name, ready or not
            ready = s.available_actions(cb).map(&:id)
            list = s.usable_actions(cb).map do |d|
              left = s.cooldown_left(cb, d)
              "#{d.name}#{ready.include?(d.id) || left.zero? ? '' : " (ready in #{left.ceil}s)"}"
            end
            ctx.reply(list.empty? ? "You have no combat actions." : "Your combat actions: #{list.join(', ')}.\n('perform <name> [who]' uses one.)")
          when "mode"
            eng = s.engagement_of(cb) or ctx.fail!("You aren't fighting.")
            ctx.require!("build")
            s.set_mode(eng, ctx.arg(1).to_s)
            ctx.reply("This fight is now #{s.defs.mode(eng.mode).name.downcase}.")
          # how fights are told to you
          when "settings", "options" then ctx.reply(combat_settings(ctx, s, me))
          when "compact", "standard", "cinematic", "detailed", "technical", "minimal"
            set_combat_pref(ctx, me, "combat", ctx.arg(0).downcase == "minimal" ? "compact" : ctx.arg(0).downcase)
          when "filter", "filters" then combat_filter(ctx, s, me)
          when "summary"
            v = ctx.arg(1).to_s.downcase
            return set_combat_pref(ctx, me, "combat_summary", v) unless v.empty?

            t = s.last_summary(me) or ctx.fail!("No fight to sum up yet.")
            ctx.reply(s.summary_text(me, t))
          when "spacing"
            v = ctx.arg(1).to_s.downcase
            ctx.fail!("combat spacing auto|tight|normal|roomy (now #{Presentation::Prefs.get(ctx.engine, me, 'combat_spacing')})") if v.empty?

            set_combat_pref(ctx, me, "combat_spacing", v)
          when "rounds" # (1.0.35)
            v = ctx.arg(1).to_s.downcase
            ctx.fail!("combat rounds on|off (now #{Presentation::Prefs.get(ctx.engine, me, 'combat_rounds')}): a heading for each round") if v.empty?

            set_combat_pref(ctx, me, "combat_rounds", v)
          when "hud"
            v = ctx.arg(1).to_s.downcase
            return set_combat_pref(ctx, me, "combat_hud", v) unless v.empty?

            ctx.reply(combat_hud(ctx, s, me))
          when "effects", "affects" then ctx.reply(s.effects_block(me, fmt(ctx)))
          when "cooldowns", "cds" then ctx.reply(s.cooldowns_block(me, fmt(ctx)))
          else
            ctx.reply(status(s, cb, me))
          end
        end

        def fmt(ctx) = ctx.engine.presentation.format_for(ctx.session || ctx.actor)

        def cmd_cooldowns(ctx, s, me) = ctx.reply(s.cooldowns_block(me, fmt(ctx)))
        def cmd_affects(ctx, s, me) = ctx.reply(s.effects_block(me, fmt(ctx)))

        def set_combat_pref(ctx, me, name, value)
          Presentation::Prefs.set(ctx.engine, me, name, value)
          ctx.reply(fmt(ctx).success(ctx.engine.presentation.message("prefs.set", { name: name, value: Presentation::Prefs.get(ctx.engine, me, name) })))
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        MODE_HELP = { "compact" => "one line for each event", "standard" => "what happens, with the numbers that are yours",
                      "cinematic" => "fuller narration, ability and boss announcements", "detailed" => "standard, plus how each number came about",
                      "technical" => "detailed, plus everything your side may know" }.freeze

        # Every combat display setting: what it is now, and the choices.
        def combat_settings(ctx, s, me)
          f = fmt(ctx)
          e = ctx.engine
          get = ->(k) { Presentation::Prefs.get(e, me, k) }
          mode = Presentation::CombatText.mode(get.("combat"))
          rows = [["mode", mode, MODE_HELP[mode].to_s], ["summary", get.("combat_summary"), "on, boss (bosses and elites), off"],
                  ["spacing", get.("combat_spacing"), "blank lines around major events: auto (by mode), tight, normal, roomy"],
                  ["hud", get.("combat_hud"), "a combat line above your prompt: on, off"]]
          Presentation::CombatText::FILTERS.each do |k, spec|
            rows << ["filter #{k}", get.(Presentation::CombatText.filter_pref(k)), "#{spec[:values].join(', ')}: #{spec[:help]}"]
          end
          rows = rows.map { |k, v, about| [f.command(k), f.c(:value, v), f.c(:dim, about)] }
          f.lines(f.header("Combat display"), f.table(rows, headers: %w[Setting Now About]), "",
                  f.hint("combat compact|standard|cinematic|detailed  ·  combat spacing auto|tight|normal|roomy  ·  combat filter <what> <how>  ·  combat summary on|boss|off  ·  combat hud on|off"),
                  f.hint("Critical hits, abilities, warnings, defeats and what happens to you are never filtered."))
        end

        def combat_filter(ctx, s, me)
          what = ctx.arg(1).to_s.downcase
          return ctx.reply(combat_settings(ctx, s, me)) if what.empty?

          spec = Presentation::CombatText::FILTERS[what] ||
                 Presentation::CombatText::FILTERS[{ "ally" => "allies", "party" => "allies", "companion" => "companions", "miss" => "misses",
                                                     "dot" => "ticks", "regeneration" => "regen", "heal" => "healing", "cooldown" => "cooldowns",
                                                     "env" => "environment" }[what].to_s]
          ctx.fail!("Filters: #{Presentation::CombatText::FILTERS.keys.join(', ')}.") unless spec

          name = Presentation::CombatText::FILTERS.key(spec)
          how = ctx.arg(2).to_s.downcase
          how = { "on" => "show", "off" => "hide" }.fetch(how, how)
          ctx.fail!("combat filter #{name}: #{spec[:values].join(', ')}.") unless spec[:values].include?(how)

          set_combat_pref(ctx, me, Presentation::CombatText.filter_pref(name), how)
        end

        # The combat HUD for any client: the boss, you, your target, effects,
        # cooldowns, companions, vehicle, party.
        def combat_hud(ctx, s, me)
          f = fmt(ctx)
          cb = s.combatant_of(me)
          out = []
          t = s.fighter(cb).target
          if t && s.combat_rank(t) && s.target_view(me, cb, t) != :none
            banner = s.boss_banner(me, t)
            out << s.themed(me, Presentation::CombatText.glyphs(banner, s.reader_of(me))) if banner
          end
          rows = []
          rpg = ctx.engine.rpg
          if rpg.enabled? && rpg.block(cb)
            Array(YamiMUD.best_effort("combat hud resources") { rpg.resource_sheet(cb) }).first(4).each do |r|
              role = Presentation::Theme::ROLES.key?(r["id"].to_s) ? r["id"].to_s : nil
              rows << [r["name"].to_s, f.bar(r["value"].to_f, r["max"].to_f, size: 12, role: role && r["value"].to_f < r["max"].to_f * 0.33 ? :bad : role)]
            end
          end
          if t && !s.combat_rank(t)
            level = s.target_view(me, cb, t)
            rows << ["Target", level == :none ? "someone" : "#{s.target_label(me, t, level, t.room.equal?(cb.room) ? 0 : s.distance_rooms(cb, t))}#{level == :full ? " (#{s.condition_word(t)})" : ''}"]
          end
          fx = s.active_effects(cb)
          rows << ["Effects", fx.map { |e| "#{e['name']}#{e['left'] ? " #{Presentation::CombatText.duration(e['left'])}" : ''}#{e['stacks'] ? " x#{e['stacks']}" : ''}" }.join(", ")] unless fx.empty?
          cds = s.usable_actions(cb).filter_map { |d| (l = s.cooldown_left(cb, d)).positive? ? "#{d.name} #{l.ceil}s" : nil }
          rows << ["Cooldowns", cds.join(", ")] unless cds.empty?
          comps = YamiMUD.best_effort("combat hud companions") do
            cs = ctx.engine.companions
            cs.respond_to?(:companions_of) ? cs.companions_of(me).select { |c| cs.status(c) == "active" } : []
          end || []
          comps.first(3).each { |c| rows << ["Companion", "#{c.name}: #{s.condition_word(c)}"] }
          veh = YamiMUD.best_effort("combat hud vehicle") { (vs = ctx.engine.vehicles).enabled? ? vs.vehicle_of(me) : nil }
          rows << ["Vehicle", "#{veh.name}: #{s.condition_word(veh)}"] if veh
          ps = ctx.engine.respond_to?(:parties) ? ctx.engine.parties : nil
          if (pt = ps.respond_to?(:party_of) && ps.party_of(me))
            mates = pt.members.values.filter_map do |m|
              c = ctx.engine.world.find(m.id) or next
              next if c.equal?(me) || !c.is_a?(Character)

              "#{c.name} #{s.health_pct(c).round}%"
            end
            rows << ["Party", mates.join(", ")] unless mates.empty?
          end
          out << f.lines(f.header("Combat"), f.kv(rows)) unless rows.empty?
          out << "You aren't fighting." if out.empty?
          out.join("\n")
        end

        def target_status(ctx, s, me)
          cb = s.combatant_of(me)
          t = s.fighter(cb).target or return "You have no target. ('target <who>' chooses one.)"
          level = s.target_view(me, cb, t)
          return "Your target is out of sight." if level == :none

          rooms = t.room.equal?(cb.room) ? 0 : s.distance_rooms(cb, t)
          name = s.target_label(me, t, level, rooms)
          if s.combat_rank(t)
            banner = s.boss_banner(me, t)
            return s.themed(me, Presentation::CombatText.glyphs(banner, s.reader_of(me))) if banner
          end
          where = rooms.to_i.zero? ? (s.bands? ? s.band_name(cb, t) : "here") : "#{rooms} room#{rooms == 1 ? '' : 's'} away"
          "Your target: #{name}#{level == :full ? ", #{s.condition_word(t)}" : ''} (#{where})."
        end

        def history_line(s, e, me)
          who = ->(id) { id == me.id ? "you" : (ctx_name(s, id) || "someone") }
          dmg = e["final"].to_f.positive? ? " (#{e['final'].round})" : ""
          # (1.0.11: the action's name, not its id)
          "#{who.(e['combatant'])} -> #{who.(e['target'])}: #{s.defs.action(e['action'].to_s)&.name || e['action']} #{e['contact']}#{dmg}"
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
          rounds = s.round_status(cb) # (1.0.35)
          lines.concat(rounds)
          if (a = f.current) && rounds.empty?
            lines << "Doing: #{a.name} (#{a.phase})"
          end
          lines << "Queued: #{f.queue.map(&:name).join(', ')}" unless f.queue.empty? || rounds.any?
          unless rounds.empty?
            cds = s.usable_actions(cb).filter_map { |d| (l = s.cooldown_left(cb, d)).positive? ? "#{d.name} #{l.ceil}s" : nil }
            lines << "Cooldowns: #{cds.first(6).join(', ')}#{cds.size > 6 ? " and #{cds.size - 6} more" : ''}" unless cds.empty?
          end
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
