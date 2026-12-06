# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Resource Designer.
      #
      # Definitions are global records (rpg_resource, regen_policy), edited
      # with the record endpoints like any other global record: they go to
      # the geography draft and are validated, published, revised and
      # rolled back with it (admins). NPC prototype resources are the
      # prototype field "resources" (area drafts). The endpoints here show
      # what is in force and what the draft would make of it, simulate a
      # resource over time, and inspect a live entity's resources, which
      # authorized builders may change (audited transactions). Admins may
      # also inspect and change players who are not in the game (their save
      # file, under a lock: RPG::Offline).
      module Resources
        ROUTES = [
          ["GET", "/api/resources/defs", :resources_defs], ["GET", "/api/resources/entity", :resources_entity],
          ["POST", "/api/resources/simulate", :resources_simulate], ["POST", "/api/resources/entity", :resources_change, true]
        ].freeze

        def resources_defs(ctx, _p)
          d = rpg.defs
          out = { "enabled" => rpg.resources?, "pack_enabled" => rpg.pack_enabled?, "can_edit" => ctx.can?("admin"),
                  "live" => res_defs_h(d), "capacity_policies" => RPG::CAPACITY_POLICIES,
                  "modifier_targets" => RPG::MODIFIER_TARGETS - ["stat"], "ops" => RPG::OPS,
                  "record_types" => RPG::RECORD_TYPES.slice("rpg_resource", "regen_policy").transform_values { |f| f.transform_values(&:to_s) } }
          if (draft = ws.geo_draft)
            reg = RPG::Registry.build(rpg.flat_ops, draft.geo.records)
            out["draft"] = res_defs_h(reg).merge("new_problems" => rpg.check_records(draft.geo.records))
          end
          out
        end

        def res_defs_h(reg)
          h = reg.to_h
          { "resources" => h["resources"], "regen_policies" => h["regen_policies"], "version" => reg.version,
            "problems" => h["problems"].select { |x| x.start_with?("rpg_resource", "regen_policy") } }
        end

        # A live NPC or online player, or (admins, "offline": a name) a
        # player who is not in the game. Returns [entity, offline name].
        def rpg_target!(ctx, p)
          ref = str(p, "id")
          e = world.find(ref) || world.character(ref.capitalize) || world.players.find { |c| c.name.casecmp?(ref) }
          if e.nil? && @engine.players.exists?(ref.downcase)
            raise PermissionDenied, "players who are not in the game (admins)" unless ctx.can?("admin")

            return [nil, ref.downcase]
          end
          raise NotFound, "no NPC or player #{ref}" unless e.is_a?(Mobile) || e.is_a?(Character)

          if e.is_a?(Character)
            raise PermissionDenied, "players' resources (admins)" unless ctx.can?("admin")
          else
            area = e.room&.area
            raise PermissionDenied, "that NPC's area" unless area && area_visible?(ctx, area)
          end
          [e, nil]
        end

        def resources_entity(ctx, p)
          raise ValidationError, "no resources are defined" unless rpg.resources?

          e, offline = rpg_target!(ctx, p)
          e = @engine.offline.inspect_character(offline) if offline
          resource_view(e, offline: !offline.nil?)
        end

        def resource_view(e, offline: false)
          b = rpg.block(e)
          out = { "id" => e.is_a?(Character) ? e.name : e.id, "name" => e.name, "kind" => e.kind, "offline" => offline,
                  "proto" => e.respond_to?(:proto_id) ? e.proto_id : nil, "has_resources" => !(b.nil? || b.resource_ids.empty?) }
          return out unless out["has_resources"]

          t = rpg.now
          out.merge("resources" => b.resource_ids.map { |id| b.resource_row(id, now: t) }, "omitted" => b.resource_omitted,
                    "flags" => rpg.resource_flags(e), "defaults" => e.respond_to?(:proto_id) && e.proto_id ? rpg.prototype_resources(e.proto_id) : nil,
                    "definitions_version" => rpg.defs.version)
        end

        # One audited transaction:
        #   {"id": "n-1", "changes": [{"op": "set", "resource": "health", "value": 40},
        #                             {"op": "apply", "modifier": {"resource": "health", "target": "max", "op": "add", "value": 50}}]}
        # ops: set consume restore max progress reserve release commit apply remove reset omit give
        def resources_change(ctx, p)
          raise ValidationError, "no resources are defined" unless rpg.resources?

          e, offline = rpg_target!(ctx, p)
          changes = p["changes"]
          raise BadRequest, "changes must be a non-empty list" unless changes.is_a?(Array) && !changes.empty?
          raise ValidationError, "at most 50 changes at once" if changes.size > 50

          by = "#{ctx.account.name} (studio)"
          apply = lambda do |target|
            rpg.transaction(target, by: by) { |tx| changes.each_with_index { |c, i| resource_change(ctx, tx, c, i) } }
          end
          return resource_view(e.tap { |x| apply.(x) }) unless offline

          offline_edit(offline, by) do |char|
            apply.(char)
            resource_view(char, offline: true)
          end
        end

        def resource_change(ctx, tx, c, i)
          raise BadRequest, "change #{i + 1} must be an object" unless c.is_a?(Hash)

          r = c["resource"]
          case c["op"]
          when "set" then tx.set_resource(r, c["value"])
          when "consume" then tx.consume(r, c["value"], partial: c["partial"] == true)
          when "restore" then tx.restore(r, c["value"])
          when "max" then tx.modify_max(r, base: c["value"].nil? ? false : c["value"])
          when "progress" then tx.modify_max(r, progression: c["value"])
          when "reserve" then tx.reserve(r, c["value"], token: c["token"], ttl: c["ttl"])
          when "release" then tx.release(r, c["token"])
          when "commit" then tx.commit_reservation(r, c["token"], c["value"])
          when "apply"
            spec = (c["modifier"] || {}).to_h
            raise ValidationError, "a resource modifier's target is max, regen or decay" unless (RPG::MODIFIER_TARGETS - ["stat"]).include?(spec["target"].to_s)

            spec["source"] ||= "studio:#{ctx.account.name.downcase}"
            spec["category"] ||= "admin"
            tx.apply(spec)
          when "remove" then tx.remove(c["modifier_id"].to_s)
          when "reset" then tx.reset_resource(r)
          when "omit" then tx.omit_resource(r, true)
          when "give" then tx.omit_resource(r, false)
          else raise BadRequest, "change #{i + 1}: unknown op #{c['op'].inspect}"
          end
        rescue ValidationError => e
          raise ValidationError, "change #{i + 1}: #{e.message}"
        end

        # Writes a saved character (RPG::Offline); the response comes when
        # the file is written.
        def offline_edit(name, by)
          state = { done: false, error: nil, responder: nil }
          reply = lambda do
            r = state[:responder]
            next unless r && state[:done]

            state[:error] ? r.(503, { "error" => "not saved: #{state[:error].message}" }) : r.(200, state[:view])
          end
          # Loads, changes and checks now (errors are this request's errors);
          # the answer goes out once the save file is written.
          state[:view] = @engine.offline.edit(name, by: by, on_done: lambda do |err, _|
            state[:done] = true
            state[:error] = err
            reply.()
          end) { |char, _| yield(char) }
          Deferred.new(lambda do |respond|
            state[:responder] = respond
            reply.()
          end)
        end

        # A resource over time, without touching the world: a definition
        # (live, draft, or the given overrides), a starting value, rest
        # position, environment factor and modifiers, sampled every `step`
        # seconds for `seconds`. Uses the engine's own projection.
        def resources_simulate(_ctx, p)
          reg = rpg.defs
          if p["draft"] && (draft = ws.geo_draft)
            reg = RPG::Registry.build(rpg.flat_ops, draft.geo.records)
          end
          if p["definition"].is_a?(Hash) || p["policy"].is_a?(Hash)
            recs = { "rpg_resource" => {}, "regen_policy" => {} }
            id = p["resource"].to_s
            recs["rpg_resource"][id] = p["definition"] if p["definition"].is_a?(Hash)
            if p["policy"].is_a?(Hash)
              recs["regen_policy"]["preview_policy"] = p["policy"]
              recs["rpg_resource"][id] = (recs["rpg_resource"][id] || {}).merge("regen" => "preview_policy")
            end
            base = p["draft"] && ws.geo_draft ? ws.geo_draft.geo.records : rpg.live_records
            merged = base.merge(recs) { |_, a, b| a.merge(b) { |_, x, y| x.is_a?(Hash) ? x.merge(y) : y } }
            reg = RPG::Registry.build(rpg.flat_ops, merged)
            raise ValidationError, reg.problems.join("; ") unless rpg.check_records(merged).empty?
          end
          d = reg.resource(p["resource"].to_s) or raise ValidationError, "unknown resource #{p['resource']}"
          secs = RPG.number(p["seconds"] || 60, "seconds").clamp(1, 86_400)
          step = RPG.number(p["step"] || [secs / 60.0, 1].max, "step").clamp(0.1, secs)
          raise ValidationError, "at most 2000 samples" if secs / step > 2000

          sim = Simulation.new(rpg, reg, d, p)
          samples = (0..(secs / step).floor).map { |i| sim.sample(i * step) }
          { "resource" => d.to_h, "samples" => samples, "max" => sim.max, "rates" => sim.rates }
        end

        # A stand-alone StatBlock on a stand-in entity, with its own clock.
        class Simulation
          Stand = Struct.new(:name, :room, :proto_id, :stats, :world) do
            def flag?(_f) = false
          end

          LibView = Struct.new(:lib, :defs, :t, :place) do
            def now = t
            def capacity_rules = lib.capacity_rules
            def regen_rules = []
            def guarded(*, &) = lib.guarded(*, &)
            def api = lib.api
            def metrics_calculated = nil
            def prototype_stats(_) = nil
            def prototype_resources(_) = nil
            def regen_factor(_e, _d, pol) = place.call(pol)
          end

          def initialize(lib, reg, d, p)
            @d = d
            pos = p["position"].to_s
            env = p["environment_factor"].nil? ? 1.0 : RPG.number(p["environment_factor"], "environment_factor")
            place = lambda do |pol|
              f = env
              f *= pol.rest[pos] if pol.rest.key?(pos)
              f = 0.0 if pol.requires.include?("resting") && pos.empty?
              f
            end
            @view = LibView.new(lib, reg, 0.0, place)
            @block = RPG::StatBlock.new(@view, Stand.new("simulation"), {})
            (p["modifiers"] || []).first(20).each_with_index do |spec, i|
              raise BadRequest, "modifier #{i + 1} must be an object" unless spec.is_a?(Hash)

              m = RPG::Modifier.build(spec.merge("resource" => d.id, "id" => "sim#{i + 1}"), reg, now: 0.0)
              @block.put_mod!(m)
            end
            start = p["start"].nil? ? @block.start_value(d.id) : RPG.number(p["start"], "start")
            @block.change_resource!(d.id) { |st| st.merge!("v" => start.clamp(d.min, @block.max(d.id)), "t" => 0.0, "m" => @block.max(d.id), "a" => 0.0) }
            @block.change_resource!(d.id) { |st| st["u"] = 0.0 } if p["just_used"]
          end

          def max = @block.max(@d.id)
          def rates = @block.rates(@d.id).first(5)

          def sample(t)
            @view.t = t
            { "t" => t.round(3), "value" => @block.current(@d.id, t).round(6) }
          end
        end
      end
    end
  end
end
