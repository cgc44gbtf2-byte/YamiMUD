# frozen_string_literal: true

module YamiMUD
  module Presentation
    # Help for everything a character is made of (1.0.36): statistics,
    # resources, skills, techniques and abilities, combat states, and what
    # a pack adds (a help_topic with `reference: "passive"`).
    #
    # 'help riving cut', 'help strength', 'help skill healing'. Nothing here
    # is written twice: a page is made from the definitions as they are now,
    # and its numbers are worked out for whoever reads it.
    class Reference
      KINDS = %w[statistic resource skill technique state].freeze
      KIND_WORDS = { "stat" => "statistic", "stats" => "statistic", "statistic" => "statistic", "attribute" => "statistic", "resource" => "resource",
                     "skill" => "skill", "proficiency" => "skill", "technique" => "technique", "tech" => "technique", "ability" => "technique",
                     "spell" => "technique", "stance" => "technique", "state" => "state", "condition" => "state" }.freeze
      Hit = Struct.new(:kind, :id, :name, :def)

      def initialize(presentation)
        @p = presentation
        @engine = presentation.engine
      end

      def rpg = @engine.rpg
      def combat = @engine.combat&.enabled? ? @engine.combat : nil

      # -- finding ----------------------------------------------------------------------------------

      # Everything a name could mean, the best first. A word before it says
      # which kind ("skill healing"). A technique's shortcut finds it too.
      def find(words, actor = nil)
        q = clean(words)
        return [] if q.empty?

        kind, rest = split_kind(q)
        list = kind ? index[kind] || {} : nil
        hits = kind ? Array(list[rest]) : order.flat_map { |k| Array(index.dig(k, q)) }
        hits += by_shortcut(rest || q, actor) if kind.nil? || kind == "technique"
        hits = hits.uniq { |h| [h.kind, h.id] }
        return hits unless hits.empty?

        # the start of a name, when it is one thing's only (three letters or more)
        w = rest || q
        return [] if w.size < 3

        starts = (kind ? [kind] : order).flat_map { |k| (index[k] || {}).select { |n, _| n.start_with?(w) }.values.flatten }.uniq { |h| [h.kind, h.id] }
        starts.size == 1 ? starts : []
      end

      # Names with these words in them, for 'help search'.
      def search(words)
        ws = clean(words).split
        return [] if ws.empty?

        order.flat_map { |k| (index[k] || {}).select { |n, _| ws.all? { |w| n.include?(w) } }.values.flatten }.uniq { |h| [h.kind, h.id] }
      end

      def all(kind) = (index[kind.to_s] || {}).values.flatten.uniq(&:id).sort_by { |h| h.name.downcase }
      def kinds = index.keys
      def order = KINDS + (index.keys - KINDS)

      def index
        d = rpg.defs
        c = combat&.defs
        packs = @engine.content.all(:help_topic).select { |x| x.attributes[:reference] }
        sig = [d.object_id, c.object_id, packs.map(&:object_id)]
        return @index[1] if @index && @index[0] == sig

        out = Hash.new { |h, k| h[k] = {} }
        add = lambda do |kind, id, name, defn, *more|
          hit = Hit.new(kind, id.to_s, name.to_s, defn)
          [name, id.to_s.tr("_", " "), *more].map { |n| clean(n) }.uniq.each { |n| (out[kind][n] ||= []) << hit unless n.empty? }
        end
        d.stats.each_value { |s| s.skill? || add.("statistic", s.id, s.name, s, s.abbrev) }
        d.resources.each_value { |r| add.("resource", r.id, r.name, r) }
        d.skills.each_value { |s| add.("skill", s.id, s.name, s) if d.skill_in_play?(s.id) }
        d.techniques.each_value { |t| add.("technique", t.id, t.name, t) }
        c&.all(:state)&.each_value { |s| add.("state", s.id, s.name, s) }
        packs.each { |x| add.(x.attributes[:reference].to_s, x.id, x.attributes[:title], x, *Array(x.attributes[:aliases])) }
        out.default_proc = nil # (a game without some kind of entry simply has none)
        @index = [sig, out.freeze]
        @index[1]
      end

      def clean(words) = ANSI.strip(words.to_s).downcase.tr("_", " ").tr("’", "'").squeeze(" ").strip

      def split_kind(q)
        first, rest = q.split(" ", 2)
        k = KIND_WORDS[first] || (first if index.key?(first) && !KINDS.include?(first))
        rest && k ? [k, rest] : [nil, nil]
      end

      def by_shortcut(word, actor)
        sc = @engine.respond_to?(:shortcuts) ? @engine.shortcuts : nil
        return [] unless sc&.enabled? && !word.include?(" ") && actor.is_a?(Character)

        r = sc.resolve(actor, word)
        d = r&.first or return []
        t = rpg.defs.techniques.values.find { |x| x.action.to_s == d.id.to_s } or return []
        [Hit.new("technique", t.id, t.name, t)]
      rescue StandardError
        []
      end

      # -- pages ------------------------------------------------------------------------------------

      def page(f, hit, actor, others: [])
        body = case hit.kind
               when "statistic" then statistic(f, hit.def, actor)
               when "resource" then resource(f, hit.def, actor)
               when "skill" then skill(f, hit.def, actor)
               when "technique" then technique(f, hit.def, actor)
               when "state" then state(f, hit.def)
               else topic(f, hit)
               end
        also = others.map { |o| f.command("help #{o.kind} #{o.name.downcase}") }
        f.lines(*body.compact, *(also.empty? ? [] : ["", f.wrap(f.c(:dim, "Also: #{also.join(', ')}"))]))
      end

      def topic(f, hit)
        a = hit.def.attributes
        [f.header(hit.name, hit.kind.capitalize), f.wrap(a[:text].to_s)]
      end

      # A title in two halves, a paragraph, then parts under small headings.
      def part(f, title, lines)
        lines = Array(lines).compact
        lines.empty? ? [] : ["", f.subheader(title), *lines]
      end

      def bullets(f, items) = items.compact.map { |x| f.wrap(x, indent: 2) }
      def join(list, word = "and") = list.size < 2 ? list.join : "#{list[0..-2].join(', ')} #{word} #{list[-1]}"
      def num(v) = v.to_f == v.to_f.round ? v.to_i.to_s : v.to_f.round(1).to_s
      def pct(v) = "#{(v * 100).round}%"
      def stat_name(id) = rpg.defs.stat(id.to_s.split(".").last)&.name || id.to_s.tr("_", " ").capitalize
      def names(weights) = join(Hash(weights).select { |_, w| w.to_f.positive? }.sort_by { |_, w| -w.to_f }.map { |k, _| stat_name(k) })
      def seconds(s) = s.to_f >= 120 ? "#{num(s.to_f / 60)} minutes" : "#{num(s)} seconds"

      # -- a statistic --------------------------------------------------------------------------------

      def statistic(f, s, actor)
        out = [f.header(s.name, "Statistic")]
        out << f.wrap(s.description.to_s) unless s.description.to_s.empty?
        if actor && rpg.block(actor)&.then { rpg.value(actor, s.id) }
          v = rpg.value(actor, s.id)
          r = rpg.rank(actor, s.id)
          out += ["", f.kv([["Yours", "#{num(v)}#{r ? " (rank #{r.respond_to?(:name) ? r.name : r})" : ''}"]])]
        end
        out += part(f, "In a fight", bullets(f, statistic_uses(s.id, actor)))
        skills = rpg.defs.skills.values.select { |k| rpg.defs.skill_in_play?(k.id) && Hash(k.skill["scaling"]).key?(s.id) }.sort_by { |k| [-k.skill["scaling"][s.id].to_f, k.name] }
        out += part(f, "Skills it helps", bullets(f, [skills.empty? ? nil : listed(skills.map(&:name), 12)]))
        asks = rpg.defs.techniques.values.count { |t| needs_stat?(t.requires, s.id) }
        out += bullets(f, ["#{asks} techniques and abilities ask for a minimum of it."]) if asks.positive?
        out + ["", f.hint("'stats #{s.name.downcase}' shows where your value comes from.")]
      end

      def listed(names, max) = names.size > max ? "#{names.first(max).join(', ')} and #{names.size - max} more" : join(names)

      def needs_stat?(cond, id)
        case cond
        when Array then cond.any? { |c| needs_stat?(c, id) }
        when Hash then cond["stat"].to_s == id || cond.values.any? { |v| (v.is_a?(Hash) || v.is_a?(Array)) && needs_stat?(v, id) }
        else false
        end
      end

      # (1.0.39) The kinds of weapon whose damage grows with statistics of
      # their own: { "rifle" => {"perception" => 1.5} }.
      def weapons_by_stat
        g = @engine.gear
        return {} unless g&.enabled?

        g.defs.ids(:weapon_class).filter_map do |id|
          w = g.defs.weapon_class(id)
          p = Hash(w["profiles"]).values.first
          [w.name.to_s.downcase, p["stats"]] if p && p["stats"].is_a?(Hash)
        end.to_h
      end

      # What the combat rules in force use a statistic for.
      def statistic_uses(id, actor)
        c = combat or return []
        has = ->(w) { Hash(w)[id].to_f.positive? }
        out = []
        acc = c.policy("accuracy")
        out << "Hitting what you aim at." if has.(acc["attack"])
        out << "Not being hit." if has.(acc["evade"])
        dp = c.policy("defense")
        ways = { "dodge" => "dodging", "block" => "blocking", "parry" => "parrying", "intercept" => "shooting down what is fired at you" }.select { |k, _| has.(Hash(dp[k])["weights"]) }.values
        out << "#{join(ways)}.".then { |x| x[0].upcase + x[1..] } if ways.any?
        types = Hash(c.policy("damage_stats")).select { |_, w| has.(w) }.keys
        own = weapons_by_stat
        others = own.reject { |_, w| has.(w) }.keys
        out << "How hard you hit: #{join(types.map { |x| x.tr('_', ' ') })} damage#{", but not with a #{join(others, 'or')}" if types.include?('physical') && others.any?}." if types.any?
        mine = own.select { |_, w| has.(w) }.keys
        out << "How hard you hit with a #{join(mine, 'or')}." if mine.any? && types.empty?
        cr = c.policy("crit")
        out << "Finding the weak spot: critical hits." if has.(cr["attack"])
        out << "Leaving none: fewer critical hits against you." if has.(cr["defend"])
        out << "Shrugging damage off." if has.(c.policy("mitigation")["durability_stats"])
        d = c.defs.mode(c.send(:default_mode_id)) if c.respond_to?(:default_mode_id, true)
        d ||= c.defs.mode(c.policy("default_mode"))
        out + round_uses(c, d, id, actor)
      end

      def round_uses(c, d, id, actor)
        return [] unless d && d["rounds"]

        out = []
        if (b = c.basics_def(d)) && ([b["stat"]] + Hash(b["stats"]).values).map(&:to_s).include?(id)
          now = actor && c.engaged?(c.combatant_of(actor)) ? c.basic_attacks_of(c.combatant_of(actor)) : nil
          out << "How many basic attacks you make each round, with your weapon's own pace#{now ? " (now #{num(now[:rate])})" : ''}."
        end
        rs = c.round_opt(d, "round_stats")
        kinds = Combat::Rounds::PREP_STATS.select { |_, s| s == id }.keys
        if (at = rs.dig("prep", "at"))
          own = weapons_by_stat
          aimed, others = own.partition { |_, w| w.keys.first.to_s == id }.map { |l| l.map(&:first) }
          with = kinds.any? ? "#{join(kinds)} techniques#{" (but not with a #{join(others, 'or')})" if kinds.include?('physical') && others.any?}" : nil
          with ||= "techniques with a #{join(aimed, 'or')}" if aimed.any?
          out << "At #{num(at)}, #{with} that take two rounds or more to prepare take one fewer." if with
        end
        out << "At #{num(rs.dig('reactions', 'at'))}, one more reaction a round." if rs.dig("reactions", "stat") == id
        res = c.round_opt(d, "resist")
        what = { "physical" => "weapon techniques", "energy" => "energy techniques" }.select { |k, _| res[k] == id }.values
        out << "Holding on to #{join(what)} you are preparing when you are struck." if what.any?
        out
      end

      # -- a resource ---------------------------------------------------------------------------------

      def resource(f, r, actor)
        out = [f.header(r.name, "Resource"), (f.wrap(r.description.to_s) unless r.description.to_s.empty?)]
        rows = []
        if actor && rpg.block(actor)&.has_resource?(r.id)
          rows << ["Yours", "#{num(rpg.resource_value(actor, r.id).round)} of #{num(rpg.resource_max(actor, r.id).round)}"]
        end
        g = rpg.defs.regens[r.regen.to_s] if r.regen
        if g && g.rate.to_f.positive?
          rows << ["Comes back", "#{num(g.rate.to_f * 60)} a minute#{", from #{seconds(g.delay)} after you last lost any" if g.delay.to_f.positive?}"]
          rest = Hash(g.rest).map { |k, v| "#{{ 'sit' => 'sitting', 'rest' => 'resting', 'sleep' => 'sleeping' }[k.to_s] || k} x#{num(v)}" }
          rows << ["Faster", rest.join(", ")] unless rest.empty?
        end
        out += ["", f.kv(rows)] unless rows.empty?
        out
      end

      # -- a skill --------------------------------------------------------------------------------------

      PRACTICE = { "combat_hit" => "landing blows", "combat_defense" => "keeping blows off", "technique" => "using its techniques", "craft" => "making things",
                   "extract" => "working deposits", "harvest" => "harvesting", "explore" => "exploring", "treat" => "treating wounds",
                   "quest" => "quests", "achievement" => "achievements", "custom" => nil }.freeze
      METHODS = { "trainer" => "a trainer", "book" => "a book", "scroll" => "a scroll", "quest" => "quests", "instructor" => "another player who is good at it",
                  "practice" => nil }.freeze

      def skill(f, s, actor)
        h = s.skill || {}
        cat = rpg.defs.category(s.category)&.name if s.category
        out = [f.header(s.name, cat || "Skill")]
        out << f.wrap(s.description.to_s) unless s.description.to_s.empty?
        rows = []
        if actor && rpg.learned_skill?(actor, s.id)
          r = rpg.rank(actor, s.id, :natural)
          rows << ["Yours", "#{r.respond_to?(:name) ? r.name : r || 'Novice'}, #{num(rpg.skill_value(actor, s.id).to_f.round)} of #{num(s.max)}"]
        elsif actor
          rows << ["Yours", "not learned"]
        end
        rows << ["Statistics", names(h["scaling"])] unless Hash(h["scaling"]).empty?
        needs = Hash(h["prereqs"]).map { |k, v| "#{rpg.defs.skill(k)&.name || k} #{num(v)}" } + Hash(h["stats"]).map { |k, v| "#{stat_name(k)} #{num(v)}" }
        rows << ["To learn it", needs.join(", ")] unless needs.empty?
        kids = Array(rpg.defs.skill_children[s.id]).select { |k| rpg.defs.skill_in_play?(k.respond_to?(:id) ? k.id : k) }
        kids = kids.map { |k| k.respond_to?(:name) ? k.name : rpg.defs.skill(k)&.name }.compact
        rows << ["Leads to", listed(kids, 8)] unless kids.empty?
        rows << ["Part of", rpg.defs.skill(h["parent"])&.name] if h["parent"] && rpg.defs.skill(h["parent"]) && rpg.defs.skill_in_play?(h["parent"])
        out += ["", f.kv(rows)] unless rows.empty?
        out += part(f, "Getting better", bullets(f, skill_ways(s, h)))
        out += part(f, "What it opens", rank_lines(f, s, actor))
        out + ["", f.hint("'skill #{s.name.downcase}' for your progress; 'help <technique>' for one in full.")]
      end

      def skill_ways(s, h)
        rules = Array(h["practice"])
        ways = rules.filter_map do |r|
          w = PRACTICE.fetch(r["on"].to_s) { r["on"].to_s.tr("_", " ") } or next
          cls = Array(r.dig("when", "weapon_classes")).map { |x| x.to_s.tr("_", " ") }
          cls.empty? ? w : "#{w} with #{join(cls.map { |x| "#{x.match?(/\A[aeiou]/) ? 'an' : 'a'} #{x}" }, 'or')}"
        end.uniq
        trainers = rpg.defs.trainers.values.select { |t| t.skills.key?(s.id) }
        out = []
        out << "It grows by #{join(ways)}." unless ways.empty?
        out << "Taught by #{listed(trainers.map(&:name).uniq, 4)}." unless trainers.empty?
        out << "It grows with use." if out.empty?
        out
      end

      # Rank by rank: what it adds and the techniques it opens.
      def rank_lines(f, s, actor)
        ladder = rpg.defs.ladder_for(s) or return []
        val = actor && rpg.learned_skill?(actor, s.id) ? rpg.skill_value(actor, s.id).to_f : nil
        techs = rpg.defs.techniques.values.select { |t| Hash(t.skills).key?(s.id) }
        ladder.ranks.flat_map do |name, at|
          mine = techs.select { |t| rank_at?(ladder, t.skills[s.id], name, at) }.sort_by { |t| [t.order.to_i, t.name] }.map(&:name)
          gifts = Array(s.skill["passives"]).select { |x| rank_at?(ladder, x["at"], name, at) }.map { |x| gift_words(x) }
          text = [*gifts, (listed(mine, 8) unless mine.empty?)].compact
          next [] if text.empty?

          [f.wrap("#{f.c(val && val >= at.to_f ? :success : :label, name)}  #{f.c(:dim, "(#{num(at)})")}", indent: 2), *text.map { |x| f.wrap(x, indent: 4) }]
        end
      end

      # A skill's passive gift: "Sword accuracy (+1 Perception)".
      def gift_words(x) = mods_words(x["mods"]).then { |m| m.empty? ? x["name"].to_s : "#{x['name']} (#{m})" }

      def rank_at?(ladder, want, name, at)
        return want.to_s.casecmp?(name.to_s) unless want.is_a?(Numeric) || want.to_s.match?(/\A[\d.]+\z/)

        top = ladder.ranks.select { |_, x| x.to_f <= want.to_f }.last
        top && top[1].to_f == at.to_f
      end

      def mods_words(mods)
        Array(mods).map do |m|
          m = m.transform_keys(&:to_s)
          what = m["resource"] ? "#{rpg.defs.resource(m['resource'])&.name || m['resource']}#{' recovery' if m['target'].to_s == 'regen'}" : stat_name(m["stat"])
          v = m["value"].to_f
          "#{'+' if v >= 0}#{num(v)}#{'%' if m['op'].to_s == 'percent'} #{what}"
        end.join(", ")
      end

      # -- a combat state -------------------------------------------------------------------------------

      RESTRICTS = { "all" => "do anything", "heavy_attack" => "use heavy techniques", "counter" => "counter", "reposition" => "move about", "flee" => "flee",
                    "ranged_attack" => "shoot", "throw" => "throw", "basic_attack" => "attack", "quick_attack" => "make quick attacks", "special" => "use special techniques" }.freeze

      def state(f, s)
        rows = []
        rows << ["Lasts", seconds(s["duration"])] if s["duration"].to_f.positive?
        rows << ["You can't", listed(Array(s["restricts"]).map { |x| RESTRICTS[x.to_s] || x.to_s.tr("_", " ") }, 9)] unless Array(s["restricts"]).empty?
        rows << ["Changes", mods_words(s["mods"])] unless Array(s["mods"]).empty?
        title = s.name.to_s
        [f.header(title[0].upcase + title[1..], "Combat state"), (f.wrap(s["description"].to_s) unless s["description"].to_s.empty?), *(rows.empty? ? [] : ["", f.kv(rows)])]
      end
    end
  end
end
