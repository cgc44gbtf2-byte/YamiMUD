# frozen_string_literal: true

# (1.0.13) The technique roster's numbers (data/techniques.yml).
#
# Each technique there names a stage (1 Novice ... 6 Grandmaster) and an
# archetype; this file turns it into an ability in the form the existing
# builder already reads (proficiencies.yml `abilities`: type, mult or
# damage, costs, cooldown, requires, effects), so lib/skills.rb makes the
# combat action and the skill technique exactly as it always has.
#
# Numbers grow from the proficiency's reference (its Novice techniques'
# own balanced numbers, or `ref`), by stage and by archetype:
#   power        1.00, 1.12, 1.25, 1.40, 1.55, 1.80 by stage: a little more
#                at each stage, never a different order of magnitude
#   cooldown     the archetype's own, a little longer at each stage; every
#                Grandmaster technique 90 s or more (an ultimate)
#   time factor  a longer cooldown earns a bigger hit, (cooldown / 6)^0.6,
#                capped at 2.5: an ultimate is a few hits, not a fight
#   archetype    an area hit is 0.6 a target; a heavy blow 1.15; damage
#                over time is half up front, then an injury that hurts for
#                eight seconds (its rate by stage);
#                a crowd-control hit 0.6
# Defined before lib/core.rb, which merges the result into its proficiencies.

module ADTechGen
  module_function

  STAGES = %w[Novice Apprentice Adept Expert Master Grandmaster].freeze
  POWER = [1.0, 1.12, 1.25, 1.4, 1.55, 1.8].freeze
  REQUIRE = [10, 12, 14, 16, 18, 20].freeze

  COOLDOWN = {
    "hit" => 6, "flurry" => 10, "heavy" => 14, "dot" => 12, "area" => 18, "reach" => 14, "counter" => 8,
    "stance" => 30, "cc" => 14, "move" => 15, "heal" => 18, "group_heal" => 40, "regen" => 30, "restore" => 45,
    "buff" => 40, "group_buff" => 60, "debuff" => 20, "conceal" => 45, "detect" => 30, "summon" => 120,
    "transform" => 150, "craft" => 240, "extract" => 240, "environ" => 180, "vehicle" => 60, "companion" => 45,
    "trade" => 600
  }.freeze
  COST = {
    "hit" => 3, "flurry" => 6, "heavy" => 6, "dot" => 5, "area" => 8, "reach" => 6, "counter" => 3, "stance" => 4,
    "cc" => 5, "move" => 4, "heal" => 6, "group_heal" => 12, "regen" => 8, "restore" => 3, "buff" => 6,
    "group_buff" => 8, "debuff" => 5, "conceal" => 5, "detect" => 4, "summon" => 15, "transform" => 15,
    "craft" => 4, "extract" => 4, "environ" => 6, "vehicle" => 5, "companion" => 5, "trade" => 3
  }.freeze
  DAMAGE = { "hit" => 1.0, "flurry" => 1.05, "heavy" => 1.15, "dot" => 0.55, "area" => 0.6, "reach" => 0.9,
             "counter" => 0.8, "cc" => 0.6 }.freeze
  DEFAULT_REF = { "weapon" => 2.4, "shot" => 2.2, "unarmed" => 2.6, "art" => [20, 38], "tool" => [18, 34] }.freeze

  # How each place in a proficiency's list is acquired (its index among the
  # techniques of its stage): stage => [first, second, ...].
  LEARN = {
    1 => %w[trainer trainer trainer], 2 => %w[trainer milestone], 3 => %w[trainer codex_elite],
    4 => %w[reputation research], 5 => %w[codex_boss relic], 6 => %w[codex_world]
  }.freeze

  # The reference: a Novice weapon multiplier or art damage, at a
  # 6-second cooldown, from the proficiency's own balanced techniques.
  UTILITY_CATEGORIES = %w[survival production].freeze

  def reference(spec, existing, category = nil)
    return spec["ref"] if spec["ref"]

    style = spec["style"]
    novice = Array(existing).select { |a| a["rank"].to_s == "Novice" }
    norm = ->(v, cd) { v * ((6.0 / [cd.to_f, 4.0].max)**0.6) }
    if %w[weapon shot unarmed].include?(style)
      vals = novice.filter_map { |a| a["mult"] && norm.(a["mult"].to_f, a["cooldown"] || 6) }
      vals.empty? ? DEFAULT_REF[style] : median(vals)
    else
      vals = novice.filter_map do |a|
        b = a.dig("damage", 0, "base") or next
        next if (b[0].to_f + b[1].to_f) < 10 # a token damage (a debuff), not a reference

        norm.((b[0].to_f + b[1].to_f) / 2.0, a["cooldown"] || 6)
      end
      mid = vals.empty? ? nil : median(vals)
      return DEFAULT_REF[style] unless mid

      # Fair within a role: an earlier ability set that is unusually weak or
      # strong (debuffs, one big nuke) doesn't decide a whole proficiency.
      # Production and survival may sit lower (they are mostly utility).
      norm_mid = DEFAULT_REF[style].sum / 2.0
      mid = mid.clamp(norm_mid * (UTILITY_CATEGORIES.include?(category) ? 0.6 : 0.85), norm_mid * 1.15)
      [(mid * 0.66).round(1), (mid * 1.34).round(1)]
    end
  end

  def median(v) = v.sort[v.size / 2]

  def time_factor(cd) = [(cd / 6.0)**0.6, 2.5].min

  # proficiency id, its spec (techniques.yml), its definition
  # (proficiencies.yml) => the ability hashes to add
  def abilities(pid, spec, prof, category = prof["category"])
    existing = Array(prof["abilities"])
    ref = reference(spec, existing, category)
    fresh = existing.empty?
    seen = Hash.new(0)
    starters = 0
    skill = prof["reuse"] || pid
    Array(spec["techniques"]).map do |row|
      id, name, stage, arche, desc, opt = row
      opt = (opt || {}).transform_keys(&:to_s)
      n = seen[stage]
      seen[stage] += 1
      learn = opt["learn"] || LEARN.fetch(stage)[n] || LEARN.fetch(stage).last
      a = build(pid, skill, spec, ref, id, name, stage, arche, desc, opt)
      a["learn"] = learn
      a["stage"] = stage
      a["archetype"] = arche
      if fresh && stage == 1 && starters < 2 && !%w[conceal detect].include?(arche)
        a["starter"] = true
        starters += 1
      end
      a
    end.tap do |list|
      # a new proficiency starts with two introductory techniques, even
      # if one of them must be a concealment or a detection
      next unless fresh

      list.select { |a| a["stage"] == 1 && !a["starter"] }.first([2 - starters, 0].max).each { |a| a["starter"] = true }
    end
  end

  def build(pid, skill, spec, ref, id, name, stage, arche, desc, opt)
    style = spec["style"].to_s
    t = stage - 1
    base_cd = COOLDOWN.fetch(arche)
    cd = (base_cd * (1 + (0.08 * t))).round
    cd = [cd, 90].max if stage == 6
    power = POWER[t]
    stat = (opt["stat"] || spec["stat"] || "strength").to_s
    res = (spec["cost"] || "stamina").to_s
    a = { "id" => id, "name" => name, "description" => desc, "rank" => STAGES[t], "cooldown" => cd,
          "costs" => { res => (COST.fetch(arche) * (1 + (0.25 * t))).round },
          "requires" => { stat => REQUIRE[t] } }
    a["wielding"] = spec["wielding"] if spec["wielding"] && %w[weapon shot].include?(style) && DAMAGE.key?(arche)
    if DAMAGE.key?(arche)
      attack(a, style, spec, ref, arche, power * DAMAGE[arche] * time_factor(cd), stage, opt, skill)
    else
      # (1.0.42) the scratch a weakening technique leaves is the weapon's, or
      # the element's: cutting a tendon was "psychic damage"
      a["touch"] = spec["dmg"] || TOUCH[spec["wielding"].is_a?(Array) ? spec["wielding"].first : spec["wielding"]] if arche == "debuff"
      utility(a, arche, stage, opt, skill, stat)
      a.delete("touch")
    end
    # (1.0.42) bleeding or poison it puts an end to
    (a["ad"] ||= {})["cure"] = Array(opt["cure"]).map(&:to_s) if opt["cure"]
    a["cooldown"] = opt["cooldown"] if opt["cooldown"]
    a["prep"] = 1.0 if stage == 6 && !a.key?("prep")
    # (1.0.13) a Grandmaster attack waits ninety seconds: it seldom misses
    a["accuracy"] = [a["accuracy"].to_f, GRANDMASTER_ACCURACY].max if stage == 6 && DAMAGE.key?(arche)
    a
  end
  GRANDMASTER_ACCURACY = 0.25
  TOUCH = { "sword" => "slashing", "dagger" => "slashing", "axe" => "slashing", "hammer" => "blunt", "spear" => "piercing", "pistol" => "piercing",
            "rifle" => "piercing", "sniper_rifle" => "piercing", "shotgun" => "piercing", "heavy_gun" => "piercing", "bow" => "piercing",
            "thrown" => "piercing", "energy" => "energy" }.freeze
  FLURRY_PER_HIT = 1.1
  SALE = 1.5 # a sale is worth less than half of what buying costs: its percentage is the larger

  def dmg_list(spec, opt, ref, factor, stat, skill)
    base = ref.is_a?(Array) ? ref : DEFAULT_REF["art"]
    [{ "type" => (opt["dmg"] || spec["dmg"] || "energy").to_s,
       "base" => [(base[0] * factor).round(1), (base[1] * factor).round(1)],
       "stat" => { stat => 0.4, skill.to_s => 0.004 } }]
  end

  def attack(a, style, spec, ref, arche, factor, stage, opt, skill)
    stat = a["requires"].keys.first
    weaponish = %w[weapon shot unarmed].include?(style)
    mult = weaponish ? (ref.is_a?(Array) ? DEFAULT_REF[style] : ref.to_f) * factor : nil
    case arche
    when "flurry"
      hits = (opt["hits"] || 3).to_i
      # (1.0.13) armour is taken from every hit, so a Grandmaster flurry's
      # many small hits lost most of a ninety-second wait to it: +10% for
      # each hit after the first keeps it near a single great blow. (A
      # short-cooldown flurry keeps its own edge: many chances to land.)
      if stage == 6
        factor *= FLURRY_PER_HIT**(hits - 1)
        mult *= FLURRY_PER_HIT**(hits - 1) if mult
      end
      if weaponish
        a["type"] = { "shot" => "shot", "unarmed" => "unarmed" }.fetch(style, "strike")
        a["mult"] = (mult / hits).round(2)
      else
        a["type"] = "blast"
        a["damage"] = dmg_list(spec, opt, ref, factor / hits, stat, skill)
      end
      a["hits"] = hits
    when "area"
      if weaponish && style != "unarmed"
        a["type"] = "area"
        a["mult"] = mult.round(2)
      else
        a["type"] = "area"
        a["mult"] = 0
        a["damage"] = weaponish ? unarmed_damage(mult, stat, skill) : dmg_list(spec, opt, ref, factor, stat, skill)
      end
      a["prep"] = 0.5
    when "reach"
      if style == "shot"
        a["type"] = "shot"
        a["mult"] = mult.round(2)
      else
        a["type"] = "blast"
        a["damage"] = weaponish ? unarmed_damage(mult, stat, skill) : dmg_list(spec, opt, ref, factor, stat, skill)
      end
      a["range"] = stage >= 5 ? 3 : 2
    when "counter"
      if weaponish
        a["type"] = { "shot" => "shot", "unarmed" => "unarmed" }.fetch(style, "strike")
        a["mult"] = mult.round(2)
        a["counter"] = true
        a["accuracy"] = 0.15
      else
        a["type"] = "stance"
        a["effects"] = [{ "modifier" => { "stat" => "reflexes", "op" => "add", "value" => 3 + stage }, "duration" => 10 + (2 * stage) }]
      end
    else # hit heavy dot cc
      if weaponish
        a["type"] = { "shot" => "shot", "unarmed" => "unarmed" }.fetch(style, "strike")
        a["mult"] = mult.round(2)
      else
        a["type"] = arche == "cc" ? "debuff" : "blast"
        a["damage"] = dmg_list(spec, opt, ref, factor, stat, skill)
      end
      a["prep"] = stage == 6 ? 1.2 : 0.6 if arche == "heavy"
      # damage over time: an injury of its type that hurts every two
      # seconds for eight (lib/techniques.rb), its rate by stage
      a["ad"] = { "dot" => { "type" => (opt["dmg"] || spec["dmg"] || "slashing").to_s, "stage" => stage } } if arche == "dot"
      if arche == "cc"
        state = (opt["state"] || "staggered").to_s
        dur = { "stunned" => [1.5 + (0.25 * stage), 3.5].min, "restrained" => 3 + (0.5 * stage) }.fetch(state, 2 + (0.3 * stage))
        a["effects"] = [{ "state" => state, "duration" => dur.round(1), "to" => "target" }]
        a["stagger"] = 0.5 if state == "staggered"
      end
    end
  end

  # An unarmed area or ranged blow: damage of its own, blunt, near what
  # the multiplier would give a bare fist.
  def unarmed_damage(mult, stat, skill)
    [{ "type" => "blunt", "base" => [(mult * 5).round(1), (mult * 10).round(1)], "stat" => { stat => 0.5, skill.to_s => 0.004 } }]
  end

  def mods(opt, dur, to = nil)
    Array(opt["mods"]).each_with_index.map do |(stat, value), i|
      e = { "modifier" => { "stat" => stat.to_s, "op" => "add", "value" => value }, "duration" => dur }
      e["to"] = to if to
      i.zero? ? e : e
    end
  end

  def utility(a, arche, stage, opt, skill, stat)
    to = opt["to"]&.to_s
    case arche
    when "stance"
      a["type"] = "stance"
      a["effects"] = mods(opt, 15 + (3 * stage))
    when "buff", "move"
      a["type"] = "buff"
      a["effects"] = if arche == "move"
                       [{ "modifier" => { "stat" => "speed", "op" => "add", "value" => 2 + stage }, "duration" => 10 + stage },
                        { "modifier" => { "stat" => "reflexes", "op" => "add", "value" => 1 + (stage / 2) }, "duration" => 10 + stage }]
                     else
                       mods(opt, 30 + (5 * stage))
                     end
    when "group_buff"
      a["type"] = "buff"
      a["effects"] = mods(opt, 25 + (5 * stage), "allies")
    when "debuff"
      a["type"] = "debuff"
      a["damage"] = [{ "type" => (opt["dmg"] || a.delete("touch") || "psychic").to_s, "base" => [1, 2], "stat" => { stat => 0.1 } }]
      a["effects"] = mods(opt, 12 + (2 * stage), "target")
    when "heal", "group_heal"
      a["type"] = "heal"
      group = arche == "group_heal"
      e = { "restore" => "health", "amount" => group ? 18 + (7 * stage) : 20 + (8 * stage), "scale" => { skill.to_s => 0.02, stat => 0.2 } }
      e["to"] = "allies" if group || to == "allies"
      a["effects"] = [e]
    when "regen"
      a["type"] = "heal"
      a["effects"] = [{ "restore" => "health", "amount" => 6 + (2 * stage), "scale" => { skill.to_s => 0.01 } }.merge(to ? { "to" => to } : {})]
      a["ad"] = { "regen" => { "amount" => 4 + (2 * stage), "ticks" => 5, "interval" => 3, "to" => to || "self" } }
    when "restore"
      a["type"] = "heal"
      e = { "restore" => (opt["res"] || "stamina").to_s, "amount" => opt["amount"] || (20 + (6 * stage)), "scale" => { skill.to_s => opt["amount"] ? 0.005 : 0.01 } }
      e["to"] = to if to
      a["effects"] = [e]
    when "conceal"
      a["type"] = "buff"
      a["effects"] = [{ "state" => "hidden", "duration" => 20 + (5 * stage) }]
    when "detect"
      a["type"] = "buff"
      a["effects"] = [{ "modifier" => { "stat" => "perception", "op" => "add", "value" => 3 + stage }, "duration" => 30 + (5 * stage) }]
      a["ad"] = { "reveal" => true }
    when "summon"
      a["type"] = "buff"
      a["prep"] = 1.0
      a["ad"] = { "summon" => { "kind" => (opt["summon"] || "turret").to_s, "duration" => 30 + (10 * stage), "stage" => stage } }
    when "transform"
      a["type"] = "buff"
      a["effects"] = mods(opt, 30 + (5 * stage))
      a["ad"] = { "transform" => true }
    when "craft", "extract"
      a["type"] = "buff"
      raise_skill = (opt["skill"] || skill).to_s
      a["effects"] = [{ "modifier" => { "stat" => raise_skill, "op" => "add", "value" => 20 + (15 * stage) }, "duration" => 300 + (60 * stage) },
                      { "modifier" => { "stat" => arche == "craft" ? "intelligence" : "perception", "op" => "add", "value" => 1 + (stage / 2) },
                        "duration" => 300 + (60 * stage) }]
    when "environ"
      a["type"] = "buff"
      a["ad"] = { "protect" => opt["prot"] || { "heat" => 30 }, "duration" => 120 + (30 * stage) }
    when "vehicle"
      a["type"] = "buff"
      raise_skill = (opt["skill"] || skill).to_s
      a["effects"] = [{ "modifier" => { "stat" => raise_skill, "op" => "add", "value" => 15 + (10 * stage) }, "duration" => 120 + (30 * stage) }]
      a["ad"] = { "vehicle_repair" => 8 + (4 * stage) }
    when "companion"
      a["type"] = "buff"
      a["ad"] = { "companion" => { "heal" => 15 + (8 * stage), "bond" => stage >= 4 ? 1 : 0 } }
    when "trade"
      a["type"] = "buff"
      # (1.0.42) for buying, for selling, or both (`side`): those about
      # selling something well only ever made things cheaper to buy
      n = [4 + (2 * stage), 16].min
      side = (opt["side"] || "buy").to_s
      a["ad"] = { "duration" => 300 + (60 * stage) }
      a["ad"]["discount"] = n unless side == "sell"
      a["ad"]["sale"] = (n * SALE).round unless side == "buy"
    else
      raise ArgumentError, "unknown archetype #{arche}"
    end
  end

  # Quest names for the quest route's words (lib/core.rb fills it).
  QUEST_NAMES = {} # rubocop:disable Style/MutableConstant
  EQUIPMENT_WORDS = { "heavy_gun" => "a heavy gun in hand", "energy" => "an energy weapon in hand", "heirloom" => "your heirloom with you" }.freeze

  # How a technique is learned, in the game's words (also the engine's
  # technique hint, so its announcements say it). Several routes: any one.
  def learn_words(a)
    routes = Array(a["learn"]).map(&:to_s)
    routes = [""] if routes.empty?
    routes.map { |r| route_words(a, r) }.uniq.join("; or ")
  end

  def route_words(a, route)
    case route
    when "", "trainer" then a["starter"] ? "known from the start" : "from a trainer"
    when "reputation" then "from a trainer, once Honoured with a civilization that teaches it"
    when "milestone" then a["combined"] ? "by itself, once you reach every stage it asks" : "by itself, on reaching #{a['rank']}"
    when "research" then "by research at a workshop ('research')"
    when "relic" then "from an ancient data core ('decipher')"
    when "codex_elite" then "from a combat codex (elite enemies)"
    when "codex_boss" then "from a master's codex (regional bosses)"
    when "codex_world" then "from a grandmaster's codex (world bosses)"
    when "manual" then "from a skill manual ('learn <manual>'), found on elites and in ruins"
    when "equipment" then "usable with #{equipment_words(a['equipment_route'])}, never learned"
    when "quest" then "by completing #{QUEST_NAMES[a['quest'].to_s] || 'a story quest'}"
    else route.tr("_", " ")
    end
  end

  def equipment_words(cond)
    w = cond.is_a?(Hash) ? Array(cond["wielding"] || cond[:wielding]).map(&:to_s) : []
    w.empty? ? "the right equipment" : w.map { |x| EQUIPMENT_WORDS[x] || "a #{x.tr('_', ' ')} in hand" }.join(" or ")
  end

  # -- combined techniques (data/combined_techniques.yml) -------------------------------------------
  # Two proficiencies at once reward a hybrid with something neither gives
  # alone: the base proficiency's kind and numbers, a little more power for
  # a longer cooldown (a little less damage per second, so specialists
  # aren't outclassed), costs from both, and a second effect from the other.
  HYBRID_POWER = 1.05
  HYBRID_COOLDOWN = 1.15
  COMBINED_ROUTES = %w[trainer reputation milestone research manual codex_elite codex_boss codex_world relic equipment quest].freeze

  # row: [id, name, {pid => stage}, kind, description, options];
  # specs: pid => its techniques.yml spec; raw: pid => its proficiencies.yml entry
  def combined(row, specs, raw)
    id, name, req, arche, desc, opt = row
    opt = (opt || {}).transform_keys(&:to_s)
    req = req.to_h { |k, v| [k.to_s, v.to_i] }
    pid = req.keys.first
    spec = specs.fetch(pid) { raise ArgumentError, "#{id}: no proficiency #{pid}" }
    prof = raw.fetch(pid)
    stage = req.values.max
    t = stage - 1
    skill = (prof["reuse"] || pid).to_s
    ref = reference(spec, Array(prof["abilities"]), prof["category"])
    a = build(pid, skill, spec, ref, id, name, stage, arche, desc, opt)
    a["cooldown"] = [(a["cooldown"] * HYBRID_COOLDOWN).round, stage == 6 ? 90 : 0].max
    a["mult"] = (a["mult"] * HYBRID_POWER).round(2) if a["mult"].to_f.positive?
    Array(a["damage"]).each { |d| d["base"] = d["base"].map { |x| (x * HYBRID_POWER).round(1) } if d["base"].sum.to_f >= 10 }
    # each other proficiency: its statistic, and its resource when different
    req.drop(1).each do |other, st|
      os = specs.fetch(other) { raise ArgumentError, "#{id}: no proficiency #{other}" }
      ostat = (os["stat"] || "strength").to_s
      a["requires"][ostat] = [a["requires"][ostat].to_i, REQUIRE[st - 1]].max
      ores = (os["cost"] || "stamina").to_s
      a["costs"][ores] ||= (a["costs"].values.first.to_f * 0.5).round
    end
    extras!(a, opt, stage)
    learn = Array(opt["learn"]).map(&:to_s)
    bad = learn - COMBINED_ROUTES
    raise ArgumentError, "#{id}: unknown routes #{bad.join(', ')}" unless bad.empty?
    raise ArgumentError, "#{id}: no route" if learn.empty?
    raise ArgumentError, "#{id}: the equipment route needs equipment" if learn.include?("equipment") && !opt["equipment"]
    raise ArgumentError, "#{id}: the quest route needs a quest" if learn.include?("quest") && !opt["quest"]

    a.merge("learn" => learn, "stage" => stage, "archetype" => arche, "combined" => req, "rank" => STAGES[t],
            "equipment_route" => opt["equipment"], "quest" => opt["quest"]&.to_s, "line" => opt["line"]).compact
  end

  def extras!(a, opt, stage)
    dur = 15 + (2 * stage)
    eff = (a["effects"] ||= [])
    ad = (a["ad"] ||= {})
    ad["dot"] = { "type" => opt["dot"].to_s, "stage" => stage } if opt["dot"]
    if opt["state"] && a["type"] != "debuff"
      state = opt["state"].to_s
      sdur = { "stunned" => [1.5 + (0.25 * stage), 3.5].min, "restrained" => 3 + (0.5 * stage) }.fetch(state, 2 + (0.3 * stage))
      eff << { "state" => state, "duration" => sdur.round(1), "to" => "target" }
    end
    { "self" => nil, "allies" => "allies", "target" => "target" }.each do |key, to|
      Array(opt[key]).each do |stat, value|
        e = { "modifier" => { "stat" => stat.to_s, "op" => "add", "value" => value }, "duration" => key == "target" ? 8 + stage : dur }
        e["to"] = to if to
        eff << e
      end
    end
    eff << { "state" => opt["self_state"].to_s, "duration" => 6 + stage } if opt["self_state"]
    eff << { "state" => opt["allies_state"].to_s, "duration" => 6 + stage, "to" => "allies" } if opt["allies_state"]
    eff << { "restore" => "health", "amount" => opt["heal"].to_i, "to" => opt["heal_to"]&.to_s }.compact if opt["heal"]
    eff << { "restore" => opt["restore"][0].to_s, "amount" => opt["restore"][1].to_i } if opt["restore"]
    ad["reveal"] = true if opt["reveal"]
    if opt["protect"] && !ad["protect"]
      ad["protect"] = opt["protect"].transform_keys(&:to_s)
      ad["duration"] ||= 120 + (30 * stage)
    end
    ad["summon"] ||= { "kind" => opt["summon"].to_s, "duration" => 30 + (10 * stage), "stage" => stage } if opt["summon"]
    ad["companion"] = opt["companion"].transform_keys(&:to_s) if opt["companion"]
    if opt["discount"]
      ad["discount"] = opt["discount"].to_i
      ad["duration"] ||= 300 + (60 * stage)
    end
    ad["vehicle_repair"] = opt["vehicle_repair"].to_i if opt["vehicle_repair"]
    ad["regen"] = { "amount" => 4 + (2 * stage), "ticks" => 5, "interval" => 3, "to" => "allies" } if opt["regen"]
    a["accuracy"] = opt["accuracy"].to_f if opt["accuracy"]
    a["range"] = opt["range"].to_i if opt["range"]
    a.delete("effects") if eff.empty?
    a.delete("ad") if ad.empty?
    a
  end

end
