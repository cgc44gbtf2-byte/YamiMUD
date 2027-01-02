# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Environments tab (docs/STUDIO.md, docs/ENVIRONMENTS.md).
      #
      # Definitions: kinds of environment, atmospheres, gravity, ways of
      # moving, exposures, traits, hulls, life support, drives and weapon
      # rules are global records, edited through the geography draft like the
      # vehicles' and the resources'. Places: the rooms of an area with what
      # holds there, each value from the room, its area, its atmosphere or its
      # kind; a change is a room field in the area's draft. Equipment and
      # vessels: what an item, NPC or vehicle prototype says of itself.
      #
      # Preview: what a place does to somebody with this equipment and these
      # proficiencies, and how soon. Worked out from data; nobody goes there.
      #
      # Live (admins): who is exposed to what, vessels with their
      # compartments, and which older areas environments apply to.
      module Environs
        ENV = YamiMUD::Environs
        ROUTES = [
          ["GET", "/api/environs/defs", :environs_defs], ["GET", "/api/environs/areas", :environs_areas], ["GET", "/api/environs/places", :environs_places],
          ["GET", "/api/environs/protos", :environs_protos], ["POST", "/api/environs/proto", :environs_proto_set, true],
          ["POST", "/api/environs/preview", :environs_preview], ["GET", "/api/environs/live", :environs_live],
          ["POST", "/api/environs/switch", :environs_switch, true]
        ].freeze
        # What a place can say of itself, in the order it is shown.
        PLACE_FIELDS = %w[map_layer atmosphere temperature pressure oxygen gravity radiation toxicity corrosion water_depth current waves salinity turbidity elevation wind humidity].freeze
        MAX_PLACES = 2000

        def environs = @engine.environs

        def environs_draft
          (d = ws.geo_draft) && ENV::Registry.new(@engine.content, world, from: d.geo.records)
        end

        def environs_defs(ctx, _p)
          ctx.require!("build")
          out = { "active" => environs.active?, "can_edit" => ctx.can?("admin"), "live" => environs.defs.to_h,
                  "record_types" => ENV::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) }, "media" => ENV::Schema::MEDIA,
                  "switches" => ENV::Schema::SYSTEMS.to_h { |s| [s, environs.on?(s)] }, "policy" => environs.defs.policy,
                  "place_fields" => PLACE_FIELDS, "item_keys" => ENV::Schema::ITEM_KEYS, "body_keys" => ENV::Schema::BODY_KEYS }
          if (reg = environs_draft)
            out["draft"] = reg.to_h
          end
          out
        end

        # The areas one may see, with what is unusual in them.
        def environs_areas(ctx, _p)
          ctx.require!("build")
          { "areas" => working_areas(ctx).reject { |a| a.flags.include?("vehicle_interior") }.sort_by(&:key).map do |a|
            Jobs.checkpoint
            { "key" => a.key, "name" => ANSI.strip(a.name), "rooms" => a.rooms.size, "ordinary" => (true if environs.ordinary_areas.key?(a.key)),
              "unusual" => environs.active? ? environs.unusual_in(a) : {} }.compact
          end }
        end

        # Rooms with their values: [value, where it comes from].
        def environs_places(ctx, p)
          ctx.require!("build")
          area = view_area(ctx, key!(p))
          rooms = area.rooms.values
          { "area" => area.key, "ordinary" => environs.ordinary_areas.key?(area.key), "total" => rooms.size,
            "rooms" => rooms.first(MAX_PLACES).each_with_index.map do |r, i|
              Jobs.checkpoint if (i & 63).zero?
              place_row(r)
            end }
        end

        def place_row(room)
          own = world.env(room)
          layer = @engine.mapping.layer_id(room)
          type = environs.defs.type(layer)
          base = type&.[]("env") || {}
          gas = environs.defs.atmosphere(own["atmosphere"] || base["atmosphere"])
          place = environs.make_still(room)
          vals = PLACE_FIELDS.to_h do |f|
            v = f == "map_layer" ? layer : place[f]
            from = if room.attrs.key?(f) then "room"
                   elsif own.key?(f) then "area"
                   elsif gas&.[]("env")&.key?(f) then "atmosphere"
                   elsif base.key?(f) then "kind"
                   end
            [f, v.nil? ? nil : [v, from].compact]
          end.compact
          { "id" => room.id, "name" => ANSI.strip(room.name), "type" => layer, "medium" => place.medium, "values" => vals, "flags" => room.flags.to_a }
        end

        # Prototypes that say something of environments, and what may be said.
        def environs_protos(ctx, p)
          ctx.require!("build")
          kind = p["kind"].to_s
          rows = working_areas(ctx).flat_map do |a|
            a.prototypes.values.filter_map do |pr|
              h = environment_of(pr)
              next if h.nil? && p["all"].to_s != "1"
              next unless kind.empty? || pr.kind == kind

              { "id" => pr.id, "kind" => pr.kind, "name" => ANSI.strip(pr.name.to_s), "area" => a.key, "environment" => h || {} }
            end
          end
          { "protos" => rows.sort_by { |r| r["id"] }.first(3000) }
        end

        def environment_of(proto)
          h = proto.kind == "item" ? proto.data.dig("gear", "props", "environment") : proto.data.dig("props", "environment")
          h.is_a?(Hash) ? h : nil
        end

        # One prototype's environment data, in its area's draft (undo, review
        # and publishing as for every other field).
        def environs_proto_set(ctx, p)
          id = ref!(p)
          area = view_area(ctx, id.split(":").first)
          proto = area.prototypes[id] or raise NotFound, "no prototype #{id}"
          h = p["environment"]
          raise BadRequest, "environment must be an object" unless h.is_a?(Hash)

          h = h.reject { |_, v| v.nil? || v == "" || v == [] || v == {} }
          ENV::Schema.check_props!(h, proto.kind, "environment")
          field = proto.kind == "item" ? "gear" : "props"
          data = JSON.parse(JSON.generate(proto.data[field] || {}))
          raise ValidationError, "#{id} has no equipment data yet: give it a category first (Equipment)." if field == "gear" && data.empty?

          inner = field == "gear" ? (data["props"] ||= {}) : data
          h.empty? ? inner.delete("environment") : inner["environment"] = h
          data.delete("props") if field == "gear" && inner.empty?
          proto_set(ctx, { "id" => id, "field" => field, "value" => JSON.generate(data), "etag" => p["etag"] })
          { "id" => id, "environment" => environment_of(ws.draft(area.key).area.prototypes[id]) || {} }
        end

        def environs_preview(ctx, p)
          ctx.require!("build")
          reg = p["draft"] && environs_draft || environs.defs
          raise ValidationError, "No content pack defines environments." if reg.empty?

          _, room = room_and_area(ctx, ref!(p, "room"))
          items = Array(p["items"]).first(ENV::Preview::MAX_ITEMS).map do |id|
            pr = ws.draft(id.to_s.split(":").first)&.area&.prototypes&.[](id.to_s) || world.prototype(id.to_s) or raise NotFound, "no prototype #{id}"
            pr.data
          end
          skills = p["skills"].is_a?(Hash) ? p["skills"].first(32).to_h { |k, v| [k.to_s, v.to_f.clamp(0, 1_000_000)] } : {}
          values = p["values"].is_a?(Hash) ? Attributes.check_hash(p["values"].first(32).to_h.reject { |_, v| v.nil? || v == "" }) : {}
          ENV::Preview.new(environs, defs: reg).run(room, items: items, skills: skills, flags: Array(p["flags"]).first(32).map(&:to_s), values: values)
        end

        def environs_live(ctx, _p)
          ctx.require!("admin")
          e = environs
          vs = @engine.vehicles
          { "summary" => e.summary, "ordinary" => e.ordinary_areas.keys.sort,
            "exposed" => e.tracks.keys.first(500).map do |c|
              { "name" => c.name, "room" => c.room&.id, "exposures" => e.exposures_on(c).map { |x, f| "#{x.name} (#{f.round(1)})" }, "levels" => e.levels(c) }
            end,
            "vessels" => (vs.enabled? ? vs.vehicles : []).select { |v| e.vessel?(v) }.first(500).map do |v|
              { "id" => v.id, "name" => v.name, "room" => v.room&.id, "looked_after" => e.ship_active?(v) }.merge(e.vessel_payload(v) || {})
            end }
        end

        # Do environments apply to an area that is older than they are?
        def environs_switch(ctx, p)
          ctx.require!("admin")
          area = p["area"].to_s == "all" ? :all : (world.areas[key!(p)] or raise NotFound, "no area #{p['area']}")
          keys = environs.set_environments(area, p["on"] == true, by: nil)
          Log.audit("ENVIRONMENTS #{p['on'] == true ? 'on' : 'off'} #{keys.join(' ')} by #{ctx.account.name} (studio)")
          { "areas" => keys, "on" => p["on"] == true, "ordinary" => environs.ordinary_areas.keys.sort }
        end
      end
    end
  end
end
