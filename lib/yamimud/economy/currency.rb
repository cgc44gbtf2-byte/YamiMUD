# frozen_string_literal: true

module YamiMUD
  module Economy
    # A currency in force: formatting, parsing and its rules. Amounts are
    # Integers of the smallest unit. Built by the Registry from a definition,
    # or implicitly for an id content uses without defining it.
    class Currency
      Denom = Struct.new(:id, :name, :plural, :value, :item, :symbol, keyword_init: true)

      attr_reader :id, :name, :plural, :symbol, :aliases, :decimals, :denoms, :representation, :min_transfer,
                  :max_balance, :value, :regions, :transfer, :issue, :fee, :exchange, :authority, :unit, :units,
                  :description

      def self.implicit(id) = new(id.to_s, {}, implicit: true)

      def initialize(id, data, implicit: false)
        @id = -id.to_s
        @implicit = implicit
        word = id.to_s.tr("_", " ")
        @name = data["name"] || word
        @plural = data["plural"] || (data["name"] ? "#{data['name']}s" : word)
        @plural = @name if implicit # "coins" stays "coins"
        @symbol = data["symbol"]
        @aliases = Array(data["aliases"]).freeze
        @decimals = data["decimals"].to_i
        @unit = data["unit"] || (@decimals.positive? ? nil : @name)
        @units = data["units"] || @unit
        @denoms = (data["denominations"] || {}).map do |did, d|
          Denom.new(id: did.to_s, name: d["name"] || did.to_s.tr("_", " "), plural: d["plural"] || "#{d['name'] || did}s",
                    value: d["value"].to_i, item: d["item"], symbol: d["symbol"]).freeze
        end.sort_by { |d| -d.value }.freeze
        @representation = data["representation"] || "counter"
        @min_transfer = (data["min_transfer"] || 1).to_i
        @max_balance = (data["max_balance"] || MAX_AMOUNT).to_i
        @value = Economy.rational(data["value"] || "1", "#{id}.value")
        @regions = Array(data["regions"]).freeze
        @transfer = (data["transfer"] || {}).freeze
        @issue = (data["issue"] || {}).freeze
        @fee = (data["fee"] || {}).freeze
        @exchange = (data["exchange"] || {}).transform_values { |r| Economy.rational(r, "#{id}.exchange") }.freeze
        @authority = data["authority"]
        @description = data["description"]
        @by_item = @denoms.select(&:item).to_h { |d| [d.item, d] }.freeze
        @words = ([@id, @name, @plural, @symbol, *@aliases].compact.map(&:downcase) +
                  @denoms.flat_map { |d| [d.id, d.name, d.plural, d.symbol].compact.map(&:downcase) }).uniq.freeze
        freeze
      end

      def implicit? = @implicit
      def counter? = @representation == "counter"
      def digital? = @representation == "digital"
      def physical? = @representation == "physical"
      def hybrid? = @representation == "hybrid"
      # Coins and notes exist as items.
      def coins? = (physical? || hybrid?) && !@by_item.empty?
      # Money carried outside items (the purse; digital: a personal account).
      def account_carried? = !physical? || @by_item.empty?

      def denom_for_item(proto_id) = @by_item[proto_id]
      def coin_items = @by_item.keys
      def words = @words

      # -- formatting --------------------------------------------------------

      def format(n, short: false)
        n = n.to_i
        neg = n.negative?
        n = n.abs
        s = if !@denoms.empty?
              parts = []
              left = n
              @denoms.each do |d|
                next if d.value <= 0

                k = left / d.value
                next if k.zero?

                parts << (short && d.symbol ? "#{k}#{d.symbol}" : "#{k} #{k == 1 ? d.name : d.plural}")
                left -= k * d.value
              end
              parts << (short ? left.to_s : "#{left} #{left == 1 ? (@unit || 'unit') : (@units || 'units')}") if left.positive?
              parts.empty? ? "0 #{@denoms.last&.plural || @plural}" : parts.join(short ? " " : ", ")
            elsif @decimals.positive?
              whole, frac = n.divmod(10**@decimals)
              num = "#{whole}.#{frac.to_s.rjust(@decimals, '0')}"
              @symbol && short ? "#{@symbol}#{num}" : "#{num} #{@plural}"
            else
              @symbol && short ? "#{@symbol}#{n}" : "#{n} #{n == 1 ? @name : @plural}"
            end
        neg ? "-#{s}" : s
      end

      # -- parsing -------------------------------------------------------------

      # The amount in `text` ("3 gold 2 silver", "3g2s", "12.50", "$12.50",
      # "1200"), or nil. Words naming the currency itself are ignored.
      def parse(text)
        s = text.to_s.downcase.strip
        return nil if s.empty?

        own = [@id, @name, @plural, *@aliases].compact.map(&:downcase)
        own.sort_by { |w| -w.size }.each { |w| s = s.gsub(/(?<![a-z])#{Regexp.escape(w)}(?![a-z])/, " ") }
        s = s.delete(@symbol.downcase) if @symbol && @symbol.size.positive?
        s = s.strip
        return nil if s.empty?

        if s.match?(/\A\d{1,16}(\.\d+)?\z/)
          return plain(s)
        end

        total = 0
        matched = false
        s.scan(/(\d{1,16})\s*([a-z][a-z_ ]*?)(?=\s*\d|\s*,|\s*and\b|\s*\z)/) do |num, word|
          d = denom_word(word.strip) or return nil
          total += num.to_i * d.value
          matched = true
        end
        return nil unless matched

        rest = s.gsub(/(\d{1,16})\s*([a-z][a-z_ ]*?)(?=\s*\d|\s*,|\s*and\b|\s*\z)/, "").gsub(/[,\s]|and/, "")
        rest.empty? && total <= MAX_AMOUNT ? total : nil
      end

      def plain(s)
        if s.include?(".")
          whole, frac = s.split(".")
          return nil if @decimals.zero? || frac.size > @decimals

          v = (whole.to_i * (10**@decimals)) + frac.ljust(@decimals, "0").to_i
        else
          v = s.to_i * (10**@decimals)
        end
        v <= MAX_AMOUNT ? v : nil
      end

      def denom_word(w)
        @denoms.find { |d| [d.id, d.name, d.plural, d.symbol].compact.map(&:downcase).include?(w) }
      end

      def to_h
        { "id" => @id, "name" => @name, "plural" => @plural, "symbol" => @symbol, "decimals" => @decimals,
          "representation" => @representation, "implicit" => @implicit,
          "denominations" => @denoms.map { |d| { "id" => d.id, "name" => d.name, "value" => d.value, "item" => d.item } } }.compact
      end
    end
  end
end
