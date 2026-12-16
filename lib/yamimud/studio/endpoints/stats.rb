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
          ["POST", "/api/stats/preview", :stats_preview], ["POST", "/api/stats/entity", :stats_change, true],
          ["GET", "/api/skills/defs", :skills_defs], ["POST", "/api/skills/preview", :skills_preview]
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
            live_entity!(ctx, e, "that NPC")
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

        # -- skills (1.0.0, docs/SKILLS.md#studio) -----------------------------------------------------
        # Skills are statistic records with a "skill" field (scope "skill");
        # techniques, trainers and the skill policy are records too
        # (skill_technique, skill_trainer, skill_policy). They are edited,
        # drafted, validated (circular dependencies included), published and
        # audited like every statistics record; these show them as a tree.

        def skills_defs(ctx, _p)
          draft = ws.geo_draft
          out = { "enabled" => rpg.enabled? && rpg.skills?, "live" => skills_view(rpg.defs), "can_edit" => ctx.can?("admin"),
                  "modes" => RPG::Skills::MODES, "methods" => RPG::Skills::METHODS, "practice_on" => RPG::Skills::PRACTICE_ON,
                  "when_keys" => RPG::Skills::WHEN_KEYS, "fields" => RPG::Skills::KEYS, "events" => RPG::Skills::EVENTS.map(&:to_s) }
          if draft
            d = RPG::Registry.build(rpg.flat_ops, draft.geo.records)
            out["draft"] = skills_view(d).merge("new_problems" => rpg.check_records(draft.geo.records))
          end
          out
        end

        def skills_view(d)
          live = d.equal?(rpg.defs)
          { "categories" => d.categories.values.select(&:skill).map(&:to_h),
            "skills" => d.skills.values.map { |st| st.to_h.merge("children" => d.skill_children[st.id] || []) },
            "roots" => d.skills.values.reject { |st| st.skill["parent"] && d.skill(st.skill["parent"]) }.map(&:id),
            "techniques" => d.techniques.values.map(&:to_h), "trainers" => d.trainers.values.map(&:to_h),
            "policy" => d.skill_policy, "ladders" => d.ladders.values.map(&:to_h),
            "problems" => d.problems.grep(/skill|technique|trainer/) + (live ? rpg.technique_action_problems : []) }
        end

        # A skill's progression path, without changing anything: each rank
        # (its threshold and the experience from the one before at the
        # given statistics' scaling), what opens there (techniques,
        # passives, milestones, specializations), and what learning it
        # needs. With "draft": the draft's definitions.
        def skills_preview(_ctx, p)
          d = p["draft"] && (draft = ws.geo_draft) ? RPG::Registry.build(rpg.flat_ops, draft.geo.records) : rpg.defs
          st = d.skill(str(p, "skill")) || d.find_skill(str(p, "skill")) or raise NotFound, "no skill #{p['skill']}"
          h = st.skill
          ref = d.skill_policy["stat_ref"].to_f
          ref = 100.0 unless ref.positive?
          stats = (p["stats"] || {}).to_h
          factor = 1.0 + (h["scaling"] || {}).sum { |sid, w| w.to_f * (stats[sid].to_f / ref) }
          mult = (h["multiplier"] || 1).to_f * d.skill_policy["multiplier"].to_f * factor
          at = ->(x) { x.is_a?(Numeric) ? x.to_f : (d.ladder_for(st)&.ranks&.find { |n, _| n.casecmp?(x.to_s) }&.last || x.to_s[/\d+/].to_f) }
          ladder = d.ladder_for(st)
          cap = [(h["cap"] || st.max).to_f, st.max].min
          points = (ladder&.ranks || [["", st.min]]).map { |n, v| [n, v.to_f] }.select { |_, v| v <= cap }
          prev = st.min.to_f
          steps = points.each_with_index.map do |(name, v), i|
            nxt = points[i + 1]&.last || cap
            opens = d.techniques.values.select { |t| t.skills.key?(st.id) && at.(t.skills[st.id]) >= v && at.(t.skills[st.id]) < (i + 1 < points.size ? nxt : cap + 1) }
            row = { "rank" => name, "index" => i + 1, "at" => v, "experience" => mult.positive? ? ((v - prev) / mult).round(1) : nil,
                    "techniques" => opens.map { |t| { "id" => t.id, "name" => t.name, "kind" => t.kind, "mode" => t.mode, "combination" => t.skills.size > 1 || !t.any_skills.empty? } },
                    "passives" => Array(h["passives"]).select { |x| (a = at.(x["at"] || 0)) >= v && a < (i + 1 < points.size ? nxt : cap + 1) },
                    "milestones" => Array(h["milestones"]).select { |x| (a = at.(x["at"])) >= v && a < (i + 1 < points.size ? nxt : cap + 1) },
                    "specializations" => (d.skill_children[st.id] || []).filter_map { |c| (cs = d.skill(c)) && (need = (cs.skill["prereqs"] || {})[st.id]) && need.to_f >= v && need.to_f < (i + 1 < points.size ? nxt : cap + 1) ? cs.id : nil } }
            prev = v
            row
          end
          chain = []
          cur = st
          while (par = cur.skill["parent"]) && (ps = d.skill(par)) && chain.size < 32
            chain << ps.id
            cur = ps
          end
          { "skill" => st.to_h, "ancestors" => chain, "children" => d.skill_children[st.id] || [], "cap" => cap,
            "experience_factor" => mult.round(4), "steps" => steps,
            "trainers" => d.trainers.values.select { |t| t.skills.key?(st.id) }.map { |t| { "id" => t.id, "name" => t.name, "spec" => t.skills[st.id] } },
            "needs" => { "prereqs" => h["prereqs"] || {}, "stats" => h["stats"] || {}, "requires" => h["requires"],
                         "methods" => h["methods"] || d.skill_policy["methods"] } }
        end
      end
    end
  end
end
