# frozen_string_literal: true

module YamiMUD
  # Maps, routes and automatic travel (docs/MAPPING.md; the parts are listed
  # in Mapping::System). Maps are drawn from rooms and exits. Coordinates are
  # for drawing only: a move always goes through an exit.
  module Mapping
    DELTA = {
      "north" => [0, 1, 0], "south" => [0, -1, 0], "east" => [1, 0, 0], "west" => [-1, 0, 0],
      "northeast" => [1, 1, 0], "northwest" => [-1, 1, 0], "southeast" => [1, -1, 0], "southwest" => [-1, -1, 0],
      "up" => [0, 0, 1], "down" => [0, 0, -1]
    }.freeze
    LINK = { [1, 0] => "-", [0, 1] => "|", [1, 1] => "/", [1, -1] => "\\" }.freeze
    # Unicode lines; one-way exits are drawn faint (dim) in either style.
    ULINK = { "-" => "─", "|" => "│", "/" => "╱", "\\" => "╲" }.freeze
    MAX_RADIUS = 12
    MAX_ROOMS = 2000
    # Rooms of one area that a client's map, an overlay or a layout goes up to.
    MAX_AREA_ROOMS = 3000
  end
end
