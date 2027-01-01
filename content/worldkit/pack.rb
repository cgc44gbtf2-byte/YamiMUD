# frozen_string_literal: true

# worldkit: generic, setting-neutral world-building definitions.
#
# Terrains for the procedural generators and builders, a standard calendar,
# a few climates, and example movement rules and exit conditions. Nothing
# here is tied to any particular fictional universe; copy and adapt it for
# your own. Enable it by adding "worldkit" to game.content_packs.

# -- terrains -------------------------------------------------------------
# symbol/colour drive the ASCII map; movement_cost and travel_time drive
# movement; lighting/temperature adjust the inherited environment.
terrain(:plains)   { name "Plains";   symbol "."; color "green";   movement_cost 1 }
terrain(:forest)   { name "Forest";   symbol "f"; color "green";   movement_cost 2; lighting(-25); cover 40; visibility 50 }
terrain(:clearing) { name "Clearing"; symbol "o"; color "bgreen";  movement_cost 1 }
terrain(:stream)   { name "Stream";   symbol "~"; color "bblue";   movement_cost 2 }
terrain(:hills)    { name "Hills";    symbol "n"; color "yellow";  movement_cost 2; visibility 80 }
terrain(:mountain) { name "Mountain"; symbol "^"; color "white";   movement_cost 4; travel_time 1; temperature(-6) }
terrain(:peak)     { name "Peak";     symbol "A"; color "bwhite";  movement_cost 6; travel_time 2; temperature(-12); hazards :exposure }
terrain(:water)    { name "Water";    symbol "~"; color "blue";    movement_cost 3; requires :swim; layer "water_surface" }
terrain(:beach)    { name "Beach";    symbol ":"; color "byellow"; movement_cost 1 }
terrain(:road)     { name "Road";     symbol "="; color "yellow";  movement_cost 1 }
terrain(:street)   { name "Street";   symbol "+"; color "white";   movement_cost 1 }
terrain(:plaza)    { name "Plaza";    symbol "*"; color "bwhite";  movement_cost 1 }
terrain(:building) { name "Building"; symbol "#"; color "dim";     indoors true }
terrain(:corridor) { name "Corridor"; symbol "-"; color "dim";     indoors true }
terrain(:stairs)   { name "Stairs";   symbol "%"; color "bwhite";  indoors true }
terrain(:dungeon)  { name "Dungeon";  symbol "#"; color "red";     indoors true; lighting(-40); layer "subterranean" }
terrain(:cave)     { name "Cave";     symbol "o"; color "magenta"; indoors true; lighting(-50); temperature(-4); layer "subterranean" }
terrain(:swamp)    { name "Swamp";    symbol "&"; color "green";   movement_cost 3; hazards :mire; visibility 40 }
terrain(:desert)   { name "Desert";   symbol "~"; color "byellow"; movement_cost 2; temperature 12; hazards :heat }

# -- time -------------------------------------------------------------------
calendar :standard do
  time_scale 12 # one game day every two real hours
  hours_per_day 24
  days_per_month 30
  months %w[First Second Third Fourth Fifth Sixth Seventh Eighth Ninth Tenth Eleventh Twelfth].map { |m| "#{m} Month" }
  weekdays %w[Oneday Twoday Threeday Fourday Fiveday Sixday Sevenday]
  seasons winter: [12, 1, 2], spring: [3, 4, 5], summer: [6, 7, 8], autumn: [9, 10, 11]
  phases dawn: 5, day: 7, dusk: 18, night: 20
end

# -- climates ------------------------------------------------------------------
# weather: default weights; seasons: per-season weights; temperature:
# per-season offsets; change_every: game hours between weather rolls.
climate :temperate do
  weather clear: 45, cloudy: 25, rain: 18, fog: 7, storm: 5
  seasons winter: { clear: 35, cloudy: 25, snow: 25, fog: 10, storm: 5 }, summer: { clear: 60, cloudy: 20, rain: 12, storm: 8 }
  temperature winter: -8, spring: 0, summer: 8, autumn: 0
  change_every 3
end

climate :arid do
  weather clear: 80, cloudy: 12, storm: 8
  temperature winter: -4, summer: 14
  descriptions storm: "A dust storm blots out the sky."
  messages storm: "A wall of dust sweeps in."
  change_every 6
end

climate :polar do
  weather clear: 30, cloudy: 25, snow: 35, storm: 10
  temperature winter: -30, spring: -15, summer: -2, autumn: -15
  change_every 4
end

# -- movement rules and exit conditions -----------------------------------------
# A terrain "requires :swim": satisfied by this rule (or an actor flag "swim").
movement_rule :swim do
  message "You would need to swim to go there."
  check { |actor, _room, _terrain, _api| actor.flag?("swim") || actor.flag?("flying") || actor.items.any? { |i| i.flag?("boat") } }
end

# Usable in exit conditions as condition:carries_light
exit_condition :carries_light do
  message "It is too dark to find the way without a light."
  check { |actor, _exit, _room, _api| actor.items.any? { |i| i.flag?("light") } }
end

# Room flags builders may use besides the built-in ones.
room_flag :sacred
room_flag :noisy
