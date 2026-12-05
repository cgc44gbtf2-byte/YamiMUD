# frozen_string_literal: true

module YamiMUD
  module RPG
    # Pure functions from (definition, natural value, modifiers) to an
    # effective value. Deterministic: the same inputs give the same result
    # regardless of the order modifiers were stored in.
    #
    #   1. Stacking: modifiers are grouped by operation, stacking policy and
    #      the policy's group (definition, source, category or id; without a
    #      definition, "definition" groups all such modifiers together); each
    #      group keeps what its mode says (all, highest, lowest, latest, the
    #      first for unique, at most max_stacks for stack).
    #   2. Operations in the policy's order (default add, percent, mult,
    #      override); within one, by priority then id.
    #        add:      value + Σ
    #        percent:  value × (1 + Σ/100)        (compound: × each (1 + p/100))
    #        mult:     value × Π
    #        override: the highest-priority override replaces the value
    #   3. Clamped to the statistic's min..max, then rounded (policy, or the
    #      statistic's own decimals).
    module Calculator
      module_function

      def policy_of(m, defs) = defs.stacking[m.stacking] || defs.stacking["stack"]

      # Modifiers with the same key compete under their stacking policy.
      def group_key(m, defs, pol = policy_of(m, defs))
        part = case pol.group_by
               # Modifiers without a definition share one group (so ad-hoc
               # "highest" modifiers on a statistic do compete).
               when "definition" then m.definition || ""
               when "source" then m.source
               when "category" then m.category
               else m.id
               end
        [m.stat, m.op, pol.id, part]
      end

      def active(mods, defs)
        # Common case: everything simply stacks (no grouping to resolve).
        return mods if mods.all? { |m| (pol = policy_of(m, defs)).mode == "stack" && pol.max_stacks.nil? }

        groups = {}
        mods.each do |m|
          pol = policy_of(m, defs)
          (groups[group_key(m, defs, pol)] ||= [pol, []])[1] << m
        end
        out = []
        groups.each_value do |pol, list|
          case pol.mode
          when "stack"
            list = list.sort_by { |m| [m.applied_at, m.id] }
            out.concat(pol.max_stacks ? list.last(pol.max_stacks) : list)
          when "highest" then out << list.max_by { |m| [m.value, m.applied_at, m.id] }
          when "lowest" then out << list.min_by { |m| [m.value, -m.applied_at, m.id] }
          when "latest" then out << list.max_by { |m| [m.applied_at, m.id] }
          when "unique" then out << list.min_by { |m| [m.applied_at, m.id] }
          end
        end
        out
      end

      def natural(stat, base, progression, defs)
        finish(stat, base.to_f + progression.to_f, defs)
      end

      # trace: an Array to receive the steps (for previews), or nil.
      def effective(stat, natural, mods, defs, trace: nil)
        policy = defs.policy
        v = natural.to_f
        trace&.push({ "step" => "natural", "value" => natural })
        counted = mods.empty? ? mods : active(mods, defs)
        if trace
          ignored = mods - counted
          trace.push({ "step" => "stacking", "ignored" => ignored.map(&:id) }) unless ignored.empty?
        end
        by_op = counted.group_by(&:op)
        policy.order.each do |op|
          list = by_op[op] or next
          list = list.sort { |a, b| (a.priority <=> b.priority).nonzero? || (a.id <=> b.id) } if list.size > 1
          before = v
          case op
          when "add" then list.each { |m| v += m.value }
          when "percent"
            if policy.percent_mode == "compound"
              list.each { |m| v *= 1 + (m.value / 100.0) }
            else
              v *= 1 + (list.sum(&:value) / 100.0)
            end
          when "mult" then list.each { |m| v *= m.value }
          when "override" then v = list.max_by { |m| [m.priority, m.applied_at, m.id] }.value
          end
          trace&.push({ "step" => op, "modifiers" => list.map(&:id), "from" => before, "to" => v })
        end
        result = finish(stat, v, defs)
        trace&.push({ "step" => "clamp and round", "min" => stat.min, "max" => stat.max, "value" => result })
        result
      end

      def finish(stat, v, defs)
        v = v.positive? ? stat.max : stat.min unless v.finite?
        round(stat.clamp(v), stat, defs.policy)
      end

      def round(v, stat, policy)
        d = stat.decimals || policy.decimals
        r = case policy.rounding
            when "none" then v
            # The epsilon keeps 2.3 (stored as 2.2999…) from flooring to 2.2.
            when "floor" then ((v * (10**d)) + 1e-9).floor / (10.0**d)
            when "ceil" then ((v * (10**d)) - 1e-9).ceil / (10.0**d)
            else v.round(d)
            end
        policy.rounding != "none" && d.zero? ? r.to_i : r
      end
    end
  end
end
