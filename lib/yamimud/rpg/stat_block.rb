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
    #    "omit": ["intelligence"]}       # statistics this entity does not have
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
      VERSION = 1
      KNOWN = %w[v base prog mods omit].freeze

      attr_reader :entity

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
        @extra = data.except(*KNOWN) # written by a newer library: kept, not interpreted
        invalidate!
      end

      def defs = @lib.defs

      # -- reading --------------------------------------------------------------

      def has?(id)
        id = id.to_s
        return false unless defs.stat(id) && !@omit.include?(id)

        ps = proto_stats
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

      def value(id, kind = :effective) = kind.to_s == "natural" ? natural(id) : effective(id)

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
        invalidate!(old.stat) if old
        @mods[mod.id] = mod
        @by_stat = nil
        invalidate!(mod.stat)
        old
      end

      def delete_mod!(mod_id)
        m = @mods.delete(mod_id.to_s) or return nil
        undo(:mod, m.id, m, true)
        @by_stat = nil
        invalidate!(m.stat)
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
          @cache&.delete(id.to_s)
        else
          @cache = {}
          @by_stat = nil
        end
      end

      # -- saving and transactions ----------------------------------------------

      # The saved form: transient modifiers are left out. nil when empty.
      def to_h
        mods = @mods.values.select(&:saved?).map(&:to_h)
        h = { "v" => VERSION }
        h["base"] = @base.dup unless @base.empty?
        h["prog"] = @prog.dup unless @prog.empty?
        h["mods"] = mods unless mods.empty?
        h["omit"] = @omit.dup unless @omit.empty?
        h.merge!(@extra) unless @extra.empty?
        h.size == 1 ? nil : h # nothing of its own (an NPC on its prototype's defaults)
      end

      # Transaction rollback: while recording, each change notes what it
      # replaced (an undo log of only what changed, not a copy of the block).
      def record_undo = (@undo = [])
      def stop_undo = (@undo = nil)

      def rollback_undo
        log = @undo or return
        @undo = nil
        log.reverse_each do |kind, id, old, present|
          case kind
          when :base then present ? @base[id] = old : @base.delete(id)
          when :prog then present ? @prog[id] = old : @prog.delete(id)
          when :mod then present ? @mods[id] = old : @mods.delete(id)
          when :omit then present ? (@omit |= [id]) : @omit.delete(id)
          end
        end
        invalidate!
      end

      # Earliest expiry among the modifiers (for the expiry queue).
      def expiries = @mods.values.filter_map { |m| [m.expires_at, m.id] if m.expires_at }

      private

      def undo(kind, id, old, present)
        @undo << [kind, id, old, present] if @undo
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

      def by_stat = (@by_stat ||= @mods.values.group_by(&:stat))

      # [natural, effective, valid_until] for one statistic, cached.
      def entry(id)
        id = id.to_s
        version = defs.version
        ps = proto_stats
        unless @stamp_version == version && @stamp_proto.equal?(ps)
          @stamp_version = version
          @stamp_proto = ps
          @cache = {}
        end
        hit = @cache[id]
        # The clock is only read for values that a modifier's expiry will change.
        return hit if hit && (hit[2].nil? || @lib.now < hit[2])

        now = @lib.now
        stat = defs.stat(id) or return nil
        return nil unless has?(id)

        live = modifiers(id).reject { |m| m.expired?(now) }
        n = Calculator.natural(stat, base(id), progression(id), defs)
        e = Calculator.effective(stat, n, live, defs)
        @lib.metrics_calculated
        @cache[id] = [n, e, live.filter_map(&:expires_at).min]
      end
    end
  end
end
