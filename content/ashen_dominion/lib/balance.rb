# frozen_string_literal: true

# (1.0.12) Balance (data/balance.yml): free auto-attacks, quick fists, and
# specialists who attack more often with their own weapons (1.0.42: every
# weapon proficiency; close combat only, before).
# Numbers only: the engine's formulas are untouched; the one hook below
# scales an auto-attack's timing by a proficiency, as a pack may.

AD_BALANCE = ADLib.load("balance").freeze

AD_BALANCE.fetch("auto_attacks", {}).each do |id, attrs|
  configure_combat_action id.to_sym, **attrs.transform_keys(&:to_sym).transform_values { |v| v.is_a?(Hash) ? v.transform_keys(&:to_sym) : v }
end

AD_BALANCE.fetch("weapon_classes", {}).each do |cls, profiles|
  configure_weapon_class cls.to_sym do
    profiles.each { |name, spec| profile name.to_sym, **spec.transform_keys(&:to_sym) }
  end
end

AD_SPECIALISTS = AD_BALANCE.fetch("specialists", {}).reject { |k, _| k == "master_at" }.freeze
AD_MASTER_AT = AD_BALANCE.dig("specialists", "master_at").to_f.then { |v| v.positive? ? v : 900.0 }

# (1.0.38) How much of what a beginner has at once (`from`, `pierce`) is
# theirs yet: all of it at 100 points (who chooses the proficiency starts
# with 120), part of it for whoever is only picking it up blow by blow.
AD_GRASP = ->(level) { (level / 100.0).clamp(0.0, 1.0) }

# An auto-attack with a specialist's own weapon comes round sooner: the
# bonus grows with the proficiency (0 untrained, `from` newly learned,
# `max` at Master).
AD_SPECIALIST_BONUS = lambda do |act, api|
  next 0.0 unless act.defn["category"].to_s == "basic_attack"

  cls = (act.profile || {})["class"].to_s
  best = 0.0
  AD_SPECIALISTS.each do |skill, spec|
    next unless Array(spec["classes"]).include?(cls)

    level = api.rpg.value(act.actor, skill).to_f rescue 0.0 # rubocop:disable Style/RescueModifier
    from = spec["from"].to_f * AD_GRASP.(level) # (1.0.38)
    best = [best, from + ((spec["max"].to_f - from) * (level.clamp(0.0, AD_MASTER_AT) / AD_MASTER_AT))].max
  end
  best
end

combat_formula(:timing) do |out, act, api|
  bonus = AD_SPECIALIST_BONUS.(act, api)
  next out unless bonus.positive?

  out.merge(exec: out[:exec].to_f / (1.0 + bonus), recovery: out[:recovery].to_f / (1.0 + bonus))
end

# (1.0.38) Striking with a specialist's own weapon that gets through armour:
# [the points of it, what a basic blow is worth], or nil.
AD_PIERCING = AD_SPECIALISTS.select { |_, s| s["pierce"] }.freeze
AD_PIERCES = lambda do |ctx, api|
  cls = ctx.respond_to?(:profile) && ctx.profile ? ctx.profile["class"].to_s : ""
  skill, s = AD_PIERCING.find { |_, x| Array(x["classes"]).include?(cls) }
  next unless skill

  g = AD_GRASP.(api.rpg.value(ctx.combatant, skill).to_f)
  g.positive? ? [s["pierce"].to_f * g, 1.0 - ((1.0 - s["weight"].to_f) * g)] : nil
end

combat_formula(:damage) do |comps, ctx, api|
  pierce, = AD_PIERCES.(ctx, api)
  pierce ? comps.map { |c| c.merge("pen" => c["pen"].to_f + pierce) } : comps
end

combat_formula(:mitigation) do |comps, ctx, api|
  next comps unless ctx.respond_to?(:act) && ctx.act&.defn&.[]("category").to_s == "basic_attack"

  _, weight = AD_PIERCES.(ctx, api)
  weight ? comps.map { |c| c.merge("final" => c["final"].to_f * weight) } : comps
end

# A companion's damage by its role (data/balance.yml `companions`): its
# template names it; an evolved form ("…_evolved") has its step on top.
AD_COMPANION_DAMAGE = AD_BALANCE.fetch("companions", {}).to_h do |id, c|
  [id.to_s, [c["mult"].to_f, c["evolved"].to_f]]
end.freeze

AD_COMPANION_MULT = lambda do |entity|
  next 1.0 unless entity.respond_to?(:companion_data?) && entity.companion_data?

  t = entity.companion_data["t"].to_s.delete_prefix("ad_")
  evolved = t.include?("_evolved") # (1.0.13: or a path form, "…_evolved_<path>")
  mult, step = AD_COMPANION_DAMAGE[t.sub(/_evolved(_[a-z]+)?\z/, "")]
  next 1.0 unless mult

  mult * (evolved ? step : 1.0)
end

# Ranked creatures (data/balance.yml `creature_ranks`): what they deal and take.
AD_RANKS = AD_BALANCE.fetch("creature_ranks", {}).freeze
AD_RANK_OF = lambda do |e|
  e.respond_to?(:props) && e.props ? e.props["ad_rank"].to_s : ""
end

AD_CREATURE_GUNS = AD_BALANCE.fetch("creature_guns", {}).transform_values(&:to_f).freeze # (1.0.38)

combat_formula(:damage) do |comps, ctx, _api|
  who = ctx.combatant # (the one striking: ctx.attacker is its side)
  m = AD_COMPANION_MULT.(who)
  if !AD_RANK_OF.(who).empty? && ctx.respond_to?(:profile) && (gun = ctx.profile) && gun["ammo"] # (the waste's own: they have a rank)
    m *= AD_CREATURE_GUNS[gun["class"].to_s] || 1.0
  end
  m *= AD_RANKS.dig(AD_RANK_OF.(who), "dealt") || 1.0
  m *= AD_RANKS.dig(AD_RANK_OF.(ctx.target), "taken") || 1.0
  # (1.0.13) a companion's technique, by its proficiencies
  if ctx.respond_to?(:act) && (id = ctx.act&.defn&.id) && (t = ADCompTech::TECH[id.to_s]) && (api = ADHooks.api(who))
    m *= ADCompProf.damage_mult(api, who, t)
  end
  # (1.0.31) an exhausted player's technique (below)
  m *= ADExhaustion::CFG["dealt"].to_f if who.is_a?(YamiMUD::Character) && ctx.respond_to?(:act) && (api = ADHooks.api(who)) && ADExhaustion.weakens?(ctx.act, api)
  next comps if m == 1.0

  comps.map { |c| c.merge("raw" => c["raw"].to_f * m) }
end

# (1.0.12) A healer's or medic's technique tends its owner (data/balance.yml
# `companion_heals`): before, it had no effect at all.
AD_COMPANION_HEALS = AD_BALANCE.fetch("companion_heals", {}).freeze

on_combat_event(:action_performed) do |e|
  act = e[:act] or next
  spec = AD_COMPANION_HEALS[act.defn.id.to_s] or next
  comp = e[:actor]
  api = ADHooks.api(comp) or next
  owner = api.engine.companions.owner_of(comp) or next
  next unless owner.room.equal?(comp.room)

  amount = spec["amount"].to_f + (spec["per_output"].to_f * (api.rpg.value(comp, "ability_output") || 0).to_f)
  amount *= 1.2 if comp.respond_to?(:companion_data?) && comp.companion_data? && comp.companion_data["t"].to_s.include?("_evolved")
  amount *= ADCompProf.heal_mult(api, comp, { "kind" => "mend" }) # (1.0.13: its Mending)
  before = api.rpg.resource_value(owner, :health).to_f
  api.rpg.restore(owner, :health, amount.round)
  healed = (api.rpg.resource_value(owner, :health).to_f - before).round
  owner.send_text("#{comp.pn} tends your wounds (+#{healed} health).") if healed.positive? && owner.respond_to?(:send_text)
end

# (1.0.42) A shock baton's charge (data/balance.yml `stunners`).
AD_STUNNERS = AD_BALANCE.fetch("stunners", {}).freeze
AD_STUNNED = ADWeakKeyMap.new # who => the combat clock before which it can't happen again

on_combat_event(:damage_applied) do |e|
  act = e[:act] or next
  next unless act.defn["category"].to_s == "basic_attack" && (act.profile || {})["class"].to_s == "stunner" && e[:amount].to_f.positive?

  tgt = e[:target]
  api = ADHooks.api(act.actor) || ADHooks.api(tgt) or next
  combat = api.engine.combat
  now = combat.clock_now
  next if !combat.alive?(tgt) || AD_STUNNED[tgt].to_f > now || rand >= AD_STUNNERS["chance"].to_f

  AD_STUNNED[tgt] = now + AD_STUNNERS["rest"].to_f
  next unless combat.set_state(tgt, "stunned", source: "ad_stunner", duration: AD_STUNNERS["seconds"].to_f)

  by = act.actor
  by.send_text("{bcyan}The charge locks #{tgt.pn}'s muscles.{x}") if by.is_a?(YamiMUD::Character)
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] stunner: #{err.message}")
end

# (1.0.31) Exhaustion (data/balance.yml `exhaustion`). Before, running out
# of stamina stopped you walking and nothing else: a technique that cost
# only energy was as good as ever.
combat_state :exhausted, name: "exhausted", priority: 1,
                         presentation: { kind: "debuff" },
                         message: "You are exhausted: your techniques hit softer and miss more until you catch your breath.",
                         ends: "You catch your breath."

visible_condition :worn_out, source: :state, ids: %w[exhausted], text: "{He} look{s} exhausted.", group: :fatigue, priority: 20

module ADExhaustion
  CFG = AD_BALANCE.fetch("exhaustion", {}).freeze
  SINCE = ADWeakKeyMap.new # character => the combat clock when it began

  module_function

  def on?(c, api) = api.combat.states(c).key?("exhausted")

  # Begins or ends it, as the character's stamina is now.
  def check!(c, api)
    return if CFG.empty? || !c.is_a?(YamiMUD::Character) || !api.combat.enabled?

    max = api.rpg.resource_max(c, :stamina).to_f
    return unless max.positive?

    left = api.rpg.resource_value(c, :stamina).to_f / max * 100
    if on?(c, api)
      api.combat.clear_state(c, "exhausted") if left + 1e-6 >= CFG["until"].to_f
    elsif left <= CFG["from"].to_f && c.world
      SINCE[c] = api.combat.clock_now
      api.combat.set_state(c, "exhausted", source: "stamina")
    end
  end

  # Whether exhaustion weakens this action: a technique, begun since.
  def weakens?(act, api)
    who = act&.actor
    return false unless who.is_a?(YamiMUD::Character) && on?(who, api) && api.rpg.technique_actions.key?(act.defn.id)

    begun = act.prep_end.to_f - act.data&.dig(:timing, :prep).to_f
    (since = SINCE[who]).nil? || begun > since
  end
end

on(:resource_changed) do |e|
  ADExhaustion.check!(e[:entity], ADHooks.api(e[:entity])) if e[:resource].to_s == "stamina" && e[:entity].is_a?(YamiMUD::Character) && ADHooks.api(e[:entity])
end
# (recovery by itself changes nothing until it is looked at: its thresholds are what report it)
on_resource_threshold do |e|
  ADExhaustion.check!(e[:entity], ADHooks.api(e[:entity])) if e[:resource].to_s == "stamina" && e[:entity].is_a?(YamiMUD::Character) && ADHooks.api(e[:entity])
end
on(:character_login, priority: -50) { |e| (a = ADHooks.api(e[:character])) && ADExhaustion.check!(e[:character], a) }

combat_formula(:accuracy) do |chance, ctx, api|
  ctx.respond_to?(:act) && ADExhaustion.weakens?(ctx.act, api) ? chance * ADExhaustion::CFG["hit"].to_f : chance
end
