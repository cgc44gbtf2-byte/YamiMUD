# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Construction workspace (1.0.0).
      #
      # Definitions (builders): categories, blueprints (materials, stages,
      # upgrade paths, functions, terrain, utilities), zones, utilities,
      # workers and the policy, live and in the geography draft, with the
      # problems a draft would add, and a preview of the rooms and exits a
      # blueprint makes. They are records, edited and published with the
      # Studio's records and drafts (validation, review, publishing,
      # rollback): nothing here writes them.
      #
      # Inspection (builders, in the areas they may build in; admins
      # everywhere): projects in progress, structures, their owners,
      # permissions and rooms, validation. Player-built rooms are the
      # world's own rooms, so they are on the Studio map; with overlays,
      # the map marks them, what stands at a site and what is being built.
      #
      # Administration (admins, audited): finish or cancel a project,
      # remove, protect or re-own a structure, set its durability, review
      # room texts, run a tick; the audit.
      module Construction
        ROUTES = [
          ["GET", "/api/construction/defs", :construction_defs],
          ["GET", "/api/construction/overview", :construction_overview],
          ["GET", "/api/construction/structure", :construction_structure],
          ["GET", "/api/construction/project", :construction_project],
          ["GET", "/api/construction/preview", :construction_preview],
          ["GET", "/api/construction/validate", :construction_validate],
          ["GET", "/api/construction/audit", :construction_audit],
          ["POST", "/api/construction/admin", :construction_admin, true]
        ].freeze

        def construction_sys = @engine.construction

        def construction_defs(ctx, _p)
          ctx.require!("build")
          s = construction_sys
          c = YamiMUD::Construction
          out = { "enabled" => s.active?, "can_edit" => ctx.can?("admin"), "live" => s.defs.to_h,
                  "record_types" => c::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "kinds" => c::KINDS_OF_WORK, "permissions" => c::PERMISSIONS, "roles" => c::ROLES, "default_roles" => c::DEFAULT_ROLES,
                  "functions" => c::BUILTIN_FUNCTIONS + s.defs.hooks[:functions].keys, "owner_kinds" => c::OWNER_KINDS,
                  "places" => c::PLACES, "templates" => construction_templates }
          if (draft = ws.geo_draft)
            reg = c::Registry.build(s.flat_ops, draft.geo.records, hooks: s.merged_hooks)
            out["draft"] = reg.to_h.merge("new_problems" => s.check_records(draft.geo.records))
          end
          out
        end

        # Starter records for the "new record" dialog (one per kind).
        def construction_templates
          {
            "construction_category" => { "name" => "Residential" },
            "construction_blueprint" => { "name" => "Hut", "category" => "residential", "kind" => "building", "durability" => 100,
                                          "stages" => [{ "id" => "frame", "name" => "Frame", "work" => 3 }],
                                          "rooms" => [{ "key" => "room", "name" => "A hut" }] },
            "construction_zone" => { "name" => "Building land", "areas" => [], "wilderness" => true },
            "construction_utility" => { "name" => "Power", "unit" => "units" },
            "construction_worker" => { "name" => "Labourer", "kind" => "npc", "rate" => 4, "wage" => { "amount" => 2 } },
            "construction_policy" => { "max_structures_per_owner" => 12 }
          }
        end

        # Whether this account may see what stands in a room's area.
        def construction_visible?(ctx, room_id)
          return true if ctx.can?("admin")

          area = world.areas[room_id.to_s.split(":").first]
          area ? area_visible?(ctx, area) : false
        end

        def construction_overview(ctx, _p)
          ctx.require!("build")
          s = construction_sys
          return { "enabled" => false, "structures" => [], "projects" => [] } unless s.active?

          sts = s.structures.select { |st| construction_visible?(ctx, st["site"]) }
          prs = s.live_projects.select { |pr| construction_visible?(ctx, pr["site"]) }
          { "enabled" => true, "can_edit" => ctx.can?("admin"), "stats" => s.stats_h,
            "structures" => sts.map { |st| s.structure_brief(st).merge("owner_name" => s.owner_name(st["owner"]), "site_name" => world.room(st["site"])&.name, "property" => st["property"], "place" => st["place"], "objective" => st["objective"], "protected" => st["protected"] ? true : false) },
            "projects" => prs.map { |pr| s.project_brief(pr).merge("owner_name" => s.owner_name(pr["owner"]), "site_name" => world.room(pr["site"])&.name, "by" => pr.dig("by", "name")) },
            "pending_texts" => ctx.can?("admin") ? s.pending_texts : [],
            "hidden" => (s.structures.size - sts.size) + (s.live_projects.size - prs.size) }
        end

        def construction_structure(ctx, p)
          ctx.require!("build")
          s = construction_sys
          raise ValidationError, "Construction is not enabled." unless s.active?

          st = s.structure(str(p, "id")) or raise NotFound, "no structure #{p['id']}"
          raise NotFound, "no structure #{p['id']}" unless construction_visible?(ctx, st["site"])

          out = s.structure_detail(st)
          out["roles_text"] = YamiMUD::Construction::ROLES.to_h { |r| [r, s.role_perms(st, r)] }
          out["property_name"] = s.property_of(st)&.name
          out["recoverable"] = s.recoverable(st)
          out["dismantle_refusal"] = s.dismantle_refusal(st)
          out["audit"] = ctx.can?("admin") ? s.audit_log(50, structure: st["id"]) : []
          out
        end

        def construction_project(ctx, p)
          ctx.require!("build")
          s = construction_sys
          raise ValidationError, "Construction is not enabled." unless s.active?

          pr = s.project(str(p, "id")) or raise NotFound, "no project #{p['id']}"
          raise NotFound, "no project #{p['id']}" unless construction_visible?(ctx, pr["site"])

          s.project_view(pr).merge("owner_name" => s.owner_name(pr["owner"]), "site_name" => world.room(pr["site"])&.name,
                                   "history" => Array(pr["history"]).last(50).reverse, "coords" => pr["coords"])
        end

        def construction_preview(ctx, p)
          ctx.require!("build")
          s = construction_sys
          id = str(p, "blueprint")
          if %w[1 true yes].include?(p["draft"].to_s) && (draft = ws.geo_draft)
            reg = YamiMUD::Construction::Registry.build(s.flat_ops, draft.geo.records, hooks: s.merged_hooks)
            raise NotFound, "no blueprint #{id} in the draft" unless reg.blueprint(id)

            return construction_with(s, reg) { s.preview(id) }
          end
          raise NotFound, "no blueprint #{id}" unless s.defs.blueprint(id)

          s.preview(id)
        end

        def construction_with(s, reg)
          was = s.instance_variable_get(:@defs)
          s.instance_variable_set(:@defs, reg)
          yield
        ensure
          s.instance_variable_set(:@defs, was)
        end

        def construction_validate(ctx, _p)
          ctx.require!("build")
          { "problems" => construction_sys.validate }
        end

        def construction_audit(ctx, p)
          ctx.require!("admin")
          { "log" => construction_sys.audit_log(int(p, "limit", 200), structure: p["structure"].to_s.empty? ? nil : p["structure"],
                                                                      project: p["project"].to_s.empty? ? nil : p["project"]) }
        end

        def construction_admin(ctx, p)
          ctx.require!("admin")
          s = construction_sys
          raise ValidationError, "Construction is not enabled." unless s.active?

          by = "Studio:#{ctx.account&.name}"
          action = str(p, "action")
          st = -> { s.structure(str(p, "structure")) || raise(NotFound, "no structure #{p['structure']}") }
          pr = -> { s.project(str(p, "project")) || raise(NotFound, "no project #{p['project']}") }
          case action
          when "tick" then s.tick!
          when "complete" then s.admin_complete!(by, pr.call)
          when "cancel"
            x = pr.call
            s.cancel!(nil, x, "cancelled in the Studio by #{ctx.account&.name}")
            s.audit!(:project_cancelled_by_staff, by: by, project: x["id"])
          when "remove" then s.admin_remove!(by, st.call)
          when "protect" then s.admin_protect!(by, st.call, p["on"] != false && p["on"].to_s != "false")
          when "durability"
            n = Integer(p["value"].to_s, exception: false) or raise ValidationError, "value must be a whole number"
            s.admin_set_durability!(by, st.call, n)
          when "owner" then s.admin_owner!(by, st.call, str(p, "owner"))
          when "review" then s.review_text!(by, str(p, "id"), p["approve"] == true || p["approve"].to_s == "true")
          else raise ValidationError, "action: tick, complete, cancel, remove, protect, durability, owner or review"
          end
          Log.audit("STUDIO construction #{action} by #{ctx.account&.name}")
          { "ok" => true }
        end
      end
    end
  end
end
