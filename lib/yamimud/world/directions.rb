# frozen_string_literal: true

module YamiMUD
  # Standard compass/vertical directions. Rooms may also use custom exit
  # names (e.g. "portal", "hatch") matching NAME_PATTERN.
  module Directions
    LIST = %w[north east south west up down northeast northwest southeast southwest].freeze
    ABBREV = {
      "n" => "north", "e" => "east", "s" => "south", "w" => "west", "u" => "up", "d" => "down",
      "ne" => "northeast", "nw" => "northwest", "se" => "southeast", "sw" => "southwest"
    }.freeze
    REVERSE = {
      "north" => "south", "south" => "north", "east" => "west", "west" => "east",
      "up" => "down", "down" => "up", "northeast" => "southwest", "southwest" => "northeast",
      "northwest" => "southeast", "southeast" => "northwest"
    }.freeze
    NAME_PATTERN = /\A[a-z][a-z0-9_]{0,23}\z/

    module_function

    def normalize(word)
      w = word.to_s.strip.downcase
      ABBREV[w] || w
    end

    def standard?(dir) = LIST.include?(dir)
    def reverse(dir) = REVERSE[dir]
    def valid_name?(dir) = NAME_PATTERN.match?(dir.to_s)
    def sort(names) = names.sort_by { |n| [LIST.index(n) || 99, n] }

    def arrival_phrase(dir)
      case dir
      when "up" then "from below"
      when "down" then "from above"
      when nil then nil
      else
        rev = reverse(dir)
        rev ? "from the #{rev}" : nil
      end
    end

    def departure_phrase(dir)
      case dir
      when nil then "leaves"
      when "up", "down" then "leaves #{dir}ward"
      else standard?(dir) ? "leaves #{dir}" : "leaves through the #{dir}"
      end
    end
  end
end
