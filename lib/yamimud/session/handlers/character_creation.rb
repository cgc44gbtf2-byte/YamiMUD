# frozen_string_literal: true

module YamiMUD
  class Session
    module Handlers
      # Character creation: the engine only asks for a name. Content packs
      # add further steps with `chargen_step` definitions:
      #
      #   chargen_step :pick_origin, order: 10 do
      #     prompt { |session, char| "Where are you from? " }
      #     handle { |session, char, input| ...; true }  # true = next step,
      #   end                                            # String = error, repeat
      class CharacterCreation
        def enter(session)
          @step = :name
          @char = nil
          @steps = session.engine.content.all(:chargen_step).sort_by { |d| [d[:order] || 100, d.id.to_s] }
          @index = 0
          session.send_line(say(session, "start", "Creating a new character. Type 'cancel' at any time to stop."))
        end

        def leave(session)
          session.engine.release_name(@char.name) if @char
        end

        def prompt(session)
          return say(session, "name", "Character name: ") if @step == :name

          defn = @steps[@index] or return nil
          text = defn.call(:prompt, session, @char)
          text ? fitted(session, text.to_s) : "#{defn.id}: "
        end

        def handle(session, line)
          return session.pop_handler if line.strip.casecmp?("cancel")

          @step == :name ? choose_name(session, line.strip) : run_step(session, line)
        end

        private

        def say(session, key, english, **vars) = session.engine.localization.t("yamimud.creation.#{key}", english, **vars)

        # (1.0.30) Within the client's window, when it is known (the space
        # after the question stays). (1.0.31) A line that starts at the
        # margin goes on at the margin; an indented one under its indent.
        def fitted(session, text)
          pres = session.engine.presentation
          return text unless pres.width_known?(session)

          f = pres.format_for(session)
          text.rstrip.split("\n", -1).map { |l| l.start_with?(" ") || ANSI.strip(l).size <= f.width ? f.fit(l) : f.wrap(l) }.join("\n") + text[/\s*\z/]
        end

        def choose_name(session, name)
          engine = session.engine
          return session.send_line(say(session, "invalid_name", "Names are 3-16 letters with no spaces or digits.")) unless Character.valid_name?(name)

          name = name.capitalize
          if engine.players.exists?(name) || engine.world.character(name) || !engine.reserve_name(name)
            return session.send_line(say(session, "taken", "That name is already taken."))
          end

          @char = Character.new(id: ID.generate("c"), name: name, account_name: session.account.name,
                                room_id: engine.config["game.start_room"])
          @step = :steps
          finish(session) if @steps.empty?
        end

        def run_step(session, line)
          defn = @steps[@index]
          result = defn.call(:handle, session, @char, line)
          if result.is_a?(String)
            session.send_line(fitted(session, result))
          elsif result
            @index += 1
            finish(session) if @index >= @steps.size
          end
        end

        def finish(session)
          engine = session.engine
          char = @char
          session.send_line(say(session, "saving", "Creating %{name}...", name: char.name))
          engine.create_character(session, char) do |ok|
            @char = nil
            engine.release_name(char.name)
            if ok
              engine.enter_game(session, char.name)
            else
              session.send_line(say(session, "not_saved", "{red}Your character could not be saved, so it was not created. Please try again later.{x}"))
              session.pop_handler
            end
          end
        end
      end
    end
  end
end
