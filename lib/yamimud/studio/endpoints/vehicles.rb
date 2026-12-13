# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Vehicles and Mounts tab.
      #
      # Designer: every vehicle definition (categories, scales, movement
      # modes and profiles, crew roles, interiors, sensors, control, damage
      # and power policies, states, blueprints, mount behaviours, autonomy
      # profiles, policy) as global records edited through the geography
      # draft, so drafts, revisions, publishing and rollback are the ones the
      # Drafts tab already has. Prototypes (mounts, vehicles, mechs, ships,
      # drones, components) are edited like any other prototype.
      #
      # Preview: effective statistics, resources, power budget, mass,
      # movement per mode, armour and scale, weapon compatibility, cargo,
      # positions and what the control policy lets a pilot contribute, for
      # a prototype (or an unsaved design) with chosen components, against
      # the live or the draft definitions. Computed from data: it never
      # spawns anything or touches the world.
      #
      # Live (admins): the vehicles in the world, where they are, who owns
      # and who is aboard them; restoring one is audited.
      module Vehicles
        ROUTES = [
          ["GET", "/api/vehicles/defs", :vehicles_defs],
          ["POST", "/api/vehicles/preview", :vehicles_preview],
          ["GET", "/api/vehicles/live", :vehicles_live],
          ["POST", "/api/vehicles/restore", :vehicles_restore, true]
        ].freeze

        def vehicles_sys = @engine.vehicles

        def vehicles_defs(ctx, _p)
          ctx.require!("build")
          s = vehicles_sys
          out = { "enabled" => s.enabled?, "can_edit" => ctx.can?("admin"), "live" => s.defs.to_h,
                  "record_types" => YamiMUD::Vehicles::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "kinds" => YamiMUD::Vehicles::KINDS.to_h { |k, v| [v[:record], { "kind" => k.to_s, "dsl" => v[:dsl]&.to_s }] },
                  "prototypes" => vehicle_prototypes, "components" => component_prototypes }
          if (draft = ws.geo_draft)
            reg = YamiMUD::Vehicles::Registry.build(s.flat_ops, draft.geo.records)
            out["draft"] = reg.to_h.merge("new_problems" => s.check_records(draft.geo.records))
          end
          out
        end

        def vehicle_prototypes
          world.prototype_ids.filter_map do |id|
            pr = world.prototype(id)
            next unless pr.data["vehicle"].is_a?(Hash)

            { "id" => id, "name" => pr.name, "kind" => pr.kind, "category" => pr.data.dig("vehicle", "category"), "layout" => pr.data["layout"] }
          end.first(2000)
        end

        def component_prototypes
          world.prototype_ids.filter_map do |id|
            g = world.prototype(id).data["gear"]
            next unless g.is_a?(Hash) && g["vehicle"].is_a?(Hash)

            { "id" => id, "name" => world.prototype(id).name, "slots" => Array(g["slots"]).flatten, "kind" => g.dig("vehicle", "kind"),
              "weapon" => !g["weapon"].nil? }
          end.first(2000)
        end

        def vehicles_preview(ctx, p)
          ctx.require!("build")
          s = vehicles_sys
          raise ValidationError, "Vehicles are not enabled." unless s.enabled? || ws.geo_draft

          proto = if p["data"].is_a?(Hash)
                    d = p["data"]
                    d = d.merge("vehicle" => YamiMUD::Vehicles.check_proto!(d["vehicle"])) if d["vehicle"]
                    d
                  else
                    str(p, "prototype")
                  end
          defs = p["draft"] && ws.geo_draft ? YamiMUD::Vehicles::Registry.build(s.flat_ops, ws.geo_draft.geo.records) : s.defs
          comps = p["components"].is_a?(Hash) ? p["components"].first(64).to_h { |k, v| [k.to_s, v.to_s] } : {}
          weapons = p["weapons"].is_a?(Array) ? p["weapons"].first(200).map(&:to_s) : nil
          ctl = p["controller"].is_a?(Hash) ? p["controller"].first(32).to_h { |k, v| [k.to_s, v.to_f] } : {}
          s.preview(proto, components: comps, weapons: weapons, controller: ctl, defs: defs)
        end

        def vehicles_live(ctx, _p)
          ctx.require!("admin")
          s = vehicles_sys
          { "summary" => s.enabled? ? s.summary : {},
            "vehicles" => s.vehicles.first(1000).map do |v|
              { "id" => v.id, "name" => v.name, "proto" => v.proto_id, "room" => v.room&.id, "owner" => s.owner_name(v),
                "state" => s.destroyed?(v) ? "wrecked" : (s.powered?(v) ? "running" : "off"), "mode" => s.mode(v),
                "aboard" => s.occupants_by_position(v).transform_values { |l| l.map(&:name) }.reject { |_, l| l.empty? },
                "moving" => s.moving?(v), "parked" => s.parked?(v),
                "mounted" => ((r = s.rider_holding(v)) && s.mounted_status(r)&.merge("rider" => r.name)) }.compact
            end }
        end

        def vehicles_restore(ctx, p)
          ctx.require!("admin")
          v = vehicles_sys.vehicle(str(p, "id")) or raise NotFound, "no vehicle #{p['id']}"
          vehicles_sys.staff_restore(v, by: ctx.account.name)
          Log.audit("VEHICLE restore #{v.id} by #{ctx.account.name} (studio)")
          { "restored" => v.id }
        end
      end
    end
  end
end
