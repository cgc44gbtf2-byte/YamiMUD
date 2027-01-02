# frozen_string_literal: true

# Example content pack.
#
# This file is evaluated by the engine's content loader with a
# YamiMUD::Content::PackContext as `self`. It demonstrates the DSL's engine
# extension points only; it intentionally defines no races, classes,
# statistics, combat or progression. See examples/dsl_reference.rb for how a
# game would define those.

# -- in-game help ----------------------------------------------------------------
help_topic :newbie, summary: "Getting started: the first commands to try.",
                    commands: [["look", "see where you are (also 'l'); 'look <thing>' to look closer"], ["exits", "the ways out"],
                               ["n | s | e | w | u | d", "walk (and ne, sw...)"], ["inventory", "what you carry (also 'i'); get, drop, put, give move things"],
                               ["say | chat | tell", "talk here, to everyone, or to one person"], ["who", "who is online"], ["help <command>", "any command explained"]],
                    examples: [["look", "where am I?"], ["get all from chest", "take what's in the chest"], ["say hello", "greet the room"]],
                    text: <<~TEXT
  Welcome! 'help topics' lists the guides.
TEXT
help_topic :movement, summary: "Walking, exits, doors and maps.",
                      commands: [["<direction>", "walk: north (n), south (s), east (e), west (w), up (u), down (d), ne..."], ["go <exit>", "a named exit"],
                                 ["exits", "the ways out"], ["open | close | lock | unlock <door>", "doors"], ["map", "the area around you"], ["search", "find hidden ways"]],
                      examples: [["go archway", "through the archway"], ["open door", "before you walk through"]],
                      text: <<~TEXT
  Long journeys take time, and some terrain is slow or needs something (a
  boat, a light).
TEXT
help_topic :communication, summary: "Talking: say, emote, tell, chat, channels.",
                           commands: [["say <text>", "everyone in the room hears it (or just ')"], ["emote <action>", "an action (or just :)"],
                                      ["tell <who> <text>", "a private message"], ["reply <text>", "answer the last one"],
                                      ["chat <text>", "the global out-of-character channel"], ["channels", "the channels you can use, and turning them on or off"]],
                           examples: [["say hello", "to the room"], ["emote smiles", "shows \"Aria smiles.\""], ["tell Aria on my way", "just to Aria"]]
help_topic :client, summary: "Clients, colour, the browser client, saving and quitting.",
                    commands: [["client", "what your client negotiated"], ["color auto | 16 | 256 | truecolor | off", "colour"],
                               ["password", "change your password"], ["save", "save now (it happens by itself too)"], ["quit", "leave the game"]],
                    examples: [["color 256", "more colours"], ["client", "what your client supports"]],
                    text: <<~TEXT
  Any MUD client works; Mudlet gets maps, gauges and auto-login over GMCP.
  There is also a browser client on the server's web port.
TEXT
help_topic :shops, summary: "Shops, money, reputation and quests.",
                   commands: [["list", "what is for sale here"], ["buy <item> [quantity]", "buy it"], ["sell <item>", "sell it"],
                              ["value <item>", "what you'd get for it"], ["balance", "your money"], ["reputation", "how factions see you"],
                              ["talk <npc>", "talk to someone"], ["quest list", "your quests ('quest info <quest>' for one)"]],
                   examples: [["value sword", "before you sell"], ["buy bread 2", "two loaves"]],
                   text: <<~TEXT
  Factions remember what you do; some shops and people treat you
  accordingly.
TEXT

help_topic :yamimud, summary: "The engine this server runs on.",
                     examples: [["look", "the sanctum"], ["open chest", "a container"], ["get all from chest", "what's inside"], ["ponder", "a command this pack adds"]],
                     text: <<~TEXT
  YamiMUD is a modular MUD engine: the world, its rules and its commands come
  from content packs. The pack "example" is a tiny sanctum that demonstrates
  rooms, doors, containers, NPC behaviours and content-defined commands.
TEXT

# An NPC behaviour reacting to room events. Builders attach it by name:
#   pset sanctum:keeper behavior add greeter
behavior :greeter do
  description "Greets characters who enter the room."
  on(:actor_entered) do |npc, event, api|
    next unless event[:actor].is_a?(YamiMUD::Character)

    # (everyone here hears it: no name where people are known by their looks)
    api.say(npc, "Welcome, #{api.engine.appearance.active? ? 'traveller' : event[:actor].name}.")
  end
  on(:said) do |npc, event, api|
    api.emote(npc, "nods thoughtfully.") if event[:message].to_s.match?(/\bhello\b/i)
  end
end

# A timer-driven behaviour.
behavior :wanderer do
  description "Wanders between rooms of its own area."
  every 45, jitter: 30 do |npc, api|
    api.wander(npc)
  end
end

# A content-defined command.
help_details :command, ponder: "Everyone in the room can see that you are lost in thought. It has no other effect. It is an example of how a content pack adds a command of its own with only a few lines."
command "ponder", category: "example", help: "Show the others that you are thinking." do |ctx|
  ctx.reply("You ponder the nature of things.")
  ctx.room.broadcast("#{ctx.actor.pn} looks lost in thought.", except: ctx.actor)
end

# A global event hook. Hooks can read and write JSON-safe props.
on :character_created do |event|
  event[:character][:example_joined] = Time.now.utc.strftime("%Y-%m-%d")
end

help_details :topic,
             communication: "What you say stays in the room; what you tell somebody reaches only them; a channel reaches everybody who listens to it. Creatures hear you too, and some of them answer.",
             movement: "A room lists its ways out; type the first letter of a direction to go there. Doors have to be opened, some are locked, and a few ways are hidden until you search for them.",
             newbie: "You see a room, the ways out of it and who is there; type a word to do something and read what comes back. Nothing you try with these commands can harm you.",
             shops: "'list' shows the goods and 'value' what the shop would pay you. Prices change with supply, and a shop that knows and likes you is cheaper. Some close at night."
