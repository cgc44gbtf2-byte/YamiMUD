# frozen_string_literal: true

module YamiMUD
  module Presentation
    # One technique or ability in full (1.0.36; part of Reference): what it
    # does, how to use it, what it costs and how long it takes, the
    # statistics behind it, what it gains as its skill grows, and whether
    # you have it or how to get it. 'help crescent strike', 'techniques cs'.
    class Reference
      def technique(f, t, actor)
        d = combat && t.action ? combat.defs.get(:action, t.action.to_s) : nil
        status, why = actor && rpg.block(actor) ? rpg.technique_status(actor, t.id) : [nil, []]
        act = d && actor ? sample(d, actor) : nil
        act = nil if act && !in_hand?(t, d, act) # (its numbers are for the weapon it asks for)
        sid = Hash(t.skills).keys.first
        rank = sid && Hash(t.skills)[sid]
        out = [f.header(t.name, t.kind.to_s.capitalize)]
        if sid
          of = Hash(t.skills).map { |k, r| "#{rpg.defs.skill(k)&.name || k}#{" #{r}" unless r.to_s.empty?}" }
          out << f.c(:label, of.join(" + "))
        end
        out << about(f, "technique", t.id, t.description)
        out += ["", *use_lines(f, t, d, actor)]
        rows = technique_rows(t, d, act, actor)
        out += ["", f.kv(rows)] unless rows.empty?
        out += part(f, "What it does", bullets(f, technique_does(t, d, act, actor)))
        out += part(f, "Which statistics help", bullets(f, technique_statistics(t, d, act)))
        out += part(f, "What each rank adds", growth_lines(f, t, d, act, actor, sid, rank))
        out + part(f, "Can you use it?", bullets(f, technique_standing(f, t, status, why, actor)))
      rescue ValidationError
        [f.header(t.name, t.kind.to_s.capitalize), f.wrap(t.description.to_s)]
      end

      # An attack with it as this reader would make it now (not made): for
      # its timing and damage. nil where it can't be told (no such weapon).
      def sample(d, actor)
        c = combat
        cb = c.combatant_of(actor)
        a = Combat::Act.new(id: "help", seq: 0, defn: d, actor: cb, declared: 0.0, controller: actor)
        a.data = {}
        a.targets = []
        a.engagement = c.engagement_of(cb)
        a.profile = d["kind"] == "attack" ? c.send(:attack_profile, cb, d, nil) : {}
        a
      rescue StandardError
        d["kind"] == "attack" ? nil : a
      end

      # Enough of an attack to tell how long it takes, without its weapon.
      def timing_only(d, actor)
        return unless actor && combat

        Combat::Act.new(id: "help", seq: 0, defn: d, actor: combat.combatant_of(actor), declared: 0.0, controller: actor).tap do |a|
          a.data = {}
          a.targets = []
          a.profile = {}
        end
      end

      def in_hand?(t, d, act)
        want = Array(Hash(t.equipment)["wielding"]).map(&:to_s)
        return false if d["uses"].to_s == "ranged" && !act.profile["range"]

        want.empty? || !%w[weapon ranged].include?(d["uses"].to_s) || want.include?(act.profile["class"].to_s)
      end

      def mode_of(actor)
        c = combat or return
        cb = actor && c.combatant_of(actor)
        id = cb && c.engagement_of(cb)&.mode || (cb && c.send(:mode_for, cb)) || c.policy("default_mode")
        c.defs.mode(id)
      rescue StandardError
        nil
      end

      def use_lines(f, t, d, actor)
        return [] unless d

        sc = @engine.respond_to?(:shortcuts) ? @engine.shortcuts : nil
        keys = []
        if sc&.enabled? && actor.is_a?(Character)
          own = sc.own(actor)
          keys = (own.select { |_, v| v == d.id.to_s }.keys + sc.defaults_of(d.id).reject { |w| own.key?(w) }).uniq
        end
        who = d["kind"] == "attack" ? " [target]" : (Array(t.effects).any? { |x| x.transform_keys(&:to_s)["to"].to_s == "target" } ? " [ally]" : "")
        cd = d["cooldown"].to_f
        word = keys.first || t.name.downcase
        line = "Use: #{f.command("#{word}#{who}")}#{f.c(:dim, "  (wait #{seconds(cd)} before you use it again)") if cd.positive?}"
        more = keys.empty? ? [] : ["or its name: #{t.name.downcase}#{who}"]
        more << "without a target: at the opponent you are fighting" if who == " [target]"
        [line, (f.wrap(f.c(:dim, more.join("; ")), indent: 5) unless more.empty?)].compact
      end

      def technique_rows(t, d, act, actor)
        return needs_rows(t) unless d

        rows = []
        cost = Hash(d["costs"]).filter_map { |r, n| "#{num(n)} #{(rpg.defs.resource(r.to_s)&.name || r).to_s.downcase}" if n.to_f.positive? }
        rows << ["Costs", cost.join(", ")] unless cost.empty?
        if (r = rounds_words(d, act || timing_only(d, actor)))
          rows << ["Takes", r]
        end
        if d["kind"] == "attack"
          rows << ["Reaches", reach_words(d)]
        else
          to = Array(t.effects).map { |x| x.transform_keys(&:to_s)["to"].to_s }.uniq
          rows << ["For", to.include?("allies") ? "you and your allies here" : (to == ["target"] ? "your target" : "yourself")]
        end
        rows + needs_rows(t)
      end

      def needs_rows(t)
        out = []
        w = Array(Hash(t.equipment)["wielding"]).map { |x| x.to_s.tr("_", " ") }
        out << "#{join(w.map { |x| "#{x.match?(/\A[aeiou]/) ? 'an' : 'a'} #{x}" }, 'or')} in hand" unless w.empty?
        out += requirement_words(t.requires)
        out.empty? ? [] : [["Needs", out.join(", ")]]
      end

      def requirement_words(c)
        case c
        when nil then []
        when Array then c.flat_map { |x| requirement_words(x) }
        when Hash
          return requirement_words(c["all"]) if c["all"]
          return ["#{stat_name(c['stat'])} #{num(c['min'])}"] if c["stat"] && c["min"]

          [Gear::Conditions.describe(c)]
        else []
        end
      end

      def rounds_words(d, act)
        m = act && mode_of(act.controller)
        return unless m && m["rounds"] && !d["reaction"]

        c = combat
        p, e, r = c.base_rounds(act, m)
        p, r = c.with_stats(act, m, p, r)
        n = ->(x) { x == 1 ? "a round" : "#{x} rounds" }
        out = p.zero? ? "one round" : "#{n.(p)} to prepare, #{n.(e)} to use"
        r.zero? ? out : "#{out}, #{n.(r)} to recover"
      rescue StandardError
        nil
      end

      def reach_words(d)
        rooms = Hash(d["range"])["rooms"].to_i
        area = { "room" => "everyone here who is not on your side", "blast" => "everyone near your target", "cone" => "everyone in front of you", "line" => "everyone in a line" }
        at = d["pattern"] ? area[d["pattern"].to_s] || "everyone in its area" : "one target"
        far = rooms.positive? ? ", up to #{rooms == 1 ? 'a room' : "#{rooms} rooms"} away" : ""
        "#{at}#{far}"
      end

      # -- what it does ----------------------------------------------------------------------------------

      def technique_does(t, d, act, actor)
        out = []
        out += attack_words(d, act) if d && d["kind"] == "attack"
        out += defense_words(d) if d && d["kind"] == "defense"
        Array(t.effects).each { |x| out << effect_words(x.transform_keys(&:to_s), actor) }
        out + Array(d && d["does"]).map(&:to_s)
      end

      def attack_words(d, act)
        out = []
        hits = [d["hits"].to_i, 1].max
        times = { 2 => "twice", 3 => "three times" }[hits] || "#{hits} times"
        dmg = act && damage_of(act)
        each = hits > 1 ? " each" : ""
        kinds = dmg ? join(dmg.map { |x| x[:type] }.uniq) : nil
        out << if dmg && dmg.sum { |x| x[:hi] } >= 1
                 "Hits#{" #{times}" if hits > 1} for about #{[dmg.sum { |x| x[:lo] }.round, dmg.sum { |x| x[:hi] }.round].uniq.join(' to ')} #{kinds} damage#{each} at your level, before the opponent's armor."
               elsif d["uses"].to_s == "weapon" || d["uses"].to_s == "ranged"
                 "Hits#{" #{times}" if hits > 1} with your weapon."
               else
                 "Hits#{" #{times}" if hits > 1}."
               end
        out << "You can only use it right after you dodge or parry an attack." if d["category"].to_s == "counter"
        out << "#{pct(d['stagger'].to_f)} chance to stagger the opponent, which can stop what they are preparing." if d["stagger"].to_f.positive?
        out << "#{pct(d['flat_accuracy'].to_f)} more likely to hit than a normal attack." if d["flat_accuracy"].to_f.positive?
        out << "#{pct(-d['flat_accuracy'].to_f)} less likely to hit than a normal attack." if d["flat_accuracy"].to_f.negative?
        out << "#{pct(d['crit'].to_f)} more likely to be a critical hit." if d["crit"].to_f.positive?
        out << "It is hard to interrupt while you prepare it." if d["interrupt_resist"].to_f >= 0.15
        out
      end

      def defense_words(d)
        s = d["sets_state"] && combat.defs.state(d["sets_state"])
        s ? ["You are #{s.name.to_s.downcase} for #{seconds(s['duration'] || d['window'] || 3)}: attacks against you fail more often."] : []
      end

      def effect_words(x, actor)
        who, whose, is = case x["to"].to_s
                         when "target" then ["Your target", "your target's", "is"]
                         when "allies" then ["You and your allies", "your and your allies'", "are"]
                         else %w[You your are]
                         end
        for_s = x["duration"] ? " for #{seconds(x['duration'])}" : ""
        if x["restore"]
          n = x["amount"].to_f + Hash(x["scale"]).sum { |k, w| w.to_f * scale_value(actor, k) }
          "Restores about #{n.round} #{(rpg.defs.resource(x['restore'].to_s)&.name || x['restore']).to_s.downcase}#{x['to'].to_s == 'allies' ? ' to you and your allies here' : ''}."
        elsif x["modifier"]
          m = x["modifier"].transform_keys(&:to_s)
          v = m["value"].to_f
          what = m["resource"] ? "#{rpg.defs.resource(m['resource'].to_s)&.name || m['resource']}#{m['target'].to_s == 'regen' ? ' recovery' : ''}" : stat_name(m["stat"])
          "#{v.negative? ? 'Lowers' : 'Raises'} #{whose} #{what} by #{num(v.abs)}#{'%' if m['op'].to_s == 'percent'}#{for_s}."
        elsif x["state"]
          s = combat&.defs&.state(x["state"].to_s)
          "#{who} #{is} #{(s&.name || x['state']).to_s.downcase.tr('_', ' ')}#{for_s}."
        end
      end

      def scale_value(actor, id)
        return 0.0 unless actor

        (rpg.defs.skill(id) ? rpg.skill_value(actor, id) : rpg.value(actor, id)).to_f
      rescue StandardError
        0.0
      end

      # [{type:, lo:, hi:}]: what a clean blow of it carries, with the
      # reader's statistics (skill: as if that skill stood at this value).
      def damage_of(act, skill = nil, at = nil)
        c = combat
        m = mode_of(act.controller)
        classic = c.classic_timing(act)
        tempo = m && m["rounds"] ? c.round_timing(act, classic, m)[:tempo] : 1.0
        ref = c.ref
        Array(act.profile["components"]).map do |x|
          b = x["base"].is_a?(Array) ? x["base"].map(&:to_f) : [x["base"].to_f] * 2
          weights = x["stat"] || act.defn["power"] || Hash(c.policy("damage_stats"))[c.send(:damage_category, x["type"])] || {}
          bonus = weights.sum do |k, w|
            v = k.to_s == skill.to_s ? at.to_f : [c.stat(act.actor, k.to_s.split(".").last), 0.0].max
            w.to_f * v / (v + ref)
          end
          mult = (1.0 + bonus) * (x["mult"] || 1).to_f * (act.defn["mult"] || 1).to_f * tempo
          { type: x["type"].to_s.tr("_", " "), lo: b[0] * mult, hi: b[1] * mult }
        end
      rescue StandardError
        nil
      end

      # -- its statistics ----------------------------------------------------------------------------------

      def technique_statistics(t, d, act)
        out = []
        if d && d["kind"] == "attack"
          c = combat
          out << "#{names(d['accuracy'].is_a?(Hash) ? d['accuracy'] : c.policy('accuracy')['attack'])} make it more likely to hit."
          w = Array(d["damage"]).map { |x| Hash(x)["stat"] }.compact.first ||
              Array(act&.profile&.[]("components")).map { |x| x["stat"] || Hash(c.policy("damage_stats"))[c.send(:damage_category, x["type"])] }.compact.first ||
              needed_weapon_stats(t, d) || Hash(c.policy("damage_stats"))["physical"]
          w = Hash(w).select { |_, x| x.to_f >= 0.02 } # (what makes a difference)
          out << "#{names(w)} #{w.count { |_, x| x.to_f.positive? } == 1 ? 'adds' : 'add'} to the damage." unless w.empty?
        end
        sc = Array(t.effects).flat_map { |x| Hash(x.transform_keys(&:to_s)["scale"]).keys }.uniq
        out << "#{join(sc.map { |k| stat_name(k) })} #{sc.one? ? 'makes' : 'make'} it stronger." unless sc.empty?
        out
      end

      # (1.0.39) The reader isn't holding the weapon it asks for: what that
      # kind of weapon's damage grows with, if it has a say of its own, or
      # (1.0.42) by the kind of harm it does: whoever held no energy weapon
      # was told Strength.
      def needed_weapon_stats(t, d)
        return unless %w[weapon ranged].include?(d["uses"].to_s) && @engine.gear&.enabled?

        Array(Hash(t.equipment)["wielding"]).each do |id|
          p = Hash(@engine.gear.defs.weapon_class(id.to_s)&.[]("profiles")).values.first or next
          return p["stats"] if p["stats"].is_a?(Hash)

          by_type = Hash(combat.policy("damage_stats"))[combat.send(:damage_category, Array(p["types"]).first)]
          return by_type if by_type
        end
        nil
      end

      # -- mastery -------------------------------------------------------------------------------------------

      # What its first skill's further ranks do for it, and what they open.
      def growth_lines(f, t, d, act, actor, sid, rank)
        s = sid && rpg.defs.skill(sid) or return []
        ladder = rpg.defs.ladder_for(s) or return []
        start = ladder.ranks.index { |n, at| rank_at?(ladder, rank, n, at) } || 0
        val = actor && rpg.learned_skill?(actor, sid) ? rpg.skill_value(actor, sid).to_f : nil
        base = strength_at(t, d, act, sid, ladder.ranks[start][1])
        ladder.ranks.drop(start).each_with_index.flat_map do |(name, at), i|
          gain = base && base.positive? ? (strength_at(t, d, act, sid, at) / base) - 1.0 : 0.0
          text = []
          text << "You can learn it from here on." if i.zero? && start.positive?
          text << "#{gain >= 0.995 ? "#{num((gain + 1).round(1))} times the" : "#{pct(gain)} more"} #{d && d['kind'] == 'attack' ? 'damage' : 'effect'} #{gain >= 0.995 ? 'it has' : 'than'} at #{ladder.ranks[start][0]}." if gain >= 0.01
          text += Array(s.skill["passives"]).select { |x| rank_at?(ladder, x["at"], name, at) }.map { |x| "#{gift_words(x)}." }
          more = rpg.defs.techniques.values.select { |x| x.id != t.id && Hash(x.skills).keys.first == sid && rank_at?(ladder, x.skills[sid], name, at) }
          text << "You can also learn #{listed(more.sort_by { |x| [x.order.to_i, x.name] }.map(&:name), 3)}." if i.positive? && more.any?
          next [] if text.empty?

          after = ladder.ranks[start + i + 1]
          here = val && val >= at.to_f && (after.nil? || val < after[1].to_f)
          head = "#{f.c(val && val >= at.to_f ? :success : :label, name.to_s.upcase)}#{f.c(:dim, here ? '  (you are here)' : "  (#{num(at)})")}"
          [f.wrap(head, indent: 2), *text.map { |x| f.wrap(x, indent: 4) }]
        end
      end

      # How strong it is with its skill at a value: damage, or what it restores.
      def strength_at(t, d, act, sid, at)
        if d && d["kind"] == "attack"
          return act && damage_of(act, sid, at)&.sum { |x| x[:lo] + x[:hi] }
        end
        x = Array(t.effects).map { |e| e.transform_keys(&:to_s) }.find { |e| Hash(e["scale"]).key?(sid) } or return nil
        actor = act&.controller
        x["amount"].to_f + Hash(x["scale"]).sum { |k, w| w.to_f * (k.to_s == sid.to_s ? at.to_f : scale_value(actor, k)) }
      end

      # "Healing Rank III" as its ranks are called here: "Healing Adept".
      ROMAN = %w[I II III IV V VI VII VIII IX X].freeze
      def rank_names(text)
        return text unless text.include?(" Rank ")

        rpg.defs.skills.each_value do |s|
          next unless text.include?("#{s.name} Rank ") && (ladder = rpg.defs.ladder_for(s))

          text = text.gsub(/#{Regexp.escape(s.name)} Rank (X|IX|IV|V?I{1,3}|V)\b/) { "#{s.name} #{ladder.ranks[ROMAN.index(Regexp.last_match(1))]&.first || Regexp.last_match(0)[/Rank.*/]}" }
        end
        text
      end

      # "Swordsmanship Adept and Speed 18 (you have 10)"; what has a list
      # of its own in it stays apart.
      def needs_words(why)
        why = Array(why).map(&:to_s)
        why.any? { |w| w.match?(/;|, | or /) } ? why.join("; and ") : join(why)
      end

      # -- whether you have it ---------------------------------------------------------------------------------

      def technique_standing(f, t, status, why, actor)
        why = Array(why).map { |w| rank_names(w.to_s).gsub(/\b[a-z]+(?:_[a-z]+)+\b/) { |x| x.tr("_", " ") } }
        hint = t.hint || rpg.mode_words(t.mode)
        case status&.to_sym
        when :learned
          lines = [why.empty? ? f.c(:success, "You know it.") : "You know it, but to use it you need #{needs_words(why)}."]
          lines << "#{f.command("autotech add #{t.name.downcase}")} makes your character use it automatically in fights." if actor.is_a?(Character) && @engine.respond_to?(:autotech) && t.action
          lines
        when :access then ["You can use it as long as you have the right equipment."]
        when :lent then ["You can use it until the skill you were lent ends."]
        when :available
          ["You can learn it now: #{hint.to_s.delete_prefix('learned ')}.", ("#{f.command("train #{t.name.downcase}")} when one of them is in the room." if hint.to_s.include?("trainer") || hint.to_s.include?("instructor"))]
        when :locked then ["Not yet. You need #{needs_words(why)}.", ("After that it is #{'learned ' unless hint.to_s.start_with?('usable', 'learned')}#{hint}." unless hint.to_s.empty?)]
        else [hint.to_s.start_with?("usable") ? "#{hint.to_s.capitalize}." : "Learned #{hint.to_s.delete_prefix('learned ')}."]
        end
      end
    end
  end
end
