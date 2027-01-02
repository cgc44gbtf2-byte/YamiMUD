# frozen_string_literal: true

module YamiMUD
  module Combat
    # The combat feed (mixed into Combat::System;
    # docs/PRESENTATION.md#combat-presentation): what each reader is told,
    # after the combat system has resolved it.
    #
    #   readers    each player's mode, filters, character set and theme
    #   filters    routine lines a player chose to hide or condense;
    #              important events are never filtered
    #   condensing allies' and companions' basic attacks gathered into one
    #              line every few seconds ("Party damage: 186")
    #   abilities  a header for an ability as it is used, its activation
    #              line, its cost and cooldown (detailed), its effects
    #   bosses     an announcement with health, phase and target; telegraphs
    #              of attacks being prepared; phases; victory
    #   effects    what is on you (`affects`), effects ending, abilities ready
    #   summary    what an encounter came to, when it ends
    #
    # Nothing here changes an outcome, a timer, a target, a cost or a
    # reward: it reads what combat decided and never draws on its random
    # numbers (test/unit/test_combat_feed.rb runs the same fights with and
    # without readers in every mode and compares every number).
    module Feed
      CT = ::YamiMUD::Presentation::CombatText

      BASIC_CATEGORIES = %w[basic_attack quick_attack heavy_attack unarmed_attack natural_attack ranged_attack throw counter].freeze
      RANKS = %w[elite boss world_boss].freeze
      RANK_LABELS = { "elite" => "ELITE", "boss" => "BOSS", "world_boss" => "WORLD BOSS" }.freeze
      KIND_LABELS = { "technique" => "TECHNIQUE", "spell" => "SPELL", "tech" => "TECH", "ultimate" => "ULTIMATE",
                      "ability" => "ABILITY", "defense" => "DEFENSE", "transformation" => "TRANSFORMATION" }.freeze
      TERMS = { "damage" => "damage", "absorbed" => "absorbed", "critical" => "CRITICAL", "party_damage" => "Party damage",
                "allies" => "Allies", "companions" => "Your companions", "victory" => "VICTORY", "incoming" => "INCOMING ATTACK",
                "phase" => "PHASE", "health" => "Health", "target" => "Target", "summary" => "COMBAT COMPLETE",
                "interrupted" => "INTERRUPTED", "opening" => "OPENING", "effects" => "ACTIVE EFFECTS" }.freeze
      CONDENSE_SECONDS = 3.0
      CONDENSE_ALLIES = 4 # (auto: condensed while this many allies or more fight with you)
      CONDENSE_NAMES = 6

      # -- configuration ------------------------------------------------------------------------------

      # Packs' combat_presentation settings, then the Studio's
      # combat_presentation records, merged (kept until either changes).
      def presentation_config
        sig = [@defs.object_id, live_records["combat_presentation"].object_id]
        return @pres_config[1] if @pres_config && @pres_config[0] == sig

        out = { "labels" => {}, "terms" => {}, "defaults" => {}, "bosses" => {}, "effects" => {} }
        Array(@defs.hooks[:presentation]).each { |h| merge_pres(out, h) }
        (live_records["combat_presentation"] || {}).each_value do |r|
          merge_pres(out, ::YamiMUD::Presentation::CombatText.check_config!(r.to_h))
        rescue ValidationError => e
          Log.warn("combat presentation record: #{e.message}")
        end
        @pres_config = [sig, out.freeze]
        out
      end

      def merge_pres(out, h)
        h.each { |k, v| out[k.to_s] = v.is_a?(Hash) && out[k.to_s].is_a?(Hash) ? out[k.to_s].merge(v.transform_keys(&:to_s)) : v }
      end

      def term(key) = presentation_config.dig("terms", key.to_s) || TERMS[key.to_s] || key.to_s

      # -- readers ------------------------------------------------------------------------------------

      # A reader's combat options, kept until their preferences change.
      def reader_of(listener)
        return CT::DEFAULT_READER unless listener.is_a?(Character)

        prefs = listener.respond_to?(:setting) ? listener.setting(::YamiMUD::Presentation::Prefs::KEY) : nil
        # the window's width as the client reports it now (NAWS):
        # a resized window is laid out for its new width at once
        proto = listener.session.respond_to?(:protocols) ? listener.session.protocols : nil
        key = [prefs.object_id, listener.session.object_id, @pres_config&.first, @engine.presentation.themes.object_id,
               proto.respond_to?(:width) ? proto.width.to_i : nil]
        memo = listener.instance_variable_get(:@combat_reader)
        return memo[1] if memo && memo[0] == key

        st = @engine.presentation.style_for(listener)
        get = ->(k) { ::YamiMUD::Presentation::Prefs.get(@engine, listener, k) }
        r = CT::Reader.new(mode: CT.mode(get.("combat")), unicode: st.unicode, sr: st.screen_reader, width: st.width,
                           filters: CT::FILTERS.keys.to_h { |k| [k, get.(CT.filter_pref(k))] },
                           summary: get.("combat_summary"), hud: get.("combat_hud"), theme: st.theme,
                           spacing: get.("combat_spacing"), rounds: get.("combat_rounds")).freeze
        listener.instance_variable_set(:@combat_reader, [key, r])
        r
      rescue StandardError => e
        Log.exception(e, "combat: reader options")
        CT::DEFAULT_READER
      end

      # -- relations ----------------------------------------------------------------------------------

      # How a reader stands to someone acting: :self, :party, :ally,
      # :enemy or :other.
      def relation(reader, actor)
        return :other unless reader && actor
        return :self if reader.equal?(actor) || listeners(actor).any? { |x| x.equal?(reader) }

        cb = combatant_of(reader)
        ctl = controller_of(actor)
        return :party if same_party?(reader, ctl)
        # a companion is on its owner's side: the owner's party's
        if (own = owner_of_companion(actor)) && (own.equal?(reader) || same_party?(reader, own))
          return :party
        end
        return :enemy if hostile?(cb, actor) || hostile?(actor, cb)
        return :ally if engaged?(cb) && engaged?(actor) && engagement_of(cb).equal?(engagement_of(actor)) && ally?(cb, actor)

        :other
      rescue StandardError
        :other
      end

      # A relation, kept with the line for its other variants.
      def relation_cached(reader, ctx)
        cache = (ctx[:rels] ||= {}.compare_by_identity)
        cache.fetch(reader) { cache[reader] = relation(reader, ctx[:attacker]) }
      end

      def same_party?(a, b)
        return false unless a && b && !a.equal?(b) && a.is_a?(Character) && b.is_a?(Character)

        ps = @engine.respond_to?(:parties) ? @engine.parties : nil
        ps.respond_to?(:same_party?) ? ps.same_party?(a, b) == true : false
      end

      # How many allies fight beside a reader (kept for a second). Kept
      # per combatant in its engagement: each side, and each reader on it,
      # counts its own allies (1.0.12: not one count for the engagement).
      def allies_fighting(reader)
        cb = combatant_of(reader)
        eng = engagement_of(cb) or return 0
        memo = (@ally_counts ||= {}.compare_by_identity)[cb]
        return memo[2] if memo && memo[0].equal?(eng) && clock_now - memo[1] < 1.0

        n = eng.members.keys.count { |m| !m.equal?(cb) && alive?(m) && ally?(cb, m) }
        if @ally_counts.size > 256
          now = clock_now
          @ally_counts.delete_if { |_, (e, at, _)| e.members.empty? || now - at > 5.0 }
        end
        @ally_counts[cb] = [eng, clock_now, n]
        n
      end

      # -- delivery -----------------------------------------------------------------------------------

      # Whether a line is held back for this reader: filtered out, or kept
      # for a condensed line. Important lines never are.
      def held_back?(listener, h, subject, r)
        return false unless listener.is_a?(Character)
        if h[:side] == :others && (area = h[:ctx]&.[](:area)) && !listener.equal?(h[:ctx][:attacker]) &&
           !owner_of_companion(area[:defender]).equal?(listener) && # (your own companion's blow: told by itself)
           !r.detailed? # (the detailed modes: every hit)
          return gather_area!(listener, area, h, subject)
        end
        return false if h[:important]

        cat = h[:cat]
        ctx = h[:ctx]
        side = h[:side]
        if ctx && ctx[:basic] && (side == :others || (ctx[:companion] && !listener.equal?(subject)))
          rel = side == :others ? relation_cached(listener, ctx) : :companion
          group = if rel == :companion || (side == :others && owner_of_companion(ctx[:attacker]).equal?(listener)) then "companions"
                  elsif %i[party ally].include?(rel) then "allies"
                  end
          if group
            how = r.filter(group)
            how = (allies_fighting(listener) >= CONDENSE_ALLIES ? "condense" : "show") if how == "auto"
            return true if how == "hide"
            return condense!(listener, group, ctx, rel == :party) if how == "condense"
          end
        end
        return false unless cat

        r.filter(cat.to_s) == "hide"
      end

      # -- layout (1.0.12) ----------------------------------------------------------------------------
      #
      # How one reader's feed is laid out, apart from what it says:
      #   - a block: an action's heading (an ability, an area attack) with
      #     its lines under it, indented: the narration, the damage, what it
      #     applied, each hit of a multi-hit attack;
      #   - major events stand apart (telegraphs, phases, the boss banner,
      #     victory): a blank line before them (normal), and after them and
      #     after each block (roomy); tight: none. Never two blank lines,
      #     never one between ordinary blows;
      #   - long lines wrap to the reader's width keeping their indent.
      # Compact and screen readers: no indents, no blank lines.

      MAJOR_GLYPHS = %w[telegraph victory].freeze
      MEMBER_GLYPHS = %w[effect heal fade result].freeze

      def layout_of(listener) = ((@layout ||= {}.compare_by_identity)[listener] ||= { block: nil, blank: true, after: false })

      # The lines to send for one message (blank ones as ""), laid out.
      def lay_out(listener, h, t, subject, r)
        return [t] unless listener.is_a?(Character)

        st = layout_of(listener)
        st[:seen] = clock_now
        flat = r.sr || r.compact?
        space = flat ? "tight" : r.space
        hash = h.is_a?(Hash) ? h : nil
        head_key = hash&.[](:block)
        of = hash&.[](:block_of)
        lead = t[/\A(?:\{[^}]*\})*\{!([a-z_]+)\}/, 1]
        major = hash&.[](:major) || MAJOR_GLYPHS.include?(lead)
        now = clock_now
        blk = st[:block]
        same = blk && blk[:at] == now
        member = blk && !head_key && (
          (of && of == blk[:key]) ||
          (MEMBER_GLYPHS.include?(lead) && same && (subject.nil? || subject.equal?(blk[:actor]) || subject.equal?(listener))) ||
          (hash.nil? && same && !major) # (a notice in the same moment: "You stagger!")
        )
        out = []
        if member
          body = flat || blk[:flush] ? t : t.split("\n").map { |l| "  #{l}" }.join("\n")
        elsif same && !head_key && !major && of
          # another action's line in the same moment: told as it is, the
          # block goes on under it
          body = t
        else
          blank_before = hash&.[](:flush) ? false : st[:after] || (blk && space == "roomy") || ((head_key || major) && space != "tight")
          out << "" if blank_before && !st[:blank]
          st[:after] = major && space == "roomy"
          st[:block] = head_key ? { key: head_key, actor: hash[:actor] || subject, at: now, flush: hash[:flush] } : nil
          # a heading's own further lines (its activation, its cost) under it
          body = head_key && !flat && !hash[:flush] ? t.split("\n").each_with_index.map { |l, i| i.zero? ? l : "  #{l}" }.join("\n") : t
        end
        out.concat(wrap_feed(listener, body, r).split("\n", -1))
        st[:blank] = false
        out
      end

      # Wraps to the reader's width, a wrapped line keeping its indent
      # (a result line's continuation under its words, not its arrow).
      def wrap_feed(listener, text, r)
        w = r.width.to_i
        cols = ->(x) { ::YamiMUD::ANSI.display_width(x.gsub(/\{![a-z_]+\}/, "*").gsub(/\{[^}]*\}/, "")) } # (terminal columns: wide characters take two)
        return text if w < 20 || text.split("\n").all? { |l| cols.(l) <= w }

        text.split("\n").map do |line|
          lead = line[/\A */].size
          # (an unindented line is the client's to wrap; an indented one is
          # wrapped here, or it would come back to the first column)
          next line if lead.zero? || cols.(line) <= w

          body = line[lead..]
          hang = lead + (body.start_with?("{!result}") ? 2 : 0)
          first, *rest = feed_words(body, [w - hang, 10].max)
          ["#{' ' * lead}#{first}", *rest.map { |x| "#{' ' * hang}#{x}" }].join("\n")
        end.join("\n")
      rescue StandardError
        text
      end

      # Words into lines of at most n visible characters: tags ({red},
      # {@role}, {!glyph}) take no width (a glyph: one).
      def feed_words(text, n)
        vis = ->(x) { ::YamiMUD::ANSI.display_width(x.gsub(/\{![a-z_]+\}/, "*").gsub(/\{[^}]*\}/, "")) }
        lines = []
        cur = +""
        words = text.split(/ +/).flat_map { |word| vis.(word) > n ? feed_pieces(word, n, vis) : [word] }
        words.each do |word|
          if cur.empty? then cur = word.dup
          elsif vis.(cur) + 1 + vis.(word) <= n then cur << " " << word
          else
            lines << cur
            cur = word.dup
          end
        end
        lines << cur
        lines
      end

      # A word wider than the line (CJK with no spaces, a long name) in
      # pieces that fit, never split inside a colour tag.
      def feed_pieces(word, n, vis)
        parts = word.scan(/\{[^}]*\}|./m)
        out = [+""]
        parts.each do |ch|
          out << +"" if !ch.start_with?("{") && !out.last.empty? && vis.(out.last + ch) > n
          out.last << ch
        end
        out.reject(&:empty?)
      end

      # -- condensed lines ----------------------------------------------------------------------------

      def condense!(listener, group, ctx, numbers)
        buf = ((@condensed ||= {}.compare_by_identity)[listener] ||= { since: clock_now, groups: {} })
        g = (buf[:groups][group] ||= { numbers: true, who: {} })
        g[:numbers] &&= (numbers || group == "companions")
        row = (g[:who][ctx[:label]] ||= [0, 0, 0.0])
        if ctx[:amount].to_f.positive?
          row[0] += 1
          row[2] += ctx[:amount].to_f.round # (as each blow is told: the total is the sum of what was shown)
        else
          row[1] += 1
        end
        true
      end

      def flush_condensed(force: false)
        return if @condensed.nil? || @condensed.empty?

        now = clock_now
        @condensed.delete_if do |listener, buf|
          next false unless force || now - buf[:since] >= CONDENSE_SECONDS || !listener.world

          condensed_lines(listener, buf).each { |l| listener.send_text(themed(listener, CT.glyphs(l, reader_of(listener)))) } if listener.world
          true
        end
      end

      def condensed_lines(listener, buf)
        r = reader_of(listener)
        buf[:groups].map do |group, g|
          rows = g[:who].sort_by { |_, (h, _, d)| [-d, -h] }
          # the six who did most, the rest counted: a line, not a list
          extra = rows.size > CONDENSE_NAMES ? rows.size - CONDENSE_NAMES : 0
          shown = rows.first(CONDENSE_NAMES)
          title = group == "companions" ? term("companions") : (g[:numbers] ? term("party_damage") : term("allies"))
          if g[:numbers]
            total = rows.sum { |_, (_, _, d)| d }
            per = shown.map { |who, (h, m, d)| "#{who}: #{CT.num(d)}#{h.zero? && m.positive? ? ' (missed)' : ''}" }
            per << "+#{extra} more: #{CT.num(rows.drop(CONDENSE_NAMES).sum { |_, (_, _, d)| d })}" if extra.positive?
            head = "{!party} {@ally}#{title}: #{CT.num(total)}{x}"
          else
            per = shown.map { |who, (h, m, _)| "#{who}: #{h} hit#{h == 1 ? '' : 's'}#{m.positive? ? ", #{m} miss#{m == 1 ? '' : 'es'}" : ''}" }
            per << "+#{extra} more" if extra.positive?
            head = "{!party} {@ally}#{title}{x}"
          end
          r.compact? ? "#{head} {@dim}(#{per.join(' | ')}){x}" : "#{head}\n  {@dim}#{per.join(' | ')}{x}"
        end
      end

      # -- abilities ----------------------------------------------------------------------------------

      # Whether an action is an ability (told with a header) rather than a
      # basic attack: its presentation says so, a technique uses it, it has
      # a cooldown, or it is a special action.
      def ability_action?(d)
        kind = d["presentation"].is_a?(Hash) ? d["presentation"]["kind"].to_s : ""
        return kind != "basic" unless kind.empty?
        return false if d["auto"]
        return true if technique_action?(d.id)
        return true if d["cooldown"].to_f.positive?

        %w[special].include?(d["category"].to_s)
      end

      def basic_action?(d) = !ability_action?(d) && (d["kind"].to_s == "attack") && (BASIC_CATEGORIES.include?(d["category"].to_s) || d["auto"])

      def technique_action?(id)
        r = rpg
        r.respond_to?(:technique_actions) && r.skills? ? r.technique_actions.key?(id.to_s) : false
      rescue StandardError
        false
      end

      # TECHNIQUE, SPELL, DEFENSE...: the action's own word, a pack's for
      # its category, else from what it is.
      def ability_label(d)
        pres = d["presentation"].is_a?(Hash) ? d["presentation"] : {}
        labels = presentation_config["labels"]
        kind = pres["kind"].to_s
        kind = labels.dig("categories", d["category"].to_s).to_s if kind.empty? && labels["categories"].is_a?(Hash)
        kind = (d["kind"].to_s == "defense" ? "defense" : (technique_action?(d.id) ? "technique" : "ability")) if kind.empty?
        (labels[kind] || KIND_LABELS[kind] || kind.tr("_", " ")).to_s.upcase
      end

      # The header as an ability is used: to its user (with what it costs
      # and its cooldown in the detailed modes), to its foes, and to
      # onlookers in the cinematic mode.
      def announce_ability(a)
        return if a.data[:announced]
        return announce_execution(a) unless ability_action?(a.defn)

        a.data[:announced] = true
        actor = a.actor
        label = ability_label(a.defn)
        name = a.name.to_s
        own = a.defn["messages"].is_a?(Hash) ? a.defn["messages"] : nil
        target = Array(a.targets).first
        facts = ->(att_you, mode) { narration_facts(a, nil, target, att_you: att_you, def_you: false, mode: mode) }
        build = ->(f) { narration&.activation(f, own: own) }
        if a.data[:told_preparation] # (1.0.35: its build-up was told as it began)
          build = ->(f) { (t = own&.[]("execution")) ? narration&.line(Array(t).first.then { |x| x.is_a?(Hash) ? x["text"] : x }, f) : nil }
        end
        act_mine = build.(facts.(true, "standard"))
        act_cine = build.(facts.(true, "cinematic"))
        cost = ability_cost_line(a)
        staged = staged?(a) # (1.0.35: told by its stages)
        # (one with no round of preparation: its build-up and its coming, in the same round)
        quick = staged && !a.data[:told_preparation]
        head = staged ? stage_title(quick ? "preparation" : "execution") : "{!ability} {@ability}#{label} — #{name.upcase}{x}"
        if quick
          comes = stage_line(a, "execution", att_you: true) || (a.kind == "attack" ? nil : "You use #{name}.")
          ready = "You ready #{name}."
          act_mine = [stage_line(a, "preparation", att_you: true) || act_mine || ready, stage_title("execution"), comes].compact.join("\n")
          act_cine = [stage_line(a, "preparation", att_you: true) || act_cine || ready, stage_title("execution"), comes].compact.join("\n")
        elsif staged && a.kind != "attack"
          act_mine ||= "You use #{name}."
        end
        mine = { "standard" => [head, act_mine].compact.join("\n"), "cinematic" => [head, act_cine].compact.join("\n"),
                 "detailed" => [head, act_mine, cost].compact.join("\n"), "technical" => [head, act_mine, cost].compact.join("\n"),
                 "compact" => "{!ability} {@ability}#{name}{x}", side: :mine, important: true }
        mine[:block] = a.id
        mine[:actor] = actor
        mine[:flush] = staged
        tell(actor, mine)
        act_others = build.(facts.(false, "cinematic"))
        # the build-up under every heading, not only in cinematic
        act_std = build.(facts.(false, "standard"))
        lines_of = ->(*l) { [l.first, *l.drop(1).compact].join("\n") }
        # (an attack already telegraphed is not announced again as it lands,
        # but for an area attack: the heading its results are told under)
        foe = a.data[:telegraphed] && !area_action?(a) ? false : "{!enemy} {@enemy_ability}#{title_name(actor)} — #{name.upcase}{x}"
        # other players' techniques are headed in every mode, as
        # one line (the activation sentence too in cinematic): what a party
        # member unleashes is worth seeing, unlike their ordinary blows
        friend = "{!ability} {@ally}#{actor.pn} — #{name.upcase}{x}"
        friend_short = "{!ability} {@ally}#{actor.pn}: #{name}{x}"
        friendly = { "standard" => lines_of.(friend, act_std), "cinematic" => [friend, act_others].compact.join("\n"), "compact" => friend_short }
        if companion?(actor)
          # a companion's technique: a short heading for its owner,
          # nothing for the rest of the room (its blows are condensed there)
          owner = owner_of_companion(actor)
          own_head = lines_of.("{!companion} {@companion}#{title_name(actor)} — #{name.upcase}{x}", act_std)
          quiet = { "standard" => false, "compact" => false, "cinematic" => false, "detailed" => false, "technical" => false }
          ch = quiet.merge(side: :others, ctx: { attacker: actor }, important: true,
                           owners: owner ? [[owner, { "standard" => own_head, "compact" => false, important: true, block: a.id, actor: actor }]] : [])
          tell_room(actor.room, ch, except: listeners(actor)) if actor.room
          return
        end
        others = { side: :others, important: true, ctx: { attacker: actor }, block: a.id, actor: actor,
                   by_rel: { enemy: { "standard" => foe ? lines_of.(foe, act_std) : false, "cinematic" => foe ? [foe, act_others].compact.join("\n") : act_others || false,
                                      "compact" => false },
                             party: friendly, ally: friendly, other: friendly } }
        tell_room(actor.room, others, except: listeners(actor)) if actor.room
      rescue StandardError => e
        Log.exception(e, "combat: ability header")
      end

      # An ordinary attack that took a round to prepare comes.
      def announce_execution(a)
        return unless staged?(a) && Combatant.player?(a.controller)

        a.data[:announced] = true
        tell(a.actor, { "standard" => stage_title("execution"), "compact" => false, side: :mine, block: a.id, actor: a.actor, flush: true, proxy: { "standard" => false } })
      end

      def ability_cost_line(a)
        bits = Array(a.data[:spent]).map { |r, n, _e| "#{tech_num(n)} #{resource_word(r)}" }
        cd = a.defn["cooldown"].to_f
        bits << "cooldown #{tech_num(cd)}s" if cd.positive?
        bits.empty? ? nil : "  {@dim}#{bits.join(' · ')}{x}"
      end

      def resource_word(id)
        d = rpg.defs.resource(id.to_s) if rpg.respond_to?(:defs) && rpg.defs.respond_to?(:resource)
        (d&.name || id.to_s.tr('_', ' ')).to_s.downcase
      rescue StandardError
        id.to_s.tr("_", " ")
      end

      # -- telegraphs ---------------------------------------------------------------------------------

      # An attack being prepared, as those who can see it are told. A
      # boss's or an elite's, or one that strikes a whole area, stands out
      # for whoever it threatens: who it is aimed at, whether it covers the
      # area, how long until it lands and whether a staggering hit can
      # still stop it, all from the action as it is.
      def telegraph(a)
        actor = a.actor
        room = actor.room or return
        verb = a.defn["messages"]&.[]("prepare")
        # a technique by its name ("Oda readies Puppet Strings."),
        # an ordinary move as a thing ("Grimjaw readies a bite.")
        named = ability_action?(a.defn) ? a.name.to_s : article(a.name.to_s.downcase)
        line = verb ? "#{actor.pn} #{verb}." : "#{actor.pn} readies #{named}."
        area = area_action?(a)
        left = [a.exec_start.to_f - clock_now, 0].max
        rnd = a.data[:timing]&.dig(:rounds)&.first # (1.0.35)
        if rnd && (x = stage_line(a, "preparation") || (verb || !ability_action?(a.defn) ? nil : narration&.activation(narration_facts(a, nil, a.target, att_you: false, def_you: false, mode: "standard"), own: a.defn["messages"])))
          line = x
        elsif rnd && !verb && basic_action?(a.defn)
          line = weapon_ready_words(a, actor.pn, own_pronoun(actor), "s")
        end
        wait = rnd ? "#{rnd} round#{'s' unless rnd == 1}" : "#{tech_num(left.round(1))}s"
        targets = Array(a.targets)
        a.data[:telegraphed] = true
        build = lambda do |reader|
          aimed = targets.any? { |t| listeners(t).any? { |l| l.equal?(reader) } }
          who = if area then "{@warn}Incoming area attack!{x}"
                elsif aimed then "{@warn}Incoming: you!{x}"
                elsif targets.first then "{@warn}Aimed at #{targets.first.pn}.{x}"
                end
          timing = left.positive? ? " {@dim}(#{wait}#{a.interruptible? ? ', can be interrupted' : ''}){x}" : ""
          title = "{!telegraph} {@telegraph}#{title_name(actor)} — #{a.name.to_s.upcase}{x}"
          detail = who ? "  #{who}#{timing}" : nil
          # (an ordinary attack being wound up stays one line, "at you" when it is)
          plain_line = "{@enemy_ability}#{line}{x}#{aimed ? ' {@warn}(at you){x}' : ''}"
          # (a boss's ordinary attack stays one line too: its abilities and
          # area attacks are what stand out)
          head = area || ability_action?(a.defn)
          { "compact" => "{!telegraph} {@telegraph}#{actor.pn}: #{a.name}{x}#{area ? ' {@warn}(area){x}' : (aimed ? ' {@warn}-> you{x}' : '')}",
            "standard" => head ? [title, "{@enemy_ability}#{line}{x}", detail].compact.join("\n") : plain_line,
            "cinematic" => head ? [title, "{@enemy_ability}#{line}{x}", detail].compact.join("\n") : plain_line }
        end
        room.contents.each do |c|
          next unless c.is_a?(Character) && !listeners(actor).any? { |x| x.equal?(c) }

          rel = relation(c, actor)
          h = rel == :enemy || targets.any? { |t| listeners(t).any? { |l| l.equal?(c) } } ? build.(c) : { "standard" => line, "compact" => false }
          deliver(c, h.merge(important: true), nil)
        end
      rescue StandardError => e
        Log.exception(e, "combat: telegraph")
      end

      # A name for a header: a creature's in capitals (bosses are known by
      # name), a person's as each reader knows them.
      def title_name(e) = e.is_a?(Character) ? e.pn : ANSI.strip(e.name.to_s).sub(/\A(?:the|an?) /i, "").upcase

      def article(s) = s.match?(/\A[aeiou]/i) ? "an #{s}" : "a #{s}"

      # -- interruptions ------------------------------------------------------------------------------

      def tell_interrupted(actor, a, by)
        name = a.name.to_s
        said = stage_line(a, "interruption", att_you: true) # (1.0.35)
        tell(actor, { "standard" => "{!interrupt} {@interrupt}#{said || "Your #{name.downcase} is interrupted!"}{x} {@dim}[#{term('interrupted')}]{x}",
                      "compact" => "{!interrupt} {@interrupt}#{name}: interrupted{x}", important: true })
        return unless by && !by.equal?(actor)

        tell(by, { "standard" => "{!interrupt} {@good}You interrupt #{actor.pn_s} #{name.downcase}!{x}",
                   "compact" => "{!interrupt} {@good}Interrupted: #{actor.pn} (#{name}){x}", important: true })
      end

      # -- bosses -------------------------------------------------------------------------------------

      # elite, boss, world_boss or nil: a pack's combat_rank hook, else
      # the prototype's combat data (rank).
      def combat_rank(e)
        return nil unless e.is_a?(Mobile)

        Array(@defs.hooks[:ranks]).each do |h|
          v = guarded("combat rank") { h.call(e, api) }
          return v.to_s if v && RANKS.include?(v.to_s)
        end
        r = proto_combat(e)["rank"].to_s
        RANKS.include?(r) ? r : nil
      end

      def rank_label(rank) = (presentation_config.dig("labels", rank) || RANK_LABELS[rank] || rank.to_s.tr("_", " ")).to_s.upcase

      # A boss's phase and notes from its pack ({phase: 2, label:
      # "Enraged", notes: [...]}), or {}.
      def boss_status(e)
        Array(@defs.hooks[:boss_status]).each do |h|
          v = guarded("combat boss status") { h.call(e, api) }
          return v.transform_keys(&:to_sym) if v.is_a?(Hash)
        end
        {}
      end

      def boss_phase_words(st)
        return nil unless st[:phase]

        [CT.roman(st[:phase]), st[:label]].compact.reject { |x| x.to_s.empty? }.join(" — ")
      end

      # Who the boss is fighting, as this reader may see them.
      def boss_target_words(reader, boss)
        t = boss.fighter&.target or return nil
        return "you" if listeners(t).any? { |l| l.equal?(reader) }

        cb = combatant_of(reader)
        target_view(reader, cb, t) == :none ? nil : t.pn
      rescue StandardError
        nil
      end

      # The banner for one reader:
      #   ━━━━ WORLD BOSS: GRIMJAW ━━━━━━━━━━━━━━━━━
      #   Health    [████████░░░░░░░░░░░░] 40%
      #   Phase     II — Enraged
      #   Target    Kael
      def boss_banner(reader, boss, lead: nil)
        r = reader_of(reader)
        rank = combat_rank(boss) or return nil
        st = boss_status(boss)
        pct = health_pct(boss)
        phase = boss_phase_words(st)
        tgt = boss_target_words(reader, boss)
        title = "#{rank_label(rank)}: #{title_name(boss)}"
        if r.compact?
          bits = ["{!telegraph} {@boss}#{title}{x} #{pct.round}%"]
          bits << "#{term('phase').capitalize} #{phase}" if phase
          bits << "-> #{tgt}" if tgt
          return bits.join(" · ")
        end
        w = [[r.width.to_i, 30].max, 46].min
        top = r.sr ? "#{title}." : "{@boss}#{r.rule(4)} #{title} #{r.rule([w - title.length - 6, 3].max)}{x}"
        rows = [["Health", "#{r.sr ? '' : "[#{CT.bar(pct, 20, r, role: pct < 33 ? 'bad' : 'health')}] "}#{pct.round}%"]]
        rows << ["Phase", phase] if phase
        rows << [term("target"), tgt] if tgt
        Array(st[:notes]).first(3).each { |n| rows << ["", "{@warn}#{n}{x}"] }
        body = rows.map { |k, v| "{@label}#{k.ljust(9)}{x} #{v}" }
        bottom = r.sr ? nil : "{@boss}#{r.rule(w)}{x}"
        [lead, top, *body, bottom].compact.join("\n")
      end

      # Announced once to each player who comes to fight a ranked foe.
      def announce_bosses(eng)
        @announced ||= {}
        @announced.delete_if { |_, t| clock_now - t > 600 } if @announced.size > 500
        eng.members.each_key do |m|
          next unless m.is_a?(Character) || listeners(m).any? { |l| l.is_a?(Character) }

          eng.hostiles_of(m).each do |foe|
            rank = combat_rank(foe) or next
            listeners(m).each do |reader|
              next unless reader.is_a?(Character)

              key = [reader.object_id, foe.object_id]
              next if @announced[key] && clock_now - @announced[key] < 600

              @announced[key] = clock_now
              r = reader_of(reader)
              cfg = presentation_config.dig("bosses", foe.respond_to?(:proto_id) ? foe.proto_id.to_s : "") || {}
              intro = cfg["announce"] && (r.cinematic? || rank != "elite") ? "{@boss}#{cfg['announce']}{x}" : nil
              text = rank == "elite" && !r.cinematic? && !r.detailed? ? "{!telegraph} {@boss}#{rank_label(rank)}: #{foe.pn}{x}" : boss_banner(reader, foe, lead: intro)
              deliver(reader, { "standard" => text, major: true, important: true }, nil) if text
            end
          end
        end
      rescue StandardError => e
        Log.exception(e, "combat: boss announcement")
      end

      # (for packs) A boss's phase begins: told to everyone in the room,
      # with the banner again in the standard and cinematic modes.
      # summons: [count, "derelict drones"], when the phase brings some.
      def present_phase(boss, say: nil, phase: nil, label: nil, summons: nil)
        room = boss.room or return
        name = ANSI.strip(boss.name)
        words = [phase && "#{term('phase')} #{CT.roman(phase)}", label].compact.join(" — ").upcase
        add = summons && summons[0].to_i.positive? ? "{@warn}Reinforcements: #{summons[0]} #{summons[1]}{x}" : nil
        room.contents.each do |c|
          next unless c.is_a?(Character)

          r = reader_of(c)
          sayl = say ? "{@boss}#{say}{x}" : nil
          # (1.0.12: a phase stands out, framed by a light rule, except for
          # compact readers and screen readers)
          framed = lambda do
            w = [[r.width.to_i, 30].max, 46].min
            head = "{!telegraph} #{words}"
            r.sr ? "{!telegraph} {@telegraph}#{words}{x}" : "{@telegraph}#{r.rule(2, 'light')} #{head} #{r.rule([w - words.length - 7, 3].max, 'light')}{x}"
          end
          text = if r.compact? then ["{!telegraph} {@telegraph}#{name}: #{words.empty? ? 'a new phase' : words}{x}", sayl].compact.join(" ")
                 elsif combat_rank(boss) && engaged?(combat_of(c)) && (r.cinematic? || r.detailed? || r.mode == "standard")
                   [words.empty? ? nil : framed.call, sayl, add, r.cinematic? ? boss_banner(c, boss) : nil].compact.join("\n")
                 else [sayl, add].compact.join("\n")
                 end
          deliver(c, { "standard" => text, major: true, important: true }, nil) unless text.empty?
        end
        mark_protocol_room(room)
      rescue StandardError => e
        Log.exception(e, "combat: boss phase")
      end

      def combat_of(char) = combatant_of(char)

      def mark_protocol_room(room) = room.contents.each { |c| mark_protocol(c) if c.is_a?(Character) }

      # A ranked foe defeated: a victory line for everyone who saw it.
      # The players who struck a foe in an engagement (its damage table).
      def fought(eng, victim)
        Array(eng.damage[victim]&.keys).flat_map { |a| listeners(a) }.select { |c| c.is_a?(Character) }.uniq
      rescue StandardError
        []
      end

      def announce_victory(victim, room = victim.room, fighters = [])
        rank = combat_rank(victim) or return
        cfg = presentation_config.dig("bosses", victim.respond_to?(:proto_id) ? victim.proto_id.to_s : "") || {}
        name = ANSI.strip(victim.name)
        readers = (room ? room.contents.select { |c| c.is_a?(Character) } : []) + Array(fighters)
        readers.uniq.each do |c|
          next unless c.is_a?(Character) && c.world

          r = reader_of(c)
          line = "{!victory} {@reward}#{term('victory')} — #{name.sub(/\A./, &:upcase)} is defeated!{x}"
          extra = cfg["victory"] ? "{@boss}#{cfg['victory']}{x}" : nil
          text = if r.compact? then "{!victory} {@reward}#{name} defeated{x}"
                 elsif r.cinematic? && !r.sr
                   w = [[r.width.to_i, 30].max, 46].min
                   ["{@reward}#{r.rule(w)}{x}", line, extra, "{@reward}#{r.rule(w)}{x}"].compact.join("\n")
                 else [line, rank == "elite" ? nil : extra].compact.join("\n")
                 end
          deliver(c, { "standard" => text, major: true, important: true }, nil)
        end
      rescue StandardError => e
        Log.exception(e, "combat: victory")
      end

      # -- effects ------------------------------------------------------------------------------------

      # (from the skill system) A technique's effect on someone: healing,
      # an effect given or refused. Told to its user and to whom it
      # touched; others see healing in the cinematic mode.
      def present_effect(actor, target, kind:, name:, amount: nil, resource: nil, duration: nil, ok: true)
        return unless actor && target

        you_target = ->(r) { listeners(target).any? { |l| l.equal?(r) } }
        dur = duration.to_f.positive? ? " (#{CT.duration(duration)})" : ""
        case kind
        when :heal
          n = amount.to_f.round
          return unless n.positive?

          res = resource_word(resource || "health")
          same = actor.equal?(target)
          mine = same ? "{!heal} {@heal}Your #{name} restores #{n} #{res}.{x}" : "{!heal} {@heal}Your #{name} restores #{n} #{res} to #{target.pn}.{x}"
          tell(actor, { "standard" => mine, "compact" => "{!heal} {@heal}+#{n} #{res}#{same ? '' : " -> #{target.pn}"}{x}", important: true })
          unless same
            tell(target, { "standard" => "{!heal} {@heal}#{actor.pn_s} #{name} restores #{n} #{res} to you.{x}",
                           "compact" => "{!heal} {@heal}+#{n} #{res} (#{actor.pn}){x}", cat: :healing })
          end
          tally(:heal, actor, target, n)
        when :buff, :state
          return if actor.equal?(target) && kind == :buff && !ok

          if ok
            # a line of its own, not a result line: an ability with
            # a wind-up takes effect after others' lines, and "↳ Rampart
            # Stance" under someone else's blow read as theirs
            if actor.equal?(target)
              tell(actor, { "standard" => "{!effect} {@positive}You gain #{name}#{dur}.{x}", "compact" => "{!effect} {@positive}+#{name}#{dur}{x}",
                            important: true })
            else
              # (gathered: one line for everyone an area buff reached)
              list = (((@given ||= {}.compare_by_identity)[actor] ||= {})[[name, dur]] ||= [])
              list << target unless list.any? { |x| x.equal?(target) }
            end
            unless actor.equal?(target)
              tell(target, { "standard" => "{!effect} {@status}#{actor.pn} gives you #{name}#{dur}.{x}", "compact" => "{!effect} #{name}#{dur}",
                             important: you_target.(target) })
            end
          else
            tell(actor, { "standard" => "  {!result} {@dim}#{name} has no effect on #{actor.equal?(target) ? 'you' : target.pn}.{x}",
                          "compact" => "{@dim}#{name}: no effect{x}", important: true })
          end
        end
      rescue StandardError => e
        Log.exception(e, "combat: effect")
      end

      # An area attack's blows on others, for one onlooker: "Grimjaw's
      # Quake catches Vex, Darius and 9 others; Oda and Yami avoid it."
      AREA_COUNTS = { 2 => "two", 3 => "three", 4 => "four", 5 => "five", 6 => "six", 7 => "seven", 8 => "eight", 9 => "nine" }.freeze

      def plural(word)
        case word
        when /[^aeiou]y\z/ then word.sub(/y\z/, "ies")
        when /(?:s|x|z|ch|sh)\z/ then "#{word}es"
        else "#{word}s"
        end
      end

      AREA_GATHER = 3 # (an area attack that reaches fewer: its lines as they are)

      def gather_area!(listener, info, h = nil, subject = nil)
        buf = (((@area_seen ||= {}.compare_by_identity)[listener] ||= {})[info[:key]] ||=
                 { attacker: info[:attacker], name: info[:name], noun: info[:noun], hit: [], missed: [], crit: 0, at: clock_now, held: [] })
        (info[:hit] ? buf[:hit] : buf[:missed]) << info[:defender]
        buf[:held] << [h, subject] if h
        buf[:crit] += 1 if info[:crit]
        true
      end

      def flush_area(force: false, key: nil)
        return if @area_seen.nil? || @area_seen.empty?

        now = clock_now
        @area_seen.each do |listener, attacks|
          attacks.delete_if do |k, b|
            next false if key && k != key
            next false unless force || now - b[:at] >= 0.2

            # who made it, as this onlooker would have been told: their own
            # line's opening ("Mage's shockwave", "A red-haired woman's
            # shockwave"); one that names no maker ("The attack...") is not
            # gathered, so nothing is learned from the gathering
            r = reader_of(listener)
            first = b[:held].first && pick_variant(listener, b[:held].first[0], b[:held].first[1], r).to_s.split("\n").first.to_s
            at = first && !b[:noun].to_s.empty? ? first.downcase.index(b[:noun].to_s.downcase) : nil
            if b[:hit].size + b[:missed].size < AREA_GATHER || at.nil? || first.sub(/\A(?:\{[^}]*\}\s*)*/, "").start_with?("The attack")
              b[:held].each do |h, subject|
                t = pick_variant(listener, h, subject, r)
                listener.send_text(cap(themed(listener, CT.glyphs(t, r)))) if t && !t.empty?
              end
              next true
            end

            # people first, then creatures; the same creature twice as "two scrap vultures"
            names = lambda do |list|
              people, things = list.partition { |x| x.is_a?(Character) }
              # (by the name this reader knows: two dummies are two of a kind)
              app = @engine.appearance
              seen = ->(x) { app.respond_to?(:resolve) ? app.resolve("and #{x.pn}", listener).delete_prefix("and ") : x.pn } # (within a sentence: no capital)
              counted = things.map { |x| seen.(x) }.tally.map do |nm, k|
                k == 1 ? nm : "#{AREA_COUNTS[k] || k} #{plural(nm.sub(/\A(?:a|an|the)\s+/i, ''))}"
              end
              people.map { |x| x.equal?(listener) ? "you" : x.pn } + counted
            end
            some = lambda do |list|
              n = names.(list)
              n.size <= 3 ? ::YamiMUD::Appearance::Grammar.list(n) : "#{n.first(2).join(', ')} and #{n.size - 2} more"
            end
            head = first[0, at + b[:noun].to_s.size].sub(/\A(?:\{[^}]*\}\s*)*/, "")
            under = layout_of(listener)[:block]&.[](:key) == k # (under the attack's own heading)
            parts = []
            parts << "catches #{some.(b[:hit])}" unless b[:hit].empty?
            parts << "#{b[:hit].empty? ? 'misses' : ''}#{b[:hit].empty? ? " #{some.(b[:missed])}" : "#{some.(b[:missed])} avoid#{b[:missed].size == 1 ? 's' : ''} it"}" unless b[:missed].empty?
            text = if under
                     b[:hit].empty? ? "Misses #{some.(b[:missed])}." : "Also caught: #{some.(b[:hit])}#{b[:missed].empty? ? '' : "; #{some.(b[:missed])} avoid#{b[:missed].size == 1 ? 's' : ''} it"}."
                   else
                     b[:hit].empty? ? "#{head} #{parts.join}." : "#{head} #{parts.first}#{parts[1] ? "; #{parts[1]}" : ''}."
                   end
            text = text.sub(/\A./, &:upcase)
            crit = b[:crit].positive? ? " {@critical}(#{b[:crit]} critical){x}" : ""
            tell(listener, { "standard" => "{!area} {@others}#{text}{x}#{crit}",
                             "compact" => "{!area} #{head}: #{b[:hit].size} hit, #{b[:missed].size} missed", side: :mine, block_of: k })
            true
          end
        end
        @area_seen.delete_if { |_, v| v.empty? }
      rescue StandardError => e
        Log.exception(e, "combat: area")
      end

      # Buffs given to others this moment, one line per buff: "You give
      # Bulwark of Iron (20s) to Vex, Darius and 4 others."
      def flush_given
        return if @given.nil? || @given.empty?

        given = @given
        @given = nil
        given.each do |actor, by_buff|
          by_buff.each do |(name, dur), targets|
            names = targets.map(&:pn)
            who = names.size <= 3 ? ::YamiMUD::Appearance::Grammar.list(names) : "#{names.first(2).join(', ')} and #{names.size - 2} others"
            tell(actor, { "standard" => "{!effect} {@positive}You give #{name}#{dur} to #{who}.{x}",
                          "compact" => "{!effect} {@positive}#{name} -> #{names.size == 1 ? names.first : "#{names.size} allies"}#{dur}{x}",
                          important: true })
          end
        end
      rescue StandardError => e
        Log.exception(e, "combat: given")
      end

      # Effects that ended, gathered into one line per reader per moment.
      def effects_ended(entity, names)
        return unless entity.is_a?(Character) && entity.world

        list = ((@ended ||= {}.compare_by_identity)[entity] ||= [])
        Array(names).each { |n| list << n.to_s unless n.to_s.empty? || list.include?(n.to_s) }
      end

      def flush_ended
        return if @ended.nil? || @ended.empty?

        @ended.each do |c, names|
          next if names.empty? || !c.world

          tell(c, { "standard" => "{!fade} {@status}#{names.size == 1 ? "#{names.first} fades." : "Effects ended: #{names.join(', ')}."}{x}",
                    "compact" => "{!fade} {@status}Ended: #{names.join(', ')}{x}", important: true })
        end
        @ended.clear
      end

      # What is on someone, for 'affects', the HUD and clients: states,
      # timed effects, injuries and their bleeding, each with its time left
      # and stacks. [{name, kind, left, stacks, note}]
      def active_effects(entity)
        out = []
        now = wall_now
        states(entity).each do |sid, (until_t, _src)|
          d = @defs.state(sid) or next
          kind = state_kind(d)
          out << { "name" => d.name, "kind" => kind, "left" => until_t ? [until_t.to_f - now, 0].max.round(1) : nil,
                   "note" => presentation_config.dig("effects", sid.to_s) }.compact
        end
        if rpg.enabled? && (b = rpg.block(entity))
          b.modifiers.select { |m| m.expires_at && !m.source.to_s.start_with?("state:", "injury:") }
           .group_by { |m| m.source.to_s }
           .each do |src, ms|
            left = ms.map { |m| m.expires_at.to_f - rpg.now }.max
            next unless left.positive?

            name = ::YamiMUD::Presentation::Sources.label(@engine, src, entity: entity, modifier_id: ms.first.id)
            good = ms.sum { |m| m.value.to_f * (m.op.to_s == "multiply" ? 0 : 1) } >= 0
            out << { "name" => name.sub(/\A./, &:upcase), "kind" => good ? "buff" : "debuff", "left" => left.round(1),
                     "note" => presentation_config.dig("effects", src.split(":").last.to_s) }.compact
          end
        end
        appearance_forms(entity).each do |x, d|
          left = x["until"] ? [x["until"].to_f - wall_now, 0].max.round(1) : nil
          out << { "name" => d.name.to_s, "kind" => "transformation", "left" => left }.compact
        end
        injuries(entity).group_by { |i| i["type"].to_s }.each do |type, list|
          d = @defs.injury(type)
          bleed = d && d["bleed"]
          out << { "name" => (d&.name || type.tr("_", " ")).to_s, "kind" => bleed ? "bleeding" : "injury",
                   "stacks" => list.size > 1 ? list.size : nil, "note" => bleed ? "bleeding" : list.map { |i| i["part"] }.compact.uniq.join(", ") }.compact
        end
        out
      rescue StandardError => e
        Log.exception(e, "combat: active effects")
        []
      end

      def state_kind(d)
        pres = d["presentation"].is_a?(Hash) ? d["presentation"] : {}
        return pres["kind"].to_s unless pres["kind"].to_s.empty?
        return "transformation" if d["transform"]
        return "debuff" if d["helpless"] || !Array(d["restricts"]).empty?

        mods = Array(d["mods"])
        mods.any? && mods.sum { |m| m["value"].to_f } < 0 ? "debuff" : "buff"
      end

      # A transformation begins: told to whoever sees it.
      def announce_transformation(entity, d)
        pres = d["presentation"].is_a?(Hash) ? d["presentation"] : {}
        name = d.name.to_s
        say = pres["announce"]
        tell(entity, { "standard" => ["{!transform} {@transform}#{label_word('transformation')} — #{name.upcase}{x}", say && "{@transform}#{say}{x}"].compact.join("\n"),
                       "compact" => "{!transform} {@transform}#{name}{x}", important: true })
        return unless entity.room

        tell_room(entity.room, { "standard" => "{!transform} {@transform}#{entity.pn} takes #{name.downcase} form!{x}",
                                 "cinematic" => ["{!transform} {@transform}#{title_name(entity)} — #{name.upcase}{x}", say && "{@transform}#{say}{x}"].compact.join("\n"),
                                 "compact" => "{!transform} {@transform}#{entity.pn}: #{name}{x}", important: true }, except: listeners(entity))
      end

      def label_word(kind) = (presentation_config.dig("labels", kind) || KIND_LABELS[kind] || kind).to_s.upcase

      # The ACTIVE EFFECTS block for one viewer.
      def effects_block(char, f)
        cb = combatant_of(char)
        list = active_effects(cb)
        return f.lines(f.header(term("effects")), "  (none)") if list.empty?

        w = [list.map { |e| e["name"].length }.max + 2, 28].min
        rows = list.map do |e|
          role = { "buff" => :positive, "debuff" => :negative, "bleeding" => :negative, "injury" => :negative,
                   "transformation" => :accent }[e["kind"]] || :status
          time = e["left"] ? CT.duration(e["left"]) : (e["kind"] == "injury" || e["kind"] == "bleeding" ? "until treated" : "")
          stacks = e["stacks"] ? " (#{e['stacks']} stacks)" : ""
          note = e["note"].to_s.empty? ? "" : f.c(:dim, " #{e['note']}")
          "  #{f.c(role, f.pad(e['name'], w))}#{time}#{stacks}#{note}"
        end
        f.lines(f.header(term("effects"), cb.equal?(char) ? nil : cb.name), *rows)
      end

      # Abilities on cooldown, and those ready.
      def cooldowns_block(char, f)
        cb = combatant_of(char)
        rows = usable_actions(cb).filter_map do |d|
          left = cooldown_left(cb, d)
          next if d["cooldown"].to_f <= 0

          [d.name, left.positive? ? f.c(:warn, CT.duration(left.ceil)) : f.c(:good, "ready"), "#{tech_num(d['cooldown'].to_f)}s"]
        end
        return f.lines(f.header("Cooldowns"), "  None of your actions has a cooldown.") if rows.empty?

        f.lines(f.header("Cooldowns"), f.table(rows, headers: %w[Action Now Cooldown]))
      end

      # -- abilities ready again ----------------------------------------------------------------------

      def watch_cooldown(actor, d, at)
        return unless actor.is_a?(Character) || listeners(actor).any? { |l| l.is_a?(Character) }
        return unless d["cooldown"].to_f >= 5.0 # (shorter ones would only flood)

        ((@cd_watch ||= {}.compare_by_identity)[actor] ||= {})[d.id] = [at, d.name]
      end

      def flush_cooldowns
        return if @cd_watch.nil? || @cd_watch.empty?

        now = wall_now
        @cd_watch.delete_if do |actor, h|
          next true unless actor.world

          h.delete_if do |_id, (at, name)|
            next false if at.to_f > now

            tell(actor, { "standard" => "{!ready} {@ability}#{name} is ready.{x}", "compact" => "{!ready} {@ability}#{name} ready{x}", cat: :cooldowns })
            true
          end
          h.empty?
        end
      end

      # -- the tick -----------------------------------------------------------------------------------

      def feed_tick
        flush_given
        flush_area
        flush_condensed
        flush_ended
        flush_cooldowns
        flush_summaries
        flush_notices
        flush_layout
        unless @ally_counts.nil? || @ally_counts.empty? # (a count is good for five seconds)
          now = clock_now
          @ally_counts.delete_if { |_, (_, at, _)| now - at > 5.0 }
        end
        forget_past_fights unless @remembered.empty? || clock_now - @remembered_looked.to_f < 30
      end

      # A reader's layout is kept only while they read: gone from the world,
      # or two minutes without a combat line, and it is let go.
      LAYOUT_IDLE = 120

      def flush_layout
        return if @layout.nil? || @layout.empty?

        now = clock_now
        @layout.delete_if { |listener, st| listener.world.nil? || now - st[:seen].to_f > LAYOUT_IDLE }
      end

      # -- narration ----------------------------------------------------------------------------------

      def narration = @engine.presentation.respond_to?(:narration) ? @engine.presentation.narration : nil

      # What narration needs of an exchange (o: the outcome, or nil for an
      # ability's activation).
      # "his", "her", "their" or "its": the possessive a build-up uses so
      # a name is said once ("Ren tucks the stock to his shoulder").
      def own_pronoun(e)
        look = (ap = @engine.world.respond_to?(:appearance) && @engine.world.appearance) && ap.send(:cached_look, e)
        his = look&.pronoun.is_a?(Hash) ? look.pronoun["his"] : nil
        return his || "their" if e.is_a?(::YamiMUD::Character)

        # a creature is "its" unless its look makes it a he or a she
        %w[his her].include?(his) ? his : "its"
      rescue StandardError
        "their"
      end

      def narration_facts(a, o, d, att_you:, def_you:, mode:)
        attacker = a.actor
        prof = a.profile || {}
        comps = o ? Array(o.components).select { |c| c.is_a?(Hash) } : []
        main = comps.max_by { |c| c["final"].to_f } || {}
        type = main["type"] || Array(prof["components"]).first&.[]("type") || Array(a.defn["damage"]).first&.[]("type")
        item = prof["item"] && @engine.world.find(prof["item"])
        tier = if o && o.final.to_f.positive? && d
                 m = severity_health(rpg.resource_max(d, vital_id(d)).to_f)
                 ::YamiMUD::Presentation::Narration.tier(m.positive? ? 100.0 * o.final.to_f / m : 10)
               else 0
               end
        ability = ability_action?(a.defn)
        ::YamiMUD::Presentation::Narration::Facts.new(
          attacker: attacker.pn, attackers: possessive(attacker), defender: d&.pn.to_s, defenders: d ? possessive(d) : "",
          part: o&.part ? part_name(d, o.part) : nil, weapon: ability ? ability_noun(a) : strike_noun(a), item: item&.name,
          ability: a.name.to_s, type: type, tier: tier, contact: o ? normal_contact(o) : "activate", crit: o&.crit,
          own: own_pronoun(attacker), category: a.defn["category"].to_s, hits: a.defn["hits"].to_i, area: area_action?(a), kind: a.defn["kind"].to_s,
          action: a.defn.id.to_s, weapon_key: [item&.proto_id, prof["class"], prof["weapon_class"]].compact.map(&:to_s),
          creature: attacker.respond_to?(:proto_id) ? attacker.proto_id.to_s : nil,
          target_creature: d.respond_to?(:proto_id) ? d.proto_id.to_s : nil,
          shield: o&.blocked_by && (sh = @engine.world.find(o.blocked_by.to_s)) ? ANSI.strip(sh.name).sub(/\A(an?|the) /i, "") : nil,
          form: mode == "cinematic" ? transformation_phrase(attacker) : nil,
          env: mode == "cinematic" ? environment_phrase(d || attacker) : nil,
          size_diff: mode == "cinematic" ? size_diff(attacker, d) : 0,
          basic: !ability, melee: !prof["range"] && !o&.projectile, seed: stable_hash("#{a.id}:#{d&.id}"),
          att_you: att_you, def_you: def_you, mode: mode
        )
      end

      # An ability is told by its own verb, a spell by what it looses ("lance
      # of frost"), else by its name ("Crescent Strike").
      # How hard a blow sounds is its share of the defender's
      # health, up to a reference (combat_presentation severity_health,
      # default 200): a 56-point cut into a boss of 4,000 is a real wound,
      # not a scratch, though it is no more than that. Words only.
      def severity_health(max)
        ref = presentation_config["severity_health"].to_f
        ref = 200.0 unless ref.positive?
        max.positive? ? [max, ref].min : max
      end

      def ability_noun(a)
        mv = (a.defn["messages"] || {})["verb"]
        return mv.to_s if mv

        # what a pack calls it (presentation: { noun: }), before
        # what it is loosed as: a drone strike carried as a beam is still
        # a drone strike
        pn = a.defn["presentation"].is_a?(Hash) ? a.defn["presentation"]["noun"] : nil
        return pn.to_s if pn && !pn.to_s.strip.empty?

        prof = a.profile || {}
        if prof["source"] != "weapon" && (pid = prof["projectile"] || a.defn["projectile"]) && (pd = @defs.projectile(pid)) && pd["noun"]
          return pd["noun"].to_s.sub(/\A(?:a|an|the) /, "")
        end
        a.name.to_s
      end

      def normal_contact(o)
        case o.contact
        when "hit" then "hit"
        when "glancing" then "glancing"
        when "partial" then "partial"
        when "dodged", "parried" then o.contact
        when "blocked" then "blocked"
        else "missed"
        end
      end

      # "Wreathed in aether" for an attacker in a transformation state, or
      # transformed (the appearance system's werewolves, vampires, mechs).
      def transformation_phrase(e)
        appearance_forms(e).each do |_x, d|
          return (d["combat_phrase"] || "In #{d.name.to_s.downcase} form").to_s
        end
        states(e).each_key do |sid|
          d = @defs.state(sid) or next
          next unless d["transform"] || (d["presentation"].is_a?(Hash) && d["presentation"]["kind"].to_s == "transformation")

          pres = d["presentation"].is_a?(Hash) ? d["presentation"] : {}
          return (pres["phrase"] || "In #{d.name.downcase} form").to_s
        end
        nil
      rescue StandardError
        nil
      end

      def appearance_forms(e)
        app = @engine.appearance
        return [] unless app.respond_to?(:transformations) && app.respond_to?(:active?) && app.active? && e.is_a?(Actor)

        Array(YamiMUD.best_effort("combat: transformations") { app.transformations(e) })
      end

      # (from the appearance system) A transformation taking hold of someone
      # in a fight is announced, as a transformation state is.
      def transformation_applied(e)
        ent = e[:entity]
        return unless ent && engaged?(ent)

        d = @engine.appearance.defs.transformation(e[:transformation].to_s) or return
        say = d["combat_announce"]
        name = d.name.to_s
        tell(ent, { "standard" => ["{!transform} {@transform}#{label_word('transformation')} — #{name.upcase}{x}", say && "{@transform}#{say}{x}"].compact.join("\n"),
                    "compact" => "{!transform} {@transform}#{name}{x}", important: true })
        return unless ent.room

        tell_room(ent.room, { "standard" => "{!transform} {@transform}#{ent.pn} transforms: #{name.downcase}!{x}",
                              "compact" => "{!transform} {@transform}#{ent.pn}: #{name}{x}", important: true }, except: listeners(ent))
      rescue StandardError => err
        Log.exception(err, "combat: transformation")
      end

      # (for packs) Harm from the surroundings (a hazard, a storm, a fire):
      # told in the environment colour, filtered with combat_environment.
      def present_environment(entity, text, amount: nil, resource: nil)
        n = amount&.to_f&.round
        num = n&.positive? ? " {@dmg_in}(#{n}#{resource ? " #{resource_word(resource)}" : ''}){x}" : ""
        tell(entity, { "standard" => "{!environment} {@environment}#{text}{x}#{num}",
                       "compact" => "{!environment} {@environment}#{text}{x}#{n&.positive? ? " -#{n}" : ''}", cat: :environment })
      end

      SIZES = %w[tiny small medium large huge gargantuan].freeze

      def size_diff(a, d)
        return 0 unless d

        sa = SIZES.index(proto_combat(a)["size"].to_s)
        sd = SIZES.index(proto_combat(d)["size"].to_s)
        sa && sd ? sa - sd : 0
      end

      # The surroundings, when they matter to a fight: darkness, a storm.
      # (1.0.12: at most once in ENV_EVERY seconds in a room: "in the
      # sandstorm" on every blow was a refrain)
      ENV_EVERY = 20.0

      def environment_phrase(e)
        room = e&.room or return nil
        env = @engine.respond_to?(:environment) ? @engine.environment : nil
        return nil unless env

        said = (@env_said ||= {}.compare_by_identity)
        last = said[room]
        return nil if last && clock_now - last < ENV_EVERY

        phrase = environment_words(room, env)
        said[room] = clock_now if phrase
        said.delete_if { |r, _| !r.world } if said.size > 500
        phrase
      end

      def environment_words(room, env)
        w = YamiMUD.best_effort("combat: weather words") { env.weather(room) }.to_s.downcase.tr("_", " ")
        return "in the #{w}" if w.match?(/storm|blizzard|squall|gale/)

        dark = YamiMUD.best_effort("combat: light") { env.dark_for?(room, nil) }
        dark ? "in the darkness" : nil
      end
    end
  end
end
