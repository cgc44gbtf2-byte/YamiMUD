# frozen_string_literal: true

# Example content pack.
#
# This file is evaluated by the engine's content loader with a
# YamiMUD::Content::PackContext as `self`. It demonstrates the DSL's engine
# extension points only; it intentionally defines no races, classes,
# statistics, combat or progression. See examples/dsl_reference.rb for how a
# game would define those.

help_topic :yamimud, <<~TEXT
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
