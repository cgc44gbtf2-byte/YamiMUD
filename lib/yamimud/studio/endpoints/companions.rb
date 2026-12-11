# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Companions tab (public/studio/studio.js, viewCompanions).
      #
      # Designer: every companion definition (categories, templates,
      # acquisition methods, personalities, growth, care, bond profiles,
      # abilities, evolutions, rebirth and ascension, fusion and
      # augmentation, breeding, summons, synchronization, recovery, storage,
      # the policy) as global records edited through the geography draft
      # (drafts, revisions, publishing and rollback as for every record).
      #
      # Preview: a template as it would be at a chosen level, rebirth count
      # and bond, against the live or the draft definitions: statistics by
      # level (fixed growth exactly; random growth as its range), the
      # experience curve, the evolution tree, abilities and when they can be
      # learned, bond milestones, care, acquisition and other costs,
      # recovery, the equipment slots of its body and its appearance. Worked
      # out from data: nothing is spawned, saved or announced.
      #
      # Live (admin): companions in the world, by owner.
      module Companions
        ROUTES = [
          ["GET", "/api/companions/defs", :companions_defs],
          ["POST", "/api/companions/preview", :companions_preview],
          ["GET", "/api/companions/live", :companions_live]
        ].freeze

        def companions_sys = @engine.companions

        def companions_defs(ctx, _p)
          ctx.require!("build")
          s = companions_sys
          out = { "enabled" => s.active?, "can_edit" => ctx.can?("admin"), "live" => s.defs.to_h,
                  "record_types" => YamiMUD::Companions::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "kinds" => YamiMUD::Companions::KINDS.to_h { |k, v| [v[:record], { "kind" => k.to_s, "dsl" => v[:dsl]&.to_s }] },
                  "modes" => YamiMUD::Companions::MODES, "methods" => YamiMUD::Companions::METHODS,
                  "outcomes" => YamiMUD::Companions::OUTCOMES, "stats" => companion_stat_ids }
          if (draft = ws.geo_draft)
            reg = YamiMUD::Companions::Registry.build(s.flat_ops, draft.geo.records, hooks: s.merged_hooks)
            out["draft"] = reg.to_h.merge("new_problems" => s.check_records(draft.geo.records))
          end
          out
        end

        def companion_stat_ids = @engine.rpg.enabled? ? @engine.rpg.defs.stats.keys : []

        # {template: id, level: n, rebirths: n, ascension: n, bond: n, draft: true}
        def companions_preview(ctx, p)
          ctx.require!("build")
          s = companions_sys
          draft = p["draft"] && ws.geo_draft
          defs = draft ? YamiMUD::Companions::Registry.build(s.flat_ops, ws.geo_draft.geo.records, hooks: s.merged_hooks) : s.defs
          raise ValidationError, "Companions are not enabled (and there is no draft to preview)." if defs.empty?

          t = defs.template(str(p, "template")) or raise NotFound, "no companion template #{p['template']}"
          level = int(p, "level", 1).clamp(1, 1000)
          out = nil
          s.with_defs(defs) { out = companion_preview_for(s, defs, t, level, p) }
          out
        end

        def companion_preview_for(s, defs, t, level, p)
          lv = (defs.policy["levels"] || {}).merge(t["levels"] || {})
          cap = (lv["max"] || 50).to_i
          level = [level, cap].min
          rules = defs.hooks.fetch(:growth_rules, {})
          curve = (1...[cap, 100].min).map do |l|
            [l, (YamiMUD::Gear::Formula.eval(lv["curve"] || 100, { "level" => l }, rules: rules).to_f rescue nil)]
          end
          g = defs.growth(t["growth"])
          rb = defs.rebirth(t["rebirth"])
          asc = defs.rebirth(t["ascension"])
          rebirths = int(p, "rebirths", 0).clamp(0, rb ? (rb["max"] || 100).to_i : 0)
          ascension = int(p, "ascension", 0).clamp(0, asc ? (asc["max"] || 100).to_i : 0)
          bonus = 1.0 + (rb ? rb["growth_bonus"].to_f * rebirths : 0.0)
          stats = companion_stat_table(t, g, level, bonus)
          {
            "template" => t.to_h, "category" => defs.category(t["category"])&.to_h, "level" => level, "cap" => cap,
            "statistics" => stats, "curve" => curve, "total_xp" => curve.first(level - 1).sum { |_, n| n.to_f }.round,
            "growth" => g&.to_h, "evolution" => evolution_tree(defs, t.id, 0, {}),
            "abilities" => companion_ability_rows(defs, t), "slots" => t["ability_slots"],
            "bond" => (b = defs.bond(t["bond"])) && { "max" => b["max"] || 100, "milestones" => (b["milestones"] || {}).sort_by { |k, _| k.to_f }.map { |k, m| m.merge("at" => k.to_f) },
                                                         "gains" => b["gains"], "losses" => b["losses"], "at" => num(p, "bond", 0).to_f },
            "care" => Array(t["care"]).filter_map { |id| (d = defs.care(id)) && d.to_h.merge("hours_to_low" => d["low"] && d["decay"].to_f.positive? ? ((d["max"].to_f - d["low"].to_f) / d["decay"].to_f).round(1) : nil) },
            "acquisition" => defs.all(:acquisition).values.select { |a| Array(a["templates"]).include?(t.id) }.map { |a| a.to_h.merge("cost_text" => s.costs_text(a["costs"])) },
            "rebirth" => rb&.to_h&.merge("cost_text" => s.costs_text(rb["costs"]), "count" => rebirths),
            "ascension" => asc&.to_h&.merge("cost_text" => s.costs_text(asc["costs"]), "tier" => ascension,
                                            "mods" => (asc["mods"] || {}).transform_values { |n| n.to_f * ascension }),
            "recovery" => (defs.recovery(t["recovery"] || defs.category(t["category"])&.[]("recovery")) || defs.all(:recovery).values.first)&.to_h,
            "summons" => defs.all(:summon).values.select { |x| x["template"] == t.id }.map(&:to_h),
            "sync" => defs.all(:sync).values.select { |x| Array(x["templates"]).empty? || Array(x["templates"]).include?(t.id) }.map(&:to_h),
            "fusion" => defs.all(:fusion).values.select { |x| Array(x["sources"]).include?(t.id) || x["result"] == t.id }.map(&:to_h),
            "breeding" => defs.all(:breeding).values.select { |x| Array(x["templates"]).include?(t.id) }.map(&:to_h),
            "equipment" => companion_slots(t), "appearance" => companion_look(t)
          }
        end

        # Base statistics at level 1 and at `level`: fixed growth exactly,
        # random growth as [lowest, highest].
        def companion_stat_table(t, g, level, bonus)
          ids = companion_stat_ids
          ids = (t["stats"] || {}).keys if ids.empty?
          ids.to_h do |stat|
            spec = (t["stats"] || {})[stat]
            lo, hi = spec.is_a?(Array) ? spec.map(&:to_f) : [spec.to_f, spec.to_f]
            per = (g && g["per_level"] || {})[stat]
            aff = (g && g["affinity"] || {}).fetch(stat, 1.0).to_f * bonus
            plo, phi = if per.is_a?(Array) && g["mode"] != "fixed" then per.map(&:to_f)
                       elsif per then [Array(per).sum.to_f / Array(per).size] * 2
                       else [0.0, 0.0]
                       end
            n = level - 1
            at_lo = lo + plo * aff * n
            at_hi = hi + phi * aff * n
            if (c = (g && g["cap"] || {})[stat])
              at_lo = [at_lo, c.to_f].min
              at_hi = [at_hi, c.to_f].min
            end
            [stat, { "start" => [lo, hi].uniq, "at_level" => [at_lo.round(2), at_hi.round(2)].uniq,
                     "per_level" => per, "cap" => g && (g["cap"] || {})[stat], "training" => g && (g["training"] || {})[stat] }]
          end
        end

        def evolution_tree(defs, tid, depth, seen)
          return [] if depth > 8 || seen[tid]

          seen = seen.merge(tid => true)
          defs.evolutions_from(tid).map do |e|
            to = defs.template(e["to"])
            { "id" => e.id, "name" => e.name, "to" => e["to"], "to_name" => to&.name, "requires" => e["requires"], "costs" => e["costs"],
              "cost_text" => companions_sys.costs_text(e["costs"]), "reversible" => e["reversible"] == true, "grants" => Array(e["grants"]),
              "mods" => e["mods"], "next" => evolution_tree(defs, e["to"], depth + 1, seen) }
          end
        end

        def companion_ability_rows(defs, t)
          (Array(t["abilities"]) | Array(t["starting"])).filter_map do |id|
            a = defs.ability(id) or next
            { "id" => a.id, "name" => a.name, "kind" => a["kind"] || "active", "action" => a["action"], "starting" => Array(t["starting"]).include?(id),
              "learn" => a["learn"], "slots" => (a["slots"] || 1).to_i, "mods" => a["mods"], "mastery" => a["mastery"] }
          end
        end

        def companion_slots(t)
          g = @engine.gear
          return [] unless g.enabled? && t["proto"]

          e = Mobile.new(id: "preview:companion", name: "preview", proto_id: t["proto"])
          e["layout"] = t["layout"] if t["layout"]
          g.slot_keys(e).keys
        rescue StandardError
          []
        end

        def companion_look(t)
          pr = t["proto"] && world.prototype(t["proto"])
          { "prototype" => t["proto"], "name" => pr&.name, "description" => pr&.data&.[]("description"),
            "appearance" => t["appearance"] || pr&.data&.[]("appearance"), "fx" => Array(t["fx"]), "props" => t["props"] }
        end

        def companions_live(ctx, _p)
          ctx.require!("admin")
          s = companions_sys
          rows = []
          if s.active?
            s.each_companion do |c|
              rows << { "id" => c.id, "name" => c.name, "template" => s.cd(c)["t"], "owner" => s.cd(c)["on"], "status" => s.status(c),
                        "mode" => s.mode(c), "level" => s.level(c), "bond" => s.bond(c).round(1), "room" => c.room&.id,
                        "temporary" => s.temporary?(c), "timers" => s.timers_of(c).map(&:to_s) }
              break if rows.size >= 2000
            end
          end
          { "enabled" => s.active?, "companions" => rows, "stats" => s.stats_h }
        end
      end
    end
  end
end
