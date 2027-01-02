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

        # A blank line between output and the prompt ('display gap',
        # on unless the player or the server turns it off). Only when output
        # came since the last prompt: pressing Enter alone adds no lines.
        def prompt_gap?(session)
          session.character && Presentation::Prefs.get(session.engine, session.character, "gap") == "on"
        end

        def handle(session, line)
          session.engine.dispatcher.dispatch(session, line)
        ensure
          session.web_ui&.dirty! # (its panels are brought up to date at once)
        end
      end
    end
  end
end
