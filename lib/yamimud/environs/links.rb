# frozen_string_literal: true

module YamiMUD
  module Environs
    # What other systems ask (mixed into System): conditions for any
    # requirement list, companions that cannot follow, routes and overlays.
    module Links
      # {"environment": "underwater"} {"medium": ["water", "underwater"]}
      # {"capability": "dive"} {"gravity": {"max": 0.2}} {"depth": {"min": 10}}
      # {"pressure": ...} {"combat_state": "stunned"} {"transformation": "winged"} {"unlock": "id"}
      # Gear::Conditions asks for the keys it does not know itself: equipment,
      # crafting, extraction, construction and quests understand them all.
      KEYS = %w[environment medium capability gravity depth altitude pressure combat_state transformation unlock aboard].freeze

      # [met, reason], or nil when the key is not one of these.
      def condition(entity, key, val, room)
        return nil unless KEYS.include?(key)

        case key
        when "combat_state"
          ok = entity && @engine.combat.enabled? && @engine.combat.has_state?(entity, val.to_s)
          [ok ? true : false, "being #{val.to_s.tr('_', ' ')}"]
        when "transformation" then [transformed?(entity, val), "being transformed (#{Array(val).join(' or ').tr('_', ' ')})"]
        when "unlock" then [@engine.gear.enabled? && entity.respond_to?(:gear_state) && @engine.gear.unlocks(entity).include?(val.to_s), "equipment that gives #{val.to_s.tr('_', ' ')}"]
        when "aboard" then [entity ? carried?(entity) == (val != false) : false, val == false ? "not being aboard anything" : "being aboard a vehicle"]
        when "capability"
          c = @defs.capability(val.to_s)
          [active? && entity && c && owned?(entity, c) && trained?(entity, c), "being able to #{c&.[]('verb') || c&.name&.downcase || val}"]
        else
          place = entity ? place_of(entity) : (room && at(room))
          place = at(room) if room && place && !place.room.equal?(room) && place.cell.nil?
          return [false, "a place"] unless place

          place_condition(key, val, place)
        end
      end

      def place_condition(key, val, place)
        case key
        when "environment" then [Array(val).map(&:to_s).include?(place.type), Array(val).map { |x| (@defs.type(x) || @engine.mapping.layer(x)).name.downcase }.join(" or ")]
        when "medium" then [Array(val).map(&:to_s).include?(place.medium), Array(val).join(" or ")]
        else
          n = key == "gravity" || key == "pressure" ? place.num(key) : measure(place, key).to_f
          range = val.is_a?(Hash) ? val : { "min" => val }
          ok = (range["min"].nil? || n >= range["min"].to_f) && (range["max"].nil? || n <= range["max"].to_f)
          [ok, "#{key} #{[("at least #{range['min']}" if range['min']), ("at most #{range['max']}" if range['max'])].compact.join(' and ')}"]
        end
      end

      def transformed?(entity, ids)
        app = @engine.appearance
        return false unless entity && app.active?

        (app.transformations(entity).map { |x, _| x["tf"].to_s } & Array(ids).map(&:to_s)).any?
      end

      # -- routes (Mapping::Routes) ---------------------------------------------------------------------------------

      # Why a traveler on foot cannot be in a room now (nil: they can). By their
      # own means, not because the room is on their map.
      def route_problem(e, room)
        return nil unless active? && subject?(e) && !(plain_ground?(room) && outfit(e).gravity.nil?)

        place = felt(e, at(room))
        needs = needs_of(place)
        return nil if needs.empty? || way(e, place, among: needs)

        :environment
      end

      # What is dangerous for this traveler in a room, in words.
      def dangers(e, room)
        return [] unless active? && subject?(e)

        place = felt(e, ordinary?(room) ? plain(room) : still(room))
        exposures_on(e, place).map { |x, _| x.name.downcase }
      end

      # -- companions --------------------------------------------------------------------------------------------------

      # Would it be harmed there without its owner's things? It stays behind then.
      def unsafe_for(e, room)
        return nil unless active? && subject?(e)

        place = felt(e, at(room))
        # (what only tires it does not keep it from coming along)
        tiring = [policy("stamina")]
        x = exposures_on(e, place).find { |d, _| severity_of(d) >= 2 && d["uses"]&.keys != tiring }
        x && x[0].name.downcase
      end
    end
  end
end
