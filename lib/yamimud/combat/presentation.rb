# frozen_string_literal: true

module YamiMUD
  module Combat
    # What people are told, what is logged, and what clients receive
    # (mixed into Combat::System). Players learn what they can legitimately
    # perceive: their own numbers, words for others' wounds, never an
    # opponent's statistics, hidden modifiers or a concealed attacker.
    module Presentation
      # -- messages ------------------------------------------------------------------------

      # text: a String, or (1.0.0) variants by the reader's combat
      # preference: {"compact" => ..., "standard" => ..., "detailed" => ...,
      # proxy: {...}}. proxy is for those who hear through the combatant (a
      # companion's owner, a mech's pilot): told as an onlooker, in their
      # companion colour. {@role} tags take each reader's theme.
      def tell(entity, text)
        return unless entity && text

        listeners(entity).each { |e| deliver(e, text, entity) if Combatant.speaks?(e) }
      end

      def tell_room(room, text, except: [])
        return unless room && text

        ex = Array(except)
        room.contents.each { |c| deliver(c, text, nil) if c.is_a?(Character) && !ex.any? { |x| x.equal?(c) } }
      end

      def deliver(listener, text, subject)
        t = text.is_a?(Hash) ? pick_variant(listener, text, subject) : text
        return if t.nil? || t.empty?

        listener.send_text(cap(themed(listener, t)))
      end

      # proxy: the variants for those who hear through the subject (a
      # companion's owner, a mount's rider); owners: variants for owners of
      # a companion who watch it fight.
      def pick_variant(listener, h, subject)
        h = h[:proxy] if subject && !listener.equal?(subject) && h[:proxy]
        if (own = h[:owners]) && (mine = own.find { |o, _| o.equal?(listener) })
          h = mine.last
        end
        mode = listener.is_a?(Character) ? ::YamiMUD::Presentation::Prefs.get(@engine, listener, "combat") : "standard"
        mode = ::YamiMUD::Presentation::Prefs::COMBAT_ALIASES.fetch(mode, mode) # (1.0.0: minimal is compact)
        h[mode] || (mode == "technical" && h["detailed"]) || h["standard"]
      end

      # {@role} -> the reader's theme (Presentation::Theme).
      def themed(listener, text)
        return text unless text.include?("{@")

        theme = listener.is_a?(Character) ? @engine.presentation.theme_of(listener) : ::YamiMUD::Presentation::Theme::DEFAULT
        text.gsub(::YamiMUD::Presentation::Messages::ROLE) { theme[Regexp.last_match(1)].to_s }
      end

      # Sentences start with a capital, after any colour code.
      def cap(text) = text.sub(/\A((?:\{[a-z_#0-9]+\})*)([a-z])/) { "#{Regexp.last_match(1)}#{Regexp.last_match(2).upcase}" }

      # What an attack is called in the exchange, first found of:
      #   the action's own verb (messages: { verb: "earthshatter" });
      #   the weapon profile's noun (noun: "lance of light");
      #   for a ranged weapon (a bow, a gun; thrown weapons keep their
      #   profile's name), what it looses: its ammunition ("arrow",
      #   "bolt"), else "shot";
      #   for a weaponless attack with a projectile (a firebolt, a spell,
      #   a creature's spit), the projectile type's noun;
      #   the profile's name (slash, bite);
      #   the action's name (shockwave), or "attack" for the basic attack.
      # Weaponless abilities never become "shots": an action's range or a
      # natural profile's range is not a weapon.
      def strike_noun(a)
        mv = (a.defn["messages"] || {})["verb"]
        return mv.to_s if mv

        prof = a.profile || {}
        return prof["noun"].to_s if prof["noun"]

        weapon = prof["source"] == "weapon"
        if weapon && !prof["throwable"] && ranged_weapon_profile?(prof)
          ammo = prof["ammo"].is_a?(Hash) ? prof["ammo"]["type"] : nil
          return ammo ? ammo.to_s.tr("_", " ") : "shot"
        end
        if !weapon && (pid = prof["projectile"] || a.defn["projectile"]) && (pd = @defs.projectile(pid)) && pd["noun"]
          return pd["noun"].to_s.sub(/\A(?:a|an|the) /, "")
        end
        return prof["profile"].to_s if prof["profile"]

        a.defn.id.to_s == "attack" ? "attack" : a.name.to_s.downcase
      end

      # A weapon profile that shoots (its own range, rooms or ammunition; an
      # action's range merged into a melee profile doesn't count).
      def ranged_weapon_profile?(prof)
        return true if prof["ammo"] || prof["rooms"]

        r = prof["range"]
        r.is_a?(Hash) ? r["max_m"].to_f.positive? : !r.nil?
      end

      def upfirst(s) = s.empty? ? s : s[0].upcase + s[1..]

      def possessive(e) = e.respond_to?(:pn_s) ? e.pn_s : (e.name.end_with?("s") ? "#{e.name}'" : "#{e.name}'s")

      SEVERITY_WORDS = [[0, "barely scratches"], [3, "grazes"], [8, "hits"], [15, "wounds"], [25, "badly wounds"],
                        [40, "devastates"]].freeze

      def severity(defender, amount)
        m = rpg.resource_max(defender, vital_id(defender)).to_f
        pct = m.positive? ? 100.0 * amount / m : 10
        SEVERITY_WORDS.reverse.find { |min, _| pct >= min }&.last || "hits"
      end

      # One exchange, told to the attacker, the defender and onlookers
      # (1.0.0: in the reader's colours, compact, standard or detailed).
      # Numbers go only to the two involved; onlookers learn words, and a
      # shot from out of sight never names its shooter.
      def strike_messages(a, o)
        attacker = a.actor
        d = o.defender
        # An area attack by someone standing in the same room is told with
        # its maker and name (Grakk's earthshatter) to each reader who can
        # perceive the maker (appearance: darkness, concealment, disguises
        # and names resolve per reader), and anonymously ("the attack") to
        # those who can't; from another room it stays anonymous.
        same_room = attacker.room.equal?(d.room)
        area_here = o.projectile && o.projectile[:kind] == :area && same_room
        remote = (o.projectile && !area_here) || !same_room
        named = strike_variants(a, o, remote)
        if area_here
          anon = strike_variants(a, o, true)
          tell(attacker, named[:mine]) if named[:mine]
          listeners(d).each do |e|
            next unless Combatant.speaks?(e)

            t = maker_seen_by?(e, attacker) ? named[:theirs] : anon[:theirs]
            deliver(e, t, d) if t
          end
          except = listeners(attacker) + listeners(d)
          d.room.contents.each do |c|
            next unless c.is_a?(Character) && except.none? { |x| x.equal?(c) }

            t = maker_seen_by?(c, attacker) ? named[:others] : anon[:others]
            deliver(c, t, nil) if t
          end
        else
          tell(attacker, named[:mine]) if named[:mine]
          tell(d, named[:theirs]) if named[:theirs]
          except = listeners(attacker) + listeners(d)
          tell_room(d.room, named[:others], except: except) if named[:others]
          tell_room(attacker.room, named[:others], except: except) if named[:others] && !remote && !same_room
        end
        weapon_flourish(attacker, a) if named[:kind] == :hit
      end

      # Whether `reader` perceives who made an attack in their room: by
      # appearance's rules when it is active (darkness, hiding, invisibility,
      # blindness), else combat's own (hidden or invisible).
      def maker_seen_by?(reader, attacker)
        return true if reader.equal?(attacker) || controller_of(attacker).equal?(reader)

        app = @engine.appearance
        if app&.active? && reader.is_a?(Actor)
          app.perception(reader, attacker) != :none
        else
          visible_in?(reader, attacker, 0)
        end
      end

      # The three tellings of an exchange (attacker, defender, onlookers),
      # named or, when `remote`, anonymous.
      def strike_variants(a, o, remote)
        attacker = a.actor
        d = o.defender
        msg = @engine.presentation.messages
        verb = strike_noun(a)
        part = o.part ? " #{part_name(d, o.part)}" : ""
        thing = o.projectile && o.projectile[:kind] == :projectile ? (projectiles_noun(o) || "the shot") : nil
        amount = o.final.to_f.positive? ? o.final.round : nil
        v = { attacker: attacker.pn, attackers: possessive(attacker), defender: d.pn, action: verb,
              thing: upfirst(thing || "the attack") }
        them = o.part ? "#{possessive(d)}#{part}" : d.name
        you = o.part ? "your#{part}" : "you"
        kind = case o.contact
               when "hit", "glancing", "partial" then :hit
               when "dodged", "blocked", "parried" then :avoid
               when "obstacle" then :cover
               when "prevented" then :prevented
               else :miss
               end
        mine, theirs, others = case kind
                               when :hit
                                 v[:severity] = o.contact == "glancing" ? "grazes" : severity(d, o.final.to_f)
                                 if remote
                                   [msg.fill("combat.hit.remote", v.merge(target: them)), msg.fill("combat.hit.remote_incoming", v.merge(target: you)),
                                    msg.fill("combat.hit.remote", v.merge(target: them))]
                                 else
                                   [msg.fill("combat.hit.you", v.merge(target: them)), msg.fill("combat.hit.incoming", v.merge(target: you)),
                                    msg.fill("combat.hit.others", v.merge(target: them))]
                                 end
                               when :avoid
                                 word = o.contact.delete_suffix("ed").sub(/\Adodg\z/, "dodge").sub(/\Aparri\z/, "parry")
                                 v.merge!(avoid: word, avoids: word.end_with?("y") ? "#{word[0..-2]}ies" : "#{word}s",
                                          source: remote ? "it" : "#{possessive(attacker)} #{verb}")
                                 [msg.fill("combat.avoid.you", v), msg.fill("combat.avoid.incoming", v),
                                  msg.fill("combat.avoid.others", v.merge(source: remote ? "an attack" : v[:source]))]
                               when :cover then %w[you incoming others].map { |w| msg.fill("combat.cover.#{w}", v) }
                               when :prevented then [o.chances[:prevented] || "Something prevents the attack.", nil, nil]
                               else
                                 [msg.fill("combat.miss.you", v), remote ? nil : msg.fill("combat.miss.incoming", v),
                                  remote ? nil : msg.fill("combat.miss.others", v)]
                               end
        mine = nil if remote && !visible_in?(controller_of(attacker), d, o.rooms.to_i) # (how a shot ended out of sight)
        crit = o.crit && kind == :hit ? " {@critical}#{msg.fill('combat.critical')}{x}" : ""
        num = amount ? " {@emphasis}(#{amount}){x}#{crit}" : crit
        result = { hit: amount ? "-#{amount}#{o.crit ? '!' : ''}" : "hit", avoid: o.contact, miss: "miss", cover: "cover" }[kind] || "-"
        cv = v.merge(attacker: remote ? (thing || "attack") : attacker.pn, result: result)
        # onlookers learn no numbers, in compact form either
        ov = cv.merge(result: kind == :hit ? (o.crit ? "hit!" : "hit") : result)
        roles = { hit: %w[you_hit hit_you], avoid: %w[avoid avoid], miss: %w[dim dim] }[kind] || %w[others others]
        line = lambda do |text, role, compact, detail|
          next nil if text.nil? || text.empty?

          { "standard" => "{@#{role}}#{text}{x}#{detail ? num : ''}",
            "detailed" => "{@#{role}}#{text}{x}#{detail ? "#{num}#{note(o, detail)}" : ''}",
            "technical" => "{@#{role}}#{text}{x}#{detail ? "#{num}#{note(o, detail, technical: true)}" : ''}",
            "compact" => compact && "{@#{role}}#{compact}{x}" }
        end
        others_v = line.(others, "others", msg.fill("combat.compact.others", ov), nil)
        mine_v = line.(mine, roles[0], msg.fill("combat.compact.you", cv), :attacker)
        theirs_v = line.(theirs, roles[1], msg.fill("combat.compact.incoming", cv), :defender)
        if others
          # A companion's side (its owner, a mount's rider): told what happened to their companion, by name, in
          # their companion colour when it attacks and their incoming colour when it is attacked, with the amount.
          ours = line.(others, "companion", msg.fill("combat.compact.others", cv), :attacker)
          hurt = line.(others, roles[1] == "hit_you" ? "hit_you" : roles[1], msg.fill("combat.compact.others", cv), :defender)
          mine_v[:proxy] = ours if mine_v && companion?(attacker)
          theirs_v[:proxy] = hurt if theirs_v && companion?(d)
          owners = {}
          owners[owner_of_companion(attacker)] = ours if companion?(attacker)
          owners[owner_of_companion(d)] = hurt if companion?(d)
          owners.delete(nil)
          others_v[:owners] = owners.to_a unless owners.empty?
        end
        { mine: mine_v, theirs: theirs_v, others: others_v, kind: kind }
      end

      # A companion, or a living mount (told of by name to its rider, like a
      # companion; a machine's pilot still hears "you" of the machine).
      def companion?(e)
        cs = @engine.companions
        return true if cs.respond_to?(:companion?) && cs.companion?(e)

        e.is_a?(Mobile) && e.vehicle_data? && (vs = @engine.vehicles).enabled? && vs.biological?(e)
      rescue NoMethodError
        false
      end
      def owner_of_companion(e) = YamiMUD.best_effort("combat: companion owner") { @engine.companions.owner_of(e) }

      def note(o, who, technical: false)
        n = technical ? technical_note(o, who) : detail_note(o, who)
        n.empty? ? "" : " {@dim}[#{n}]{x}"
      end

      # (1.0.0) The technical mode's note: the detailed one, plus what else
      # the reader's own side of the exchange may know. Both sides: the body
      # part and the damage dealt by type (from the resolved components).
      # The attacker: their critical chance and how much was prevented in
      # all. The defender: what prevented it, source by source (armour,
      # resistance, durability, shield, immunity; vulnerability added).
      # Onlookers get no note at all.
      def technical_note(o, who)
        bits = [detail_note(o, who)]
        bits << "crit #{(o.chances[:crit].to_f * 100).round}%" if who == :attacker && o.chances[:crit]
        bits << "at #{o.part.to_s.tr('_', ' ')}" if o.part.is_a?(String) || o.part.is_a?(Symbol)
        comps = Array(o.components).select { |c| c.is_a?(Hash) && c["type"] }
        unless comps.empty?
          by_type = comps.group_by { |c| c["type"].to_s }.map { |t, cs| [t, cs.sum { |c| c["final"].to_f }] }
          bits << by_type.map { |t, n| "#{t.tr('_', ' ')} #{tech_num(n)}" }.join(" + ")
        end
        prevented = comps.empty? ? (o.raw.to_f - o.final.to_f) : comps.sum { |c| c["raw"].to_f - c["final"].to_f }
        if who == :defender && !comps.empty?
          src = mitigation_sources(comps)
          bits << "prevented #{tech_num(prevented)}: #{src.map { |k, n| "#{k} #{tech_num(n)}" }.join(', ')}" if prevented.round(1).positive? && !src.empty?
          vuln = comps.sum { |c| [-c.dig("by", "resistance").to_f, 0].max }
          bits << "vulnerable +#{tech_num(vuln)}" if vuln.round(1).positive?
        elsif prevented.round(1).positive?
          bits << "prevented #{tech_num(prevented)}"
        end
        bits.reject { |b| b.to_s.empty? }.join(", ")
      end

      SOURCES = { "armor" => "armour", "resistance" => "resistance", "durability" => "durability", "shield" => "shield" }.freeze

      # What prevented damage, summed over the components: immunity takes a
      # component whole; otherwise each stage's share as mitigation recorded
      # it, scaled down where the floor let some through again, and "other"
      # for what a pack's mitigation formula took beyond the stages.
      def mitigation_sources(comps)
        out = Hash.new(0.0)
        comps.each do |c|
          raw = c["raw"].to_f
          actual = raw - c["final"].to_f
          if c["immune"]
            out["immunity"] += raw
            next
          end
          by = c["by"].is_a?(Hash) ? c["by"] : {}
          pos = by.select { |_, n| n.to_f.positive? }
          neg = by.values.sum { |n| [n.to_f, 0].min }
          want = [actual - neg, 0.0].max
          have = pos.values.sum(&:to_f)
          scale = have > want && have.positive? ? want / have : 1.0
          pos.each { |k, n| out[SOURCES[k] || k] += n.to_f * scale }
          out["other"] += want - have if want - have > 0.05
        end
        out.select { |_, n| n.round(1).positive? }.sort_by { |_, n| -n }
      end

      def tech_num(n) = (n.to_f.round(1) == n.to_f.round ? n.to_f.round.to_s : n.to_f.round(1).to_s)

      # The detailed mode's note: what the attacker or the defender may know
      # of this exchange (their own chances and the damage dealt).
      def detail_note(o, who)
        bits = []
        bits << "hit #{(o.chances[:hit].to_f * 100).round}%" if who == :attacker && o.chances[:hit]
        bits << "defence #{(o.chances[:defense].to_f * 100).round}%" if who == :defender && o.chances[:defense]
        bits << "#{o.raw.round} before armour" if o.raw && o.final && o.raw.to_f.round != o.final.to_f.round
        bits.join(", ")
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
