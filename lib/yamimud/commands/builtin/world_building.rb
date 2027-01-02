# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # The 0.7.0 creation framework: zones, editors for every kind of world
      # data (menu-driven or `<editor> [target] set <field> <value>`),
      # drafts, validation, publishing, revisions, templates, cloning and
      # bulk edits. Everything is data; nothing here evaluates code.
      #
      # Editing goes to the live world unless the builder is working on a
      # draft of that area (`draft use <area>`), in which case it goes to the
      # draft until it is published.
      module WorldBuilding
        EDIT_VERBS = %w[show set create delete].freeze
        RECORD_EDITORS = { "sedit" => "shop", "qedit" => "quest", "fedit" => "faction", "eedit" => "event" }.freeze

        # What a field setter may need (permissions, world, scope).
        class EditContext
          attr_reader :ctx, :scope

          def initialize(ctx, scope, geo = nil)
            @ctx = ctx
            @scope = scope
            @geo = geo
          end

          def world = ctx.world
          # The geography being edited: the live one or the geography draft.
          def geo = @geo || world.geography
          def engine = ctx.engine
          def require!(cap) = ctx.require!(cap)

          def require_zone_admin!(zone)
            parent = zone.parent && geo[zone.parent]
            return if ctx.can?("admin") || (parent && world.can_build_zone?(ctx.account, parent, geo))

            raise CommandError, "Only admins or owners of an enclosing zone can change owners."
          end

          def require_zone_build!(zone)
            return if world.can_build_zone?(ctx.account, zone, geo)

            raise CommandError, "You cannot build in zone #{zone.key}."
          end
        end

        Target = Struct.new(:title, :object, :fields, :scope, :on_change, :geo, keyword_init: true)

        module_function

        def register(r)
          opts = { capability: "build", category: "building" }

          # -- zones ---------------------------------------------------------
          r.register("zcreate", **opts, usage: "zcreate <level> <key> <parent|-> <name>",
                                help: "Create a zone (universe, world, continent, region, ... see world.hierarchy).") do |ctx|
            ctx.require_args!(4)
            level, key, parent = ctx.arg(0).downcase, ctx.arg(1).downcase, ctx.arg(2).downcase
            parent = nil if parent == "-"
            geo = geo(ctx)
            if parent
              pz = geo[parent] or ctx.fail!("No zone '#{parent}'.")
              ctx.fail!("You cannot build in zone #{parent}.") unless ctx.world.can_build_zone?(ctx.account, pz, geo)
            else
              ctx.require!("admin")
            end
            begin
              zone = geo.create(key, level: level, name: ctx.rest(3)[0, Entity::MAX_NAME], parent: parent)
            rescue ValidationError => e
              ctx.fail!(e.message)
            end
            zone.replace_owners([ctx.account.name]) unless ctx.can?("admin")
            geo_change(ctx).call
            ctx.reply("Created #{zone.level} '#{zone.key}'#{" in #{parent}" if parent}#{geo_label(ctx)}. Edit it with: zedit #{zone.key}")
          end

          r.register("zlist", **opts, usage: "zlist", help: "Show the geography: zones and the areas inside them.") do |ctx|
            ctx.reply(zone_tree(ctx.world, geo(ctx)) + (geo_drafting?(ctx) ? "\n{dim}(geography draft){x}" : ""))
          end

          r.register("zdelete", capability: "admin", category: "building", usage: "zdelete <key>",
                                help: "Delete an empty zone (no child zones; its areas become top level).") do |ctx|
            ctx.require_args!
            key = ctx.arg(0).downcase
            begin
              geo(ctx).remove(key) or ctx.fail!("No zone '#{key}'.")
            rescue ValidationError => e
              ctx.fail!(e.message)
            end
            # Live: its areas become top level. In a draft, publishing checks
            # that no area is left in a removed zone.
            ctx.world.areas.each_value { |a| (a.parent = nil) || a.meta_changed! if a.parent == key } unless geo_drafting?(ctx)
            geo_change(ctx).call
            ctx.reply("Zone #{key} deleted#{geo_label(ctx)}.")
          end

          # -- editors ---------------------------------------------------------
          {
            "zedit" => ["zone", "zedit <zone> [show | set <field> <value>]", "Edit a zone (world, continent, region, ...)."],
            "aedit" => ["area", "aedit [area] [show | set <field> <value>]", "Edit an area: zone, environment, rules, restrictions."],
            "redit" => ["room", "redit [room] [show | set <field> <value> | create <name> | delete]",
                        "Edit a room: terrain, lighting, capacity, coordinates, flags, ..."],
            "xedit" => ["exit", "xedit <dir> [show | set <field> <value> | create <room> | delete]",
                        "Edit an exit of your room: doors, secret, conditions, costs, temporary, dynamic."],
            "medit" => ["npc", "medit <proto> [show | set <field> <value> | create | delete]",
                        "Edit an NPC prototype, including routines, routes and reactions."],
            "oedit" => ["item", "oedit <proto> [show | set <field> <value> | create | delete]", "Edit an object prototype."],
            "tedit" => ["terrain", "tedit <terrain> [show | set <field> <value> | create | delete]",
                        "Edit a builder-defined terrain (symbol, movement cost, light, ...)."]
          }.each do |verb, (type, usage, help)|
            r.register(verb, **opts, usage: usage, help: help) { |ctx| editor(ctx, type) }
          end
          RECORD_EDITORS.each do |verb, type|
            r.register(verb, **opts, usage: "#{verb} <id> [in <area|zone:key|global>] [show | set <field> <value> | create | delete]",
                                 help: "Edit #{type.match?(/\A[aeiou]/) ? 'an' : 'a'} #{type} record (data for content packs#{type == 'event' ? '; events run on schedule' : ''}).") do |ctx|
              record_editor(ctx, type)
            end
          end
          r.register("recedit", **opts, usage: "recedit <type> <id> [in <area|zone:key|global>] [show | set ... | create | delete]",
                                help: "Edit a record of any type, including types defined by content packs.") do |ctx|
            ctx.require_args!(2)
            record_editor(ctx, ctx.arg(0).downcase, shift: 1)
          end
          r.register("reclist", **opts, usage: "reclist [type]", help: "List records (shops, quests, factions, events, templates, ...).") do |ctx|
            ctx.reply(record_list(ctx, ctx.arg(0)&.downcase))
          end

          # -- drafts ------------------------------------------------------------
          r.register("draft", **opts, usage: "draft <start|use|stop|list|show|diff|validate|publish|discard|map> [area] ...",
                              help: "Work on a copy of an area and publish it when ready.") do |ctx|
            draft_command(ctx)
          end

          r.register("revision", **opts, usage: "revision <list|show|diff|save|rollback> <area> [n] [m]",
                                 help: "Revision history of an area: list, compare, checkpoint and roll back.") do |ctx|
            revision_command(ctx)
          end

          # -- templates, cloning, bulk ---------------------------------------------
          r.register("template", **opts, usage: "template <save|apply|list|show|delete> ...",
                                 help: "Reusable room, exit, NPC, object and area settings.") do |ctx|
            template_command(ctx)
          end

          r.register("clone", **opts, usage: "clone <room|proto|area> <source> [new key] [exits]",
                              help: "Copy a room, prototype or whole area (areas are cloned into a draft).") do |ctx|
            clone_command(ctx)
          end

          r.register("generate", **opts,
                                 usage: "generate <type> preview [key=value ...] | generate <type> <new area> [name words] [key=value ...]",
                                 help: "Procedurally generate an area into a draft (forest, wilderness, mountain, ocean, road, " \
                                       "city, dungeon, cave, building, or a content-pack generator). seed=N makes it repeatable.") do |ctx|
            generate_command(ctx)
          end

          r.register("bulk", **opts, usage: "bulk [area] where <filter> set <field> <value>",
                             help: "Change a field on every matching room. Filters: all, terrain=x, flag=x, name~text, attr:key=value.") do |ctx|
            bulk_command(ctx)
          end
        end

        # ---------------------------------------------------------------------
        # scopes and targets

        def account_name(ctx) = ctx.account&.name.to_s.downcase

        def drafting(ctx) = ctx.session&.draft_area

        # Live area or the builder's draft of it.
        def scope(ctx, area_key)
          ws = ctx.engine.workspace
          use = drafting(ctx) == area_key && ws.draft(area_key)
          s = ws.scope_for(area_key, use_draft: use)
          check_build!(ctx, s.area)
          s
        end

        # An exit may lead into another area only if the builder may build
        # there too: no links into other builders' areas or other universes.
        def check_link_target!(ctx, scope, ref)
          key = ref.to_s.split(":").first
          return if key == scope.area.key

          area = ctx.world.areas[key] || ctx.engine.workspace.draft(key)&.area
          return if area && ctx.world.can_build?(ctx.account, area)

          ctx.fail!("You cannot link into area '#{key}': you are not one of its builders.")
        end

        def check_build!(ctx, area)
          return if ctx.world.can_build?(ctx.account, area)
          return if area.builders.map(&:downcase).include?(account_name(ctx)) && ctx.builder?
          # A brand-new area in a draft: the zone owner (or admin) who started it.
          if !ctx.world.areas.key?(area.key)
            return if ctx.can?("admin")
            return if area.parent && ctx.world.geography[area.parent] &&
                      ctx.world.can_build_zone?(ctx.account, ctx.world.geography[area.parent])
          end
          ctx.fail!("You are not a builder of area '#{area.key}'.")
        end

        # The room building commands treat as "here": the draft cursor while
        # drafting, otherwise the room the builder stands in.
        def here_id(ctx) = (drafting(ctx) && ctx.session&.draft_cursor) || ctx.room&.id

        def current_area_key(ctx)
          drafting(ctx) || ctx.room&.area&.key || ctx.fail!("You are not in an area.")
        end

        # Splits "target verb rest" where target is optional.
        def split_args(ctx, shift: 0)
          argv = ctx.argv.drop(shift)
          if argv.empty? || EDIT_VERBS.include?(argv.first.downcase)
            [nil, argv.first&.downcase, argv.drop(1)]
          else
            [argv.first, argv[1]&.downcase, argv.drop(2)]
          end
        end

        def editor(ctx, type)
          id, verb, rest = split_args(ctx)
          target = case type
                   when "zone" then zone_target(ctx, id || ctx.fail!("Which zone? (zlist)"))
                   when "area" then area_target(ctx, id&.downcase || current_area_key(ctx))
                   when "room" then room_target(ctx, id, verb, rest)
                   when "exit" then exit_target(ctx, id || ctx.fail!("Which exit? (xedit <dir>)"), verb, rest)
                   when "npc", "item" then proto_target(ctx, type, id || ctx.fail!("Which prototype?"), verb)
                   when "terrain" then terrain_target(ctx, id || ctx.fail!("Which terrain?"), verb)
                   end
          return if target.nil? # create/delete handled

          run_editor(ctx, target, verb, rest)
        end

        def run_editor(ctx, target, verb, rest)
          case verb
          when nil
            ctx.fail!("Menus need a connected session.") unless ctx.session
            ctx.session.push_handler(Session::Handlers::FormEditor.new(
                                       title: target.title, target: target.object, fields: target.fields,
                                       edit_context: EditContext.new(ctx, target.scope, target.geo), on_change: target.on_change
                                     ))
          when "show" then ctx.reply(show(target))
          when "set"
            field_name = rest.first&.downcase or ctx.usage!
            # Everything after "set <field> " is the value, spacing kept.
            value = ctx.args[/(?:\A|\s)set\s+\S+\s?(.*)\z/mi, 1].to_s
            f = target.fields.find { |x| x.name == field_name } or
              ctx.fail!("No field '#{field_name}'. Fields: #{target.fields.map(&:name).join(', ')}")
            begin
              f.set.(target.object, value, EditContext.new(ctx, target.scope, target.geo))
            rescue ValidationError => e
              ctx.fail!(e.message)
            end
            target.on_change.call
            ctx.reply("#{target.title}: #{f.name} = #{YamiMUD::Building::Forms.fmt(f.get.(target.object))}")
          else ctx.usage!
          end
        end

        def show(target)
          width = target.fields.map { |f| f.name.size }.max.to_i
          (["{bwhite}#{target.title}{x}"] + target.fields.map do |f|
            format("  %-*s : %s", width, f.name, YamiMUD::Building::Forms.fmt(f.get.(target.object)))
          end).join("\n")
        end

        # A live geography edit: saved by the next snapshot and recorded as a
        # revision (revision list geography).
        def live_change(ctx)
          lambda do
            ctx.world.geography.dirty = true
            ctx.world.geo_changed!
            ctx.world.note_change!
            ctx.engine.world_definitions_changed
            ctx.engine.workspace.record_geo_edit(by: account_name(ctx), message: "#{ctx.verb} #{ctx.args}".strip)
          end
        end

        # Geography editing goes to the geography draft while the builder
        # works on it (draft use geography), otherwise live.
        def geo_drafting?(ctx) = ctx.session&.draft_geo && !ctx.engine.workspace.geo_draft.nil?
        def geo(ctx) = geo_drafting?(ctx) ? ctx.engine.workspace.geo_draft.geo : ctx.world.geography
        def geo_label(ctx) = geo_drafting?(ctx) ? " (geography draft)" : ""

        def geo_change(ctx)
          return live_change(ctx) unless geo_drafting?(ctx)

          -> { ctx.engine.workspace.save_geo(by: account_name(ctx)) }
        end

        def zone_target(ctx, key)
          g = geo(ctx)
          zone = g[key.downcase] or ctx.fail!("No zone '#{key}'#{geo_label(ctx)}.")
          ctx.fail!("You cannot build in zone #{zone.key}.") unless ctx.world.can_build_zone?(ctx.account, zone, g)
          Target.new(title: "#{zone.level.capitalize} #{zone.key} (#{zone.name})#{geo_label(ctx)}", object: zone,
                     fields: YamiMUD::Building::Forms.zone, scope: nil, on_change: geo_change(ctx), geo: g)
        end

        def area_target(ctx, key)
          s = scope(ctx, key)
          Target.new(title: "Area #{s.label}", object: s.area, fields: YamiMUD::Building::Forms.area, scope: s,
                     on_change: -> { s.changed!(:meta) })
        end

        def room_target(ctx, id, verb, rest)
          area_key = id ? ID.qualify(id.downcase, current_area_key(ctx)).split(":").first : current_area_key(ctx)
          s = scope(ctx, area_key)
          case verb
          when "create"
            name = rest.join(" ")
            name = "An unfinished room" if name.empty?
            key = id ? ID.qualify(id.downcase, area_key).split(":", 2).last : ""
            room = s.create_room(key, name[0, Entity::MAX_NAME])
            return ctx.reply("Created room #{room.id} in #{s.label}.") && nil
          when "delete"
            ref = id ? ID.qualify(id.downcase, area_key) : here_id(ctx)
            fallback = ctx.world.room(ctx.engine.config["game.start_room"])
            ctx.fail!("You cannot delete the start room.") if ref == fallback&.id
            s.delete_room(ref, fallback)
            return ctx.reply("Deleted room #{ref} from #{s.label}.") && nil
          end
          ref = id ? ID.qualify(id.downcase, area_key) : here_id(ctx)
          room = s.area.rooms[ref] or ctx.fail!("No room #{ref} in #{s.label}.")
          Target.new(title: "Room #{room.id} in #{s.label}", object: room, fields: YamiMUD::Building::Forms.room, scope: s,
                     on_change: -> { s.changed!(room) })
        end

        def exit_target(ctx, dir_spec, verb, rest)
          room_ref, dir = dir_spec.include?("/") ? dir_spec.split("/", 2) : [nil, dir_spec]
          area_key = room_ref ? ID.qualify(room_ref, current_area_key(ctx)).split(":").first : current_area_key(ctx)
          s = scope(ctx, area_key)
          room = s.area.rooms[room_ref ? ID.qualify(room_ref, area_key) : here_id(ctx).to_s] or
            ctx.fail!("Name the room as <room>/<dir> (e.g. xedit #{area_key}:hall/north).")
          dir = Directions.normalize(dir)
          case verb
          when "create"
            to = rest.first or ctx.fail!("xedit #{dir} create <room>")
            ref = ID.qualify(to.downcase, area_key)
            check_link_target!(ctx, s, ref)
            ctx.fail!("No room #{ref}.") unless s.find_room(ref)
            ctx.fail!("There is already an exit #{dir}.") if room.get_exit(dir)
            s.link(room, dir, ref)
            return ctx.reply("Exit #{dir} from #{room.id} to #{ref} created in #{s.label}.") && nil
          when "delete"
            room.remove_exit(dir) or ctx.fail!("No exit #{dir}.")
            s.changed!(room)
            return ctx.reply("Exit #{dir} removed from #{room.id}.") && nil
          end
          ex = room.get_exit(dir) or ctx.fail!("No exit #{dir} in #{room.id}. (xedit #{dir} create <room>)")
          Target.new(title: "Exit #{dir} of #{room.id} in #{s.label}", object: ex, fields: YamiMUD::Building::Forms.exit, scope: s,
                     on_change: -> { s.changed!(room) })
        end

        def proto_target(ctx, kind, id, verb)
          ref = ID.qualify(id.downcase, current_area_key(ctx))
          s = scope(ctx, ref.split(":").first)
          case verb
          when "create"
            proto = s.create_prototype(ref.split(":", 2).last, kind)
            return ctx.reply("Created #{kind} prototype #{proto.id} in #{s.label}.") && nil
          when "delete"
            s.delete_prototype(ref)
            return ctx.reply("Deleted prototype #{ref}.") && nil
          end
          proto = s.area.prototypes[ref] or ctx.fail!("No prototype #{ref} in #{s.label}.")
          ctx.fail!("#{ref} is a #{proto.kind} prototype; use #{proto.kind == 'npc' ? 'medit' : 'oedit'}.") unless proto.kind == kind
          Target.new(title: "#{kind == 'npc' ? 'NPC' : 'Object'} prototype #{ref} in #{s.label}", object: proto,
                     fields: YamiMUD::Building::Forms.prototype(kind), scope: s,
                     on_change: lambda {
                       s.changed!(:meta)
                       ctx.engine.world_definitions_changed unless s.draft?
                     })
        end

        def terrain_target(ctx, id, verb)
          id = id.downcase
          geo = geo(ctx)
          if (defn = ctx.engine.content.get(:terrain, id))
            ctx.fail!("Terrain #{id} is defined by content pack #{defn.pack} and cannot be edited online.") if verb && verb != "show"
          end
          case verb
          when "create"
            ctx.require!("admin")
            ctx.fail!("Terrain #{id} exists.") if geo.terrains.key?(id) || defn
            geo.terrains[id] = Terrain.check_data(id, { "name" => id.tr("_", " ").capitalize })
            geo_change(ctx).call
            return ctx.reply("Terrain #{id} created. Set its symbol with: tedit #{id} set symbol <c>") && nil
          when "delete"
            ctx.require!("admin")
            geo.terrains.delete(id) or ctx.fail!("No builder terrain #{id}.")
            geo_change(ctx).call
            return ctx.reply("Terrain #{id} deleted.") && nil
          end
          if defn
            info = ctx.world.terrain(id)
            return ctx.reply("Terrain #{id} (content pack #{defn.pack}): #{info.to_h.except(:definition).compact.inspect}") && nil
          end
          data = geo.terrains[id] or ctx.fail!("No terrain '#{id}'. (tedit #{id} create)")
          ctx.require!("admin") if verb == "set" || verb.nil?
          holder = { id: id, data: data }
          change = geo_change(ctx)
          Target.new(title: "Terrain #{id}#{geo_label(ctx)}", object: holder, fields: YamiMUD::Building::Forms.terrain, scope: nil,
                     geo: geo, on_change: lambda {
                       geo.terrains[id] = holder[:data]
                       change.call
                     })
        end

        # records: "<id> [in <where>] [verb ...]"
        def record_editor(ctx, type, shift: 0)
          ctx.fail!("Unknown record type '#{type}' (#{Records.types.keys.join(', ')}).") unless Records.type?(type)
          argv = ctx.argv.drop(shift)
          id = argv.shift&.downcase or ctx.usage!
          where = nil
          if argv.first&.downcase == "in"
            argv.shift
            where = argv.shift&.downcase or ctx.usage!
          end
          verb = argv.shift&.downcase
          ctx.fail!("Record ids are identifiers (letters, digits, _).") unless Attributes::ID.match?(id)
          container, label, on_change = record_container(ctx, where, type)
          recs = (container[type] ||= {})
          # (1.0.0: help files as the Studio shows them: one the role may not read is "not there")
          unless record_readable?(ctx, type, id, recs[id])
            ctx.fail!(verb == "create" ? "You may not write help for #{id}." : "No #{type} #{id} in #{label}.")
          end
          case verb
          when "create"
            ctx.fail!("#{type} #{id} already exists in #{label}.") if recs.key?(id)
            recs[id] = {}
            on_change.call
            return ctx.reply("Created #{type} #{id} in #{label}. Edit with: #{RECORD_EDITORS.key(type) || "recedit #{type}"} #{id}#{" in #{where}" if where}")
          when "delete"
            recs.delete(id) or ctx.fail!("No #{type} #{id} in #{label}.")
            on_change.call
            return ctx.reply("Deleted #{type} #{id} from #{label}.")
          end
          ctx.fail!("No #{type} #{id} in #{label}. (add 'create')") unless recs.key?(id)
          holder = { data: recs[id] }
          target = Target.new(title: "#{type.capitalize} #{id} in #{label}", object: holder,
                              fields: YamiMUD::Building::Forms.record(type), scope: nil,
                              on_change: lambda {
                                recs[id] = holder[:data]
                                on_change.call
                              })
          rest = argv
          run_editor_with(ctx, target, verb, rest)
        end

        def run_editor_with(ctx, target, verb, rest)
          return run_editor(ctx, target, verb, rest) unless verb == "set"

          field_name = rest.first&.downcase or ctx.usage!
          f = target.fields.find { |x| x.name == field_name } or
            ctx.fail!("No field '#{field_name}'. Fields: #{target.fields.map(&:name).join(', ')}")
          begin
            f.set.(target.object, rest.drop(1).join(" "), EditContext.new(ctx, nil, target.geo))
          rescue ValidationError => e
            ctx.fail!(e.message)
          end
          target.on_change.call
          ctx.reply("#{target.title}: #{f.name} = #{YamiMUD::Building::Forms.fmt(f.get.(target.object))}")
        end

        # Where a record lives: an area (default: current; draft-aware), a
        # zone, or global.
        def record_container(ctx, where, type)
          geo = geo(ctx)
          if where == "global"
            ctx.require!("admin")
            return [geo.records, "global records#{geo_label(ctx)}", geo_change(ctx)]
          elsif where&.start_with?("zone:")
            zone = geo[where.split(":", 2).last] or ctx.fail!("No zone #{where}.")
            ctx.fail!("You cannot build in zone #{zone.key}.") unless ctx.world.can_build_zone?(ctx.account, zone, geo)
            return [zone.records, "zone #{zone.key}#{geo_label(ctx)}", geo_change(ctx)]
          end
          s = scope(ctx, where || current_area_key(ctx))
          [s.area.records, s.label, lambda {
            s.changed!(:meta)
            next if s.draft?

            # (nobody else keeps anything of these: a hundredth of the work)
            %w[trigger timer condition].include?(type) ? ctx.engine.triggers_changed : ctx.engine.world_definitions_changed
          }]
        end

        def record_readable?(ctx, type, id, rec) = Presentation::Help.record_readable?(ctx.engine, ->(cap) { ctx.can?(cap) }, type, id, rec)

        def record_list(ctx, type)
          rows = []
          add = lambda do |recs, where|
            recs.each do |t, list|
              next if type && t != type

              list.each do |id, rec|
                next unless record_readable?(ctx, t, id, rec)

                rows << [t, id, where, (rec["name"] || rec["schedule"] || rec["kind"]).to_s[0, 40]]
              end
            end
          end
          add.(geo(ctx).records, "global")
          geo(ctx).zones.each_value { |z| add.(z.records, "zone:#{z.key}") }
          ctx.world.areas.each_value { |a| add.(a.records, a.key) }
          return "No records." if rows.empty?

          Views.table(rows.sort, %w[type id where name])
        end

        def zone_tree(world, geo = world.geography)
          lines = []
          areas_by_parent = world.areas.values.group_by(&:parent)
          walk = lambda do |zone, depth|
            lines << "#{'  ' * depth}{bcyan}#{zone.key}{x} #{zone.level} \"#{zone.name}\"#{" owners: #{zone.owners.join(',')}" unless zone.owners.empty?}"
            Array(areas_by_parent[zone.key]).sort_by(&:key).each do |a|
              lines << "#{'  ' * (depth + 1)}{green}#{a.key}{x} area \"#{a.name}\" (#{a.rooms.size} room#{'s' unless a.rooms.size == 1})"
            end
            geo.children(zone.key).each { |c| walk.(c, depth + 1) }
          end
          geo.roots.each { |z| walk.(z, 0) }
          loose = Array(areas_by_parent[nil]) + world.areas.values.select { |a| a.parent && !geo.key?(a.parent) }
          unless loose.empty?
            lines << "{dim}(areas outside any zone){x}"
            loose.sort_by(&:key).each { |a| lines << "  {green}#{a.key}{x} area \"#{a.name}\" (#{a.rooms.size} room#{'s' unless a.rooms.size == 1})" }
          end
          lines << "Levels: #{geo.levels.join(' > ')}"
          lines.join("\n")
        end

        # ---------------------------------------------------------------------
        # drafts and revisions

        def draft_command(ctx)
          ws = ctx.engine.workspace
          sub = ctx.arg(0)&.downcase or ctx.usage!
          key = ctx.arg(1)&.downcase
          return geo_draft_command(ctx, sub) if key == World::GEO_KEY
          words_from = 2
          # "draft publish <message>" with no area: the first word is only an
          # area key if such a draft exists.
          if sub == "publish" && key && key != "force" && !ws.draft(key)
            key = nil
            words_from = 1
          end
          words_from = 1 if sub == "publish" && key == "force"
          key = nil if key == "force"
          key = drafting(ctx) || ctx.room&.area&.key if key.nil? && %w[show diff validate publish discard map use].include?(sub)
          case sub
          when "start"
            key or ctx.usage!
            if ctx.world.areas.key?(key)
              check_build!(ctx, ctx.world.areas[key])
              if background?(ctx, ctx.world.areas[key].rooms.size)
                session = ctx.session
                actor = ctx.actor
                ws.start_async(key, by: account_name(ctx), jobs: ctx.engine.jobs) do |d, err|
                  next actor.send_text("{red}Draft of #{key} failed: #{err.message}{x}") if err

                  session.draft_area = d.key if session
                  session.draft_cursor = nil if session
                  actor.send_text("Draft of #{d.key} ready (#{d.area.rooms.size} rooms). Your edits to #{d.key} now go to the draft.")
                end
                return ctx.reply("Copying #{key} into a draft in the background (#{ctx.world.areas[key].rooms.size} rooms)...")
              end
              d = ws.start(key, by: account_name(ctx))
            else
              # new area: "draft start <key> <name...> [in <zone>]"
              words = ctx.argv.drop(2)
              zone = nil
              if (i = words.index { |w| w.casecmp?("in") })
                zone = words[i + 1]&.downcase
                words = words[0...i]
              end
              if zone
                z = ctx.world.geography[zone] or ctx.fail!("No zone '#{zone}'.")
                ctx.fail!("You cannot build in zone #{zone}.") unless ctx.world.can_build_zone?(ctx.account, z)
              else
                ctx.require!("admin")
              end
              d = ws.start(key, by: account_name(ctx), name: words.join(" ")[0, Entity::MAX_NAME].then { |n| n.empty? ? nil : n }, parent: zone)
            end
            ctx.session.draft_area = d.key if ctx.session
            ctx.reply("Draft of #{d.key} started (#{d.area.rooms.size} rooms). Your edits to #{d.key} now go to the draft.\n" \
                      "draft validate | draft diff | draft publish [message] | draft stop")
          when "use"
            key or ctx.usage!
            d = ws.draft(key) or ctx.fail!("No draft of #{key}.")
            check_build!(ctx, d.area)
            ctx.session.draft_area = key
            ctx.session.draft_cursor = nil
            ctx.reply("Now editing the draft of #{key}.")
          when "goto"
            d = ws.draft(drafting(ctx).to_s) or ctx.fail!("You are not working on a draft.")
            ref = ID.qualify(ctx.arg(1).to_s.downcase, d.key)
            room = d.area.rooms[ref] or ctx.fail!("No room #{ref} in the draft.")
            ctx.session.draft_cursor = room.id
            ctx.reply("{dim}[draft cursor]{x} #{Views.room(room, ctx.actor, builder: true)}")
          when "stop"
            ctx.session.draft_area = nil
            ctx.session.draft_cursor = nil
            ctx.session.draft_geo = nil
            ctx.reply("Editing the live world again (drafts are kept).")
          when "list"
            rows = ws.drafts.values.sort_by(&:key).map do |d|
              [d.key, d.origin, d.area.rooms.size, d.editors.join(","), d.updated_at.to_s[0, 16]]
            end
            if (g = ws.geo_draft)
              rows << [World::GEO_KEY, "#{g.geo.zones.size} zones", "-", g.editors.join(","), g.updated_at.to_s[0, 16]]
            end
            ctx.reply(rows.empty? ? "No drafts." : Views.table(rows, %w[area origin rooms editors updated]))
          when "show"
            d = ws.draft(key) or ctx.fail!("No draft of #{key}.")
            ctx.reply("Draft #{d.key} (#{d.origin}) by #{d.created_by}, updated #{d.updated_at}: " \
                      "#{d.area.rooms.size} rooms, #{d.area.prototypes.size} prototypes, #{d.area.resets.size} resets, " \
                      "#{d.area.records.values.sum(&:size)} records.")
          when "diff"
            d = ws.draft(key) or ctx.fail!("No draft of #{key}.")
            lines = YamiMUD::Building::Workspace.diff(ctx.world.areas[key]&.to_h, d.area.to_h)
            ctx.reply(lines.empty? ? "The draft matches the live area." : lines.first(200).join("\n"))
          when "validate"
            report = ws.validate(key)
            ctx.reply(report.lines.empty? ? "{green}No problems found.{x}" : (report.lines.first(100) + ["#{report.errors.size} error(s), #{report.warnings.size} warning(s)"]).join("\n"))
          when "publish"
            d = ws.draft(key) or ctx.fail!("No draft of #{key}.")
            check_publish!(ctx, d.area)
            words = ctx.argv.drop(words_from)
            force = words.first&.downcase == "force"
            words.shift if force
            who = account_name(ctx)
            opts = { by: who, message: words.join(" "), force: force,
                     fallback: ctx.world.room(ctx.engine.config["game.start_room"]) }
            published = lambda do |n|
              ctx.session.draft_area = nil if ctx.session && ctx.session.draft_area == key
              ctx.session.draft_cursor = nil if ctx.session && ctx.session.draft_area.nil?
              Log.audit("PUBLISH #{key} revision #{n} by #{who}")
            end
            if background?(ctx, d.area.rooms.size)
              actor = ctx.actor
              ws.publish_async(key, jobs: ctx.engine.jobs, **opts) do |n, err|
                next actor.send_text("{red}Publishing #{key} failed: #{err.message}{x}") if err

                published.(n)
                actor.send_text("{green}Published #{key} as revision #{n}.{x}")
              end
              return ctx.reply("Publishing #{key} in the background (#{d.area.rooms.size} rooms)...")
            end
            n = ws.publish(key, **opts)
            published.(n)
            ctx.reply("{green}Published #{key} as revision #{n}.{x}")
          when "discard"
            d = ws.draft(key) or ctx.fail!("No draft of #{key}.")
            check_build!(ctx, d.area)
            ws.discard(key)
            ctx.session.draft_area = nil if ctx.session && drafting(ctx) == key
            ctx.reply("Draft of #{key} discarded.")
          when "map"
            d = ws.draft(key) or ctx.fail!("No draft of #{key}.")
            ctx.reply(YamiMUD::Mapping::Renderer.new(ctx.world, places: ctx.engine.mapping).area_map(d.area, z: (ctx.arg(2) || 0).to_i))
          else ctx.usage!
          end
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        # "draft <verb> geography": zones, builder terrains and global records.
        def geo_draft_command(ctx, sub)
          ws = ctx.engine.workspace
          by = account_name(ctx)
          d = ws.geo_draft
          need = -> { d || ctx.fail!("No geography draft. (draft start geography)") }
          case sub
          when "start"
            ws.start_geo(by: by)
            ctx.session.draft_geo = true if ctx.session
            ctx.reply("Geography draft started (#{ws.geo_draft.geo.zones.size} zones). zcreate, zedit, zdelete, tedit and " \
                      "zone/global records now edit the draft.\ndraft diff geography | draft validate geography | " \
                      "draft publish geography [message] | draft stop geography")
          when "use"
            need.()
            ctx.session.draft_geo = true if ctx.session
            ctx.reply("Now editing the geography draft.")
          when "stop"
            ctx.session.draft_geo = nil if ctx.session
            ctx.reply("Editing the live geography again (the draft is kept).")
          when "show"
            need.()
            ctx.reply("Geography draft by #{d.created_by}, updated #{d.updated_at}: #{d.geo.zones.size} zones, " \
                      "#{d.geo.terrains.size} builder terrains, #{d.geo.records.values.sum(&:size)} global records.")
          when "diff"
            need.()
            lines = YamiMUD::Building::GeographyDrafts.diff(ctx.world.geography, d.geo)
            ctx.reply(lines.empty? ? "The draft matches the live geography." : lines.first(200).join("\n"))
          when "validate"
            need.()
            report = ws.validate_geo
            ctx.reply(report.lines.empty? ? "{green}No problems found.{x}" : (report.lines.first(100) + ["#{report.errors.size} error(s), #{report.warnings.size} warning(s)"]).join("\n"))
          when "publish"
            need.()
            words = ctx.argv.drop(2)
            force = words.first&.downcase == "force"
            words.shift if force
            check_geo_publish!(ctx, ctx.world.geography, d.geo)
            n = ws.publish_geo(by: by, message: words.join(" ").then { |m| m.empty? ? nil : m }, force: force)
            ctx.session.draft_geo = nil if ctx.session
            Log.audit("PUBLISH geography revision #{n} by #{by}")
            ctx.reply("{green}Published the geography as revision #{n}.{x}")
          when "discard"
            need.()
            check_geo_publish!(ctx, ctx.world.geography, d.geo) unless d.created_by == by
            ws.discard_geo
            ctx.session.draft_geo = nil if ctx.session
            ctx.reply("Geography draft discarded.")
          else ctx.usage!
          end
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        # Admins may publish any geography change; zone owners only changes to
        # zones they own (judged in the live tree), and never to builder
        # terrains or global records.
        def check_geo_publish!(ctx, live, draft)
          return if ctx.can?("admin")

          zones, globals = ctx.engine.workspace.geo_changes(live, draft)
          ctx.fail!("Only admins can publish changes to terrains or global records.") if globals
          zones.each do |k|
            anchor = live[k]
            unless anchor # a new zone: judged by its nearest ancestor that is live
              walk = draft[k]
              walk = draft[walk.parent] while walk && !live.key?(walk.key)
              anchor = walk && live[walk.key]
            end
            ctx.fail!("You cannot publish changes to zone #{k}.") unless anchor && ctx.world.can_build_zone?(ctx.account, anchor)
            next unless live[k] && draft[k] && live[k].owners != draft[k].owners

            parent = live[k].parent && live[live[k].parent]
            ctx.fail!("Only admins or owners of an enclosing zone can change the owners of #{k}.") unless parent && ctx.world.can_build_zone?(ctx.account, parent)
          end
        end

        # Large areas are copied and published as sliced background jobs so
        # the game does not pause (world.background_rooms, default 1000).
        def background?(ctx, rooms) = rooms >= (ctx.engine.config["world.background_rooms"] || 1000).to_i

        # With world.require_review, plain builders draft and admins or owners
        # of an enclosing zone publish.
        def check_publish!(ctx, area)
          return if ctx.can?("admin")
          if ctx.engine.config["world.require_review"]
            zone = area.parent && ctx.world.geography[area.parent]
            return if zone && ctx.world.can_build_zone?(ctx.account, zone)

            ctx.fail!("Publishing needs review: ask an admin or a zone owner to publish #{area.key}.")
          end
          check_build!(ctx, area)
        end

        def revision_command(ctx)
          ws = ctx.engine.workspace
          sub = ctx.arg(0)&.downcase or ctx.usage!
          key = ctx.arg(1)&.downcase || current_area_key(ctx)
          return geo_revision_command(ctx, sub) if key == World::GEO_KEY

          area = ctx.world.areas[key] or ctx.fail!("No area '#{key}'.")
          check_build!(ctx, area)
          case sub
          when "list"
            rows = ws.revisions(key).last(30).map { |r| [r["n"], r["at"].to_s[0, 16], r["by"], r["kind"], r["rooms"], r["message"].to_s[0, 40]] }
            ctx.reply(rows.empty? ? "No revisions of #{key} yet (draft publish or revision save create them)." :
                      Views.table(rows, %w[n at by kind rooms message]))
          when "show"
            n = Integer(ctx.arg(2).to_s, exception: false) or ctx.usage!
            doc = ws.revision_doc(key, n) or ctx.fail!("No revision #{n}.")
            ctx.reply("Revision #{n} of #{key}: #{Array(doc['rooms']).size} rooms, #{Array(doc['prototypes']).size} prototypes.\n" +
                      YamiMUD::Building::Workspace.diff(ctx.world.areas[key].to_h, doc).first(100).then { |l| l.empty? ? "(same as live)" : "Changes from live:\n#{l.join("\n")}" })
          when "diff"
            a = Integer(ctx.arg(2).to_s, exception: false) or ctx.usage!
            b = Integer(ctx.arg(3).to_s, exception: false)
            old = ws.revision_doc(key, a) or ctx.fail!("No revision #{a}.")
            new_doc = b ? (ws.revision_doc(key, b) || ctx.fail!("No revision #{b}.")) : area.to_h
            lines = YamiMUD::Building::Workspace.diff(old, new_doc)
            ctx.reply(lines.empty? ? "No differences." : lines.first(200).join("\n"))
          when "save"
            n = ws.checkpoint(key, by: account_name(ctx), message: ctx.argv.drop(2).join(" ").then { |m| m.empty? ? nil : m })
            ctx.reply("Saved revision #{n} of #{key}.")
          when "rollback"
            n = Integer(ctx.arg(2).to_s, exception: false) or ctx.usage!
            check_publish!(ctx, area)
            result = ws.rollback(key, n, by: account_name(ctx), force: ctx.arg(3)&.downcase == "force",
                                         fallback: ctx.world.room(ctx.engine.config["game.start_room"]))
            Log.audit("ROLLBACK #{key} to #{n} (revision #{result}) by #{account_name(ctx)}")
            ctx.reply("{green}#{key} rolled back to revision #{n} (recorded as revision #{result}).{x}")
          else ctx.usage!
          end
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def geo_revision_command(ctx, sub)
          ws = ctx.engine.workspace
          key = World::GEO_KEY
          live = ctx.world.geography
          case sub
          when "list"
            rows = ws.revisions(key).last(30).map { |r| [r["n"], r["at"].to_s[0, 16], r["by"], r["kind"], r["zones"], r["message"].to_s[0, 40]] }
            ctx.reply(rows.empty? ? "No geography revisions yet (any zone, terrain or global record change creates one)." :
                      Views.table(rows, %w[n at by kind zones message]))
          when "show"
            n = Integer(ctx.arg(2).to_s, exception: false) or ctx.usage!
            g = ws.geo_revision_geography(n) or ctx.fail!("No revision #{n}.")
            lines = YamiMUD::Building::GeographyDrafts.diff(live, g)
            ctx.reply("Revision #{n} of the geography: #{g.zones.size} zones, #{g.terrains.size} terrains.\n" +
                      (lines.empty? ? "(same as live)" : "Changes from live:\n#{lines.first(100).join("\n")}"))
          when "diff"
            a = Integer(ctx.arg(2).to_s, exception: false) or ctx.usage!
            b = Integer(ctx.arg(3).to_s, exception: false)
            old = ws.geo_revision_geography(a) or ctx.fail!("No revision #{a}.")
            new_geo = b ? (ws.geo_revision_geography(b) || ctx.fail!("No revision #{b}.")) : live
            lines = YamiMUD::Building::GeographyDrafts.diff(old, new_geo)
            ctx.reply(lines.empty? ? "No differences." : lines.first(200).join("\n"))
          when "save"
            n = ws.checkpoint_geo(by: account_name(ctx), message: ctx.argv.drop(2).join(" ").then { |m| m.empty? ? nil : m })
            ctx.reply("Saved revision #{n} of the geography.")
          when "rollback"
            n = Integer(ctx.arg(2).to_s, exception: false) or ctx.usage!
            g = ws.geo_revision_geography(n) or ctx.fail!("No revision #{n}.")
            check_geo_publish!(ctx, live, g)
            result = ws.rollback_geo(n, by: account_name(ctx), force: ctx.arg(3)&.downcase == "force")
            Log.audit("ROLLBACK geography to #{n} (revision #{result}) by #{account_name(ctx)}")
            ctx.reply("{green}The geography was rolled back to revision #{n} (recorded as revision #{result}).{x}")
          else ctx.usage!
          end
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        # ---------------------------------------------------------------------
        # templates, cloning, bulk

        TEMPLATE_KINDS = %w[room exit npc object area].freeze

        def template_command(ctx)
          geo = ctx.world.geography
          templates = (geo.records["template"] ||= {})
          sub = ctx.arg(0)&.downcase or ctx.usage!
          name = ctx.arg(1)&.downcase
          case sub
          when "list"
            rows = templates.sort.map { |n, t| [n, t["kind"], t["notes"].to_s[0, 40]] }
            ctx.reply(rows.empty? ? "No templates." : Views.table(rows, %w[name kind notes]))
          when "show"
            t = templates[name] or ctx.fail!("No template '#{name}'.")
            ctx.reply("#{name} (#{t['kind']}): #{JSON.generate(t['data'])[0, 1500]}")
          when "delete"
            templates.delete(name) or ctx.fail!("No template '#{name}'.")
            live_change(ctx).call
            ctx.reply("Template #{name} deleted.")
          when "save"
            kind = ctx.arg(2)&.downcase
            ctx.fail!("template save <name> <#{TEMPLATE_KINDS.join('|')}> [source]") unless name && TEMPLATE_KINDS.include?(kind)
            ctx.fail!("Template names are identifiers.") unless Attributes::ID.match?(name)
            data = template_data(ctx, kind, ctx.arg(3))
            templates[name] = Records.check("template", { "kind" => kind, "data" => data })
            live_change(ctx).call
            ctx.reply("Template #{name} (#{kind}) saved.")
          when "apply"
            t = templates[name] or ctx.fail!("No template '#{name}'.")
            ctx.reply(apply_template(ctx, t["kind"], t["data"], ctx.arg(2)))
          else ctx.usage!
          end
        end

        def template_data(ctx, kind, source)
          area_key = current_area_key(ctx)
          case kind
          when "room"
            s = scope(ctx, source ? ID.qualify(source, area_key).split(":").first : area_key)
            r = s.area.rooms[source ? ID.qualify(source, area_key) : ctx.room&.id.to_s] or ctx.fail!("No such room.")
            { "name" => r.name, "description" => r.description, "flags" => r.flags.to_a.sort, "attrs" => r.attrs, "props" => r.props }
          when "exit"
            s = scope(ctx, area_key)
            ex = s.area.rooms[ctx.room&.id.to_s]&.get_exit(Directions.normalize(source.to_s)) or ctx.fail!("template save <name> exit <dir>")
            ex.to_h.except("direction", "to", "expires_at", "damage")
          when "npc", "object"
            ref = ID.qualify(source.to_s, area_key)
            proto = scope(ctx, ref.split(":").first).find_proto(ref) or ctx.fail!("No prototype #{ref}.")
            proto.data
          when "area"
            a = scope(ctx, source || area_key).area
            { "env" => a.env, "rules" => a.rules, "restrictions" => a.restrictions, "reset_interval" => a.reset_interval }
          end
        end

        def apply_template(ctx, kind, data, target)
          area_key = current_area_key(ctx)
          case kind
          when "room"
            s = scope(ctx, target ? ID.qualify(target, area_key).split(":").first : area_key)
            r = s.area.rooms[target ? ID.qualify(target, area_key) : ctx.room&.id.to_s] or ctx.fail!("No such room.")
            r.name = data["name"] if data["name"]
            r.description = data["description"].to_s
            r.replace_flags(data["flags"] || [])
            r.load_attrs(data["attrs"] || {})
            r.replace_props(data["props"] || {})
            s.changed!(r)
            "Template applied to room #{r.id}."
          when "exit"
            s = scope(ctx, area_key)
            host = s.area.rooms[here_id(ctx).to_s]
            ex = host&.get_exit(Directions.normalize(target.to_s)) or ctx.fail!("template apply <name> <dir>")
            fresh = Exit.from_h(data.merge("direction" => ex.direction, "to" => ex.to))
            host.add_exit(fresh)
            s.changed!(host)
            "Template applied to exit #{ex.direction}."
          when "npc", "object"
            target or ctx.fail!("template apply <name> <new prototype key>")
            ref = ID.qualify(target.downcase, area_key)
            s = scope(ctx, ref.split(":").first)
            proto = s.create_prototype(ref.split(":", 2).last, kind == "npc" ? "npc" : "item", data)
            "Prototype #{proto.id} created from the template."
          when "area"
            s = scope(ctx, target || area_key)
            s.area.replace_env(data["env"] || {})
            s.area.replace_rules(data["rules"] || {})
            s.area.replace_restrictions(data["restrictions"] || [])
            s.area.reset_interval = data["reset_interval"] if data["reset_interval"]
            s.changed!(:meta)
            "Template applied to area #{s.area.key}."
          end
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def clone_command(ctx)
          kind = ctx.arg(0)&.downcase
          src = ctx.arg(1)&.downcase or ctx.usage!
          area_key = current_area_key(ctx)
          case kind
          when "room"
            ref = ID.qualify(src, area_key)
            source = ctx.world.room(ref) || ctx.engine.workspace.draft(ref.split(":").first)&.area&.rooms&.[](ref) or ctx.fail!("No room #{ref}.")
            new_ref = ctx.arg(2) && ctx.arg(2) != "exits" ? ID.qualify(ctx.arg(2).downcase, area_key) : nil
            s = scope(ctx, new_ref ? new_ref.split(":").first : area_key)
            room = s.create_room(new_ref ? new_ref.split(":", 2).last : "", source.name, description: source.description)
            room.replace_flags(source.flags.to_a)
            room.load_attrs(source.attrs)
            room.replace_props(source.props)
            source.exits.each_value { |ex| room.add_exit(Exit.from_h(ex.to_h)) } if ctx.argv.include?("exits")
            s.changed!(room)
            ctx.reply("Cloned #{ref} as #{room.id} in #{s.label}.")
          when "proto"
            ref = ID.qualify(src, area_key)
            proto = scope(ctx, ref.split(":").first).find_proto(ref) or ctx.fail!("No prototype #{ref}.")
            new_ref = ctx.arg(2) ? ID.qualify(ctx.arg(2).downcase, area_key) : nil
            s = scope(ctx, new_ref ? new_ref.split(":").first : area_key)
            copy = s.create_prototype(new_ref ? new_ref.split(":", 2).last : "", proto.kind, JSON.parse(JSON.generate(proto.data)))
            ctx.reply("Cloned #{ref} as #{copy.id} in #{s.label}.")
          when "area"
            new_key = ctx.arg(2)&.downcase or ctx.fail!("clone area <source> <new key>")
            source = ctx.world.areas[src] or ctx.fail!("No area #{src}.")
            check_build!(ctx, source)
            ctx.fail!("Area #{new_key} already exists.") if ctx.world.areas.key?(new_key)
            ctx.require!("admin") unless source.parent && ctx.world.can_build_zone?(ctx.account, ctx.world.geography[source.parent])
            area = World::Publishing.detached_area(rekey_area(source.to_h, src, new_key))
            area.name = "#{source.name} (copy)"
            ctx.engine.workspace.adopt(area, by: account_name(ctx), origin: "clone")
            ctx.session.draft_area = new_key if ctx.session
            ctx.reply("Cloned #{src} into a draft of #{new_key} (#{area.rooms.size} rooms). Review and 'draft publish' it.")
          else ctx.usage!
          end
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        # Rewrites every "old:" id in an area document to "new:".
        def rekey_area(doc, old, new)
          json = JSON.generate(doc.merge("key" => new))
          JSON.parse(json.gsub("\"#{old}:", "\"#{new}:"))
        end

        # generate <type> preview k=v...  |  generate <type> <key> [name] k=v...
        def generate_command(ctx)
          type = ctx.arg(0)&.downcase or ctx.usage!
          words = ctx.argv.drop(1)
          params = {}
          words = words.reject { |w| w.include?("=") && (params[w.split("=", 2).first.downcase] = w.split("=", 2).last) }
          seed = Integer(params.delete("seed") || "1", exception: false) or ctx.fail!("seed must be a whole number")
          target = words.shift&.downcase or ctx.usage!
          preview = target == "preview"
          key = preview ? "preview" : target
          name = words.join(" ")
          name = nil if name.empty?
          area = Generation.generate(type, key: key, name: name, seed: seed, params: params, content: ctx.engine.content)
          map = YamiMUD::Mapping::Renderer.new(ctx.world, places: ctx.engine.mapping).area_map(area)
          stats = "#{area.rooms.size} rooms, #{area.rooms.values.sum { |r| r.exits.size }} exits, seed #{seed}"
          return ctx.reply("#{map}\n#{stats}. (preview only: nothing was created)") if preview

          ctx.fail!("Area #{key} already exists; generate into a new key.") if ctx.world.areas.key?(key)
          zone = params["zone"] || params["in"]
          if zone
            z = ctx.world.geography[zone] or ctx.fail!("No zone '#{zone}'.")
            ctx.fail!("You cannot build in zone #{zone}.") unless ctx.world.can_build_zone?(ctx.account, z)
            area.parent = zone
          else
            ctx.require!("admin")
          end
          area.builders.replace([account_name(ctx)])
          ctx.engine.workspace.adopt(area, by: account_name(ctx), origin: "generated")
          ctx.session.draft_area = key if ctx.session
          ctx.reply("Generated a draft of #{key}: #{stats}.\nReview: draft map, draft validate, redit <room> (draft mode), then draft publish.")
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def bulk_command(ctx)
          argv = ctx.argv.dup
          area_key = argv.first&.downcase != "where" ? argv.shift&.downcase : current_area_key(ctx)
          ctx.usage! unless argv.shift&.downcase == "where"
          filter = argv.shift or ctx.usage!
          ctx.usage! unless argv.shift&.downcase == "set"
          field_name = argv.shift&.downcase or ctx.usage!
          value = argv.join(" ")
          s = scope(ctx, area_key)
          field = YamiMUD::Building::Forms.room.find { |f| f.name == field_name } or
            ctx.fail!("No room field '#{field_name}'.")
          match = bulk_filter(ctx, filter)
          rooms = s.area.rooms.values.select { |r| match.(r) }
          ec = EditContext.new(ctx, s)
          begin
            rooms.each { |r| field.set.(r, value, ec) }
          rescue ValidationError => e
            ctx.fail!(e.message)
          end
          unless rooms.empty?
            rooms.each { |r| s.area.room_changed(r) }
            s.changed!(:meta)
          end
          ctx.reply("#{field_name} set on #{rooms.size} room(s) in #{s.label}.")
        end

        def bulk_filter(ctx, spec)
          case spec
          when "all" then ->(_r) { true }
          when /\Aterrain=(\w+)\z/ then ->(r) { (r.attrs["terrain"] || "") == Regexp.last_match(1) }
          when /\Aflag=(\w+)\z/ then f = Regexp.last_match(1); ->(r) { r.flag?(f) }
          when /\Aname~(.+)\z/ then t = Regexp.last_match(1).downcase; ->(r) { r.name.downcase.include?(t) }
          when /\Aattr:(\w+)=(.*)\z/ then k, v = Regexp.last_match(1), Regexp.last_match(2); ->(r) { r.attrs[k].to_s == v }
          else ctx.fail!("Filters: all, terrain=x, flag=x, name~text, attr:key=value")
          end
        end
      end
    end
  end
end
