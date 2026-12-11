# frozen_string_literal: true

module YamiMUD
  module Combat
    # What people are told, what is logged, and what clients receive
    # (mixed into Combat::System). Players learn what they can legitimately
    # perceive: their own numbers, words for others' wounds, never an
    # opponent's statistics, hidden modifiers or a concealed attacker.
    module Presentation
      # -- messages ------------------------------------------------------------------------

      def tell(entity, text)
        return unless entity && text

        text = cap(text)
        listeners(entity).each { |e| e.send_text(text) if Combatant.speaks?(e) }
      end

      def tell_room(room, text, except: [])
        return unless room

        ex = Array(except)
        text = cap(text)
        room.contents.each { |c| c.send_text(text) if c.is_a?(Character) && !ex.any? { |x| x.equal?(c) } }
      end

      # Sentences start with a capital, after any colour code.
      def cap(text) = text.sub(/\A((?:\{[a-z]+\})*)([a-z])/) { "#{Regexp.last_match(1)}#{Regexp.last_match(2).upcase}" }

      def possessive(e) = e.respond_to?(:pn_s) ? e.pn_s : (e.name.end_with?("s") ? "#{e.name}'" : "#{e.name}'s")

      SEVERITY_WORDS = [[0, "barely scratches"], [3, "grazes"], [8, "hits"], [15, "wounds"], [25, "badly wounds"],
                        [40, "devastates"]].freeze

      def severity(defender, amount)
        m = rpg.resource_max(defender, vital_id(defender)).to_f
        pct = m.positive? ? 100.0 * amount / m : 10
        SEVERITY_WORDS.reverse.find { |min, _| pct >= min }&.last || "hits"
      end

      def strike_messages(a, o)
        attacker = a.actor
        d = o.defender
        verb = (a.defn["messages"] || {})["verb"] || (a.profile || {})["profile"] || "attack"
        part = o.part ? " #{part_name(d, o.part)}" : ""
        dpart = o.part ? "your#{part}" : "you"
        tpart = o.part ? "#{possessive(d)}#{part}" : d.name
        remote = o.projectile || !attacker.room.equal?(d.room)
        thing = o.projectile && o.projectile[:kind] == :projectile ? (projectiles_noun(o) || "the shot") : nil
        own = o.final.to_f.positive? ? " {white}(#{o.final.round})#{o.crit ? ' {yellow}critical!' : ''}{x}" : ""
        lines = case o.contact
                when "hit", "glancing", "partial"
                  w = o.contact == "glancing" ? "grazes" : severity(d, o.final.to_f)
                  if remote
                    t = thing || "The attack"
                    [["#{t.capitalize} #{w} #{tpart}.#{own}", "{red}#{t.capitalize} #{w} #{dpart}!#{own}{x}", "#{t.capitalize} #{w} #{tpart}."]]
                  else
                    [["Your #{verb} #{w} #{tpart}.#{own}", "{red}#{possessive(attacker)} #{verb} #{w} #{dpart}!#{own}{x}", "#{possessive(attacker)} #{verb} #{w} #{tpart}."]]
                  end
                when "dodged" then [["#{d.pn} dodges your #{verb}.", "You dodge #{remote ? 'it' : "#{possessive(attacker)} #{verb}"}.", "#{d.pn} dodges #{remote ? 'an attack' : "#{possessive(attacker)} #{verb}"}."]]
                when "blocked" then [["#{d.pn} blocks your #{verb}.", "You block #{remote ? 'it' : "#{possessive(attacker)} #{verb}"}.", "#{d.pn} blocks #{remote ? 'an attack' : "#{possessive(attacker)} #{verb}"}."]]
                when "parried" then [["#{d.pn} parries your #{verb}.", "You parry #{remote ? 'it' : "#{possessive(attacker)} #{verb}"}.", "#{d.pn} parries #{remote ? 'an attack' : "#{possessive(attacker)} #{verb}"}."]]
                when "obstacle" then [["Your #{verb} strikes cover.", "Your cover takes the blow.", "An attack strikes cover near #{d.pn}."]]
                when "prevented" then [[o.chances[:prevented] || "Something prevents the attack.", nil, nil]]
                else [["Your #{verb} misses #{d.pn}.", remote ? nil : "#{possessive(attacker)} #{verb} misses you.", remote ? nil : "#{possessive(attacker)} #{verb} misses #{d.pn}."]]
                end
        mine, theirs, others = lines.first
        if remote && !visible_in?(controller_of(attacker), d, o.rooms.to_i)
          mine = nil # the attacker does not see how a shot ended out of sight
        end
        tell(attacker, mine) if mine
        tell(d, theirs) if theirs
        except = listeners(attacker) + listeners(d)
        tell_room(d.room, others, except: except) if others
        tell_room(attacker.room, others, except: except) if others && !remote && !attacker.room.equal?(d.room)
        weapon_flourish(attacker, a) if %w[hit glancing partial].include?(o.contact)
      end

      # Appearance effects on the weapon (cosmetic: words only; damage is
      # the weapon's own).
      def weapon_flourish(attacker, a)
        app = @engine.appearance
        return unless app&.respond_to?(:effects_on?) && app.effects_on?

        id = (a.profile || {})["item"] or return
        item = world.find(id) or return
        YamiMUD.best_effort("combat: flourish") { app.combat_flourish(attacker, item) }
      end

      def projectiles_noun(o)
        p = @projectiles[o.projectile[:id]] || { noun: o.act.profile&.[]("item_name") || "projectile" }
        the_noun(p)
      end

      # -- structured log ------------------------------------------------------------------

      def log_strike(a, o)
        eng = a.engagement || engagement_of(a.actor)
        lp = policy("log")
        entry = {
          "t" => clock_now.round(3), "act" => a.id, "action" => a.defn.id, "category" => a.category,
          "controller" => a.controller.id, "combatant" => a.actor.id, "target" => o.defender&.id,
          "intercepted_by" => o.intercepted_by&.id, "weapon" => (a.profile || {})["item"], "profile" => (a.profile || {})["profile"],
          "timing" => a.data[:timing]&.transform_values { |v| v.round(3) }, "detected" => o.detected, "defense" => o.defense,
          "defense_result" => o.defense_result, "reaction" => o.reaction, "window" => o.window, "contact" => o.contact,
          "part" => o.part, "crit" => o.crit, "rooms" => o.rooms, "projectile" => o.projectile&.[](:id),
          "raw" => o.raw, "prevented" => o.prevented, "final" => o.final,
          "components" => o.components&.map { |c| c.slice("type", "raw", "armor", "resist", "final", "absorbed").transform_values { |v| v.is_a?(Float) ? v.round(2) : v } },
          "spent" => a.data[:spent]&.map { |r, n, e| [e.id, r, n] }, "ammo" => a.data[:ammo]&.slice("proto", "units"),
          "injury" => o.injury&.[]("type"), "chances" => o.chances.transform_values { |v| v.is_a?(Float) ? v.round(4) : v },
          "seed" => eng&.seed, "seq" => a.seq
        }.compact
        entry["sources"] = o.context.values.transform_keys(&:to_s) if lp["detail"] && o.context&.trace?
        eng&.record(entry, lp["engagement"].to_i)
        @recent << entry
        @recent.shift while @recent.size > lp["engagement"].to_i * 5
        @log_hook&.call(entry)
      end

      def archive(eng, reason)
        lp = policy("log")
        @archive << { "id" => eng.id, "kind" => eng.kind, "mode" => eng.mode, "seed" => eng.seed, "started" => eng.started.round(3),
                      "ended" => clock_now.round(3), "reason" => reason.to_s, "members" => eng.members.keys.map(&:id),
                      "damage" => eng.damage.to_h { |v, d| [v.id, d.to_h { |k, n| [k.id, n.round(2)] }] }, "log" => eng.log }
        @archive.shift while @archive.size > lp["retained"].to_i
      end

      # Combat logs for administrators: JSON lines (one entry per strike).
      def export_log(engagement_id = nil)
        list = engagement_id ? @archive.select { |e| e["id"] == engagement_id } : @archive
        live = engagement_id ? [@engagements[engagement_id]].compact : @engagements.values
        out = list.flat_map { |e| e["log"].map { |x| x.merge("engagement" => e["id"]) } }
        out += live.flat_map { |e| e.log.map { |x| x.merge("engagement" => e.id) } }
        out.map { |x| JSON.generate(x) }.join("\n")
      end

      def history(actor, n = 10)
        id = actor.id
        (@recent.select { |e| e["combatant"] == id || e["target"] == id || e["controller"] == id }).last(n)
      end

      # -- client protocols ------------------------------------------------------------------

      def mark_protocol(entity)
        listeners(entity).each { |e| @changed[e] = true if e.is_a?(Character) && e.session }
      end

      # Char.Combat: what a player's own client may know.
      def combat_payload(char)
        cb = combatant_of(char)
        f = cb.fighter
        eng = f&.engagement
        t = f&.target
        cur = f&.current
        out = { "engaged" => !eng.nil?, "mode" => eng&.mode, "controlling" => cb.equal?(char) ? nil : cb.name }
        if t
          dist = band_between(cb, t)
          rooms = t.room.equal?(cb.room) ? 0 : (f.last_known[t.id] ? distance_rooms(cb, t) : nil)
          level = target_view(char, cb, t, rooms)
          out["target"] = if level == :none then { "name" => "someone" } # (gone from sight)
                          else
                            { "name" => target_label(char, t, level, rooms), "distance" => dist ? @defs.bands[dist]&.name : nil, "rooms" => rooms,
                              "direction" => rooms.to_i.positive? ? (locate_any(cb, t, policy("max_rooms").to_i)&.first) : nil,
                              "condition" => level == :full ? condition_word(t) : nil }.compact
                          end
        end
        if cur
          span = [cur.recover_end.to_f - cur.declared.to_f, 0.001].max
          # Progress in quarters: a change-only protocol is not resent for
          # every few milliseconds of an action.
          out["action"] = { "name" => cur.name, "phase" => cur.phase,
                            "progress" => ((100.0 * (clock_now - cur.declared) / span).clamp(0, 100) / 25).floor * 25 }
        end
        out["queue"] = f.queue.map(&:name) if f && !f.queue.empty?
        cds = (cb.combat_data["cd"] || {}).filter_map { |id, at| (left = at.to_f - wall_now).positive? ? [id, left.round(1)] : nil }.to_h
        out["cooldowns"] = cds unless cds.empty?
        out["stance"] = f&.stance
        out["states"] = state_words(cb)
        out["injuries"] = injuries(cb).map { |i| { "type" => @defs.injury(i["type"])&.name || i["type"], "part" => i["part"], "severity" => i["sev"] }.compact }
        out["incoming"] = f ? f.incoming.size : 0
        out["actions"] = available_action_ids(cb)
        out.compact
      end

      # How `char` sees a foe of the combatant they fight as (0.22.2): what
      # appearance allows at that distance (a room away a shape at best,
      # further off nothing), raised to a shape for a vehicle whose sensors
      # hold the contact (they give where it is, not how it looks). Text
      # and GMCP both show condition only at :full, position from :vague.
      def target_view(char, cb, t, rooms = :unknown)
        app = @engine.appearance
        return :full unless app&.active? && char.is_a?(Actor)
        return :full if t.equal?(char)

        rooms = t.room.equal?(cb.room) ? 0 : distance_rooms(cb, t) if rooms == :unknown
        level = rooms.nil? ? :none : app.perception(char, t, distance: rooms)
        level = :vague if level == :none && sensed?(cb, t)
        level
      end

      # The foe's name at that level: the person reference in the same room
      # seen clearly (resolved for each reader), a shape otherwise.
      def target_label(char, t, level, rooms)
        app = @engine.appearance
        return t.pn if level == :full && rooms.to_i.zero?
        return ANSI.strip(app.display_name(t, char, distance: rooms.to_i)) if level == :full

        shape = app.perceives?(char, t, distance: rooms.to_i) ? app.short(t, char, vague: true) : nil
        shape ? Appearance::Grammar.with_article(shape) : "a contact"
      end

      def sensed?(cb, t)
        vs = @engine.respond_to?(:vehicles) ? @engine.vehicles : nil
        return false unless vs&.enabled? && cb.is_a?(Vehicle)

        YamiMUD.best_effort("combat: sensors") { vs.scan(cb).any? { |c| c.entity.equal?(t) } } || false
      end

      # Words, not numbers, for others' condition.
      def condition_word(e)
        p = health_pct(e)
        if p >= 95 then "unhurt"
        elsif p >= 70 then "scratched"
        elsif p >= 45 then "wounded"
        elsif p >= 20 then "badly wounded"
        elsif p.positive? then "near collapse"
        else "down"
        end
      end

      # For clients: recomputed at most once a second per combatant (states,
      # injuries, thresholds and cooldowns change on that scale).
      def available_action_ids(entity)
        f = fighter(entity)
        memo = f.instance_variable_get(:@actions_memo)
        now = clock_now
        return memo[1] if memo && now - memo[0] < 1.0 && memo[2] == @defs.version

        ids = available_actions(entity).map(&:id).freeze
        f.instance_variable_set(:@actions_memo, [now, ids, @defs.version])
        ids
      end

      def available_actions(entity)
        @defs.all(:action).values.select do |d|
          restricting_state(entity, d).nil? && cooldown_left(entity, d).zero?
        rescue StandardError
          false
        end
      end

      def send_combat(session, force: false)
        c = session&.character or return
        data = combat_payload(c)
        return if !force && @sent[session] == data

        @sent[session] = data
        session.gmcp("Char.Combat", data) if config("gmcp", true)
      end

      def flush_protocols
        @sent.delete_if { |s, _| s.closed? }
        return if @changed.empty?

        list = @changed.keys
        @changed.clear
        list.each do |c|
          s = c.session or next
          send_combat(s)
          s.protocols&.msdp_update! if config("msdp", true)
        end
        # Progress bars for players with an action under way.
        @active.each_key { |a| (f = a.fighter) && f.current && mark_protocol(a) }
      end

      def register_msdp
        return unless @engine.respond_to?(:register_msdp_variable)

        @engine.unregister_msdp_owner(:combat)
        return unless enabled? && config("msdp", true)

        pl = ->(s) { s.character && combat_payload(s.character) }
        @engine.register_msdp_variable("COMBAT", owner: :combat) { |s| (p = pl.(s)) ? (p["engaged"] ? "1" : "0") : "0" }
        @engine.register_msdp_variable("COMBAT_TARGET", owner: :combat) { |s| pl.(s)&.dig("target", "name").to_s }
        @engine.register_msdp_variable("COMBAT_TARGET_CONDITION", owner: :combat) { |s| pl.(s)&.dig("target", "condition").to_s }
        @engine.register_msdp_variable("COMBAT_TARGET_DISTANCE", owner: :combat) { |s| (pl.(s)&.dig("target", "distance") || pl.(s)&.dig("target", "rooms")).to_s }
        @engine.register_msdp_variable("COMBAT_TARGET_DIRECTION", owner: :combat) { |s| pl.(s)&.dig("target", "direction").to_s }
        @engine.register_msdp_variable("COMBAT_ACTION", owner: :combat) do |s|
          a = pl.(s)&.[]("action") or next({})
          { "NAME" => a["name"], "PHASE" => a["phase"], "PROGRESS" => a["progress"].to_s }
        end
        @engine.register_msdp_variable("COMBAT_INCOMING", owner: :combat) { |s| pl.(s)&.[]("incoming").to_s }
        @engine.register_msdp_variable("COMBAT_INJURIES", owner: :combat) { |s| Array(pl.(s)&.[]("injuries")).map { |i| i["type"] }.join(", ") }
      rescue ContentError => e
        Log.warn("combat: MSDP: #{e.message}")
      end
    end
  end
end
