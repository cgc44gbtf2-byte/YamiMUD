# frozen_string_literal: true

module YamiMUD
  class Session
    module Handlers
      # Normal gameplay: everything goes to the command dispatcher.
      class Playing
        def initialize(restored: false)
          @restored = restored
        end

        def enter(session)
          ch = session.character
          session.color_setting = ch.setting("color", "auto")
          session.send_line("{bgreen}Hot reboot complete.{x}") if @restored
          session.send_line(Commands::Views.room(ch.room, ch, builder: session.account.allowed?("build")))
          begin
            session.engine.client_entered_game(session)
          rescue StandardError => e
            Log.exception(e, "out-of-band login messages for #{ch.name}")
          end
        end

        # The player's prompt (prefs prompt): by default 'classic', the
        # resource values or bars of rpg.prompt.
        def prompt(session) = "#{session.engine.presentation.prompt(session)}{x}"

        def handle(session, line)
          session.engine.dispatcher.dispatch(session, line)
        end
      end
    end
  end
end
