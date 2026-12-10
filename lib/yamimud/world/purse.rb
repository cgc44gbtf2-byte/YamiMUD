# frozen_string_literal: true

module YamiMUD
  # Money carried by an actor (characters and NPCs: merchants, workers and
  # traders spend and earn). Since 0.20 the purse is an account in the
  # economy's ledger ("w:<entity id>") plus, for physical currencies, the
  # coins the actor carries; this module is the 0.8 API over it, so content
  # and older code keep working. A purse saved on the entity before 0.20 is
  # its "legacy wallet": moved into the ledger once, when the entity enters
  # a world with an economy. Detached entities (no world) keep a plain hash.
  module Purse
    MAX_BALANCE = 1_000_000_000_000_000 # (Economy::MAX_AMOUNT; the economy loads later)

    attr_accessor :legacy_wallet

    def load_wallet(h)
      w = (h || {}).to_h { |k, v| [k.to_s, v.to_i.clamp(0, MAX_BALANCE)] }.reject { |_, v| v.zero? }
      @legacy_wallet = w.empty? ? nil : w
    end

    # The economy of the world the actor is (or last was) in: a defeated NPC
    # still has its purse while its money is shared out.
    def economy_system
      w = world
      return @economy_ref = w.economy if w&.economy

      @economy_ref
    end

    # What the actor carries, per currency.
    def wallet
      e = economy_system
      return (@legacy_wallet ||= {}) unless e

      e.migrate_wallet(self) if @legacy_wallet
      e.wallet_of(self)
    end

    def balance(currency)
      e = economy_system
      return (@legacy_wallet || {})[currency.to_s].to_i unless e

      e.migrate_wallet(self) if @legacy_wallet
      e.carried(self, currency)
    end

    # Adds (issue) or with a negative amount takes (destroy) money. Raises
    # if it would go below zero, so callers check first or rescue. Prefer
    # engine.economy.pay / issue / destroy, which record what happened.
    def adjust_balance(currency, amount, soft: false, reason: nil)
      e = economy_system
      unless e
        w = (@legacy_wallet ||= {})
        now = w[currency.to_s].to_i + amount.to_i
        raise ValidationError, "not enough #{currency}" if now.negative?

        now = now.clamp(0, MAX_BALANCE)
        now.zero? ? w.delete(currency.to_s) : w[currency.to_s] = now
        return now
      end
      e.migrate_wallet(self) if @legacy_wallet
      _ = soft
      e.adjust(self, currency, amount.to_i, reason: reason || "adjust")
    end
  end
end
