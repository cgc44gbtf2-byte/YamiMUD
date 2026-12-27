# frozen_string_literal: true

# (1.0.26) Recommendations: what would suit a character as they are now
# (statistics, proficiencies, equipment, money, companion), worked out from
# the game's own rules each time. Suggestions only: nothing is ever barred
# or bound to a build. What can be done now is always told apart from what
# still needs training, money or standing.

module ADRecommend
  MAX = 6

  module_function

  def profs(c, api) = ADLib::PROFS.keys.select { |p| api.rpg.learned_skill?(c, ADLib.skill_of(p)) }
  def value(c, api, pid) = api.rpg.skill_value(c, ADLib.skill_of(pid), :natural).to_f
  def stat(c, api, st) = api.rpg.value(c, st).to_f

  # The style they lean to: the category their proficiencies weigh most in.
  def style(c, api)
    profs(c, api).group_by { |p| ADLib::PROFS.dig(p, "category") }.transform_values { |l| l.sum { |p| value(c, api, p) } }.max_by(&:last)&.first
  end

  def plain(text) = YamiMUD::ANSI.strip(text.to_s)
  def cap(text) = plain(text).sub(/\A(?:an?|the|some)\s+/i, "").sub(/\A./, &:upcase)

  # -- techniques --------------------------------------------------------------------------------------------

  # {now: [[technique, how]], soon: [[technique, what it needs]]}
  def techniques(c, api)
    now = []
    soon = []
    mine = profs(c, api).sort_by { |p| -value(c, api, p) }
    mine.each do |pid|
      ADTech.rows(api, c, pid).each do |a, status, why|
        next if a["starter"] && status == :learned

        if status == :available
          t = api.rpg.defs.technique(a["id"])
          use = t ? api.rpg.technique_use_problems(c, t) : []
          now << [a, "#{ADTech.prof_name(pid)}; #{ADTech.learn_words(a)}#{use.empty? ? '' : " (to use it: #{ADMastery.why_words(use.first)})"}"]
        elsif status == :locked && why.size == 1
          soon << [a, ADMastery.why_words(why.first), pid]
        end
      end
    end
    ADLib::COMBINED.each_value do |a|
      next unless (a["combined"].keys - mine).empty?

      st, = api.rpg.technique_status(c, a["id"]) rescue next
      now << [a, "combines #{ADMastery.needs_words(a)}; #{ADTech.learn_words(a)}"] if st.to_s == "available"
    end
    { now: now.first(MAX), soon: soon.first(MAX) }
  end

  # -- proficiencies --------------------------------------------------------------------------------------------

  # Unlearned ones, best fit first: their statistics are the character's
  # better ones, and they combine with something already known.
  def proficiencies(c, api)
    mine = profs(c, api)
    top = ADChargen::STATS.max_by(8) { |s| stat(c, api, s) }
    list = (ADLib::PROFS.keys - mine).map do |pid|
      fit = ADChargen.primary_stats(pid)
      score = fit.each_with_index.sum { |s, i| (8 - (top.index(s) || 8)) * (3 - i) }
      combos = ADLib::COMBINED.values.select { |a| a["combined"].key?(pid) && a["combined"].keys.all? { |k| k == pid || mine.include?(k) } }
      [pid, score + 4 * [combos.size, 3].min, fit, combos]
    end
    list = list.sort_by { |pid, s, *| [-s, pid] }
    teach = ->(pid) { Hash(ADLib::PROFS.dig(pid, "trainers")).keys.find { |civ| trusted?(c, civ) } }
    now, later = list.partition { |pid, *| teach.(pid) }
    { now: now.first(5).map { |pid, _, fit, combos| [pid, fit, combos, teach.(pid)] }, later: later.first(3).map { |pid, _, fit, combos| [pid, fit, combos, nil] } }
  end

  def trusted?(c, civ) = c.standing(ADLib.civ(civ)["faction"]) >= (ADLib.setting(:training, :cross_training_standing) || 50).to_i

  # -- equipment ---------------------------------------------------------------------------------------------------

  # How much an item does for this character (0: nothing they can use).
  # Not its rank: a weapon counts by its damage and their skill with its
  # kind, armour by protection and shelter, less for weight they can't bear.
  def worth(c, view, api)
    s = view.mods.sum { |m| m["op"].to_s == "add" ? m["value"].to_f * (m["stat"] ? 1.0 : 0.1) : 0.0 }
    if view.weapon
      best = view.weapon["profiles"].values.map { |p| Array(p["damage"]).then { |d| d.empty? ? 0 : d.sum / d.size.to_f } }.max.to_f
      s += best * (0.6 + 0.4 * [skill_with(c, view, api) / 200.0, 1.5].min)
    end
    s += view.armor["protection"].values.sum.to_f * 1.0 if view.armor && view.armor["protection"]
    s += view.shield["block"].to_f + view.shield["absorb"].to_f if view.shield
    s += Hash(view.props&.dig("survival")).values.sum.to_f / 25.0
    s *= [view.durability_pct / 100.0, 0.2].max if view.max_durability.to_f.positive?
    s
  end

  CLASS_PROFS = begin
    out = Hash.new { |h, k| h[k] = [] }
    ADLib::PROFS.each { |pid, p| Array(p["abilities"]).each { |a| Array(a["wielding"]).each { |w| out[w.to_s] |= [pid] } } }
    out
  end

  # Their skill with a weapon's kind: the best of the proficiencies whose
  # techniques use it.
  def skill_with(c, view, api)
    cls = view.weapon && view.weapon["class"].to_s
    kinds = [cls, *view.categories, *view.tags, view.subcategory.to_s]
    CLASS_PROFS.select { |w, _| kinds.include?(w) }.values.flatten.uniq.select { |p| api.rpg.learned_skill?(c, ADLib.skill_of(p)) }
               .map { |p| value(c, api, p) }.max.to_f
  end

  def usable?(c, view, api) = YamiMUD::Gear::Conditions.check(api.engine, c, view.requires)

  # What they use now where this would go: [items].
  def rivals(c, view, api)
    slots = view.slots.flatten
    api.gear.worn_items(c).select { |i, ks| ks.any? { |k| slots.include?(k.split(".").first) } && !!api.gear.view(i).weapon == !!view.weapon }.keys
  end

  # A clear gain: usable, of a kind they know (or armour), and at least a
  # tenth better than what is in its place.
  def gain(c, view, api)
    return nil unless view.equippable? && !view.categories.include?("component") && usable?(c, view, api).first
    return nil if view.weapon && skill_with(c, view, api).zero?
    return nil if view.shield && api.combat.wielded_weapons(c).any? { |w| api.gear.view(w).weapon["hands"].to_i > 1 } # (no hand free for it)

    old = rivals(c, view, api)
    return nil if old.any? { |i| i.props&.dig("ad_heirloom") } && view.weapon

    was = old.map { |i| worth(c, api.gear.view(i), api) }.max.to_f
    is = worth(c, view, api)
    is > [was * 1.1, was + 0.5].max ? is - was : nil
  end

  def better?(c, item, api)
    v = api.gear.view(item)
    v.equippable? && !YamiMUD::Gear::ItemData.worn?(item) && !gain(c, v, api).nil?
  rescue StandardError
    false
  end

  # {carried: [[item, gain]], buy: [[proto, price, keeper, room]], later: [[..., why]]}
  def equipment(c, api)
    out = { carried: [], buy: [], later: [] }
    api.gear.loose_items(c).each { |i| (g = better?(c, i, api) && gain(c, api.gear.view(i), api)) && out[:carried] << [i, g] }
    purse = c.balance(ADLib.currency).to_i
    commerce = api.engine.gameplay.respond_to?(:commerce) ? api.engine.gameplay.commerce : nil
    seen = {}
    area = api.engine.world.areas[ADRoutes.own_area(c).to_s]
    (area ? area.rooms.values : []).each do |room|
      ADRoutes.sells(room, api).each do |npc, rec|
        Array(rec&.dig("data", "sells")).each do |ref|
          next if seen[ref]

          seen[ref] = true
          p = api.engine.world.prototype(ref) or next
          next unless p.data.dig("gear", "weapon") || p.data.dig("gear", "armor") || p.data.dig("gear", "shield") || p.data.dig("gear", "mods")

          v = api.gear.view(p.instantiate)
          next if v.categories.include?("component")

          price = price_of(commerce, rec, p, c, room)
          ok, why = usable?(c, v, api)
          if ok && (g = gain(c, v, api))
            price <= purse ? out[:buy] << [p, price, npc, room, g] : out[:later] << [p, "costs #{price} drams (you have #{purse})", g]
          elsif !ok && v.weapon && skill_with(c, v, api).positive?
            out[:later] << [p, "needs #{why}", worth(c, v, api) / 4]
          end
        end
      end
    end
    out.transform_values { |l| l.sort_by { |x| -x.last.to_f }.first(4) }
  end

  def price_of(commerce, rec, proto, c, room)
    shop = rec && commerce && api_shop(c, rec)
    return commerce.buy_price(shop, proto, c, room).to_i if shop

    proto["value"].to_i
  rescue StandardError
    proto["value"].to_i
  end

  def api_shop(c, rec) = c.world && ADHooks.api(c)&.engine&.gameplay&.index&.get("shop", rec["key"])

  # -- the rest ------------------------------------------------------------------------------------------------------

  def companion(c, api)
    cs = api.engine.companions
    out = []
    mine = cs.companions_of(c)
    mine.each do |x|
      t = cs.template_of(x)
      role = ADCompTech::ALL[t&.id.to_s.delete_prefix("ad_")]&.dig("role").to_s
      out << [cap(x.name), role.empty? ? "" : "#{role.sub(/\A./, &:upcase)}, bond #{cs.bond(x).round}", care_words(cs, x)]
    end
    [mine, out]
  end

  def care_words(cs, x)
    low = cs.care_defs(x).find { |d| (cs.respond_to?(:care_value) ? cs.care_value(x, d.id) : 100).to_f < 40 } rescue nil
    return "is low on #{low.name.downcase}: 'companion feed'" if low
    return "'companion train' and fighting beside you raise its bond" if cs.bond(x) < 30

    "well cared for"
  end

  # Techniques the two could learn together with the companion here.
  def together(c, api, comp)
    ADLib::SYNC.values.select do |a|
      !api.rpg.technique_known?(c, a["id"]) && a["combined"].keys.all? { |p| api.rpg.learned_skill?(c, ADLib.skill_of(p)) } &&
        (ADCompTech::ALL[ADCompanionPassives.base_id(api.engine.companions.send(:cd, comp)["t"])]&.then { |d| ADSync.fits_data?(d, a.dig("sync", "with")) })
    end
  rescue StandardError
    []
  end

  def crafts(c, api)
    { "weaponsmithing" => "forge", "armorsmithing" => "forge", "manufacturing" => "fabricator", "robotics" => "fabricator", "cybernetics" => "cyber bench",
      "medicine" => "med station", "chemistry" => "med station", "artificing" => "aether infuser", "engineering" => "forge", "energy_manipulation" => "aether infuser" }
      .select { |p, _| ADLib::PROFS.key?(p) && api.rpg.learned_skill?(c, ADLib.skill_of(p)) }
  end

  # -- pages ------------------------------------------------------------------------------------------------------------

  def techniques_text(c, api, f)
    t = techniques(c, api)
    f.lines(f.header("Techniques for you"),
            f.section("You can learn now", t[:now].empty? ? "  Nothing new just yet: train a proficiency further." : f.table(t[:now].map { |a, how| [a["name"], how] })),
            t[:soon].empty? ? nil : ["", f.section("Next, with more training", f.table(t[:soon].map { |a, why, _| [a["name"], "needs #{why}"] }))],
            "", f.hint("'techniques <name>' describes one; 'guide trainer <proficiency>' leads to its teacher."))
  end

  def prof_row(pid, fit, combos, civ)
    bits = ["leans on #{fit.first(2).map { |s| s.tr('_', ' ') }.join(' and ')}"]
    bits << "opens #{combos.first['name']}" if combos.any?
    bits << (civ ? "taught in #{ADLib.civ(civ)['capital']}" : (w = Hash(ADLib::PROFS.dig(pid, "trainers")).keys.filter_map { |x| ADLib.civ(x)&.dig("capital") }).any? ? "taught in #{w.join(' and ')}, once they trust you" : "taught by nobody: found in play")
    [ADTech.prof_name(pid), bits.join("; ")]
  end

  def proficiencies_text(c, api, f)
    p = proficiencies(c, api)
    f.lines(f.header("Proficiencies for you"),
            f.wrap("Anything can be learned by anyone; these suit your statistics and what you already know."), "",
            f.section("You could start now", f.table(p[:now].map { |x| prof_row(*x) })),
            p[:later].empty? ? nil : ["", f.section("Later", f.table(p[:later].map { |x| prof_row(*x) }))],
            "", f.hint("'guide trainer <proficiency>' leads there; 'train <proficiency>' begins it."))
  end

  def equipment_text(c, api, f)
    e = equipment(c, api)
    none = e.values.all?(&:empty?)
    f.lines(f.header("Equipment for you"),
            none ? f.wrap("What you wear suits you as well as anything you carry or your capital's shops sell. Quests, creatures and crafting offer more.") : nil,
            e[:carried].empty? ? nil : f.section("You carry something better", f.table(e[:carried].map { |i, _| [cap(i.name), f.command("compare #{i.keywords.last}")] })),
            e[:buy].empty? ? nil : [e[:carried].empty? ? nil : "", f.section("You could buy now", f.table(e[:buy].map { |p, price, npc, room, _| [cap(p.name), "#{price} drams", "#{cap(npc.name)}, #{room.name}"] }))],
            e[:later].empty? ? nil : ["", f.section("Later", f.table(e[:later].map { |p, why, _| [cap(p.name), why] }))],
            "", f.hint("Judged by what it does for you, not by rank. 'compare <item>' shows why; 'guide merchant <item>' leads to it."))
  end

  def companion_text(c, api, f)
    mine, rows = companion(c, api)
    want = Array(ASSIST.dig("roles", style(c, api).to_s))
    with = mine.first
    sync = with ? together(c, api, with).first(3) : []
    f.lines(f.header("Companions for you"),
            rows.empty? ? f.wrap("No companion travels with you.") : f.table(rows),
            want.empty? ? nil : f.wrap("With your style (#{style(c, api)}), a #{want.first(2).join(' or a ')} covers what you lack."),
            sync.empty? ? nil : ["", f.section("You two could learn together", f.table(sync.map { |a| [a["name"], ADSync.words(a)] }))],
            "", f.hint("'guide route companions' leads to your capital's vendor; 'mastery synchronized' lists what you can do together."))
  end

  def overview(c, api, f)
    st = style(c, api)
    t = techniques(c, api)
    p = proficiencies(c, api)[:now].first
    e = equipment(c, api)
    rows = []
    rows << ["Fighting", ASSIST.dig("strategies", st)] if st
    rows << ["Technique", t[:now].any? ? "#{t[:now].first[0]['name']} is open to you" : (t[:soon].any? ? "#{t[:soon].first[0]['name']} next: it needs #{t[:soon].first[1]}" : nil)]
    rows << ["Proficiency", p && "#{ADTech.prof_name(p[0])} would suit you"]
    rows << ["Equipment", e[:carried].any? ? "you carry #{plain(e[:carried].first[0].name)}, which is better than what you use" : (e[:buy].any? ? "#{plain(e[:buy].first[0].name)}, #{e[:buy].first[1]} drams" : nil)]
    crafts = crafts(c, api)
    rows << ["Crafting", crafts.any? ? "your #{ADTech.prof_name(crafts.keys.first)} works at a #{crafts.values.first}: 'guide route #{crafts.values.first}', then 'recipes'" : nil]
    rows << ["Quest", (q = ADQuests.list(c, api).first) && "#{q[:quest].name}, from #{plain(q[:giver])}"]
    f.lines(f.header("Suggestions for you"), f.kv(rows), "",
            f.wrap("More: #{%w[techniques proficiencies equipment companion].map { |w| f.command("recommend #{w}") }.join(', ')}, #{f.command('guide quests')}."))
  end
end

# -- quests worth taking (gameplay/quests.rb decides which may be) ------------------------------------------------------
module ADQuests
  STYLES = { "kill" => "combat", "deliver" => "gathering", "collect" => "gathering", "visit" => "exploration", "talk" => "social" }.freeze
  RANK_COST = { "elite" => 40, "boss" => 200, "world_boss" => 400 }.freeze

  module_function

  def styles(quest, api)
    out = api.engine.gameplay.quests.objectives(quest).map do |o|
      next "construction" if o.kind == "flag" && o.ref.to_s.start_with?("ad_built")
      next "crafting" if o.kind == "flag" && o.ref.to_s.start_with?("ad_crafted")
      next "companions" if o.kind == "flag" && o.ref.to_s.start_with?("ad_companion")

      STYLES[o.kind] || (quest["rewards"].is_a?(Hash) && o.kind == "money" ? "economic" : nil)
    end.compact.uniq
    out << "economic" if quest.name.match?(/contract|trade|haul/i)
    out.uniq
  end

  # How hard its hunting is: the creatures' tiers and ranks.
  def difficulty(quest, api)
    api.engine.gameplay.quests.objectives(quest).sum do |o|
      next 2 unless o.kind == "kill"

      p = api.engine.world.prototype(o.ref)
      Hash(p&.data&.dig("props")).then { |x| 10 + TIERS.index(x["ad_tier"]).to_i * 15 + RANK_COST[x["ad_rank"]].to_i }
    end
  end
  TIERS = ADLib.load("creatures")["tiers"].sort_by { |_, t| t["health"].to_f }.map(&:first).freeze

  # How much they can take on: best mastery and quests done.
  def readiness(c, api)
    best = ADRecommend.profs(c, api).map { |p| ADRecommend.value(c, api, p) }.max.to_f
    30 + best / 6.0 + Hash(c.quest_log["completed"]).size * 3
  end

  # A creature beside them, in words: what 'consider' adds.
  def measure(c, npc, api)
    x = npc.props || {}
    return nil unless x["ad_tier"]

    lead = { "elite" => "An elite: work for one prepared fighter, or two", "boss" => "A boss: work for two to four", "world_boss" => "A world boss: work for four to six" }[x["ad_rank"]]
    r = (10 + TIERS.index(x["ad_tier"]).to_i * 15) / readiness(c, api)
    word = if r < 0.6 then "it should be an easy fight for you"
           elsif r < 1.0 then "you look about its match"
           elsif r < 1.6 then "it would be a hard fight for you"
           else "it is far beyond you for now"
           end
    lead ? "#{lead}." : "#{word.sub(/\A./, &:upcase)}."
  end

  # [{quest:, giver:, room:, styles:, hard:, done:}], best first: open to
  # them now, from someone they could know, nearest their measure.
  def list(c, api)
    q = api.engine.gameplay.quests
    ready = readiness(c, api)
    here = {}
    api.engine.world.rooms.each { |r| r.npcs.each { |n| here[n.proto_id] ||= [n, r] if n.proto_id } if ADRoutes.known?(c, r, api) }
    mine = ADRecommend.style(c, api)
    api.engine.gameplay.index.all("quest").filter_map do |quest|
      n, room = here[quest["giver"]]
      next unless n && q.refusal(c, quest).nil?

      hard = difficulty(quest, api)
      next if hard > ready * 2.5 + 40

      kinds = styles(quest, api)
      score = -(hard - ready).abs / 10.0
      score += 6 if room.area&.key == ADRoutes.own_area(c)
      score += 3 if %w[melee ranged].include?(mine) ? kinds.include?("combat") : (kinds - ["combat"]).any?
      score -= 2 if quest["repeatable"]
      score -= 4 if q.completions(c, quest).positive?
      { quest: quest, giver: n.name, room: room, styles: kinds, hard: hard, score: score, tough: hard > ready * 1.4 }
    end.sort_by { |x| [-x[:score], x[:quest].name] }
  end

  # One of each kind of work first, so every way of playing finds something.
  def pick(all, max = 6)
    first = all.group_by { |x| x[:styles].first || "other" }.values.map(&:first).sort_by { |x| -x[:score] }
    (first + (all - first)).first(max).sort_by { |x| -x[:score] }
  end

  def text(c, api, f = api.format(c))
    active = api.engine.gameplay.quests.active(c)
    all = pick(list(c, api))
    rows = all.map { |x| [x[:quest].name, x[:styles].join(", "), "#{ADRecommend.cap(x[:giver])}, #{x[:room].name}#{x[:tough] ? ' (hard: bring help)' : ''}"] }
    f.lines(f.header("Quests for you"),
            active.empty? ? nil : f.section("Under way", f.list(active.map { |q| q.name })), active.empty? ? nil : "",
            rows.empty? ? f.wrap("Nobody you know has new work for you. Explore, or raise your standing: 'reputation'.") : f.section("Open to you", f.table(rows)),
            "", f.hint("'guide route <giver>' leads there; 'quest list' beside them offers it, 'quest accept <name>' takes it."))
  end
end

command "recommend", aliases: %w[recommendations], category: "ashen dominion", usage: "recommend [techniques | proficiencies | equipment | companion | quests]",
                     help: "What would suit you as you are now: techniques, proficiencies, equipment, companions and work. Suggestions only." do |ctx|
  me = ctx.actor
  api = ctx.api
  f = api.format(me)
  word = ctx.args.to_s.strip.downcase
  text = case word
         when "" then ADRecommend.overview(me, api, f)
         when /\Atech/, "abilities" then ADRecommend.techniques_text(me, api, f)
         when /\Aprof/, "skills" then ADRecommend.proficiencies_text(me, api, f)
         when /\Aequip/, "gear", "weapon", "armor", "armour" then ADRecommend.equipment_text(me, api, f)
         when /\Acompanion/ then ADRecommend.companion_text(me, api, f)
         when /\Aquest/ then ADQuests.text(me, api, f)
         else ctx.usage!
         end
  ctx.reply(text)
end

# 'quests recommended': the quest command keeps its own words; this one is answered here.
on(:command) do |e|
  next unless e[:command] == "quest" && e[:args].to_s.strip.match?(/\Arecommend(?:ed|ations?)?\z/i)

  c = e[:actor]
  api = ADHooks.api(c) or next
  e[:ctx].reply(ADQuests.text(c, api))
  e.cancel!
end

# 'consider' says what is to be seen; this adds how hard a fight it would be.
on(:command_completed) do |e|
  c = e[:actor]
  next unless e[:command] == "consider" && c.is_a?(YamiMUD::Character) && c.room

  api = ADHooks.api(c) or next
  t = YamiMUD::Targeting.find(c.room.npcs, e[:args].to_s) or next
  w = ADQuests.measure(c, t, api) and c.send_text(w)
end
