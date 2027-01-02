# frozen_string_literal: true

help_topic :environments, aliases: %w[environment_effects survival exposure atmosphere climate_effects], category: "exploration",
                          title: "Environments and survival", summary: "What places do to you, and how to protect yourself.",
                          commands: [["environment", "what this place is like, and what it does to you"], ["depth", "how deep or how high you are"],
                                     ["gait", "the ways you can move"], ["equipment", "what you wear"], ["resources", "your breath, stamina and health"]],
                          examples: [["environment", "is the air good here?"], ["gait run", "run from now on"]],
                          related: %w[breathing gravity swimming flying spacewalks vessels life_support vitals], text: <<~TEXT
  Most places are harmless. Some are too cold or too hot, have bad air, strong radiation or no air at all. 'environment' tells you what is unusual where you are, and what it is doing to you.

  You are warned before you are hurt. The effects grow while you stay: first you are uncomfortable, then weaker, and in the end you lose health. When you leave, most effects end at once. Radiation and poison wear off slowly.

  The right equipment protects you: warm clothes against cold, a mask against poisonous air, a pressure suit against vacuum and great depth. Damaged equipment does not protect. Some creatures and some characters are at home in places that would kill others, and proficiencies such as Environmental Survival help everyone.

  Your companions have to stand a place themselves. Your suit does not protect them. They stay behind where they could not live.
TEXT

help_topic :breathing, aliases: %w[breath oxygen air_supply air_tanks suffocation drowning], category: "exploration",
                       title: "Breathing", summary: "Holding your breath, air tanks and life support.",
                       commands: [["resources", "how much breath you have left"], ["environment", "can you breathe here?"], ["refill <tank>", "fill an air tank at an air station or aboard a vessel"]],
                       examples: [["refill tank", "fill it before you dive"]],
                       related: %w[environments swimming spacewalks life_support], text: <<~TEXT
  Where you cannot breathe, you hold your breath. Your Breath runs out while you do, and comes back within seconds when you breathe again. When it is gone, you lose health until you get air or die.

  An air tank lets you breathe anywhere. It holds air for some minutes and warns you when it runs low. Fill it with 'refill' at an air station or aboard a vessel whose life support works. A breathing mask filters poisonous air, but it cannot make air where there is none.

  Training in Diving gives you more breath.
TEXT

help_topic :gravity, aliases: %w[weightless weightlessness zero_gravity low_gravity high_gravity], category: "exploration",
                     title: "Gravity", summary: "What heavy, light and missing gravity change.",
                     commands: [["environment", "the gravity here"], ["gait", "the ways you can move"]],
                     examples: [["environment", "how heavy are you here?"]],
                     related: %w[environments spacewalks combat], text: <<~TEXT
  Gravity changes how heavy things are, not what they are. Where it is low, you carry more, walk with less effort and fall softly, but your blows have less force. Where it is high, everything is heavier: walking costs more stamina, falls hurt more, and very high gravity tires you while you stand.

  Without gravity you float. You need something to move with: magnetic boots, a thruster pack, handholds in the walls, or training in Zero-Gravity Maneuvering. Guns push you back when you fire them unless you have a hold.

  Your statistics stay the same everywhere.
TEXT

help_topic :vessels, aliases: %w[hulls hull breaches breach bulkheads flooding], category: "exploration",
                     title: "Hulls, breaches and compartments", summary: "What a vessel stands, and what to do when it leaks.",
                     commands: [["vehicle", "the state of your vessel"], ["patch", "close the breach where you are"], ["bulkheads close | open", "every door between compartments"],
                                ["pumps on | off", "the pumps that take water out"], ["vent <compartment>", "let its air out"], ["override on | off", "the safety limits"],
                                ["abandon ship", "everyone leaves at once"]],
                     examples: [["bulkheads close", "keep the water in one compartment"], ["patch", "mend the hull where you stand"]],
                     related: %w[life_support vehicles sailing submarines spacecraft], text: <<~TEXT
  Every hull has limits: how deep it can go, how high it can fly, how rough a sea it stands. The vessel does not go beyond them unless you use 'override on', and then the hull may give way.

  A badly damaged hull is breached. Water runs in, or the air runs out, and it spreads through every open door. Close the bulkheads first, then go to the breach and use 'patch'. That holds until the hull is hit again. A shipyard mends it for good.

  Pumps take water out while the vessel has power. They share the power of life support: 'power life_support 40' makes them faster, and at 0 they stand still. If too much water gets in, a ship sinks. 'vehicle' shows each compartment that is not as it should be.
TEXT

help_topic :life_support, aliases: %w[lifesupport airlocks airlock], category: "exploration",
                          title: "Life support and airlocks", summary: "Air, warmth and gravity aboard a sealed vessel.",
                          commands: [["lifesupport", "how it is working"], ["lifesupport on | off", "switch it"], ["power life_support <percent>", "give it more or less power"],
                                     ["bulkheads close", "shut the inner doors before the hatch opens"]],
                          examples: [["lifesupport", "how much air is there?"], ["bulkheads close", "before you go outside"]],
                          related: %w[vessels breathing spacewalks submarines spacecraft], text: <<~TEXT
  A sealed vessel carries its own air. Life support keeps the air fresh, the pressure and the warmth as they should be, and in some vessels it makes gravity. It needs power, and it uses oxygen for everybody aboard.

  When its power fails or it is damaged, a reserve lasts for a few minutes. After that the air slowly gets bad and the vessel takes on the cold or heat outside. Repair it, give it more power with 'power life_support', or put on a suit.

  An airlock is a small room between the hatch and the rest of the vessel. Its inner door has to be closed before you go out into water or space, or the whole vessel would lose its air. After you come back in, life support fills the airlock again. Wait for that before you open the inner door.
TEXT

help_topic :vessel_combat, aliases: %w[ship_combat naval_combat space_combat sea_battles torpedoes firing_arcs target_locks shields boarding_actions], category: "combat",
                           title: "Fights between vessels", summary: "Guns, torpedoes, target locks, shields and boarding.",
                           commands: [["sensors", "what the vessel's sensors find"], ["lockon <target>", "aim by the sensors"], ["gun <target>", "fire the weapon of your station"],
                                      ["gun <target> at <part>", "aim at one part, such as the engine"], ["heading <direction>", "turn the bow"], ["power shields <percent>", "give the shields more or less power"]],
                           examples: [["lockon submarine", "then fire even if you cannot see it"], ["gun submarine at engine", "to stop it"], ["heading west", "so that the torpedo tubes point there"]],
                           related: %w[vessels life_support vehicles submarines spacecraft], text: <<~TEXT
  The gunner fires the weapons and the pilot steers. In a small vessel one person can do both. Some weapons fire in every direction. Others, such as torpedo tubes, fire only where the bow points, so turn the vessel first.

  You can fire at what you see. In the dark, in fog or in deep water, lock on to the target first. A locked target is also easier to hit. Sonar works only in water, and radar does not work under water.

  Shields take the damage before the hull does, as long as they have power. They fill again when nothing has hit them for a while. Decoys and defense lasers stop some of the torpedoes and missiles that come at you.

  A ship without engines cannot flee, and one without weapons cannot fire back. Then you can go alongside and board it. In space or under water you go through its airlock, so wear a suit.
TEXT
