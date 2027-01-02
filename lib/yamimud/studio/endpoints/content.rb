# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      WB = Commands::Builtin::WorldBuilding unless const_defined?(:WB, false)
      # Records (shops, quests, factions, events, dialogues, condition
      # types, templates), quest chains and their checks, dialogue graphs
      # and previews, mechanism graphs and previews, and read-only listings
      # of content-pack definitions.
      module Content
        ROUTES = [
          ["GET", "/api/records", :records], ["GET", "/api/record", :record_info],
          ["POST", "/api/record/create", :record_create, true], ["POST", "/api/record/set", :record_set, true],
          ["POST", "/api/record/delete", :record_delete, true],
          ["GET", "/api/quests/check", :quests_check], ["GET", "/api/dialogue/check", :dialogue_check],
          ["POST", "/api/dialogue/preview", :dialogue_preview], ["GET", "/api/mechanisms", :mechanisms],
          ["POST", "/api/mechanism/preview", :mechanism_preview], ["GET", "/api/content", :content_defs],
          ["GET", "/api/content/names", :content_names]
        ].freeze

        # Record containers the builder may read: [where, records hash].
        def record_sources(ctx)
          geo = ws.geo_draft&.geo || world.geography
          out = []
          out << ["global", geo.records] if ctx.can?("admin") || ctx.can?("build")
          geo.zones.each_value { |z| out << ["zone:#{z.key}", z.records] if ctx.can?("admin") || zone_visible?(ctx, z, geo) }
          working_areas(ctx).each { |a| out << [a.key, a.records] }
          out
        end

        def records(ctx, p)
          type = p["type"].to_s
          q = p["q"].to_s.downcase
          rows = []
          record_sources(ctx).each do |where, recs|
            next if p["where"] && p["where"] != where

            recs.each do |t, list|
              next unless type.empty? || t == type
              next unless list.is_a?(Hash)

              list.each do |id, rec|
                next unless record_readable?(ctx, t, id, rec)

                name = rec.is_a?(Hash) ? (rec["name"] || id).to_s : id
                rows << { "type" => t, "id" => id, "where" => where, "name" => name } if q.empty? || name.downcase.include?(q) || id.include?(q)
              end
            end
          end
          out = page(p, rows.sort_by { |r| [r["type"], r["where"], r["id"]] }, default: 200)
          out["types"] = Records.types.keys
          out
        end

        def where!(p)
          w = str(p, "where").downcase
          raise BadRequest, "where is global, zone:<key> or an area key" unless w == "global" || w.match?(/\Azone:[a-z][a-z0-9_]*\z/) || ID.key?(w)

          w
        end

        # The record container for an edit: an area's draft, or the
        # geography draft for zone and global records.
        def record_target(ctx, p, type)
          where = where!(p)
          if where == "global" || where.start_with?("zone:")
            # Authorize before a geography draft is started on the builder's behalf.
            if where == "global"
              raise PermissionDenied, "global records need admin" unless ctx.can?("admin")
            else
              g = ws.geo_draft&.geo || world.geography
              zone = g[where.split(":", 2).last] or raise NotFound, "no zone #{where}"
              raise PermissionDenied, "zone #{zone.key}" unless world.can_build_zone?(ctx.account, zone, g)
            end
            geo_scope(ctx)
            container, label, on_change = WB.record_container(ctx, where, type)
            [container, label, on_change, YamiMUD::World::GEO_KEY, [[:geo]]]
          else
            draft_scope(ctx, where)
            container, label, on_change = WB.record_container(ctx, where, type)
            [container, label, -> { on_change.call }, where, [[:meta]]]
          end
        end

        def type!(p)
          t = str(p, "type").downcase
          raise BadRequest, "unknown record type #{t}" unless Records.type?(t)

          t
        end

        def record_info(ctx, p)
          type = type!(p)
          where = where!(p)
          id = str(p, "id").downcase
          src = record_sources(ctx).find { |w, _| w == where } or raise PermissionDenied, where
          rec = src[1].dig(type, id) or raise NotFound, "no #{type} #{id} in #{where}"
          raise NotFound, "no #{type} #{id} in #{where}" unless record_readable?(ctx, type, id, rec) # (as if it weren't there)
          holder = { data: rec }
          target = Struct.new(:fields, :object).new(Building::Forms.record(type), holder)
          { "type" => type, "id" => id, "where" => where, "data" => rec, "fields" => fields(target),
            "etag" => etag(JSON.generate(rec)) }
        end

        # Records a role may read (1.0.0): help files are what the game
        # would show that role (Presentation::Help), with the stricter of
        # the record's own permission, the entry in force and the command
        # of that name; every other record, as before.
        def record_readable?(ctx, type, id, rec)
          YamiMUD::Presentation::Help.record_readable?(@engine, ->(cap) { ctx.can?(cap) }, type, id, rec)
        end

        # (writing returns the record: the same rule, before anything changes)
        def record_writable!(ctx, type, id, p)
          src = record_sources(ctx).find { |w, _| w == p["where"].to_s }
          rec = src && src[1].dig(type, id)
          ok = record_readable?(ctx, type, id, rec) && record_readable?(ctx, type, id, p["data"].is_a?(Hash) ? p["data"] : nil)
          raise PermissionDenied, "#{type} #{id}" unless ok
        end

        def record_create(ctx, p)
          type = type!(p)
          id = str(p, "id").downcase
          record_writable!(ctx, type, id, p)
          raise BadRequest, "record ids are identifiers" unless Attributes::ID.match?(id)

          container, _label, on_change, key, parts = record_target(ctx, p, type)
          raise ValidationError, "#{type} #{id} already exists" if container.dig(type, id)

          change(ctx, key, "create #{type} #{id}", parts) do
            (container[type] ||= {})[id] = p["data"].is_a?(Hash) ? Records.check(type, p["data"]) : {}
            on_change.call
          end
          record_info(ctx, p)
        end

        def record_set(ctx, p)
          type = type!(p)
          id = str(p, "id").downcase
          record_writable!(ctx, type, id, p)
          container, label, on_change, key, parts = record_target(ctx, p, type)
          recs = container[type] or raise NotFound, "no #{type} #{id}"
          raise NotFound, "no #{type} #{id}" unless recs.key?(id)
          if p["etag"] && !p["etag"].to_s.empty? && etag(JSON.generate(recs[id])) != p["etag"]
            raise Conflict.new("#{type} #{id} was changed by someone else", { "etag" => etag(JSON.generate(recs[id])) })
          end

          change(ctx, key, "#{type} #{id} in #{label}", parts) do
            if p["data"].is_a?(Hash)
              recs[id] = Records.check(type, p["data"])
            else
              holder = { data: recs[id] }
              target = WB::Target.new(title: id, object: holder, fields: Building::Forms.record(type), scope: nil,
                                      on_change: -> { recs[id] = holder[:data] })
              set_field(ctx, target, str(p, "field"), p["value"])
            end
            on_change.call
          end
          record_info(ctx, p)
        end

        def record_delete(ctx, p)
          type = type!(p)
          id = str(p, "id").downcase
          record_writable!(ctx, type, id, p)
          container, _label, on_change, key, parts = record_target(ctx, p, type)
          change(ctx, key, "delete #{type} #{id}", parts) do
            container[type]&.delete(id) or raise NotFound, "no #{type} #{id}"
            on_change.call
          end
          { "deleted" => id }
        end

        # -- quests ------------------------------------------------------------------------------

        # Quest chains as the builder will publish them (drafts included),
        # with every reference checked: unknown quests, rooms, prototypes
        # and factions, impossible standings, and requirement cycles (a
        # quest that, through its prerequisites, requires itself can never
        # be accepted).
        def quests_check(ctx, _p)
          quests = {}
          factions = {}
          record_sources(ctx).each do |where, recs|
            (recs["quest"] || {}).each { |id, r| quests[where.include?(":") || where == "global" ? id : "#{where}:#{id}"] = [where, id, r] }
            (recs["faction"] || {}).each_key { |id| factions[id] = true }
          end
          (@engine.gameplay&.index&.all("faction") || []).each { |f| factions[f.id] = true }
          resolve = lambda do |ref|
            return ref if quests.key?(ref)

            matches = quests.keys.select { |k| k.split(":").last == ref }
            matches.size == 1 ? matches.first : nil
          end
          problems = []
          edges = []
          quests.each do |key, (where, _id, r)|
            Array(r["requires"]).each do |req|
              rq = Gameplay::Rules.requirement(req)
              case rq.kind
              when "quest"
                target = resolve.(rq.ref)
                target ? edges << [target, key] : problems << { "quest" => key, "severity" => "error", "problem" => "requires unknown quest #{rq.ref}" }
              when "when" # a combined condition: any of its quests may do
                condition_parts(req).grep(/\Aquest:/).each do |part|
                  id = part.delete_prefix("quest:")
                  problems << { "quest" => key, "severity" => "error", "problem" => "asks for unknown quest #{id}" } unless resolve.(id)
                end
              when "faction"
                problems << { "quest" => key, "severity" => "warning", "problem" => "unknown faction #{rq.ref}" } unless factions[rq.ref]
                impossible = (rq.op.start_with?(">") && rq.value > Character::REPUTATION_LIMIT) || (rq.op.start_with?("<") && rq.value < -Character::REPUTATION_LIMIT)
                problems << { "quest" => key, "severity" => "error", "problem" => "standing #{rq.op} #{rq.value} can never be reached" } if impossible
              end
            rescue ValidationError => e
              problems << { "quest" => key, "severity" => "error", "problem" => e.message }
            end
            Array(r["objectives"]).each do |text|
              o = Gameplay::Rules.objective(text)
              ok = case o.kind
                   when "visit" then room_exists?(o.ref)
                   when "talk", "collect", "deliver" then proto_exists?(o.ref)
                   else true
                   end
              problems << { "quest" => key, "severity" => "error", "problem" => "#{text}: #{o.ref} does not exist" } unless ok
            rescue ValidationError => e
              problems << { "quest" => key, "severity" => "error", "problem" => e.message }
            end
            problems << { "quest" => key, "severity" => "error", "problem" => "giver #{r['giver']} does not exist" } if r["giver"] && !proto_exists?(r["giver"])
            Array(r.dig("rewards", "items")).each do |it|
              problems << { "quest" => key, "severity" => "error", "problem" => "reward #{it} does not exist" } unless proto_exists?(it)
            end
            problems << { "quest" => key, "severity" => "warning", "problem" => "no objectives: completes at once" } if Array(r["objectives"]).empty?
            _ = where
          end
          cycle_members(quests.keys, edges).each do |k|
            problems << { "quest" => k, "severity" => "error", "problem" => "part of a requirement cycle: can never be accepted" }
          end
          { "quests" => quests.map { |k, (w, id, r)| { "key" => k, "id" => id, "where" => w, "name" => r["name"] || id, "giver" => r["giver"], "repeatable" => r["repeatable"] ? true : false } },
            "edges" => edges.map { |a, b| { "from" => a, "to" => b } }, "problems" => problems }
        end

        # Nodes on a cycle (iterative Tarjan).
        def cycle_members(nodes, edges)
          adj = Hash.new { |h, k| h[k] = [] }
          edges.each { |a, b| adj[a] << b }
          index = {}
          low = {}
          stack = []
          on = {}
          out = []
          i = 0
          nodes.each do |start|
            next if index.key?(start)

            work = [[start, 0]]
            until work.empty?
              v, pi = work.last
              if pi.zero? && !index.key?(v)
                index[v] = low[v] = i
                i += 1
                stack << v
                on[v] = true
              end
              if pi < adj[v].size
                work.last[1] += 1
                w = adj[v][pi]
                if !index.key?(w)
                  work << [w, 0]
                elsif on[w]
                  low[v] = [low[v], index[w]].min
                end
              else
                work.pop
                low[work.last[0]] = [low[work.last[0]], low[v]].min unless work.empty?
                next unless low[v] == index[v]

                comp = []
                loop do
                  w = stack.pop
                  on.delete(w)
                  comp << w
                  break if w == v
                end
                out.concat(comp) if comp.size > 1 || adj[v].include?(v)
              end
            end
          end
          out
        end

        def room_exists?(ref) = !world.room(ref).nil? || ws.draft(ref.split(":").first)&.area&.rooms&.key?(ref)
        def proto_exists?(ref) = !world.prototype(ref).nil? || ws.draft(ref.split(":").first)&.area&.prototypes&.key?(ref)

        # "item:a:card and flag:x" -> ["item:a:card", "flag:x"]; anything else as it is.
        def condition_parts(text)
          return [text] unless Conditions::Expression.compound?(text.delete_prefix("!"))

          out = []
          Conditions::Expression.each_term(Conditions::Expression.parse(text)) { |t| out << Conditions::Expression.term(t) if t[0] == "is" }
          out
        rescue ValidationError
          [] # (said where the whole of it is checked)
        end

        # -- dialogue -------------------------------------------------------------------------------

        def dialogue_data(ctx, p)
          return p["data"] if p["data"].is_a?(Hash)

          id = str(p, "id").downcase
          where = (p["where"] || "global").to_s
          src = record_sources(ctx).find { |w, _| w == where }
          rec = src && src[1].dig("dialogue", id)
          rec ||= @engine.gameplay&.dialogue&.get(id) # content-pack dialogues (read-only)
          rec or raise NotFound, "no dialogue #{id}"
        end

        # Nodes and links for the graph view, nodes no path reaches, and
        # references to quests, items and nodes that do not exist.
        def dialogue_check(ctx, p)
          d = dialogue_data(ctx, p)
          nodes = d["nodes"] || {}
          start = d["start"] || nodes.keys.first
          edges = []
          problems = []
          nodes.each do |name, n|
            Array(n["redirect"]).each { |r| edges << { "from" => name, "to" => r["to"], "kind" => "redirect", "if" => r["if"] } }
            edges << { "from" => name, "to" => n["next"], "kind" => "next" } if n["next"]
            Array(n["choices"]).each_with_index { |c, i| edges << { "from" => name, "to" => c["to"] || "end", "kind" => "choice", "index" => i, "text" => c["text"], "if" => c["if"], "do" => c["do"] } }
            Array(n["do"]).grep(/\Agoto:/).each { |g| edges << { "from" => name, "to" => g.split(":", 2).last, "kind" => "goto" } }
          end
          edges.each do |e|
            problems << { "node" => e["from"], "problem" => "leads to unknown node #{e['to']}" } unless e["to"] == "end" || nodes.key?(e["to"])
          end
          seen = {}
          queue = [start]
          until queue.empty?
            nname = queue.shift
            next if nname.nil? || seen[nname] || !nodes.key?(nname)

            seen[nname] = true
            edges.each { |e| queue << e["to"] if e["from"] == nname }
          end
          (nodes.keys - seen.keys).each { |nname| problems << { "node" => nname, "problem" => "no path from #{start} reaches it" } }
          nodes.each do |nname, n|
            refs = (Array(n["do"]) + Array(n["choices"]).flat_map { |c| Array(c["do"]) + Array(c["if"]) } + Array(n["redirect"]).flat_map { |r| Array(r["if"]) })
            refs.grep(String).flat_map { |r| condition_parts(r) }.each do |r|
              kind, val = r.delete_prefix("!").split(":", 2)
              case kind
              when "give", "take", "item" then problems << { "node" => nname, "problem" => "#{r}: no such prototype" } unless proto_exists?(val.to_s.split(/[<>=]/, 2).first.to_s)
              when "accept", "complete", "quest", "quest_active", "quest_available"
                known = @engine.gameplay&.quests&.get(val) || record_sources(ctx).any? { |where, recs| recs.dig("quest", val.to_s.delete_prefix("#{where}:")) }
                problems << { "node" => nname, "problem" => "#{r}: no such quest" } unless known
              end
            end
          end
          begin
            Gameplay::Dialogue.check!(d.merge("start" => start))
          rescue ValidationError => e
            problems << { "node" => nil, "problem" => e.message }
          end
          { "start" => start, "nodes" => nodes.keys, "edges" => edges, "problems" => problems, "layout" => d["layout"] || {} }
        end

        # Plays a dialogue against a pretend player, with no effect on the
        # world: which text shows, which choices are offered (and why the
        # others are hidden), and what each effect would do.
        def dialogue_preview(ctx, p)
          d = dialogue_data(ctx, p)
          Preview.new(@engine, d, p["state"].is_a?(Hash) ? p["state"] : {}).run(p["node"], Array(p["path"]).map(&:to_i))
        end

        # -- mechanisms ------------------------------------------------------------------------------

        # Mechanism prototypes in what the builder can see, and the links
        # between them (signals to channels, exits and conditions).
        def mechanisms(ctx, p)
          only = p["area"]&.downcase
          nodes = []
          links = []
          working_areas(ctx).each do |a|
            next if only && a.key != only

            a.prototypes.each_value do |pr|
              spec = mech_spec_of(pr) or next
              nodes << { "id" => pr.id, "name" => pr.name, "area" => a.key, "states" => spec["states"], "channel" => spec["channel"],
                         "listen" => spec["listen"], "actions" => spec["actions"]&.keys, "durability" => spec["durability"],
                         "furniture" => !spec["furniture"].nil?, "spec" => spec.except("definition") }
            end
          end
          by_channel = nodes.group_by { |n| n["channel"] }
          nodes.each do |n|
            (n["spec"]["effects"] || {}).each do |state, effects|
              effects.each do |e|
                if e["signal"]
                  Array(by_channel[e["signal"]]).each { |t| links << { "from" => n["id"], "to" => t["id"], "state" => state, "signal" => e["signal"], "value" => e["value"] } }
                elsif e["exit"]
                  links << { "from" => n["id"], "exit" => e["exit"], "do" => e["do"], "state" => state }
                elsif e["condition"] || e["clear"]
                  links << { "from" => n["id"], "condition" => e["name"], "scope" => e["condition"] || e["clear"], "set" => !e["condition"].nil?, "state" => state }
                end
              end
            end
          end
          { "mechanisms" => nodes.first(1000), "links" => links.first(5000) }
        end

        def mech_spec_of(proto)
          raw = proto["mechanism"]
          return raw if raw.is_a?(Hash)
          return nil unless raw

          d = @engine.content.get(:mechanism, raw)
          d && @engine.interactions.content_spec("mechanism", d)
        end

        # What happens when an action is taken in a state: the new state,
        # its effects, and the chain through linked mechanisms (by channel),
        # simulated on the definitions only.
        def mechanism_preview(ctx, p)
          spec = if p["spec"].is_a?(Hash)
                   Interact::Specs.mechanism(p["spec"])
                 else
                   id = ref!(p)
                   area = view_area(ctx, id.split(":").first)
                   area = ws.draft(area.key)&.area || area
                   mech_spec_of(area.prototypes[id] || raise(NotFound, "no prototype #{id}")) or raise ValidationError, "#{id} is not a mechanism"
                 end
          state = (p["state"] || spec["initial"]).to_s
          verb = str(p, "verb")
          action = spec["actions"][verb] or return { "result" => "no action #{verb}", "steps" => [] }
          return { "result" => "nothing happens: #{verb} works from #{action['from'].join(', ')}", "steps" => [] } if !action["from"].empty? && !action["from"].include?(state)

          to = action["to"] || state
          steps = [{ "object" => p["id"] || "(this)", "from" => state, "to" => to, "requires" => action["requires"], "message" => action["message"] }]
          channels = Hash.new { |h, k| h[k] = [] }
          working_areas(ctx).each { |a| a.prototypes.each_value { |pr| (s = mech_spec_of(pr)) && s["channel"] && channels[s["channel"]] << [pr.id, s] } }
          walk = lambda do |sp, st, depth|
            Array(sp.dig("effects", st)).each do |e|
              steps << { "effect" => e, "depth" => depth }
              next unless e["signal"] && depth < Interact::System::MAX_SIGNAL_DEPTH

              channels[e["signal"]].each do |oid, os|
                target = os.dig("listen", e["value"].to_s) || (os["states"].include?(e["value"].to_s) ? e["value"].to_s : nil)
                next unless target

                steps << { "object" => oid, "to" => target, "via" => e["signal"], "depth" => depth + 1 }
                walk.(os, target, depth + 1)
              end
            end
          end
          walk.(spec, to, 0) if to != state
          { "result" => to == state ? "state stays #{state}" : "#{state} → #{to}", "steps" => steps.first(200) }
        end

        # -- content-pack definitions (read-only) ------------------------------------------------------

        CONTENT_KINDS = %w[personality need occupation activity dialogue mechanism resource condition_type calendar climate
                           terrain world_action record_type behavior].freeze

        def content_defs(_ctx, p)
          kind = str(p, "kind")
          raise BadRequest, "kind is one of #{CONTENT_KINDS.join(', ')}" unless CONTENT_KINDS.include?(kind)

          { "kind" => kind, "definitions" => @engine.content.all(kind.to_sym).map do |d|
            { "id" => d.id.to_s, "pack" => d.pack, "attributes" => json_safe(d.attributes), "hooks" => d.hooks.keys.map(&:to_s) }
          end }
        end

        # Names several content packs define (Content::Names): a
        # warning where no place tells them apart, a note where each pack's
        # areas do.
        def content_names(_ctx, _p)
          list = YamiMUD::Content::Names.ambiguities(@engine)
          { "names" => list.map do |c|
            { "kind" => c[:kind], "name" => c[:name], "severity" => c[:contextual] ? "note" : "warning",
              "definitions" => c[:entries].map { |pack, id| { "pack" => pack, "id" => id, "namespaced" => "#{pack}:#{id}" } },
              "message" => YamiMUD::Content::Names.describe(c) }
          end }
        end

        def json_safe(v)
          case v
          when Hash then v.to_h { |k, x| [k.to_s, json_safe(x)] }
          when Array then v.map { |x| json_safe(x) }
          when String, Integer, Float, true, false, nil then v
          when Symbol then v.to_s
          else "(code)"
          end
        end
      end
    end
  end
end
