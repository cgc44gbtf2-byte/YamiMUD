# frozen_string_literal: true

# Achievements, titles, records and leaderboards (data/achievements.yml;
# docs/ACHIEVEMENTS.md), and the Legacy that deeds of every kind earn
# (combat in lib/pve.rb; quests, crafting, trade and achievements here).
# Non-combat play is rewarded as much as fighting.

ACH = ADLib.load("achievements").freeze

record_category :ad_waste, name: "The Ashen Dominion", order: 50
{
  ad_kills: [:kills, "Creatures of the waste defeated"], ad_bosses: [:boss_kills, "Great foes defeated"],
  ad_rooms: [:rooms_discovered, "Places found"], ad_crafted: [:items_crafted, "Items made"],
  ad_gathered: [:resources_gathered, "Resources extracted"], ad_earned: [:wealth_earned, "Drams earned"],
  ad_businesses: [:businesses_founded, "Businesses founded"], ad_companions: [:companions_acquired, "Companions gained"],
  ad_structures: [:structures_built, "Structures raised"], ad_settlements: [:territories_founded, "Settlements founded"],
  ad_objectives: [:objectives_captured, "War objectives taken"]
}.each_with_index do |(id, (source, name)), i|
  record_stat id, name: name, category: :ad_waste, source: source, regional: %i[ad_rooms ad_kills].include?(id), order: 100 + i
end
record_stat :ad_companion_level, name: "Highest companion level", category: :ad_waste, source: :companion_level, aggregate: :max, order: 120
record_stat :ad_world_bosses, name: "World bosses defeated", category: :ad_waste, order: 121
# (1.0.9) the expanded world's records: lib/frontier.rb records them
record_stat :ad_quests, name: "Quests completed", category: :ad_waste, source: :quests_completed, order: 122
record_stat :ad_starfall, name: "Starfall Dreadnought defeated", category: :ad_waste, order: 123
record_stat :ad_bounties, name: "Bounties collected", category: :ad_waste, order: 124
record_stat :ad_contracts, name: "Contracts filled", category: :ad_waste, order: 125
record_stat :ad_voidstone, name: "Voidstone extracted", category: :ad_waste, order: 126
record_stat :ad_prism, name: "Prism Lock opened", category: :ad_waste, order: 127

%w[exploration combat crafting extraction economy companions territory].each_with_index do |c, i|
  achievement_category :"ad_#{c}", name: c.capitalize, order: 50 + i
end

ACH["titles"].each do |id, t|
  spec = t.transform_keys(&:to_sym)
  %i[position kind rarity].each { |k| spec[k] = spec[k].to_sym if spec[k] }
  title :"ad_#{id}", **spec
end

def ad_criteria(list)
  Array(list).map do |c|
    c = c.transform_keys(&:to_sym)
    c[:record] = c[:record].to_sym if c[:record]
    c
  end
end

ACH["achievements"].each_with_index do |(id, a), i|
  spec = { name: a["name"], category: :"ad_#{a['category']}", points: a["points"], description: a["description"],
           order: 100 + i, criteria: ad_criteria(a["criteria"]) }
  spec[:any] = false if a["all"]
  %w[hidden unique first].each { |k| spec[k.to_sym] = true if a[k] }
  spec[:announce] = a["announce"].to_sym if a["announce"]
  if (r = a["rewards"])
    # (1.0.12: flags too, such as the one a look's unlock waits for)
    rew = {}
    rew[:titles] = r["titles"].map { |t| "ad_#{t}" } if r["titles"]
    rew[:flags] = r["flags"].map(&:to_s) if r["flags"]
    spec[:rewards] = rew unless rew.empty?
  end
  achievement :"ad_#{id}", **spec
end

ACH["leaderboards"].each_with_index do |(id, b), i|
  source = b["points"] ? { achievements: :points } : { record: b["record"].to_sym }
  spec = { name: b["name"], category: :"ad_#{b['category']}", order: 100 + i, source: source }
  spec[:period] = b["period"].to_sym if b["period"]
  leaderboard id.to_sym, **spec
end

# -- Legacy for deeds ------------------------------------------------------------------------------------
module ADDeeds
  module_function

  # Counts something per character and awards Legacy each time a step is passed.
  def milestone(c, key, amount, step, legacy, what)
    before = c[key].to_i
    after = before + amount.to_i
    c[key] = after
    return unless after / step > before / step

    api = ADHooks.api(c) or return
    ADLegacy.award(c, api, legacy, what)
  end
end

on(:quest_completed) do |e|
  c = e[:actor] || e[:character]
  next unless c.is_a?(YamiMUD::Character)

  api = ADHooks.api(c) or next
  ADLegacy.award(c, api, ADLib.setting(:legacy, :quest).to_i, "a task done")
end

on(:achievement_earned) do |e|
  c = e[:character]
  next unless c.is_a?(YamiMUD::Character) && e[:points].to_i.positive?

  api = ADHooks.api(c) or next
  ADLegacy.award(c, api, e[:points].to_i * ADLib.setting(:legacy, :achievement_point).to_i, "an achievement")
end

on(:item_crafted) do |e|
  c = e[:actor] || e[:character]
  next unless c.is_a?(YamiMUD::Character)

  ADDeeds.milestone(c, "ad_crafted", 1, 25, ADLib.setting(:legacy, :craft_milestone).to_i, "your craft")
end

on(:economy_money_moved) do |e|
  c = e[:to]
  next unless c.is_a?(YamiMUD::Character) && e[:currency].to_s == ADLib.currency && %w[sale payment].include?(e[:type].to_s)

  ADDeeds.milestone(c, "ad_earned", e[:amount].to_i, 2500, ADLib.setting(:legacy, :sale_milestone).to_i, "your trade")
end
