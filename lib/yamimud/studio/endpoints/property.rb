# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Property tab (public/studio/studio.js, viewProperty), and the
      # property panel of the room inspector.
      #
      # Definitions (builders read; admins edit global records through the
      # geography draft): property types, properties, tiers, furnishing
      # categories, lease templates, services, remodel templates and the
      # policy, live and draft with their problems.
      #
      # Properties (builders): every property's owners, state, listing,
      # lease and value; one in detail (rooms and entrances, permissions,
      # furniture, charges, statement, history); the property of a room;
      # validation.
      #
      # Administration (admins, audited): assign or release owners, list at
      # a price, end a lease, set a role's permissions, add or remove a
      # room, repair, remove a property safely; the audit.
      module Property
        ROUTES = [
          ["GET", "/api/property/defs", :property_defs],
          ["GET", "/api/property/list", :property_list],
          ["GET", "/api/property/show", :property_show],
          ["GET", "/api/property/room", :property_room],
          ["GET", "/api/property/validate", :property_validate],
          ["GET", "/api/property/audit", :property_audit],
          ["POST", "/api/property/admin", :property_admin, true]
        ].freeze

        def property_sys = @engine.properties

        def property_defs(ctx, _p)
          ctx.require!("build")
          s = property_sys
          out = { "enabled" => s.active?, "can_edit" => ctx.can?("admin"), "live" => s.defs.to_h,
                  "record_types" => YamiMUD::Property::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "perms" => YamiMUD::Property::PERMS, "roles" => YamiMUD::Property::ROLES, "default_perms" => YamiMUD::Property::DEFAULT_ROLE_PERMS }
          if (draft = ws.geo_draft)
            reg = YamiMUD::Property::Registry.build(s.flat_ops, draft.geo.records, hooks: s.merged_hooks)
            out["draft"] = reg.to_h.merge("new_problems" => s.check_records(draft.geo.records))
          end
          out
        end

        def property_list(ctx, p)
          ctx.require!("build")
          s = property_sys
          return { "enabled" => false, "properties" => [] } unless s.active?

          list = s.estates
          list = list.select { |e| e.type.id == p["type"].to_s } unless p["type"].to_s.empty?
          list = list.select { |e| e.state == p["state"].to_s } unless p["state"].to_s.empty?
          list = list.sort_by(&:name)
          { "enabled" => true, "stats" => s.stats_h, "total" => list.size,
            "properties" => list.first(int(p, "limit", 1000).clamp(1, 20_000)).map { |e| s.estate_h(e) } }
        end

        def property_show(ctx, p)
          ctx.require!("build")
          s = property_sys
          raise ValidationError, "Property is not enabled." unless s.active?

          e = s.estate(str(p, "id")) or raise NotFound, "no property #{p['id']}"
          s.settle!(e)
          out = s.estate_h(e, detail: true)
          out["audit"] = s.audit_log(100, property: e.id) if ctx.can?("admin")
          out
        end

        def property_room(ctx, p)
          ctx.require!("build")
          s = property_sys
          room = world.room(str(p, "id")) or raise NotFound, "no room #{p['id']}"
          return { "enabled" => false } unless s.active?

          e = s.at(room)
          { "enabled" => true, "room" => room.id, "property" => e && s.estate_h(e), "entrance" => e ? s.borders(e).any? { |r, _, _| r.equal?(room) } : false,
            "can_edit" => ctx.can?("admin") }
        end

        def property_validate(ctx, _p)
          ctx.require!("build")
          s = property_sys
          return { "enabled" => false, "problems" => [] } unless s.active?

          { "enabled" => true, "problems" => s.validate }
        end

        def property_audit(ctx, p)
          ctx.require!("admin")
          { "log" => property_sys.audit_log(int(p, "n", 200).clamp(1, 5000), property: p["id"].to_s.empty? ? nil : p["id"].to_s) }
        end

        # {id, action: assign|release|list|end_lease|perms|add_room|remove_room|repair|delete|sweep, owners, price, role, perms, room, why}
        def property_admin(ctx, p)
          ctx.require!("admin")
          s = property_sys
          raise ValidationError, "Property is not enabled." unless s.active?

          by = "Studio:#{ctx.account&.name}"
          action = str(p, "action")
          if action == "sweep"
            s.sweep!
            return { "ok" => true }
          end
          e = s.estate(str(p, "id")) or raise NotFound, "no property #{p['id']}"
          why = p["why"].to_s[0, 200]
          why = "studio" if why.empty?
          case action
          when "assign"
            owners = p["owners"].is_a?(Hash) ? p["owners"] : { p["owner"].to_s => 100.0 }
            s.grant!(by, e, owners, why: why)
          when "release" then s.release!(by, e, why: why)
          when "list"
            n = Integer(p["price"].to_s, exception: false) or raise ValidationError, "price must be a whole number"
            raise ValidationError, "price must be above nothing" unless n.positive?

            e.st["listing"] = { "price" => n, "currency" => s.currency(e, p["currency"]), "by" => by, "since" => s.now.round }
            s.history!(e, "listed", by: by, price: n)
            s.dirty!(e)
          when "unlist"
            e.st.delete("listing")
            s.history!(e, "unlisted", by: by)
            s.dirty!(e)
          when "end_lease"
            raise ValidationError, "#{e.name} isn't leased" unless e.leased?

            s.end_lease!(e, "ended", by: by)
          when "perms"
            role = str(p, "role")
            raise ValidationError, "role: #{YamiMUD::Property::ROLES.join(', ')}" unless YamiMUD::Property::ROLES.include?(role)

            perms = p["perms"].nil? || p["perms"] == "default" ? nil : Array(p["perms"]).map(&:to_s)
            bad = Array(perms) - YamiMUD::Property::PERMS
            raise ValidationError, "permissions: #{YamiMUD::Property::PERMS.join(', ')}" unless bad.empty?

            perms ? (e.st["perms"] ||= {})[role] = perms.uniq : (e.st["perms"] || {}).delete(role)
            s.history!(e, "permissions", by: by, role: role, perms: perms&.join(",") || "default")
            s.dirty!(e)
          when "add_room", "remove_room"
            room = world.room(str(p, "room")) or raise NotFound, "no room #{p['room']}"
            studio_property_room(s, e, room, action == "add_room", by)
          when "repair" then return { "ok" => true, "done" => s.repair!(by, e), "property" => s.estate_h(e, detail: true) }
          when "delete"
            s.delete!(by, e, why: why)
            return { "ok" => true }
          else raise ValidationError, "action: assign, release, list, unlist, end_lease, perms, add_room, remove_room, repair, delete or sweep"
          end
          Log.audit("STUDIO property #{action} #{e.id} by #{ctx.account&.name}")
          { "ok" => true, "property" => s.estate_h(s.estate(e.id) || e, detail: true) }
        end

        # (staff: a room of the property's area, in no other property, joined
        # to it; a room taken out must leave the rest reachable and holds
        # nothing of anyone's)
        def studio_property_room(s, e, room, add, by)
          if add
            raise ValidationError, "#{room.id} is part of #{s.at(room).name}" if s.at(room)
            raise ValidationError, "#{room.id} is outside #{e.name}'s area" unless room.area&.key == e.area_key
            raise ValidationError, "#{room.id} doesn't join #{e.name}" unless room.exits.values.any? { |x| e.rooms.include?(x.to.to_s) } ||
                                                                              e.rooms.any? { |r| world.room(r)&.exits&.values&.any? { |x| x.to.to_s == room.id } }

            (e.st["rooms_add"] ||= []) << room.id
          else
            raise ValidationError, "#{room.id} isn't part of #{e.name}" unless s.at(room).equal?(e)
            raise ValidationError, "#{room.id} is in its definition: edit the property record" unless Array(e.st["rooms_add"]).include?(room.id)
            raise ValidationError, "#{room.id} still holds things: empty it first" if room.contents.any? { |x| x.is_a?(Item) }
            raise ValidationError, "taking #{room.id} out would cut off other rooms" unless s.room_after_removal(e, room)

            e.st["rooms_add"].delete(room.id)
          end
          s.reindex!
          s.history!(e, add ? "room_added" : "room_removed", by: by, room: room.id)
          s.dirty!(e)
        end
      end
    end
  end
end
