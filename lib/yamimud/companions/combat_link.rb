# frozen_string_literal: true

module YamiMUD
  module Companions
    # The companion system's combat extension (Combat::System#extend_with):
    # companions are ordinary combatants; this tells combat whose side they
    # are on (player-versus-player rules and safe rooms apply between
    # owners), who is rewarded for what they do (their owner, once), which
    # combat actions their abilities give them, and takes over their defeat
    # (recovery policies).
    class CombatLink
      def initialize(sys) = @sys = sys

      def owner_of(entity)
        return nil unless @sys.companion?(entity)

        @sys.owner_of(entity)
      end

      def reward_to(entity) = owner_of(entity)

      # Part of a blow on a synchronized character, taken by its companion.
      def share_damage(defender, total, _act) = @sys.damage_shares(defender, total)

      # Companions don't answer a wild creature's call for help (their
      # owner's side is the companion system's to take, by mode), and wild
      # kin don't rush to a companion's aid.
      def helps?(helper, victim)
        @sys.companion?(helper) || @sys.companion?(victim) ? false : nil
      end

      def extra_actions(entity)
        return nil unless @sys.companion?(entity)

        list = @sys.ability_actions(entity)
        list.empty? ? nil : list
      end

      def defeated(entity, by, _act)
        return nil unless @sys.companion?(entity)

        @sys.companion_defeated(entity, by)
        true
      end

      # A companion that isn't active (recovering where it fell) can't act.
      def action_restriction(entity, _d, _a)
        return nil unless @sys.companion?(entity)

        st = @sys.status(entity)
        st == "active" ? nil : "#{entity.name} is in no state to fight."
      end
    end
  end
end
