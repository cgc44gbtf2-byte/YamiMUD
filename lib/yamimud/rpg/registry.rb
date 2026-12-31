# frozen_string_literal: true

module YamiMUD
  module RPG
    # The merged, validated definitions in force: content packs' declarations
    # applied in pack order (define, configure, remove), then the builders'
    # global records on top. Immutable once built; every build has a new
    # version, which is what caches compare against.
    class Registry
      KINDS = %i[statistic category ladder modifier stacking resource regen profile technique trainer].freeze
      RECORD_KIND = { "statistic" => :statistic, "stat_category" => :category, "rank_ladder" => :ladder,
                      "stat_modifier" => :modifier, "stacking_policy" => :stacking, "rpg_resource" => :resource,
                      "regen_policy" => :regen, "stat_profile" => :profile, "skill_technique" => :technique,
                      "skill_trainer" => :trainer }.freeze
      KIND_NAME = { statistic: "statistic", category: "stat_category", ladder: "rank_ladder",
                    modifier: "stat_modifier", stacking: "stacking_policy", resource: "rpg_resource",
                    regen: "regen_policy", profile: "stat_profile", technique: "skill_technique",
                    trainer: "skill_trainer" }.freeze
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
                  :problems, :overridden, :resources, :regens, :profiles, :skills, :techniques, :trainers, :skill_policy,
                  :skill_children

      def initialize(ops, records, hooks)
        @problems = []
        @overridden = {} # "kind:id" => what the studio changed
        raw = KINDS.to_h { |k| [k, {}] }
        policy = DEFAULT_POLICY.dup
        policy_origin = "engine"
        sources = SOURCE_CATEGORIES.to_h { |c| [c, "engine"] }
        skill_policy = Skills::DEFAULT_POLICY.dup
        ops.each do |pack, (kind, verb, id, attrs)|
          case kind
          when :policy
            policy.merge!(attrs)
            policy_origin = pack
          when :skill_policy
            skill_policy.merge!(attrs)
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
          if type == "skill_policy"
            (recs["default"] || {}).except("enabled", "notes").each { |k, v| skill_policy[k] = v }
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
        @skill_policy = Skills.build_policy(skill_policy, @problems, @ladders).freeze
        @skill_policy_ladder = @skill_policy["ladder"]
        @stats = build_all(raw[:statistic], :statistic)
        @regens = build_all(raw[:regen], :regen)
        @resources = build_all(raw[:resource], :resource)
        @modifiers = build_all(raw[:modifier], :modifier)
        @profiles = build_all(raw[:profile], :profile)
        # (1.0.0) skills (docs/SKILLS.md): statistics of scope "skill", their
        # tree (no cycles), techniques and trainers
        Skills.check_graph!(@stats, @categories, @problems).then { |st| @stats = st }
        @skills = @stats.select { |_, st| st.skill? }.freeze
        @skill_children = Skills.children_of(@skills)
        @techniques = Skills.add_unlocks(build_all(raw[:technique], :technique), @skills, @problems)
        @trainers = build_all(raw[:trainer], :trainer)
        Skills.check_thresholds!(self, @problems)
        @restricting = @resources.values.any? { |r| r.thresholds.any? { |t| !t.restrict.empty? } }
        @hooks = hooks.freeze
        @version = self.class.next_version
        @find_memo = {} # (filled by #find; the registry itself is frozen)
        @origin_tables = {} # (1.0.11; filled by #origin_table)
        freeze
      end

      def empty? = @stats.empty? && @resources.empty?
      def skill(id) = (st = stat(id)) && st.skill? ? st : nil
      def technique(id) = @techniques[id.to_s]
      def category(id) = @categories[id.to_s]
      def trainer(id) = @trainers[id.to_s]

      # (1.0.11) Content::Names: exact ids, namespaced (pack:id), names;
      # across packs the current context's, else Ambiguous.
      # (1.0.37) Skills a game has no use for, of those the bundled packs
      # bring (skill_policy out_of_play), aren't offered or explained.
      def skill_in_play?(id) = !@skill_policy["out_of_play"].include?(id.to_s)

      def find_skill(word) = Content::Names.pick(@skills, word, origins: origin_table(:skill, @skills), what: "skill")
      def find_technique(word) = Content::Names.pick(@techniques, word, origins: origin_table(:technique, @techniques), what: "technique")

      # {id => the pack that first defined it} ("engine" for built-in ones).
      def origin_table(kind, table)
        (@origin_tables[kind] ||= table.to_h { |id, d| [id, (d.respond_to?(:origin) ? d.origin : nil).to_s.split("+").first] })
      end

      def stat(id) = @stats[id.is_a?(Symbol) ? id.name : id.to_s]
      def profile(id) = @profiles[id.to_s]
      def resource(id) = @resources[id.to_s]
      def resource_ids = @resources.keys
      def restricting? = @restricting # does any threshold restrict commands?

      def find_resource(word)
        w = word.to_s.downcase.strip
        return nil if w.empty?

        @resources[w] || @resources.values.find { |r| r.abbrev.downcase == w || r.name.downcase == w } ||
          @resources.values.find { |r| r.name.downcase.start_with?(w) || r.id.start_with?(w) }
      end
      def stat_ids = @stats.keys
      def ladder_for(stat) = stat&.ranks && @ladders[stat.ranks]
      def ok? = @problems.empty?

      # Resolves a name, abbreviation or id ("STR", "strength", "str") to a
      # statistic. Answers (misses too) are remembered: the registry never
      # changes, and callers look the same words up again and again.
      def find(word)
        memo = @find_memo
        return memo[word] if memo.key?(word)

        memo.clear if memo.size >= 1024 # (words come from content and players)
        memo[word.frozen? ? word : word.dup.freeze] = find_uncached(word)
      end

      def find_uncached(word)
        w = word.to_s.downcase.strip
        return nil if w.empty?

        @stats[w] || @stats.values.find { |s| s.abbrev.downcase == w || s.name.downcase == w } ||
          @stats.values.find { |s| s.name.downcase.start_with?(w) || s.id.start_with?(w) }
      end

      def to_h
        { "version" => @version, "policy" => @policy.to_h, "sources" => @sources.keys,
          "categories" => @categories.values.map(&:to_h), "ladders" => @ladders.values.map(&:to_h),
          "statistics" => @stats.values.map(&:to_h), "modifiers" => @modifiers.values.map(&:to_h),
          "stacking" => @stacking.values.map(&:to_h), "resources" => @resources.values.map(&:to_h),
          "regen_policies" => @regens.values.map(&:to_h), "profiles" => @profiles.values.map(&:to_h),
          "techniques" => @techniques.values.map(&:to_h), "trainers" => @trainers.values.map(&:to_h),
          "skill_policy" => @skill_policy,
          "problems" => @problems, "overridden" => @overridden }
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
            # (a skill's own fields are merged, not replaced: configure_rpg_skill changes what it names)
            attrs = attrs.merge("skill" => table[id]["skill"].merge(attrs["skill"])) if table[id]["skill"].is_a?(Hash) && attrs["skill"].is_a?(Hash)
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
        %i[statistic category resource technique].include?(kind) ? out.sort_by { |_, d| [d.order, d.id] }.to_h.freeze : out.freeze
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
                     origin: a["origin"], skill: a["skill"] == true).freeze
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
        skillish = a["scope"].to_s == "skill" || (a["scope"].nil? && a["skill"])
        max = RPG.number(a["max"] || (skillish ? @skill_policy["max"] : 1000), "max") # (skills: the skill policy's max)
        raise ValidationError, "min (#{min}) must be below max (#{max})" unless min < max

        start = RPG.number(a["start"] || min, "start")
        raise ValidationError, "start (#{start}) must be within #{min}..#{max}" unless start.between?(min, max)

        category = a["category"]&.to_s
        raise ValidationError, "unknown category #{category}" if category && !@categories.key?(category)

        ranks = a["ranks"]&.to_s
        raise ValidationError, "unknown rank ladder #{ranks}" if ranks && !@ladders.key?(ranks)

        decimals = a["decimals"].nil? ? (skillish ? 1 : nil) : Integer(a["decimals"], exception: false) # (skills: tenths)
        raise ValidationError, "decimals must be 0-6" if !a["decimals"].nil? && !decimals&.between?(0, 6)

        scope = RPG.check_choice(a["scope"] || (a["skill"] ? "skill" : "all"), SCOPES, "scope")
        skill = scope == "skill" ? Skills.check_skill!(id, a["skill"] || {}, self) : nil
        Statistic.new(id: id, name: name, abbrev: abbrev, description: a["description"].to_s[0, 2000],
                      category: category, start: start, min: min, max: max, ranks: ranks || (skill && @skill_policy_ladder),
                      decimals: decimals, order: (a["order"] || index).to_i, origin: a["origin"], scope: scope,
                      skill: skill).freeze
      end

      def build_technique(id, a, index) = Skills.build_technique(id, a, index, self)
      def build_trainer(id, a, index) = Skills.build_trainer(id, a, index, self)

      def build_profile(id, a, _index)
        RPG.id!(id, "id")
        name = text(a["name"], 40, "name", id.tr("_", " ").split.map(&:capitalize).join(" "))
        raw = a["stats"] || {}
        raw = raw.to_h { |s| [s, nil] } if raw.is_a?(Array)
        raise ValidationError, "stats is a list of statistic ids or {id => start}" unless raw.is_a?(Hash)

        stats = raw.to_h do |sid, v|
          st = @stats[sid.to_s] or raise ValidationError, "unknown statistic #{sid}"
          if v.nil?
            [st.id, nil]
          else
            n = RPG.number(v, "start of #{sid}")
            raise ValidationError, "start of #{sid} (#{n}) is outside #{st.min}..#{st.max}" unless n.between?(st.min, st.max)

            [st.id, n]
          end
        end
        rraw = a["resources"] || {}
        rraw = rraw.to_h { |r| [r, nil] } if rraw.is_a?(Array)
        raise ValidationError, "resources is a list of resource ids or {id => max}" unless rraw.is_a?(Hash)

        resources = rraw.to_h do |rid, v|
          @resources[rid.to_s] or raise ValidationError, "unknown resource #{rid}"
          out = case v
                when nil then nil
                when Hash
                  h = v.to_h { |k, x| [k.to_s, x] }
                  bad = h.keys - %w[max start]
                  raise ValidationError, "resources.#{rid}: only max and start" unless bad.empty?

                  h["max"] = RPG.number(h["max"], "max of #{rid}") if h.key?("max")
                  raise ValidationError, "max of #{rid} must be positive" if h["max"] && !h["max"].positive?

                  h["start"] = h["start"].to_s if h.key?("start")
                  h
                else
                  m = RPG.number(v, "max of #{rid}")
                  raise ValidationError, "max of #{rid} must be positive" unless m.positive?

                  m
                end
          [rid.to_s, out]
        end
        craw = a["caps"] || {}
        raise ValidationError, "caps is {statistic => [min, max]}" unless craw.is_a?(Hash)

        caps = craw.to_h do |sid, pair|
          st = @stats[sid.to_s] or raise ValidationError, "caps: unknown statistic #{sid}"
          lo, hi = Array(pair)
          lo = RPG.number(lo.nil? ? st.min : lo, "caps.#{sid} min")
          hi = RPG.number(hi.nil? ? st.max : hi, "caps.#{sid} max")
          raise ValidationError, "caps.#{sid}: min must be below max" unless lo < hi

          [st.id, [lo, hi].freeze]
        end
        Profile.new(id: id, name: name, description: a["description"].to_s[0, 2000], stats: stats.freeze,
                    resources: resources.freeze, caps: caps.freeze,
                    progression: RPG.check_choice(a["progression"] || "training", PROGRESSIONS, "progression"),
                    exclusive: a["exclusive"] != false, origin: a["origin"]).freeze
      end

      def build_modifier(id, a, _index)
        RPG.id!(id, "id")
        target = RPG.check_choice(a["target"] || "stat", MODIFIER_TARGETS, "target")
        stat = (a["stat"] || a["resource"]).to_s
        if target == "stat"
          raise ValidationError, "unknown statistic #{stat.inspect}" unless @stats.key?(stat)
        else
          raise ValidationError, "unknown resource #{stat.inspect}" unless @resources.key?(stat)
        end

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
        ModifierDef.new(id: id, name: text(a["name"], 60, "name", id.tr("_", " ").capitalize), stat: stat, target: target, op: op,
                        value: value, category: category, stacking: stacking,
                        priority: Integer(a["priority"] || 0, exception: false) || 0, duration: duration,
                        persistence: persistence, description: a["description"].to_s[0, 2000],
                        origin: a["origin"]).freeze
      end

      def build_regen(id, a, _index)
        RPG.id!(id, "id")
        num = ->(k, d = nil) { a[k].nil? ? d : RPG.number(a[k], k) }
        rate = num.("rate", 0.0)
        interval = num.("interval")
        amount = num.("amount")
        delay = num.("delay", 0.0)
        decay = num.("decay", 0.0)
        raise ValidationError, "rate, delay and decay cannot be negative (decay is its own setting)" if [rate, delay, decay].any?(&:negative?)
        raise ValidationError, "rate is at most #{MAX_RATE.to_i} per second" if rate > MAX_RATE || decay > MAX_RATE
        raise ValidationError, "interval must be 0.1 seconds or more" if interval && interval < 0.1
        raise ValidationError, "interval recovery needs an amount (and amount an interval)" if interval.nil? != amount.nil?
        raise ValidationError, "amount cannot be negative" if amount&.negative?

        factors = lambda do |name, keys|
          h = a[name] || {}
          raise ValidationError, "#{name} must map #{keys} to factors" unless h.is_a?(Hash)

          h.to_h do |k, v|
            f = RPG.number(v, "#{name} #{k}")
            raise ValidationError, "#{name} #{k}: a factor from 0 to 1000" unless f.between?(0, 1000)

            [k.to_s, f]
          end.freeze
        end
        rest = factors.("rest", "positions (sit, rest, sleep)")
        env = factors.("environment", "terrain:<id>, condition:<name>, flag:<room flag> or indoors")
        env.each_key do |k|
          raise ValidationError, "environment key #{k}: use terrain:<id>, condition:<name>, flag:<flag> or indoors" unless k == "indoors" || k.match?(/\A(terrain|condition|flag):[a-z][a-z0-9_]*\z/)
        end
        requires = Array(a["requires"]).map(&:to_s)
        requires.each do |r|
          raise ValidationError, "requires #{r}: use resting, !resting, flag:<f>, terrain:<id>, condition:<name> (! negates)" unless r.match?(/\A!?(resting|indoors|(flag|terrain|condition):[a-z][a-z0-9_]*)\z/)
        end
        of = num.("offline_factor", 1.0)
        raise ValidationError, "offline_factor is 0-1000" unless of.between?(0, 1000)

        RegenPolicy.new(id: id, rate: rate, interval: interval, amount: amount, delay: delay, rest: rest,
                        environment: env, requires: requires.freeze, offline: a["offline"] != false,
                        offline_factor: of, decay: decay, origin: a["origin"]).freeze
      end

      def build_resource(id, a, index)
        RPG.id!(id, "id")
        name = text(a["name"], 40, "name", id.tr("_", " ").split.map(&:capitalize).join(" "))
        abbrev = text(a["abbrev"], 6, "abbrev", id[0, 3].upcase)
        min = RPG.number(a["min"] || 0, "min")
        max = RPG.number(a["max"] || 100, "max")
        raise ValidationError, "max (#{max}) must be above min (#{min})" unless max > min

        limit = RPG.number(a["limit"] || [max * 1000, 1_000_000_000].min, "limit")
        raise ValidationError, "limit (#{limit}) must be at least max (#{max})" unless limit >= max

        start = (a["start"] || "full").to_s
        unless start == "full" || start.match?(/\A\d+(\.\d+)?%\z/) && start.to_f <= 100
          v = RPG.number(start, "start")
          raise ValidationError, "start must be full, a value within #{min}..#{max} or a percentage" unless v.between?(min, max)
        end
        decimals = Integer(a["decimals"] || 0, exception: false)
        raise ValidationError, "decimals must be 0-6" unless decimals&.between?(0, 6)

        policy = RPG.check_choice(a["capacity_policy"] || "value", CAPACITY_POLICIES, "capacity_policy")
        regen = a["regen"]&.to_s
        raise ValidationError, "unknown regen policy #{regen}" if regen && !@regens.key?(regen)

        thresholds = build_thresholds(a["thresholds"] || {})
        costs = (a["costs"] || {}).to_h do |k, v|
          raise ValidationError, "costs: #{k} is not an activity id" unless ID.match?(k.to_s)

          c = RPG.number(v, "cost of #{k}")
          raise ValidationError, "costs: #{k} cannot be negative" if c.negative?

          [k.to_s, c]
        end.freeze
        color = (a["color"] || "green").to_s
        raise ValidationError, "color must be a colour name" unless ID.match?(color)

        cap = Statistic.new(id: id, name: name, abbrev: abbrev, description: "", category: nil, start: max, min: min,
                            max: limit, ranks: nil, decimals: decimals, order: 0, origin: a["origin"]).freeze
        ResourceDef.new(id: id, name: name, abbrev: abbrev, description: a["description"].to_s[0, 2000],
                        order: (a["order"] || 100 + index).to_i, max: max, min: min, limit: limit, start: start,
                        decimals: decimals, color: color, capacity_policy: policy, players: a["players"] != false,
                        npcs: a["npcs"] == true, regen: regen, thresholds: thresholds, costs: costs,
                        origin: a["origin"], capacity: cap).freeze
      end

      # {"critical" => {"below" => "25%", "restrict" => ["flee"], "flags" => [...], "name", "message"}}
      def build_thresholds(h)
        raise ValidationError, "thresholds must map names to {below|above: value or N%}" unless h.is_a?(Hash)
        raise ValidationError, "at most 16 thresholds" if h.size > 16

        h.map do |tid, spec|
          RPG.id!(tid, "threshold id")
          spec = spec.to_h.transform_keys(&:to_s)
          dir = spec.key?("below") ? "below" : "above"
          raw = spec[dir]
          raise ValidationError, "threshold #{tid} needs below: or above:" if raw.nil?

          pct = raw.is_a?(String) && raw.end_with?("%")
          at = RPG.number(pct ? raw.chomp("%") : raw, "threshold #{tid}")
          raise ValidationError, "threshold #{tid}: a percentage is 0-100" if pct && !at.between?(0, 100)

          list = ->(k) { Array(spec[k]).map { |x| RPG.id!(x, "threshold #{tid} #{k}") }.freeze }
          Threshold.new(id: tid.to_s, name: text(spec["name"], 40, "name", tid.to_s.tr("_", " ")), at: at, percent: pct,
                        below: dir == "below", restrict: list.("restrict"), flags: list.("flags"),
                        message: spec["message"]&.to_s&.slice(0, 200)).freeze
        end.freeze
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
