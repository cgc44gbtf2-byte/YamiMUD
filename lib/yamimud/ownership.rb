# frozen_string_literal: true

module YamiMUD
  # Whose things are players' (0.27.1). One answer for every staff check,
  # in commands (Commands::Builtin::StaffAccess) and in the Studio, so a
  # builder can act on an area's own NPCs and objects but never on what a
  # player has, wherever it is:
  #
  #   a player character
  #   a companion owned by a player, or under a player's temporary control
  #   a vehicle a player owns, co-owns or rents
  #   an item bound to a character or an account
  #   a player's corpse (it holds their belongings)
  #   anything inside or carried by one of those, at any depth
  #
  # `claim` looks at the thing and what holds it (acting on it); `stake`
  # also looks inside it (destroying it destroys its contents).
  module Ownership
    module_function

    DEPTH = 32

    # A short description of the player's stake in e itself, or nil.
    def own_claim(engine, e)
      return "a player" if e.is_a?(Character)

      if e.respond_to?(:companion_data?) && e.companion_data?
        d = e.companion_data
        return "a player's companion" if player_id?(d["o"])
        return "a companion a player controls" if (ctl = d["ctl"]).is_a?(Hash) && player_id?(ctl["id"])
      end
      if (vs = engine.respond_to?(:vehicles) && engine.vehicles) && vs.respond_to?(:own) && vehicle?(e)
        own = vs.own(e)
        refs = [own["o"], *Array(own["co"]), (own["rent"].is_a?(Hash) ? own["rent"]["to"] : nil)]
        return "a player's vehicle" if refs.any? { |r| r.to_s.start_with?("c:") }
      end
      if e.is_a?(Item)
        bound = e.gear.is_a?(Hash) && e.gear["own"]
        return "an item bound to a player" if bound.is_a?(Hash) && %w[character account].include?(bound["mode"].to_s)

        corpse = e.respond_to?(:props) && e.props.is_a?(Hash) && e.props["corpse"]
        return "a player's corpse" if corpse.is_a?(Hash) && player_id?(corpse["of"])
      end
      nil
    end

    # The player's stake in e or in anything holding it, or nil.
    def claim(engine, e)
      seen = 0
      while e && seen < DEPTH
        c = own_claim(engine, e) and return c
        e = e.respond_to?(:location) ? e.location : nil
        e = nil if e.is_a?(Room)
        seen += 1
      end
      nil
    end

    # The player's stake in e, what holds it or anything inside it: what
    # destroying e would take from a player.
    def stake(engine, e)
      claim(engine, e) || inside(engine, e, 0)
    end

    def inside(engine, e, depth)
      return nil if depth > DEPTH || !e.respond_to?(:contents)

      e.contents.each do |c|
        found = own_claim(engine, c) || inside(engine, c, depth + 1)
        return found if found
      end
      nil
    end

    # Whether e is this player's own (1.0.0): themselves, their companion,
    # a vehicle they own, co-own or rent, or an item bound to them. The one
    # answer for players acting on their things (effects, customization).
    def owned_by?(engine, e, actor)
      return false unless e && actor
      return true if e.equal?(actor)

      if e.respond_to?(:companion_data?) && e.companion_data?
        return e.companion_data["o"].to_s == actor.id.to_s
      end
      if (vs = engine.respond_to?(:vehicles) && engine.vehicles) && vs.respond_to?(:owner?) && vehicle?(e)
        return YamiMUD.best_effort("ownership: vehicle") { vs.owner?(actor, e) } ? true : false
      end
      if e.is_a?(Item) && e.gear.is_a?(Hash) && (own = e.gear["own"]).is_a?(Hash)
        ids = [actor.id, actor.name, actor.respond_to?(:account_name) ? actor.account_name : nil].compact.map { |x| x.to_s.downcase }
        return %w[character account].include?(own["mode"].to_s) && ids.include?(own["id"].to_s.downcase)
      end
      false
    end

    def player_id?(id) = id.to_s.start_with?("c-")

    # (vehicle_data? does not create the data, as vehicle_data would)
    def vehicle?(e) = e.respond_to?(:vehicle_data?) && e.vehicle_data?
  end
end
