# frozen_string_literal: true

module YamiMUD
  module Parties
    # The party system as a combat extension (Combat::System#extend_with):
    # members are allies (spared by area attacks and stray projectiles
    # unless combat's friendly fire is on), can't attack each other unless
    # the party policy allows friendly fire (a duel or spar they agreed to
    # still goes ahead), share a defeat's rewards by the party's method and
    # place its loot by the party's loot method. Nothing here adds a
    # statistic, an action or a target a character couldn't have alone.
    class CombatLink
      def initialize(sys) = @sys = sys

      def ally?(a, b) = @sys.allies?(a, b) ? true : nil
      def attack_restriction(controller, tc, _cb, target) = @sys.attack_restriction(controller, tc, target)
      def reward_weights(victim, weights, info) = @sys.active? ? @sys.reward_weights(victim, weights, info) : nil
      def distribute_loot(victim, drops, into, weights, defeat) = @sys.active? ? @sys.distribute_loot(victim, drops, into, weights, defeat) : nil
    end
  end
end
