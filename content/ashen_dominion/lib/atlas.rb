# frozen_string_literal: true

# (1.2.0) The game on the engine's maps (docs/MAPPING.md, data/atlas.yml):
# a true position for every room, marks for water, healers, storage and
# practice grounds, and the map of their own capital that its guides hand
# to every newcomer.

module ADAtlas
  DATA = ADLib.load("atlas").freeze
  # Kinds the engine has no sign for.
  KINDS = {
    "water" => { name: "Water", symbol: "w", icon: "≈", color: "bblue" },
    "practice" => { name: "Practice ground", symbol: "t", icon: "◎", color: "bcyan" }
  }.freeze

  module_function

  # The rooms of their own capital, as far as open ways lead: what its
  # guides put on a newcomer's map, and ADRoutes gives directions in.
  def capital_rooms(c, world)
    area = world.areas[ADRoutes.own_area(c).to_s] or return []
    start = area.rooms.values.find { |r| ADRoutes.keeper(r, "guide") } || area.rooms.values.first or return []
    found = { start.id => start }
    queue = [start]
    while (r = queue.shift)
      r.exits.each_value do |ex|
        next if found.key?(ex.to) || ex.concealed? || ex.dynamic? || ex.expired?

        to = world.room(ex.to)
        next if to.nil? || !to.area.equal?(area) || to.flag?("no_map")

        queue << (found[to.id] = to)
      end
    end
    found.values
  end

  # Returns how many places were new on their map.
  def hand_map!(c, api)
    maps = api.engine.mapping
    return 0 if maps.nil? || ADSetup.pending?(c)

    maps.reveal(c, capital_rooms(c, api.engine.world))
  end

  # What to type to be walked there, or nil: some of the way isn't on their
  # map, something bars it, or this server has no automatic travel.
  def travel_words(c, api, way)
    maps = api.engine.mapping
    return nil if maps.nil? || way.nil? || way.steps.empty? || way.blocked.any? || api.engine.config["mapping.travel"] == false
    return nil unless way.steps.all? { |_, room| maps.known?(c, room) }

    "travel #{YamiMUD::ANSI.strip(way.to.name).downcase}"
  end
end

ADAtlas::DATA["rooms"].each { |area, rooms| map_sketch area.to_sym, rooms }
ADAtlas::KINDS.each { |id, k| map_marker_type id.to_sym, **k }
ADAtlas::DATA["marks"].each do |kind, rooms|
  rooms.each { |id, name| map_marker :"ad_#{kind}_#{id.split(':').last}", name: name, kind: kind.to_sym, room: id }
end

# (after the character has been made; and for those who were in the game while
# the server was brought up to date)
%i[character_login character_restored].each do |ev|
  on(ev, priority: -30) do |e|
    c = e[:character]
    next unless c.is_a?(YamiMUD::Character) && c.session

    api = ADHooks.api(c) or next
    next unless ADAtlas.hand_map!(c, api).positive?

    c.send_text("{dim}The guides of #{ADGuide.capital_word(c)} have put the city on your map: 'map area' shows it, 'travel' and a place walks you there.{x}")
  end
end
