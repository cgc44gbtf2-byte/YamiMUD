# frozen_string_literal: true

help_topic :swimming, aliases: %w[diving swim_and_dive water_movement treading_water drifting], category: "exploration",
                      title: "Swimming and diving", summary: "Getting about in the water and under it.",
                      commands: [["swim <direction>", "swim that way (a plain direction does the same)"], ["dive", "go under, or deeper"], ["surface", "go up one room"],
                                 ["surface fast", "shoot up to the surface"], ["float", "lie still and let the water carry you"], ["sink", "let yourself sink"],
                                 ["depth", "how deep you are, and how deep you can go"], ["water", "current, waves, cold, and whether you float"]],
                      examples: [["swim north", "out of the harbor"], ["dive", "down to the reef"], ["surface fast", "when your breath runs out"]],
                      related: %w[breathing environments sailing submarines saltmere], text: <<~TEXT
  Everyone can swim a little. It costs stamina, and you lose more while you tread water in deep water. When your stamina is gone, you begin to go under. Lie on your back with 'float' to save it, but a strong current will carry you away.

  Under water you hold your breath, or breathe from a tank. You can only go so deep: without training about 12 meters. Diving takes you deeper and gives you more breath. Fins make you faster, and a wetsuit keeps you warm.

  What you carry pulls you down. 'water' tells you whether you float. A life vest holds you up, but you cannot dive well with it.

  Come up slowly from great depth. If you shoot up, you get decompression sickness.
TEXT

help_topic :sailing, aliases: %w[boats ships seafaring anchors ferries_and_ships], category: "exploration",
                     title: "Boats and ships", summary: "Rowing, sailing and running a ship.",
                     commands: [["pilot <boat>", "take the helm or the oars"], ["start", "start the engine, if it has one"], ["<direction>", "go that way"],
                                ["anchor", "drop or raise the anchor"], ["crew", "who does what aboard"], ["cargo", "the hold"], ["dock <ship>", "go into a bigger ship"],
                                ["tow <vessel>", "take another in tow"], ["refloat <wreck>", "bring up a sunken vessel"], ["abandon ship", "everyone leaves"]],
                     examples: [["pilot sloop", "take the helm"], ["anchor down", "so that the current does not carry you off"]],
                     related: %w[vessels submarines swimming vehicles transport saltmere], text: <<~TEXT
  Take the helm with 'pilot' and steer with directions. Oars and sails need no starting. An engine does, and it needs fuel.

  A sail needs wind. It is fastest with the wind from behind and slow against it. Currents help you or hold you back. Every boat stands only so much sea: a rowboat has to stay in when the waves are high.

  Drop the anchor where you want to stay. A boat without an anchor or engine drifts with a strong current while you are aboard.

  Big ships have rooms and several stations. One player can run a small boat alone. On a ship, a captain steers while others look after the engine, the guns and the sonar.
TEXT

help_topic :submarines, aliases: %w[submarine ballast_tanks deep_sea], category: "exploration",
                        title: "Submarines", summary: "Going down in a vessel and coming back up.",
                        commands: [["dive", "take the vessel down"], ["surface", "take it up"], ["ballast <percent>", "fill or empty the tanks"], ["lifesupport", "the air aboard"],
                                   ["sensors", "listen with the sonar"], ["bulkheads close", "before you open the hatch"], ["vehicle", "hull, depth and compartments"]],
                        examples: [["dive", "one level deeper"], ["bulkheads close", "then 'exit' through the airlock"]],
                        related: %w[vessels life_support breathing swimming saltmere], text: <<~TEXT
  At the helm of a submarine, 'dive' and 'surface' take it down and up, one level at a time. It moves under water like any vessel, on its batteries.

  Every hull has a greatest depth. The submarine stops there by itself. With 'override on' it goes half as deep again, but the pressure crushes the hull, and a breach lets the sea in.

  To leave it under water, close the inner door of the airlock and go out with 'exit'. You need air to breathe and something against the pressure. The airlock is full of water when you come back. Wait until the pumps have emptied it.
TEXT

help_topic :saltmere, aliases: %w[aquatic_tour harbor_of_saltmere], category: "exploration",
                      title: "Saltmere", summary: "An area made to show swimming, diving, boats and submarines.",
                      commands: [["map", "the map around you"], ["environment", "what a place is like"], ["map transport", "when the ferry leaves"], ["vehicles_here", "look: the boats lie in the harbor basin"]].first(3),
                      examples: [["pilot rowboat", "row out of the harbor"], ["dive", "to the wreck in the bay"]],
                      related: %w[swimming sailing submarines vessels environments], text: <<~TEXT
  Saltmere is a small harbor. The swimming school beside the road teaches Swimming and Diving, and the ship chandler sells what you need for both. Boats lie in the harbor basin north of the quay. At night it is dark under water, so buy a lamp too.

  Things to try: swim across the training pool. Row out to the bay and dive to the old wreck. The strait east of the bay has a strong current. A ferry goes to Heron Island, where a warm lagoon and a reef lie behind the beach. Take the submarine down past the reef to the trench. A research station stands on the sea floor there. Its airlock lets you in if you can stand the depth outside.

  This area is only an example. A game can leave it out.
TEXT
