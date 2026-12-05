# frozen_string_literal: true

module YamiMUD
  class Session
    module Handlers
      # Password change (from the character menu or in game).
      class PasswordChange
        def enter(session)
          @step = :old
          session.echo_off!
        end

        def leave(session) = session.echo_on!

        def prompt(_session)
          { old: "Current password: ", new: "New password: ", confirm: "Repeat new password: " }[@step]
        end

        def handle(session, line)
          session.send_line
          engine = session.engine
          case @step
          when :old
            engine.verify_password(session, session.account, line) do |ok|
              if ok
                @step = :new
              else
                session.send_line("Incorrect password.")
                session.pop_handler
              end
            end
          when :new
            engine.accounts.validate_password!(line, session.account.name)
            @new = line
            @step = :confirm
          when :confirm
            if line == @new
              engine.change_password(session, session.account, @new) do |error|
                session.send_line(error ? "{red}Password not changed: #{error}{x}" : "{green}Password changed.{x}")
                session.pop_handler
              end
            else
              session.send_line("Passwords did not match; unchanged.")
              session.pop_handler
            end
            @new = nil
          end
        rescue ValidationError => e
          session.send_line(e.message)
        end
      end
    end
  end
end
