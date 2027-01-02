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
      # Variants may also carry "cinematic"; side: (:mine,
      # :theirs, :others), cat: (a filter: :miss, :ticks, :healing...),
      # important: (never filtered), ctx: (the exchange, for condensing
      # and for each reader's relation to its maker), party: (variants for
      # the maker's party, with numbers) and by_rel: (variants by the
      # reader's relation: :party, :ally, :enemy, :other). {!glyph} marks
      # become each reader's symbols (Presentation::CombatText).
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
        r = reader_of(listener)
        if text.is_a?(Hash)
          return if held_back?(listener, text, subject, r)

          t = pick_variant(listener, text, subject, r)
        else
          t = text
        end
        return if t.nil? || t.empty?

        tag = line_tag(listener, t)
        # names as this reader knows them before the layout, so a
        # line is wrapped at the width it really has ("a tall, silver-haired
        # woman" is not the length of her reference)
        t = resolve_names(listener, t)
        lines = lay_out(listener, variant_meta(listener, text, subject), t, subject, r)
        blank = lines.first == "" ? "\n" : "" # (a blank line before: part of the same message)
        body = blank.empty? ? lines : lines.drop(1)
        body = [first_cap(body.first.to_s), *body.drop(1)] unless body.empty?
        # the round it happens in, before its first line
        if listener.is_a?(Character) && (head = round_header(listener, r))
          say = -> { listener.send_text(themed(listener, resolve_names(listener, head))) }
          tag ? listener.tagged({ "c" => "combat", "k" => "round" }, &say) : say.call
          blank = ""
        end
        say = -> { listener.send_text(blank + cap(themed(listener, ::YamiMUD::Presentation::CombatText.glyphs(body.join("\n"), r)))) }
        tag ? listener.tagged(tag, &say) : say.call
      end

      LINE_ROLE = /\{@([a-z_]+)\}/

      # What a line of a fight is, for a web client (Session#tagged): the
      # role it is written in (you_hit, hit_you, companion, heal, dodge...),
      # and whether the blow was critical. Nil for everyone else.
      def line_tag(listener, text)
        return nil unless listener.is_a?(Character) && listener.line_labels?

        out = { "c" => "combat" }
        role = text[LINE_ROLE, 1]
        out["k"] = role if role
        out["crit"] = true if text.include?("{!crit}")
        out
      end

      def resolve_names(listener, t)
        ap = listener.respond_to?(:world) && listener.world&.appearance
        return t unless ap && t.include?(::YamiMUD::Appearance::MARK_OPEN)

        ap.resolve(t, listener)
      rescue StandardError => e
        Log.exception(e, "combat: names")
        t
      end

      # The variants a reader is given (a companion's owner, a
      # proxy): their block and heading marks, for the layout.
      def variant_meta(listener, h, subject)
        return h unless h.is_a?(Hash)

        h = h[:proxy] if subject && !listener.equal?(subject) && h[:proxy]
        if (own = h[:owners]) && (mine = own.find { |o, _| o.equal?(listener) })
          h = mine.last
        end
        h
      end

      # proxy: the variants for those who hear through the subject (a
      # companion's owner, a mount's rider); owners: variants for owners of
      # a companion who watch it fight.
      def pick_variant(listener, h, subject, r = reader_of(listener))
        h = h[:proxy] if subject && !listener.equal?(subject) && h[:proxy]
        if (own = h[:owners]) && (mine = own.find { |o, _| o.equal?(listener) })
          h = mine.last
        end
        rel = nil
        if h[:party] || h[:by_rel] || h[:ctx]
          ctx = h[:ctx] || {}
          rel = relation_cached(listener, ctx) if ctx[:attacker] && h[:side] == :others
          h = h[:party] if h[:party] && rel == :party
          h = h[:by_rel][rel || :other] || h[:by_rel][:other] || {} if h[:by_rel]
        end
        # (a mode's variant: false says nothing in that mode; missing, the
        # nearest: technical as detailed, then standard)
        mode = r.mode
        t = h[mode]
        t = h["detailed"] if t.nil? && mode == "technical"
        t = h["standard"] if t.nil?
        return nil if t == false
        return t unless t && rel && t.include?("{@others}")

        # onlookers' lines in the colour of who is acting, to them
        role = { party: "ally", ally: "ally", enemy: "hostile" }[rel]
        role ? t.gsub("{@others}", "{@#{role}}") : t
      end

      # {@role} -> the reader's theme (Presentation::Theme).
      def themed(listener, text)
        return text unless text.include?("{@")

        theme = listener.is_a?(Character) ? (reader_of(listener).theme || @engine.presentation.theme_of(listener)) : ::YamiMUD::Presentation::Theme::DEFAULT
        text.gsub(::YamiMUD::Presentation::Messages::ROLE) { theme[Regexp.last_match(1)].to_s }
      end

      # Sentences start with a capital, after any colour code.
      def cap(text) = text.sub(/\A((?:\{[a-z_#0-9]+\})*)([a-z])/) { "#{Regexp.last_match(1)}#{Regexp.last_match(2).upcase}" }

      # The first letter of a line laid out: past its indent, its
      # marks and its colour tags ("  ◦ A bulwark hound's...").
      def first_cap(line) = line.sub(/\A((?: |\{[!@]?[a-z_#0-9]+\}\s?)*)([a-z])/) { "#{Regexp.last_match(1)}#{Regexp.last_match(2).upcase}" }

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
      #
      # In the standard, cinematic and detailed modes a sentence
      # narrates what happened (Presentation::Narration, or the message
      # templates a builder has replaced), and those involved get its
      # result on a line of its own: "  ↳ 27 slashing damage [CRITICAL]".
      # The maker's party gets the numbers of their own side's blows too;
      # other onlookers never do. The compact mode keeps one line.
      def strike_variants(a, o, remote)
        attacker = a.actor
        d = o.defender
        msg = @engine.presentation.messages
        verb = strike_noun(a)
        part = o.part ? " #{part_name(d, o.part)}" : ""
        thing = o.projectile && o.projectile[:kind] == :projectile ? (projectiles_noun(o) || "the shot") : nil
        amount = o.final.to_f.positive? ? o.final.round : nil
        ability = ability_action?(a.defn)
        v = { attacker: attacker.pn, attackers: possessive(attacker), defender: d.pn, action: verb,
              thing: upfirst(thing || "the attack") }
        them = o.part ? "#{possessive(d)}#{part}" : d.name
        you = o.part ? "your#{part}" : "you"
        kind = case o.contact
               when "hit", "glancing", "partial" then :hit
               when "dodged", "blocked", "parried" then (o.contact == "blocked" && amount ? :hit : :avoid)
               when "obstacle" then :cover
               when "prevented" then :prevented
               else :miss
               end
        kind = :avoid if kind == :hit && o.contact == "blocked" && !amount
        customs = {}
        custom = ->(id) { customs.fetch(id) { customs[id] = msg.template(id)[1] != "engine" } }
        own = a.defn["messages"].is_a?(Hash) ? a.defn["messages"] : nil
        base_facts = nil
        # (only the views someone will read are narrated: a creature hit by a
        # player has no reader of its own)
        reads = ->(e) { listeners(e).any? { |x| x.is_a?(Character) } }
        need = { [true, false] => reads.(attacker), [false, true] => reads.(d) }
        narrate = lambda do |att_you, def_you, mode|
          next "" if need[[att_you, def_you]] == false

          base_facts ||= narration_facts(a, o, d, att_you: false, def_you: false, mode: "standard")
          narrate(a, o, att_you, def_you, mode, own, base_facts)
        end
        tell3 = lambda do |mode|
          case kind
          when :hit
            v[:severity] = o.contact == "glancing" ? "grazes" : severity(d, o.final.to_f)
            if remote
              [msg.fill("combat.hit.remote", v.merge(target: them)), msg.fill("combat.hit.remote_incoming", v.merge(target: you)),
               msg.fill("combat.hit.remote", v.merge(target: them))]
            else
              [custom.("combat.hit.you") ? msg.fill("combat.hit.you", v.merge(target: them)) : narrate.(true, false, mode),
               custom.("combat.hit.incoming") ? msg.fill("combat.hit.incoming", v.merge(target: you)) : narrate.(false, true, mode),
               custom.("combat.hit.others") ? msg.fill("combat.hit.others", v.merge(target: them)) : narrate.(false, false, mode)]
            end
          when :avoid
            word = o.contact.delete_suffix("ed").sub(/\Adodg\z/, "dodge").sub(/\Aparri\z/, "parry")
            v.merge!(avoid: word, avoids: word.end_with?("y") ? "#{word[0..-2]}ies" : "#{word}s",
                     source: remote ? "it" : "#{possessive(attacker)} #{verb}")
            if remote
              [msg.fill("combat.avoid.you", v), msg.fill("combat.avoid.incoming", v), msg.fill("combat.avoid.others", v.merge(source: "an attack"))]
            else
              [custom.("combat.avoid.you") ? msg.fill("combat.avoid.you", v) : narrate.(true, false, mode),
               custom.("combat.avoid.incoming") ? msg.fill("combat.avoid.incoming", v) : narrate.(false, true, mode),
               custom.("combat.avoid.others") ? msg.fill("combat.avoid.others", v) : narrate.(false, false, mode)]
            end
          when :cover then %w[you incoming others].map { |w| msg.fill("combat.cover.#{w}", v) }
          when :prevented then [o.chances[:prevented] || "Something prevents the attack.", nil, nil]
          else
            if remote
              [msg.fill("combat.miss.you", v), nil, nil]
            else
              [custom.("combat.miss.you") ? msg.fill("combat.miss.you", v) : narrate.(true, false, mode),
               custom.("combat.miss.incoming") ? msg.fill("combat.miss.incoming", v) : narrate.(false, true, mode),
               custom.("combat.miss.others") ? msg.fill("combat.miss.others", v) : narrate.(false, false, mode)]
            end
          end
        end
        mine, theirs, others = tell3.("standard")
        # (the cinematic sentences and the breakdown only when someone who
        # will read this exchange reads them: most rooms have no one who does)
        modes = reader_modes(attacker, d)
        cine = modes.key?("cinematic") && %i[hit avoid miss].include?(kind) && !remote
        cmine, ctheirs, cothers = cine ? tell3.("cinematic") : [mine, theirs, others]
        detailed = modes.key?("detailed") || modes.key?("technical")
        mine = cmine = nil if remote && !visible_in?(controller_of(attacker), d, o.rooms.to_i) # (how a shot ended out of sight)
        result = { hit: amount ? "-#{amount}#{o.crit ? '!' : ''}" : "hit", avoid: o.contact, miss: "miss", cover: "cover" }[kind] || "-"
        cv = v.merge(attacker: remote ? (thing || "attack") : attacker.pn, result: result)
        # onlookers learn no numbers, in compact form either
        ov = cv.merge(result: kind == :hit ? (o.crit ? "hit!" : "hit") : result)
        roles = { hit: %w[you_hit hit_you], avoid: [avoid_role(o), avoid_role(o)], miss: %w[miss miss] }[kind] || %w[others others]
        others_role = kind == :miss ? "miss" : "others"
        # a machine's attacks (a mech, a tank) marked as such for onlookers
        mech = mechanical?(attacker)
        if mech && others
          others = "{!vehicle} #{others}"
          cothers = "{!vehicle} #{cothers}" if cothers
          others_role = "vehicle" if kind == :hit
        end
        opening = kind == :avoid && %w[parried dodged].include?(o.contact) && o.defense_result && !a.data[:counter] &&
                  policy("defense")["counter_window"].to_f.positive?
        # (a companion's technique is told like its blows: condensed for the
        # room, in full to its owner)
        important = o.crit || (ability && !companion?(attacker)) || (d.world && !alive?(d))
        res = ->(role, who) { amount ? result_line(o, role, who: who) : nil }
        staged = staged?(a)
        line = lambda do |text, ctext, role, compact, who, res_role|
          next nil if text.nil? || text.empty?

          r = who ? res.(res_role, who) : nil
          if r && staged && res_role != "companion" # (1.0.35: in the sentence)
            text = told_with_damage(text, o, who)
            ctext &&= told_with_damage(ctext, o, who)
            r = nil
          end
          tag = who == :defender && opening ? " {@good}[#{term('opening')}]{x}" : ""
          # a critical blow and a companion's own blow are marked in
          # every mode, not only in colour
          mark = o.crit && kind == :hit ? "{!crit} " : (role == "companion" ? "{!companion} " : "")
          std = "{@#{role}}#{mark}#{text}{x}#{tag}"
          cin = "{@#{role}}#{mark}#{ctext || text}{x}#{tag}"
          detail = who ? note(o, who) : ""
          tech = who ? note(o, who, technical: true) : ""
          brk = who && amount && detailed ? breakdown_line(a, o, who) : nil
          { "standard" => [std, r].compact.join("\n"),
            "cinematic" => [cin, r].compact.join("\n"),
            "detailed" => r ? [std, "#{r}#{detail}", brk].compact.join("\n") : [std + detail, brk].compact.join("\n"),
            "technical" => r ? [std, "#{r}#{tech}", brk].compact.join("\n") : [std + tech, brk].compact.join("\n"),
            "compact" => compact ? "{@#{role}}#{compact}{x}" : false }
        end
        base_ctx = { attacker: attacker, label: attacker.pn, amount: o.final.to_f,
                     basic: (basic_action?(a.defn) || companion?(attacker)) && !o.crit && !important,
                     companion: companion?(attacker) }
        # one area attack's blows on others, gathered for onlookers
        # into one line (a quake through eight players and their companions
        # was sixteen); a blow that kills is told by itself
        if area_action?(a) && !remote && !(d.world && !alive?(d))
          noun = (ability ? ability_noun(a) : strike_noun(a)).to_s
          base_ctx[:area] = { key: a.id, attacker: attacker, name: a.name.to_s, noun: noun, defender: d, hit: kind == :hit, crit: o.crit && kind == :hit }
        end
        others_v = line.(others, cothers, others_role, msg.fill("combat.compact.others", ov), nil, nil)
        if others_v
          others_v.merge!(side: :others, ctx: base_ctx, important: important, cat: kind == :miss ? :miss : nil)
          if amount && !remote
            # the maker's party sees their side's numbers
            party = line.(others, cothers, "ally", msg.fill("combat.compact.others", cv), :attacker, "ally")
            others_v[:party] = party.merge("detailed" => party["standard"], "technical" => party["standard"], side: :others, ctx: base_ctx) if party
          end
        end
        mine_v = line.(mine, cmine, roles[0], msg.fill("combat.compact.you", cv), :attacker, "dmg_out")
        mine_v&.merge!(side: :mine, important: important || ability, cat: kind == :miss ? :miss : nil, ctx: base_ctx.merge(basic: false))
        theirs_v = line.(theirs, ctheirs, roles[1], msg.fill("combat.compact.incoming", cv), :defender, "dmg_in")
        theirs_v&.merge!(side: :theirs, important: important || kind == :hit, cat: kind == :miss ? :miss : nil, ctx: base_ctx.merge(basic: false))
        if others
          # A companion's side (its owner, a mount's rider): told what happened to their companion, by name, in
          # their companion colour when it attacks and their incoming colour when it is attacked, with the amount.
          ours = line.(others, cothers, "companion", msg.fill("combat.compact.others", cv), :attacker, "companion")
          hurt = line.(others, cothers, roles[1] == "hit_you" ? "hit_you" : roles[1], msg.fill("combat.compact.others", cv), :defender, "dmg_in")
          ours&.merge!(side: :mine, ctx: base_ctx.merge(companion: true, basic: basic_action?(a.defn) && !important), important: important,
                       cat: kind == :miss ? :miss : nil)
          hurt&.merge!(side: :theirs, important: important || kind == :hit, cat: kind == :miss ? :miss : nil)
          mine_v[:proxy] = ours if mine_v && companion?(attacker)
          theirs_v[:proxy] = hurt if theirs_v && companion?(d)
          owners = {}
          owners[owner_of_companion(attacker)] = ours if companion?(attacker)
          owners[owner_of_companion(d)] = hurt if companion?(d)
          owners.delete(nil)
          others_v[:owners] = owners.to_a unless owners.empty? || others_v.nil?
        end
        # which action each line belongs to: its lines are laid
        # out as one block under the action's heading
        [mine_v, theirs_v, others_v, others_v&.[](:party), mine_v&.[](:proxy), theirs_v&.[](:proxy)].compact.each { |h| h[:block_of] = a.id }
        Array(others_v&.[](:owners)).each { |_, h| h[:block_of] = a.id if h }
        { mine: mine_v, theirs: theirs_v, others: others_v, kind: kind }
      end

      def mechanical?(e) = e.respond_to?(:vehicle_data?) && e.vehicle_data? && !companion?(e)

      # The modes of everyone who may read an exchange: both sides and the
      # rooms they are in.
      def reader_modes(attacker, defender)
        out = {}
        rooms = attacker.room.equal?(defender.room) ? [attacker.room] : [attacker.room, defender.room]
        rooms.each { |room| room&.contents&.each { |c| out[reader_of(c).mode] = true if c.is_a?(Character) } }
        listeners(attacker).each { |c| out[reader_of(c).mode] = true if c.is_a?(Character) }
        listeners(defender).each { |c| out[reader_of(c).mode] = true if c.is_a?(Character) }
        out
      end

      def avoid_role(o) = { "dodged" => "dodge", "parried" => "parry", "blocked" => "block" }[o.contact] || "avoid"

      # One view's sentence (Presentation::Narration), from the exchange's
      # facts (worked out once per exchange; the cinematic mode adds the
      # attacker's form, size and surroundings).
      def narrate(a, o, att_you, def_you, mode, own, base = nil)
        n = narration or return ""
        f = (base || narration_facts(a, o, o.defender, att_you: false, def_you: false, mode: "standard")).dup
        f.att_you = att_you
        f.def_you = def_you
        f.mode = mode
        if mode == "cinematic"
          f.form = transformation_phrase(a.actor)
          f.env = environment_phrase(o.defender || a.actor)
          f.size_diff = size_diff(a.actor, o.defender)
        end
        n.sentence(f, own: own)
      rescue StandardError => e
        Log.exception(e, "combat: narration")
        ""
      end

      # A blow of an action told by its stages, with its damage in
      # the sentence: "..., dealing 32 piercing damage."
      def told_with_damage(text, o, who)
        comps = Array(o.components).select { |c| c.is_a?(Hash) }
        words = ::YamiMUD::Presentation::CombatText.damage_words(comps, o.final.to_f)
        absorbed = comps.sum { |c| c["absorbed"].to_f }.round
        inj = who == :attacker && o.injury ? (@defs.injury(o.injury["type"].to_s)&.name || o.injury["type"]).to_s.downcase : nil
        out = "#{text.sub(/[.!]\z/, '')}, dealing #{words} #{term('damage')}#{" and leaving #{article(inj)}" if inj}#{o.crit ? '!' : '.'}"
        out << " {@critical}[#{term('critical')}]{x}" if o.crit
        out << " {@absorb}(#{absorbed} #{term('absorbed')}){x}" if absorbed.positive?
        out
      end

      # "  ↳ 27 slashing damage [CRITICAL] (12 absorbed) · Deep cut"
      def result_line(o, role, who:)
        comps = Array(o.components).select { |c| c.is_a?(Hash) }
        words = ::YamiMUD::Presentation::CombatText.damage_words(comps, o.final.to_f)
        crit = o.crit ? " {@critical}[#{term('critical')}]{x}" : ""
        absorbed = comps.sum { |c| c["absorbed"].to_f }
        abs = absorbed.round.positive? ? " {@absorb}(#{absorbed.round} #{term('absorbed')}){x}" : ""
        block = o.contact == "blocked" ? " {@block}[BLOCKED]{x}" : (o.contact == "glancing" ? " {@dim}[GLANCING]{x}" : "")
        inj = who == :attacker && o.injury ? " {@dim}·{x} {@status}#{@defs.injury(o.injury['type'].to_s)&.name || o.injury['type']}{x}" : ""
        "  {!result} {@#{role}}#{words} #{term('damage')}{x}#{crit}#{block}#{abs}#{inj}"
      end

      # The detailed modes' breakdown, from what the resolution
      # recorded: the attacker's base damage, statistic bonus, critical and
      # other multipliers, and how much was prevented in all; the
      # defender's incoming damage and what prevented it, source by source.
      # Never an opponent's statistics.
      def breakdown_line(a, o, who)
        comps = Array(o.components).select { |c| c.is_a?(Hash) && c["type"] }
        return nil if comps.empty?

        raw = comps.sum { |c| c["raw"].to_f }
        final = o.final.to_f
        bits = []
        if who == :attacker
          base = comps.sum { |c| c["_base"].to_f }
          if base.positive?
            item = (a.profile || {})["item"] && @engine.world.find((a.profile || {})["item"])
            bits << "base #{tech_num(base)}#{item ? " (#{ANSI.strip(item.name)})" : ''}"
          end
          bonus = comps.map { |c| c["_bonus"] }.compact
          bits << "#{bonus.first.to_f >= 0 ? '+' : ''}#{(bonus.first.to_f * 100).round}% #{bonus_stats(a, comps)}" unless bonus.empty? || bonus.first.to_f.round(2).zero?
          bits << "×#{tech_num(policy('crit')['multiplier'].to_f)} critical" if o.crit
          other = comps.sum { |c| c["_pre"].to_f }
          bits << "×#{tech_num((raw / other).round(2))} other" if other.positive? && (raw / other - 1).abs > 0.02
          bits << "= #{tech_num(raw)}" if bits.size > 1
          prevented = raw - final
          bits << "prevented #{tech_num(prevented)}" if prevented.round(1).positive?
        else
          bits << "#{tech_num(raw)} incoming"
          mitigation_sources(comps).each { |k, n| bits << "#{k} -#{tech_num(n)}" }
        end
        "    {@dim}#{bits.join(' · ')} → #{tech_num(final)}{x}"
      end

      # The statistics a damage bonus came from ("strength, speed").
      def bonus_stats(a, comps)
        dp = policy("damage_stats") || {}
        w = comps.first["_stat"] || comps.first["stat"] || a.defn["power"] || dp[comps.first["category"].to_s] || {}
        names = w.is_a?(Hash) ? w.keys.map { |k| (rpg.defs.stat(k.to_s)&.name || k.to_s.tr('_', ' ')).to_s.downcase } : []
        names.empty? ? "power" : names.first(3).join(", ")
      rescue StandardError
        "power"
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

      # The technical mode's note: the detailed one, plus what else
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
          "timing" => a.data[:timing]&.transform_values { |v| v.is_a?(Numeric) ? v.round(3) : v }, "detected" => o.detected, "defense" => o.defense,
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
        round_payload(out, cb) # (1.0.35)
        hud_payload(out, char, cb, t)
        out.compact
      end

      # The combat HUD's structured part of Char.Combat: a boss's
      # health, phase and target (bosses and elites only: other foes are
      # shown by a condition word, never a number), and the reader's own
      # effects with their time left and stacks. Clients draw these; they
      # never need to read the narration for numbers.
      def hud_payload(out, char, cb, t)
        if t && out["target"] && out["target"]["name"] != "someone" && (rank = combat_rank(t))
          pct = health_pct(t).round
          out["target"]["health"] = pct
          st = boss_status(t)
          out["boss"] = { "name" => ANSI.strip(t.name.to_s), "rank" => rank, "label" => rank_label(rank), "health" => pct,
                          "phase" => st[:phase], "phase_label" => st[:label], "target" => boss_target_words(char, t),
                          "notes" => Array(st[:notes]).first(3) }.compact
        end
        fx = active_effects(cb)
        out["effects"] = fx.first(16).map { |e| e.merge("left" => e["left"]&.ceil) }.map(&:compact) unless fx.empty?
        # (the names of what is cooling down: clients show names, never ids)
        if out["cooldowns"]
          out["cooldown_names"] = out["cooldowns"].keys.to_h { |id| [id, @defs.action(id.to_s.split("@").first)&.name || id.to_s.tr("_", " ")] }
        end
      rescue StandardError => e
        Log.exception(e, "combat: HUD payload")
      end

      # The combat line above a Telnet prompt (display: combat_hud
      # on): the fight, the boss, your effects and cooldowns, in a line.
      def hud_line(char, f)
        cb = combatant_of(char)
        return nil unless engaged?(cb)

        r = reader_of(char)
        fi = fighter(cb)
        parts = []
        if (t = fi.target)
          level = target_view(char, cb, t)
          if level != :none
            if combat_rank(t)
              st = boss_status(t)
              pct = health_pct(t)
              ph = boss_phase_words(st)
              bar = r.sr ? "" : "#{::YamiMUD::Presentation::CombatText.bar(pct, 10, r, role: pct < 33 ? 'bad' : 'health')} "
              parts << "{@boss}#{ANSI.strip(t.name.to_s)}{x} #{bar}#{pct.round}%#{ph ? " #{ph}" : ''}"
            else
              parts << "{@hostile}#{target_label(char, t, level, t.room.equal?(cb.room) ? 0 : distance_rooms(cb, t))}{x} #{level == :full ? condition_word(t) : ''}".strip
            end
          end
        end
        if (rn = round_number(fi.engagement)) # (1.0.35)
          st = stage_rounds(fi.current)
          doing = st && !(fi.current.defn["auto"] && st[:stage] == "executing") ? " #{fi.current.name}#{%w[preparing recovering].include?(st[:stage]) ? " #{st[:stage]} #{st[:left]}" : ''}" : ""
          parts << "{@dim}R#{rn}{x}#{doing}#{fi.queue.empty? ? '' : " > #{fi.queue.first.name}"}"
        end
        fx = active_effects(cb).first(4).map { |e| "#{e['name']}#{e['left'] ? " #{e['left'].ceil}s" : ''}#{e['stacks'] ? " x#{e['stacks']}" : ''}" }
        parts << "{@status}#{fx.join(', ')}{x}" unless fx.empty?
        cds = (cb.combat_data["cd"] || {}).filter_map do |id, at|
          left = at.to_f - wall_now
          left.positive? && (d = @defs.action(id.to_s.split("@").first)) ? "#{d.name} #{left.ceil}s" : nil
        end
        parts << "{@dim}#{cds.first(3).join(', ')}{x}" unless cds.empty?
        return nil if parts.empty?

        prefix = r.sr ? "Combat: " : (r.unicode ? "⚔ " : "> ")
        f.truncate(themed(char, "#{prefix}#{parts.join(" {@dim}#{f.separator.strip}{x} ")}"), f.width)
      rescue StandardError => e
        Log.exception(e, "combat: HUD line")
        nil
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

      # What this combatant can do now. (1.0.11) Only what it may use: not
      # a creature's own attacks for a character, not a technique's action
      # it hasn't learned (1.0.10 listed every action of every pack).
      def available_actions(entity)
        usable_actions(entity).select { |d| restricting_state(entity, d).nil? && cooldown_left(entity, d).zero? }
      end

      # Every action this combatant may use at all, ready or not (in order).
      def usable_actions(entity)
        rpg = @engine.rpg
        gated = rpg.respond_to?(:technique_usable?)
        memo = {} # (1.0.31: each skill's value looked up once for the whole list)
        @defs.all(:action).values.select do |d|
          next false if d["users"].to_s == "npcs" && entity.is_a?(Character)
          # (natural weapons: a creature's bite and claws, not a person's)
          next false if d["uses"].to_s == "natural" && entity.is_a?(Character) && Array(proto_combat(entity)["natural"]).empty?
          next false if gated && !rpg.technique_usable?(entity, d.id, memo)

          true
        end.sort_by { |d| [d["order"].to_i, d.id] }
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
          # the automatic techniques' statuses, when they change
          if @engine.respond_to?(:autotech) && c["autotech"].is_a?(Hash) && c["autotech"]["on"]
            YamiMUD.best_effort("autotech protocol") { @engine.autotech.send_protocol(c) }
          end
          YamiMUD.best_effort("techniques protocol") { @engine.autotech.flush_techniques(c) } if @engine.respond_to?(:autotech)
          s.protocols&.msdp_update! if config("msdp", true)
        end
        # Progress bars for players with an action under way.
        @active.each_key { |a| (f = a.fighter) && f.current && mark_protocol(a) }
      end

      def register_gmcp
        on = -> { enabled? && config("gmcp", true) }
        %w[Char.Combat Char.Autotech].each { |n| @engine.register_gmcp_package(n, owner: :combat) { on.call } }
        @engine.register_gmcp_package("Char.Techniques", owner: :combat) { on.call && @engine.shortcuts.enabled? }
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
