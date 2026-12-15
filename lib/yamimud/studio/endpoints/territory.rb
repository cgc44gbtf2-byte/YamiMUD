# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Territory tab (public/studio/studio.js, viewTerritory), and the
      # territories panel of the room inspector.
      #
      # Definitions (builders read; admins edit global records through the
      # geography draft): territory types, territories, alliances and the
      # policy, live and draft side by side with their problems.
      #
      # Territories (builders): every territory's state, holder, extent and
      # statistics; one territory in detail (rooms, borders, policies,
      # upkeep, history); the territories of a room for the room editor;
      # validation (conflicts, missing rooms, territories outside their
      # parents, broken contiguity).
      #
      # Administration (admins, audited): assign a holder, set a state,
      # add or remove a room, set a statistic or a policy, repair; the audit.
      module Territory
        ROUTES = [
          ["GET", "/api/territory/defs", :territory_defs],
          ["GET", "/api/territory/list", :territory_list],
          ["GET", "/api/territory/show", :territory_show],
          ["GET", "/api/territory/room", :territory_room],
          ["GET", "/api/territory/validate", :territory_validate],
          ["GET", "/api/territory/audit", :territory_audit],
          ["POST", "/api/territory/admin", :territory_admin, true]
        ].freeze

        def territory_sys = @engine.territories

        def territory_defs(ctx, _p)
          ctx.require!("build")
          s = territory_sys
          out = { "enabled" => s.active?, "can_edit" => ctx.can?("admin"), "live" => s.defs.to_h,
                  "record_types" => YamiMUD::Territory::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "states" => YamiMUD::Territory::STATES, "transitions" => YamiMUD::Territory::TRANSITIONS,
                  "topics" => YamiMUD::Territory::TOPICS, "stats" => YamiMUD::Territory::STATS,
                  "relations" => YamiMUD::Territory::RELATIONS, "agreements" => YamiMUD::Territory::AGREEMENTS,
                  "methods" => YamiMUD::Territory::METHODS, "rule_words" => YamiMUD::Territory::RULE_WORDS }
          if (draft = ws.geo_draft)
            reg = YamiMUD::Territory::Registry.build(s.flat_ops, draft.geo.records, hooks: s.merged_hooks)
            out["draft"] = reg.to_h.merge("new_problems" => s.check_records(draft.geo.records))
          end
          out
        end

        def territory_list(ctx, p)
          ctx.require!("build")
          s = territory_sys
          return { "enabled" => false, "territories" => [] } unless s.active?

          list = s.holdings
          list = list.select { |h| h.type.id == p["type"].to_s } unless p["type"].to_s.empty?
          list = list.select { |h| h.state == p["state"].to_s } unless p["state"].to_s.empty?
          list = list.sort_by { |h| [h.level, h.name] }
          { "enabled" => true, "stats" => s.stats_h, "total" => list.size,
            "territories" => list.first(int(p, "limit", 1000).clamp(1, 20_000)).map { |h| s.holding_h(h) } }
        end

        def territory_show(ctx, p)
          ctx.require!("build")
          s = territory_sys
          raise ValidationError, "Territory is not enabled." unless s.active?

          h = s.holding(str(p, "id")) or raise NotFound, "no territory #{p['id']}"
          out = s.holding_h(h, detail: true)
          out["audit"] = s.audit_log(100, territory: h.id) if ctx.can?("admin")
          out
        end

        # The territories a room is in (for the room editor).
        def territory_room(ctx, p)
          ctx.require!("build")
          s = territory_sys
          room = world.room(str(p, "id")) or raise NotFound, "no room #{p['id']}"
          return { "enabled" => false, "territories" => [] } unless s.active?

          { "enabled" => true, "room" => room.id, "territories" => s.at(room).map { |h| s.holding_h(h) },
            "border" => s.at(room).select { |h| s.borders(h).key?(room.id) }.map(&:id), "can_edit" => ctx.can?("admin") }
        end

        def territory_validate(ctx, _p)
          ctx.require!("build")
          s = territory_sys
          return { "enabled" => false, "problems" => [] } unless s.active?

          { "enabled" => true, "problems" => s.validate }
        end

        def territory_audit(ctx, p)
          ctx.require!("admin")
          { "log" => territory_sys.audit_log(int(p, "n", 200).clamp(1, 5000), territory: p["id"].to_s.empty? ? nil : p["id"].to_s) }
        end

        # {id, action: assign|state|add_room|remove_room|stat|policy|repair|sweep, controller, state, room, stat, value, topic, rule, why}
        def territory_admin(ctx, p)
          ctx.require!("admin")
          s = territory_sys
          raise ValidationError, "Territory is not enabled." unless s.active?

          by = "Studio:#{ctx.account&.name}"
          action = str(p, "action")
          if action == "sweep"
            s.sweep!
            return { "ok" => true }
          end
          h = s.holding(str(p, "id")) or raise NotFound, "no territory #{p['id']}"
          why = p["why"].to_s[0, 200]
          why = nil if why.empty?
          case action
          when "assign" then s.assign!(by, h, p["controller"].to_s.empty? ? nil : p["controller"].to_s, why: why || "studio")
          when "state" then s.change_state!(h, str(p, "state"), by: by, why: why || "studio", force: true)
          when "add_room", "remove_room"
            room = world.room(str(p, "room")) or raise NotFound, "no room #{p['room']}"
            action == "add_room" ? studio_add_room(s, h, room, by) : studio_remove_room(s, h, room, by)
          when "stat"
            v = Float(p["value"].to_s, exception: false) or raise ValidationError, "value must be a number"
            s.set_stat!(h, str(p, "stat"), v, reason: "studio", by: by)
            s.history!(h, "stat", by: by, stat: str(p, "stat"), value: v)
          when "policy" then studio_policy(s, h, str(p, "topic"), p["rule"], by)
          when "repair" then return { "ok" => true, "done" => s.repair!(by, h), "territory" => s.holding_h(h, detail: true) }
          else raise ValidationError, "action: assign, state, add_room, remove_room, stat, policy, repair or sweep"
          end
          Log.audit("STUDIO territory #{action} #{h.id} by #{ctx.account&.name}")
          { "ok" => true, "territory" => s.holding(h.id) ? s.holding_h(h, detail: true) : nil }
        end

        # (staff boundaries: no claims policy or cost, but every other rule
        # of boundaries: no overlap at one level, inside the parent)
        def studio_add_room(s, h, room, by)
          raise ValidationError, "#{h.name} already has #{room.id}" if s.includes?(h, room)

          s.check_room_free!(room, h.type, except: h)
          s.check_contained!(h, room)
          if Array(h.st["rooms_del"]).include?(room.id)
            h.st["rooms_del"].delete(room.id)
          else
            ((h.st["rooms_add"] ||= []) << room.id).uniq!
          end
          s.reindex!
          s.history!(h, "expanded", by: by, room: room.id)
          s.dirty!(h)
          s.publish(:territory_expanded, territory: h.id, room: room.id, by: by)
        end

        def studio_remove_room(s, h, room, by)
          raise ValidationError, "#{room.id} isn't part of #{h.name}" unless s.includes?(h, room)
          if (kid = s.children(h).find { |k| s.includes?(k, room) })
            raise ValidationError, "#{kid.name} holds #{room.id}: remove it there first"
          end

          if Array(h.st["rooms_add"]).include?(room.id)
            h.st["rooms_add"].delete(room.id)
          else
            ((h.st["rooms_del"] ||= []) << room.id).uniq!
          end
          h.st.dig("def", "rooms")&.delete(room.id)
          s.reindex!
          s.history!(h, "contracted", by: by, room: room.id)
          s.dirty!(h)
          s.publish(:territory_contracted, territory: h.id, room: room.id, by: by)
        end

        def studio_policy(s, h, topic, rule, by)
          raise ValidationError, "topic: #{YamiMUD::Territory::TOPICS.join(', ')}" unless YamiMUD::Territory::TOPICS.include?(topic)

          pol = (h.st["policies"] ||= {})
          before = pol[topic]
          if rule.nil? || rule.to_s == "default" || rule.to_s.empty?
            pol.delete(topic)
          else
            r = rule.is_a?(String) && rule.start_with?("{") ? JSON.parse(rule) : rule
            r = YamiMUD::Gear.json_value(r, "rule") unless r.is_a?(String)
            YamiMUD::Territory.check_rule!(r, topic)
            s.check_rule_refs!(r, topic)
            pol[topic] = r
          end
          s.history!(h, "policy", by: by, topic: topic, rule: pol[topic] || "default")
          s.dirty!(h)
          s.publish(:territory_policy_changed, territory: h.id, topic: topic, from: before, to: pol[topic], by: by)
        rescue JSON::ParserError
          raise ValidationError, "rule: a word or a JSON object"
        end
      end
    end
  end
end
