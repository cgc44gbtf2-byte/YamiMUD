# frozen_string_literal: true

module YamiMUD
  module WebUI
    # Exact references to things a player can see, usable where a command
    # takes a name: "wear @4f0c2b91d3aa" (Targeting understands them).
    #
    # A name picks the first match at the moment the command runs, so a
    # button pressed on the second sword could act on another once the
    # first was gone. A reference is one thing or nothing. It is made for
    # one observer from a key only this process knows: it reveals no
    # internal id, can't be guessed, means nothing to another player, and
    # for a person it is the reference Appearance gives (Room.Occupants),
    # which changes whenever the player could not tell it was the same one.
    module Reference
      SECRET = SecureRandom.hex(16).freeze
      # (in a refusal a reference reads "that")
      IN_TEXT = /@[0-9a-f]{12,16}\b/
      PATTERN = /\A@[0-9a-f]{12,16}\z/

      module_function

      def of(observer, entity)
        app = observer.world&.appearance
        return "@#{app.gmcp_ref(observer, entity)}" if app&.active? && entity.is_a?(Actor)

        "@#{Digest::SHA256.hexdigest("#{SECRET}|#{observer.id}|#{entity.id}")[0, 12]}"
      end

      def match?(observer, entity, word)
        return false unless observer && PATTERN.match?(word)

        Targeting.visible?(entity, observer) && of(observer, entity) == word
      end
    end
  end
end
