# frozen_string_literal: true

module YamiMUD
  class World
    # Property inheritance down the geography:
    #
    #   world.defaults < map space (its env, 1.1.4) < universe < world < continent < region < area
    #     < terrain defaults < room attributes
    #
    # Lists (hazards) accumulate; everything else is overridden by the more
    # specific level. Rules merge the same way, restrictions accumulate.
    # Results are cached per room and invalidated by one version counter that
    # any geography, area or room-attribute change bumps, so lookups during
    # play never walk the tree.
    module Inheritance
      # Terrain fields: visibility, cover and indoors are defaults the room
      # may override; lighting and temperature adjust the inherited values
      # (a forest dims daylight, it does not fix the light level).
      TERRAIN_KEYS = { "visibility" => "visibility", "cover" => "cover", "indoors" => "indoors",
                       "lighting" => "light_modifier", "temperature" => "temperature_modifier" }.freeze

      attr_accessor :content, :env_defaults
      # ->(map space id) { its environment, or nil } (Mapping::System)
      attr_accessor :space_env
      attr_reader :geo_version

      def geography = (@geography ||= Geography.new)
      def geography=(geo)
        @geography = geo
        geo_changed!
      end

      # Invalidates every inheritance cache (cheap: one integer).
      def geo_changed!
        @geo_version = (@geo_version || 0) + 1
        @env_cache = {}
        @chain_cache = {}
        @terrain_cache = {}
        @restrictions_cache = {}
        @space_cache = {}
      end

      # Zones above an area, nearest first.
      def zone_chain(area)
        return [] unless area&.parent

        cache = (@chain_cache ||= {})
        cache[area.key] ||= geography.ancestors(area.parent).freeze
      end

      def zone_of(room_or_area, level)
        area = room_or_area.is_a?(Room) ? room_or_area.area : room_or_area
        zone_chain(area).find { |z| z.level == level.to_s }
      end

      # Effective environment of a room (frozen hash).
      def env(room)
        return {} unless room

        cache = (@env_cache ||= {})
        hit = cache[room.id]
        return hit[1] if hit && hit[0].equal?(room)

        out = compute_env(room)
        # (a draft's room has the id of the live one: it is worked out each
        # time, and never kept in the live one's place)
        cache[room.id] = [room, out] if self.room(room.id).equal?(room)
        out
      end

      def terrain_of(room) = terrain(env(room)["terrain"] || "default")

      def terrain(id)
        cache = (@terrain_cache ||= {})
        key = id.to_s
        return cache[key] if cache.key?(key)

        cache[key] = Terrain.info(key, content: @content, geography: geography) || Terrain.info("default", content: nil, geography: nil)
      end

      def rules(room_or_area)
        area = room_or_area.is_a?(Room) ? room_or_area.area : room_or_area
        out = {}
        zone_chain(area).reverse_each { |z| out.merge!(z.rules) }
        out.merge!(area.rules) if area
        out
      end

      # Cached per area until the next structure change (every move asks).
      def restrictions(room_or_area)
        area = room_or_area.is_a?(Room) ? room_or_area.area : room_or_area
        cache = (@restrictions_cache ||= {})
        key = area&.key
        return cache[key] if cache.key?(key)

        list = zone_chain(area).flat_map(&:restrictions)
        list.concat(area.restrictions) if area
        cache[key] = list.uniq.freeze
      end

      def restricted?(room, flag) = room.flag?(flag) || restrictions(room).include?(flag.to_s)

      # Areas directly or indirectly inside a zone.
      def areas_in(zone_key)
        @areas.each_value.select { |a| zone_chain(a).any? { |z| z.key == zone_key.to_s } }
      end

      # Coordinate space shared by rooms for mapping: the map_space the area
      # or a zone above it names (1.1.4), else the nearest zone that is a
      # world (level "world" or "planet"; or the top zone), or the area itself
      # when unplaced.
      SPACE_LEVELS = %w[world planet].freeze

      def map_space(area)
        return nil unless area

        # (a draft of an area may say something else than the live one)
        return find_map_space(area) unless @areas && @areas[area.key].equal?(area)

        (@space_cache ||= {})[area.key] ||= find_map_space(area)
      end

      def find_map_space(area)
        chain = area.parent ? geography.ancestors(area.parent) : []
        named = area.env["map_space"] || chain.filter_map { |z| z.env["map_space"] }.first
        named || (chain.find { |z| SPACE_LEVELS.include?(z.level) } || chain.last)&.key || "area:#{area.key}"
      end

      # The map space of a room: its own map_space, or its area's.
      def room_space(room) = room.attrs["map_space"] || map_space(room.area)

      # Build rights: admins everywhere; area builders; owners of any zone
      # above the area.
      def can_build?(account, area)
        return false unless account && area
        return true if Permissions.can_build_area?(account, area)
        return false unless Permissions.allowed?(account.role, "build")

        name = account.name.downcase
        zone_chain(area).any? { |z| z.owners.include?(name) }
      end

      # `geo`: the geography to judge in (a geography draft has its own tree).
      def can_build_zone?(account, zone, geo = geography)
        return false unless account && zone
        return true if Permissions.allowed?(account.role, "admin")
        return false unless Permissions.allowed?(account.role, "build")

        name = account.name.downcase
        geo.ancestors(zone.key).any? { |z| z.owners.include?(name) }
      end

      private

      def compute_env(room)
        out = (@env_defaults || {}).dup
        hazards = Array(out["hazards"]).dup
        merge = lambda do |h|
          h.each do |k, v|
            if k == "hazards"
              hazards.concat(v)
            else
              out[k] = v
            end
          end
        end
        if @space_env && room.area && (h = @space_env.call(room_space(room)))
          merge.(h)
        end
        zone_chain(room.area).reverse_each { |z| merge.(z.env) }
        merge.(room.area.env) if room.area
        terrain_id = room.attrs["terrain"] || out["terrain"] || "default"
        t = terrain(terrain_id)
        out["terrain"] = terrain_id # kept even if unknown (validation reports it); behaves as default
        TERRAIN_KEYS.each { |tk, ek| out[ek] = t[tk.to_sym] unless t[tk.to_sym].nil? || room.attrs.key?(ek) }
        hazards.concat(t.hazards)
        merge.(room.attrs)
        out["hazards"] = hazards.uniq.sort unless hazards.empty?
        out.freeze
      end
    end
  end
end
