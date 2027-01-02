# frozen_string_literal: true

module YamiMUD
  class Session
    module Handlers
      # A dialogue in progress, on top of normal play: a number picks a
      # choice, "bye" ends it, anything else is an ordinary command. Walking
      # away (or the NPC leaving) ends the conversation.
      class Conversation
        attr_reader :conv

        def initialize(conv) = (@conv = conv)

        def prompt(_session) = "{cyan}[1-#{@conv.choices.size}, bye]{x} > "

        def handle(session, line)
          ch = session.character
          dialogue = session.engine.gameplay&.dialogue
          unless dialogue && ch.room && @conv.npc.room.equal?(ch.room)
            session.pop_handler
            return session.engine.dispatcher.dispatch(session, line)
          end
          case line.strip.downcase
          when /\A\d+\z/
            lines, next_conv = dialogue.choose(ch, @conv, line.to_i)
            Presentation::Categories.about("dialogue", reply_to: ch) { lines.each { |l| session.send_line(l) } }
            next_conv ? @conv = next_conv : session.pop_handler
          when "bye", "goodbye", "leave", "q"
            session.send_line("You end the conversation.")
            session.pop_handler
          else
            session.engine.dispatcher.dispatch(session, line)
          end
        end
      end
    end
  end
end
