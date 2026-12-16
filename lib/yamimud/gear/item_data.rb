# frozen_string_literal: true

module YamiMUD
  module Gear
    # An item's own equipment state (Item#gear), saved with the item:
    #
    #   "o"      overrides of the prototype's gear fields (this item only)
    #   "n"      quantity (stacks)
    #   "dur"    current durability; "dloss" permanent loss of maximum
    #   "worn"   the equipment slots it occupies ("finger.2", "primary_hand")
    #   "own"    binding: {"mode": "character", "id": "Aria"}
    #   "enh"    enhancement levels {"sharpen": 2}
    #   "sock"   socketed attachments [{"type": "gem", "item": {...item...}}]
    #   "comp"   components {"blade": {...item...}} (component-built items)
    #   "aff"    random affixes from generation ["of_strength"]
    #   "rsv"    the crafting job holding it (it cannot move or be used)
    #   "name"   a custom or generated name; "desc" a generated description
    #   "crafted" {"by", "recipe", "at", "outcome", "inputs" => [[proto, qty], ...]}
    #   "hist"   creation and modification history [[time, event, detail], ...]
    #   "ld"     loaded ammunition of a weapon with a capacity: [proto id, count] (Combat reload)
    #   "org"    the economic region it was bought or made in (Economy: import and export taxes)
    #   "advr"   progression resources stored in it {"essence": 120} (Advancement, 0.23.0)
    #   "spec"   specializations {"brutality": 2} (Ascension, 1.0.0)
    #   "asc"    ascension record: "paid" {track => {level => cost}}, "sp" {spec => [cost per rank]},
    #            "ops" [[operation id, result]] (requests already carried out)
    #
    # The prototype is never changed through an item: an item's differences
    # live here, so items made from one prototype stay independent.
    module ItemData
      KEYS = %w[o n dur dloss worn own enh sock comp aff rsv name desc crafted hist ld org advr spec asc].freeze

      module_function

      # Lenient load: unknown or malformed parts are dropped (logged).
      def load(h)
        return nil unless h.is_a?(Hash)

        out = {}
        h.each do |k, v|
          next unless KEYS.include?(k)

          case k
          when "o"
            begin
              out["o"] = Gear.check_item!(v, "gear override")
            rescue ValidationError => e
              Log.warn("item gear override dropped: #{e.message}")
            end
          when "n"
            n = Integer(v, exception: false)
            out["n"] = n if n && n > 1
          when "dur", "dloss"
            f = Float(v, exception: false)
            out[k] = f if f&.finite? && f >= 0
          when "worn" then out["worn"] = Array(v).map(&:to_s).first(16) unless Array(v).empty?
          when "enh" then out["enh"] = v.to_h { |a, b| [a.to_s, b.to_i] }.select { |_, b| b.positive? } if v.is_a?(Hash)
          when "aff" then out["aff"] = Array(v).map(&:to_s).first(16)
          when "advr" # (stored progression resources: {"essence": 120})
            out["advr"] = v.to_h { |a, b| [a.to_s, Float(b, exception: false).to_f] }.select { |_, b| b.finite? && b.positive? } if v.is_a?(Hash)
          when "spec" # (specializations: {"brutality": 2})
            out["spec"] = v.to_h { |a, b| [a.to_s, b.to_i] }.select { |_, b| b.positive? } if v.is_a?(Hash)
          when "asc" then out["asc"] = v if v.is_a?(Hash)
          else out[k] = v
          end
        end
        out.empty? ? nil : out
      end

      def dump(g) = Gear.deep_copy(g)

      def get(item) = item.gear || EMPTY
      EMPTY = {}.freeze

      def qty(item) = (item.gear && item.gear["n"]) || 1
      def worn(item) = item.gear && item.gear["worn"]
      def worn?(item) = !worn(item).nil?
      def reserved(item) = item.gear && item.gear["rsv"]
      def bound(item) = item.gear && item.gear["own"]

      # Changes an item's gear state; keeps caches and the save in step.
      def change(item, history: nil)
        g = item.gear ? item.gear : {}
        yield g
        g.delete_if { |_, v| v.nil? || (v.respond_to?(:empty?) && v.empty?) }
        item.gear = g.empty? ? nil : g
        note(item, *history) if history
        item.gear_changed!
        item.world&.mark_dirty(item)
        item
      end

      MAX_HISTORY = 32

      def note(item, event, detail = nil, at: Process.clock_gettime(Process::CLOCK_REALTIME).round)
        g = (item.gear ||= {})
        h = (g["hist"] ||= [])
        h << [at, event.to_s, detail].compact
        h.shift while h.size > MAX_HISTORY
      end
    end
  end
end
