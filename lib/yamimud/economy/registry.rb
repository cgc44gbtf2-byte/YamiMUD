# frozen_string_literal: true

module YamiMUD
  module Economy
    # The merged, validated economic definitions in force: content packs'
    # declarations (define / configure / remove, in game.content_packs
    # order), then builders' global records on top (enabled: false removes).
    # Immutable and versioned; invalid definitions are left out and reported
    # in #problems. Currencies content uses without defining are implicit.
    class Registry
      @versions = 0
      class << self
        def next_version = (@versions += 1)
        def build(ops, records = {}, hooks: {}) = new(ops, records, hooks)
        def empty = new([], {}, {})
      end

      ORDER = %i[currency tax region bank market facility warehouse route toll].freeze

      attr_reader :version, :problems, :overridden, :hooks, :policy

      def initialize(ops, records, hooks)
        @problems = []
        @overridden = {}
        raw = KINDS.keys.to_h { |k| [k, {}] }
        policy = {}
        @origins = {} # (1.0.11) kind => {id => the pack that defined it}
        ops.each do |pack, (kind, verb, id, attrs)|
          (@origins[kind] ||= {})[id.to_s] = pack if verb == :define
          next unless KINDS.key?(kind)

          if kind == :policy
            policy = policy.merge(attrs)
            next
          end
          apply_op(raw[kind], kind, verb, id, attrs, pack)
        end
        (records || {}).each do |type, recs|
          kind = KIND_BY_RECORD[type] or next
          next unless recs.is_a?(Hash)

          if kind == :policy
            policy = policy.merge((recs["default"] || {}).except("enabled", "notes"))
            next
          end
          recs.each { |id, data| apply_record(raw[kind], kind, id.to_s, data) }
        end
        @defs = {}
        @currencies = {}
        ORDER.each { |kind| @defs[kind] = build_all(raw[kind], kind) }
        @policy = build_policy(policy)
        @hooks = hooks.freeze
        @implicit = {} # (filled on use; the registry itself is frozen)
        @by_coin = @currencies.values.flat_map { |c| c.coin_items.map { |i| [i, c] } }.to_h.freeze
        @words = {}
        @currencies.each_value { |c| c.words.each { |w| @words[w] ||= c } }
        @words.freeze
        @rooms = {}
        @defs[:bank].each_value { |b| Array(b["rooms"]).each { |r| (@rooms[r] ||= []) << b } }
        @rooms.freeze
        @region_of_area = {}
        @region_of_zone = {}
        @region_of_room = {}
        @defs[:region].each_value do |r|
          Array(r["areas"]).each { |a| @region_of_area[a] ||= r }
          Array(r["zones"]).each { |z| @region_of_zone[z] ||= r }
          Array(r["rooms"]).each { |x| @region_of_room[x] ||= r }
        end
        [@region_of_area, @region_of_zone, @region_of_room].each(&:freeze)
        @version = self.class.next_version
        @empty = @defs.values.all?(&:empty?)
        freeze
      end

      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def get(kind, id) = id && @defs.fetch(kind)[id.to_s]
      def ids(kind) = @defs.fetch(kind).keys
      def bank(id) = get(:bank, id)
      def region(id) = get(:region, id)
      def tax(id) = get(:tax, id)
      def market(id) = get(:market, id)
      def facility(id) = get(:facility, id)
      def warehouse(id) = get(:warehouse, id)
      def route(id) = get(:route, id)
      def toll(id) = get(:toll, id)
      def banks_in(room_id) = @rooms[room_id.to_s] || []

      # A currency in force: defined, or implicit (whole units, the purse).
      def currency(id)
        return nil if id.nil? || id.to_s.empty?

        @currencies[id.to_s] || @implicit[id.to_s] ||= Currency.implicit(id.to_s)
      end

      def defined_currency?(id) = @currencies.key?(id.to_s)
      def currencies = @currencies.values
      def currency_for_coin(proto_id) = @by_coin[proto_id]
      def coin?(proto_id) = @by_coin.key?(proto_id)

      # A word naming a currency or one of its denominations ("gold", "gp", "credits").
      def currency_word(w) = @words[w.to_s.downcase]

      # [currency, amount] from text such as "3 gold 2 silver", "12.50
      # credits", "$5" or "100" (the default currency), or nil.
      def parse_money(text, default:)
        s = text.to_s.downcase.strip
        return nil if s.empty?

        cur = nil
        s.scan(/[a-z$€£¥₵¤][a-z_]*/) do |w|
          c = @words[w] || @words[w.delete_suffix('s')]
          next unless c

          return nil if cur && !cur.equal?(c) # two currencies in one amount
          cur = c
        end
        cur ||= @currencies.values.find { |c| c.symbol && s.include?(c.symbol.downcase) }
        cur ||= currency(default)
        return nil unless cur

        n = cur.parse(s)
        n && [cur, n]
      end

      # Smallest units of `to` one smallest unit of `from` is worth
      # (exact). Region exchange values override currency values.
      def rate(from, to, region: nil)
        a = currency(from)
        b = currency(to)
        return Rational(1) if a.id == b.id
        return a.exchange[b.id] if a.exchange.key?(b.id)
        return 1 / b.exchange[a.id] if b.exchange[a.id]&.positive?

        va = region_value(region, a)
        vb = region_value(region, b)
        vb.positive? ? va / vb : Rational(0)
      end

      def region_value(region, cur)
        r = region
        while r
          v = r.dig("exchange", cur.id)
          return Economy.rational(v, "exchange") if v

          r = r["parent"] && @defs[:region][r["parent"]]
        end
        cur.value
      end

      # The innermost economic region of a room (room, then area, then zone).
      def region_of(room)
        return nil unless room

        @region_of_room[room.id] || (room.area && (@region_of_area[room.area.key] ||
                                                   (room.area.respond_to?(:zone) && room.area.zone && @region_of_zone[room.area.zone])))
      end

      # A region and its parents, innermost first.
      def region_chain(region)
        out = []
        r = region
        while r && out.size < 16
          out << r
          r = r["parent"] && @defs[:region][r["parent"]]
        end
        out
      end

      # (1.0.11) Content::Names: exact ids, namespaced ids (pack:id),
      # names; across packs the current context's, else Ambiguous.
      def find(kind, word)
        Content::Names.pick(@defs.fetch(kind), word, origins: origins_of(kind), what: kind.to_s)
      end

      def origin(kind, id) = origins_of(kind)[id.to_s]
      def origins_of(kind) = (@origins ||= {})[kind] || {}
      # Every kind with its definitions and their packs (content validation).
      def named_kinds = @defs.keys.to_h { |k| [k, [@defs.fetch(k), origins_of(k)]] }

      def to_h
        { "version" => @version, "policy" => @policy, "problems" => @problems, "overridden" => @overridden,
          "currencies" => @currencies.values.map(&:to_h) }
          .merge(ORDER.reject { |k| k == :currency }.to_h { |k| [KINDS[k][:record], @defs[k].values.map(&:to_h)] })
      end

      private

      def apply_op(table, kind, verb, id, attrs, pack)
        name = "#{KINDS[kind][:record]} #{id}"
        case verb
        when :define
          if table.key?(id)
            @problems << "#{name}: already defined by #{table[id]['origin']} (configure it instead)"
          else
            table[id] = attrs.merge("origin" => pack)
          end
        when :configure
          if table.key?(id)
            table[id] = table[id].merge(attrs).merge("origin" => "#{table[id]['origin']}+#{pack}")
          else
            @problems << "#{name}: configured by #{pack} but not defined (packs load in game.content_packs order)"
          end
        when :remove
          @problems << "#{name}: removed by #{pack} but not defined" unless table.delete(id)
        end
      end

      def apply_record(table, kind, id, data)
        return unless data.is_a?(Hash)

        key = "#{KINDS[kind][:record]}:#{id}"
        if data["enabled"] == false
          @overridden[key] = "removed" if table.delete(id)
          return
        end
        @overridden[key] = table.key?(id) ? "changed" : "added"
        table[id] = (table[id] || {}).merge(data.except("enabled", "notes"))
                                     .merge("origin" => table.key?(id) ? "#{table[id]['origin']}+studio" : "studio")
      end

      def build_all(table, kind)
        out = {}
        @defs[kind] = out
        spec = KINDS[kind][:fields]
        table.each do |id, attrs|
          Gear.id!(id, "id")
          data = {}
          attrs.each do |k, v|
            next if k == "origin"

            f = spec[k] or raise ValidationError, "unknown field #{k} (fields: #{spec.keys.join(', ')})"
            val = Gear.field(k, f, v)
            data[k] = val unless val.nil?
          end
          send(:"check_#{kind}", id, data)
          out[id] = Def.new(kind, id, data, attrs["origin"])
          @currencies[id] = Currency.new(id, data) if kind == :currency
        rescue ValidationError => e
          @problems << "#{KINDS[kind][:record]} #{id}: #{e.message}"
        end
        out.sort_by { |id, d| [d["order"] || 0, id] }.to_h.freeze
      end

      def build_policy(attrs)
        out = DEFAULT_POLICY.dup
        spec = KINDS[:policy][:fields]
        attrs.each do |k, v|
          f = spec[k.to_s]
          unless f
            @problems << "economy_policy: unknown field #{k}"
            next
          end
          val = Gear.field(k.to_s, f, v)
          val = DEFAULT_POLICY[k.to_s].merge(val.transform_keys(&:to_s)) if %w[pricing trade markets business contracts production logistics].include?(k.to_s) && val.is_a?(Hash)
          out[k.to_s] = val
        rescue ValidationError => e
          @problems << "economy_policy: #{e.message}"
        end
        begin
          Economy.pricing_settings(out["pricing"], "economy_policy.pricing")
          Array(out["taxes"]).each { |t| @problems << "economy_policy.taxes: unknown tax_policy #{t}" unless @defs[:tax].key?(t.to_s) }
        rescue ValidationError => e
          @problems << e.message
          out = out.merge("pricing" => DEFAULT_POLICY["pricing"])
        end
        (out["issue_limits"] || {}).each do |src, lim|
          @problems << "economy_policy.issue_limits.#{src} must be {currency: amount per hour}" unless lim.is_a?(Hash) && lim.values.all? { |x| x.is_a?(Integer) && x >= 0 }
        end
        begin
          Economy.rational(out.dig("exchange", "spread") || "0", "economy_policy.exchange.spread", max: 100)
        rescue ValidationError => e
          @problems << e.message
          out = out.merge("exchange" => { "spread" => "0" })
        end
        Gear.deep_freeze(out)
      end

      # -- per-kind checks ----------------------------------------------------------

      def check_currency(id, data)
        seen = {}
        (data["denominations"] || {}).each do |did, d|
          Gear.id!(did, "denomination id")
          raise ValidationError, "denominations.#{did} must be an object" unless d.is_a?(Hash)

          bad = d.keys - DENOMINATION_KEYS
          raise ValidationError, "denominations.#{did}: unknown fields #{bad.join(', ')} (fields: #{DENOMINATION_KEYS.join(', ')})" unless bad.empty?

          v = d["value"]
          raise ValidationError, "denominations.#{did}.value must be a whole number of smallest units (>= 1)" unless v.is_a?(Integer) && v.between?(1, MAX_AMOUNT)
          raise ValidationError, "denominations #{seen[v]} and #{did} have the same value" if seen[v]

          seen[v] = did
          raise ValidationError, "denominations.#{did}.item must be an id like area:key" if d["item"] && !ID.ref?(d["item"].to_s)
        end
        if !seen.empty? && !seen.key?(1) && %w[physical hybrid].include?(data["representation"])
          raise ValidationError, "physical denominations need one worth 1 (the smallest unit), so any amount can be paid exactly"
        end
        if data["decimals"].to_i.positive? && !seen.empty?
          raise ValidationError, "use decimals or denominations, not both"
        end
        Economy.rational(data["value"], "value", max: 10**12) if data["value"]
        raise ValidationError, "value must be above 0" if data["value"] && Economy.rational(data["value"], "value").zero?

        (data["exchange"] || {}).each do |c, r|
          Gear.id!(c, "exchange currency")
          raise ValidationError, "exchange.#{c} must be above 0" if Economy.rational(r, "exchange.#{c}", max: 10**12).zero?
        end
        fee = data["fee"] || {}
        Economy.rational(fee["percent"], "fee.percent", max: 100) if fee["percent"]
        raise ValidationError, "fee.flat must be a whole number" if fee["flat"] && !fee["flat"].is_a?(Integer)

        issue = data["issue"] || {}
        %w[max_supply per_hour].each do |k|
          raise ValidationError, "issue.#{k} must be a whole number" if issue[k] && !(issue[k].is_a?(Integer) && issue[k] >= 0)
        end
        Array(data["aliases"]).each { |a| raise ValidationError, "alias #{a} is the id of another use" if a == id }
      end

      def check_tax(_id, data)
        Economy.rational(data["rate"] || "0", "rate", max: 100)
        kinds = TAX_APPLIES.values.flatten.uniq
        Array(data["applies"]).each { |a| raise ValidationError, "applies: #{a} is not one of #{kinds.join(', ')}" unless kinds.include?(a.to_s) }
        raise ValidationError, "min is above max" if data["min"] && data["max"] && data["min"] > data["max"]
        raise ValidationError, "say treasury: or destroy: yes (where the tax goes)" if data["treasury"].nil? && !data["destroy"]
      end

      def check_region(id, data)
        Economy.rational(data["price"], "price", max: 1000) if data["price"]
        Economy.pricing_settings(DEFAULT_POLICY["pricing"].merge(data["pricing"] || {}), "pricing") if data["pricing"]
        (data["prices"] || {}).each { |k, v| Economy.rational(v, "prices.#{k}", max: 1000) }
        (data["exchange"] || {}).each do |c, v|
          raise ValidationError, "exchange.#{c} must be above 0" if Economy.rational(v, "exchange.#{c}", max: 10**12).zero?
        end
        Array(data["taxes"]).each { |t| raise ValidationError, "taxes: unknown tax_policy #{t}" unless @defs[:tax].key?(t) }
        p = data["parent"]
        return unless p

        raise ValidationError, "parent: unknown economic_region #{p} (define parents first)" unless @defs[:region].key?(p)

        seen = [id]
        r = @defs[:region][p]
        while r
          raise ValidationError, "parent: regions form a cycle" if seen.include?(r.id)

          seen << r.id
          r = r["parent"] && @defs[:region][r["parent"]]
        end
      end

      def check_market(_id, data)
        %w[listing_fee commission increment].each { |k| Economy.rational(data[k], k, max: 100) if data[k] }
        raise ValidationError, "regional marketplaces need a region" if data["scope"] == "regional" && !data["region"]
        raise ValidationError, "region: unknown economic_region #{data['region']}" if data["region"] && !@defs[:region].key?(data["region"])
        raise ValidationError, "local marketplaces need rooms" if (data["scope"] || "local") == "local" && Array(data["rooms"]).empty?

        Array(data["kinds"]).each { |k| raise ValidationError, "kinds: #{k} is not one of #{LISTING_KINDS.join(', ')}" unless LISTING_KINDS.include?(k) }
        (data["durations"] || {}).each { |k, v| raise ValidationError, "durations.#{k} must be seconds" unless v.is_a?(Integer) && v.positive? }
      end

      def check_facility(_id, data)
        raise ValidationError, "say where it is (room:)" unless data["room"]
        raise ValidationError, "say what it makes (recipes: or blueprint:)" if Array(data["recipes"]).empty? && !data["blueprint"]

        c = data["cost"] || {}
        raise ValidationError, "cost: { amount:, currency: }" unless c.empty? || (c["amount"].is_a?(Integer) && c["amount"] >= 0)
      end

      def check_warehouse(_id, data)
        raise ValidationError, "a warehouse needs rooms" if Array(data["rooms"]).empty?
      end

      def check_route(_id, data)
        raise ValidationError, "from: and to: are shop keys" unless data["from"] && data["to"]
        raise ValidationError, "say what it carries (goods:)" if Array(data["goods"]).empty?

        Economy.rational(data["risk"], "risk (percent)", max: 100) if data["risk"]
        Economy.rational(data["margin"], "margin (percent)", max: 1000) if data["margin"]
      end

      def check_toll(_id, data)
        raise ValidationError, "a toll needs rooms or exits (\"room:direction\")" if Array(data["rooms"]).empty? && Array(data["exits"]).empty?
        raise ValidationError, "a toll needs an amount" unless data["amount"].to_i.positive?

        Array(data["exits"]).each do |e|
          raise ValidationError, "exits: #{e} should be \"area:room:direction\"" unless e.to_s.count(":") >= 2
        end
      end

      def check_bank(_id, data)
        Economy.rational(data["interest"], "interest (percent per year)", max: 100) if data["interest"]
        Economy.rational(data["deposit_fee"], "deposit_fee", max: 100) if data["deposit_fee"]
        Economy.rational(data["spread"], "spread", max: 100) if data["spread"]
        Array(data["kinds"]).each do |k|
          raise ValidationError, "kinds: #{k} is not one of personal joint merchant business" unless %w[personal joint merchant business].include?(k)
        end
        fee = data["fee"] || {}
        raise ValidationError, "fee.amount must be a whole number" if fee["amount"] && !fee["amount"].is_a?(Integer)
        raise ValidationError, "fee.every must be seconds (>= 3600)" if fee["every"] && !(fee["every"].is_a?(Numeric) && fee["every"] >= 3600)

        (data["withdraw_limit"] || {}).each { |c, n| raise ValidationError, "withdraw_limit.#{c} must be a whole number" unless n.is_a?(Integer) && n >= 0 }
        Vehicles.check_requirements!(data["requires"], "requires") if data["requires"]
        raise ValidationError, "region: unknown economic_region #{data['region']}" if data["region"] && !@defs[:region].key?(data["region"])
      end
    end
  end
end
