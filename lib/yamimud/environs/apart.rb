# frozen_string_literal: true

module YamiMUD
  module Environs
    # Areas that were in the world before environments were (mixed into
    # System). A flooded cellar that people have walked through for a year
    # does not begin to drown them because a pack was added: such areas stay
    # as they were, every room of them an ordinary one, until staff switch
    # them on ('environment areas'). The packs' own areas, and areas made
    # later, are not concerned.
    #
    # Kept in world/environments.json: {"since", "ordinary": [area keys]},
    # written once, when definitions of environments first meet a world.
    module Apart
      FILE = "world/environments.json"

      def ordinary_areas = @ordinary ||= {}
      def ordinary?(room) = !@ordinary.nil? && @ordinary.key?(room.area&.key)

      def load_apart
        doc = @engine.store&.read_json(FILE)
        if doc.nil? && @active
          fresh = @engine.state == :running ? {} : (@engine.loader&.newly_seeded || {}) # (loaded while the game runs: all of them are older)
          keep = world.areas.values.reject { |a| fresh.key?(a.key) || a.flags.include?("vehicle_interior") }.map(&:key).sort
          doc = { "format" => 1, "since" => Time.now.utc.iso8601, "ordinary" => keep }
          YamiMUD.best_effort("environments: #{FILE}") { @engine.store&.write_json(FILE, doc) }
          Log.info("environments: #{keep.size} areas that were here before stay as they are ('environment areas')") unless keep.empty?
        end
        @ordinary = Array(doc && doc["ordinary"]).to_h { |k| [k.to_s, true] }
      end

      # Staff decide for an area (or all of them): do environments apply there?
      def set_environments(area, on, by: nil)
        keys = area == :all ? (on ? ordinary_areas.keys : world.areas.values.reject { |a| a.flags.include?("vehicle_interior") }.map(&:key)) : [area.key]
        keys.each { |k| on ? ordinary_areas.delete(k) : ordinary_areas[k] = true }
        doc = @engine.store&.read_json(FILE) || { "format" => 1, "since" => Time.now.utc.iso8601 }
        @engine.store&.write_json(FILE, doc.merge("ordinary" => ordinary_areas.keys.sort))
        forget_everything!
        publish(:environments_switched, areas: keys, on: on, by: by)
        look_at_all
        vehicles.vehicles.each { |v| touch_ship(v) if vessel?(v) } if vehicles.enabled?
        keys
      end

      # What would be unusual in an area if environments applied: {kind => rooms}.
      def unusual_in(area)
        area.rooms.values.each_with_object(Hash.new(0)) do |r, h|
          p = make_still(r) # (not `still`: this may be a draft)
          h[type_name(p)] += 1 if p.medium != "ground" || Places::NORMAL.any? { |k, n| k != "temperature" && p[k].to_f != n.to_f }
        end
      end
    end
  end
end
