# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      WB = Commands::Builtin::WorldBuilding unless const_defined?(:WB, false)
      # Drafts, publication previews, publishing (in the background for
      # large areas), undo/redo, revisions and rollback, for areas and for
      # the geography ("geography" as the area key).
      module Drafts
        ROUTES = [
          ["GET", "/api/drafts", :drafts], ["GET", "/api/draft", :draft_status], ["POST", "/api/draft/start", :draft_start, true],
          ["POST", "/api/draft/discard", :draft_discard, true], ["GET", "/api/draft/diff", :draft_diff],
          ["GET", "/api/draft/validate", :draft_validate], ["GET", "/api/draft/preview", :draft_preview],
          ["POST", "/api/draft/publish", :draft_publish, true], ["POST", "/api/draft/undo", :draft_undo, true],
          ["POST", "/api/draft/redo", :draft_redo, true], ["GET", "/api/revisions", :revisions],
          ["GET", "/api/revision/diff", :revision_diff], ["POST", "/api/revision/rollback", :revision_rollback, true],
          ["GET", "/api/draft/entity", :draft_entity]
        ].freeze

        DIFF_LINES = 500

        def geo?(key) = key == YamiMUD::World::GEO_KEY

        def drafts(ctx, _p)
          rows = ws.drafts.values.select { |d| area_visible?(ctx, d.area) || d.editors.include?(ctx.account.name.downcase) }.map do |d|
            { "key" => d.key, "origin" => d.origin, "rooms" => d.area.rooms.size, "editors" => d.editors, "created_by" => d.created_by,
              "updated_at" => d.updated_at, "publishing" => d.publishing ? true : false,
              "stale" => Building::Workspace.stale?(d, world.areas[d.key]), "history" => History.for(d).summary(ctx.account.name) }
          end
          if (g = ws.geo_draft)
            rows << { "key" => YamiMUD::World::GEO_KEY, "origin" => "geography", "zones" => g.geo.zones.size, "editors" => g.editors,
                      "created_by" => g.created_by, "updated_at" => g.updated_at, "history" => History.for(g).summary(ctx.account.name),
                      "stale" => g.base_version && world.geography.def_version != g.base_version }
          end
          { "drafts" => rows, "preparing" => world.areas.keys.select { |k| ws.preparing?(k) } }
        end

        def draft_status(ctx, p)
          key = key!(p)
          if geo?(key)
            g = ws.geo_draft
            return { "key" => key, "exists" => !g.nil?, "history" => g && History.for(g).summary(ctx.account.name), "revisions" => ws.revisions(key).size }
          end
          area = ws.draft(key)&.area || world.areas[key] or raise NotFound, "no area #{key}"
          raise PermissionDenied, "area #{key}" unless area_visible?(ctx, area) || draft_owner?(ctx, area)

          d = ws.draft(key)
          { "key" => key, "exists" => !d.nil?, "preparing" => ws.preparing?(key), "publishing" => d&.publishing ? true : false,
            "rooms" => area.rooms.size, "editors" => d&.editors, "history" => d && History.for(d).summary(ctx.account.name),
            "stale" => d ? Building::Workspace.stale?(d, world.areas[key]) : false,
            "revisions" => ws.revisions(key).size, "last_revision" => ws.revisions(key).last }
        end

        def draft_start(ctx, p)
          key = key!(p)
          if geo?(key)
            geo_scope(ctx)
            return draft_status(ctx, p)
          end
          draft_scope(ctx, key)
          draft_status(ctx, p)
        end

        def draft_discard(ctx, p)
          key = key!(p)
          if geo?(key)
            g = ws.geo_draft or raise NotFound, "no geography draft"
            WB.check_geo_publish!(ctx, world.geography, g.geo) unless g.created_by == ctx.account.name.downcase
            ws.discard_geo
          else
            d = ws.draft(key) or raise NotFound, "no draft of #{key}"
            with_command_errors { WB.check_build!(ctx, d.area) }
            ws.discard(key)
          end
          { "discarded" => key }
        end

        def with_command_errors
          yield
        rescue CommandError => e
          raise PermissionDenied, e.message
        end

        # A diff from cached per-room JSON: only rooms whose JSON differs
        # are parsed, so a one-room change in a 5,000-room area is cheap.
        # A geography diff without the records this role may not read (a
        # private notes board, a staff help file): not even their ids.
        def readable_record_lines(ctx, lines, *geos)
          lines.reject do |l|
            m = l.match(/\A[+\-~] global (\S+) (\S+)\z/) or next false
            geos.any? { |g| (rec = g&.records&.dig(m[1], m[2])) && !record_readable?(ctx, m[1], m[2], rec) }
          end
        end

        def draft_diff(ctx, p)
          key = key!(p)
          if geo?(key)
            g = ws.geo_draft or raise NotFound, "no geography draft"
            lines = readable_geo_lines(ctx, Building::GeographyDrafts.diff(world.geography, g.geo), world.geography, g.geo)
            return { "lines" => lines.first(DIFF_LINES), "total" => lines.size }
          end
          d = ws.draft(key) or raise NotFound, "no draft of #{key}"
          raise PermissionDenied, "area #{key}" unless area_visible?(ctx, d.area) || draft_owner?(ctx, d.area)

          live = world.areas[key]
          diff = lambda do
            summary = area_diff(live, d.area)
            summary.merge("lines" => summary["lines"].first(DIFF_LINES), "total" => summary["lines"].size)
          end
          return diff.call unless large?(d.area)

          in_background([:diff, key, live&.def_version, d.area.def_version, d.area.object_id], "comparing #{d.area.rooms.size} rooms", &diff)
        end

        # One entity of a draft beside its live version, for review:
        # {area, kind, id} -> {live, draft, changed}. Read only.
        #
        # Area drafts: kind room, prototype, "area" (the area's own settings)
        # or a record type. The geography draft ("geography"): kind zone,
        # terrain, or a record type with where=global (default) or
        # zone:<key>. Every side is read under the rules of its own screen:
        # the area or zone must be one the role may see, and a record must be
        # readable (Presentation::Help) both live and in the draft, or it
        # answers as if it weren't there. Records a role may not read are
        # left out of area and zone settings too, not even their ids.
        def draft_entity(ctx, p)
          key = key!(p)
          kind = str(p, "kind").downcase
          id = str(p, "id").downcase
          a, b, hidden = geo?(key) ? geo_entity(ctx, kind, id, p) : area_entity(ctx, key, kind, id)
          raise NotFound, "no #{kind} #{id} in #{key}" if a.nil? && b.nil?

          ah = a.is_a?(Hash) ? JSON.parse(JSON.generate(a)) : nil
          bh = b.is_a?(Hash) ? JSON.parse(JSON.generate(b)) : nil
          changed = ((ah || {}).keys | (bh || {}).keys).reject { |k| ah&.[](k) == bh&.[](k) }
          out = { "area" => key, "kind" => kind, "id" => id, "live" => ah, "draft" => bh, "changed" => changed }
          out["where"] = entity_where(p) if geo?(key) && !%w[zone terrain].include?(kind)
          out["hidden"] = hidden if hidden && !hidden.empty?
          out
        end

        def area_entity(ctx, key, kind, id)
          d = ws.draft(key) or raise NotFound, "no draft of #{key}"
          raise PermissionDenied, "area #{key}" unless area_visible?(ctx, d.area) || draft_owner?(ctx, d.area)

          live = world.areas[key]
          record = !%w[room prototype proto area meta].include?(kind)
          if record
            raise BadRequest, "unknown kind #{kind}" unless Records.type?(kind)

            rid = canonical_record_id(key, kind, id, [live, d.area])
          end
          sides = [live, d.area].map do |area|
            next nil unless area

            case kind
            when "room" then area.rooms[id]&.to_h
            when "prototype", "proto" then area.prototypes[id]&.to_h
            when "area", "meta" then area.meta_h.except("rooms", "prototypes", "version")
            else area.records.dig(kind, rid)
            end
          end
          return readable_records_in(ctx, sides) if %w[area meta].include?(kind)
          return sides unless record

          # (authorised by the id the record is stored and registered under:
          # the readability rule looks up help topics and commands by it)
          record_sides(ctx, kind, rid, sides)
        end

        # The id a record of this area is stored under, from what was
        # asked: the id itself, or "<area>:<id>" for this area. Anything else
        # is refused: a malformed id, another area's prefix, or (from data
        # that predates the id rule) a stored id that the prefixed form
        # would also name. Before, "<anything>:<id>" found the record but was
        # authorised as written, so help topics inherited no restriction.
        def canonical_record_id(key, kind, id, areas)
          return id if Attributes::ID.match?(id)

          prefix, rest, extra = id.split(":", 3)
          ok = extra.nil? && prefix == key && rest && Attributes::ID.match?(rest)
          raise BadRequest, "record ids are identifiers, or #{key}:<id>" unless ok
          raise BadRequest, "ambiguous record id #{id}" if areas.compact.any? { |a| a.records.dig(kind, id) }

          rest
        end

        def geo_entity(ctx, kind, id, p)
          g = ws.geo_draft or raise NotFound, "no geography draft"
          geos = [world.geography, g.geo]
          case kind
          when "zone"
            zones, hidden = visible_zone_sides(ctx, id, geos)
            readable_records_in(ctx, zones.map { |z| z&.to_h }) + [hidden]
          when "terrain"
            raise PermissionDenied, "terrains need build" unless ctx.can?("admin") || ctx.can?("build")

            geos.map { |geo| geo.terrains[id] }
          else
            raise BadRequest, "unknown kind #{kind}" unless Records.type?(kind)
            raise BadRequest, "record ids are identifiers" unless Attributes::ID.match?(id)

            where = entity_where(p)
            sides = if where == "global"
                      raise PermissionDenied, "global records need build" unless ctx.can?("admin") || ctx.can?("build")

                      geos.map { |geo| geo.records.dig(kind, id) }
                    else
                      zones, hidden = visible_zone_sides(ctx, where.split(":", 2).last, geos)
                      zones.map { |z| z&.records&.dig(kind, id) }
                    end
            record_sides(ctx, kind, id, sides) + [hidden]
          end
        end

        # A zone live and in the draft, each side under the explorer's rule
        # for that geography (an admin, or a zone this role builds in or
        # owns). A side this role may not see is withheld and named in
        # `hidden`: a draft that moves a zone under one the builder works
        # in does not open the live zone, nor the reverse. A zone seen on
        # neither side answers as if it weren't there (404, as a missing
        # one: the explorer doesn't list it either).
        def visible_zone_sides(ctx, key, geos)
          zones = geos.map { |geo| geo[key] }
          seen = geos.zip(zones).map { |geo, z| z && (ctx.can?("admin") || zone_visible?(ctx, z, geo)) ? z : nil }
          raise NotFound, "no zone #{key}" if seen.none?

          hidden = %w[live draft].zip(zones, seen).filter_map { |side, z, v| side if z && !v }
          [seen, hidden]
        end

        # Geography diff lines this role may see: no records it may not read
        # (readable_record_lines) and no zones it may not see, not even
        # their keys or names, as in the explorer.
        def readable_geo_lines(ctx, lines, *geos)
          geos = geos.compact
          lines = readable_record_lines(ctx, lines, *geos)
          return lines if ctx.can?("admin")

          levels = geos.flat_map(&:levels).uniq
          lines.select do |l|
            m = l.match(/\A[+\-~] (\S+) ([^\s:]+)/) or next true
            next true unless m[1] == "zone" || levels.include?(m[1])

            geos.any? { |geo| (z = geo[m[2]]) && zone_visible?(ctx, z, geo) }
          end
        end

        def entity_where(p)
          w = p["where"].to_s.downcase
          return "global" if w.empty? || w == "global"
          raise BadRequest, "where is global or zone:<key>" unless w.match?(/\Azone:[a-z][a-z0-9_]*\z/)

          w
        end

        # A record compared live and in the draft: unreadable on either side
        # is unreadable (a draft may not reveal what the live record hides,
        # nor the live record what the draft now restricts).
        def record_sides(ctx, kind, id, sides)
          return sides if %w[room prototype proto area meta].include?(kind)

          sides = sides.map { |r| r.is_a?(Hash) ? r : nil }
          raise NotFound, "no #{kind} #{id}" if sides.any? { |r| r && !record_readable?(ctx, kind, id, r) }

          sides
        end

        # Settings (area metadata, a zone), live and draft, with the records
        # this role may not read taken out of both: a record unreadable on
        # either side is left out of each, ids and all.
        def readable_records_in(ctx, sides)
          hidden = Hash.new { |h, k| h[k] = Set.new }
          sides.each do |h|
            (h.is_a?(Hash) && h["records"].is_a?(Hash) ? h["records"] : {}).each do |type, list|
              next unless list.is_a?(Hash)

              list.each { |rid, rec| hidden[type] << rid unless record_readable?(ctx, type, rid, rec) }
            end
          end
          sides.map do |h|
            next h unless h.is_a?(Hash) && h["records"].is_a?(Hash)

            kept = h["records"].each_with_object({}) do |(type, list), out|
              next out[type] = list unless list.is_a?(Hash)

              ok = list.reject { |rid, _| hidden[type].include?(rid) }
              out[type] = ok unless ok.empty? && !list.empty?
            end
            h.merge("records" => kept)
          end
        end

        def large?(area) = area.rooms.size >= (@engine.config["world.background_rooms"] || 1000).to_i

        # Slow read-only work for large areas runs as a background job; the
        # client asks again until the result is ready (202 meanwhile).
        # Results are kept under `cache_key`, which names what they depend on.
        def in_background(cache_key, message, &work)
          @background ||= {}
          entry = @background[cache_key]
          if entry&.key?(:error)
            @background.delete(cache_key)
            raise entry[:error]
          end
          return entry[:result] if entry&.key?(:result)

          unless entry
            @background.shift while @background.size >= 32
            @background[cache_key] = {}
            @engine.jobs.start("studio #{cache_key.first} #{cache_key[1]}", work: work,
                                                                            done: ->(r, err) { @background[cache_key] = err ? { error: err } : { result: r } })
          end
          raise Accepted, { "pending" => true, "message" => "#{message} in the background" }
        end

        def area_diff(live, draft)
          lines = []
          counts = Hash.new(0)
          compared = 0
          lrooms = live ? live.rooms : {}
          draft.rooms.each do |id, r|
            if !lrooms.key?(id)
              lines << "+ room #{id} (#{r.name})"
              counts["rooms_added"] += 1
            else
              Jobs.checkpoint if ((compared += 1) & 255).zero?
              a = live.cached_room_json(id) || JSON.generate(lrooms[id].to_h)
              b = draft.cached_room_json(id) || JSON.generate(r.to_h)
              next if a == b

              ah = JSON.parse(a)
              bh = JSON.parse(b)
              changed = Attributes.changed_fields(ah, bh)
              lines << "~ room #{id}: #{changed.join(', ')}"
              counts["rooms_changed"] += 1
            end
          end
          (lrooms.keys - draft.rooms.keys).each do |id|
            lines << "- room #{id}"
            counts["rooms_removed"] += 1
          end
          lp = live ? live.prototypes : {}
          draft.prototypes.each do |id, pr|
            if !lp.key?(id)
              lines << "+ prototype #{id}"
              counts["protos_added"] += 1
            elsif lp[id].to_h != pr.to_h
              lines << "~ prototype #{id}"
              counts["protos_changed"] += 1
            end
          end
          (lp.keys - draft.prototypes.keys).each do |id|
            lines << "- prototype #{id}"
            counts["protos_removed"] += 1
          end
          lm = live ? live.meta_h.except("rooms", "prototypes", "version") : {}
          dm = draft.meta_h.except("rooms", "prototypes", "version")
          Attributes.changed_fields(lm, dm).each { |k| lines << "~ area #{k}" }
          { "lines" => lines, "counts" => counts }
        end

        # Validation of the draft. Large drafts are validated in the
        # background (202 until the result for the current version is ready).
        def draft_validate(ctx, p)
          key = key!(p)
          if geo?(key)
            ws.geo_draft or raise NotFound, "no geography draft"
            return report_json(ws.validate_geo)
          end
          d = ws.draft(key) or raise NotFound, "no draft of #{key}"
          raise PermissionDenied, "area #{key}" unless area_visible?(ctx, d.area) || draft_owner?(ctx, d.area)
          return report_json(Building::Validator.new(@engine).validate(d.area)) if d.area.rooms.size < (@engine.config["world.background_rooms"] || 1000).to_i

          @validations ||= {}
          cached = @validations[key]
          return report_json(cached[:report]) if cached && cached[:version] == d.area.def_version && cached[:report]

          unless cached && cached[:version] == d.area.def_version
            version = d.area.def_version
            @validations[key] = { version: version }
            @engine.jobs.start("validate #{key}", work: -> { Building::Validator.new(@engine).validate(d.area) }, done: lambda { |r, err|
              @validations[key] = { version: version, report: r || Building::Validator::Report.new(["validation failed: #{err&.message}"], []) }
            })
          end
          [202, { "pending" => true, "message" => "validating #{d.area.rooms.size} rooms in the background" }]
        end

        def report_json(r) = { "ok" => r.errors.empty?, "errors" => r.errors.first(500), "warnings" => r.warnings.first(500), "infos" => r.infos.first(500) }

        # What publishing would do: the diff, validation, whether the live
        # area changed meanwhile, and who would be moved out of removed rooms.
        def draft_preview(ctx, p)
          key = key!(p)
          return { "diff" => draft_diff(ctx, p), "validation" => report_json(ws.validate_geo) } if geo?(key)

          d = ws.draft(key) or raise NotFound, "no draft of #{key}"
          v = draft_validate(ctx, p) # (checks who may see it, before anything about it is worked out)
          live = world.areas[key]
          removed = live ? live.rooms.keys - d.area.rooms.keys : []
          occupants = removed.flat_map { |id| live.rooms[id].contents.map { |e| { "id" => e.id, "name" => e.name, "room" => id } } }
          diff = begin
            draft_diff(ctx, p)
          rescue Accepted => e
            e.payload
          end
          { "diff" => diff, "validation" => v.is_a?(Array) ? v[1] : v, "stale" => Building::Workspace.stale?(d, live),
            "evacuated" => occupants.first(200), "background" => d.area.rooms.size >= (@engine.config["world.background_rooms"] || 1000).to_i,
            "can_publish" => publish_allowed?(ctx, d.area) }
        end

        def publish_allowed?(ctx, area)
          WB.check_publish!(ctx, area)
          true
        rescue CommandError, PermissionDenied
          false
        end

        def draft_publish(ctx, p)
          key = key!(p)
          message = p["message"].to_s[0, 200]
          message = nil if message.empty?
          force = p["force"] == true
          if geo?(key)
            g = ws.geo_draft or raise NotFound, "no geography draft"
            with_command_errors { WB.check_geo_publish!(ctx, world.geography, g.geo) }
            n = ws.publish_geo(by: ctx.account.name.downcase, message: message, force: force)
            return { "published" => key, "revision" => n }
          end
          d = ws.draft(key) or raise NotFound, "no draft of #{key}"
          with_command_errors { WB.check_publish!(ctx, d.area) }
          opts = { by: ctx.account.name.downcase, message: message, force: force,
                   fallback: world.room(@engine.config["game.start_room"]) }
          if d.area.rooms.size >= (@engine.config["world.background_rooms"] || 1000).to_i
            ws.publish_async(key, jobs: @engine.jobs, **opts) do |n, err|
              err ? Log.warn("studio publish #{key}: #{err.message}") : Log.audit("PUBLISH #{key} revision #{n} by #{ctx.account.name} (studio)")
              (@published ||= {})[key] = err ? { "error" => err.message } : { "revision" => n }
            end
            return [202, { "publishing" => key, "message" => "publishing #{d.area.rooms.size} rooms in the background; poll /api/draft" }]
          end
          n = ws.publish(key, **opts)
          Log.audit("PUBLISH #{key} revision #{n} by #{ctx.account.name} (studio)")
          { "published" => key, "revision" => n }
        end

        # -- undo / redo -------------------------------------------------------------------------

        def draft_undo(ctx, p) = history_step(ctx, p, :undo)
        def draft_redo(ctx, p) = history_step(ctx, p, :redo)

        def history_step(ctx, p, dir)
          key = key!(p)
          holder = geo?(key) ? ws.geo_draft : ws.draft(key)
          raise NotFound, "no draft of #{key}" unless holder

          if geo?(key)
            geo_scope(ctx)
          else
            with_command_errors { WB.check_build!(ctx, holder.area) }
          end
          entry = History.for(holder).step(dir, by: ctx.account.name.downcase, force: p["force"] == true,
                                                current: ->(part) { snapshot(key, part) },
                                                apply: ->(part, snap) { restore(key, part, snap) })
          geo?(key) ? ws.save_geo(by: ctx.account.name.downcase) : ws.save(holder, by: ctx.account.name.downcase)
          { dir.to_s => entry.label, "history" => History.for(holder).summary(ctx.account.name) }
        end

        def restore(key, part, snap)
          if part[0] == :geo
            g = ws.geo_draft
            fresh = Geography.detached(JSON.parse(snap), levels: world.geography.levels)
            g.geo.replace_with(fresh)
            return
          end
          area = ws.draft(key).area
          case part[0]
          when :room
            id = part[1]
            if snap.nil?
              area.rooms.delete(id)
              area.room_changed(Struct.new(:id).new(id))
            else
              room = Room.from_h(JSON.parse(snap), area: area)
              area.rooms[id] = room
              area.room_changed(room)
            end
          when :proto
            snap.nil? ? area.prototypes.delete(part[1]) : area.prototypes[part[1]] = Prototype.from_h(JSON.parse(snap))
            area.meta_changed!
          when :meta
            h = JSON.parse(snap)
            area.load_extras(h)
            area.name = h["name"]
            area.reset_interval = h["reset_interval"]
            area.props = Attributes.bare(h["props"])
            area.builders.replace(Array(h["builders"]))
            area.flags.replace(Set.new(Array(h["flags"])))
            area.resets.replace(Array(h["resets"]))
            area.meta_changed!
          end
        end

        # -- revisions ---------------------------------------------------------------------------

        def revisions(ctx, p)
          key = key!(p)
          area_visible!(ctx, key) unless geo?(key)
          { "key" => key, "revisions" => ws.revisions(key).reverse.first(200), "rolling_back" => ws.rolling_back?(key),
            "rollback_error" => @rollback_errors&.[](key) }.compact
        end

        def area_visible!(ctx, key)
          area = world.areas[key] || ws.draft(key)&.area or raise NotFound, "no area #{key}"
          raise PermissionDenied, "area #{key}" unless area_visible?(ctx, area)

          area
        end

        def revision_diff(ctx, p)
          key = key!(p)
          a = Integer(str(p, "a"))
          b = p["b"] && Integer(p["b"].to_s)
          if geo?(key)
            old = ws.geo_revision_geography(a) or raise NotFound, "no revision #{a}"
            new = b ? (ws.geo_revision_geography(b) || raise(NotFound, "no revision #{b}")) : world.geography
            return { "lines" => readable_geo_lines(ctx, Building::GeographyDrafts.diff(old, new), old, new).first(DIFF_LINES) }
          end
          area_visible!(ctx, key)
          live = world.areas[key]
          raise NotFound, "no revision #{a}" unless ws.revisions(key).any? { |r| r["n"] == a }
          raise NotFound, "no revision #{b}" if b && ws.revisions(key).none? { |r| r["n"] == b }

          work = lambda do
            old = ws.revision_doc(key, a) or raise NotFound, "no revision #{a}"
            new = b ? (ws.revision_doc(key, b) || raise(NotFound, "no revision #{b}")) : live&.to_h
            lines = Building::Workspace.diff(old, new)
            { "lines" => lines.first(DIFF_LINES), "total" => lines.size }
          end
          return work.call unless live && large?(live)

          in_background([:revdiff, key, a, b, live.def_version], "comparing revision #{a} (#{live.rooms.size} rooms)", &work)
        end

        def revision_rollback(ctx, p)
          key = key!(p)
          n = Integer(str(p, "n"))
          force = p["force"] == true
          if geo?(key)
            g = ws.geo_revision_geography(n) or raise NotFound, "no revision #{n}"
            with_command_errors { WB.check_geo_publish!(ctx, world.geography, g) }
            return { "revision" => ws.rollback_geo(n, by: ctx.account.name.downcase, force: force) }
          end
          area = world.areas[key] or raise NotFound, "no area #{key}"
          with_command_errors { WB.check_publish!(ctx, area) }
          raise NotFound, "no revision #{n}" if ws.revisions(key).none? { |r| r["n"] == n }

          by = ctx.account.name.downcase
          fallback = world.room(@engine.config["game.start_room"])
          if large?(area)
            ws.rollback_async(key, n, by: by, jobs: @engine.jobs, force: force, fallback: fallback) do |r, err|
              if err
                Log.warn("studio rollback #{key} to #{n}: #{err.message}")
                @rollback_errors ||= {}
                @rollback_errors[key] = err.message[0, 2000]
              else
                Log.audit("ROLLBACK #{key} to #{n} (revision #{r}) by #{by} (studio)")
              end
            end
            (@rollback_errors ||= {}).delete(key)
            return [202, { "pending" => true, "message" => "rolling #{key} back to revision #{n} in the background" }]
          end
          r = ws.rollback(key, n, by: by, force: force, fallback: fallback)
          Log.audit("ROLLBACK #{key} to #{n} (revision #{r}) by #{by} (studio)")
          { "revision" => r }
        end
      end
    end
  end
end
