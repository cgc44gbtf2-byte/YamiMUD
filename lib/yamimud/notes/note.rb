# frozen_string_literal: true

module YamiMUD
  module Notes
    # One note (a post, a reply, a letter). Its number on its board never
    # changes and is never given to another note: deleting a note leaves a
    # gap (and, for a while, a tombstone moderators can see).
    class Note
      FIELDS = %w[num board author_id author account anonymous subject body created edited edited_by edits parent root status
                  pinned locked expires type fields to to_names forwarded deleted class mentions].freeze
      attr_accessor(*FIELDS.map(&:to_sym))

      def initialize(**h) = h.each { |k, v| public_send(:"#{k}=", v) }

      def self.from_h(h)
        n = new
        FIELDS.each { |f| n.public_send(:"#{f}=", h[f]) if h.key?(f) }
        n.num = n.num.to_i
        n.status ||= "published"
        n
      end

      def to_h = FIELDS.to_h { |f| [f, public_send(f)] }.reject { |_, v| v.nil? || v == false || v == [] || v == {} }

      def ref = "#{board} #{num}"
      def published? = status == "published"
      def archived? = status == "archived"
      def deleted? = status == "deleted"
      def letter? = !to.nil?
      def reply? = !parent.nil?
    end

    # Unsaved changes, by revision: every change bumps `rev`; a write
    # that the store confirms records the revision it carried
    # (`saved!`). Dirty until a confirmed write carried the latest
    # revision, so a failed write (or one overtaken by a newer change)
    # never loses anything.
    module Tracked
      def rev = @rev ||= 0
      def saved_rev = @saved_rev ||= 0
      def dirty = rev > saved_rev

      # true: a change; false: everything is saved (loading)
      def dirty=(on)
        on ? (@rev = rev + 1) : (@saved_rev = rev)
      end

      def saved!(r) = (@saved_rev = [saved_rev, r].max)
    end

    # A board's notes: by number, in order, and by thread.
    class BoardData
      include Tracked
      attr_reader :id, :notes, :children, :gone
      attr_accessor :seq

      def initialize(id, seq: 0)
        @id = id
        @seq = seq
        @notes = {}
        @children = Hash.new { |h, k| h[k] = [] }
        # Notes removed for good that still have replies: what their
        # replies may repeat, as digests only (docs/NOTES.md#notes):
        # num => {"p" => parent, "s" => subject digest, "q" => [quote length, quote digest]}
        @gone = {}
      end

      def self.from_h(id, h)
        b = new(id, seq: h["seq"].to_i)
        Array(h["notes"]).each do |nh|
          n = Note.from_h(nh)
          n.board = id
          b.add(n)
        end
        (h["gone"].is_a?(Hash) ? h["gone"] : {}).each do |k, v|
          next unless v.is_a?(Hash) && k.to_i.positive?

          b.gone[k.to_i] = { "p" => v["p"]&.to_i, "s" => v["s"].to_s, "q" => Array(v["q"]).first(2) }.compact
        end
        b.seq = [b.seq, b.notes.keys.max.to_i].max
        b
      end

      GONE_MAX = 5000

      def to_h
        h = { "format" => 1, "board" => @id, "seq" => @seq, "notes" => @notes.values.map(&:to_h) }
        h["gone"] = @gone.transform_keys(&:to_s) unless @gone.empty?
        h
      end

      # Keeps what a removed note's replies may repeat (digests), while
      # it still has replies; at most GONE_MAX, the oldest go first.
      def remember_gone(num, entry)
        @gone[num] = entry
        @gone.delete(@gone.keys.min) while @gone.size > GONE_MAX
      end

      def next_num = (@seq += 1)

      def add(n)
        @notes[n.num] = n
        @children[n.parent] << n.num if n.parent
        n
      end

      def remove(n)
        @notes.delete(n.num)
        @children[n.parent]&.delete(n.num) if n.parent
      end

      def [](num) = @notes[num.to_i]
      def size = @notes.size
      def count(status = "published") = @notes.each_value.count { |n| n.status == status }
      def each(&) = @notes.each_value(&)
      def sorted = @notes.values.sort_by(&:num)
      def replies(num) = @children.key?(num) ? @children[num].map { |x| @notes[x] }.compact.sort_by(&:num) : []
    end

    # What one character keeps: journal entries and folders, drafts, what
    # they have read, subscriptions, bookmarks and notification
    # preferences. Read by no one else (staff only through moderation,
    # audited).
    class Person
      include Tracked
      attr_reader :id
      attr_accessor :name, :journal, :folders, :drafts, :read, :subs, :unsubs, :bookmarks, :prefs, :jseq, :dseq

      def initialize(id, name = nil)
        @id = id
        @name = name
        @journal = {}
        @folders = {}
        @drafts = {}
        @read = {}
        @subs = []
        @unsubs = []
        @bookmarks = []
        @prefs = {}
        @jseq = 0
        @dseq = 0
      end

      def self.from_h(id, h)
        p = new(id, h["name"])
        p.journal = (h["journal"] || {}).to_h { |k, v| [k.to_i, v] }
        p.folders = h["folders"] || {}
        p.drafts = (h["drafts"] || {}).to_h { |k, v| [k.to_i, v] }
        p.read = h["read"] || {}
        p.subs = Array(h["subs"])
        p.unsubs = Array(h["unsubs"])
        p.bookmarks = Array(h["bookmarks"])
        p.prefs = h["prefs"] || {}
        p.jseq = [h["jseq"].to_i, p.journal.keys.max.to_i].max
        p.dseq = [h["dseq"].to_i, p.drafts.keys.max.to_i].max
        p
      end

      def to_h
        { "format" => 1, "id" => @id, "name" => @name, "journal" => @journal.transform_keys(&:to_s), "folders" => @folders,
          "drafts" => @drafts.transform_keys(&:to_s), "read" => @read, "subs" => @subs, "unsubs" => @unsubs,
          "bookmarks" => @bookmarks, "prefs" => @prefs, "jseq" => @jseq, "dseq" => @dseq }
      end

      def empty? = @journal.empty? && @drafts.empty? && @read.empty? && @subs.empty? && @unsubs.empty? && @bookmarks.empty? && @prefs.empty? && @folders.empty?

      # Read tracking: everything up to a high-water mark, plus the numbers
      # above it read out of order (folded into the mark as it fills).
      def read?(board, num)
        r = @read[board] or return false
        num <= r["hw"].to_i || Array(r["r"]).include?(num)
      end

      def mark_read(board, num, nums_above = nil)
        r = (@read[board] ||= { "hw" => 0, "r" => [] })
        return false if num <= r["hw"].to_i || r["r"].include?(num)

        r["r"] << num
        fold(r, nums_above)
        self.dirty = true
      end

      # Everything on a board up to `num` read.
      def catch_up(board, num)
        r = (@read[board] ||= { "hw" => 0, "r" => [] })
        return if r["hw"].to_i >= num

        r["hw"] = num
        r["r"].reject! { |x| x <= num }
        self.dirty = true
      end

      # `existing`: the board's note numbers, ascending (gaps are notes
      # deleted: they count as read).
      def fold(r, existing)
        r["r"].sort!
        if existing
          ex = existing.select { |x| x > r["hw"] }
          while (nxt = ex.first) && r["r"].include?(nxt)
            r["hw"] = nxt
            r["r"].delete(nxt)
            ex.shift
          end
        end
        r["r"] = r["r"].last(5000)
      end
    end
  end
end
