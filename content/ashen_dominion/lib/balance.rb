# frozen_string_literal: true

# (1.0.12) Balance (data/balance.yml): free auto-attacks, quick fists, and
# close-combat specialists who attack more often with their own weapons.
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

# An auto-attack with a specialist's own weapon comes round sooner: the
# bonus grows with the proficiency (0 untrained, `max` at Master).
AD_SPECIALIST_BONUS = lambda do |act, api|
  next 0.0 unless act.defn["category"].to_s == "basic_attack"

  cls = (act.profile || {})["class"].to_s
  best = 0.0
  AD_SPECIALISTS.each do |skill, spec|
    next unless Array(spec["classes"]).include?(cls)

    level = api.rpg.value(act.actor, skill).to_f rescue 0.0 # rubocop:disable Style/RescueModifier
    best = [best, spec["max"].to_f * (level.clamp(0.0, AD_MASTER_AT) / AD_MASTER_AT)].max
  end
  best
end

combat_formula(:timing) do |out, act, api|
  bonus = AD_SPECIALIST_BONUS.(act, api)
  next out unless bonus.positive?

  out.merge(exec: out[:exec].to_f / (1.0 + bonus), recovery: out[:recovery].to_f / (1.0 + bonus))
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

combat_formula(:damage) do |comps, ctx, _api|
  who = ctx.combatant # (the one striking: ctx.attacker is its side)
  m = AD_COMPANION_MULT.(who)
  m *= AD_RANKS.dig(AD_RANK_OF.(who), "dealt") || 1.0
  m *= AD_RANKS.dig(AD_RANK_OF.(ctx.target), "taken") || 1.0
  # (1.0.13) a companion's technique, by its proficiencies
  if ctx.respond_to?(:act) && (id = ctx.act&.defn&.id) && (t = ADCompTech::TECH[id.to_s]) && (api = ADHooks.api(who))
    m *= ADCompProf.damage_mult(api, who, t)
  end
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
