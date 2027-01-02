# frozen_string_literal: true

module YamiMUD
  class Session
    module Handlers
      # Character selection.
      class CharacterMenu
        def enter(session) = show(session)
        def resume(session) = show(session)

        def show(session)
          chars = session.account.characters
          lines = ["", "{bwhite}Account #{session.account.name}{x}"]
          # (each line well inside 80 columns: a terminal never breaks a word)
          if chars.empty?
            lines << "You have no characters yet."
            lines << "Type 'new' to create one, 'password' to change it, or 'quit'."
          else
            chars.each_with_index { |c, i| lines << "  #{i + 1}) #{c}" }
            lines << "Enter a number or name to play."
            lines << "Type 'new' for a new character, 'password' to change it, or 'quit'."
          end
          session.send_line(lines.join("\n"))
          session.engine.webui.characters(session) if session.web_ui
        end

        def prompt(_session) = "Choice: "

        def handle(session, line)
          choice = line.strip
          chars = session.account.characters
          case choice.downcase
          when "" then nil
          when "quit", "q" then session.close("Goodbye.")
          when "password" then session.push_handler(PasswordChange.new)
          when "new"
            if chars.size >= session.engine.config["security.max_characters_per_account"]
              session.send_line("You have reached the maximum number of characters.")
            else
              session.push_handler(CharacterCreation.new)
            end
          else
            name = choice.match?(/\A\d+\z/) ? (chars[choice.to_i - 1] if choice.to_i.between?(1, chars.size)) : chars.find { |c| c.casecmp?(choice) }
            return session.send_line("No such character.") unless name

            session.engine.enter_game(session, name)
          end
        end
      end
    end
  end
end
