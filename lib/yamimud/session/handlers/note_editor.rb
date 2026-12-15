# frozen_string_literal: true

module YamiMUD
  class Session
    module Handlers
      # A reusable multiline editor (1.0.0) for notes, letters, journal
      # entries and written pages: plain Telnet lines, nothing a client
      # must support. Lines typed are added; a line starting with a dot is
      # a command (".." starts a line with a dot):
      #
      #   .h          help                .l          the text, numbered
      #   .p          preview (wrapped and paged as it will be shown)
      #   .i N text   insert before line N    .r N text   replace line N
      #   .d [N[-M]]  delete (the last line, line N, lines N to M)
      #   .c          clear               .t <subject>  set the subject
      #   .s          save the draft and stop (go on later with 'note continue')
      #   .           finish (publish, send, save the entry)
      #   .q          give up (the draft is thrown away)
      #
      # Every change is handed to `on_change` (the caller keeps the draft:
      # nothing is lost if the connection drops). `on_done` finishes it:
      # returning a message ends the editor, raising ValidationError keeps
      # it open with the reason. Width, wrapping and pages come from the
      # presentation system (the reader's own settings).
      class NoteEditor
        attr_reader :lines, :subject

        def initialize(title:, lines: [], subject: nil, use_subject: true, max_length: 8000, max_lines: 400, finish: "publish",
                       on_change: nil, on_done: nil, on_save: nil, on_cancel: nil, presentation: nil)
          @title = title
          @lines = Array(lines).map(&:to_s)
          @subject = subject
          @use_subject = use_subject
          @max_length = max_length
          @max_lines = max_lines
          @finish = finish
          @on_change = on_change
          @on_done = on_done
          @on_save = on_save
          @on_cancel = on_cancel
          @presentation = presentation
        end

        def enter(session)
          session.send_line("{bwhite}Writing: #{ANSI.escape(@title)}{x}")
          session.send_line("Type your text a line at a time. '.h' for help, '.' to #{@finish}, '.s' to save and stop, '.q' to give up.")
          session.send_line("Subject: #{ANSI.escape(@subject.to_s)}") if @use_subject && @subject
          list(session) unless @lines.empty?
        end

        def prompt(_session) = "#{@lines.size + 1}] "

        def text = @lines.join("\n")

        def handle(session, line)
          return add(session, line[1..]) if line.start_with?("..")
          return add(session, line) unless line.start_with?(".")

          cmd, arg = line.strip.split(/\s+/, 2)
          case cmd
          when "." then done(session)
          when ".q", ".quit", ".abort" then cancel(session)
          when ".s", ".save", ".draft" then save(session)
          when ".h", ".help" then help(session)
          when ".l", ".list" then list(session)
          when ".p", ".preview" then preview(session)
          when ".c", ".clear"
            @lines.clear
            changed
            session.send_line("Cleared.")
          when ".t", ".subject" then set_subject(session, arg)
          when ".i", ".insert" then insert(session, arg)
          when ".r", ".replace" then replace(session, arg)
          when ".d", ".delete" then delete(session, arg)
          else session.send_line("Unknown editor command #{cmd} ('.h' for help; '..' starts a line with a dot).")
          end
        end

        # A connection dropped mid-edit: the draft is already kept.
        def leave(_session) = nil

        private

        def add(session, text)
          return session.send_line("That is as many lines as it can hold (#{@max_lines}).") if @lines.size >= @max_lines
          return session.send_line("That is as long as it can be (#{@max_length} characters).") if length_with(text) > @max_length

          @lines << text
          changed
        end

        def length_with(text) = @lines.sum(&:length) + @lines.size + text.length

        def changed = @on_change&.call(@lines.dup, @subject)

        def line_no(session, word)
          n = Integer(word.to_s, exception: false)
          unless n && n >= 1 && n <= [@lines.size, 1].max
            session.send_line("Which line? (1 to #{[@lines.size, 1].max})")
            return nil
          end
          n
        end

        def insert(session, arg)
          num, text = arg.to_s.split(/\s+/, 2)
          n = Integer(num.to_s, exception: false)
          return session.send_line("Usage: .i <line> <text>") unless n && n >= 1 && n <= @lines.size + 1
          return session.send_line("That is as many lines as it can hold (#{@max_lines}).") if @lines.size >= @max_lines
          return session.send_line("That is as long as it can be (#{@max_length} characters).") if length_with(text.to_s) > @max_length

          @lines.insert(n - 1, text.to_s)
          changed
          session.send_line("Inserted at line #{n}.")
        end

        def replace(session, arg)
          num, text = arg.to_s.split(/\s+/, 2)
          n = line_no(session, num) or return
          return session.send_line("Line #{n} doesn't exist yet.") if n > @lines.size
          return session.send_line("That is as long as it can be (#{@max_length} characters).") if length_with(text.to_s) - @lines[n - 1].length > @max_length

          @lines[n - 1] = text.to_s
          changed
          session.send_line("Line #{n} replaced.")
        end

        def delete(session, arg)
          return session.send_line("There is nothing to delete.") if @lines.empty?

          if arg.to_s.strip.empty?
            @lines.pop
          elsif (m = arg.strip.match(/\A(\d+)\s*-\s*(\d+)\z/))
            a = m[1].to_i
            b = m[2].to_i
            return session.send_line("Which lines? (1 to #{@lines.size})") unless a.between?(1, @lines.size) && b.between?(a, @lines.size)

            @lines.slice!(a - 1..b - 1)
          else
            n = line_no(session, arg) or return
            return session.send_line("Line #{n} doesn't exist.") if n > @lines.size

            @lines.delete_at(n - 1)
          end
          changed
          session.send_line("Deleted.")
        end

        def set_subject(session, arg)
          return session.send_line("This has no subject.") unless @use_subject
          return session.send_line("Usage: .t <subject>") if arg.to_s.strip.empty?

          @subject = arg.strip
          changed
          session.send_line("Subject: #{ANSI.escape(@subject)}")
        end

        def list(session)
          return session.send_line("(nothing written yet)") if @lines.empty?

          session.send_line(@lines.each_with_index.map { |l, i| format("%3d| %s", i + 1, ANSI.escape(l)) }.join("\n"))
        end

        def preview(session)
          return session.send_line("(nothing written yet)") if @lines.empty?

          body = ANSI.escape(text)
          out = []
          out << "{bwhite}#{ANSI.escape(@subject.to_s)}{x}" if @use_subject && @subject
          if @presentation
            f = @presentation.format_for(session)
            out << f.wrap(body)
            session.send_line(@presentation.paged(session, out.join("\n")))
          else
            out << body
            session.send_line(out.join("\n"))
          end
        end

        def help(session)
          session.send_line(<<~HELP.chomp)
            {bwhite}Editor commands{x} (on a line of their own):
              .l  the text, numbered        .p  preview it as it will be shown
              .i N text  insert before line N    .r N text  replace line N
              .d  delete the last line (.d N, .d N-M)     .c  clear everything
              #{@use_subject ? '.t <subject>  change the subject' : ''}
              .s  save the draft and stop ('note continue' to go on)
              .   #{@finish}        .q  give up (the draft is thrown away)
              ..text  a line that starts with a dot
          HELP
        end

        def done(session)
          msg = @on_done ? @on_done.call(text, @subject) : nil
          session.pop_handler
          session.send_line(msg) if msg
        rescue ValidationError => e
          session.send_line("{yellow}#{e.message}{x} (still writing: '.s' to save the draft, '.q' to give up)")
        end

        def save(session)
          msg = @on_save&.call(@lines.dup, @subject)
          session.pop_handler
          session.send_line(msg || "Saved.")
        end

        def cancel(session)
          @on_cancel&.call
          session.pop_handler
          session.send_line("Given up.")
        end
      end
    end
  end
end
