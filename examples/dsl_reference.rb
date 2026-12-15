# frozen_string_literal: true

# YamiMUD content DSL reference.
#
# THIS FILE IS NOT LOADED BY THE ENGINE. It shows how a game built on YamiMUD
# would declare races, classes, traits, skills, abilities, transformations,
# NPC behaviour and quests in a content pack (content/<pack>/pack.rb).
#
# The engine stores these definitions and their hooks but gives them no
# meaning. Your pack decides what "a race" does: typically by writing JSON-safe
# values into character props from hooks, and by adding commands that read them.

# ---------------------------------------------------------------- definitions
# Any `word value` line sets an attribute; any `word { ... }` sets a hook.

trait :night_vision do
  name "Night Vision"
  description "Sees clearly in darkness."
end

race :elf do
  name "Elf"
  description "Long-lived and keen-eyed."
  traits :night_vision
  modifiers agility: 2, endurance: -1 # meaning is up to your game
  on_apply { |character| character[:race] = "elf" }
end

character_class :ranger do
  name "Ranger"
  starting_skills :tracking
  on_apply { |character| character[:class] = "ranger" }
end

skill :tracking do
  name "Tracking"
  max_rank 100
  on_use { |character, target, api| api.tell(character, "You study the ground.") }
end

ability :dash do
  name "Dash"
  cooldown 30
  on_activate { |character, api| character[:dashing] = true }
end

transformation :wolf_form do
  name "Wolf Form"
  on_enter { |character, api| api.emote(character, "shifts into a great grey wolf!") }
  on_exit  { |character, api| api.emote(character, "returns to their usual shape.") }
end

quest :lost_lantern do
  name "The Lost Lantern"
  stages :find, :return
  on_start { |character, api| character["quests.lost_lantern"] = "find" }
end

# Custom kinds: invent your own vocabulary.
define_kind :spell
spell :spark do
  cost 3
  on_cast { |caster, target, api| api.tell(caster, "Sparks fly.") }
end

# ------------------------------------------------------- character creation
# Extra steps after the engine's name prompt. `handle` returns true to
# advance, or a String error message to ask again.

chargen_step :choose_race, order: 10 do
  prompt { |_session, _char| "Choose a race (elf): " }
  handle do |_session, char, input|
    next "Unknown race." unless input.strip.casecmp?("elf")

    char[:race] = "elf"
    true
  end
end

# ---------------------------------------------------------------- behaviours
# Attached to NPC prototypes by builders, by name: pset <proto> behavior add shopkeeper

behavior :shopkeeper do
  on(:actor_entered) { |npc, event, api| api.say(npc, "Looking to buy?") if event[:actor].is_a?(YamiMUD::Character) }
  on(:said) { |npc, event, api| api.say(npc, "Prices are firm.") if event[:message] =~ /cheaper/i }
  every 120, jitter: 60 do |npc, api|
    api.emote(npc, "polishes the counter.")
  end
end

# ------------------------------------------------------------ engine hooks
# Event names published by the engine include:
#   :boot :shutdown :saving_all :account_login :character_created :character_login
#   :character_logout :character_linkdead :character_reconnect
#   :command (cancellable) :before_move (cancellable) :actor_entered :actor_left
#   :said :emoted :told :channel_message (cancellable)
#   :before_get :before_drop :before_put :before_give (cancellable) :given
#   :entity_spawned :entity_destroyed :area_reset :gmcp (client GMCP message)
#   World building (0.7): :after_move :search (cancellable) :game_hour :time_phase
#   :season_changed :weather_changed :condition_changed :world_event
#   :exit_expired :exit_destroyed
#   Shops, factions, quests (0.8): :before_buy :before_sell (cancellable; may
#   change :price) :bought :sold :reputation_changed :talked :quest_accepted
#   :quest_progress :before_quest_complete (cancellable) :quest_completed
#   :quest_abandoned
#   Autonomy and interaction (0.9): :dialogue_started :dialogue_node
#   :before_operate (cancellable) :operated :mechanism_changed :mechanism_broken
#   :mechanism_repaired :mechanism_event :furniture_used :before_harvest
#   (cancellable; may change :amount) :harvested :resource_depleted
#   :resource_regenerated :shop_restocked :condition_ended :danger
#   (content packs publish it: room, level, seconds)
#   Doors (1.0.0): :before_door (cancellable; actor, room, exit, action open/
#   close/lock/unlock, has_key may be set true to grant the key's use)
#   Property (1.0.0, docs/PROPERTY.md#events): :before_property_purchase
#   :before_property_furnish :before_property_remodel (cancellable)
#   :property_purchased :property_sold :property_transferred :property_leased
#   :property_lease_expired :property_entered :property_access_denied
#   :property_furnished :property_remodeled :property_expanded
#   :property_upgraded :property_tax_paid :property_maintenance_failed ...

on :before_move do |event|
  event.cancel!("Your wolf form cannot open doors.") if event[:actor][:form] == "wolf" && event[:exit].door?
end

on :character_created do |event|
  event[:character][:created_with_pack] = "my_universe"
end

# ---------------------------------------------------------------- commands

command "score", category: "information", help: "Show your character sheet." do |ctx|
  ctx.reply("Race: #{ctx.actor[:race] || 'unknown'}")
end

# Zero-argument blocks run with the command context as self:
command "race" do
  reply("You are #{actor[:race] || 'of unknown origin'}.")
end

channel :newbie, description: "Help for new players."
help_topic :rules, "Be kind. Have fun."

# Help, colours and wording (1.0.0, docs/HELP.md, docs/PRESENTATION.md).
help_category :lore, title: "Lore", order: 95, description: "The world's history."
help_topic :founding, "The city was founded where two rivers meet.", title: "The founding", category: :lore,
  summary: "How the city began.", aliases: ["history"], examples: ["look"], related: %w[look map], keywords: %w[river city]
presentation_theme :ember, base: :default, description: "Warm tones",
  roles: { "heading" => "{#ffb060}{bold}", "border" => "{#7a3b10}" }
message_template "combat.critical", "{@critical}A telling blow!{x}"

every 600, name: "weather" do |api|
  api.announce("A cold wind blows across the land.")
end

# ---------------------------------------------------------- client protocols
# MSDP variables clients can REPORT or SEND (the engine already provides
# SERVER_ID, ROOM, ROOM_VNUM, ROOM_NAME, AREA_NAME, ROOM_EXITS, CHARACTER_NAME...).
msdp_variable "HEALTH" do |session|
  session.character&.[](:hp).to_s
end

# GMCP out-of-band data, e.g. for a Mudlet health bar.
command "rest" do |ctx|
  ctx.actor[:hp] = 10
  ctx.api.gmcp(ctx.actor, "Char.Vitals", { "hp" => 10, "maxhp" => 10 })
  ctx.api.msdp_update(ctx.actor)
  ctx.api.media_play(ctx.actor, name: "rest.mp3", type: "sound", volume: 50)
  ctx.reply("You rest.")
end

# React to GMCP sent by clients.
on :gmcp do |event|
  next unless event[:package] == "Char.Skills.Get" && event[:character]

  event[:session].gmcp("Char.Skills.Groups", [])
end

# Split large packs across files inside the pack directory:
#   include_file "races.rb"

# A content-pack rule on top of the engine's shops (0.8): members of a rival
# faction pay double. Cancelling instead would refuse the sale.
on :before_buy do |event|
  next unless event[:shop]["faction"] == "guild" && event[:actor].standing("millers").positive?

  event[:price] = event[:price] * 2
end
