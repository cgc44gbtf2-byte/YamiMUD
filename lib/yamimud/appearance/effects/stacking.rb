# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Stacking and priority: deterministic resolution of what is in force.
    # (part of Appearance::Effects; see appearance/effects.rb)
    module Effects
      # Deterministic: highest priority first (then order, then id).
      # Suppressions, replacements, temporary overrides, one per exclusive
      # group, one per effect, and at most `max`.
      def resolve_stack(list, max)
        list = list.sort_by { |a| [-(a.defn["priority"] || 0), a.defn["order"] || 0, a.id, a.item&.id.to_s] }
        ids = list.map(&:id)
        list = list.reject { |a| Array(a.defn["suppressed_by"]).any? { |s| ids.include?(s) && s != a.id } }
        gone = list.flat_map { |a| Array(a.defn["replaces"]) }
        list = list.reject { |a| gone.include?(a.id) }
        overrides = list.select { |a| a.until && a.defn["override"] && a.defn["group"] }.map { |a| a.defn["group"] }
        list = list.reject { |a| overrides.include?(a.defn["group"]) && !(a.until && a.defn["override"]) }
        groups = {}
        seen = {}
        out = []
        list.each do |a|
          gkey = a.defn["group"] && [a.item&.id, a.defn["group"]]
          next if gkey && groups[gkey]
          next if seen[[a.item&.id, a.id]]

          groups[gkey] = true if gkey
          seen[[a.item&.id, a.id]] = true
          out << a
        end
        max.positive? ? out.first(max) : out
      end
    end
  end
end
