# frozen_string_literal: true

# (1.0.10) The quest campaign (data/campaigns.yml). The quests themselves
# are world records (the generator writes them, with their givers); this
# sets the character flags their flag objectives and hidden quests'
# requirements read, when things happen in play:
#
#   ad_crafted_<item>      an item made at a station
#   ad_built_<blueprint>   a structure of yours completed
#   ad_companion_<id>      a companion gained (bought, tamed, hatched, built, earned)
#   ad_companion_evolved   a companion of yours evolved
#   ad_vehicle_<id>        a vehicle bought (and ad_vehicle_mech for a mech)
#   ad_heirloom_advanced   your heirloom reached a new tier
#   ad_captured_<objective>  your side took a war objective while you were there
#   ad_found_<room>        you found one of the hidden places listed
#
# Flags are kept forever (they record that something happened); the
# quests that ask for them are not repeatable.

CAMPAIGN = ADLib.load("campaigns").freeze

module ADCampaign
  module_function

  DISCOVERED = Array(CAMPAIGN.dig("flags", "discovered")).to_h { |r| [r, "ad_found_#{r.split(':', 2).last}"] }.freeze

  def flag!(c, flag)
    return unless c.is_a?(YamiMUD::Character) && flag
    return if c.flag?(flag)

    c.set_flag(flag)
    c.mark_dirty! if c.respond_to?(:mark_dirty!)
  end

  def short(proto) = proto.to_s.split(":", 2).last
end

on(:item_crafted) do |e|
  c = e[:actor]
  Array(e[:items]).each { |i| ADCampaign.flag!(c, "ad_crafted_#{ADCampaign.short(i.proto_id)}") if i.respond_to?(:proto_id) && i.proto_id.to_s.start_with?("ad_catalog:") }
end

on(:construction_completed) do |e|
  api = ADHooks.api or next
  owner = e[:owner].to_s
  next unless owner.start_with?("c:")

  c = api.engine.world.players.find { |p| "c:#{p.id}" == owner } or next
  ADCampaign.flag!(c, "ad_built_#{e[:blueprint]}")
end

on(:companion_acquired) do |e|
  ADCampaign.flag!(e[:owner], "ad_companion_#{e[:template].to_s.delete_prefix('ad_')}")
end

on(:companion_evolved) do |e|
  ADCampaign.flag!(e[:owner], "ad_companion_evolved") unless e[:reverted]
end

on(:vehicle_bought) do |e|
  v = e[:vehicle]
  next unless v.respond_to?(:proto_id)

  id = ADCampaign.short(v.proto_id)
  ADCampaign.flag!(e[:actor], "ad_vehicle_#{id}")
  ADCampaign.flag!(e[:actor], "ad_vehicle_mech") if id.end_with?("_mech")
end

on(:advancement_tier_reached) do |e|
  item = e[:item]
  next unless item.respond_to?(:proto_id) && item.props&.dig("ad_heirloom")

  ADCampaign.flag!(e[:actor], "ad_heirloom_advanced")
end

on(:war_objective_captured) do |e|
  api = ADHooks.api or next
  wf = api.engine.warfare
  room = (d = wf.defs.objective(e[:objective])) && api.engine.world.room(d["room"])
  next unless room

  room.characters.each do |c|
    next unless wf.factions_of(c).include?(e[:faction])

    ADCampaign.flag!(c, "ad_captured_#{e[:objective]}")
  end
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] campaign capture flag: #{err.message}")
end

on(:actor_entered) do |e|
  flag = ADCampaign::DISCOVERED[e[:room]&.id]
  next unless flag && e[:actor].is_a?(YamiMUD::Character) && !e[:actor].flag?(flag)

  ADCampaign.flag!(e[:actor], flag)
  e[:actor].send_text("{byellow}You have found somewhere few have seen. Someone in the capitals would want to hear of it.{x}")
end
