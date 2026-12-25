# frozen_string_literal: true

# Universal Resource System: the three default resources.
#
# Add "resources" to game.content_packs (after "rpg", or on its own) to give
# players Health, Stamina and Energy. Each is independent: no statistic sets
# its maximum, cost or recovery. A game's own pack, listed after this one,
# can rename, reconfigure or remove them, add resources of its own (Mana,
# Chakra, Ki, Rage, Hunger...), and opt in to links with statistics through
# capacity_rule / cost_rule / regen_rule (see docs/RESOURCES.md):
#
#   rename_rpg_resource :energy, "Chakra", abbrev: "CHK"
#   configure_rpg_resource :health, max: 500, npcs: true
#   remove_rpg_resource :stamina
#
# Nothing here deals damage, resolves attacks or kills anyone: reaching
# zero only crosses the thresholds below, which restrict a few activities.
# Builders refine all of this in the World Building Studio (Resources).

help_topic :vitals, summary: "Health, Stamina and Energy, and resting.",
                    commands: [["resources", "Health, Stamina and Energy (also 'vitals')"], ["sit | rest | sleep", "recover faster"]],
                    examples: [["rest", "get your breath back"]],
                    text: <<~TEXT
  Health is how much harm you can take. Stamina is spent on exertion
  (walking far, fighting) and comes back quickly when you rest. Energy
  fuels special abilities. Running out of Stamina leaves you exhausted, not
  dead: rest before going on.
TEXT

regen_policy :vitality, rate: 0.5, delay: 6, rest: { sit: 2, rest: 3, sleep: 5 }, offline: true,
                        offline_factor: 1
regen_policy :breath, rate: 2, delay: 2, rest: { sit: 1.5, rest: 2, sleep: 3 }, offline: true,
                      offline_factor: 1
regen_policy :focus, rate: 0.25, delay: 4, rest: { rest: 2, sleep: 3 }, offline: true,
                     offline_factor: 0.5

rpg_resource :health do
  name "Health"
  abbrev "HP"
  description "How much harm the body can take before it fails. Recovers slowly, faster while resting."
  max 100
  color "red"
  order 1
  regen :vitality
  capacity_policy :percent
  threshold :wounded, below: "25%", name: "badly wounded", flags: %w[wounded]
  threshold :spent, below: 1, name: "barely standing", flags: %w[incapacitated], restrict: %w[move],
                    message: "You can barely stand. Rest before going anywhere."
end

rpg_resource :stamina do
  name "Stamina"
  abbrev "STA"
  description "Physical endurance for exertion: travelling, running, labour. Recovers quickly when not exerting."
  max 100
  color "yellow"
  order 2
  regen :breath
  capacity_policy :percent
  cost :move, 1 # times the terrain and exit movement cost
  threshold :winded, below: "20%", name: "winded", flags: %w[winded]
  threshold :exhausted, below: 1, name: "exhausted", flags: %w[exhausted], restrict: %w[move],
                        message: "You are exhausted and must catch your breath."
end

rpg_resource :energy do
  name "Energy"
  abbrev "ENG"
  description "The reserve that special abilities draw on. Its capacity is its own: it is not set by Energy Control or Ability Output."
  max 100
  color "cyan"
  order 3
  regen :focus
  capacity_policy :value
  threshold :drained, below: "10%", name: "drained", flags: %w[drained]
end
