# frozen_string_literal: true

# Creatures, loot, rewards, defeat and protection (data/creatures.yml,
# settings.yml protection: and legacy:).
#
# Creatures are ordinary combat NPCs (docs/COMBAT.md); the generator makes
# their prototypes. Here: their loot tables, Legacy for those who took part
# in a kill (bosses and elites give more, non-combat play earns it too, in
# lib/progression.rb), respawning at one's civilization's home, and the
# protections that keep new and freshly defeated characters out of PvP.

CREATURES = ADLib.load("creatures").freeze

# -- loot ---------------------------------------------------------------------------------------
# (1.0.10: with the encounters' loot, data/encounters.yml)
CREATURES["loot"].merge(ADLib.load("encounters")["loot"]).each do |id, t|
  loot_table :"ad_#{id}" do
    rolls t["rolls"]
    Array(t["guaranteed"]).each { |item, qty| guaranteed item: "ad_catalog:#{item}", qty: qty || 1 }
    # (1.0.12) the equipment sets' additions (data/equipment_sets.yml loot):
    # guaranteed entries with a chance, so no existing drop becomes rarer
    (Array(AD_SETS.dig("loot", id)) + Array(ADLib::PROGRESSION.dig("loot", id))).each do |x| # (1.0.13: codices and data cores too)
      spec = x["set"] ? { set: x["set"] } : { item: "ad_catalog:#{x['item']}" }
      spec[:qty] = x["qty"] if x["qty"]
      spec[:chance] = x["chance"] if x["chance"]
      guaranteed(**spec)
    end
    Array(t["entries"]).each do |item, weight, qty|
      if item == "nothing"
        entry nothing: true, weight: weight
      else
        entry item: "ad_catalog:#{item}", weight: weight, qty: qty || 1
      end
    end
  end
end

# -- defeat and respawn ----------------------------------------------------------------------------
# A defeated character wakes at their civilization's home (barracks, cells,
# hab ring): the engine's own respawn, pointed at entity["home"].
configure_death_policy :player_defeat, respawn: :home

module ADProtection
  module_function

  def now = Time.now.to_f

  def newcomer?(c) = c["ad_newcomer_until"].to_f > now
  def respawning?(c) = c["ad_respawn_until"].to_f > now
  def protected?(c) = newcomer?(c) || respawning?(c)

  # Gives up both protections (attacking another player ends them).
  def drop!(c)
    c["ad_newcomer_until"] = nil if newcomer?(c)
    c["ad_respawn_until"] = nil if respawning?(c)
  end
end

on(:combat_character_defeated) do |e|
  c = e[:entity]
  next unless c.is_a?(YamiMUD::Character)

  mins = ADLib.setting(:protection, :respawn_minutes).to_f
  c["ad_respawn_until"] = Time.now.to_f + mins * 60 if mins.positive?
end

# No PvP against (or by) the protected; outside that the engine's own rules
# decide (pvp rooms, safe rooms, faction wars).
combat_restriction do |attacker, target, info, api|
  ADHooks.remember(api)
  me = info[:controller] || attacker
  next nil unless me.is_a?(YamiMUD::Character) && target.is_a?(YamiMUD::Character) && !me.equal?(target)

  if ADProtection.protected?(target)
    why = ADProtection.newcomer?(target) ? "new to the waste" : "just back from defeat"
    next "#{target.name} is under the capitals' protection (#{why})."
  end
  ADProtection.drop!(me) if ADProtection.protected?(me)
  nil
end

# -- rewards: Legacy for everyone who took part ---------------------------------------------------------
on(:combat_reward_distributed) do |e|
  victim = e[:victim]
  next unless victim.respond_to?(:proto_id) && victim.proto_id.to_s.start_with?("ad_catalog:")

  props = victim.props || {}
  next if props["ad_summon"] # (1.0.13) a summoned ally gives no Legacy
  rank = props["ad_rank"].to_s
  amount = case rank
           when "boss", "world_boss" then ADLib.setting(:legacy, :boss).to_i * (rank == "world_boss" ? 2 : 1)
           when "elite" then ADLib.setting(:legacy, :elite).to_i
           else 0
           end
  ids = Hash(e[:shares]).keys
  next if ids.empty?

  api = ADHooks.api or next
  api.engine.world.players.each do |c|
    next unless ids.include?(c.id)

    ADLegacy.award(c, api, amount, "#{victim.name} defeated") if amount.positive?
    if rank == "world_boss"
      c["ad_world_bosses"] = (Array(c["ad_world_bosses"]) | [victim.proto_id.to_s])
      api.achievements.record!(c, "ad_world_bosses", 1) rescue nil
    end
    if props["ad_faction"] == "dune_reavers"
      ADLib.civ_ids.each { |civ| c.adjust_reputation(civ, rank == "normal" ? 1 : 10) rescue nil }
    end
  end
end
