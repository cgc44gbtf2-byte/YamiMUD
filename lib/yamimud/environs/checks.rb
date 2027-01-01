# frozen_string_literal: true

module YamiMUD
  module Environs
    # What can be wrong with environments (docs/ENVIRONMENTS.md#validation).
    # Used by the validator of areas, drafts and packs (Building::Validator)
    # and by --check-content.
    #
    # Findings are [severity, message], as Mapping::Checks has them.
    class Checks
      def initialize(engine)
        @engine = engine
        @defs = engine.environs.defs
      end

      def on? = !@defs.empty?

      # Rooms and prototypes of an area or of a draft.
      def area(area)
        @found = []
        area.prototypes.each_value { |p| prototype(p) }
        area.rooms.each_value { |r| room(r) } if on?
        @found
      end

      # An item's, NPC's or vehicle's "environment".
      def prototype(proto)
        h = proto.kind == "item" ? proto.data.dig("gear", "props", "environment") : proto.data.dig("props", "environment")
        return if h.nil?

        Schema.check_props!(h, proto.kind)
        unless on?
          return @found << ["warning", "#{proto.id}: has environment data, but no content pack defines environments"]
        end

        { "hull" => "hull_profile", "life_support" => "life_support_system", "drive" => "vehicle_drive" }.each do |key, type|
          error("#{proto.id}: environment.#{key}: unknown #{type} #{h[key]}") if h[key] && @defs.get(type, h[key]).nil?
        end
        unknown(proto.id, "grants", h["grants"], "movement_capability")
        unknown(proto.id, "immune", h["immune"], "exposure")
      rescue ValidationError => e
        error("#{proto.id}: #{e.message}")
      end

      def room(room)
        h = room["environs"]
        if h
          return error("#{room.id}: props.environs must be an object") unless h.is_a?(Hash)

          unknown(room.id, "grants", h["grants"], "movement_capability")
        end
        air = room.attrs["atmosphere"]
        error("#{room.id}: atmosphere #{air} is not defined") if air && @defs.atmosphere(air).nil?
        return unless room.flag?("airlock") && room.exits.any? && room.exits.values.none?(&:door?)

        @found << ["warning", "#{room.id}: an airlock without a door"]
      end

      # Definitions that name resources or skills this game does not have.
      # They do nothing then, which is rarely what somebody wanted.
      def definitions
        @found = []
        return @found unless on? && @engine.rpg.enabled?

        rpg = @engine.rpg.defs
        named = Hash.new { |h, k| h[k] = [] }
        @defs.all("exposure").each_value do |x|
          (Array(x["uses"]&.keys) + Array(x["stages"]).flat_map { |s| Array(s["consume"]&.keys) + Array(s["restore"]&.keys) }).each { |r| named[r] << "exposure #{x.id}" }
        end
        @defs.all("life_support_system").each_value { |x| ([x["resource"]].compact + Array(x["power"]&.keys)).each { |r| named[r] << "life_support_system #{x.id}" } }
        @defs.all("vehicle_drive").each_value { |x| Array(x["cost"]&.keys).each { |r| named[r] << "vehicle_drive #{x.id}" } }
        named.each { |r, who| @found << ["warning", "#{who.uniq.join(', ')}: there is no resource #{r}"] unless rpg.resource(r) }
        @found
      end

      private

      def unknown(where, key, ids, type)
        bad = Array(ids).map(&:to_s).reject { |id| @defs.get(type, id) }
        error("#{where}: environment.#{key}: unknown #{type} #{bad.join(', ')}") unless bad.empty?
      end

      def error(text) = @found << ["error", text]
    end
  end
end
