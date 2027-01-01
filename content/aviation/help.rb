# frozen_string_literal: true

help_topic :flying, aliases: %w[flight airplanes aircraft falling gliding parachutes airfields], category: "exploration",
                    title: "Flying", summary: "Aircraft, wings, gliders, and what happens when you fall.",
                    commands: [["pilot <aircraft>", "take the controls"], ["start", "start the engine"], ["up", "take off or climb"], ["down", "go lower or land"],
                               ["accelerate <percent>", "keep your speed up, or the airplane stalls"], ["depth", "how high you are"], ["eject", "leave the aircraft at once"],
                               ["gait fly | glide", "how you move in the air, if you can"]],
                    examples: [["pilot trainer", "climb into the cockpit"], ["up", "from the runway into the low corridor"], ["wear parachute", "before you need it"]],
                    related: %w[vessels environments gravity vehicles skyfield], text: <<~TEXT
  You cannot walk into the sky. You need an aircraft, wings, or an ability that lets you fly, hover or glide. Without any of them you fall, and the damage grows with every level. A parachute or a glider brings you down safely.

  Airplanes need a runway to take off and to land, and they need speed. Below their lowest speed they stall. An airplane without power glides down slowly, so look for a runway. Helicopters rise straight up and can land in the open. Airships are slow and do not need speed.

  Every aircraft has a greatest height, and strong wind keeps small ones on the ground. Wind from behind makes you faster. High up the air is thin and very cold: you need a pressurized cabin, or an oxygen mask and a flight suit.
TEXT

help_topic :skyfield, aliases: %w[aviation_tour airfield], category: "exploration",
                      title: "Skyfield", summary: "An area made to show flying.",
                      commands: [["map", "the map around you; 'map floor 1' shows the low corridor"], ["map transport", "when the mail airship leaves"], ["look", "the aircraft stand in the hangar"]],
                      examples: [["pilot helicopter", "the easiest one to land"], ["navigate the highland", "let the autopilot fly there"]],
                      related: %w[flying vessels environments transport], text: <<~TEXT
  Skyfield is an airfield with a hangar, a runway and a flight school. The instructor teaches Aviation and Atmospheric Piloting, and the outfitter sells parachutes, masks and flight suits.

  Above the runway are two flight corridors, one over the other, and the upper air over both. The highland in the north has no road. Fly there, or take the mail airship from the apron. A landing platform hangs on the cliff beside it. Only aircraft that rise straight up can land on it.

  This area is only an example. A game can leave it out.
TEXT
