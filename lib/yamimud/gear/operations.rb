# frozen_string_literal: true

require "digest"

module YamiMUD
  module Gear
    # The operation ids every advancement, ascension, specialization and
    # reversion was carried out under (engine.gear.operations), saved with
    # the snapshot (data/gear/operations.json) in the same write as the
    # items it changed. A request with an id already here changes nothing
    # and gets the first result back, whatever happened to the item since
    # (split, transformed, destroyed, moved, a restart).
    #
    # Ids are never forgotten: only the oldest results are thinned to a
    # marker (KEEP_RESULTS kept), so a history that is trimmed can never
    # make an operation executable again.
    class Operations
      FILE = "gear/operations.json"
      KEEP_RESULTS = 2000
      DONE = { "outcome" => "done" }.freeze

      def initialize(system)
        @g = system
        @ops = {}
        @results = 0
        @loaded = false
      end

      def world = @g.world
      def size = @ops.size

      def load!
        return if @loaded

        doc = world.pending_document(FILE)
        doc = nil if doc == :deleted
        doc ||= @g.engine.store.read_json(FILE) || {}
        @ops = (doc["ops"].is_a?(Hash) ? doc["ops"] : {}).to_h { |k, v| [k.to_s, v.is_a?(Hash) ? v : 1] }
        @results = @ops.count { |_, v| v.is_a?(Hash) }
        @loaded = true
      end

      def reset! = (@loaded = false) && load!

      def seen?(op) = op && @ops.key?(op.to_s)

      # The first result, or a marker when only its id is left.
      def result(op)
        r = @ops[op.to_s]
        r.is_a?(Hash) ? Gear.deep_copy(r) : DONE.dup
      end

      # Records an operation inside the economy unit that did it (gone again
      # if the unit fails).
      def note!(op, result)
        return unless op

        key = op.to_s
        return if @ops.key?(key)

        eco = @g.engine.economy
        @ops[key] = result.slice(*%w[outcome level track tier specialization rank to kind item replaced]).compact
        @results += 1
        eco.on_rollback do
          @results -= 1 if @ops.delete(key).is_a?(Hash)
          save!
        end
        thin!
        save!
      end

      def save! = world.queue_write(FILE, -> { { "format" => 1, "ops" => @ops } })

      private

      def thin!
        return if @results <= KEEP_RESULTS

        @ops.each do |k, v|
          break if @results <= KEEP_RESULTS
          next unless v.is_a?(Hash)

          @ops[k] = 1
          @results -= 1
        end
      end
    end
  end
end
