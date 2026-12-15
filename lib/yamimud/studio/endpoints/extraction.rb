# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Extraction tab (public/studio/studio.js, viewExtraction), and
      # the deposits panel of the room editor.
      #
      # Definitions (builders read; admins edit global records through the
      # geography draft, builders place deposits in their areas' own
      # records): resources, categories, qualities, activities, deposit
      # types, machines, deposits and the policy, live and draft side by
      # side with their problems.
      #
      # Monitoring (builders): every deposit's live state (worked out to
      # now), consumption and regrowth totals, running machines; a room's
      # deposits for the room editor.
      #
      # Simulator (builders): what an activity yields from a deposit or a
      # deposit type at a given skill and tool, over many cycles, without
      # touching any deposit.
      #
      # Administration (admins, audited): set, reset, refill, exhaust a
      # deposit, clear its environmental effects; the log.
      module Extraction
        ROUTES = [
          ["GET", "/api/extraction/defs", :extraction_defs],
          ["GET", "/api/extraction/deposits", :extraction_deposits],
          ["GET", "/api/extraction/room", :extraction_room],
          ["POST", "/api/extraction/simulate", :extraction_simulate],
          ["GET", "/api/extraction/log", :extraction_log],
          ["POST", "/api/extraction/admin", :extraction_admin, true]
        ].freeze

        def extraction_sys = @engine.extraction

        def extraction_defs(ctx, _p)
          ctx.require!("build")
          s = extraction_sys
          out = { "enabled" => s.active?, "can_edit" => ctx.can?("admin"), "live" => s.defs.to_h,
                  "record_types" => YamiMUD::Extraction::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "kinds" => YamiMUD::Extraction::KINDS.to_h { |k, v| [v[:record], { "kind" => k.to_s, "dsl" => v[:dsl]&.to_s }] },
                  "regen_models" => YamiMUD::Extraction::REGEN_MODELS, "deposit_kinds" => YamiMUD::Extraction::DEPOSIT_KINDS,
                  "modes" => YamiMUD::Extraction::MODES, "visibility" => YamiMUD::Extraction::VISIBILITY,
                  "access_keys" => YamiMUD::Extraction::ACCESS_KEYS }
          if (draft = ws.geo_draft)
            reg = YamiMUD::Extraction::Registry.build(s.flat_ops, draft.geo.records, hooks: s.merged_hooks)
            out["draft"] = reg.to_h.merge("new_problems" => s.check_records(draft.geo.records))
          end
          out
        end

        # Live state, worked out to now (area: one area's deposits).
        def extraction_deposits(ctx, p)
          ctx.require!("build")
          s = extraction_sys
          return { "enabled" => false, "deposits" => [] } unless s.active?

          list = s.monitor(area: p["area"].to_s.empty? ? nil : p["area"].to_s)
          totals = Hash.new { |h, k| h[k] = { "extracted" => 0.0, "regenerated" => 0.0, "deposits" => 0 } }
          list.each do |d|
            dep = s.deposit_by_id(d["id"]) or next
            (dep["resources"] || {}).each_key do |r|
              totals[r]["deposits"] += 1
              share = 1.0 / [(dep["resources"] || {}).size, 1].max
              totals[r]["extracted"] += d["extracted"].to_f * share
              totals[r]["regenerated"] += d["regenerated"].to_f * share
            end
          end
          { "enabled" => true, "stats" => s.stats_h, "deposits" => list.first(int(p, "limit", 500).clamp(1, 5000)), "total" => list.size,
            "resources" => totals.transform_values { |v| v.transform_values { |x| x.is_a?(Float) ? x.round(2) : x } } }
        end

        # The deposits a room has (for the room editor): placed there or in
        # its area, and objects in it that are deposits.
        def extraction_room(ctx, p)
          ctx.require!("build")
          s = extraction_sys
          room = world.room(str(p, "id")) or raise NotFound, "no room #{p['id']}"
          return { "enabled" => false, "deposits" => [] } unless s.active?

          ids = s.deposits_in(room).map(&:id)
          { "enabled" => true, "room" => room.id, "area" => room.area&.key,
            "deposits" => s.monitor.select { |d| ids.include?(d["id"]) },
            "types" => s.defs.all(:deposit_type).values.map { |t| { "id" => t.id, "name" => t.name } },
            "can_place" => ctx.can?("admin") || (room.area && world.can_build?(ctx.account, room.area)) ? true : false }
        end

        # {activity, deposit (id or deposit type), skill, power, efficiency, rank, speed, trials, seed}
        def extraction_simulate(ctx, p)
          ctx.require!("build")
          s = extraction_sys
          raise ValidationError, "Extraction is not enabled." unless s.enabled?

          num = ->(k, d) { Float(p[k].to_s, exception: false) || d }
          s.simulate(activity: str(p, "activity"), deposit: str(p, "deposit"), skill: num.("skill", 0), power: num.("power", 1),
                     efficiency: num.("efficiency", 1), rank: num.("rank", 0), speed: num.("speed", 1),
                     trials: int(p, "trials", 200).clamp(1, 10_000), seed: int(p, "seed", 1))
        end

        def extraction_log(ctx, p)
          ctx.require!("admin")
          { "log" => extraction_sys.admin_log(int(p, "n", 100)) }
        end

        # {deposit, action: set|reset|refill|exhaust|clear_effects, quantity, why}
        def extraction_admin(ctx, p)
          ctx.require!("admin")
          s = extraction_sys
          raise ValidationError, "Extraction is not enabled." unless s.active?

          action = str(p, "action")
          dep = s.admin("Studio:#{ctx.account&.name}", str(p, "deposit"), action, p["quantity"], why: p["why"])
          Log.audit("STUDIO extraction #{action} #{dep.id} by #{ctx.account&.name}")
          { "ok" => true, "deposit" => s.monitor.find { |d| d["id"] == dep.id } }
        end
      end
    end
  end
end
