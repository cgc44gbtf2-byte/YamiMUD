# frozen_string_literal: true

module YamiMUD
  module Economy
    # Taxes (mixed into System).
    #
    # A tax_policy applies to events of its kind (TAX_APPLIES; "applies"
    # narrows them): sales when a customer buys from a merchant, import and
    # export when goods from one region are sold in another, transaction
    # on payments and trades between players, employment on wages, banking
    # on interest, exchange on currency exchange. The policies that apply
    # somewhere are the economy_policy's "taxes" (everywhere), those of the
    # region and of each of its parents, and those a policy source adds
    # (register_policy_source: the interface for factions, governments and
    # territory, none of which the engine defines).
    #
    # Revenue goes to the policy's treasury ("t:<id>", a ledger account) or,
    # with destroy: yes, out of the economy. A tax is collected in the same
    # transaction as what it taxes: both happen or neither does.
    #
    # Rates are exact percentages; amounts are rounded down, then "flat" is
    # added and "min"/"max" applied. "inclusive: yes" means the price
    # already contains the tax (the tax is the part of it above the net).
    module Taxes
      Tax = Struct.new(:id, :name, :kind, :amount, :to, :inclusive, :region, keyword_init: true) do
        def to_h = { "id" => id, "name" => name, "kind" => kind, "amount" => amount, "to" => to, "inclusive" => inclusive }
      end

      # A policy source adds taxes and price factors where it governs:
      #   register_policy_source(:factions) { |region| { "taxes" => ["guild_levy"], "prices" => { "*" => "11/10" } } }
      # The block is called with an economic region (or nil) and returns a
      # Hash or nil; tax ids must be defined tax policies.
      def register_policy_source(name, &blk)
        raise ArgumentError, "register_policy_source needs a block" unless blk

        policy_sources[name.to_s] = blk
      end

      def unregister_policy_source(name) = policy_sources.delete(name.to_s)
      def policy_sources = (@policy_sources ||= {})

      # (1.0.0) A block taking more than the region is also given the room
      # and the actor ({ |region, room, actor| ... }), for sources that
      # govern rooms rather than regions (territory). It may return a list
      # of policies, one per jurisdiction. A "treasury" in one receives its
      # taxes that name none of their own (with "override": true, all of
      # them). The same tax going to the same treasury is collected once;
      # to different treasuries (independent jurisdictions), once each.
      SourceOwner = Struct.new(:id, :treasury, :override, :jurisdiction) do
        def [](key) = key.to_s == "treasury" ? treasury : nil
      end

      def source_policies(region, room = nil, actor = nil)
        out = []
        policy_sources.each do |name, blk|
          h = YamiMUD.best_effort("economy policy source #{name}") { blk.parameters.size > 1 ? blk.call(region, room, actor) : blk.call(region) }
          (h.is_a?(Array) ? h : [h]).each { |x| out << x if x.is_a?(Hash) }
        end
        out
      end

      def treasury_id(name) = "t:#{name}"

      def treasury!(id)
        return id if @ledger.exist?(id)

        @ledger.open(id, kind: "treasury", name: "#{id.delete_prefix('t:').tr('_', ' ')} treasury", owner: "treasury:#{id.delete_prefix('t:')}")
        id
      end

      # The taxes owed for `applies` ("buy", "sell", "transfer", ...) on
      # `amount` of `cur` at `room`, by `actor`. `origin` (a region id) is
      # where goods came from: import and export taxes apply when it and
      # the place of sale differ. Returns a list of Tax.
      def taxes_for(applies, cur:, amount:, room: nil, actor: nil, proto: nil, item: nil, origin: nil, exempt: false)
        return [] if exempt || amount.to_i <= 0

        applies = applies.to_s
        region = room && @defs.region_of(room)
        here = @defs.region_chain(region)
        from = origin ? @defs.region_chain(@defs.region(origin)) : []
        candidates = [] # [tax def, owning region or nil]
        Array(policy("taxes")).each { |id| candidates << [@defs.tax(id), nil] }
        here.reverse_each { |r| Array(r["taxes"]).each { |id| candidates << [@defs.tax(id), r] } }
        source_policies(region, room, actor).each do |h|
          owner = if h["treasury"]
                    SourceOwner.new(h["jurisdiction"] || (region.respond_to?(:id) ? region.id : nil), h["treasury"].to_s, h["override"] == true, h["jurisdiction"])
                  else
                    region
                  end
          Array(h["taxes"]).each { |id| candidates << [@defs.tax(id), owner] }
        end
        if origin
          from.reverse_each do |r|
            Array(r["taxes"]).each { |id| candidates << [@defs.tax(id), r] if @defs.tax(id)&.[]("kind") == "export" }
          end
        end
        seen = {}
        seen_to = {}
        candidates.filter_map do |t, owner|
          next unless t

          to = tax_destination(t, owner)
          if owner.is_a?(SourceOwner)
            next if seen_to[[t.id, to]]
          else
            next if seen[t.id]

            seen[t.id] = true
          end
          seen_to[[t.id, to]] = true
          kind = t["kind"].to_s
          next unless (Array(t["applies"]).empty? ? TAX_APPLIES.fetch(kind, []) : Array(t["applies"])).include?(applies)
          next if !Array(t["currencies"]).empty? && !Array(t["currencies"]).include?(cur.to_s)
          next unless tax_category?(t, proto, item)

          case kind
          when "import" # goods from outside the region that levies it
            next unless origin && owner && !from.include?(owner)
          when "export" # goods leaving the region that levies it
            next unless origin && owner && from.include?(owner) && !here.include?(owner)
          end
          next if tax_exempt?(t, actor)

          n = tax_amount(t, amount)
          next unless n.positive?

          Tax.new(id: t.id, name: t.name, kind: kind, amount: n, to: to, inclusive: t["inclusive"] == true, region: owner&.id)
        end
      end

      # Where a tax's revenue goes: a source's treasury that overrides,
      # else the tax's own, else out of the economy (destroy), else its
      # owner's (a region's or a source's).
      def tax_destination(t, owner)
        if owner.is_a?(SourceOwner) && owner.override then treasury_id(owner.treasury)
        elsif t["treasury"] then treasury_id(t["treasury"])
        elsif t["destroy"] then nil
        elsif owner&.[]("treasury") then treasury_id(owner["treasury"])
        end
      end

      def tax_amount(t, amount)
        rate = Economy.rational(t["rate"] || "0", "rate", max: 100)
        n = if t["inclusive"]
              amount - (Rational(amount) * 100 / (100 + rate)).ceil
            else
              Economy.percent_of(amount, rate)
            end
        n = formula(:tax, n + t["flat"].to_i, t.id, amount).to_i
        n = [n, t["min"].to_i].max if t["min"]
        n = [n, t["max"].to_i].min if t["max"]
        n = [n, amount].min if t["inclusive"]
        n.clamp(0, MAX_AMOUNT)
      end

      def tax_category?(t, proto, item)
        cats = Array(t["categories"])
        return true if cats.empty?

        keys = price_keys(proto, item)
        cats.any? { |c| keys.include?(c.to_s) || keys.include?("category:#{c}") }
      end

      def tax_exempt?(t, actor)
        list = Array(t["exempt"])
        return false if list.empty? || actor.nil?

        list.any? { |req| unmet_requirement(actor, [req]).nil? }
      end

      # Taxes added on top of a price (exclusive ones) / contained in it.
      def added_tax(list) = list.reject(&:inclusive).sum(&:amount)

      # Pays every tax in `list` from `from` (inside an atomic block).
      def collect_taxes(list, from:, cur:, by: nil, meta: nil)
        list.each do |t|
          m = { "tax" => t.id, "kind" => t.kind }.merge(meta || {})
          if t.to
            treasury!(t.to)
            pay(from: from, to: t.to, cur: cur, amount: t.amount, type: "tax", by: by, fee: false, meta: m)
          else
            destroy(from: from, cur: cur, amount: t.amount, sink: "tax:#{t.id}", by: by, meta: m)
          end
          @stats[:taxes] += 1
        end
      end

      def describe_taxes(list, cur)
        list.map { |t| "#{t.name} #{fmt(cur, t.amount)}#{' incl.' if t.inclusive}" }.join(", ")
      end
    end
  end
end
