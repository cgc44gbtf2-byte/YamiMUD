# frozen_string_literal: true

# (1.0.16) Default technique shortcuts: one short word for every combat
# action a player can use ("tf bandit" for Twin Fang). Written by
# contrib/ashen_dominion/gen_aliases.rb into data/technique_aliases.yml, by
# the action's id, so a renamed technique keeps its shortcut. The engine
# checks them when content loads (Combat::Shortcuts); a player's own
# ('alias <word> <technique>') come first.
ADLib.load("technique_aliases").each do |id, word|
  configure_combat_action id.to_sym, aliases: Array(word).map(&:to_s)
end
