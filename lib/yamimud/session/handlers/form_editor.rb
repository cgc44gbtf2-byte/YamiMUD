# frozen_string_literal: true

module YamiMUD
  class Session
    module Handlers
      # Menu-driven editor over a Building::Forms field list.
      #
      #   <n>            edit field n (prompts for the value)
      #   <n> <value>    set field n directly
      #   L <n>          edit a long text field in the line editor
      #   ?  /  ? <n>    help
      #   q              leave the editor
      #
      # Every change is applied at once (to the live world or the draft) and
      # saved like any other edit.
      class FormEditor
        def initialize(title:, target:, fields:, edit_context:, on_change:)
          @title = title
          @target = target
          @fields = fields
          @c = edit_context
          @on_change = on_change
          @pending = nil
        end

        def enter(session) = show(session)

        def prompt(_session) = @pending ? "#{@fields[@pending].name}> " : "edit> "

        def handle(session, line)
          text = line.to_s.strip
          if @pending
            field = @pending
            @pending = nil
            return session.send_line("Unchanged.") if text == "."

            return apply(session, field, line.to_s.strip)
          end
          case text
          when "", "l", "list" then show(session)
          when "q", "quit", "done"
            session.pop_handler
            session.send_line("Leaving the #{@title} editor.")
          when "?", "help" then help(session)
          when /\A\?\s*(\d+)\z/ then field_help(session, Regexp.last_match(1).to_i - 1)
          when /\A[lL]\s+(\d+)\z/ then long_edit(session, Regexp.last_match(1).to_i - 1)
          when /\A(\d+)\z/
            i = Regexp.last_match(1).to_i - 1
            return session.send_line("No field #{i + 1}.") unless @fields[i]

            @pending = i
            f = @fields[i]
            session.send_line("#{f.name}: #{f.help}\nCurrent: #{Building::Forms.fmt(f.get.(@target))}\n" \
                              "Enter the new value ('none' clears, '.' cancels):")
          when /\A(\d+)\s+(.+)\z/m then apply(session, Regexp.last_match(1).to_i - 1, Regexp.last_match(2))
          else
            # field name also works: "terrain forest"
            name, value = text.split(/\s+/, 2)
            i = @fields.index { |f| f.name == name.downcase }
            return session.send_line("Type a field number, '?' for help or 'q' to quit.") unless i && value

            apply(session, i, value)
          end
        end

        private

        def apply(session, i, value)
          f = @fields[i] or return session.send_line("No field #{i + 1}.")
          f.set.(@target, value, @c)
          @on_change.call
          session.send_line("{green}#{f.name}{x} = #{Building::Forms.fmt(f.get.(@target))}")
        rescue ValidationError, CommandError => e
          session.send_line("{red}#{ANSI.escape(e.message)}{x}")
        end

        def long_edit(session, i)
          f = @fields[i] or return session.send_line("No field #{i + 1}.")
          session.push_handler(TextEditor.new(title: f.name, initial: f.get.(@target).to_s) do |text|
            apply(session, i, text.empty? ? "none" : text)
          end)
        end

        def show(session)
          width = @fields.map { |f| f.name.size }.max.to_i
          lines = ["{bwhite}#{@title}{x}"]
          @fields.each_with_index do |f, i|
            lines << format("  {cyan}%2d{x}) %-*s : %s", i + 1, width, f.name, Building::Forms.fmt(f.get.(@target)))
          end
          lines << "{dim}<n> edit, <n> <value> set, L <n> long text, ? help, q quit{x}"
          session.send_line(lines.join("\n"))
        end

        def help(session)
          session.send_line(@fields.each_with_index.map { |f, i| format("  %2d) %s: %s", i + 1, f.name, f.help) }.join("\n"))
        end

        def field_help(session, i)
          f = @fields[i] or return session.send_line("No field #{i + 1}.")
          session.send_line("#{f.name}: #{f.help}")
        end
      end
    end
  end
end
