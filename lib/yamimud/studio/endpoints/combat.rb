# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Combat tab.
      #
      # Designer: every combat definition (modes, range bands, projectile
      # types, area patterns, anatomies, injuries, states, behaviours, death
      # and reward policies, scenarios, actions, policy) as global records,
      # edited through the geography draft like every other definition, so
      # drafts, revisions, publishing and rollback are the ones the Drafts tab
      # already has. Previews that never touch the world: an attack between
      # two builds (timing, costs, detection, defenses, contact, damage
      # before and after mitigation, one traced breakdown), a trajectory
      # from a room, the rooms an area pattern covers.
      #
      # Simulator: scenario batches and single-battle replays, run in a
      # child process holding its own sandbox (never the game loop); large
      # batches are jobs the page polls. Live view and log export for admins.
      module Combat
        ROUTES = [
          ["GET", "/api/combat/defs", :combat_defs],
          ["POST", "/api/combat/preview/attack", :combat_preview_attack],
          ["POST", "/api/combat/preview/trajectory", :combat_preview_trajectory],
          ["POST", "/api/combat/preview/area", :combat_preview_area],
          ["POST", "/api/combat/simulate", :combat_simulate],
          ["GET", "/api/combat/job", :combat_job],
          ["POST", "/api/combat/replay", :combat_replay],
          ["GET", "/api/combat/live", :combat_live],
          ["GET", "/api/combat/log", :combat_log],
          ["POST", "/api/combat/peace", :combat_peace, true]
        ].freeze

        # Batches up to this many battles answer the request directly; larger
        # ones become a job.
        DIRECT_BATTLES = 500
        MAX_JOBS = 20

        def combat = @engine.combat

        def combat_defs(ctx, _p)
          ctx.require!("build")
          out = { "enabled" => combat.enabled?, "can_edit" => ctx.can?("admin"), "live" => combat.defs.to_h,
                  "record_types" => YamiMUD::Combat::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "kinds" => YamiMUD::Combat::KINDS.to_h { |k, v| [v[:record], { "kind" => k.to_s, "dsl" => v[:dsl]&.to_s }] } }
          if (draft = ws.geo_draft)
            reg = YamiMUD::Combat::Registry.build(combat.flat_ops, draft.geo.records)
            out["draft"] = reg.to_h.merge("new_problems" => combat.check_records(draft.geo.records))
          end
          out
        end

        # Studio closing: the worker processes end with it.
        def combat_shutdown
          (@combat_workers || {}).each_value(&:stop)
          @combat_workers = {}
          (@combat_job_workers || []).each(&:stop)
        end

        def combat_worker(draft)
          @combat_workers ||= {}
          key = draft && ws.geo_draft ? :draft : :live
          @combat_workers[key] ||= YamiMUD::Combat::Simulation::Worker.new(@engine, draft: key == :draft)
        end

        # Run in the worker; the HTTP answer goes out when it replies.
        def combat_remote(op, params, draft: false)
          Deferred.new(lambda do |respond|
            combat_worker(draft).request(op, params) do |result, error|
              error ? respond.(422, { "error" => error }) : respond.(200, { "result" => result })
            end
          end)
        end

        def combat_preview_attack(ctx, p)
          ctx.require!("build")
          params = p.slice("attacker", "defender", "action", "rooms", "room", "trials", "seed", "defense", "part")
          params["trials"] = (p["trials"] || 300).to_i.clamp(1, 2000)
          combat_remote("attack", params, draft: p["draft"])
        end

        # The rooms a shot from `room` toward `direction` would pass through
        # in the live world, and whether sight and effect get through.
        def combat_preview_trajectory(ctx, p)
          ctx.require!("build")
          room = world.room(str(p, "room")) or raise NotFound, "no room #{p['room']}"
          dir = str(p, "direction")
          max = (p["rooms"] || combat.policy("max_rooms")).to_i
          steps = combat.trajectory(room, dir, max, arcing: p["arcing"] == true)
          { "from" => room.id, "direction" => dir,
            "steps" => steps.map do |s|
              { "room" => s.room.id, "name" => s.room.name, "exit" => s.dir, "sight" => s.sight, "effect" => s.effect,
                "meters" => s.meters, "blocked_by" => s.why }
            end }
        end

        # The rooms an area pattern covers from a room (live world).
        def combat_preview_area(ctx, p)
          ctx.require!("build")
          room = world.room(str(p, "room")) or raise NotFound, "no room #{p['room']}"
          pat = p["pattern"].is_a?(Hash) ? p["pattern"] : combat.defs.pattern(str(p, "pattern"))&.to_h
          raise NotFound, "no area pattern #{p['pattern']}" unless pat

          rooms = combat.pattern_rooms(pat, room, dir: p["direction"])
          { "center" => room.id, "rooms" => rooms.map { |r, depth| { "room" => r.id, "name" => r.name, "depth" => depth } },
            "excluded_safe" => rooms.size < (pat["rooms"] || 1).to_i }
        end

        def combat_simulate(ctx, p)
          ctx.require!("build")
          battles = (p["battles"] || 100).to_i.clamp(1, 100_000)
          params = { "scenario" => str(p, "scenario"), "battles" => battles, "seed" => p["seed"] }
          return combat_remote("simulate", params, draft: p["draft"]) if battles <= DIRECT_BATTLES

          @combat_jobs ||= {}
          raise ValidationError, "too many simulation jobs (#{MAX_JOBS}); wait for some to finish" if
            @combat_jobs.count { |_, j| j["state"] == "running" } >= MAX_JOBS

          @combat_jobs.shift while @combat_jobs.size >= MAX_JOBS * 2
          id = "sim-#{Time.now.to_i}-#{rand(36**4).to_s(36)}"
          job = @combat_jobs[id] = { "id" => id, "state" => "running", "params" => params, "started" => Time.now.to_f,
                                     "by" => ctx.account.name }
          # Its own worker, so previews are not stuck behind a long batch.
          w = YamiMUD::Combat::Simulation::Worker.new(@engine, draft: p["draft"] && ws.geo_draft ? true : false)
          (@combat_job_workers ||= []) << w
          w.request("simulate", params) do |result, error|
            job["state"] = error ? "failed" : "done"
            job["error"] = error
            job["result"] = result
            job["seconds"] = (Time.now.to_f - job["started"]).round(2)
            w.stop
            @combat_job_workers.delete(w)
          end
          Log.info("COMBAT simulation job #{id} by #{ctx.account.name}: #{params['scenario']} x#{battles}")
          [202, { "job" => id }]
        end

        def combat_job(ctx, p)
          ctx.require!("build")
          (@combat_jobs || {})[str(p, "id")] or raise NotFound, "no simulation job #{p['id']}"
        end

        def combat_replay(ctx, p)
          ctx.require!("build")
          combat_remote("replay", { "scenario" => str(p, "scenario"), "seed" => p["seed"].to_i, "index" => p["index"].to_i },
                        draft: p["draft"])
        end

        def combat_live(ctx, _p)
          ctx.require!("admin")
          { "summary" => combat.summary,
            "engagements" => combat.engagements.map do |e|
              { "id" => e.id, "kind" => e.kind, "mode" => e.mode, "seed" => e.seed, "entries" => e.log.size,
                "members" => e.members.keys.map { |m| { "id" => m.id, "name" => m.name, "room" => m.room&.id, "health" => combat.vital_value(m)&.round(1) } } }
            end }
        end

        def combat_log(ctx, p)
          ctx.require!("admin")
          text = combat.export_log(p["engagement"])
          { "lines" => text.split("\n").last(2000).map { |l| JSON.parse(l) } }
        end

        def combat_peace(ctx, p)
          ctx.require!("admin")
          list = p["engagement"] ? combat.engagements.select { |e| e.id == p["engagement"] } : combat.engagements
          list.each { |e| combat.end_engagement(e, :peace) }
          { "ended" => list.size }
        end
      end
    end
  end
end
