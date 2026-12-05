# frozen_string_literal: true

module YamiMUD
  module Studio
    # Undo and redo within a draft. Each studio edit records snapshots
    # (JSON) of what it touched before and after; undo puts the "before"
    # back, redo the "after". A history belongs to one draft object: when
    # the draft is published, discarded or replaced, its history goes with
    # it. Histories are kept in memory (a restart clears them; the drafts
    # themselves persist).
    #
    # Undo refuses (409) when what it would restore has changed since the
    # edit, for example because another builder edited the same room;
    # `force` overrides.
    class History
      LIMIT = 100

      Entry = Struct.new(:label, :by, :at, :parts, :before, :after, keyword_init: true)

      # Kept on the draft object itself, so it lives exactly as long as the draft.
      def self.for(holder)
        holder.instance_variable_get(:@studio_history) || holder.instance_variable_set(:@studio_history, new)
      end

      attr_reader :undo_stack, :redo_stack

      def initialize
        @undo_stack = []
        @redo_stack = []
      end

      def push(label:, by:, parts:, before:, after:)
        @undo_stack << Entry.new(label: label, by: by.to_s.downcase, at: Time.now.utc.iso8601, parts: parts, before: before, after: after)
        @undo_stack.shift while @undo_stack.size > LIMIT
        @redo_stack.reject! { |e| e.by == by.to_s.downcase }
      end

      # One builder's view: their own most recent edits first. Several
      # builders share a draft, and each undoes only their own edits.
      def summary(by = nil)
        mine = ->(list) { (by ? list.select { |e| e.by == by.to_s.downcase } : list).last(20).reverse }
        row = ->(e) { { "label" => e.label, "by" => e.by, "at" => e.at } }
        { "undo" => mine.(@undo_stack).map(&row), "redo" => mine.(@redo_stack).map(&row) }
      end

      # direction :undo or :redo, for the edits of `by`. `current` maps a
      # part to its snapshot now; `apply` puts a snapshot back. Refused
      # (Conflict) when a part changed since the edit, e.g. because
      # another builder edited it later, unless forced.
      def step(direction, by:, force:, current:, apply:)
        from, to = direction == :undo ? [@undo_stack, @redo_stack] : [@redo_stack, @undo_stack]
        who = by.to_s.downcase
        index = from.rindex { |e| e.by == who } or raise ValidationError, "nothing to #{direction}"
        entry = from[index]
        expected = direction == :undo ? entry.after : entry.before
        restore = direction == :undo ? entry.before : entry.after
        now = entry.parts.map { |part| current.(part) }
        if now != expected && !force
          raise Conflict.new("'#{entry.label}' was changed again since (by another edit); #{direction} with force to overwrite",
                             { "label" => entry.label })
        end
        entry.parts.zip(restore).each { |part, snap| apply.(part, snap) }
        from.delete_at(index)
        to << entry
        entry
      end
    end
  end
end
