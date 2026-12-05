# frozen_string_literal: true

module YamiMUD
  # Money carried by an actor: a counter per currency. Characters and NPCs
  # both have one (NPC merchants, workers and traders spend and earn).
  module Purse
    MAX_BALANCE = 1_000_000_000_000

    def wallet = (@wallet ||= {})

    def load_wallet(h)
      @wallet = (h || {}).to_h { |k, v| [k.to_s, v.to_i.clamp(0, MAX_BALANCE)] }.reject { |_, v| v.zero? }
    end

    def balance(currency) = wallet[currency.to_s].to_i

    # Adds (or with a negative amount, takes) money. Raises if it would go
    # below zero, so callers check first or rescue.
    def adjust_balance(currency, amount, soft: false)
      currency = currency.to_s
      now = balance(currency) + amount.to_i
      raise ValidationError, "not enough #{currency}" if now.negative?

      now = now.clamp(0, MAX_BALANCE)
      now.zero? ? wallet.delete(currency) : wallet[currency] = now
      world&.mark_dirty(self, soft: soft)
      now
    end
  end
end
