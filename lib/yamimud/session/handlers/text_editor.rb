# frozen_string_literal: true

module YamiMUD
  class Session
    module Handlers
      # A minimal line editor for long texts (descriptions).
      class TextEditor
        def initialize(title:, initial: "", max: 8000, &on_save)
          @title = title
          @lines = initial.to_s.split("\n")
          @max = max
          @on_save = on_save
        end

        def enter(session)
          session.send_line("{bwhite}Editing #{@title}.{x} Type lines of text. Commands on their own line:\n" \
                            "  .  save and exit    .q  abort    .c  clear    .p  print    .d  delete last line")
          print(session) unless @lines.empty?
        end

        def prompt(_session) = "] "

        def handle(session, line)
          case line.strip
          when "."
            text = @lines.join("\n").strip
            session.pop_handler
            return session.send_line("Text is too long (max #{@max}); not saved.") if text.length > @max

            @on_save.call(text)
          when ".q"
            session.pop_handler
            session.send_line("Edit aborted.")
          when ".c"
            @lines.clear
            session.send_line("Cleared.")
          when ".p" then print(session)
          when ".d"
            @lines.pop
            print(session)
          else
            return session.send_line("Too many lines.") if @lines.size >= 200

            @lines << line
          end
        end

        private

        def print(session)
          body = @lines.each_with_index.map { |l, i| format("%3d| %s", i + 1, l) }.join("\n")
          session.send_line(body.empty? ? "(empty)" : body)
        end
      end
    end
  end
end
