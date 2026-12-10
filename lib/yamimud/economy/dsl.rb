# frozen_string_literal: true

module YamiMUD
  module Economy
    # Content-pack DSL for the economy (mixed into Content::PackContext).
    # Every definition kind has a declaring method, configure_<kind> and
    # remove_<kind>:
    #
    #   currency :crowns, name: "crown", plural: "crowns", representation: :physical do
    #     denomination :gold, name: "gold crown", value: 100, item: "mint:gold_crown", symbol: "g"
    #     denomination :silver, name: "silver penny", value: 10, item: "mint:silver_penny", symbol: "s"
    #     denomination :copper, name: "copper bit", value: 1, item: "mint:copper_bit", symbol: "c"
    #     exchange :credits, "3"         # one copper bit buys 3 credit cents
    #   end
    #   currency :credits, name: "credit", decimals: 2, symbol: "₵", representation: :digital
    #   bank :guild_bank, rooms: %w[town:bank], currencies: %w[crowns], interest: "1.5",
    #        withdraw_limit: { crowns: 100_000 }, exchange: true, spread: "2"
    #   tax_policy :market_tax, kind: :sales, rate: "5", treasury: "crown"
    #   economic_region :kingdom, scale: :kingdom, areas: %w[town], currency: :crowns, taxes: %w[market_tax]
    #   economy_policy account_history: 50, issue_limits: { quest: { crowns: 100_000 } }
    #
    # Hooks (trusted pack Ruby; they cannot skip validation or the ledger):
    #   economy_formula(:price) { |price, item_or_proto, actor, shop, api| price }
    #   economy_formula(:interest) { |rate, account, bank, api| rate }
    #   economy_requirement(:license) { |actor, value, op, number, api| true | false | "reason" }
    #   on_economy_event(:transaction) { |e| ... }
    module PackDSL
      class EconomyBuilder
        attr_reader :attrs

        def initialize = @attrs = {}

        def denomination(id, **spec)
          (@attrs["denominations"] ||= {})[id.to_s] = Gear.json_value(spec, "denomination")
        end

        def exchange(cur, rate) = (@attrs["exchange"] ||= {})[cur.to_s] = rate.to_s
        def price(key, factor) = (@attrs["prices"] ||= {})[key.to_s] = factor.to_s

        def method_missing(name, *args, **kw)
          return super if name.end_with?("=", "?", "!")

          value = if !kw.empty? && args.empty? then kw
                  elsif args.size == 1 && kw.empty? then args.first
                  else return super
                  end
          @attrs[name.to_s] = Gear.json_value(value, name.to_s)
        end

        def respond_to_missing?(_name, _private = false) = true
      end

      # (production: units made per run; freight: a shipment's fee; extension
      # points for skills, expertise and efficiency in later milestones)
      FORMULAS = %i[price sell_price interest fee tax exchange haggle production freight].freeze

      def economy_ops = (@economy_ops ||= [])
      def economy_hooks = (@economy_hooks ||= { formulas: FORMULAS.to_h { |k| [k, []] }, requirements: {} })

      KINDS.each do |kind, spec|
        dsl = spec[:dsl] or next

        define_method(dsl) { |id, **attrs, &block| economy_op(kind, :define, id, attrs, block) }
        define_method(:"configure_#{dsl}") { |id, **attrs, &block| economy_op(kind, :configure, id, attrs, block) }
        define_method(:"remove_#{dsl}") { |id| economy_op(kind, :remove, id, {}, nil) }
      end

      def economy_policy(**attrs) = economy_ops << [:policy, :configure, nil, Gear.json_value(attrs, "economy_policy").freeze]

      def economy_formula(stage, &block)
        raise ContentError, "#{pack_name}: economy_formula needs a block" unless block
        raise ContentError, "#{pack_name}: economy_formula stages are #{FORMULAS.join(', ')}" unless FORMULAS.include?(stage.to_sym)

        economy_hooks[:formulas][stage.to_sym] << block
      end

      # Answers requirements of a kind ("license:merchant", "skill:trade>=3").
      def economy_requirement(kind, &block)
        raise ContentError, "#{pack_name}: economy_requirement needs a block" unless block

        economy_hooks[:requirements][Gear.id!(kind, "requirement kind")] = block
      end

      def on_economy_event(name, priority: 0, &block) = on(:"economy_#{name}", priority: priority, &block)

      private

      def economy_op(kind, verb, id, attrs, block)
        a = Gear.json_value(stringify_symbols(attrs), kind.to_s)
        if block
          b = EconomyBuilder.new
          b.instance_eval(&block)
          a = a.merge(b.attrs)
        end
        economy_ops << [kind, verb, Gear.id!(id, "#{kind} id"), a.freeze]
      rescue ValidationError => e
        raise ContentError, "#{pack_name}: #{KINDS[kind][:record]} #{id}: #{e.message}"
      end

      # Symbols are convenient in the DSL (representation: :physical).
      def stringify_symbols(v)
        case v
        when Hash then v.to_h { |k, x| [k, stringify_symbols(x)] }
        when Array then v.map { |x| stringify_symbols(x) }
        when Symbol then v.to_s
        else v
        end
      end
    end
  end
end
