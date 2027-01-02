# frozen_string_literal: true

# The showcase: an optional pack that joins the demonstration areas of the 24
# engine packs into one world, and gives visitors a lounge, a cafeteria, a
# viewing gallery and guest rooms. No engine pack needs it or knows of it, and
# it works with whichever of them are on: a way is made only where both of its
# ends exist. It goes last in game.content_packs.
#
# Settings: the "showcase" section of config/yamimud.yml. Docs: docs/SHOWCASE.md.

setting = lambda do |config, key, default, range|
  v = config["showcase.#{key}"]
  v.is_a?(Numeric) ? v.clamp(range) : default
end

# (1.1.1's ready-made copy had these rooms in the "sanctum" area; a world saved
# by it keeps them, so the commands know both.)
cafeterias = %w[showcase:cafeteria sanctum:cafeteria].freeze
galleries = %w[showcase:gallery sanctum:gallery].freeze

help_topic :visitors, summary: "The Visitor Lounge, Cafeteria, Viewing Gallery and Guest Rooms, and how to reach everywhere else.",
                      commands: [["menu", "in the Cafeteria: what there is; 'menu <dish>' gets you one, free"],
                                 ["eat | drink <thing>", "a dish or a drink you have; in a fight it is an action like any other"],
                                 ["watch", "in the Viewing Gallery: who you can make out in the arena"],
                                 ["sit | rest | sleep [on <furniture>]", "take a seat, or a bunk; 'stand' gets you up"]],
                      examples: [["menu stew", "a bowl of stew"], ["eat stew", "enjoy it"], ["sleep on bunk", "in the Guest Rooms"]],
                      text: <<~TEXT
  The visitors' rooms are south of the Hall of Arrival. For the rest of the
  world go west from the Hall, to the Crossways: trades are north, arms west
  and the open lands south.

  What the Cafeteria serves is yours alone, only so much of it at a time,
  and doesn't keep for long.
TEXT

behavior :visitor_guide do
  description "Tells visitors where things are."
  on(:actor_entered) do |npc, event, api|
    who = event[:actor]
    next if !who.is_a?(YamiMUD::Character) || who[:met_guide]

    who[:met_guide] = true
    api.say(npc, "Welcome, traveler! Food is east, the arena view is west and beds are south. Type 'help visitors' for the rest.")
  end
end

# -- the cafeteria -------------------------------------------------------------------
# Free, so it is counted: a guest's servings are remembered wherever they are
# (dropped, put away, carried), only so many may exist at once and be had in an
# hour, only their guest can have them, and they spoil.
dishes = %w[stew bread pie salad tea coffee juice].freeze

# The servings of a guest that still exist; what has spoiled is cleared away.
servings = lambda do |who, engine|
  keep = setting.(engine.config, "cafeteria.keeps_minutes", 30, 1..1440) * 60
  now = Time.now.to_i
  left = Array(who[:servings]).select do |id, at|
    item = engine.world.find(id) or next false
    next true if now - at.to_i < keep

    who.send_text("#{item.name} has gone off, and you throw it away.") if item.location.equal?(who)
    engine.world.destroy(item)
    false
  end
  who[:servings] = left unless left == Array(who[:servings])
  left
end

every 60, name: "showcase servings" do |api|
  api.engine.world.players.each { |c| servings.(c, api.engine) if c[:servings] }
end

command "menu", category: "showcase", usage: "menu [dish]", help: "See what the Cafeteria serves, or get some of it. Guests eat free." do |ctx|
  ctx.fail!("Nobody serves food here. The Cafeteria is south, then east, of the Hall of Arrival.") unless cafeterias.include?(ctx.room&.id)
  want = ctx.args.to_s.strip.downcase
  if want.empty?
    ctx.reply("On today's menu, free for guests:")
    dishes.each { |d| ctx.reply("  #{d.ljust(8)} #{ctx.world.prototype("showcase:#{d}").name}") }
    ctx.reply("'menu stew' gets you a bowl; then 'eat stew'.")
    next
  end
  dish = dishes.find { |d| want.split.include?(d) } or ctx.fail!("That isn't on the menu. Type 'menu' to see it.")
  who = ctx.actor
  config = ctx.engine.config
  mine = servings.(who, ctx.engine)
  if mine.size >= setting.(config, "cafeteria.held", 5, 1..50)
    ctx.fail!("You still have #{mine.size} servings about. Finish what you have first.")
  end
  now = Time.now.to_i
  lately = Array(who[:served]).select { |t| now - t.to_i < 3600 }
  if lately.size >= setting.(config, "cafeteria.per_hour", 20, 1..1000)
    ctx.fail!("The cook shakes a ladle at you. \"That's plenty for now. Come back later.\"")
  end

  item = ctx.world.spawn("showcase:#{dish}", into: who)
  item[:served_to] = who.id
  gear = ctx.engine.gear
  gear.change_item(item) { |g| g["own"] = { "mode" => "character", "id" => who.name } } if gear.enabled?
  who[:servings] = mine + [[item.id, now]]
  who[:served] = lately + [now]
  ctx.reply("The cook hands you #{item.name}.")
  ctx.room.broadcast("The cook hands #{who.pn} #{item.name}.", except: who)
end

# -- eating and drinking ---------------------------------------------------------------
# Out of a fight it is done at once. In one it is a combat action: it is
# chosen, prepared, may be broken off, takes its recovery and has a cooldown,
# by the rules of the mode the fight is in. Either way the item goes only once
# what it gives has been given.
provisions = { "eat" => ["food", :health], "drink" => ["drink", :stamina] }.freeze

have_it = lambda do |actor, engine, item_id, verb|
  item = engine.world.find(item_id)
  next nil unless item.is_a?(YamiMUD::Item) && item.location.equal?(actor) && item.flag?(provisions[verb][0])
  next nil if item[:served_to] && item[:served_to] != actor.id
  next nil if YamiMUD::Gear::ItemData.reserved(item)

  item
end

consume = lambda do |actor, engine, item, verb|
  resource = provisions[verb][1]
  name = item.name
  rpg = engine.rpg
  rpg.restore(actor, resource, setting.(engine.config, "provisions.restores", 5, 0..1000)) if rpg&.resource_value(actor, resource)
  engine.gear.enabled? ? engine.gear.take_units(item, 1) : engine.world.destroy(item)
  actor.send_text("You #{verb} #{name}. That's better.")
  actor.room&.broadcast("#{actor.pn} #{verb}s #{name}.", except: actor)
end

if pack?(:combat)
  combat_action :consume_provision, name: "Eat or drink", description: "Eat or drink something you carry ('eat stew').",
                                    category: :utility, kind: :utility, uses: :none, prep: 1.0, exec: 0.3, recovery: 0.8, cooldown: 12,
                                    preparation_rounds: 1, interruptible: true, automation: :never, auto_target: :self,
                                    messages: { preparation: "%{attacker} start%{s} on something to eat or drink.",
                                                execution: "%{attacker} swallow%{s} the last of it.", interruption: "%{attacker} lose%{s} the chance." },
                                    does: ["Restores a little health (food) or stamina (drink) once you have finished."], order: 90
end

# Food and drink offer their verb in the web client's inventory.
on :web_actions do |e|
  verb, = provisions.find { |_, (flag, _)| e[:entity].is_a?(YamiMUD::Item) && e[:entity].flag?(flag) }
  e[:actions] << [verb.capitalize, "#{verb} #{e[:ref]}"] if verb && e[:entity].location.equal?(e[:actor])
end

provisions.each do |verb, (flag, resource)|
  command verb, category: "showcase", usage: "#{verb} <thing>",
                help: "#{verb.capitalize} something you carry. It restores a little #{resource}. In a fight it takes an action." do |ctx|
    ctx.require_args!
    item = ctx.find_target(ctx.args.strip, where: %i[inventory]) or ctx.fail!("You don't have that.")
    ctx.fail!("You can't #{verb} #{item.name}.") unless item.is_a?(YamiMUD::Item) && item.flag?(flag)
    have_it.(ctx.actor, ctx.engine, item.id, verb) or ctx.fail!("#{item.name} isn't yours to #{verb}.")
    combat = ctx.engine.combat
    if combat.enabled? && combat.engaged?(ctx.actor)
      combat.act(ctx.actor, "consume_provision", as: ctx.actor, data: { provision: lambda {
        had = have_it.(ctx.actor, ctx.engine, item.id, verb)
        had ? consume.(ctx.actor, ctx.engine, had, verb) : ctx.actor.send_text("You no longer have it.")
      } })
    else
      consume.(ctx.actor, ctx.engine, item, verb)
    end
  rescue YamiMUD::ValidationError => e
    ctx.fail!(e.message)
  end
end

# (chosen by its name, there is nothing to eat)
on :combat_action_declared do |event|
  a = event[:act]
  event.cancel!("Eat or drink what? Type 'eat <thing>' or 'drink <thing>'.") if a.defn.id == "consume_provision" && !a.data[:provision]
end

on :combat_action_performed do |event|
  a = event[:act]
  a.data[:provision]&.call if a.defn.id == "consume_provision"
end

# -- the viewing gallery -----------------------------------------------------------------
# What a guest would make out standing there, and no more: whoever is hidden,
# invisible or in the dark isn't mentioned, and strangers are described, not named.
command "watch", category: "showcase", help: "From the Viewing Gallery, see who is in the Training Arena." do |ctx|
  unless galleries.include?(ctx.room&.id)
    ctx.fail!("There is nothing to watch from here. The Viewing Gallery is south, then west, of the Hall of Arrival.")
  end
  looks = ctx.engine.appearance
  combat = ctx.engine.combat
  seen = %w[arena:yard arena:ring].filter_map do |id|
    room = ctx.world.room(id) or next
    who = (room.characters + room.npcs).select { |a| looks.perceives?(ctx.actor, a) }.map do |a|
      "#{looks.display_name(a, ctx.actor)}#{' (fighting)' if combat.enabled? && combat.engaged?(a)}"
    end
    "  #{room.name}: #{who.empty? ? 'nobody you can see' : who.join(', ')}"
  end
  ctx.reply(seen.empty? ? "The glass is dark." : "Through the glass you see:")
  seen.each { |l| ctx.reply(l) }
end

# -- the mapping demonstration -------------------------------------------------------------
# Tidegate Harbor, the tunnels under it and an island: three areas that show what
# maps can do (docs/MAPPING.md, docs/SHOWCASE.md). They need no other pack; a
# protected house, a contested island and a fare are added where the packs for
# them are on.
terrain(:harbor_stone) { name "Paved street"; symbol ","; color "white" }
terrain(:harbor_boards) { name "Wooden floor"; symbol "="; color "yellow" }
terrain(:harbor_sand) { name "Sand and mud"; symbol "."; color "byellow"; movement_cost 1.5 }
terrain(:harbor_grass) { name "Grass"; symbol '"'; color "green" }
terrain(:harbor_cave) { name "Tunnel"; symbol "c"; color "magenta"; layer "subterranean"; movement_cost 1.5 }
terrain(:harbor_flooded) { name "Flooded tunnel"; symbol "~"; color "bblue"; layer "underwater"; movement_cost 3; travel_time 2 }
terrain(:harbor_void) { name "Nothing"; symbol "'"; color "bmagenta"; layer "interdimensional" }

map_space :tidelands, name: "The Tidelands", layer: :surface, scale: "20 m", bounds: [-40, -40, -2, 40, 40, 4],
                      floors: { "-1" => "Cellars and shore", "0" => "Street level", "1" => "Upstairs" }
map_space :undertide, name: "The Undertide", layer: :subterranean, scale: "5 m", inside: :tidelands,
                      floors: { "0" => "Tunnels", "-1" => "Flooded stair", "-2" => "Drowned chamber" }
map_space :between_stones, name: "Between the Stones", layer: :interdimensional

map_marker :tidegate_fishwives, name: "The fishwives' stalls", kind: :shop, room: "tidegate:market"
map_marker :tidegate_lighthouse, name: "The Tidegate Lighthouse", kind: :landmark, room: "tidegate:lighthouse", shown: :everyone,
                                 description: "Everyone on this coast knows where the lighthouse is."
map_marker :undertide_entrance, name: "The Undertide", kind: :dungeon, room: "undertide:drain"
map_marker :lantern_ruins, name: "The Standing Stones", kind: :ruins, room: "tidegate_isle:stones"

# What the tide does (an overlay of the pack's own, from a room attribute).
map_overlay :tide, name: "Tide", attribute: :water_depth, description: "what the tide covers",
                   ranges: [{ from: 0.1, label: "wet at high tide", color: :bcyan }, { from: 1, label: "always under water", color: :bblue }]

fare = pack?(:economy) ? { fare: 2, currency: :crowns } : {}
transport_service :lantern_ferry, name: "The Lantern Ferry", kind: :ferry, stops: %w[tidegate:pier tidegate_isle:landing],
                                  every: 40, boarding: 25, duration: 6, capacity: 8, movement: %w[foot walking galloping],
                                  description: "Goes between Tidegate and Lantern Isle all day and all night.", **fare

if pack?(:property)
  property :harbor_masters_cottage, type: :house, name: "The Harbor Master's Cottage", rooms: %w[tidegate:cottage tidegate:loft],
                                    entrances: %w[tidegate:cottage:north], owners: { "org:harbor_office" => 100 }, tax: { rate: 0 }, maintenance: { amount: 0 },
                                    description: "The harbor office owns it. Only its people may go in."
end

if pack?(:territory)
  territory :lantern_isle, type: :region, name: "Lantern Isle", areas: %w[tidegate_isle], controller: "faction:wardens", state: :contested,
                           description: "The Wardens hold the island, and not everyone accepts that."
end

help_topic :tidegate, summary: "Tidegate Harbor: areas made to show maps, routes and automatic travel.", aliases: %w[harbor mapping_tour],
                      commands: [["map", "the map around you"], ["map world", "the areas you know"], ["map transport", "when the ferry leaves"],
                                 ["route the long quay", "the way there"], ["travel the ferry pier", "walk there by yourself"]],
                      examples: [["map mark my room", "mark the place you are in"], ["travel my room safe", "go back by safe ways"]],
                      related: %w[map route travel navigation showcase],
                      text: <<~TEXT
  Tidegate Harbor is west of the Hall of Lands. It has a town with an inn on
  three floors, a bridge you can also walk under, tunnels below the town and an
  island that only the ferry reaches.

  Things to try: open 'map' in the inn and look at another floor with
  'map floor 1'. Search the cellar of the inn. Walk through the three turns in
  the tunnels and compare them with the map. Slide down the chute, which goes in
  one direction only. Take the ferry with 'ferry'. Go through the shimmer on the
  island and see where you are.
TEXT

# -- the ways ------------------------------------------------------------------------------
# From, direction, to, and the direction back. Made when the server starts,
# where both rooms exist, only what is missing, and never over an exit someone
# built.
ways = [
  ["showcase:crossways", "east", "sanctum:hall", "west"],
  ["showcase:trades", "north", "armory:smithy", "south"],
  ["showcase:trades", "northwest", "forgehall:workshop", "southeast"],
  ["showcase:trades", "northeast", "market:square", "southwest"],
  ["showcase:trades", "east", "wardrobe:dressing", "west"],
  ["showcase:trades", "southeast", "estates:lane", "northwest"],
  ["showcase:arms", "north", "skills:gate", "south"],
  ["showcase:arms", "northwest", "arena:yard", "southeast"],
  ["showcase:arms", "west", "laurels:steps", "east"],
  ["showcase:arms", "southwest", "motorpool:yard", "northeast"],
  ["showcase:arms", "south", "companions:stable", "north"],
  ["showcase:lands", "east", "reach:landing", "west"],
  ["showcase:lands", "southeast", "marches:crossroads", "northwest"],
  ["showcase:lands", "south", "front:camp_north", "north"],
  ["showcase:lands", "southwest", "wilds:trailhead", "northeast"],
  ["showcase:lands", "west", "tidegate:road", "east"],
  ["showcase:lands", "northeast", "saltmere:gate", "southwest"],
  ["showcase:lands", "northwest", "skyfield:gate", "southeast"],
  ["showcase:lands", "up", "starport:concourse", "down"],
  ["showcase:lounge", "north", "sanctum:hall", "south"],
  ["showcase:cafeteria", "north", "sanctum:garden", "south"],
  ["sanctum:library", "north", "notes:scriptorium", "south"],
].freeze
hall_note = "A wide passage runs west to the Crossways and the rest of the world; south, firelight and voices spill from the Visitor Lounge."

on :boot do |event|
  engine = event[:engine]
  world = engine.world
  next if world.room("sanctum:crossways") # (a world saved by 1.1.1's ready-made copy: joined already)

  ways.each do |from, there, to, back|
    a = world.room(from)
    b = world.room(to)
    next unless a && b

    world.link(a, there, to) unless a.exits.key?(there)
    world.link(b, back, from) unless b.exits.key?(back)
  end
  lands = world.room("showcase:lands")
  if lands && world.room("tidegate:road") && !lands.description.include?("Tidegate")
    lands.description = "#{lands.description}\nWest, a coast road goes down to Tidegate Harbor, where you can try out maps and travel."
    lands.area&.room_changed(lands)
  end
  signs = { "saltmere:gate" => ["Saltmere", "Northeast, a paved road goes down to the harbor of Saltmere."],
            "skyfield:gate" => ["Skyfield", "Northwest, a windsock marks the airfield of Skyfield."],
            "starport:concourse" => ["Starport", "Up a broad ramp is the Starport."] }.select { |id, _| lands && world.room(id) }
  signs.each_value do |name, text|
    next if lands.description.include?(name)

    lands.description = "#{lands.description}\n#{text}"
    lands.area&.room_changed(lands)
  end
  hall = world.room("sanctum:hall")
  if hall && !hall.description.include?("Crossways")
    hall.description = "#{hall.description}\n#{hall_note}"
    hall.area&.room_changed(hall)
  end
end

# The Wardens' Keep admits visitors here ("showcase.open_keep: false" leaves it
# to the Wardens' own). Whatever the territory's holder or staff decide stands.
on :boot do |event|
  engine = event[:engine]
  next if engine.config["showcase.open_keep"] == false || !engine.territories.enabled?

  keep = engine.territories.holding("wardens_keep") or next
  hall = engine.world.room("showcase:lounge") or next
  next if hall[:keep_opened] || (keep.st["policies"] || {})["entry"]

  (keep.st["policies"] ||= {})["entry"] = { "default" => "allow", "deny" => ["hostile"], "message" => "Wardens bar the door: no enemy of theirs gets in." }
  engine.territories.dirty!(keep)
  hall[:keep_opened] = true
end

# -- a little money --------------------------------------------------------------------------
# For each new character, once, at the first login: some roads charge a toll.
# (Only where the economy pack's crowns exist. Characters made before this pack
# was added get none.)
on(:character_created) { |event| event[:character][:newcomer_purse] = "due" }

on :character_login do |event|
  who = event[:character]
  next unless who[:newcomer_purse] == "due"

  engine = event[:session]&.engine or next
  amount = setting.(engine.config, "purse", 5000, 0..1_000_000).to_i
  eco = engine.economy
  next unless eco && eco.defs.currencies.any? { |c| c.id.to_s == "crowns" }

  # (the ledger remembers the operation: a crash before the save can't pay twice)
  eco.issue(to: who, cur: "crowns", amount: amount, source: "newcomer", op: "newcomer:#{who.id}") if amount.positive?
  who[:newcomer_purse] = "given"
  who.send_text("In your pocket you find a small purse: #{eco.fmt('crowns', amount)}.") if amount.positive?
end

# -- help ---------------------------------------------------------------------------------------
help_details :command,
             menu: "The food is free, but it is only for you: you cannot give it away or sell it, and it spoils after a while. You can only have a few items at a time, so eat what you have before you ask for more.",
             eat: "You need something you can eat, such as the food from the Cafeteria. In a fight, eating takes time and can be interrupted, and you have to wait before you can eat again.",
             drink: "You need something you can drink, such as the drinks from the Cafeteria. In a fight, drinking takes time and can be interrupted, and you have to wait before you can drink again.",
             watch: "You see who is in the Training Yard and who is fighting there. You do not see anyone who is hidden, and strangers are shown by their looks. The Viewing Gallery is south and then west of the Hall of Arrival."
