# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Statistics Designer.
      #
      # Definitions are global records (statistic, stat_category, rank_ladder,
      # stat_modifier, stacking_policy, stat_policy), edited with the record
      # endpoints like any other global record: they go to the geography
      # draft and are validated, published, revised and rolled back with it
      # (admins). The endpoints here show what is in force, what the draft
      # would make of it, how a value comes about, and a live entity's
      # statistics, which authorized builders may also change (audited
      # transactions).
      module Stats
        ROUTES = [
          ["GET", "/api/stats/defs", :stats_defs], ["GET", "/api/stats/entity", :stats_entity],
          ["POST", "/api/stats/preview", :stats_preview], ["POST", "/api/stats/entity", :stats_change, true]
        ].freeze

        def rpg = @engine.rpg

        # The definitions in force and, when there is a geography draft, the
        # definitions it would put in force (with its problems).
        def stats_defs(ctx, _p)
          draft = ws.geo_draft
          out = { "enabled" => rpg.enabled?, "pack_enabled" => rpg.pack_enabled?, "live" => rpg.defs.to_h,
                  "record_types" => RPG::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "can_edit" => ctx.can?("admin"), "ops" => RPG::OPS, "stacking_modes" => RPG::STACKING_MODES,
                  "group_by" => RPG::GROUP_BY, "persistence" => RPG::PERSISTENCE, "rounding" => RPG::ROUNDING }
          if draft
            d = RPG::Registry.build(rpg.flat_ops, draft.geo.records)
            out["draft"] = d.to_h.merge("new_problems" => rpg.check_records(draft.geo.records))
          end
          out
        end

        # An NPC (by id, in an area the builder may see) or a player (admins).
        def stats_target!(ctx, p)
          ref = str(p, "id")
          e = world.find(ref) || world.character(ref.capitalize) || world.players.find { |c| c.name.casecmp?(ref) }
          raise NotFound, "no NPC or online player #{ref}" unless e.is_a?(Mobile) || e.is_a?(Character)

          if e.is_a?(Character)
            raise PermissionDenied, "players' statistics (admins)" unless ctx.can?("admin")
          else
            area = e.room&.area
            raise PermissionDenied, "that NPC's area" unless area && area_visible?(ctx, area)
          end
          e
        end

        def stats_entity(ctx, p)
          raise ValidationError, "the statistics library is not enabled" unless rpg.enabled?

          e, offline = rpg_target!(ctx, p)
          e = @engine.offline.inspect_character(offline) if offline
          stats_view(e, offline: !offline.nil?)
        end

        def stats_view(e, offline: false)
          b = rpg.block(e)
          out = { "id" => e.is_a?(Character) ? e.name : e.id, "name" => e.name, "kind" => e.kind, "offline" => offline,
                  "proto" => e.respond_to?(:proto_id) ? e.proto_id : nil, "has_stats" => !b.nil? }
          return out unless b

          t = rpg.now
          out.merge("stats" => b.ids.map do |id|
            b.row(id, now: t).merge("base_overridden" => b.base_overridden?(id),
                                    "trace" => rpg.explain(e, id)["trace"])
          end, "omitted" => b.omitted, "defaults" => e.respond_to?(:proto_id) && e.proto_id ? rpg.prototype_stats(e.proto_id) : nil,
                   "definitions_version" => rpg.defs.version)
        end

        # How a value comes about, without changing anything: a natural value
        # (or an entity's) and modifiers, with the live or the draft's
        # definitions.
        def stats_preview(ctx, p)
          defs = rpg.defs
          if p["draft"] && (draft = ws.geo_draft)
            defs = RPG::Registry.build(rpg.flat_ops, draft.geo.records)
          end
          stat = defs.stat(p["stat"].to_s) or raise ValidationError, "unknown statistic #{p['stat']}"
          now = rpg.now
          mods = []
          natural = nil
          if p["entity"]
            e = stats_target!(ctx, { "id" => p["entity"] })
            b = rpg.block(e) or raise ValidationError, "#{e.name} has no statistics"
            natural = b.natural(stat.id)
            mods.concat(b.modifiers(stat.id).reject { |m| m.expired?(now) }) unless p["ignore_entity_modifiers"]
          end
          unless p["natural"].nil?
            natural = RPG::Calculator.natural(stat, RPG.number(p["natural"], "natural"), RPG.number(p["progression"] || 0, "progression"), defs)
          end
          natural ||= RPG::Calculator.natural(stat, stat.start, 0, defs)
          list = p["modifiers"] || []
          raise BadRequest, "modifiers must be a list" unless list.is_a?(Array)
          raise ValidationError, "at most 100 modifiers in a preview" if list.size > 100

          list.each_with_index do |spec, i|
            raise BadRequest, "modifier #{i + 1} must be an object" unless spec.is_a?(Hash)

            spec = spec.merge("stat" => stat.id)
            spec["id"] ||= "preview#{i + 1}"
            m = RPG::Modifier.build(spec, defs, now: now + (i * 1e-6))
            mods.reject! { |x| x.id == m.id }
            mods << m
          rescue ValidationError => e
            raise ValidationError, "modifier #{i + 1}: #{e.message}"
          end
          trace = []
          eff = RPG::Calculator.effective(stat, natural, mods, defs, trace: trace)
          ladder = defs.ladder_for(stat)
          { "stat" => stat.id, "natural" => natural, "effective" => eff, "natural_rank" => ladder&.rank_of(natural)&.name,
            "effective_rank" => ladder&.rank_of(eff)&.name, "trace" => trace,
            "counted" => RPG::Calculator.active(mods, defs).map(&:id), "modifiers" => mods.map { |m| m.describe(now) } }
        end

        # One audited transaction on a live entity:
        #   {"id": "n-1", "changes": [{"op": "base", "stat": "strength", "value": 40},
        #                             {"op": "apply", "modifier": {...}}, {"op": "remove", "modifier_id": "x"}]}
        def stats_change(ctx, p)
          raise ValidationError, "the statistics library is not enabled" unless rpg.enabled?

          e, offline = rpg_target!(ctx, p)
          changes = p["changes"]
          raise BadRequest, "changes must be a non-empty list" unless changes.is_a?(Array) && !changes.empty?
          raise ValidationError, "at most 50 changes at once" if changes.size > 50

          by = "#{ctx.account.name} (studio)"
          return offline_edit(offline, by) { |char| stats_apply(ctx, char, changes, by); stats_view(char, offline: true) } if offline

          stats_apply(ctx, e, changes, by)
          stats_view(e)
        end

        def stats_apply(ctx, e, changes, by)
          rpg.transaction(e, by: by) do |tx|
            changes.each_with_index do |c, i|
              raise BadRequest, "change #{i + 1} must be an object" unless c.is_a?(Hash)

              case c["op"]
              when "base" then tx.set_base(c["stat"], c["value"])
              when "clear_base" then tx.clear_base(c["stat"])
              when "progress" then tx.progress(c["stat"], c["value"])
              when "set_progression" then tx.set_progression(c["stat"], c["value"])
              when "apply"
                spec = (c["modifier"] || {}).to_h
                spec["source"] ||= "studio:#{ctx.account.name.downcase}"
                spec["category"] ||= "admin"
                tx.apply(spec)
              when "remove" then tx.remove(c["modifier_id"].to_s)
              when "reset" then tx.reset(c["what"] || "all", stat: c["stat"])
              when "omit" then tx.omit(c["stat"], true)
              when "restore" then tx.omit(c["stat"], false)
              else raise BadRequest, "change #{i + 1}: unknown op #{c['op'].inspect}"
              end
            rescue ValidationError => err
              raise ValidationError, "change #{i + 1}: #{err.message}"
            end
          end
        end
      end
    end
  end
end
