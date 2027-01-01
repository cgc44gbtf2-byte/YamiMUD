# frozen_string_literal: true

module YamiMUD
  module WebUI
    # The web client's map messages (Yami.UI.Here, Map, Areas, Found, Route,
    # Overlay, Transport, Places, Travel, Others). What is on a player's map
    # and what a row holds is decided by Mapping::System, the same for every
    # map in the game; this names the messages.
    class MapView
      MAX_ROOMS = Mapping::MAX_AREA_ROOMS
      REQUESTS = %w[map areas find route overlay transport places others travel].freeze

      def initialize(engine)
        @engine = engine
      end

      def mapping = @engine.mapping
      def known?(char, room) = mapping.known?(char, room)
      def exits(char, room) = mapping.ways(char, room)
      def row(char, room) = mapping.row(char, room)
      def here(char) = mapping.here_payload(char)
      def areas(char) = mapping.areas_payload(char)
      def find(char, text) = mapping.found(char, text)

      # What asking costs of a client's allowance.
      def cost(name) = name == "overlay" ? 2 : 1

      def answer(session, name, data, &) = mapping.answer(session, name, data, &)

      # Yields the messages of one area's map (small ones at once, large ones
      # in slices of the game loop).
      def send_area(char, key, page: 1)
        mapping.send_area(char, @engine.world.areas[key], page: page) { |d| yield "Map", d }
      end
    end
  end
end
