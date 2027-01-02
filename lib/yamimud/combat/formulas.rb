# frozen_string_literal: true

module YamiMUD
  module Combat
    # The reference formulas, driven by combat_policy numbers. Everything is
    # bounded: contests are ratios (never one statistic alone), statistic
    # bonuses saturate (weight * s / (s + ref): at most `weight`, never
    # exponential), every result is clamped and finite.
    module Formulas
      module_function

      # Weighted sum of effective statistics of one side. `who` is a Side
      # (combatant + controller) or a single entity. A weight key names a
      # statistic of the combatant ("speed", "combatant.speed") or of the
      # controller ("controller.reflexes"): a controller counts only where
      # a policy names it. Statistics a game removed count as 0. With a
      # traced context, each value is recorded under its source.
      def weighted(sys, who, weights, ctx = nil, label = nil, roles = ATTACKER)
        return 0.0 if weights.nil? || weights.empty?

        traced = ctx&.trace?
        side = who.is_a?(Side)
        total = 0.0
        weights.each do |key, w|
          stat, ctl = parse_key(key)
          e = if ctl then side ? who.controller : who
              else side ? who.combatant : who
              end
          # A combatant whose statistics are not a person's (a mech: what
          # "reflexes" means for it is its responsiveness, and maybe its
          # pilot's reflexes) answers through its control policy.
          if !ctl && e && (map = sys.stat_map(e)) && (m = map[stat])
            v = mapped(sys, who, e, m, ctx, label, roles, traced)
          else
            v = e ? sys.stat(e, stat) : 0.0
            ctx.note(ctl ? roles[1] : roles[0], "#{label}.#{stat}", v) if traced
          end
          total += v * w.to_f if v.positive?
        end
        total
      end

      # The value of a mapped statistic: its weights over the combatant's
      # own statistics and, only where named, its controller's.
      def mapped(sys, who, e, weights, ctx, label, roles, traced)
        total = 0.0
        weights.each do |key, w|
          stat, ctl = parse_key(key)
          src = ctl ? (who.is_a?(Side) ? who.controller : sys.controller_of(e)) : e
          v = src ? sys.stat(src, stat) : 0.0
          ctx.note(ctl ? roles[1] : roles[0], "#{label}.#{stat}", v) if traced
          total += v * w.to_f if v.positive?
        end
        total
      end

      ATTACKER = %i[combatant controller].freeze
      DEFENDER = %i[target target_controller].freeze

      # Weight keys are few and fixed: each is parsed once.
      KEYS = {}
      KEYS_LOCK = Mutex.new

      def parse_key(key)
        KEYS[key] || KEYS_LOCK.synchronize do
          k = key.to_s
          KEYS.clear if KEYS.size > 10_000
          KEYS[key] = if k.start_with?("controller.")
                        [k.delete_prefix("controller.").freeze, true].freeze
                      else
                        [k.delete_prefix("combatant.").freeze, false].freeze
                      end
        end
      end

      def resolve(who, key)
        stat, ctl = parse_key(key)
        if ctl
          [who.is_a?(Side) ? who.controller : who, stat, true]
        else
          [who.is_a?(Side) ? who.combatant : who, stat, false]
        end
      end

      # A contest: 0.5 when even, towards 0 or 1 as one side outweighs the
      # other. ref keeps small numbers from swinging it wildly.
      def ratio(a, d, ref)
        a = [a.to_f, 0.0].max
        d = [d.to_f, 0.0].max
        (a + ref) / (a + d + (2 * ref))
      end

      # base shifted by the contest, within [min, max].
      def chance(base, r, spread, min, max)
        Combat.num(base.to_f + (spread.to_f * (r - 0.5) * 2), min.to_f, max.to_f)
      end

      # Time factor of a statistic: 1 at ref, smaller when higher (faster),
      # bounded by the policy.
      def time_factor(value, ref, lo, hi, curve = 1.0)
        v = [value.to_f, 0.0].max
        Combat.num((2.0 * ref / (ref + v))**curve.to_f, lo.to_f, hi.to_f)
      end

      # Saturating bonus: sum of weight * s / (s + ref), statistics named as
      # in #weighted (combatant unless "controller.").
      def bonus(sys, who, weights, ref, ctx = nil, label = nil, roles = ATTACKER)
        return 0.0 if weights.nil? || weights.empty?

        weights.sum do |key, w|
          e, stat, ctl = resolve(who, key.to_s)
          v = e ? [sys.stat(e, stat), 0.0].max : 0.0
          ctx&.note(ctl ? roles[1] : roles[0], "#{label}.#{stat}", v)
          w.to_f * v / (v + ref)
        end
      end

      # A roll in [0, 1): uniform at random 1, always 0.5 at random 0
      # (deterministic combat), in between narrowing towards the middle.
      def roll(rng, random)
        r = rng.rand
        0.5 + ((r - 0.5) * random.to_f)
      end

      def round(v, how)
        case how
        when "floor" then v.floor
        when "ceil" then v.ceil
        when "none" then v.round(3)
        else v.round
        end
      end

      # Wilson score interval for a proportion (simulation reports).
      def wilson(successes, n, z = 1.96)
        return [0.0, 0.0] if n.zero?

        p = successes.to_f / n
        d = 1 + (z * z / n)
        c = (p + (z * z / (2 * n))) / d
        h = z * Math.sqrt((p * (1 - p) / n) + (z * z / (4 * n * n))) / d
        [[c - h, 0.0].max.round(4), [c + h, 1.0].min.round(4)]
      end
    end

    # Deterministic event ordering for combat: a min-heap ordered by time,
    # then phase order, then priority, then a stable participant key, then
    # insertion. The live game drives it from the engine scheduler (one
    # task for the earliest event); simulations drive it with a virtual
    # clock, so both run the same code in the same order.
    class Timeline
      Event = Struct.new(:at, :order, :priority, :key, :seq, :callable, :cancelled, :label) do
        # It lets go of its work at once: a cancelled one may lie in the heap
        # until the next fight, and kept whoever it was about.
        def cancel!
          self.callable = nil
          self.cancelled = true
        end

        def <=>(other)
          c = at <=> other.at
          return c unless c.zero?

          c = order <=> other.order
          return c unless c.zero?

          c = other.priority <=> priority
          return c unless c.zero?

          c = key <=> other.key
          c.zero? ? seq <=> other.seq : c
        end
      end

      attr_reader :clock

      def initialize(clock:, on_change: nil)
        @clock = clock
        @heap = []
        @seq = 0
        @on_change = on_change
        @after_batch = nil
      end

      attr_writer :on_change, :after_batch

      def now = @clock.call
      def size = @heap.count { |e| !e.cancelled }
      def empty? = size.zero?

      def at(time, order: 5, priority: 0, key: "", label: nil, &blk)
        e = Event.new(time.to_f, order, priority, key.to_s, @seq += 1, blk, false, label)
        push(e)
        @on_change&.call(e.at) if @heap.first.equal?(e)
        e
      end

      def after(delay, **kw, &blk) = at(now + [delay.to_f, 0.0].max, **kw, &blk)

      def next_at
        pop while (top = @heap.first) && top.cancelled
        @heap.first&.at
      end

      # Runs every event due by `upto`, a batch of equal times at a time;
      # after each batch the after_batch callback runs (simultaneous
      # outcomes such as two fighters felling each other). Returns the
      # number run.
      # Runs what is due, one instant at a time (an instant is never split).
      # budget: stop after the instant during which that many seconds of
      # wall time have passed; the rest runs on the next call.
      def run_due(upto = now, max: 100_000, budget: nil)
        ran = 0
        stop_at = budget ? Process.clock_gettime(Process::CLOCK_MONOTONIC) + budget : nil
        while ran < max && (t = next_at) && t <= upto
          break if stop_at && ran.positive? && Process.clock_gettime(Process::CLOCK_MONOTONIC) > stop_at

          while (top = @heap.first) && top.at == t
            e = pop
            next if e.cancelled

            ran += 1
            begin
              e.callable.call
            rescue StandardError => err
              Log.exception(err, "combat event #{e.label}")
            end
          end
          @after_batch&.call(t)
        end
        ran
      end

      def clear = @heap.clear

      private

      def push(e)
        @heap << e
        i = @heap.size - 1
        while i.positive?
          parent = (i - 1) / 2
          break unless (@heap[i] <=> @heap[parent]).negative?

          @heap[i], @heap[parent] = @heap[parent], @heap[i]
          i = parent
        end
      end

      def pop
        return nil if @heap.empty?

        top = @heap.first
        last = @heap.pop
        unless @heap.empty?
          @heap[0] = last
          i = 0
          loop do
            l = (2 * i) + 1
            r = l + 1
            s = i
            s = l if l < @heap.size && (@heap[l] <=> @heap[s]).negative?
            s = r if r < @heap.size && (@heap[r] <=> @heap[s]).negative?
            break if s == i

            @heap[i], @heap[s] = @heap[s], @heap[i]
            i = s
          end
        end
        top
      end
    end
  end
end
