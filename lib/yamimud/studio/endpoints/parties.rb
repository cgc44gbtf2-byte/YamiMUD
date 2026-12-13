# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Parties tab (public/studio/studio.js, viewParties).
      #
      # Definitions (builders): roles, reward types and the policy as
      # global records edited through the geography draft (drafts,
      # revisions, publishing and rollback as for every record); the live
      # and draft definitions side by side, with their problems.
      #
      # Simulate (builders): how a defeat would be shared: members with
      # their damage, damage prevented, healing, support, level and
      # whether they were present, against the live or draft policy, by
      # each method; and which reward types would be granted. Nothing in
      # the world changes.
      #
      # Live (admins): every party, its members (online or away, position,
      # role, following, ready), invitations, marks, ready check, rolls,
      # instances and recent history; and staff actions (disband, remove a
      # member, set the leader, clear marks, cancel a ready check), which
      # are audited.
      module Parties
        ROUTES = [
          ["GET", "/api/parties/defs", :parties_defs],
          ["POST", "/api/parties/simulate", :parties_simulate],
          ["GET", "/api/parties/live", :parties_live],
          ["GET", "/api/parties/show", :parties_show],
          ["POST", "/api/parties/action", :parties_action, true]
        ].freeze

        def parties_sys = @engine.parties

        def parties_defs(ctx, _p)
          ctx.require!("build")
          s = parties_sys
          out = { "enabled" => s.active?, "can_edit" => ctx.can?("admin"), "live" => s.defs.to_h,
                  "record_types" => YamiMUD::Parties::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "kinds" => YamiMUD::Parties::KINDS.to_h { |k, v| [v[:record], { "kind" => k.to_s, "dsl" => v[:dsl]&.to_s }] },
                  "reward_methods" => YamiMUD::Parties::REWARD_METHODS, "loot_methods" => YamiMUD::Parties::LOOT_METHODS,
                  "reward_kinds" => YamiMUD::Parties::REWARD_KINDS, "permissions" => YamiMUD::Parties::PERMISSIONS,
                  "visibilities" => YamiMUD::Parties::VISIBILITIES }
          if (draft = ws.geo_draft)
            reg = YamiMUD::Parties::Registry.build(s.flat_ops, draft.geo.records, hooks: s.merged_hooks)
            out["draft"] = reg.to_h.merge("new_problems" => s.check_records(draft.geo.records))
          end
          out
        end

        # {members: [{name, damage, prevented, healing, support, level, present, idle}], pool: n, draft: true}
        def parties_simulate(ctx, p)
          ctx.require!("build")
          s = parties_sys
          defs = p["draft"] && ws.geo_draft ? YamiMUD::Parties::Registry.build(s.flat_ops, ws.geo_draft.geo.records, hooks: s.merged_hooks) : s.defs
          list = Array(p["members"])
          raise ValidationError, "1 to 100 members" if list.empty? || list.size > 100

          pool = (p["pool"] || 100).to_f.clamp(0, 1e9)
          rows = {}
          list.each_with_index do |m, i|
            raise ValidationError, "each member is an object" unless m.is_a?(Hash)

            name = m["name"].to_s.strip[0, 30]
            name = "member #{i + 1}" if name.empty?
            rows[name] = m
          end
          s.with_defs(defs) do
            rp = s.rp
            taken = rows.values.sum { |m| m["taken"].to_f }
            cap = rp["heal_cap"].to_f * taken
            info = rows.to_h do |name, m|
              heal = taken.positive? ? [m["healing"].to_f, cap].min : m["healing"].to_f
              support = [m["support"].to_i, rp["support_cap"].to_i].min
              score = m["damage"].to_f + m["prevented"].to_f + heal + support * rp["support_value"].to_f
              why = if m["present"] == false then "too far"
                    elsif m["online"] == false && !rp["offline"] then "disconnected"
                    elsif m["idle"].to_f > rp["idle_seconds"].to_f && rp["idle_seconds"].to_f.positive? && !score.positive? then "idle"
                    end
              [name, { "score" => score.round(2), "level" => m["level"]&.to_f, "healing" => heal.round(2), "support" => support,
                       "excluded" => why }.compact]
            end
            methods = (p["method"] ? [p["method"].to_s] : YamiMUD::Parties::REWARD_METHODS - ["custom"]) & YamiMUD::Parties::REWARD_METHODS
            by_method = methods.to_h do |meth|
              shares = s.shares_for(meth, info.reject { |_, r| r["excluded"] })
              sum = shares.values.sum
              [meth, info.keys.to_h { |n| [n, sum.positive? && shares[n] ? (pool * shares[n] / sum).round(2) : 0.0] }]
            end
            { "policy" => rp, "members" => info, "pool" => pool, "shares" => by_method,
              "rewards" => defs.all(:reward).values.map(&:to_h), "level_stat" => s.policy("level_stat") }
          end
        end

        def parties_live(ctx, _p)
          ctx.require!("admin")
          s = parties_sys
          { "enabled" => s.active?, "stats" => s.stats_h, "problems" => s.defs.problems,
            "parties" => s.parties.sort_by { |x| -x.created }.first(500).map { |x| s.summary(x).except("marks", "rolls", "check") } }
        end

        def parties_show(ctx, p)
          ctx.require!("admin")
          s = parties_sys
          x = s.party(str(p, "id")) or raise NotFound, "no party #{p['id']}"
          s.summary(x).merge("history" => x.history.last(50), "instances" => s.instances_of(x),
                             "invites" => s.instance_variable_get(:@invites).filter_map { |cid, by| (i = by[x.id]) && i.merge("target" => cid) })
        end

        # {id, action: disband|kick|leader|clear_marks|cancel_check, member}
        def parties_action(ctx, p)
          ctx.require!("admin")
          s = parties_sys
          raise ValidationError, "Parties are not enabled." unless s.active?

          x = s.party(str(p, "id")) or raise NotFound, "no party #{p['id']}"
          action = str(p, "action")
          s.admin_action(x, action, p["member"])
          Log.audit("STUDIO party #{action} #{x.id}#{" #{p['member']}" if p['member']} by #{ctx.account&.name}")
          { "ok" => true, "party" => s.party(x.id) ? s.summary(x) : nil }
        end
      end
    end
  end
end
