# frozen_string_literal: true

module YamiMUD
  module Gameplay
    # Reputation with factions from faction records.
    #
    # Each character has a standing from -1000 to 1000 per faction (0 when
    # unknown). A change also moves allies by half as much and rivals by
    # half as much the other way (one level only). "ranks" name standing
    # bands ("Outcast:-500", "Friend:200", ...): a character holds the
    # highest rank whose threshold they reach. NPCs belong to a faction
    # through their prototype's "faction" field (shops and content packs
    # use it).
    #
    # Event: reputation_changed (actor, faction, from, to, reason).
    class Factions
      def initialize(system)
        @system = system
        @engine = system.engine
      end

      def get(id) = @system.index.get("faction", id)

      def all = @system.index.all("faction").sort_by(&:key)

      def rank(entry, standing)
        ranks = Rules.ranks(entry["ranks"])
        ranks.reverse.find { |_, threshold| standing >= threshold }&.first
      rescue ValidationError
        nil
      end

      def npc_faction(npc)
        npc.is_a?(Mobile) && npc.proto_id && @engine.world.prototype(npc.proto_id)&.[]("faction")
      end

      # Changes standing with a faction (and its allies and rivals).
      # Returns {faction id => new standing}.
      def adjust(actor, faction_id, amount, reason: nil)
        entry = get(faction_id)
        key = entry&.id || faction_id.to_s
        changes = { key => amount.to_i }
        if entry
          Array(entry["allies"]).each { |a| changes[a] ||= amount.to_i / 2 }
          Array(entry["rivals"]).each { |r| changes[r] ||= -amount.to_i / 2 }
        end
        changes.each_with_object({}) do |(id, delta), out|
          next if delta.zero?

          from = actor.standing(id)
          to = actor.adjust_reputation(id, delta)
          out[id] = to
          @engine.events.publish(:reputation_changed, actor: actor, faction: id, from: from, to: to, reason: reason)
        end
      end

      # Sets one standing exactly (staff tool; allies and rivals unchanged).
      def set(actor, faction_id, value)
        from = actor.standing(faction_id)
        to = actor.adjust_reputation(faction_id, value.to_i - from)
        @engine.events.publish(:reputation_changed, actor: actor, faction: faction_id.to_s, from: from, to: to, reason: :set)
        to
      end
    end
  end
end
