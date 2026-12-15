# frozen_string_literal: true

module YamiMUD
  module Notes
    # Reading (mixed into Notes::System): which boards a character has,
    # notes in order and by thread, pages, search, unread tracking,
    # subscriptions and bookmarks. Everything goes through Access: nothing
    # lists, counts, finds or mentions a note on a board the reader can't
    # read.
    module Reading
      # The boards `c` can read: where they are (`here`), or anywhere they
      # could read from (subscriptions, notifications, summaries).
      def boards_for(c, here: true)
        return [] unless active? && c.is_a?(Character)

        @defs.all(:board).values.select do |b|
          next false if b["listed"] == false && !staff?(c) && !member?(c, b)

          can?(c, b, "read", here: here)
        end
      end

      def find_board(c, word, here: true)
        w = word.to_s.strip.downcase
        raise ValidationError, "Which board?" if w.empty?

        list = boards_for(c, here: here)
        b = list.find { |x| x.id == w || x.name.downcase == w } ||
            list.find { |x| x.id.start_with?(w) || x.name.downcase.start_with?(w) }
        return b if b

        # a board that exists but isn't here, or isn't theirs: say only what they may know
        other = @defs.find(:board, w)
        raise ValidationError, (other && can?(c, other, "read", here: false) ? "#{other.name} isn't here." : "There is no such board.")
      end

      # Notes `c` sees on a board, oldest first; pinned ones listed apart.
      def visible_notes(c, board, archived: false)
        d = @boards[board.id] or return []
        d.sorted.select { |n| archived ? n.archived? : n.published? }
      end

      def unread?(c, board, n, pr = nil)
        pr ||= person(c)
        n.author_id != c.id && !pr.read?(board.id, n.num)
      end

      def unread_count(c, board, pr = nil)
        d = @boards[board.id] or return 0
        pr ||= person(c)
        hw = pr.read.dig(board.id, "hw").to_i
        d.notes.each_value.count { |n| n.num > hw && n.published? && unread?(c, board, n, pr) }
      end

      def letters_for(c)
        d = @boards[LETTERS] or return []
        d.sorted.select { |n| letter_party?(c, n) && !n.deleted? }
      end

      def unread_letters(c, pr = nil)
        pr ||= person(c)
        letters_for(c).count { |n| n.author_id != c.id && !pr.read?(LETTERS, n.num) }
      end

      def mark_read(c, board_id, n)
        pr = person(c)
        d = @boards[board_id]
        dirty_person!(pr) if pr.mark_read(board_id, n.num, d&.notes&.keys&.sort)
        protocol_dirty(c)
      end

      def catch_up(c, board)
        d = @boards[board.id] or return 0
        top = d.notes.keys.max.to_i
        pr = person(c)
        pr.catch_up(board.id, top)
        dirty_person!(pr)
        protocol_dirty(c)
        top
      end

      # A note to read (marked read).
      def read_note(c, board, num)
        board = board_def!(board)
        check!(c, board, "read")
        n = data(board.id)[num.to_i]
        raise ValidationError, "There is no note #{num} on #{board.name}." unless n && note_visible?(c, board, n, archived: true)

        mark_read(c, board.id, n)
        publish(:note_read, note: n, board: board.id, reader: c)
        n
      end

      def read_letter(c, num)
        n = data(LETTERS)[num.to_i]
        raise ValidationError, "You have no letter #{num}." unless n && letter_party?(c, n) && !n.deleted?

        mark_read(c, LETTERS, n)
        n
      end

      # The next unread note: on one board, or on any subscribed or
      # important board the reader can read from here.
      def next_unread(c, board = nil)
        pr = person(c)
        boards = board ? [board] : boards_for(c).select { |b| subscribed?(c, b, pr) || b["important"] }
        boards.each do |b|
          d = @boards[b.id] or next
          hw = pr.read.dig(b.id, "hw").to_i
          n = d.sorted.find { |x| x.num > hw && x.published? && unread?(c, b, x, pr) }
          return [b, n] if n
        end
        nil
      end

      # A thread: the root note and every reply under it, depth first.
      def thread(c, board, num)
        check!(c, board, "read")
        d = data(board.id)
        n = d[num.to_i] or raise ValidationError, "There is no note #{num} on #{board.name}."
        root = d[n.root || n.num] || n
        out = []
        walk = lambda do |x, depth|
          out << [x, depth] if note_visible?(c, board, x, archived: true) || x.deleted?
          d.replies(x.num).each { |r| walk.call(r, depth + 1) } if depth < 30
        end
        walk.call(root, 0)
        out
      end

      # Search notes `c` may read: on one board or all of theirs (letters
      # their own). text matches subject or body; author, subject, since
      # and before narrow it. At most `limit` results, newest first.
      def search(c, board: nil, text: nil, author: nil, subject: nil, since: nil, before: nil, archived: true, limit: 50)
        # (only boards readable from where they are: a physical board's
        # notes aren't searched from afar)
        boards = board ? [board] : boards_for(c)
        boards.each { |b| check!(c, b, "read") } if board
        q = text.to_s.downcase.strip
        a = author.to_s.downcase.strip
        s = subject.to_s.downcase.strip
        raise ValidationError, "Search for what?" if q.empty? && a.empty? && s.empty? && since.nil? && before.nil?

        out = []
        boards.each do |b|
          d = @boards[b.id] or next
          d.each do |n|
            next unless n.published? || (archived && n.archived?)
            subj = subject_of(b, n).downcase # (a deleted parent's subject is no clue)
            next unless q.empty? || subj.include?(q) || body_of(b, n).downcase.include?(q)
            next unless s.empty? || subj.include?(s)
            next unless a.empty? || (!n.anonymous && n.author.to_s.downcase.start_with?(a))
            next if since && n.created.to_f < since
            next if before && n.created.to_f >= before

            out << [b, n]
          end
        end
        if policy("letters") && board.nil?
          letters_for(c).each do |n|
            next unless (q.empty? || n.subject.downcase.include?(q) || n.body.downcase.include?(q)) && (s.empty? || n.subject.downcase.include?(s))
            next unless a.empty? || n.author.to_s.downcase.start_with?(a)
            next if (since && n.created.to_f < since) || (before && n.created.to_f >= before)

            out << [letters_board, n]
          end
        end
        @stats[:searches] += 1
        out.sort_by { |_, n| -n.created.to_f }.first(limit)
      end

      # -- subscriptions and bookmarks -------------------------------------------------------------

      def subscribed?(c, board, pr = nil)
        pr ||= person(c)
        return true if pr.subs.include?(board.id)

        board["subscribed"] && !pr.unsubs.include?(board.id)
      end

      def subscribe(c, board, on)
        check!(c, board, "read", here: false)
        pr = person(c)
        if on
          pr.subs |= [board.id]
          pr.unsubs -= [board.id]
        else
          pr.subs -= [board.id]
          pr.unsubs |= [board.id] if board["subscribed"]
        end
        dirty_person!(pr)
        publish(:note_subscription, character: c, board: board.id, on: on)
        protocol_dirty(c)
        on
      end

      def bookmark(c, board, num, label = nil)
        n = read_note_quiet(c, board, num)
        pr = person(c)
        raise ValidationError, "That is bookmarked already." if pr.bookmarks.any? { |x| x["board"] == board.id && x["num"] == n.num }
        raise ValidationError, "You have too many bookmarks (100)." if pr.bookmarks.size >= 100

        pr.bookmarks << { "board" => board.id, "num" => n.num, "at" => now.round, "label" => label.to_s.strip[0, 60] }.reject { |_, v| v == "" }
        dirty_person!(pr)
        n
      end

      def unbookmark(c, index)
        pr = person(c)
        i = index.to_i - 1
        raise ValidationError, "You have no bookmark #{index}." unless i >= 0 && i < pr.bookmarks.size

        pr.bookmarks.delete_at(i)
        dirty_person!(pr)
      end

      # Bookmarks still readable (a board or note gone, or out of reach,
      # shows as such without its content).
      def bookmarks(c)
        person(c).bookmarks.map do |bm|
          b = @defs.board(bm["board"])
          n = b && @boards[b.id]&.[](bm["num"])
          ok = b && n && can?(c, b, "read", here: false) && note_visible?(c, b, n, archived: true)
          [bm, ok ? b : nil, ok ? n : nil]
        end
      end

      def read_note_quiet(c, board, num)
        check!(c, board, "read", here: false)
        n = data(board.id)[num.to_i]
        raise ValidationError, "There is no note #{num} on #{board.name}." unless n && note_visible?(c, board, n, archived: true)

        n
      end
    end
  end
end
