# frozen_string_literal: true

module YamiMUD
  # Universal Economy, Commerce and Logistics System (0.20.0).
  #
  # Money is integers: every amount is a count of a currency's smallest unit
  # (a copper piece, a cent, a micro-credit), rates are exact Rationals, and
  # no floating-point number ever touches a balance. The engine defines no
  # currency, bank, region or tax: they are definitions declared by content
  # packs (Economy::PackDSL) and refined by builders as global records
  # (World Building Studio). A currency id used by content without a
  # definition (the 0.8 "coins") is an implicit currency: whole units, no
  # denominations, carried in the purse.
  #
  # Every money change goes through one ledger (Economy::Ledger): balanced,
  # double-entry transactions, saved in the same snapshot transaction as
  # the characters and items they concern. See docs/ECONOMY.md.
  module Economy
    Def = Gear::Def

    # How a currency exists.
    #   counter   carried in the purse (0.8 behaviour; lootable per the combat reward policy)
    #   digital   only in accounts (a personal account travels with its owner, never lootable)
    #   physical  coins and notes: items (weight, theft, death and looting apply)
    #   hybrid    both: an account and items
    REPRESENTATIONS = %w[counter digital physical hybrid].freeze
    MARKET_SCOPES = %w[local regional global].freeze
    LISTING_KINDS = %w[fixed auction buy private consign].freeze
    BUSINESS_PERMS = %w[view stock price sell deposit withdraw hire pay manage].freeze
    CONTRACT_KINDS = %w[delivery procurement manufacturing commission repair service employment equipment_rental vehicle_rental].freeze
    SCALES = %w[settlement city province kingdom country continent planet station system territory other].freeze
    TAX_KINDS = %w[sales import export transaction commission banking business toll employment exchange].freeze
    ACCOUNT_KINDS = %w[wallet personal joint merchant business treasury escrow system].freeze

    # Largest amount anything may hold or move, in smallest units (10^15:
    # a billion gold pieces of a hundred copper with room to spare).
    MAX_AMOUNT = 1_000_000_000_000_000

    KINDS = {
      currency: { record: "currency", dsl: :currency, fields: {
        "name" => { type: :string }, "plural" => { type: :string }, "symbol" => { type: :string },
        "aliases" => { type: :ids }, "unit" => { type: :string }, "units" => { type: :string },
        "decimals" => { type: :int, min: 0, max: 6 }, "denominations" => { type: :hash },
        "representation" => { type: :choice, in: REPRESENTATIONS }, "min_transfer" => { type: :int, min: 1, max: MAX_AMOUNT },
        "max_balance" => { type: :int, min: 1, max: MAX_AMOUNT }, "regions" => { type: :ids },
        "authority" => { type: :string }, "transfer" => { type: :hash }, "issue" => { type: :hash },
        "fee" => { type: :hash }, "value" => { type: :string }, "exchange" => { type: :hash },
        "description" => { type: :text }, "order" => { type: :int }
      } },
      bank: { record: "bank", dsl: :bank, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "rooms" => { type: :refs },
        "keepers" => { type: :refs }, "currencies" => { type: :ids }, "remote" => { type: :bool },
        "interest" => { type: :string }, "fee" => { type: :hash }, "withdraw_limit" => { type: :hash },
        "deposit_fee" => { type: :string }, "exchange" => { type: :bool }, "spread" => { type: :string },
        "region" => { type: :id }, "requires" => { type: :list }, "kinds" => { type: :ids }, "joint" => { type: :bool },
        "max_accounts" => { type: :int, min: 1, max: 100 }, "order" => { type: :int }
      } },
      region: { record: "economic_region", dsl: :economic_region, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "scale" => { type: :choice, in: SCALES },
        "parent" => { type: :id }, "areas" => { type: :ids }, "zones" => { type: :ids }, "rooms" => { type: :refs },
        "currencies" => { type: :ids }, "currency" => { type: :id }, "price" => { type: :string },
        "prices" => { type: :hash }, "taxes" => { type: :ids }, "treasury" => { type: :string },
        "resources" => { type: :hash }, "production" => { type: :hash }, "demand" => { type: :hash },
        "imports" => { type: :hash }, "exports" => { type: :hash }, "restricted" => { type: :list },
        "exchange" => { type: :hash }, "pricing" => { type: :hash }, "authority" => { type: :string }, "order" => { type: :int }
      } },
      tax: { record: "tax_policy", dsl: :tax_policy, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "kind" => { type: :choice, in: TAX_KINDS },
        "rate" => { type: :string }, "flat" => { type: :int, min: 0, max: MAX_AMOUNT }, "min" => { type: :int, min: 0, max: MAX_AMOUNT },
        "max" => { type: :int, min: 0, max: MAX_AMOUNT }, "currencies" => { type: :ids }, "categories" => { type: :list },
        "exempt" => { type: :list }, "treasury" => { type: :string }, "destroy" => { type: :bool },
        "inclusive" => { type: :bool }, "applies" => { type: :ids }, "authority" => { type: :string }, "order" => { type: :int }
      } },
      market: { record: "marketplace", dsl: :marketplace, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "scope" => { type: :choice, in: MARKET_SCOPES },
        "rooms" => { type: :refs }, "region" => { type: :id }, "currencies" => { type: :ids }, "kinds" => { type: :ids },
        "listing_fee" => { type: :string }, "listing_flat" => { type: :int, min: 0, max: MAX_AMOUNT },
        "commission" => { type: :string }, "durations" => { type: :hash }, "increment" => { type: :string },
        "min_increment" => { type: :int, min: 1, max: MAX_AMOUNT }, "max_listings" => { type: :int, min: 1, max: 10_000 },
        "deliver" => { type: :choice, in: %w[collect auto] }, "treasury" => { type: :string }, "requires" => { type: :list },
        "order" => { type: :int }
      } },
      facility: { record: "production_facility", dsl: :production_facility, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "room" => { type: :ref }, "operator" => { type: :ref },
        "recipes" => { type: :ids }, "blueprint" => { type: :id }, "every" => { type: :int, min: 10, max: 86_400 * 30 },
        "count" => { type: :int, min: 1, max: 100 }, "hours" => { type: :string }, "storage" => { type: :int, min: 1, max: 100_000 },
        "sources" => { type: :list }, "supplies" => { type: :list }, "cost" => { type: :hash }, "payer" => { type: :string },
        "requires" => { type: :list }, "enabled" => { type: :bool }, "order" => { type: :int }
      } },
      warehouse: { record: "warehouse", dsl: :warehouse, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "rooms" => { type: :refs }, "fee" => { type: :int, min: 0, max: MAX_AMOUNT },
        "currency" => { type: :id }, "capacity" => { type: :int, min: 1, max: 100_000 }, "requires" => { type: :list },
        "treasury" => { type: :string }, "order" => { type: :int }
      } },
      route: { record: "trade_route", dsl: :trade_route, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "from" => { type: :string }, "to" => { type: :string },
        "goods" => { type: :list }, "every" => { type: :int, min: 60, max: 86_400 * 30 }, "travel" => { type: :int, min: 1, max: 86_400 * 30 },
        "capacity" => { type: :int, min: 1, max: 100_000 }, "keep" => { type: :int, min: 0, max: 100_000 }, "risk" => { type: :string },
        "cost" => { type: :int, min: 0, max: MAX_AMOUNT }, "method" => { type: :string }, "margin" => { type: :string },
        "tolls" => { type: :ids }, "order" => { type: :int }
      } },
      # A toll: a fixed charge for entering rooms or passing exits
      # ("room:direction"), on foot and/or by vehicle, into a treasury.
      toll: { record: "toll", dsl: :toll, fields: {
        "name" => { type: :string }, "description" => { type: :text }, "rooms" => { type: :refs }, "exits" => { type: :list },
        "amount" => { type: :int, min: 1, max: MAX_AMOUNT }, "currency" => { type: :id },
        "per" => { type: :choice, in: %w[person vehicle both] }, "treasury" => { type: :string }, "exempt" => { type: :list },
        "npcs" => { type: :bool }, "enabled" => { type: :bool }, "order" => { type: :int }
      } },
      policy: { record: "economy_policy", dsl: nil, fields: {
        "default_currency" => { type: :id }, "history_segment" => { type: :int, min: 16, max: 5000 },
        "history_segments" => { type: :int, min: 2, max: 100_000 }, "archive_segments" => { type: :int, min: 0, max: 1_000_000 },
        "idempotency_segments" => { type: :int, min: 1, max: 1000 }, "account_history" => { type: :int, min: 0, max: 500 },
        "player_transfers" => { type: :bool }, "offline_transfers" => { type: :bool }, "issue_limits" => { type: :hash },
        "aggregate" => { type: :ids }, "remote_banking" => { type: :bool }, "notices" => { type: :int, min: 0, max: 50 },
        "exchange" => { type: :hash }, "physical" => { type: :hash }, "accounts_per_owner" => { type: :int, min: 1, max: 1000 },
        "pricing" => { type: :hash }, "trade" => { type: :hash }, "taxes" => { type: :ids }, "consumers" => { type: :bool },
        "markets" => { type: :hash }, "business" => { type: :hash }, "contracts" => { type: :hash },
        "production" => { type: :hash }, "logistics" => { type: :hash }
      } }
    }.freeze

    DEFAULT_POLICY = {
      "default_currency" => nil, "history_segment" => 200, "history_segments" => 500, "archive_segments" => 0,
      "idempotency_segments" => 20, "account_history" => 30, "player_transfers" => true, "offline_transfers" => true,
      "issue_limits" => {}, "aggregate" => %w[wage], "remote_banking" => false, "notices" => 10,
      "exchange" => { "spread" => "0" }, "physical" => { "overflow" => "room" }, "accounts_per_owner" => 20,
      "taxes" => [], "consumers" => true,
      # Dynamic prices (Economy::PriceIndex). A shop or region opts in with
      # pricing: dynamic; these are the defaults it can override.
      "pricing" => { "mode" => "fixed", "interval" => 600, "sensitivity" => "1/2", "max_move" => "1/20",
                     "min" => "1/2", "max" => "2", "reversion" => "1/10", "min_spread" => "0", "loop_window" => 3600 },
      # Marketplaces (Economy::Markets): defaults a marketplace overrides.
      "markets" => { "settle_interval" => 30, "durations" => { "min" => 600, "max" => 1_209_600, "default" => 86_400 },
                     "increment" => "5", "min_increment" => 1, "max_listings" => 20, "deliver" => "collect",
                     "cancel_with_bids" => false, "history" => 500, "max_commission" => "25", "snipe_extend" => 120 },
      # Player businesses (Economy::Businesses).
      "business" => { "create_cost" => 0, "create_currency" => nil, "upkeep" => 0, "max_per_player" => 3, "max_members" => 50,
                      "premises" => "flag", "kinds" => %w[store smithy tavern dealership garage factory warehouse transport bank auction_house],
                      "payroll_every" => 86_400, "treasury" => nil, "hire_npcs" => true,
                      # closing: the share an owner needs to close it; after how many payroll periods in a
                      # row without paying its upkeep or taxes it closes by itself (0: never)
                      "close_share" => 51, "close_unpaid" => 0,
                      # a player bank's loans are secured: the pledge is worth at least this percent of the loan
                      "collateral" => "100",
                      # what collateral a loan must keep as it is repaid: "loan" (all of it until repaid) or
                      # "outstanding" (in proportion to what is still owed; offers may choose)
                      "collateral_basis" => "loan",
                      # hours a secured loan may stay short of its collateral before it falls due (-1: only warn)
                      "margin_grace" => 24 },
      # Production facilities (Economy::Production).
      "production" => { "tick" => 30, "pay_costs" => true, "respect_storage" => true, "respect_materials" => true, "history" => 50 },
      # Freight, warehouses and trade routes (Economy::Logistics).
      "logistics" => { "tick" => 60, "max_hours" => 720, "insurance" => "5", "insurer" => nil, "insure_from_nothing" => false,
                       "on_late" => "forfeit", "on_lost" => "forfeit", "recover_goods" => true, "max_items" => 50, "history" => 200,
                       # tolls on foot and by vehicle; what caravans' goods cost to bring is the least a shop asks for them
                       "tolls" => true, "landed_costs" => true },
      # Contracts (Economy::Contracts).
      "contracts" => { "max_open" => 10, "max_hours" => 720, "posting_fee" => 0, "sweep_interval" => 60, "deliver" => "collect" },
      # Secure trading between players (Economy::Trades).
      "trade" => { "timeout" => 300, "invite_timeout" => 60, "max_items" => 20, "on_move" => "cancel",
                   "on_disconnect" => "cancel", "on_death" => "cancel", "fee" => {} }
    }.freeze

    # When taxes of each kind apply (a policy's "applies" narrows them):
    #   buy       a customer buys from a merchant (sales)
    #   sell      a merchant buys from a customer (sales, import, export)
    #   transfer  a payment between players (transaction)
    #   trade     a completed secure trade (transaction)
    #   wage      a wage paid (employment)
    #   interest  bank interest paid (banking)
    #   exchange  a currency exchange (exchange)
    TAX_APPLIES = {
      "sales" => %w[buy], "import" => %w[sell], "export" => %w[sell], "transaction" => %w[transfer trade],
      "employment" => %w[wage], "banking" => %w[interest], "exchange" => %w[exchange],
      "commission" => %w[commission], "business" => %w[business], "toll" => %w[toll]
    }.freeze

    KIND_BY_RECORD = KINDS.to_h { |k, v| [v[:record], k] }.freeze
    RECORD_TYPES = KINDS.to_h do |_k, v|
      fields = v[:fields].transform_values do |f|
        case f[:type]
        when :string, :choice then :string
        when :text then :text
        when :num then :num
        when :int then :int
        when :bool then :bool
        when :id then :id
        when :ids then :list
        when :refs then :refs
        when :hash then :hash
        else :json
        end
      end
      [v[:record], fields.merge("enabled" => :bool, "notes" => :text)]
    end.freeze

    DENOMINATION_KEYS = %w[name plural value item symbol order].freeze

    module_function

    def check_record(type, rec)
      kind = KIND_BY_RECORD[type] or return rec
      spec = KINDS[kind][:fields]
      rec.each do |k, v|
        next if %w[enabled notes].include?(k)

        f = spec[k] or next
        Gear.field(k, f, v)
      end
      rec
    end

    # An exact, bounded, non-negative rational from "2.5", "1/3", 7 or "0".
    # Percentages are given as such ("2.5" = 2.5%) and divided by callers.
    def rational(v, what, max: 1_000_000)
      r = case v
          when Integer then Rational(v)
          when Rational then v
          when Float then raise ValidationError, "#{what} must be exact (\"2.5\" or \"1/3\"), not a float" unless v.finite?

                          Rational(v.to_s)
          when String
            s = v.strip
            raise ValidationError, "#{what} must be a number like 2.5 or 1/3" unless s.match?(%r{\A\d{1,12}(\.\d{1,12})?(/\d{1,12})?\z})

            Rational(s)
          else raise ValidationError, "#{what} must be a number like 2.5 or 1/3"
          end
      raise ValidationError, "#{what} cannot be negative" if r.negative?
      raise ValidationError, "#{what} is too large (at most #{max})" if r > max

      r
    rescue ZeroDivisionError
      raise ValidationError, "#{what}: division by zero"
    end

    # An amount in smallest units: an Integer, 0..MAX_AMOUNT.
    def amount!(v, what = "amount")
      raise ValidationError, "#{what} must be a whole number of the currency's smallest unit" unless v.is_a?(Integer)
      raise ValidationError, "#{what} cannot be negative" if v.negative?
      raise ValidationError, "#{what} is too large" if v > MAX_AMOUNT

      v
    end

    PRICING_MODES = %w[fixed dynamic].freeze

    # Pricing settings as exact values: { "mode", "interval" (seconds),
    # "sensitivity", "max_move", "min", "max", "reversion", "min_spread"
    # (Rationals: sensitivity and moves are fractions, min/max price
    # factors), "loop_window" (seconds), "target" (stock, or nil) }.
    def pricing_settings(h, what)
      h ||= {}
      mode = (h["mode"] || "fixed").to_s
      raise ValidationError, "#{what}.mode must be fixed or dynamic" unless PRICING_MODES.include?(mode)

      out = { "mode" => mode, "interval" => (h["interval"] || 600).to_i.clamp(10, 86_400 * 30),
              "loop_window" => (h["loop_window"] || 3600).to_i.clamp(0, 86_400 * 30),
              "target" => h["target"]&.to_i }
      { "sensitivity" => 4, "max_move" => 1, "min" => 1, "max" => 100, "reversion" => 1, "min_spread" => 1 }.each do |k, max|
        out[k] = rational(h[k] || DEFAULT_POLICY.dig("pricing", k), "#{what}.#{k}", max: max)
      end
      raise ValidationError, "#{what}.min must be above 0" unless out["min"].positive?
      raise ValidationError, "#{what}.min is above max" if out["min"] > out["max"]
      raise ValidationError, "#{what}.max_move must be below 1" if out["max_move"] >= 1

      out
    end

    # A share of an amount at a percentage (Rational), rounded down: fees,
    # taxes and interest never create a fraction of the smallest unit.
    def percent_of(amount, pct) = (amount * pct / 100).floor
  end
end
