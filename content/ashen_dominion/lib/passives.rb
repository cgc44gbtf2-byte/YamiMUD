# frozen_string_literal: true

# Passives (data/passives.yml): one rolled for each new character from the
# pool their starting proficiencies open, by rarity (settings: 70 / 25 / 5).
#
# A passive's statistic and resource modifiers are permanent modifiers of
# category "passive" (source "ad_passive"), so the statistics library
# stacks and shows them like any other. Survival protection, experience
# boosts and flags are read from the character's passive when needed.
# Legendary passives each have a mechanic of their own, below.

module ADPassives
  RARITIES = %w[legendary rare common].freeze
  BY_ID = ADLib::PASSIVES.flat_map { |rarity, list| Array(list).map { |p| [p["id"], p.merge("rarity" => rarity)] } }.to_h.freeze
  SOURCE = "ad_passive"

  module_function

  def get(id) = BY_ID[id.to_s]
  def of(entity) = get(ADLib.state(entity)["passive"])

  def unique?(entity, mechanic)
    p = of(entity)
    p && p["unique"].to_s == mechanic.to_s
  end

  def survival(entity) = Hash(of(entity)&.dig("survival"))

  # The passives a character with these proficiencies may roll, by rarity.
  def pool(proficiencies)
    profs = Array(proficiencies).map(&:to_s)
    RARITIES.to_h do |r|
      [r, Array(ADLib::PASSIVES[r]).select { |p| p["any"] || (Array(p["proficiencies"]).map(&:to_s) & profs).any? }]
    end
  end

  # Rolls a rarity by the configured weights, then a passive of that rarity
  # from the pool (falling to the next rarity down when it has none).
  def roll(proficiencies, rng = Random)
    weights = ADLib.setting(:passives, :rarity_weights) || {}
    total = weights.values.sum(&:to_f)
    pick = rng.rand * total
    rarity = %w[common rare legendary].find { |r| (pick -= weights[r].to_f) < 0 } || "common"
    p = pool(proficiencies)
    order = RARITIES.drop(RARITIES.index(rarity))
    order.each do |r|
      list = p[r]
      return list[rng.rand(list.size)] unless list.empty?
    end
    nil
  end

  # Applies a passive's modifiers and flags (idempotent: replaces whatever
  # this source had).
  def apply(entity, api, passive)
    return unless passive

    api.rpg.remove_modifiers(entity, source: SOURCE)
    Array(passive["mods"]).each_with_index do |m, i|
      spec = { op: m["op"] || "add", value: m["value"].to_f, source: SOURCE, category: "passive", id: "ad_passive.#{passive['id']}.#{i}" }
      spec = m["resource"] ? spec.merge(resource: m["resource"], target: m["target"] || "max") : spec.merge(stat: m["stat"])
      api.rpg.apply_modifier(entity, **spec)
    end
    Array(passive["flags"]).each { |f| entity.set_flag(f) }
  end

  def xp_bonus(entity, skill)
    p = of(entity) or return 0.0
    Hash(p["xp"])[skill.to_s].to_f
  end
end

# More experience in the skills a passive favours.
skill_progression_rule do |entity, skill, amount, _source, api|
  ADHooks.remember(api)
  next amount unless entity.is_a?(YamiMUD::Character) && amount.to_f.positive?

  bonus = ADPassives.xp_bonus(entity, skill)
  bonus.zero? ? amount : amount * (1 + bonus / 100.0)
end

# -- legendary mechanics ------------------------------------------------------------------------

# Second Dawn: once an hour, a blow that leaves you under 15% health
# restores 40% at once.
on(:combat_damage_applied) do |e|
  t = e[:target]
  next unless t.is_a?(YamiMUD::Character) && ADPassives.unique?(t, "second_dawn")

  api = ADHooks.api(t) or next
  hp = api.rpg.resource_value(t, :health).to_f
  max = api.rpg.resource_max(t, :health).to_f
  next unless max.positive? && hp.positive? && hp / max < 0.15 && t["ad_second_dawn_at"].to_f < Time.now.to_f - 3600

  t["ad_second_dawn_at"] = Time.now.to_f
  api.rpg.restore(t, :health, max * 0.4)
  t.send_text("{bgreen}Light breaks behind your eyes. A second dawn: your strength floods back.{x}")
  t.room&.broadcast("Light flares around #{t.name}; their wounds close.", except: t)
end

# Mirage Step: one hit in ten leaves only an afterimage (hidden, briefly).
on(:combat_damage_applied) do |e|
  t = e[:target]
  next unless t.is_a?(YamiMUD::Character) && ADPassives.unique?(t, "mirage_step") && rand < 0.1

  api = ADHooks.api(t) or next
  begin
    api.combat.set_state(t, "hidden", source: "ad_mirage_step", duration: 4)
    t.send_text("{bgreen}The blow passes through a shimmering afterimage. You are elsewhere.{x}")
  rescue StandardError
    nil
  end
end

# Machine Whisperer: rogue machines (prototypes with props.ad_machine)
# never attack first. Strike one and it may answer.
on(:combat_damage_applied) do |e|
  a = e[:outcome]&.attacker
  t = e[:target]
  next unless a.is_a?(YamiMUD::Character) && t && !t.is_a?(YamiMUD::Character) && t.props&.dig("ad_machine")

  t["ad_provoked"] = (Array(t["ad_provoked"]) | [a.name]).last(20)
end

combat_restriction do |attacker, target, _info, api|
  ADHooks.remember(api)
  next nil unless target.is_a?(YamiMUD::Character) && !attacker.is_a?(YamiMUD::Character)
  next nil unless attacker.props&.dig("ad_machine") && ADPassives.unique?(target, "machine_whisperer")
  next nil if Array(attacker["ad_provoked"]).include?(target.name)

  "#{attacker.name} does not see #{target.name} as a threat."
end

# Echo of the Ancients: each ancient fragment recovered brings a second,
# and Legacy for the heirloom.
on(:resource_extracted) do |e|
  c = e[:character]
  next unless c.is_a?(YamiMUD::Character) && e[:resource].to_s == "ancient_fragments" && ADPassives.unique?(c, "echo_of_the_ancients")

  api = ADHooks.api(c) or next
  ADLib.give(api, "ad_catalog:ancient_fragment*#{[e[:amount].to_i, 1].max}", c)
  ADLegacy.award(c, api, ADLib.setting(:legacy, :extraction_milestone).to_i / 2, "echo of the ancients")
  c.send_text("{bgreen}The old world whispers: you find more than you dug for.{x}")
end
