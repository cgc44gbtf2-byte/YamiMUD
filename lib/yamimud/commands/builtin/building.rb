# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Online creation (OLC). Builders edit areas they are listed on; admins
      # edit everything. All input is data: names, descriptions, flags, JSON
      # property values and behaviour *names*. No builder command evaluates
      # code, so untrusted builders cannot execute Ruby.
      module Building
        MAX_NAME = Entity::MAX_NAME
        MAX_DESC = Entity::MAX_DESCRIPTION
        FLAG = Entity::FLAG_PATTERN
        PROP_KEY = /\A[a-z][a-z0-9_.]{0,47}\z/
        MAX_PROP_JSON = 4096

        module_function

        def register(r)
          opts = { capability: "build", category: "building" }

          r.register("alist", **opts, help: "List all areas.") do |ctx|
            rows = ctx.world.areas.values.sort_by(&:key).map do |a|
              [a.key, a.name, a.rooms.size, a.prototypes.size, a.resets.size, a.builders.join(","), a.dirty ? "*" : ""]
            end
            ctx.reply(Views.table(rows, %w[key name rooms protos resets builders unsaved]))
          end

          r.register("acreate", capability: "admin", category: "building", usage: "acreate <key> <name>",
                                help: "Create a new area.") do |ctx|
            ctx.require_args!(2)
            area = ctx.world.create_area(ctx.arg(0).downcase, clean_text(ctx, ctx.rest(1), MAX_NAME))
            ctx.world.schedule_area_resets(area)
            ctx.reply("Area '#{area.key}' created. Use 'dig' from a room in it, or 'rcreate #{area.key}:<key> <name>'.")
          end

          r.register("aset", **opts, usage: "aset <name|reset_interval|builder add|builder remove> <value>",
                             help: "Edit the area of the room you are in.") do |ctx|
            scope, = here(ctx)
            area = scope.area
            ctx.require_args!(2)
            case ctx.arg(0).downcase
            when "name" then area.name = clean_text(ctx, ctx.rest(1), MAX_NAME)
            when "reset_interval"
              area.reset_interval = Integer(ctx.arg(1), exception: false)&.clamp(10, 86_400) || ctx.usage!
              ctx.world.schedule_area_resets(area) unless scope.draft?
            when "builder"
              ctx.require!("admin")
              who = ctx.arg(2) or ctx.usage!
              ctx.fail!("No such account.") unless ctx.engine.accounts.exists?(who)
              case ctx.arg(1).downcase
              when "add" then area.builders << who unless area.builders.any? { |b| b.casecmp?(who) }
              when "remove" then area.builders.reject! { |b| b.casecmp?(who) }
              else ctx.usage!
              end
            else ctx.usage!
            end
            scope.changed!(:meta)
            ctx.reply("Area #{scope.label} updated.")
          end

          r.register("asave", **opts, help: "Save the world (areas and room contents) now.") do |ctx|
            ctx.reply("Saving...")
            ctx.engine.snapshot(reason: "asave by #{ctx.actor.name}", full: true) do |error|
              ctx.reply(error ? "{red}Save FAILED: #{ANSI.escape(error.message)}{x}" : "World saved.")
            end
          end

          r.register("rlist", **opts, usage: "rlist [area]", help: "List rooms in an area.") do |ctx|
            area = listing_area(ctx)
            rows = area.rooms.values.sort_by(&:id).map { |rm| [rm.id, rm.name, rm.exits.keys.join(",")] }
            ctx.reply(Views.table(rows, %w[id name exits]))
          end

          r.register("rcreate", **opts, usage: "rcreate <area:key> <name>",
                                help: "Create a room without linking it.") do |ctx|
            ctx.require_args!(2)
            ref = ID.qualify(ctx.arg(0), current_key(ctx))
            scope = scope_for(ctx, ref.split(":").first)
            room = scope.create_room(ref.split(":", 2).last, clean_text(ctx, ctx.rest(1), MAX_NAME))
            ctx.reply("Room #{room.id} created#{' in the draft' if scope.draft?}.")
          end

          r.register("dig", **opts, usage: "dig <direction> [room key | area:key | -] [name]",
                            help: "Create a room (or use an existing one) and link it both ways. Without a key " \
                                  "(or with -) the next free key is allocated.") do |ctx|
            ctx.require_args!(1)
            scope, from = here(ctx)
            dir = Directions.normalize(ctx.arg(0))
            ctx.fail!("Invalid exit name.") unless Directions.valid_name?(dir)
            ctx.fail!("There is already an exit #{dir}.") if from.get_exit(dir)
            key_arg = ctx.arg(1)
            key_arg = scope.area.allocate_key("r", scope.area.rooms.keys) if key_arg.nil? || key_arg == "-"
            ref = ID.qualify(key_arg, scope.area.key)
            target = scope.find_room(ref)
            WorldBuilding.check_link_target!(ctx, scope, ref) if target
            unless target
              tscope = ref.split(":").first == scope.area.key ? scope : scope_for(ctx, ref.split(":").first)
              # A draft never changes the live world and vice versa: a new
              # room in another area must be on the same side.
              if tscope.draft? != scope.draft?
                ctx.fail!("#{ref} would be created #{tscope.draft? ? 'in a draft' : 'live'} while you are editing " \
                          "#{scope.draft? ? 'a draft' : 'live'}; create it there first, then link to it.")
              end
              ctx.fail!("From a draft, dig new rooms in the draft's own area.") if scope.draft? && !tscope.equal?(scope)
              name = ctx.argv.size > 2 ? clean_text(ctx, ctx.rest(2), MAX_NAME) : "An unfinished room"
              target = tscope.create_room(ref.split(":", 2).last, name)
            end
            scope.link(from, dir, target)
            back = Directions.reverse(dir)
            if back && !target.get_exit(back) && (bscope = back_scope(ctx, scope, target))
              bscope.link(target, back, from)
            end
            ctx.session.draft_cursor = target.id if scope.draft? && ctx.session
            ctx.reply("Dug #{dir} to #{target.id}#{back && target.get_exit(back)&.to == from.id ? " (and #{back} back)" : ''}" \
                      "#{scope.draft? ? ' in the draft; your draft cursor moved there' : ''}.")
          end

          r.register("link", **opts, usage: "link <direction> <room ref> [oneway]",
                             help: "Create an exit to an existing room.") do |ctx|
            ctx.require_args!(2)
            scope, from = here(ctx)
            dir = Directions.normalize(ctx.arg(0))
            ref = ID.qualify(ctx.arg(1), scope.area.key)
            WorldBuilding.check_link_target!(ctx, scope, ref)
            target = scope.find_room(ref) or ctx.fail!("No such room.")
            scope.link(from, dir, target)
            back = Directions.reverse(dir)
            if ctx.arg(2) != "oneway" && back && (bscope = back_scope(ctx, scope, target))
              bscope.link(target, back, from)
            end
            ctx.reply("Linked #{dir} to #{target.id}.")
          end

          r.register("unlink", **opts, usage: "unlink <direction> [oneway]", help: "Remove an exit.") do |ctx|
            ctx.require_args!
            scope, from = here(ctx)
            dir = Directions.normalize(ctx.arg(0))
            ex = from.get_exit(dir) or ctx.fail!("No exit that way.")
            target = scope.find_room(ex.to)
            other = target&.exits&.values&.find { |b| b.to == from.id }
            from.remove_exit(dir)
            scope.changed!(from)
            if other && ctx.arg(1) != "oneway" && (bscope = back_scope(ctx, scope, target))
              target.remove_exit(other.direction)
              bscope.changed!(target)
            end
            ctx.reply("Exit #{dir} removed.")
          end

          r.register("rset", **opts,
                             usage: "rset <name|desc|flag|unflag|prop|unprop> [value]   (rset desc alone opens the editor)",
                             help: "Edit the current room.") do |ctx|
            scope, room = here(ctx)
            ctx.require_args!
            set_common(ctx, room) { scope.changed!(room) }
          end

          r.register("eset", **opts,
                             usage: "eset <dir> <door [name]|nodoor|closed|open|locked|unlocked|hidden|visible|key <proto>|nokey|desc <text>>",
                             help: "Edit an exit of the current room.") do |ctx|
            ctx.require_args!(2)
            scope, room = here(ctx)
            ex = room.get_exit(Directions.normalize(ctx.arg(0))) or ctx.fail!("No exit that way.")
            value = ctx.rest(2)
            case ctx.arg(1).downcase
            when "door"
              ex.set_flag("door")
              ex.door_name = clean_text(ctx, value, 40) unless value.empty?
            when "nodoor" then %w[door closed locked].each { |f| ex.clear_flag(f) }
            when "closed" then ex.set_flag("door") && ex.set_flag("closed")
            when "open" then %w[closed locked].each { |f| ex.clear_flag(f) }
            when "locked" then %w[door closed locked].each { |f| ex.set_flag(f) }
            when "unlocked" then ex.clear_flag("locked")
            when "hidden" then ex.set_flag("hidden")
            when "visible" then ex.clear_flag("hidden")
            when "key" then ex.key = ID.qualify(value, room.area.key).tap { |k| ctx.fail!("No such prototype.") unless scope.find_proto(k) }
            when "nokey" then ex.key = nil
            when "desc" then ex.description = clean_text(ctx, value, MAX_DESC)
            else ctx.usage!
            end
            scope.changed!(room)
            ctx.reply("Exit #{ex.direction}: flags=#{ex.flags.to_a.sort.join(',')} key=#{ex.key || '-'}")
          end

          r.register("pcreate", **opts, usage: "pcreate <item|npc> <key | area:key> [name]",
                                help: "Create an item or NPC prototype.") do |ctx|
            ctx.require_args!(2)
            kind = ctx.arg(0).downcase
            ref = ID.qualify(ctx.arg(1), current_key(ctx))
            scope = scope_for(ctx, ref.split(":").first)
            data = {}
            data["name"] = clean_text(ctx, ctx.rest(2), MAX_NAME) if ctx.argv.size > 2
            ctx.fail!("Kind must be item or npc.") unless %w[item npc].include?(kind)
            proto = scope.create_prototype(ref.split(":", 2).last, kind, data)
            ctx.reply("Prototype #{proto.id} (#{kind}) created#{" in the draft" if scope.draft?}.")
          end

          r.register("pset", **opts,
                             usage: "pset <proto> <name|desc|keywords|flag|unflag|capacity|key|prop|unprop|behavior add|behavior remove> [value]",
                             help: "Edit a prototype. Behaviours must be defined by a loaded content pack.") do |ctx|
            ctx.require_args!(2)
            ref = ID.qualify(ctx.arg(0), current_key(ctx))
            scope = scope_for(ctx, ref.split(":").first)
            proto = scope.area.prototypes[ref] or ctx.fail!("No such prototype '#{ref}'#{' in the draft' if scope.draft?}.")
            field = ctx.arg(1).downcase
            value = ctx.rest(2)
            case field
            when "name" then proto["name"] = clean_text(ctx, value, MAX_NAME)
            when "desc"
              if value.empty?
                next edit_text(ctx, "#{proto.id} description", proto["description"].to_s) do |text|
                  proto["description"] = text
                  scope.changed!(:meta)
                end
              end
              proto["description"] = clean_text(ctx, value, MAX_DESC)
            when "keywords" then proto["keywords"] = value.downcase.split.first(10)
            when "flag", "unflag"
              ctx.fail!("Invalid flag name.") unless FLAG.match?(value)
              flags = Array(proto["flags"]) - [value]
              flags << value if field == "flag"
              proto["flags"] = flags
            when "capacity" then proto["capacity"] = Integer(value, exception: false)&.clamp(0, 10_000) || ctx.usage!
            when "key" then proto["key"] = value.empty? ? nil : ID.qualify(value, proto.area_key)
            when "prop", "unprop"
              props = Props.deep_copy(proto["props"] || {})
              key = ctx.arg(2).to_s
              ctx.fail!("Invalid property name.") unless PROP_KEY.match?(key)
              field == "prop" ? props[key] = parse_prop(ctx, ctx.rest(3)) : props.delete(key)
              proto["props"] = props
            when "behavior"
              ctx.fail!("Only NPC prototypes have behaviours.") unless proto.kind == "npc"
              name = ctx.arg(3).to_s
              list = Array(proto["behaviors"]) - [name]
              case ctx.arg(2)&.downcase
              when "add"
                ctx.fail!("No behaviour named '#{name}' is loaded.") unless ctx.engine.content.get(:behavior, name)
                list << name
              when "remove" then nil
              else ctx.usage!
              end
              proto["behaviors"] = list
            else ctx.usage!
            end
            scope.changed!(:meta)
            ctx.engine.world_definitions_changed unless scope.draft?
            ctx.reply("Prototype #{proto.id} updated#{' in the draft' if scope.draft?}.")
          end

          r.register("plist", **opts, usage: "plist [area]", help: "List prototypes.") do |ctx|
            area = listing_area(ctx)
            rows = area.prototypes.values.sort_by(&:id).map { |p| [p.id, p.kind, p.name] }
            ctx.reply(Views.table(rows, %w[id kind name]))
          end

          r.register("pshow", **opts, usage: "pshow <proto>", help: "Show a prototype's data.") do |ctx|
            ctx.require_args!
            proto = find_proto!(ctx, ctx.arg(0))
            ctx.reply(ANSI.escape(JSON.pretty_generate(proto.to_h)))
          end

          r.register("spawn", **opts, usage: "spawn <proto>",
                              help: "Create an instance: items go to your inventory, NPCs into the room.") do |ctx|
            ctx.require_args!
            proto = find_proto!(ctx, ctx.arg(0))
            check_area!(ctx, ctx.world.areas[proto.area_key])
            into = proto.kind == "item" ? ctx.actor : ctx.room
            # (and where it appears: NPCs and other things go into this room)
            unless into.equal?(ctx.actor)
              ctx.fail!("You are nowhere.") unless ctx.room
              ctx.fail!("You don't build this area (#{ctx.room.area&.key}); spawn it where you do.") unless StaffAccess.can_build_area?(ctx, ctx.room.area)
            end
            e = ctx.world.spawn(proto.id, into: into)
            Log.info("#{ctx.actor.name} spawned #{e.id} (#{proto.id})")
            ctx.reply("You create #{e.name}.")
            ctx.room.broadcast("#{ctx.actor.pn} creates #{e.name}.", except: ctx.actor)
          end

          r.register("purge", **opts, usage: "purge <target | all>",
                              help: "Destroy NPCs/items in the room (never players or what is theirs).") do |ctx|
            check_area!(ctx, ctx.room.area)
            ctx.require_args!
            pool = ctx.room.contents.reject { |e| e.is_a?(Character) }
            targets = Targeting.find_all(pool, ctx.args)
            ctx.fail!("Nothing like that here.") if targets.empty?
            # Every target is checked before anything is destroyed: what a
            # player has (a companion, a mount, a vehicle, a bound item, a
            # corpse, or anything holding one) is admins' (YamiMUD::Ownership).
            kept = ctx.can?("admin") ? [] : targets.select { |t| Ownership.stake(ctx.engine, t) }
            if kept.any? && !ctx.args.to_s.downcase.start_with?("all")
              t = kept.first
              ctx.fail!("Only admins may destroy #{t.name}: it is or holds #{Ownership.stake(ctx.engine, t)}. Nothing was purged.")
            end
            targets -= kept
            targets.each { |t| ctx.world.destroy(t) }
            Log.audit("PURGE #{targets.size} in #{ctx.room.id} (#{targets.first(10).map(&:id).join(' ')}) by #{ctx.actor.name}") if targets.any?
            note = kept.any? ? " Left #{kept.size} that #{kept.size == 1 ? 'is' : 'are'} players' (#{kept.first(5).map(&:name).join(', ')})." : ""
            ctx.reply("Purged #{targets.size} thing#{'s' unless targets.size == 1}.#{note}")
          end

          r.register("reset", **opts, usage: "reset <list | add <proto> [limit] | del <n> | run>",
                              help: "Manage the current area's resets.") do |ctx|
            scope, here_room = here(ctx)
            area = scope.area
            case ctx.arg(0)&.downcase
            when "list", nil
              rows = area.resets.each_with_index.map do |rs, i|
                [i + 1, rs["type"], rs["proto"], rs["room"], rs["limit"], ctx.world.spawned_count("#{area.key}##{rs['id']}")]
              end
              ctx.reply(Views.table(rows, %w[# type proto room limit alive]))
            when "add"
              proto = scope.find_proto(ID.qualify(ctx.arg(1).to_s, area.key)) or ctx.fail!("No such prototype.")
              limit = Integer(ctx.arg(2) || "1", exception: false) || ctx.usage!
              if scope.draft?
                area.resets << { "id" => SecureRandom.hex(4), "type" => proto.kind, "proto" => proto.id, "room" => here_room.id, "limit" => limit.clamp(1, 100) }
                scope.changed!(:meta)
              else
                ctx.world.add_reset(area, type: proto.kind, proto: proto.id, room: here_room.id, limit: limit)
              end
              ctx.reply("Reset added: #{proto.id} x#{limit} in #{here_room.id}#{' (draft)' if scope.draft?}.")
            when "del"
              idx = Integer(ctx.arg(1).to_s, exception: false)
              ctx.fail!("No such reset.") unless idx && idx.between?(1, area.resets.size)
              area.resets.delete_at(idx - 1)
              scope.changed!(:meta)
              ctx.reply("Reset #{idx} removed.")
            when "run"
              ctx.fail!("Resets run in the live world; publish the draft first.") if scope.draft?
              ctx.world.reset_area(area)
              ctx.reply("Area #{area.key} reset.")
            else ctx.usage!
            end
          end

          r.register("goto", **opts, usage: "goto <room ref | player>", help: "Teleport to a room or player.") do |ctx|
            ctx.require_args!
            dest = ctx.world.room(ID.qualify(ctx.arg(0), ctx.room&.area&.key || "limbo"))
            dest ||= ctx.world.character(ctx.arg(0))&.room
            ctx.fail!("No such room or player.") unless dest
            ctx.room&.broadcast("#{ctx.actor.pn} vanishes.", except: ctx.actor)
            ctx.world.move_actor(ctx.actor, dest, silent: true)
            dest.broadcast("#{ctx.actor.pn} appears.", except: ctx.actor)
            ctx.reply(Views.room(dest, ctx.actor, builder: true))
          end

          r.register("stat", **opts, usage: "stat <target | id | here>", help: "Show raw data for an entity.") do |ctx|
            ctx.require_args!
            target = ctx.arg(0) == "here" ? here(ctx).last : (ctx.world.find(ctx.arg(0)) || ctx.find_target(ctx.args))
            ctx.fail!("Nothing like that.") unless target
            StaffAccess.entity!(ctx, target, target.name) # (players' records, account included: admins)
            data = target.to_h
            data.delete("contents")
            data["location"] = target.location&.id
            data["contents"] = target.contents.map { |c| "#{c.id} #{c.name}" } if target.respond_to?(:contents)
            ctx.reply(ANSI.escape(JSON.pretty_generate(data)))
          end
        end

        # ---- helpers -----------------------------------------------------

        # Where legacy commands edit. While a builder works on a draft of an
        # area, its commands edit the draft: "here" is the draft's version of
        # the room they stand in, or their draft cursor (draft goto <room>),
        # which also reaches rooms that exist only in the draft.
        def here(ctx)
          if (key = ctx.session&.draft_area) && (draft = ctx.engine.workspace.draft(key))
            id = ctx.session.draft_cursor || ctx.room&.id
            room = draft.area.rooms[id]
            return [scope_for(ctx, key), room] if room
            if ctx.room&.area&.key == key || ctx.session.draft_cursor
              ctx.fail!("Room #{id} is not in the draft of #{key}. Use 'draft goto <room>' to pick a draft room.")
            end
          end
          room = ctx.room or ctx.fail!("You are nowhere.")
          [scope_for(ctx, room.area.key), room]
        end

        def scope_for(ctx, area_key)
          ctx.fail!("No such area '#{area_key}'.") unless ctx.world.areas.key?(area_key) || ctx.engine.workspace.draft(area_key)
          WorldBuilding.scope(ctx, area_key)
        end

        # Scope for the reverse exit of a two-way link, or nil: never across
        # the draft/live boundary (a draft must not change live rooms), and
        # only where the builder may build.
        def back_scope(ctx, scope, target)
          return scope if scope.area.rooms[target.id].equal?(target)
          return nil if scope.draft? || !ctx.world.room(target.id).equal?(target)
          return nil unless ctx.world.can_build?(ctx.account, target.area)

          ctx.engine.workspace.scope_for(target.area.key, use_draft: false)
        end

        def current_key(ctx) = ctx.session&.draft_area || ctx.room&.area&.key || "limbo"

        def listing_area(ctx)
          key = ctx.arg(0)&.downcase || current_key(ctx)
          if ctx.session&.draft_area == key && (d = ctx.engine.workspace.draft(key))
            return d.area
          end
          ctx.world.areas[key] or ctx.fail!("No such area.")
        end

        def check_area!(ctx, area)
          ctx.fail!("No such area.") unless area
          return if ctx.world.can_build?(ctx.account, area) # area builders, zone owners, admins

          ctx.fail!("You are not a builder of area '#{area.key}'.")
        end

        def find_proto!(ctx, ref)
          default_area = ctx.room&.area&.key || "limbo"
          ctx.world.prototype(ID.qualify(ref, default_area)) or ctx.fail!("No such prototype '#{ref}'.")
        end

        def clean_text(ctx, text, max)
          text = text.to_s.strip
          ctx.fail!("Text cannot be empty.") if text.empty?
          ctx.fail!("Text is too long (max #{max} characters).") if text.length > max
          text
        end

        def parse_prop(ctx, raw)
          ctx.fail!("Value is too long.") if raw.length > MAX_PROP_JSON
          ctx.fail!("A value is required.") if raw.strip.empty?
          Props.parse_literal(raw)
        end

        # Sets name/desc/flags/props on an entity; yields after a change.
        def set_common(ctx, entity, &changed)
          field = ctx.arg(0).downcase
          value = ctx.rest(1)
          case field
          when "name" then entity.name = clean_text(ctx, value, MAX_NAME)
          when "desc"
            if value.empty?
              return edit_text(ctx, "#{entity.name} description", entity.description) do |text|
                entity.description = text
                changed.call
              end
            end
            entity.description = clean_text(ctx, value, MAX_DESC)
          when "flag", "unflag"
            ctx.fail!("Invalid flag name.") unless FLAG.match?(value)
            field == "flag" ? entity.set_flag(value) : entity.clear_flag(value)
          when "prop"
            key = ctx.arg(1).to_s
            ctx.fail!("Invalid property name.") unless PROP_KEY.match?(key)
            entity[key] = parse_prop(ctx, ctx.rest(2))
          when "unprop" then entity.delete_prop(ctx.arg(1).to_s)
          else ctx.usage!
          end
          changed.call
          ctx.reply("Updated.")
        end

        def edit_text(ctx, title, initial, &on_save)
          ctx.session.push_handler(Session::Handlers::TextEditor.new(title: title, initial: initial, max: MAX_DESC) do |text|
            on_save.call(text)
            ctx.reply("Saved.")
          end)
        end
      end
    end
  end
end
