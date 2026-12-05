# frozen_string_literal: true

module YamiMUD
  # Role-based capability model.
  #
  #   player  - play
  #   builder - play, build (only in areas listing them as builder)
  #   admin   - play, build (everywhere), admin
  #   owner   - everything, including content reloads and owner role grants
  #
  # No role, including owner, can execute arbitrary Ruby from inside the game.
  # Executable code only enters the engine through content packs on disk.
  module Permissions
    ROLES = %w[player builder admin owner].freeze

    CAPABILITIES = {
      "player" => %w[play],
      "builder" => %w[play build],
      "admin" => %w[play build admin],
      "owner" => %w[play build admin owner]
    }.freeze

    module_function

    def valid_role?(role) = ROLES.include?(role.to_s)

    def rank(role) = ROLES.index(role.to_s) || 0

    def allowed?(role, capability)
      return true if capability.nil?

      CAPABILITIES.fetch(role.to_s, CAPABILITIES["player"]).include?(capability.to_s)
    end

    def can_build_area?(account, area)
      return false unless account && area
      return true if allowed?(account.role, "admin")

      allowed?(account.role, "build") && area.builders.map(&:downcase).include?(account.name.downcase)
    end

    # May `actor_role` change an account currently holding `target_role`
    # (optionally to `new_role`)? Owners may do anything; admins only manage
    # roles strictly below their own.
    def can_manage?(actor_role, target_role, new_role = nil)
      return true if actor_role.to_s == "owner"
      return false unless allowed?(actor_role, "admin")

      rank(target_role) < rank(actor_role) && (new_role.nil? || rank(new_role) < rank(actor_role))
    end
  end
end
