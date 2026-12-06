# frozen_string_literal: true

module YamiMUD
  module RPG
    # The resources half of a StatBlock (Health, Stamina, Energy, and any a
    # pack defines). Saved in the block as
    #
    #   "res": {"health": {"v": 80.0, "t": 1796442249.6,   # value when last settled, and when
    #                      "m": 120.0,                       # the effective maximum then
    #                      "u": 1796442200.0,                # last consumption (regeneration delay)
    #                      "a": 1796442240.0,                # interval-recovery anchor
    #                      "base": 150, "prog": 10,          # individual base maximum, capacity progression
    #                      "rsv": {"cast-7": [20.0, 1796442260.0]}}}   # reservations: amount, expiry
    #   "romit": ["energy"]                                  # resources this entity lacks
    #
    # Values are never ticked: the current value is computed from the last
    # settled value, the time since and the rates (regeneration, decay) in
    # force, and settled (written back) only when something changes or a
    # rate would change (a move, resting, a modifier, logging in or out).
    module ResourceBlock
      # "max:health", "regen:health", "decay:health": built once per id.
      KEYS = %w[max regen decay].to_h { |k| [k, Hash.new { |h, id| h[id] = -"#{k}:#{id}" }] }.freeze

      def self.key(kind, id) = KEYS[kind][id]

      def load_resources(data)
        @res = {}
        (data["res"].is_a?(Hash) ? data["res"] : {}).each do |id, st|
          next unless ID.match?(id.to_s) && st.is_a?(Hash)

          @res[id.to_s] = clean_state(st)
        end
        @romit = Array(data["romit"]).map(&:to_s).select { |s| ID.match?(s) }.uniq
        @rates = {}
      end

      def clean_state(st)
        out = {}
        %w[v t m u a base prog].each do |k|
          f = Float(st[k], exception: false)
          out[k] = f if f&.finite? && f.abs <= MAX_ABS * 1e3
        end
        if st["rsv"].is_a?(Hash)
          rsv = st["rsv"].each_with_object({}) do |(tok, (amt, exp)), o|
            a = Float(amt, exception: false)
            o[tok.to_s] = [a, exp && Float(exp, exception: false)] if a&.positive? && Modifier::TOKEN.match?(tok.to_s)
          end
          out["rsv"] = rsv unless rsv.empty?
        end
        out
      end

      def resources_h
        h = {}
        res = @res.reject { |_, st| st.empty? }
        h["res"] = res.transform_values { |st| st.key?("rsv") ? st.merge("rsv" => st["rsv"].dup) : st.dup } unless res.empty?
        h["romit"] = @romit.dup unless @romit.empty?
        h
      end

      def proto_resources
        return nil unless @entity.respond_to?(:proto_id) && @entity.proto_id

        @lib.prototype_resources(@entity.proto_id)
      end

      # Does this entity have the resource? Players: those defined for
      # players. NPCs: those their prototype lists, those defined for all
      # NPCs, or any they were given individually.
      def has_resource?(id)
        id = id.to_s
        d = defs.resource(id) or return false
        return false if @romit.include?(id)
        return d.players if @entity.is_a?(Character)

        pr = proto_resources
        return !pr[id].nil? if pr&.key?(id)

        @res.key?(id) || d.npcs
      end

      def resource_ids = defs.resource_ids.select { |id| has_resource?(id) }
      def resource_state(id) = @res[id.to_s]
      def resource_omitted = @romit.dup

      def base_max(id)
        id = id.to_s
        st = @res[id]
        return st["base"] if st&.key?("base")

        pr = proto_resources&.[](id)
        v = pr.is_a?(Hash) ? pr["max"] : pr
        v.is_a?(Numeric) ? v.to_f : defs.resource(id).max
      end

      def capacity_progression(id) = @res[id.to_s]&.[]("prog") || 0.0

      def natural_max(id)
        d = defs.resource(id)
        n = Calculator.natural(d.capacity, base_max(id), capacity_progression(id), defs)
        @lib.capacity_rules.each do |hook|
          r = @lib.guarded("resource capacity") { hook.call(@entity, d.id, n, @lib.api) }
          n = Calculator.natural(d.capacity, r, 0, defs) if r.is_a?(Numeric) && r.finite?
        end
        n
      end

      # Effective maximum, cached like statistics (key "max:<id>").
      def max(id)
        id = id.to_s
        key = ResourceBlock.key("max", id)
        stamp_check!
        hit = @cache[key]
        return hit[1] if hit && (hit[2].nil? || @lib.now < hit[2])

        d = defs.resource(id) or return nil
        now = @lib.now
        live = (by_stat[key] || EMPTY).reject { |m| m.expired?(now) }
        n = natural_max(id)
        e = Calculator.effective(d.capacity, n, live, defs)
        e = [e, d.min].max
        @cache[key] = [n, e, live.filter_map(&:expires_at).min]
        e
      end

      def natural_max_cached(id)
        max(id)
        @cache[ResourceBlock.key("max", id)][0]
      end

      def invalidate_resource!(id) = (@cache&.delete(ResourceBlock.key("max", id.to_s)); @rates.delete(id.to_s))

      def invalidate_resources!
        @cache&.delete_if { |k, _| k.start_with?("max:") }
        @rates.clear
      end

      def start_value(id)
        d = defs.resource(id)
        pr = proto_resources&.[](id.to_s)
        start = pr.is_a?(Hash) && pr["start"] ? pr["start"].to_s : d.start
        m = max(id)
        case start
        when "full" then m
        when /\A(\d+(?:\.\d+)?)%\z/ then m * ::Regexp.last_match(1).to_f / 100.0
        else Float(start, exception: false)&.clamp(d.min, m) || m
        end
      end

      # -- rates ----------------------------------------------------------------

      # [mode, quantity, interval, decay, delay] for one resource, decided
      # when the resource is settled (where the entity is, its posture,
      # modifiers and policies at that moment) and kept until the next.
      def rates(id)
        id = id.to_s
        r = @rates[id]
        return r if r && r[5] == defs.version

        @rates[id] = compute_rates(id)
      end

      # Rates at time `at`: modifiers already expired then are left out, and
      # the result says until when it holds (the next regen/decay modifier
      # expiry), so a projection across an expiry uses each rate for its own
      # stretch of time.
      # `place`: the recovery factor for where the entity is and what it is
      # doing; given when projecting past the first stretch, since that is
      # decided at the settle (the entity may have moved since).
      def compute_rates(id, at = @lib.now, place = nil)
        d = defs.resource(id)
        pol = d.regen && defs.regens[d.regen]
        regen_mods = (by_stat[ResourceBlock.key("regen", id)] || EMPTY).reject { |m| m.expired?(at) }
        decay_mods = (by_stat[ResourceBlock.key("decay", id)] || EMPTY).reject { |m| m.expired?(at) }
        valid = nil
        regen_mods.each { |m| valid = m.expires_at if m.expires_at && (valid.nil? || m.expires_at < valid) }
        decay_mods.each { |m| valid = m.expires_at if m.expires_at && (valid.nil? || m.expires_at < valid) }
        interval = pol&.interval
        base = pol ? (interval ? pol.amount : pol.rate) : 0.0
        factor = place || (pol ? @lib.regen_factor(@entity, d, pol) : 0.0)
        q = Calculator.effective(REGEN_RATE, base * factor, regen_mods, defs)
        @lib.regen_rules.each do |hook|
          r = @lib.guarded("regeneration") { hook.call(@entity, id, q, @lib.api) }
          q = r.to_f.clamp(0, MAX_RATE) if r.is_a?(Numeric) && r.finite?
        end
        decay = Calculator.effective(REGEN_RATE, pol&.decay || 0.0, decay_mods, defs)
        [interval ? "interval" : "rate", q, interval, decay, pol&.delay || 0.0, defs.version, valid, factor]
      end
      EMPTY = [].freeze

      def net_rate(id)
        mode, q, interval, decay, = rates(id)
        (mode == "interval" ? q / interval : q) - decay
      end

      # -- values ---------------------------------------------------------------

      def reserved(id, now = @lib.now)
        st = @res[id.to_s] or return 0.0
        (st["rsv"] || {}).sum { |_, (amt, exp)| exp && exp <= now ? 0.0 : amt }
      end

      # True when the value is certainly above zero now, without projecting
      # it: stored above zero, nothing decaying it (now or at a later rate
      # change) and a maximum above zero. nil means "work it out" (#current).
      # For frequent "still standing?" checks.
      def surely_positive?(id)
        id = id.to_s
        st = @res[id] or return nil
        v = st["v"] or return nil
        return nil unless v.positive?

        r = rates(id)
        return nil if r[3].to_f.positive? || r[6]

        m = max(id)
        m && m.positive? ? true : nil
      end

      # The current value, without writing anything.
      def current(id, now = @lib.now) = project_value(id.to_s, now)
      def available(id, now = @lib.now) = current(id, now) - reserved(id, now)

      # [value, interval anchor] at `now`. `factor` scales recovery and decay
      # (offline recovery).
      def project(id, now, factor: 1.0)
        v = project_value(id, now, factor: factor)
        [v, @proj_anchor]
      end

      # The value at `now` (the interval anchor is left in @proj_anchor):
      # no arrays, since reads are the most frequent operation.
      def project_value(id, now, factor: 1.0)
        d = defs.resource(id)
        emax = max(id)
        st = @res[id]
        if st.nil? || !st.key?("v")
          @proj_anchor = now
          return start_value(id)
        end

        v = st["v"]
        t = st["t"] || now
        cap = st["m"] || emax
        cap = d.min if cap < d.min
        @adv_anchor = st["a"] || t
        r = rates(id)
        hold = st["u"] && r[4].positive? ? st["u"] + r[4] : nil # recovery waits `delay` after the last use
        from = t
        if now > t
          loop do
            to = r[6] && r[6] > from && r[6] < now ? r[6] : now
            v = advance(v, from, to, r, hold, cap, factor, d.min)
            break if to >= now

            from = to
            r = compute_rates(id, to, r[7])
          end
        end
        @proj_anchor = @adv_anchor
        v = apply_capacity_policy(d, v, cap, emax) if (cap - emax).abs > 1e-9
        v.clamp(d.min, emax)
      end

      # One stretch of time at one set of rates.
      # The interval anchor moves in @adv_anchor.
      def advance(v, from, to, r, hold, cap, factor, min)
        anchor = @adv_anchor
        mode, q, interval, decay, = r
        start = hold && hold > from ? [hold, to].min : from
        q = 0.0 unless factor.positive?
        decay *= factor
        if mode == "interval"
          if q.positive? && to > start
            anchor = hold if hold && hold > anchor
            k = ((to - anchor) / interval).floor
            if k.positive?
              v = (v + k * q * factor).clamp(min, cap)
              anchor += k * interval
            end
          end
          v -= decay * (to - from)
        else
          # Before the delay ends only decay; then recovery and decay together.
          # Each piece is linear, so clamping at its end is exact.
          v = (v - decay * (start - from)).clamp(min, cap) if start > from
          v += (q * factor - decay) * (to - start)
        end
        v = v.clamp(min, cap)
        anchor = to if v >= cap # full: interval progress does not bank up
        @adv_anchor = anchor
        v
      end

      def apply_capacity_policy(d, v, old_max, new_max)
        case d.capacity_policy
        when "percent" then old_max.positive? ? v / old_max * new_max : new_max
        when "difference" then v + (new_max - old_max)
        else v
        end
      end

      # Writes the projected value back (before a change, or before a rate
      # changes). Returns the value.
      def settle!(id, now = @lib.now, factor: 1.0)
        id = id.to_s
        v, anchor = project(id, now, factor: factor)
        m = max(id)
        change_resource!(id) do |st|
          st["v"] = v
          st["t"] = now
          st["m"] = m
          st["a"] = anchor
          if st["rsv"]
            st["rsv"] = st["rsv"].reject { |_, (_, exp)| exp && exp <= now }
            st.delete("rsv") if st["rsv"].empty?
          end
          st.delete("u") if st["u"] && st["u"] + 1e6 < now # long past: no longer needed
        end
        v
      end

      # Shifts a resource's clock forward (online-only recovery: the time a
      # player was away counts for nothing).
      def skip_time!(id, seconds)
        st = @res[id.to_s] or return
        %w[t a u].each { |k| st[k] += seconds if st[k] }
      end

      def res_state!(id)
        id = id.to_s
        unless @res.key?(id)
          undo(:res, id, nil, false)
          @res[id] = {}
        end
        @res[id]
      end

      # Changes go through here so a transaction can put them back (the
      # state before the transaction's first change of it is logged once).
      # A value change does not change the rates: those are re-decided only
      # when something they depend on changes (see #refresh_rates!).
      def change_resource!(id)
        id = id.to_s
        st = @res[id]
        if @undo && !(@undo_res ||= {}).key?(id)
          @undo_res[id] = true
          undo(:res, id, st && deep_state(st), !st.nil?)
        else
          changed!
        end
        st = res_state!(id)
        yield st
        st
      end

      # Re-decides a resource's rates now (after a settle: it moved, sat
      # down, a condition changed).
      def refresh_rates!(id) = (@rates[id.to_s] = compute_rates(id.to_s))

      def deep_state(st) = st.key?("rsv") ? st.merge("rsv" => st["rsv"].transform_values(&:dup)) : st.dup

      def omit_resource!(id, omitted)
        id = id.to_s
        undo(:romit, id, nil, @romit.include?(id))
        omitted ? (@romit |= [id]) : @romit.delete(id)
        invalidate_resource!(id)
      end

      # One resource's displayable state.
      def resource_row(id, now: @lib.now)
        d = defs.resource(id) or return nil
        return nil unless has_resource?(id)

        v = current(id, now)
        m = max(id)
        mode, q, interval, decay, delay = rates(id)
        st = @res[id.to_s] || {}
        { "id" => d.id, "name" => d.name, "abbrev" => d.abbrev, "color" => d.color, "value" => v, "max" => m,
          "natural_max" => natural_max_cached(id), "base_max" => base_max(id), "capacity_progression" => capacity_progression(id),
          "min" => d.min, "reserved" => reserved(id, now), "regen" => { "mode" => mode, "amount" => q, "interval" => interval,
                                                                       "decay" => decay, "delay" => delay, "per_second" => net_rate(id).round(6) },
          "thresholds" => d.thresholds.select { |th| th.inside?(v, m) }.map(&:id),
          "reservations" => (st["rsv"] || {}).map { |tok, (amt, exp)| { "token" => tok, "amount" => amt, "expires_in" => exp && (exp - now).round(1) } },
          "modifiers" => %w[max regen decay].flat_map { |k| (by_stat["#{k}:#{d.id}"] || []).map { |m2| m2.describe(now) } } }
      end
    end
  end
end
