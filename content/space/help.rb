# frozen_string_literal: true

help_topic :spacewalks, aliases: %w[spacewalk space_suits eva vacuum space_travel_on_foot], category: "exploration",
                        title: "Spacewalks", summary: "Going outside in space or on a moon.",
                        commands: [["wear <suit>", "a space suit keeps air, warmth and pressure"], ["refill <suit>", "fill its air at an air station or aboard"],
                                   ["environment", "what is outside, and how long your air lasts"], ["exit", "out through the airlock"], ["board <ship>", "back in"]],
                        examples: [["wear suit", "before you open the airlock"], ["bulkheads close", "the inner door has to be shut"]],
                        related: %w[breathing gravity spacecraft life_support environments], text: <<~TEXT
  There is no air in space, it is very cold, and there is radiation. Without a space suit you live for a few seconds. A suit protects you as long as it has air and is not broken. Look at 'environment' often.

  Without weight you cannot walk. You need a thruster pack, training in Zero-Gravity Maneuvering, or handholds on the walls. Magnetic boots let you walk on decks. A tether keeps you with your ship.

  On a moon you can walk, but you still need the suit. Loads feel lighter there, and falls are harmless. Guns without recoil are the best weapons where you have no weight.
TEXT

help_topic :spacecraft, aliases: %w[spaceships space_flight orbit launch jump_drives interstellar_travel], category: "exploration",
                        title: "Spacecraft", summary: "From the ground to orbit, to other worlds, and jumping.",
                        commands: [["start", "the reactor"], ["up", "launch, and climb to orbit"], ["down", "back into the air and to a landing pad"], ["navigate <place>", "let the autopilot fly"],
                                   ["dock <ship>", "into a bigger ship"], ["jump", "where the drive can take you"], ["jump <place>", "charge the drive and go"], ["jump stop", "stop charging"],
                                   ["lifesupport", "air, warmth and gravity aboard"], ["vehicle", "reactor, shields, hull and compartments"]],
                        examples: [["up", "from the pad into the upper atmosphere"], ["navigate station dock", "fly to the station"], ["jump far beacon", "if you have been there"]],
                        related: %w[spacewalks vessels life_support vehicles starport], text: <<~TEXT
  A spacecraft flies through the air into low orbit, then into high orbit and out to other places. Every step is an ordinary direction or an autopilot route, only longer. A shuttle can land wherever there is a landing pad. Large ships stay in space.

  Inside a working ship you do not notice what is outside. When the hull is breached, the air goes out through the hole. Close the bulkheads, patch the hull with 'patch', and wear a suit.

  A jump drive takes a ship to a jump point the pilot has visited before. It charges first. Damage, a fight or a loss of power stops it. Nothing is spent until the ship jumps.

  A warp drive needs no jump point, but it has a range. The distance is measured on the map. If a place is too far, or nobody can tell how far it is, the drive does not go there and says why.
TEXT

help_topic :starport, aliases: %w[space_tour the_station], category: "exploration",
                      title: "Starport", summary: "An area made to show space travel.",
                      commands: [["map", "the map around you"], ["map transport", "when the station shuttle leaves"], ["environment", "what a place is like"]],
                      examples: [["pilot shuttle", "fly up yourself from the launch pad"], ["wear suit", "before you go to the derelict"]],
                      related: %w[spacecraft spacewalks life_support vessels transport], text: <<~TEXT
  The outfitter in the Starport sells space suits, boots and thruster packs. The trainer beside the training room teaches you to move without weight. There is no gravity in that room, but there is air, so it is a safe place to try.

  A shuttle and a freighter stand on the launch pad. The station in high orbit has gravity and air. From there it is not far to the asteroids, to a derelict ship without air, and to the moon with its small outpost. The far beacon can only be reached by a jump drive once you have been there, or by a long flight.

  This area is only an example. A game can leave it out.
TEXT
