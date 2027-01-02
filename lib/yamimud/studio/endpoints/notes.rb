# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Notes and Boards tab (public/studio/studio.js, viewNotes).
      #
      # Definitions (builders): boards, categories, note types, journal
      # folders, writing materials and the policy as global records edited
      # through the geography draft (drafts, revisions, publishing and
      # rollback as for every record); the live and draft definitions side
      # by side, with their problems; where each physical board stands in
      # the world.
      #
      # Preview (builders): how a board's listing or a note looks in the
      # game, at a width, theme and screen-reader setting, for a live board
      # or a draft record; nothing is written.
      #
      # Boards and moderation (admins): every board with its counts, its
      # notes page by page (deleted and archived ones too, anonymous
      # authors shown), reports and the moderation log; staff actions (pin,
      # lock, archive, delete, restore, purge, resolve a report), audited.
      # A private board's notes are shown only with "private": true, which
      # is audited too. Letters and journals are not here at all.
      module Notes
        ROUTES = [
          ["GET", "/api/notes/defs", :notes_defs],
          ["POST", "/api/notes/preview", :notes_preview],
          ["GET", "/api/notes/boards", :notes_boards],
          ["GET", "/api/notes/board", :notes_board],
          ["GET", "/api/notes/moderation", :notes_moderation],
          ["POST", "/api/notes/action", :notes_action, true],
          ["POST", "/api/notes/resolve", :notes_resolve, true]
        ].freeze

        def notes_sys = @engine.notes

        # Whether this Studio user may see private boards (their names,
        # members and settings): the notes staff role.
        def notes_private_ok?(ctx) = ctx.can?(YamiMUD::Notes.staff_role(@engine))

        # A registry's listing without the private boards (and without
        # anything naming them) for those who may not see them.
        def notes_redact(ctx, h)
          return h if notes_private_ok?(ctx)

          hidden = Array(h["note_board"]).select { |b| YamiMUD::Notes.private_board_record?(b) }.map { |b| b["id"].to_s }
          return h if hidden.empty?

          names = Regexp.union(hidden.map { |id| /\b#{Regexp.escape(id)}\b/ })
          drop = ->(list) { Array(list).reject { |x| x.to_s.match?(names) } }
          h.merge("note_board" => h["note_board"].reject { |b| hidden.include?(b["id"].to_s) },
                  "problems" => drop.(h["problems"]), "new_problems" => h.key?("new_problems") ? drop.(h["new_problems"]) : nil,
                  "overridden" => h["overridden"].is_a?(Hash) ? h["overridden"].reject { |k, _| k.to_s.match?(names) } : h["overridden"]).compact
        end

        def notes_defs(ctx, _p)
          ctx.require!("build")
          s = notes_sys
          out = { "enabled" => s.active?, "can_edit" => ctx.can?("admin"), "live" => notes_redact(ctx, s.defs.to_h),
                  "record_types" => YamiMUD::Notes::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "kinds" => YamiMUD::Notes::KINDS.to_h { |k, v| [v[:record], { "kind" => k.to_s, "dsl" => v[:dsl]&.to_s }] },
                  "scopes" => YamiMUD::Notes::SCOPES, "permissions" => YamiMUD::Notes::PERMISSIONS,
                  "access_keys" => YamiMUD::Notes::ACCESS_KEYS,
                  "placements" => placements(s).slice(*notes_known_boards(ctx).map(&:id)) }
          if (draft = ws.geo_draft)
            reg = YamiMUD::Notes::Registry.build(s.flat_ops, draft.geo.records, hooks: s.merged_hooks)
            out["draft"] = notes_redact(ctx, reg.to_h.merge("new_problems" => s.check_records(draft.geo.records)))
          end
          out
        end

        # Where the physical boards are: rooms holding an object of a
        # board's prototypes.
        def placements(s)
          out = {}
          protos = s.defs.all(:board).values.select { |b| b["scope"] == "object" }.flat_map { |b| Array(b["objects"]).map { |o| [o, b.id] } }.to_h
          return out if protos.empty?

          @engine.world.rooms.each do |r|
            r.contents.each do |e|
              next unless e.respond_to?(:proto_id) && (bid = protos[e.proto_id])

              (out[bid] ||= []) << { "room" => r.id, "room_name" => r.name, "object" => e.name }
            end
          end
          out
        end

        # {view: board|note|boards, board: id | record: {...}, id, note: {subject, body, author, anonymous, type, fields},
        #  width, theme, screenreader}
        def notes_preview(ctx, p)
          ctx.require!("build")
          s = notes_sys
          raise ValidationError, "Notes are not enabled." unless s.enabled?

          f = preview_format(p)
          board = if p["record"].is_a?(Hash)
                    rec = YamiMUD::Notes.check_record("note_board", p["record"].transform_keys(&:to_s))
                    data = rec.except("enabled", "notes").to_h { |k, v| [k, YamiMUD::Notes.field(k, YamiMUD::Notes::KINDS[:board][:fields][k] || { type: :json }, v)] }
                    ::YamiMUD::Gear::Def.new(:board, (p["id"] || "preview").to_s, YamiMUD::Notes::BOARD_DEFAULTS.merge(data), "preview")
                  else
                    b = s.defs.board(str(p, "board"))
                    # a private board is "not there" for whoever may not see it
                    raise NotFound, "no board #{p['board']}" unless b && (notes_private_ok?(ctx) || !YamiMUD::Notes.private_board_record?(b.to_h))

                    b
                  end
          viewer = YamiMUD::Character.new(id: "c-preview-#{ctx.account&.name}", name: "Reader", account_name: "preview")
          sample = sample_note(s, board, p["note"])
          text = s.with_preview_reader(viewer) do
            case str(p, "view", required: false) || "note"
            when "note" then s.view_note(f, viewer, board, sample)
            when "board" then s.view_board(f, viewer, board, notes: [sample])
            else raise BadRequest, "view: note or board"
            end
          end
          mode = YamiMUD::Presentation::HTML.mode_for(f) # (1.0.0: monochrome previews without colour, as players see them)
          palette = YamiMUD::Presentation::HTML.palette_for(f)
          { "text" => text, "plain" => ANSI.strip(text), "html" => YamiMUD::Presentation::HTML.from_tags(text, mode: mode, palette: palette),
            "segments" => YamiMUD::Presentation::HTML.segments(text, mode: mode, palette: palette), "width" => f.width }
        end

        def sample_note(s, board, h)
          h = h.is_a?(Hash) ? h : {}
          subject = h["subject"].to_s.strip.empty? ? "A sample note" : s.clean_subject(h["subject"], board)
          body = h["body"].to_s.strip.empty? ? "What a note on #{board.name} looks like." : s.clean_body(h["body"], board)
          type = h["type"] && s.defs.type(h["type"]) ? h["type"].to_s : nil
          YamiMUD::Notes::Note.new(num: 1, board: board.id, subject: subject, body: body, author: (h["author"] || "Someone").to_s[0, 30],
                                   author_id: "c-sample", anonymous: h["anonymous"] ? true : nil, created: s.now.round, status: "published",
                                   type: type, fields: h["fields"].is_a?(Hash) ? h["fields"].transform_values { |v| v.to_s[0, 200] } : nil)
        end

        def notes_private_board?(b) = YamiMUD::Notes.private_board_record?(b.to_h)

        # Boards this Studio user may know of.
        def notes_known_boards(ctx)
          all = notes_sys.defs.all(:board).values
          notes_private_ok?(ctx) ? all : all.reject { |b| notes_private_board?(b) }
        end

        # A board by id, as if a private one weren't there for those who
        # may not see it.
        def notes_board!(ctx, id)
          b = notes_sys.defs.board(id.to_s)
          raise NotFound, "no board #{id}" unless b && (notes_private_ok?(ctx) || !notes_private_board?(b))

          b
        end

        # Moderation entries and reports about boards this user may know of.
        def notes_known_entries(ctx, list)
          return list if notes_private_ok?(ctx)

          hidden = notes_sys.defs.all(:board).values.select { |b| notes_private_board?(b) }.map(&:id)
          list.reject { |e| hidden.include?(e["board"].to_s) }
        end

        def notes_boards(ctx, _p)
          ctx.require!("admin")
          s = notes_sys
          rows = notes_known_boards(ctx).map do |b|
            d = s.data(b.id)
            { "id" => b.id, "name" => b.name, "category" => b["category"], "scope" => b["scope"], "class" => b["class"],
              "published" => d.count, "archived" => d.count("archived"), "deleted" => d.count("deleted"), "capacity" => s.capacity_of(b),
              "latest" => d.notes.values.map(&:created).compact.max, "private" => b["scope"] == "private",
              "reports" => s.reports.count { |r| r["board"] == b.id } }
          end
          problems = notes_redact(ctx, { "note_board" => s.defs.all(:board).values.map(&:to_h), "problems" => s.defs.problems })["problems"]
          { "enabled" => s.active?, "stats" => s.stats_h, "problems" => problems, "boards" => rows }
        end

        # {id, page, private: true (audited, for a private board)}
        def notes_board(ctx, p)
          ctx.require!("admin")
          s = notes_sys
          b = notes_board!(ctx, str(p, "id"))
          if notes_private_board?(b)
            raise ValidationError, "#{b.name} is private: ask with private: true (it is audited)." unless [true, "true"].include?(p["private"])

            Log.audit("STUDIO notes read private board #{b.id} by #{ctx.account&.name}")
            s.log_moderation("Studio:#{ctx.account&.name}", "read", board: b.id)
          end
          all = s.data(b.id).sorted.reverse
          page = int(p, "page", 1).clamp(1, 100_000)
          size = 50
          { "board" => b.to_h, "total" => all.size, "page" => page, "pages" => [(all.size + size - 1) / size, 1].max,
            "notes" => all[(page - 1) * size, size].to_a.map { |n| n.to_h.merge("replies" => s.data(b.id).replies(n.num).size) } }
        end

        def notes_moderation(ctx, p)
          ctx.require!("admin")
          s = notes_sys
          { "reports" => notes_known_entries(ctx, s.reports(open_only: p["all"] != "1" && p["all"] != true)),
            "log" => notes_known_entries(ctx, s.moderation_log(int(p, "n", 100))) }
        end

        # {board, num, action, why}
        def notes_action(ctx, p)
          ctx.require!("admin")
          s = notes_sys
          raise ValidationError, "Notes are not enabled." unless s.active?

          action = str(p, "action")
          notes_board!(ctx, str(p, "board"))
          n = s.staff_action("Studio:#{ctx.account&.name}", str(p, "board"), int(p, "num"), action, p["why"])
          Log.audit("STUDIO note #{action} #{p['board']} #{n.num} by #{ctx.account&.name}")
          { "ok" => true, "note" => action == "purge" ? nil : n.to_h }
        end

        def notes_resolve(ctx, p)
          ctx.require!("admin")
          s = notes_sys
          r = s.instance_variable_get(:@mod)["reports"].find { |x| x["id"] == int(p, "id") } or raise NotFound, "no report #{p['id']}"
          raise NotFound, "no report #{p['id']}" if notes_known_entries(ctx, [r]).empty?
          raise ValidationError, "Report #{r['id']} is already resolved." unless r["open"]

          r["open"] = false
          r["resolved"] = { "by" => "Studio:#{ctx.account&.name}", "t" => s.now.round(1), "outcome" => p["outcome"].to_s[0, 200] }
          s.dirty_mod!
          s.log_moderation("Studio:#{ctx.account&.name}", "resolve", board: r["board"], num: r["num"], why: p["outcome"])
          Log.audit("STUDIO note report #{r['id']} resolved by #{ctx.account&.name}")
          { "ok" => true, "report" => r }
        end
      end
    end
  end
end
