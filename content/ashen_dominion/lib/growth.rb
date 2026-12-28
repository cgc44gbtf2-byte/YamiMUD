# frozen_string_literal: true

# (1.0.32) Statistics grow with use (data/growth.yml). Until now they were
# what creation made them, for good.
#
# It rides on skill practice, and so on its rules: what gives a proficiency
# no practice (the same target over and over, an ally, one's own characters,
# a lesson paid for) builds no statistic either. A proficiency already
# mastered still does. Practice targets have a rule of their own: slower,
# and a statistic's first steps only (`training`).
#
# What has grown is the statistic's own progression (docs/STATISTICS.md),
# saved with the character; the marks towards the next are in the
# character's "ad" state, under "growth".

module ADGrowth
  CFG = ADLib.load("growth").freeze
  STATS = ADChargen::STATS
  # skill => the statistics it builds, first the one it leans on most
  BUILDS = ADLib::PROFS.keys.to_h do |p|
    [ADLib.skill_of(p), (ADChargen.primary_stats(p).first(2) + Array(CFG.dig("also", p))).uniq.first(2)]
  end.merge(Hash(CFG["skills"])).freeze
  (BUILDS.values.flatten - STATS).each { |s| raise YamiMUD::ContentError, "data/growth.yml: no statistic #{s}" }
  LAST = ADWeakKeyMap.new # character => { statistic => the clock at its last mark }

  module_function

  def grown(c, stat, api) = api.rpg.block(c)&.progression(stat).to_f
  def needed(have) = CFG["marks"].to_f * (have.floor + 1)
  def marks(c, stat) = Hash(ADLib.state(c)["growth"])[stat] || {}

  # Practice of a skill.
  def practised(c, skill, api)
    Array(BUILDS[skill.to_s]).each_with_index { |s, i| mark!(c, s, api, i.zero? ? 1.0 : CFG["second"].to_f) }
  end

  # One mark for a statistic, unless it had one just now, enough today, or
  # has grown all it can.
  def mark!(c, stat, api, worth = 1.0, training: false)
    now = api.combat.clock_now
    last = LAST[c] ||= {}
    return if last[stat] && now - last[stat] < CFG["gap"].to_f

    have = grown(c, stat, api)
    return if have + 1e-9 >= (training ? CFG.dig("training", "limit") : CFG["limit"]).to_f

    m = marks(c, stat)
    day = Time.now.to_i / 86_400
    used = m["d"] == day ? m["u"].to_i : 0
    return if used >= CFG["daily"].to_i

    last[stat] = now
    sum = m["m"].to_f + worth * (training ? CFG.dig("training", "rate").to_f : 1.0)
    up = sum + 1e-9 >= needed(have)
    api.rpg.progress(c, stat, 1, reason: :practice) if up
    ADLib.update_state(c) { |s| s["growth"] = Hash(s["growth"]).merge(stat => { "m" => up ? 0.0 : sum.round(2), "d" => day, "u" => used + 1 }) }
    grew!(c, stat, api) if up
  end

  def grew!(c, stat, api)
    c.send_text("{bgreen}Your #{stat.tr('_', ' ').capitalize} has grown with use: it is now #{ADTraining.num(api.rpg.value(c, stat, :natural))}.{x}")
    api.events.publish(:ad_statistic_grew, character: c, stat: stat, grown: grown(c, stat, api))
  end

  # A creature that is nobody's: not a companion, not a practice target.
  def wild?(e, api)
    e.is_a?(YamiMUD::Mobile) && !e.is_a?(YamiMUD::Character) && !api.engine.companions.companion?(e) && !e["no_practice"] && !api.combat.practice_target?(e)
  end

  def struck(o, api)
    c = o.defender
    return unless c.is_a?(YamiMUD::Character) && wild?(o.attacker, api)

    contact = o.contact.to_s
    if %w[dodged parried].include?(contact) then mark!(c, "reflexes", api)
    elsif contact == "blocked" || o.final.to_f >= CFG["blow"].to_f * api.rpg.resource_max(c, :health).to_f then mark!(c, "durability", api)
    end
  end

  # A blow struck at a practice target, or one of a sparring frame's.
  def trained(who, act, api, defended: nil)
    return unless who.is_a?(YamiMUD::Character)

    stats = defended.nil? ? attack_stats(act, api) : [defended ? "reflexes" : "durability"]
    stats.each_with_index { |s, i| mark!(who, s, api, i.zero? ? 1.0 : CFG["second"].to_f, training: true) }
  end

  # What an action builds: what the first skill it would practise builds
  # (the skills' own "when" rules, so a bow builds what a bow builds), else
  # its technique's skills'; bare hands and the rest, by reach.
  def attack_stats(act, api)
    rpg = api.rpg
    attrs = rpg.combat_attrs(act)
    st, = rpg.practice_rules("combat_hit").find { |x, r| BUILDS[x.id.to_s] && rpg.when_match?(r["when"], attrs) && rpg.skill_access?(act.actor, x.id) }
    return BUILDS[st.id.to_s] if st

    t = Array(rpg.technique_actions[act.defn.id]).first
    (t && t.skills.keys.filter_map { |s| BUILDS[s.to_s] }.first) || (attrs["ranged"] == ["true"] ? %w[perception reflexes] : %w[strength speed])
  end

  def table(c, api, f)
    rows = STATS.map do |s|
      g = grown(c, s, api)
      full = g + 1e-9 >= CFG["limit"].to_f
      [s.tr("_", " ").split.map(&:capitalize).join(" "), ADTraining.num(api.rpg.value(c, s, :natural)), "+#{ADTraining.num(g)} of #{CFG['limit']}",
       full ? "all it can" : "#{(100 * marks(c, s)["m"].to_f / needed(g)).floor.clamp(0, 99)}%"]
    end
    f.lines(f.header("Statistic Growth"), f.table(rows, headers: ["Statistic", "Now", "Grown", "To the next"]), "",
            f.wrap("Statistics grow as you use what leans on them: heavy blows build Strength, dodging Reflexes, hacking Intelligence. Training targets " \
                   "help with the first #{CFG.dig('training', 'limit')}. Each step takes longer than the last."))
  end
end

# Called for every practice award, a mastered skill's too. Lessons, books,
# the origin's start and a branch's share are not one's own practice.
skill_progression_rule do |entity, skill, amount, source, api|
  own = entity.is_a?(YamiMUD::Character) && amount.to_f.positive? && !source.to_s.include?(":") && !%w[origin script test].include?(source.to_s) &&
        !ADTraining.training?(entity, api)
  YamiMUD.best_effort("statistic growth") { ADGrowth.practised(entity, skill, api) } if own
  amount
end

%i[combat_attack_connected combat_attack_missed].each do |ev|
  on(ev) do |e|
    o = e[:outcome] or next
    ADGrowth.struck(o, ADHooks.api) if o.defender.is_a?(YamiMUD::Character) && ADHooks.api
  end
end

command "growth", category: "ashen dominion", usage: "growth", help: "How far your statistics have grown with use." do |ctx|
  ctx.reply(ADGrowth.table(ctx.actor, ctx.api, ctx.api.format(ctx.actor)))
end
