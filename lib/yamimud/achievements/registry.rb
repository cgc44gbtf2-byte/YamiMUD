# frozen_string_literal: true

module YamiMUD
  module Achievements
    Def = Warfare::Def

    # The definitions in force: content packs' declarations in load order,
    # then builders' global records (which add, change or disable).
    # Immutable; every build has a version. Invalid definitions are left
    # out and reported in #problems.
    class Registry
      @versions = 0
      class << self
        def next_version = (@versions += 1)
        def build(ops, records = {}, hooks: {}) = new(ops, records, hooks)
        def empty = new([], {}, {})
      end

      ORDER = %i[category record_category record title achievement leaderboard season].freeze
      # Trusted pack code (builders never run code):
      #   sources     (event name, payload, api) -> [[character, amount], ...] for a record with source: <name>
      #               (the record lists the events to hear in `events`)
      #   conditions  (character, criterion, api) -> true/false, or [current, target]
      #   rewards     (character, achievement, api) -> text shown (a reward of the pack's own: an ability, a spell)
      #   boards      (subject, board, api) -> the value a leaderboard ranks (nil: not ranked)
      HOOK_KINDS = %i[sources conditions rewards boards].freeze

      attr_reader :version, :problems, :overridden, :hooks, :policy, :by_record, :by_stat, :boards_by_record, :boards_by_stat, :events

      def initialize(ops, records, hooks)
        @problems = []
        @overridden = {}
        @declared = false
        raw = KINDS.keys.to_h { |k| [k, {}] }
        policy = {}
        @origins = {} # (1.0.11) kind => {id => the pack that defined it}
        ops.each do |pack, (kind, verb, id, attrs)|
          (@origins[kind] ||= {})[id.to_s] = pack if verb == :define
          next unless KINDS.key?(kind)

          @declared = true
          if kind == :policy
            policy.merge!(attrs)
            next
          end
          apply(raw[kind], kind, verb, id, attrs, pack)
        end
        (records || {}).each do |type, recs|
          kind = KIND_BY_RECORD[type] or next
          next unless recs.is_a?(Hash)

          if kind == :policy
            unless recs["default"].nil?
              policy.merge!((recs["default"] || {}).except("notes", "enabled"))
              @declared = true
            end
            next
          end
          recs.each do |id, data|
            next unless data.is_a?(Hash)

            @declared = true
            if data["enabled"] == false
              raw[kind].delete(id.to_s)
            else
              @overridden["#{type}:#{id}"] = true if raw[kind].key?(id.to_s)
              raw[kind][id.to_s] = (raw[kind][id.to_s] || {}).merge(data.except("enabled", "notes"))
            end
          end
        end
        @hooks = HOOK_KINDS.to_h { |k| [k, (hooks[k] || {}).freeze] }.freeze
        @policy = build_policy(policy).freeze
        @defs = {}
        ORDER.each { |kind| @defs[kind] = build_all(raw[kind], kind) }
        check_refs!
        index!
        @version = self.class.next_version
        @empty = !@declared
        freeze
      end

      def empty? = @empty
      def all(kind) = @defs.fetch(kind)
      def ids(kind) = @defs.fetch(kind).keys
      def get(kind, id) = id && @defs.fetch(kind)[id.to_s]
      def achievement(id) = get(:achievement, id)
      def title(id) = get(:title, id)
      def record(id) = get(:record, id)
      def leaderboard(id) = get(:leaderboard, id)
      def season(id) = get(:season, id)

      # (1.0.11) Content::Names: exact ids, namespaced ids (pack:id),
      # names; across packs the current context's, else Ambiguous.
      def find(kind, word)
        Content::Names.pick(@defs.fetch(kind), word, origins: origins_of(kind), what: kind.to_s, loose: ->(d, w) { d.name.downcase.include?(w) })
      end

      def origin(kind, id) = origins_of(kind)[id.to_s]
      def origins_of(kind) = (@origins ||= {})[kind] || {}
      # Every kind with its definitions and their packs (content validation).
      def named_kinds = @defs.keys.to_h { |k| [k, [@defs.fetch(k), origins_of(k)]] }

      def sorted(kind) = @defs.fetch(kind).values.sort_by { |d| [d["order"].to_i, d.name.downcase] }

      def to_h
        { "version" => @version, "policy" => @policy, "problems" => @problems, "overridden" => @overridden,
          "hooks" => @hooks.transform_values(&:keys) }
          .merge(KINDS.except(:policy).to_h { |k, v| [v[:record], @defs[k].values.map(&:to_h)] })
      end

      # -- shape checks (shared with Studio record validation) ----------------------------------

      def self.check_shape!(kind, d)
        a = Achievements
        case kind
        when :record
          a.track!(d["track"]) if d["track"]
        when :achievement
          a.criteria!(d["criteria"]) if d["criteria"]
          a.rewards!(d["rewards"]) if d["rewards"]
          rep = d["repeatable"]
          unless rep.nil? || (rep.is_a?(Hash) && (rep.keys.map(&:to_s) - %w[max cooldown]).empty? && rep.values.all?(Numeric))
            raise ValidationError, "repeatable is {} or {max:, cooldown:}"
          end
          raise ValidationError, "a unique achievement can't be repeatable" if d["unique"] && rep
          # (a repeat counts what was done since the last time: only a record can say that)
          if rep && d["criteria"] && Array(d["criteria"].is_a?(Hash) ? [d["criteria"]] : d["criteria"]).none? { |c| c.is_a?(Hash) && (c.key?("record") || c.key?(:record)) }
            raise ValidationError, "a repeatable achievement needs a record criterion"
          end
        when :title
          a.criteria!(d["requires"], "requires") if d["requires"]
          a.effects!(d["effects"]) if d["effects"]
          raise ValidationError, "format needs %{name} and %{title}" if d["format"] && !(d["format"].include?("%{name}") && d["format"].include?("%{title}"))
          t = (d["text"] || d["name"]).to_s
          raise ValidationError, "text may not use colour codes or control characters" if t.match?(/[{}\e\x00-\x1f\x7f]/) || d["format"].to_s.match?(/[\e\x00-\x1f\x7f]/)
        when :leaderboard
          src = d["source"] or raise ValidationError, "needs a source"
          keys = src.keys.map(&:to_s) & BOARD_SOURCES
          raise ValidationError, "source needs exactly one of #{BOARD_SOURCES.join(', ')}" unless keys.size == 1
          raise ValidationError, "source: kind is natural or effective" if src["kind"] && !%w[natural effective].include?(src["kind"].to_s)
        when :season
          s = d["starts"] && a.date!(d["starts"], "starts")
          e = d["ends"] && a.date!(d["ends"], "ends")
          raise ValidationError, "it ends before it starts" if s && e && e <= s
        end
      end

      private

      def apply(raw, kind, verb, id, attrs, pack)
        case verb
        when :define
          @problems << "#{pack}: #{KINDS[kind][:record]} #{id} is declared twice (use configure_#{KINDS[kind][:dsl]})" if raw.key?(id)
          raw[id] = attrs.dup
        when :configure
          if raw.key?(id)
            raw[id] = raw[id].merge(attrs)
          else
            @problems << "#{pack}: configure_#{KINDS[kind][:dsl]} #{id}: nothing to configure"
          end
        when :remove then raw.delete(id)
        end
      end

      def build_policy(given)
        out = Gear.deep_copy(DEFAULT_POLICY)
        spec = KINDS[:policy][:fields]
        given.each do |k, v|
          f = spec[k]
          unless f
            @problems << "achievement_policy: unknown setting #{k}"
            next
          end
          out[k] = Achievements.field(k, f, v)
        rescue ValidationError => e
          @problems << "achievement_policy.#{k}: #{e.message}"
        end
        out
      end

      def build_all(raw, kind)
        spec = KINDS[kind][:fields]
        raw.each_with_object({}) do |(id, attrs), out|
          data = {}
          attrs.each do |k, v|
            f = spec[k.to_s]
            unless f
              @problems << "#{KINDS[kind][:record]} #{id}: unknown field #{k}"
              next
            end
            data[k.to_s] = v.nil? ? nil : Achievements.field(k.to_s, f, v)
          end
          data = (DEFAULTS[kind] || {}).merge(data.compact)
          Registry.check_shape!(kind, data)
          data["criteria"] = Achievements.criteria!(data["criteria"]) if kind == :achievement && data["criteria"]
          data["rewards"] = Achievements.rewards!(data["rewards"]) if data["rewards"]
          data["requires"] = Achievements.criteria!(data["requires"], "requires") if kind == :title && data["requires"]
          data["effects"] = Achievements.effects!(data["effects"]) if data["effects"]
          data["track"] = Achievements.track!(data["track"]) if data["track"]
          data["source"] = data["source"].transform_keys(&:to_s) if kind == :leaderboard && data["source"]
          out[id.to_s] = Def.new(kind, id.to_s, data.compact)
        rescue ValidationError => e
          @problems << "#{KINDS[kind][:record]} #{id}: #{e.message}"
        end
      end

      def criteria_refs!(rec, id, list)
        Array(list).each do |c|
          @problems << "#{rec} #{id}: unknown record #{c['record']}" if c["record"] && !@defs[:record].key?(c["record"])
          Array(c["achievements"]).each { |a| @problems << "#{rec} #{id}: unknown achievement #{a}" unless @defs[:achievement].key?(a) }
          @problems << "#{rec} #{id}: unknown title #{c['title']}" if c["title"] && !@defs[:title].key?(c["title"])
          @problems << "#{rec} #{id}: condition #{c['hook']} has no achievement_condition hook" if c["hook"] && !@hooks[:conditions].key?(c["hook"])
          if c["period"] == "season" && c["record"].nil?
            @problems << "#{rec} #{id}: only a record has a period"
          end
        end
      end

      def check_refs!
        @defs[:record].each_value do |r|
          @problems << "record_stat #{r.id}: unknown category #{r['category']}" if r["category"] && !@defs[:record_category].key?(r["category"])
          src = r["source"]
          next unless src
          next if Tracking::SOURCES.key?(src) || @hooks[:sources].key?(src)

          @problems << "record_stat #{r.id}: source #{src} is neither built in nor a record_source hook"
        end
        @defs[:achievement].each_value do |a|
          rec = "achievement"
          @problems << "#{rec} #{a.id}: unknown category #{a['category']}" if a["category"] && !@defs[:category].key?(a["category"])
          Array(a["requires"]).each { |x| @problems << "#{rec} #{a.id}: requires #{x}, which is not an achievement" unless @defs[:achievement].key?(x) }
          criteria_refs!(rec, a.id, a["criteria"])
          Array(a.dig("rewards", "titles")).each { |t| @problems << "#{rec} #{a.id}: reward title #{t} is not defined" unless @defs[:title].key?(t) }
          Array(a.dig("rewards", "hooks")).each { |h| @problems << "#{rec} #{a.id}: reward #{h} has no achievement_reward hook" unless @hooks[:rewards].key?(h) }
          @problems << "#{rec} #{a.id}: season #{a['season']} is not defined" if a["season"] && a["season"] != "any" && !@defs[:season].key?(a["season"])
          if Array(a["criteria"]).empty? && !a["manual"] && !a["review"]
            @problems << "#{rec} #{a.id}: without criteria it must be manual or review (staff give it)"
          end
        end
        @defs[:title].each_value do |t|
          criteria_refs!("title", t.id, t["requires"])
          @problems << "title #{t.id}: auto needs requires" if t["auto"] && Array(t["requires"]).empty?
        end
        @defs[:leaderboard].each_value do |b|
          src = b["source"]
          @problems << "leaderboard #{b.id}: unknown record #{src['record']}" if src["record"] && !@defs[:record].key?(src["record"].to_s)
          @problems << "leaderboard #{b.id}: source #{src['hook']} has no leaderboard_source hook" if src["hook"] && !@hooks[:boards].key?(src["hook"].to_s)
          @problems << "leaderboard #{b.id}: only a record's board has a period" if b["period"] != "lifetime" && !src["record"]
          @problems << "leaderboard #{b.id}: only a regional record's board has a region" if b["region"] && !(src["record"] && @defs[:record][src["record"].to_s]&.[]("regional"))
          @problems << "leaderboard #{b.id}: a faction source ranks factions (subject: faction)" if src["faction"] && b["subject"] != "faction"
          @problems << "leaderboard #{b.id}: a board for staff only is never followed by the hall of fame (hall: true)" if b["hall"] && b["visibility"] == "staff"
          if b["subject"] == "account" && !(src["record"] || src["achievements"])
            @problems << "leaderboard #{b.id}: an account's board ranks a record or achievements"
          end
          if b["subject"] == "faction" && !(src["record"] || src["faction"] || src["territories"] || src["structures"] || src["hook"])
            @problems << "leaderboard #{b.id}: a faction's board ranks a record, faction:, territories, structures or a hook"
          end
          if b["subject"] == "faction" && src["record"] && !@defs[:record][src["record"].to_s]&.[]("faction")
            @problems << "leaderboard #{b.id}: record #{src['record']} is not kept for factions (faction: true)"
          end
        end
        requires_cycles!
      end

      # Prerequisites never lead back to where they began.
      def requires_cycles!
        @defs[:achievement].each_value do |a|
          seen = {}
          queue = Array(a["requires"]).dup
          until queue.empty?
            id = queue.shift
            next if seen[id]

            seen[id] = true
            if id == a.id
              @problems << "achievement #{a.id}: its requirements lead back to itself"
              break
            end
            queue.concat(Array(@defs[:achievement][id]&.[]("requires")))
          end
        end
      end

      # What to look at again when something changes.
      def index!
        @by_record = Hash.new { |h, k| h[k] = [] }
        @by_stat = Hash.new { |h, k| h[k] = [] }
        @boards_by_record = Hash.new { |h, k| h[k] = [] }
        @boards_by_stat = Hash.new { |h, k| h[k] = [] }
        @defs[:achievement].each_value do |a|
          Array(a["criteria"]).each do |c|
            @by_record[c["record"]] << a.id if c["record"]
            @by_stat[c["stat"]] << a.id if c["stat"]
          end
        end
        @defs[:leaderboard].each_value do |b|
          src = b["source"]
          @boards_by_record[src["record"].to_s] << b.id if src["record"]
          @boards_by_stat[src["stat"].to_s] << b.id if src["stat"]
        end
        ev = Hash.new { |h, k| h[k] = [] }
        @defs[:record].each_value do |r|
          if (src = r["source"])
            evs = Tracking::SOURCES.key?(src) ? Tracking::SOURCES[src][:events] : Array(r["events"])
            evs.each { |e| ev[e.to_s] << [r.id, :source, src] }
          end
          Array(r["track"]).each { |t| ev[t["event"]] << [r.id, :track, t] }
        end
        @events = ev
        [@by_record, @by_stat, @boards_by_record, @boards_by_stat, @events].each do |h|
          h.default_proc = nil
          h.each_value(&:freeze)
          h.freeze
        end
      end
    end
  end
end
