# frozen_string_literal: true

module YamiMUD
  module RPG
    # The merged, validated definitions in force: content packs' declarations
    # applied in pack order (define, configure, remove), then the builders'
    # global records on top. Immutable once built; every build has a new
    # version, which is what caches compare against.
    class Registry
      KINDS = %i[statistic category ladder modifier stacking].freeze
      RECORD_KIND = { "statistic" => :statistic, "stat_category" => :category, "rank_ladder" => :ladder,
                      "stat_modifier" => :modifier, "stacking_policy" => :stacking }.freeze
      KIND_NAME = { statistic: "statistic", category: "stat_category", ladder: "rank_ladder",
                    modifier: "stat_modifier", stacking: "stacking_policy" }.freeze
      @versions = 0

      class << self
        def next_version = (@versions += 1)

        # ops: [[pack, [kind, verb, id, attrs]], ...] in pack order.
        # records: the global records hash ({type => {id => data}}).
        def build(ops, records = {}, hooks: {})
          new(ops, records, hooks)
        end

        def empty = new([], {}, {})
      end

      attr_reader :stats, :categories, :ladders, :modifiers, :stacking, :policy, :sources, :hooks, :version,
                  :problems, :overridden

      def initialize(ops, records, hooks)
        @problems = []
        @overridden = {} # "kind:id" => what the studio changed
        raw = KINDS.to_h { |k| [k, {}] }
        policy = DEFAULT_POLICY.dup
        policy_origin = "engine"
        sources = SOURCE_CATEGORIES.to_h { |c| [c, "engine"] }
        ops.each do |pack, (kind, verb, id, attrs)|
          case kind
          when :policy
            policy.merge!(attrs)
            policy_origin = pack
          when :source
            sources[id] = pack
          when :enable
            nil
          else
            apply_op(raw[kind], kind, verb, id, attrs, pack)
          end
        end
        (records || {}).each do |type, recs|
          next unless recs.is_a?(Hash)

          if type == "stat_policy"
            (recs["default"] || {}).each { |k, v| policy[k] = v }
            policy_origin = "studio" if recs["default"]
            next
          end
          kind = RECORD_KIND[type] or next
          recs.each { |id, data| apply_record(raw[kind], kind, id.to_s, data) }
        end
        @policy = build_policy(policy, policy_origin)
        @sources = sources.freeze
        @stacking = build_all(raw[:stacking], :stacking, BUILTIN_STACKING)
        @categories = build_all(raw[:category], :category)
        @ladders = build_all(raw[:ladder], :ladder)
        @stats = build_all(raw[:statistic], :statistic)
        @modifiers = build_all(raw[:modifier], :modifier)
        @hooks = hooks.freeze
        @version = self.class.next_version
        freeze
      end

      def empty? = @stats.empty?
      def stat(id) = @stats[id.to_s]
      def stat_ids = @stats.keys
      def ladder_for(stat) = stat&.ranks && @ladders[stat.ranks]
      def ok? = @problems.empty?

      # Resolves a name, abbreviation or id ("STR", "strength", "str") to a statistic.
      def find(word)
        w = word.to_s.downcase.strip
        return nil if w.empty?

        @stats[w] || @stats.values.find { |s| s.abbrev.downcase == w || s.name.downcase == w } ||
          @stats.values.find { |s| s.name.downcase.start_with?(w) || s.id.start_with?(w) }
      end

      def to_h
        { "version" => @version, "policy" => @policy.to_h, "sources" => @sources.keys,
          "categories" => @categories.values.map(&:to_h), "ladders" => @ladders.values.map(&:to_h),
          "statistics" => @stats.values.map(&:to_h), "modifiers" => @modifiers.values.map(&:to_h),
          "stacking" => @stacking.values.map(&:to_h), "problems" => @problems, "overridden" => @overridden }
      end

      private

      def apply_op(table, kind, verb, id, attrs, pack)
        name = "#{KIND_NAME[kind]} #{id}"
        case verb
        when :define
          if table.key?(id)
            @problems << "#{name}: already defined by #{table[id]['origin']} (use configure_#{KIND_NAME[kind]} to change it)"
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

        key = "#{KIND_NAME[kind]}:#{id}"
        if data["enabled"] == false
          @overridden[key] = "removed" if table.delete(id)
          return
        end
        attrs = data.except("enabled", "notes")
        if kind == :ladder && attrs["thresholds"].is_a?(Hash)
          attrs["thresholds"] = attrs["thresholds"].map { |n, v| [n.to_s, v] }
        end
        @overridden[key] = table.key?(id) ? "changed" : "added"
        table[id] = (table[id] || {}).merge(attrs).merge("origin" => table.key?(id) ? "#{table[id]['origin']}+studio" : "studio")
      end

      def build_all(table, kind, builtin = {})
        out = {}
        builtin.each { |id, attrs| out[id] = send(:"build_#{kind}", id, attrs.merge("origin" => "engine"), out.size) }
        table.each_with_index do |(id, attrs), i|
          out[id] = send(:"build_#{kind}", id, attrs, i + builtin.size)
        rescue ValidationError => e
          @problems << "#{KIND_NAME[kind]} #{id}: #{e.message}"
        end
        kind == :statistic || kind == :category ? out.sort_by { |_, d| [d.order, d.id] }.to_h.freeze : out.freeze
      end

      def build_policy(h, origin)
        order = Array(h["order"]).map(&:to_s)
        unless order.sort == OPS.sort
          @problems << "stat_policy: order must list each of #{OPS.join(', ')} once"
          order = OPS
        end
        pick = lambda do |key, list|
          v = h[key].to_s
          next v if list.include?(v)

          @problems << "stat_policy: #{key} must be one of #{list.join(', ')}"
          DEFAULT_POLICY[key]
        end
        decimals = Integer(h["decimals"], exception: false)
        unless decimals&.between?(0, 6)
          @problems << "stat_policy: decimals must be 0-6"
          decimals = 0
        end
        Policy.new(order: order.freeze, percent_mode: pick.("percent_mode", PERCENT_MODES),
                   rounding: pick.("rounding", ROUNDING), decimals: decimals,
                   default_stacking: h["default_stacking"].to_s.empty? ? "stack" : h["default_stacking"].to_s,
                   origin: origin).freeze
      end

      def text(v, max, name, default)
        s = v.nil? ? default : v.to_s.strip
        raise ValidationError, "#{name} cannot be empty" if s.empty?
        raise ValidationError, "#{name} is longer than #{max} characters" if s.length > max

        s
      end

      def build_category(id, a, index)
        RPG.id!(id, "id")
        Category.new(id: id, name: text(a["name"], 40, "name", id.tr("_", " ").capitalize),
                     description: a["description"].to_s[0, 2000], order: (a["order"] || index).to_i,
                     origin: a["origin"]).freeze
      end

      def build_ladder(id, a, _index)
        RPG.id!(id, "id")
        kind = RPG.check_choice(a["kind"] || "thresholds", %w[thresholds levels], "kind")
        name = text(a["name"], 40, "name", id.tr("_", " ").capitalize)
        if kind == "levels"
          start = RPG.number(a["start"] || 0, "start")
          step = RPG.number(a["step"] || 10, "step")
          raise ValidationError, "step must be above 0" unless step.positive?

          max_level = Integer(a["max_level"] || 100, exception: false)
          raise ValidationError, "max_level must be 1-100000" unless max_level&.between?(1, 100_000)

          label = text(a["label"], 40, "label", "Level %d")
          raise ValidationError, "label needs exactly one %d" unless label.scan(/%d/).size == 1 && label.count("%") == 1

          return RankLadder.new(id: id, name: name, kind: kind, ranks: nil, start: start, step: step,
                                max_level: max_level, label: label.freeze, origin: a["origin"]).freeze
        end
        list = Array(a["thresholds"]).map do |pair|
          n, v = pair
          [text(n, 16, "rank name", ""), RPG.number(v, "threshold of #{n}")]
        end
        raise ValidationError, "needs at least one rank" if list.empty?
        raise ValidationError, "has more than 100 ranks" if list.size > 100

        list = list.sort_by(&:last)
        dup = list.map(&:first).tally.select { |_, c| c > 1 }.keys
        raise ValidationError, "rank names repeat: #{dup.join(', ')}" unless dup.empty?
        same = list.each_cons(2).select { |x, y| x[1] == y[1] }.map { |x, y| "#{x[0]}/#{y[0]}" }
        raise ValidationError, "ranks share a threshold: #{same.join(', ')}" unless same.empty?

        RankLadder.new(id: id, name: name, kind: kind, ranks: list.map(&:freeze).freeze, start: nil, step: nil,
                       max_level: nil, label: nil, origin: a["origin"]).freeze
      end

      def build_statistic(id, a, index)
        RPG.id!(id, "id")
        name = text(a["name"], 40, "name", id.tr("_", " ").split.map(&:capitalize).join(" "))
        abbrev = text(a["abbrev"], 6, "abbrev", id[0, 3].upcase)
        min = RPG.number(a["min"] || 0, "min")
        max = RPG.number(a["max"] || 1000, "max")
        raise ValidationError, "min (#{min}) must be below max (#{max})" unless min < max

        start = RPG.number(a["start"] || min, "start")
        raise ValidationError, "start (#{start}) must be within #{min}..#{max}" unless start.between?(min, max)

        category = a["category"]&.to_s
        raise ValidationError, "unknown category #{category}" if category && !@categories.key?(category)

        ranks = a["ranks"]&.to_s
        raise ValidationError, "unknown rank ladder #{ranks}" if ranks && !@ladders.key?(ranks)

        decimals = a["decimals"].nil? ? nil : Integer(a["decimals"], exception: false)
        raise ValidationError, "decimals must be 0-6" if !a["decimals"].nil? && !decimals&.between?(0, 6)

        Statistic.new(id: id, name: name, abbrev: abbrev, description: a["description"].to_s[0, 2000],
                      category: category, start: start, min: min, max: max, ranks: ranks, decimals: decimals,
                      order: (a["order"] || index).to_i, origin: a["origin"]).freeze
      end

      def build_modifier(id, a, _index)
        RPG.id!(id, "id")
        stat = a["stat"].to_s
        raise ValidationError, "unknown statistic #{stat.inspect}" unless @stats.key?(stat)

        op = RPG.check_choice(a["op"] || "add", OPS, "op")
        value = RPG.number(a["value"], "value")
        Modifier.check_value(op, value)
        category = (a["category"] || "temporary").to_s
        raise ValidationError, "unknown source category #{category}" unless @sources.key?(category)

        stacking = (a["stacking"] || @policy.default_stacking).to_s
        raise ValidationError, "unknown stacking policy #{stacking}" unless @stacking.key?(stacking)

        duration = a["duration"].nil? ? nil : RPG.number(a["duration"], "duration")
        raise ValidationError, "duration must be 0-#{MAX_DURATION.to_i} seconds" if duration && !duration.between?(0, MAX_DURATION)

        persistence = RPG.check_choice(a["persistence"] || (duration ? "persistent" : "permanent"), PERSISTENCE, "persistence")
        ModifierDef.new(id: id, name: text(a["name"], 60, "name", id.tr("_", " ").capitalize), stat: stat, op: op,
                        value: value, category: category, stacking: stacking,
                        priority: Integer(a["priority"] || 0, exception: false) || 0, duration: duration,
                        persistence: persistence, description: a["description"].to_s[0, 2000],
                        origin: a["origin"]).freeze
      end

      def build_stacking(id, a, _index)
        RPG.id!(id, "id")
        mode = RPG.check_choice(a["mode"] || "stack", STACKING_MODES, "mode")
        group = RPG.check_choice(a["group_by"] || "definition", GROUP_BY, "group_by")
        max = a["max_stacks"].nil? ? nil : Integer(a["max_stacks"], exception: false)
        raise ValidationError, "max_stacks must be 1-1000" if !a["max_stacks"].nil? && !max&.between?(1, 1000)

        StackingPolicy.new(id: id, mode: mode, group_by: group, max_stacks: max, origin: a["origin"]).freeze
      end
    end
  end
end
