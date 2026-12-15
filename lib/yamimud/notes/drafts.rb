# frozen_string_literal: true

module YamiMUD
  module Notes
    # Drafts and the editor (mixed into Notes::System). Everything written
    # in the editor is a draft first, kept in the writer's file with every
    # change: a dropped connection, a crash, a restart or a hot reboot
    # loses nothing ('note continue' picks it up). A draft knows what it
    # will become:
    #
    #   note     a new note on a board        reply    a reply to a note
    #   edit     a new text for a note        letter   a letter to players
    #   journal  a journal entry (new or edited)
    #   page     a page of a written item (the item must still be carried)
    module Drafts
      KINDS = %w[note reply edit letter journal page].freeze

      def drafts(c) = person(c).drafts.values.sort_by { |d| d["n"] }

      def draft!(c, num)
        d = person(c).drafts[num.to_i]
        raise ValidationError, "You have no draft #{num}." unless d

        d
      end

      def new_draft(c, kind, attrs, lines = [])
        raise ArgumentError, kind unless KINDS.include?(kind)

        pr = person(c)
        max = policy("drafts").to_i
        if pr.drafts.size >= max
          closed = pr.drafts.values.reject { |d| d["open"] }.min_by { |d| d["saved"].to_f }
          raise ValidationError, "You have too many drafts (#{max}); finish or drop one ('note drafts')." unless closed

          pr.drafts.delete(closed["n"])
        end
        n = (pr.dseq += 1)
        d = { "n" => n, "kind" => kind, "lines" => lines, "created" => now.round, "saved" => now.round, "open" => true }
            .merge(attrs.transform_keys(&:to_s)).compact
        pr.drafts[n] = d
        dirty_person!(pr)
        d
      end

      def update_draft(c, num, lines, subject)
        pr = person(c)
        d = pr.drafts[num] or return
        d["lines"] = lines
        d["subject"] = subject if subject
        d["saved"] = now.round
        dirty_person!(pr)
      end

      def close_draft(c, num, keep:)
        pr = person(c)
        if keep
          (d = pr.drafts[num]) && d["open"] = false
        else
          pr.drafts.delete(num)
        end
        dirty_person!(pr)
      end

      def drop_draft(c, num)
        draft!(c, num)
        close_draft(c, num.to_i, keep: false)
      end

      # Finishes a draft: what it was for is done (and the draft goes), or
      # ValidationError says why not (and it stays).
      def finish_draft(c, d, text, subject)
        msg = case d["kind"]
              when "note"
                n = post(c, d["board"], subject: subject, body: text, anonymous: d["anon"], type: d["type"], fields: d["fields"])
                "Posted on #{board_def!(d['board']).name} as ##{n.num}."
              when "reply"
                n = post(c, d["board"], subject: subject, body: text, parent: d["parent"], anonymous: d["anon"])
                "Your reply is ##{n.num} on #{board_def!(d['board']).name}."
              when "edit"
                edit(c, d["board"], d["num"], subject: subject, body: text)
                "Note ##{d['num']} is changed."
              when "letter"
                n = send_letter(c, d["to"], subject: subject, body: text, parent: d["parent"])
                "Your letter to #{n.to_names.join(', ')} is sent."
              when "journal"
                if d["entry"]
                  journal_edit(c, d["entry"], title: subject, body: text)
                  "Journal entry #{d['entry']} is saved."
                else
                  e = journal_write(c, title: subject, body: text, folder: d["folder"])
                  "Saved as journal entry #{e['n']}."
                end
              when "page"
                item = world.find(d["item"]) or raise ValidationError, "You no longer have what you were writing on."
                write_doc(c, item, d["page"].to_i, text, title: subject)
                "You finish writing on #{item.name}."
              end
        close_draft(c, d["n"], keep: false)
        msg
      end

      # Opens the editor on a draft, in the character's session.
      def open_editor(c, d)
        s = c.respond_to?(:session) ? c.session : nil
        raise ValidationError, "You can't write from here." unless s.respond_to?(:push_handler)

        d["open"] = true
        dirty_person!(person(c))
        num = d["n"]
        max_len, title, finish, use_subject = editor_terms(d)
        ed = Session::Handlers::NoteEditor.new(
          title: title, lines: d["lines"], subject: d["subject"], use_subject: use_subject, max_length: max_len,
          max_lines: policy("max_lines"), finish: finish, presentation: @engine.presentation,
          on_change: ->(lines, subject) { update_draft(c, num, lines, subject) },
          on_done: ->(text, subject) { finish_draft(c, person(c).drafts[num] || d, text, subject) },
          on_save: lambda do |lines, subject|
            update_draft(c, num, lines, subject)
            close_draft(c, num, keep: true)
            "Draft #{num} saved. 'note continue #{num}' to go on with it."
          end,
          on_cancel: -> { close_draft(c, num, keep: false) }
        )
        s.push_handler(ed)
        ed
      end

      def editor_terms(d)
        case d["kind"]
        when "note", "reply", "edit"
          b = @defs.board(d["board"])
          [b&.[]("max_length") || policy("max_length"), "#{d['kind'] == 'edit' ? 'a new text for note ' + d['num'].to_s + ' on' : (d['kind'] == 'reply' ? 'a reply on' : 'a note on')} #{b&.name || d['board']}",
           d["kind"] == "edit" ? "save it" : "post it", true]
        when "letter" then [policy("max_length"), "a letter to #{Array(d['to']).join(', ')}", "send it", true]
        when "journal" then [policy("journal_length"), "#{d['entry'] ? "journal entry #{d['entry']}" : 'a journal entry'}", "save it", true]
        when "page"
          item = world.find(d["item"])
          [(item && writable(item)&.[]("page_length")) || 2000, "page #{d['page']} of #{item&.name || 'a document'}", "finish it", false]
        end
      end
    end
  end
end
