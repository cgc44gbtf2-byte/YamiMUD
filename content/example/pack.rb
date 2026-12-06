# frozen_string_literal: true

# Example content pack.
#
# This file is evaluated by the engine's content loader with a
# YamiMUD::Content::PackContext as `self`. It demonstrates the DSL's engine
# extension points only; it intentionally defines no races, classes,
# statistics, combat or progression. See examples/dsl_reference.rb for how a
# game would define those.

# -- in-game help ----------------------------------------------------------------
help_topic :newbie, summary: "Getting started: the first commands to try", text: <<~TEXT
  Welcome! A few things to try first:
    look (l)           see where you are; 'look <thing>' to look closer
    exits              the ways out; walk with n, s, e, w, u, d (and ne, sw...)
    inventory (i)      what you carry; get, drop, put, give move things
    say, chat, tell    talk here, to everyone, or to one person
    who, help          who is online; every command you can use
  'help <command>' explains any command; 'help topics' lists the guides.
TEXT
help_topic :movement, summary: "Walking, exits, doors and maps", text: <<~TEXT
  Walk by typing a direction: north (n), south (s), east (e), west (w), up (u),
  down (d), northeast (ne) and so on, or 'go <exit>' for named exits.
  'exits' lists the ways out. Doors: open, close, lock, unlock. 'map' shows
  the area around you; 'search' may reveal hidden ways. Long journeys take
  time, and some terrain is slow or needs something (a boat, a light).
TEXT
help_topic :communication, summary: "Talking: say, emote, tell, chat, channels", text: <<~TEXT
  say <text> (or ')      everyone in the room hears it
  emote <action> (or :)  'emote smiles' shows "Aria smiles."
  tell <who> <text>      a private message; 'reply' answers the last one
  chat <text>            the global out-of-character channel
  channels               the channels you can use and how to turn them on/off
TEXT
help_topic :client, summary: "Clients, colour, the browser client, saving and quitting", text: <<~TEXT
  Any MUD client works; Mudlet gets maps, gauges and auto-login over GMCP.
  'client' shows what your client negotiated. 'color' sets colour:
  auto, 16, 256, truecolor or off. There is also a browser client on the
  server's web port. Your password: 'password'. Saving is automatic; 'save'
  forces it. 'quit' leaves the game.
TEXT
help_topic :shops, summary: "Shops, money, reputation and quests", text: <<~TEXT
  Shops: 'list' what is for sale here, 'buy <item> [quantity]', 'sell <item>',
  'value <item>' before you sell, 'balance' for your money. Factions remember
  what you do ('reputation'); some shops and people treat you accordingly.
  Quests: 'talk <npc>' to people, then 'quest list', 'quest info <quest>'.
TEXT

help_topic :yamimud, summary: "About this server", text: <<~TEXT
  YamiMUD is a modular MUD engine. This server runs the "example" content
  pack, a tiny sanctum that demonstrates rooms, doors, containers, NPC
  behaviours and content-defined commands. Try: look, exits, open chest,
  get all from chest, say hello, chat hi, ponder.
TEXT

# An NPC behaviour reacting to room events. Builders attach it by name:
#   pset sanctum:keeper behavior add greeter
behavior :greeter do
  description "Greets characters who enter the room."
  on(:actor_entered) do |npc, event, api|
    next unless event[:actor].is_a?(YamiMUD::Character)

    api.say(npc, "Welcome, #{event[:actor].name}.")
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
command "ponder", category: "example", help: "Ponder the nature of things." do |ctx|
  ctx.reply("You ponder the nature of things.")
  ctx.room.broadcast("#{ctx.actor.name} looks lost in thought.", except: ctx.actor)
end

# A global event hook. Hooks can read and write JSON-safe props.
on :character_created do |event|
  event[:character][:example_joined] = Time.now.utc.strftime("%Y-%m-%d")
end
