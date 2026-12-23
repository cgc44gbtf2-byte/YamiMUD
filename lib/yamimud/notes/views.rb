# frozen_string_literal: true

module YamiMUD
  module Notes
    # How boards, notes, letters, journals and written items look (mixed
    # into Notes::System): one rendering for the commands and the Studio's
    # live previews, through the presentation system (the reader's width,
    # theme, screen-reader setting and pages). Note text is shown as
    # written, escaped (Posting#shown).
    module Views
      def fmt_for(viewer) = viewer.is_a?(Presentation::Format) ? viewer : @engine.presentation.format_for(viewer)

      # A note's replies; none in a preview (a sample never reaches live notes).
      def replies_of(board, n)
        return [] if @previewing

        (d = @boards[board.id]) ? d.replies(n.num) : []
      end

      DELETED_SUBJECT = "[deleted]"
      MAX_DEPTH = 30

      def board_data_of(board, n) = @boards[(n.board || board&.id).to_s]

      # The ancestors of a reply whose words are gone (deleted notes, or
      # notes removed for good, known by their digests), nearest first:
      # [note or gone entry, ...].
      def gone_ancestors(board, n)
        d = board_data_of(board, n) or return []
        out = []
        num = n.parent
        MAX_DEPTH.times do
          break unless num

          if (a = d[num])
            out << a if a.deleted?
            num = a.parent
          elsif (g = d.gone[num])
            out << g
            num = g["p"]
          else
            break
          end
        end
        out
      end

      # The subject as a reader may see it: a deleted note's is gone, and
      # so is a reply's (at any depth) when it only repeats that of a
      # deleted or removed ancestor ("Re: <subject>"); staff viewing as
      # staff see it as written.
      def subject_of(board, n, staff: false)
        return n.subject if staff
        return DELETED_SUBJECT if n.deleted?
        return n.subject if !n.parent || @previewing

        bare = bare_subject(n.subject)
        hit = gone_ancestors(board, n).any? do |a|
          a.is_a?(Hash) ? a["s"] == text_digest(bare) : bare_subject(a.subject) == bare
        end
        hit ? "Re: #{DELETED_SUBJECT}" : n.subject
      end

      QUOTE_GONE = "(The quoted note has been deleted.)"

      # The body as a reader may see it: a deleted note's is gone; a
      # reply's quote of a deleted or removed note is taken out, and a quote
      # of a reply is shown as that reply now reads (so nested quotes of
      # deleted notes go too).
      def body_of(board, n, staff: false, depth: 0)
        return n.body if staff
        return DELETED_SUBJECT if n.deleted?
        return n.body if !n.parent || @previewing || depth > MAX_DEPTH

        d = board_data_of(board, n) or return n.body
        if (par = d[n.parent])
          q = raw_quote_of(par)
          return n.body unless n.body.start_with?(q)
          return "#{QUOTE_GONE}#{n.body[q.length..]}" if par.deleted?

          now = body_of(board, par, depth: depth + 1)
          now == par.body ? n.body : "#{quote_text(par, now)}#{n.body[q.length..]}"
        elsif (g = d.gone[n.parent]) && (len, dg = g["q"]) && len.to_i.positive? && n.body.length >= len.to_i &&
              text_digest(n.body[0, len.to_i]) == dg
          "#{QUOTE_GONE}#{n.body[len.to_i..]}"
        else
          n.body
        end
      end

      def when_text(t) = t ? Time.at(t.to_f).utc.strftime("%Y-%m-%d %H:%M") : "-"

      def scope_word(b)
        case b["scope"]
        when "object" then "here (a #{b['remote'] ? 'notice board, read from afar' : 'notice board'})"
        when "room" then "this room"
        when "area" then "this area"
        when "private" then "private"
        else "everywhere"
        end
      end

      def view_boards(viewer, c)
        f = fmt_for(viewer)
        list = boards_for(c)
        return "There are no boards here." if list.empty?

        pr = person(c)
        out = [f.header("Boards")]
        list.group_by { |b| b["category"] }.each do |cat, boards|
          out << f.subheader(@defs.category(cat)&.name || "Boards") if cat || list.any? { |b| b["category"] }
          rows = boards.map do |b|
            u = unread_count(c, b, pr)
            [b.id, b.name, u.positive? ? f.c(:accent, u.to_s) : "-", data(b.id).count.to_s,
             [b["class"] == "ic" ? "IC" : "OOC", subscribed?(c, b, pr) ? "subscribed" : nil, b["important"] ? "announcements" : nil].compact.join(", ")]
          end
          out << f.table(rows, headers: %w[Board Name New Notes], align: %i[l l r r l])
        end
        out << f.hint("'board <name>' lists a board, 'board read <name> <#>' reads a note, 'note unread' reads what's new.")
        out.join("\n")
      end

      def view_board(viewer, c, board, page: 1, archived: false, notes: nil)
        f = fmt_for(viewer)
        pr = person(c)
        notes ||= visible_notes(c, board, archived: archived)
        pinned = archived ? [] : notes.select(&:pinned)
        rest = archived ? notes : notes.reject(&:pinned)
        size = policy("page_size")
        pages = [(rest.size + size - 1) / size, 1].max
        page = page.to_i.clamp(1, pages)
        # newest page first: page 1 holds the latest notes
        shown_notes = rest.reverse.each_slice(size).to_a[page - 1].to_a.reverse
        out = [f.header("#{board.name}#{' (archive)' if archived}", board["class"] == "ic" ? "IC" : "OOC")]
        out << f.wrap(shown(board["description"], board)) if board["description"] && page == 1 && !archived
        rows = ->(list) { list.map { |n| note_row(f, c, board, n, pr) } }
        unless pinned.empty?
          out << f.subheader("Pinned")
          out << f.table(rows.call(pinned), headers: %w[# Subject By Date Replies], align: %i[r l l l r])
        end
        if rest.empty?
          out << (archived ? "Nothing archived." : "No notes yet.")
        else
          out << f.subheader("Notes") unless pinned.empty?
          out << f.table(rows.call(shown_notes), headers: %w[# Subject By Date Replies], align: %i[r l l l r])
          out << f.hint("Page #{page} of #{pages}: 'board #{board.id} #{page + 1}' for older notes.") if page < pages
        end
        out << f.hint("'board read #{board.id} <#>' to read, 'note write #{board.id} <subject>' to write.")
        out.join("\n")
      end

      def note_row(f, c, board, n, pr)
        mark = unread?(c, board, n, pr) ? f.c(:accent, "*") : " "
        flags = [n.locked ? "locked" : nil, n.type ? @defs.type(n.type)&.name : nil].compact
        subject = "#{'  ' * [n.parent ? 1 : 0, 1].min}#{n.parent ? 'Re: ' : ''}#{shown(subject_of(board, n).sub(/\ARe: /i, ''), board)}"
        subject = "#{subject} [#{flags.join(', ')}]" unless flags.empty?
        ["#{mark}#{n.num}", f.truncate(subject, [f.width - 40, 20].max), author_label(n), when_text(n.created)[0, 10],
         replies_of(board, n).count { |r| !r.deleted? }.to_s]
      end

      def view_note(viewer, c, board, n, staff: false)
        f = fmt_for(viewer)
        who = n.anonymous ? (staff && staff?(c) ? "#{policy('anonymous_name')} (#{n.author})" : policy("anonymous_name")) : n.author
        out = [f.header("##{n.num} #{shown(subject_of(board, n, staff: staff && staff?(c)), board)}", board.name)]
        meta = [["By", who], ["Written", when_text(n.created)]]
        meta << ["Edited", "#{when_text(n.edited)}#{n.edited_by ? " by #{n.edited_by}" : ''}"] if n.edited
        meta << ["To", Array(n.to_names).join(", ")] if n.letter?
        meta << ["In reply to", "##{n.parent}"] if n.parent
        meta << ["Type", @defs.type(n.type)&.name || n.type] if n.type
        (n.fields || {}).each { |k, v| meta << [k.capitalize, shown(v, board)] }
        meta << ["Forwarded from", n.forwarded] if n.forwarded
        meta << ["Expires", when_text(n.expires)] if n.expires
        state = [n.pinned ? "pinned" : nil, n.locked ? "locked" : nil, n.archived? ? "archived" : nil, n.deleted? ? "deleted" : nil].compact
        meta << ["State", state.join(", ")] unless state.empty?
        out << f.kv(meta)
        out << f.divider
        out << f.wrap(shown(body_of(board, n, staff: staff && staff?(c)), board))
        replies = n.letter? ? [] : replies_of(board, n).reject(&:deleted?)
        out << f.divider
        out << f.hint(replies.empty? ? "No replies." : "Replies: #{replies.map { |r| "##{r.num}" }.join(', ')}") unless n.letter?
        out.join("\n")
      end

      def view_thread(viewer, c, board, list)
        f = fmt_for(viewer)
        out = [f.header("Thread: #{shown(subject_of(board, list.first[0]), board)}", board.name)]
        list.each do |n, depth|
          pad = "  " * depth
          if n.deleted?
            out << "#{pad}##{n.num} [deleted]"
            next
          end
          out << "#{pad}#{f.c(:accent, "##{n.num}")} #{shown(subject_of(board, n), board)} - #{author_label(n)}, #{when_text(n.created)}"
          out << f.wrap(shown(body_of(board, n), board), [f.width - pad.length, 20].max, indent: pad.length + 2)
        end
        out.join("\n")
      end

      def view_search(viewer, c, results)
        f = fmt_for(viewer)
        return "Nothing found." if results.empty?

        rows = results.map { |b, n| [b.equal?(letters_board) ? "letters" : b.id, n.num.to_s, f.truncate(shown(subject_of(b, n), b), 40), author_label(n), when_text(n.created)[0, 10]] }
        [f.header("Found #{results.size}"), f.table(rows, headers: %w[Board # Subject By Date], align: %i[l r l l l])].join("\n")
      end

      def view_letters(viewer, c)
        f = fmt_for(viewer)
        list = letters_for(c)
        return "You have no letters." if list.empty?

        pr = person(c)
        rows = list.reverse.first(50).map do |n|
          unread = n.author_id != c.id && !pr.read?(LETTERS, n.num)
          ["#{unread ? f.c(:accent, '*') : ' '}#{n.num}", n.author_id == c.id ? "to #{Array(n.to_names).join(', ')}" : "from #{n.author}",
           f.truncate(shown(n.subject), 40), when_text(n.created)[0, 10]]
        end
        [f.header("Letters"), f.table(rows, headers: ["#", "", "Subject", "Date"], align: %i[r l l l]),
         f.hint("'note letters <#>' to read, 'note send <player> <subject>' to write.")].join("\n")
      end

      def view_journal(viewer, c, entries, folder: nil)
        f = fmt_for(viewer)
        folders = folders_for(c)
        out = [f.header("Journal#{folder ? ": #{folders.find { |id, _, _, _| id == folder }&.[](1)}" : ''}")]
        if entries.empty?
          out << "Nothing written#{folder ? ' in that folder' : ''}."
        else
          rows = entries.map { |e| [e["n"].to_s, f.truncate(shown(e["title"]), 40), folders.find { |id, _, _, _| id == e["folder"] }&.[](1) || e["folder"], when_text(e["edited"] || e["created"])[0, 10]] }
          out << f.table(rows, headers: %w[# Title Folder Date], align: %i[r l l l])
        end
        out << f.hint("Folders: #{folders.map { |_, n, _, _| n }.join(', ')}. 'journal write [folder] <title>', 'journal read <#>'.")
        out.join("\n")
      end

      def view_entry(viewer, e, folder_name)
        f = fmt_for(viewer)
        [f.header("#{e['n']}. #{shown(e['title'])}", folder_name),
         f.kv([["Written", when_text(e["created"])]] + (e["edited"] ? [["Edited", when_text(e["edited"])]] : [])),
         f.divider, f.wrap(shown(e["body"]))].join("\n")
      end

      def view_doc(viewer, item, title, pages, sigs, seal, page = nil)
        f = fmt_for(viewer)
        out = [f.header(shown(title), pages.size > 1 ? "#{pages.size} pages" : nil)]
        # (1.0.14) a long read-only book a game wrote may carry a contents
        # page of its own (doc "contents"): read without a page, it shows
        # that rather than every page at once
        if page.nil? && (contents = contents_of(item))
          return (out << contents).join("\n")
        end
        show = page ? [[pages[page - 1].to_s, page]] : pages.each_with_index.map { |p, i| [p, i + 1] }
        show.each do |text, i|
          out << f.subheader("Page #{i}") if pages.size > 1
          out << (text.strip.empty? ? f.hint("(blank)") : f.wrap(shown(text)))
        end
        good = sigs.select { |s| s.fetch("valid", true) }
        void = sigs.reject { |s| s.fetch("valid", true) }
        out << f.hint("Signed: #{good.map { |s| s['name'] }.join(', ')}") unless good.empty?
        out << f.hint("Void signatures (the text has changed since): #{void.map { |s| s['name'] }.join(', ')}") unless void.empty?
        out << f.hint(seal["broken"] ? "Its seal (#{seal['by']}'s) has been broken." : "It bears #{seal['by']}'s seal.") if seal.is_a?(Hash)
        out.join("\n")
      end
    end
  end
end
