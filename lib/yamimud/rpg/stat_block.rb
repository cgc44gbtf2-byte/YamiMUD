# frozen_string_literal: true

module YamiMUD
  module RPG
    # The statistics of one player or NPC.
    #
    # Saved as entity "stats":
    #   {"v": 1,
    #    "base": {"strength": 12},       # natural starting point (NPCs: only overrides of the prototype)
    #    "prog": {"strength": 3},        # permanent progression
    #    "mods": [{...}, ...],           # modifiers (see Modifier#to_h); transient ones are not saved
    #    "omit": ["intelligence"],       # statistics this entity does not have
    #    "sk": {...}}                    # (1.0.0) skills learned, techniques known, timed access, practice (docs/SKILLS.md)
    #
    # natural   = base + progression, clamped and rounded
    # effective = natural with the active modifiers (Calculator)
    #
    # Values are cached per statistic and recomputed only when something they
    # depend on changes: this entity's base, progression or modifiers, the
    # definitions (version), the NPC prototype's defaults, or the next expiry
    # of one of its modifiers.
    #
    # Mutators here only change data; RPG::Library wraps them with checks,
    # events, persistence and transactions.
    class StatBlock
      include ResourceBlock

      VERSION = 2
      KNOWN = %w[v base prog mods omit res romit st ops sk].freeze
      MAX_OPS = 64 # recent operation ids kept (duplicate-operation protection)

      attr_reader :entity
      # Transient: thresholds the entity was last seen inside, and its
      # queued look ahead ([when, entity]; the entity nil when called off).
      attr_accessor :thr_state, :thr_next

      def initialize(lib, entity, data)
        @lib = lib
        @entity = entity
        load(data.is_a?(Hash) ? data : {})
      end

      def load(data)
        @base = numbers(data["base"])
        @prog = numbers(data["prog"])
        @omit = Array(data["omit"]).map(&:to_s).select { |s| ID.match?(s) }.uniq
        @mods = {}
        Array(data["mods"]).each do |h|
          m = Modifier.from_h(h)
          @mods[m.id] = m if m
        end
        @stats_flag = data["st"] == 1 || data["v"].to_i < 2 && (data.key?("base") || data.key?("prog") || data.key?("mods") || data.key?("omit"))
        @ops = Array(data["ops"]).map(&:to_s).last(MAX_OPS)
        @sk = Skills.load_state(data["sk"])
        load_resources(data)
        @extra = data.except(*KNOWN) # written by a newer library: kept, not interpreted
        changed!
        invalidate!
      end

      # Whether statistics were given to this entity explicitly (an NPC
      # without prototype statistics that a builder ensured).
      def stats_flag? = @stats_flag

      def flag_stats!
        return if @stats_flag

        undo(:flag, nil, nil, false)
        @stats_flag = true
        invalidate!
      end

      def stats_given?
        @stats_flag || @entity.is_a?(Character) || !proto_stats.nil? || !@base.empty? || !@prog.empty? ||
          @mods.each_value.any? { |m| m.target == "stat" }
      end

      # Duplicate-operation protection: an operation id is accepted once.
      def op_seen?(op_id) = @ops.include?(op_id)

      def note_op!(op_id)
        undo(:op, op_id, nil, false)
        @ops << op_id
        @ops.shift while @ops.size > MAX_OPS
      end

      def defs = @lib.defs

      # -- reading --------------------------------------------------------------

      def has?(id)
        id = id.to_s
        st = defs.stat(id)
        return false unless st && !@omit.include?(id)

        ps = proto_stats
        # An NPC wrapped only for its resources has no statistics.
        return false unless ps || stats_given?
        # A profile-only statistic exists only where a profile (or an
        # explicit base) gives it.
        return @base.key?(id) || (ps&.key?(id) && !ps[id].nil?) if st.profile_only?
        return skill_access?(id) if st.skill? # (1.0.0: learned, or granted for now)

        !(ps&.key?(id) && ps[id].nil? && !@base.key?(id))
      end

      def ids = defs.stat_ids.select { |id| has?(id) }

      def base(id)
        id = id.to_s
        return @base[id] if @base.key?(id)

        ps = proto_stats
        v = ps && ps[id]
        v.is_a?(Numeric) ? v.to_f : defs.stat(id)&.start
      end

      def base_overridden?(id) = @base.key?(id.to_s)
      def progression(id) = @prog[id.to_s] || 0.0
      def natural(id) = entry(id)&.[](0)
      def effective(id) = entry(id)&.[](1)

      def value(id, kind = :effective) = kind == :natural || kind == "natural" ? natural(id) : effective(id)

      def rank(id, kind = :effective)
        stat = defs.stat(id) or return nil
        ladder = defs.ladder_for(stat) or return nil
        v = value(id, kind) or return nil
        ladder.rank_of(v)
      end

      def modifiers(id = nil) = id ? (by_stat[id.to_s] || []) : @mods.values
      def modifier(mod_id) = @mods[mod_id.to_s]
      def modifier_count = @mods.size

      # Every value of one statistic, for displays, protocols and the studio.
      def row(id, now: @lib.now)
        stat = defs.stat(id) or return nil
        return nil unless has?(id)

        n = natural(id)
        e = effective(id)
        nr = rank(id, :natural)
        er = rank(id, :effective)
        { "id" => stat.id, "name" => stat.name, "abbrev" => stat.abbrev, "category" => stat.category,
          "base" => base(id), "progression" => progression(id), "natural" => n, "effective" => e,
          "natural_rank" => nr&.name, "effective_rank" => er&.name, "next_rank_at" => er&.next_at,
          "modifiers" => modifiers(id).map { |m| m.describe(now) } }
      end

      # -- changes (no events; see Library) --------------------------------------

      def set_base!(id, v)
        id = id.to_s
        undo(:base, id, @base[id], @base.key?(id))
        @base[id] = v.to_f
        invalidate!(id)
      end

      def clear_base!(id)
        id = id.to_s
        undo(:base, id, @base[id], @base.key?(id))
        @base.delete(id)
        invalidate!(id)
      end

      def set_progression!(id, v)
        id = id.to_s
        undo(:prog, id, @prog[id], @prog.key?(id))
        v.zero? ? @prog.delete(id) : @prog[id] = v.to_f
        invalidate!(id)
      end

      def put_mod!(mod)
        old = @mods.delete(mod.id)
        undo(:mod, mod.id, old, !old.nil?)
        invalidate!(old.key) if old
        @mods[mod.id] = mod
        @by_stat = nil
        invalidate!(mod.key)
        old
      end

      def delete_mod!(mod_id)
        m = @mods.delete(mod_id.to_s) or return nil
        undo(:mod, m.id, m, true)
        @by_stat = nil
        invalidate!(m.key)
        m
      end

      def omit!(id, omitted)
        id = id.to_s
        undo(:omit, id, nil, @omit.include?(id))
        omitted ? (@omit |= [id]) : @omit.delete(id)
        invalidate!(id)
      end

      def omitted = @omit.dup

      def invalidate!(id = nil)
        if id
          id = id.to_s
          @cache&.delete(id)
          @rates&.delete(id.split(":", 2)[1]) if id.include?(":")
        else
          @cache = {}
          @rates&.clear
          @by_stat = nil
        end
      end

      # -- saving and transactions ----------------------------------------------

      # The saved form: transient modifiers are left out. nil when empty.
      # Built once per change (snapshots and the fragment audit ask for it
      # far more often than it changes) and frozen, so it can be shared.
      # (1.0.6) No base values of its own (a character never initialized).
      def base_empty? = @base.empty?

      def to_h
        return @saved if @saved_gen == @gen

        @saved_gen = @gen
        @saved = deep_freeze(build_h)
      end

      def build_h
        mods = @mods.values.select(&:saved?).map(&:to_h)
        h = { "v" => VERSION }
        h["base"] = @base.dup unless @base.empty?
        h["prog"] = @prog.dup unless @prog.empty?
        h["mods"] = mods unless mods.empty?
        h["omit"] = @omit.dup unless @omit.empty?
        h["st"] = 1 if @stats_flag
        h.merge!(resources_h)
        h["ops"] = @ops.dup unless @ops.empty?
        h["sk"] = Skills.dump_state(@sk) unless Skills.empty_state?(@sk)
        h.merge!(@extra) unless @extra.empty?
        h.size == 1 ? nil : h # nothing of its own (an NPC on its prototype's defaults)
      end

      # Transaction rollback: while recording, each change notes what it
      # replaced (an undo log of only what changed, not a copy of the block).
      def record_undo
        @undo = []
        @undo_res = nil # resources whose state is already in the log
      end

      def stop_undo = (@undo = nil)

      # Bumped by every change (see #to_h).
      def changed! = (@gen = @gen.to_i + 1)

      # The change counter: equal counters (and definitions, and time) mean
      # equal values, so callers may keep what they read.
      def generation = @gen.to_i

      def rollback_undo
        log = @undo or return
        @undo = nil
        changed!
        log.reverse_each do |kind, id, old, present|
          case kind
          when :base then present ? @base[id] = old : @base.delete(id)
          when :prog then present ? @prog[id] = old : @prog.delete(id)
          when :mod then present ? @mods[id] = old : @mods.delete(id)
          when :omit then present ? (@omit |= [id]) : @omit.delete(id)
          when :romit then present ? (@romit |= [id]) : @romit.delete(id)
          when :res then present ? @res[id] = old : @res.delete(id)
          when :op then @ops.delete(id)
          when :flag then @stats_flag = false
          when :sk then @sk = old
          end
        end
        invalidate!
      end

      # -- skills (1.0.0, docs/SKILLS.md) ----------------------------------------------

      # {"s" => {skill => {"at", "via"}}, "k" => {technique => {"at", "via"}},
      # "tg" => {source => {"s" => {skill => value}, "u" => until}},
      # "pd" => {skill => [day, xp]}}: what is saved.
      def skill_state = @sk

      # Access granted for now by derived sources (equipment, a pack's
      # sources): {source => {skill => value}}. Never saved.
      def skill_temp = (@sk_temp ||= {})

      def skill_temp=(h)
        @sk_temp = h
        invalidate!
      end

      def skill_learned?(id) = @sk["s"].key?(id.to_s)

      # Granted access: derived now, or a timed grant still running.
      def skill_temp_access?(id)
        id = id.to_s
        return true if @sk_temp&.any? { |_, h| h.key?(id) }

        t = @lib.now
        @sk["tg"].any? { |_, g| g["s"].key?(id) && (g["u"].nil? || g["u"] > t) }
      end

      def skill_access?(id) = skill_learned?(id) || skill_temp_access?(id)

      # Changes the saved skill state (undone with the transaction).
      def sk_change!
        undo(:sk, nil, Skills.copy_state(@sk), true)
        yield @sk
        invalidate!
      end

      # Earliest expiry among the modifiers (for the expiry queue).
      def expiries = @mods.values.filter_map { |m| [m.expires_at, m.id] if m.expires_at }

      private

      def undo(kind, id, old, present)
        @gen = @gen.to_i + 1
        @undo << [kind, id, old, present] if @undo
      end

      def deep_freeze(o)
        case o
        when Hash then o.each_value { |v| deep_freeze(v) }.freeze
        when Array then o.each { |v| deep_freeze(v) }.freeze
        else o
        end
      end

      def numbers(h)
        return {} unless h.is_a?(Hash)

        h.each_with_object({}) do |(k, v), o|
          f = Float(v, exception: false)
          o[k.to_s] = f if ID.match?(k.to_s) && f&.finite? && f.abs <= MAX_ABS
        end
      end

      def proto_stats
        return nil unless @entity.respond_to?(:proto_id) && @entity.proto_id

        @lib.prototype_stats(@entity.proto_id)
      end

      def by_stat = (@by_stat ||= @mods.values.group_by(&:key))

      # Drops cached values when the definitions or the prototype changed.
      def stamp_check!
        version = defs.version
        ps = proto_stats
        pr = proto_resources
        return if @stamp_version == version && @stamp_proto.equal?(ps) && @stamp_pres.equal?(pr)

        @stamp_version = version
        @stamp_proto = ps
        @stamp_pres = pr
        @cache = {}
        @rates&.clear
      end

      # [natural, effective, valid_until] for one statistic, cached.
      def entry(id)
        id = id.to_s
        stamp_check!
        hit = @cache[id]
        # The clock is only read for values that a modifier's expiry will change.
        return hit if hit && (hit[2].nil? || @lib.now < hit[2])

        now = @lib.now
        stat = defs.stat(id) or return nil
        return nil unless has?(id)

        live = modifiers(id).reject { |m| m.expired?(now) }
        n = Calculator.natural(stat, base(id), progression(id), defs)
        e = Calculator.effective(stat, n, live, defs)
        if (caps = @lib.caps_for(@entity)) && (c = caps[id])
          n = n.clamp(c[0], c[1])
          e = e.clamp(c[0], c[1])
        end
        @lib.metrics_calculated
        @cache[id] = [n, e, live.filter_map(&:expires_at).min]
      end
    end
  end
end
