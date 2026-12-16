# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Achievements and Rankings workspace (1.0.0).
      #
      # Definitions (builders): achievement categories, achievements
      # (criteria, rewards), titles, record categories, records,
      # leaderboards, seasons and the policy, live and in the geography
      # draft, with the problems a draft would add. They are records,
      # edited and published with the Studio's records and drafts
      # (validation, review, publishing, rollback): nothing here writes them.
      #
      # Inspection (builders): what is in force, the leaderboards a page
      # at a time, the hall of fame, validation.
      #
      # Administration (admins, audited): one player's achievements, titles
      # and records; granting and revoking; approving and denying what
      # awaits review; seasons; the hall of fame; the audit.
      module Achievements
        ROUTES = [
          ["GET", "/api/achievements/defs", :achievements_defs],
          ["GET", "/api/achievements/overview", :achievements_overview],
          ["GET", "/api/achievements/board", :achievements_board],
          ["GET", "/api/achievements/subject", :achievements_subject],
          ["GET", "/api/achievements/validate", :achievements_validate],
          ["GET", "/api/achievements/audit", :achievements_audit],
          ["POST", "/api/achievements/admin", :achievements_admin, true]
        ].freeze

        def achievements_sys = @engine.achievements

        def achievements_defs(ctx, _p)
          ctx.require!("build")
          s = achievements_sys
          a = YamiMUD::Achievements
          out = { "enabled" => s.active?, "can_edit" => ctx.can?("admin"), "live" => s.defs.to_h,
                  "record_types" => a::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "sources" => a::Tracking::SOURCES.transform_values { |v| { "events" => v[:events], "text" => v[:text] } },
                  "criteria" => a::CRITERIA, "board_sources" => a::BOARD_SOURCES, "reward_keys" => a::REWARD_KEYS,
                  "title_kinds" => a::TITLE_KINDS, "title_positions" => a::TITLE_POSITIONS, "periods" => a::PERIODS,
                  "templates" => achievements_templates }
          if (draft = ws.geo_draft)
            reg = a::Registry.build(s.flat_ops, draft.geo.records, hooks: s.merged_hooks)
            out["draft"] = reg.to_h.merge("new_problems" => s.check_records(draft.geo.records))
          end
          out
        end

        # Starter records for the "new record" dialog (one per kind).
        def achievements_templates
          {
            "achievement_category" => { "name" => "Deeds" },
            "achievement" => { "name" => "First Steps", "description" => "Travel a hundred rooms.", "points" => 5,
                               "criteria" => [{ "record" => "distance", "min" => 100 }], "rewards" => { "titles" => [] } },
            "title" => { "name" => "Wanderer", "text" => "the Wanderer", "position" => "suffix", "kind" => "feat", "rarity" => "common" },
            "record_category" => { "name" => "Travel" },
            "record_stat" => { "name" => "Rooms travelled", "source" => "distance", "unit" => "rooms" },
            "leaderboard" => { "name" => "Far travelled", "source" => { "record" => "distance" }, "period" => "lifetime", "minimum" => 1 },
            "ranking_season" => { "name" => "First season", "starts" => "2027-01-01", "ends" => "2027-04-01" },
            "achievement_policy" => { "page_size" => 10 }
          }
        end

        def achievements_overview(ctx, _p)
          ctx.require!("build")
          s = achievements_sys
          return { "enabled" => false } unless s.active?

          admin = ctx.can?("admin")
          { "enabled" => true, "can_edit" => admin, "stats" => s.stats_h, "season" => s.season,
            "seasons" => s.instance_variable_get(:@state)["seasons"].last(20).reverse,
            "boards" => s.defs.sorted(:leaderboard).map do |b|
              pg = s.board_page(b, viewer: "Studio", per: 3)
              { "id" => b.id, "name" => b.name, "category" => b["category"], "period" => b["period"], "subject" => b["subject"],
                "total" => pg["total"], "top" => pg["rows"].map { |r| r.slice("rank", "name", "value") } }
            end,
            "hall" => s.hall.first(50),
            "firsts" => s.instance_variable_get(:@state)["firsts"],
            "pending" => admin ? s.pending.map { |x| x.merge("achievement_name" => s.defs.achievement(x["achievement"])&.name) } : [],
            "earned" => s.defs.sorted(:achievement).to_h { |a| [a.id, 0] }.merge(achievements_counts(s)) }
        end

        # How many hold each achievement (from the documents in memory).
        def achievements_counts(s)
          out = Hash.new(0)
          s.subjects.each { |d| (d["ach"] || {}).each { |aid, e| out[aid] += 1 if e["n"].to_i.positive? } }
          out
        end

        def achievements_board(ctx, p)
          ctx.require!("build")
          s = achievements_sys
          raise ValidationError, "Achievements are not enabled." unless s.active?

          b = s.defs.leaderboard(str(p, "id")) or raise NotFound, "no leaderboard #{p['id']}"
          s.board_page(b, page: int(p, "page", 1), viewer: "Studio", per: int(p, "per", 25).clamp(1, 100))
        end

        def achievements_subject(ctx, p)
          ctx.require!("admin")
          s = achievements_sys
          raise ValidationError, "Achievements are not enabled." unless s.active?

          doc = achievements_doc(s, str(p, "name"))
          s.subject_view(doc).merge("audit" => s.audit_log(50, subject: doc["id"]))
        end

        def achievements_doc(s, name)
          c = world.character(name.to_s)
          doc = c ? s.doc_for(c) : (s.subject(name) || s.subject_named(name))
          doc or raise NotFound, "nothing is on record for #{name}"
        end

        def achievements_validate(ctx, _p)
          ctx.require!("build")
          { "problems" => achievements_sys.validate }
        end

        def achievements_audit(ctx, p)
          ctx.require!("admin")
          { "log" => achievements_sys.audit_log(int(p, "limit", 200), subject: p["subject"].to_s.empty? ? nil : p["subject"]) }
        end

        def achievements_admin(ctx, p)
          ctx.require!("admin")
          s = achievements_sys
          raise ValidationError, "Achievements are not enabled." unless s.active?

          by = "Studio:#{ctx.account&.name}"
          action = str(p, "action")
          note = p["note"].to_s
          who = lambda do
            doc = achievements_doc(s, str(p, "name"))
            world.character(doc["name"].to_s) || doc
          end
          adef = -> { s.defs.achievement(str(p, "achievement")) || raise(NotFound, "no achievement #{p['achievement']}") }
          tdef = -> { s.defs.title(str(p, "title")) || raise(NotFound, "no title #{p['title']}") }
          case action
          when "tick" then s.tick!
          when "grant" then s.grant_achievement!(by, who.call, adef.call, note: note)
          when "revoke" then s.revoke_achievement!(by, who.call, adef.call, note: note)
          when "approve" then s.approve!(by, str(p, "id"), note: note)
          when "deny" then s.deny!(by, str(p, "id"), note: note)
          when "title_grant" then s.grant_title!(who.call, tdef.call.id, by: by, note: note)
          when "title_revoke" then s.revoke_title!(by, who.call, tdef.call.id, force: p["force"] == true || p["force"].to_s == "true", note: note)
          when "record"
            n = Float(p["value"].to_s, exception: false) or raise ValidationError, "value must be a number"
            s.admin_record!(by, who.call, str(p, "record"), n == n.round ? n.round : n, add: p["add"] == true || p["add"].to_s == "true")
          when "season_start"
            id = p["season"].to_s
            s.defs.season(id) ? s.start_season!(by, id) : s.start_season!(by, nil, name: str(p, "season"))
          when "season_end" then s.end_season!(by)
          when "hall_add" then s.hall_add!(by, who.call, str(p, "text"), note: note)
          when "hall_remove" then s.hall_remove!(by, str(p, "id"))
          when "legacy" then s.legacy!(by, who.call, note: note)
          when "rebuild" then s.rebuild_boards!(by)
          when "retry" then s.retry_owed!(by, who.call, op: p["op"].to_s.empty? ? nil : p["op"].to_s)
          else raise ValidationError, "action: tick, grant, revoke, approve, deny, title_grant, title_revoke, record, season_start, season_end, hall_add, hall_remove, legacy, retry or rebuild"
          end
          Log.audit("STUDIO achievements #{action} by #{ctx.account&.name}")
          { "ok" => true }
        end
      end
    end
  end
end
