# frozen_string_literal: true

# Universal RPG Library: the eight default statistics.
#
# Add "rpg" to game.content_packs to give players and NPCs statistics. A
# game's own pack, listed after this one, can rename, reconfigure or remove
# any of it, or add statistics of its own:
#
#   rename_statistic :energy_control, "Chakra Control", abbrev: "CHC"
#   configure_statistic :strength, max: 5000, ranks: :levels
#   remove_statistic :intelligence
#
# Statistics are independent: none is computed from another, categories are
# only for organisation, and there is no overall power rating. Health,
# stamina, energy reserves, accuracy, evasion, resistances, experience,
# races, classes, traits and transformations are deliberately not here;
# they are separate systems that may apply modifiers to these statistics.
# Builders refine all of this in the World Building Studio (Statistics).

help_topic :statistics, summary: "Your eight statistics and what each one means.",
                        commands: [["stats", "all of them"], ["stats <statistic>", "one in detail, with where changes come from"]],
                        examples: [["stats speed", "how fast you act"]],
                        text: <<~TEXT
  Each statistic is independent:

    Strength          force
    Speed             how fast actions happen
    Durability        withstanding harm
    Reflexes          how soon you react
    Perception        noticing
    Energy Control    precision with energy
    Ability Output    the raw power of abilities
    Intelligence      learning and tactics

  Ranks show how they compare; modifiers show where a temporary change
  comes from.
TEXT

stat_category :physical, name: "Physical", order: 1,
                         description: "What the body can exert, how fast it moves and how much it withstands."
stat_category :sensory, name: "Sensory and Reactive", order: 2,
                        description: "Noticing what happens, and how soon a response begins."
stat_category :energy, name: "Energy and Ability", order: 3,
                       description: "Using energy precisely, and the raw potency of special abilities."
stat_category :cognitive, name: "Cognitive", order: 4,
                          description: "Thinking: learning, analysis, planning."

# An example ladder; ranks only name numbers (the numbers are what count).
rank_ladder :letters do
  name "Letter ranks"
  rank "E", 0
  rank "E+", 10
  rank "D", 20
  rank "D+", 35
  rank "C", 50
  rank "C+", 70
  rank "B", 90
  rank "B+", 115
  rank "A", 140
  rank "A+", 170
  rank "S", 200
  rank "S+", 250
  rank "SS", 300
  rank "SS+", 375
  rank "SSS", 450
  rank "SSS+", 550
  rank "Z", 700
  rank "Z+", 850
end

# Numbered levels, for games (or single statistics) that prefer them.
rank_ladder :levels do
  name "Levels"
  levels start: 0, step: 10, max_level: 100, label: "Level %d"
end

{
  strength: ["Strength", "STR", :physical,
             "Physical force: attack power, lifting and carrying, grappling, throwing, breaking obstacles, " \
             "overpowering. Not speed, reactions or resilience."],
  speed: ["Speed", "SPD", :physical,
          "How quickly physical actions are carried out once begun: movement, acceleration, attack execution, " \
          "maneuvering, pursuit and escape. Not reaction time or awareness."],
  durability: ["Durability", "DUR", :physical,
               "Withstanding physical damage, impact, pressure and strain. Not health, stamina, regeneration or " \
               "specialised resistances."],
  reflexes: ["Reflexes", "REF", :sensory,
             "How quickly a response to a detected stimulus begins: defending, countering, dodging, parrying. " \
             "Cannot react to what is not perceived."],
  perception: ["Perception", "PER", :sensory,
               "Detecting and interpreting sensory information: awareness, tracking, noticing the concealed and " \
               "subtle. Grants no senses a character lacks."],
  energy_control: ["Energy Control", "ENC", :energy,
                   "Efficiency, precision and stability in using energy; sustaining techniques and suppressing " \
                   "signatures. Not reserves or raw potency."],
  ability_output: ["Ability Output", "ABO", :energy,
                   "Raw potency of special abilities: offensive power, healing, barriers, projection, enhancement. " \
                   "Not reserves, mastery or physical strength."],
  intelligence: ["Intelligence", "INT", :cognitive,
                 "Learning, memory, problem solving, tactics, strategy, comprehension, invention, pattern " \
                 "recognition. Not knowledge, experience or mastery."]
}.each_with_index do |(id, (name, abbrev, category, description)), i|
  statistic id, name: name, abbrev: abbrev, category: category, description: description,
                start: 10, min: 0, max: 1000, ranks: :letters, order: i + 1
end
