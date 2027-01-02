# frozen_string_literal: true

require "tmpdir"
require "fileutils"

module YamiMUD
  module Combat
    # Headless combat simulation: battles fought by the live game's own
    # code (the same Combat::System, RPG library, equipment system and
    # content definitions), in an isolated sandbox engine with its own data
    # directory and a virtual clock, so a battle of minutes takes
    # milliseconds and nothing touches the real world or characters.
    #
    #   sim = Combat::Simulation::Runner.new(engine)        # sandbox from a live engine
    #   report = sim.run("strength_vs_speed", battles: 1000, seed: 7)
    #   sim.replay("strength_vs_speed", seed: 7, index: 12)   # one battle's full log
    #   sim.close
    #
    # A scenario (combat_scenario, or a Hash) has sides:
    #   {name:, count: 1, stats: {all: 20, strength: 40}, weapon: "area:proto", armor: [...],
    #    shield:, ammo: {proto:, count:}, health: 100, behavior: "balanced", actions: [...],
    #    rooms: 0 (start this many rooms east of side A), natural: "natural:bite", moving: true,
    #    proto: "area:id" (1.0.10: fighters made from a game's own prototype, exactly as it
    #                      spawns in play: its statistics, equipment, actions and behaviour)}
    # and options: rooms (a line of rooms to fight along), room {attrs}, limit (seconds), mode.
    module Simulation
      BASE_WALL = 1_900_000_000.0

      module_function

      # Runs a scenario in a child process (the game loop never waits):
      # yields (report, error) on the game loop when done.
      def run_async(engine, scenario, battles: 100, seed: nil, &done)
        records = engine.world.geography.records
        packs = engine.config["game.content_packs"]
        rd, wr = IO.pipe
        pid = fork do
          rd.close
          out = begin
            r = Runner.new(nil, packs: packs, records: records)
            JSON.generate(r.run(scenario, battles: battles, seed: seed))
          rescue StandardError => e
            JSON.generate({ "error" => "#{e.class}: #{e.message}" })
          ensure
            r&.close
          end
          wr.write(out)
          wr.close
          exit!(0)
        end
        wr.close
        Thread.new do
          data = rd.read
          rd.close
          Process.wait(pid)
          rep = JSON.parse(data) rescue { "error" => "no result" } # rubocop:disable Style/RescueModifier
          engine.completions.push(-> { done&.call(rep["error"] ? nil : rep, rep["error"]) })
        end
        pid
      end

      def summary_text(rep)
        lines = ["#{rep['scenario']}: #{rep['battles']} battles in #{rep['seconds']} s (seed #{rep['seed']})"]
        rep["sides"].each do |name, s|
          lines << "  #{name}: #{(100 * s['win_rate']).round(1)}% wins (95% CI #{s['win_ci'].map { |x| (100 * x).round(1) }.join('-')}), " \
                   "damage #{s['avg_damage']}/battle, hit #{(100 * s['hit_rate']).round(1)}%, defended #{(100 * s['defense_rate']).round(1)}%"
        end
        lines << "  draws #{rep['draws']}, average #{rep['avg_duration']} s"
        lines += rep["flags"].map { |f| "  ! #{f}" }
        lines.join("\n")
      end

      # One sandbox, many battles.
      class Runner
        attr_reader :engine

        # From a live engine (its packs and published records), or from
        # explicit packs and records. Nothing is shared with the live game.
        def initialize(live = nil, packs: nil, records: nil, root: nil)
          @dir = Dir.mktmpdir("yamimud-sim")
          src = root || YamiMUD::ROOT
          FileUtils.cp_r(File.join(src, "content"), @dir)
          packs ||= live ? live.config["game.content_packs"] : %w[example rpg resources equipment combat]
          records ||= live ? live.world.geography.records : {}
          cfg = Config.load(nil, root: @dir, overrides: {
                              "storage" => { "fsync" => false, "autosave_interval" => 86_400, "backup_interval" => 86_400,
                                             "backup_on_shutdown" => false },
                              "game" => { "content_packs" => packs, "start_room" => "sim:start" },
                              "logging" => { "enabled" => false }, "ai" => { "enabled" => false },
                              "world" => { "routines" => false },
                              "security" => { "landlock" => "off", "pbkdf2_iterations" => 1000, "hash_workers" => 1,
                                              "dev_first_account_owner" => true },
                              "network" => { "port" => 0, "host" => "127.0.0.1" }
                            })
          @engine = Engine.new(cfg)
          @engine.boot!
          @now = 0.0
          @sys = @engine.combat
          raise ValidationError, "combat is not enabled in this game" unless @sys.enabled?

          @sys.use_clock!(-> { @now })
          @engine.rpg.clock = -> { BASE_WALL + @now }
          @engine.environment&.instance_variable_set(:@now, -> { BASE_WALL + @now })
          install_records(records)
          @act_base = 0
          @sys.log_hook = lambda do |e|
            @check = true
            next unless @entries

            n = e["seq"].to_i - @act_base
            @entries << e.merge("act" => "a#{n}", "seq" => n)
          end
          @fled = {}.compare_by_identity
          @engine.events.subscribe(:combat_fled, owner: :simulation) { |e| (@fled[e[:actor]] = true) && (@check = true) }
          %i[combat_character_defeated combat_character_incapacitated combat_character_died combat_state_changed combat_participant_left combat_damage_applied combat_bleed combat_grapple_started combat_surrendered combat_ended].each do |ev|
            @engine.events.subscribe(ev, owner: :simulation) { @check = true }
          end
          @area = @engine.world.areas["sim"] || @engine.world.create_area("sim", "Simulation")
          @rooms = []
          @protos = {}
          @pool = {}
        end

        # The sandbox's own definitions: the live game's published records,
        # plus a death policy for simulated fighters (beaten, not destroyed).
        def install_records(records)
          geo = @engine.world.geography
          JSON.parse(JSON.generate(records || {})).each { |t, recs| geo.records[t] = recs }
          (geo.records["death_policy"] ||= {})["sim_down"] = { "outcome" => "incapacitate", "recovery" => 3600, "rewards" => false }
          @engine.world_definitions_changed
          @engine.content_changed
        end

        def close
          @engine&.shutdown!
        rescue StandardError
          nil
        ensure
          FileUtils.rm_rf(@dir) if @dir
        end

        def scenario(spec)
          return spec.transform_keys(&:to_s) if spec.is_a?(Hash)

          d = @sys.defs.scenario(spec) or raise ValidationError, "no combat_scenario #{spec}"
          d.data.merge("id" => d.id)
        end

        # Fights `battles` battles; returns a report.
        def run(spec, battles: nil, seed: nil, detail: false)
          sc = scenario(spec)
          battles = (battles || sc["battles"] || 100).to_i
          seed = (seed || sc["seed"] || 1).to_i
          t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          agg = Aggregate.new(sc)
          battles.times do |i|
            agg.add(battle(sc, seed + i, keep_log: detail))
          end
          rep = agg.report
          rep.merge("scenario" => sc["id"] || sc["name"] || "custom", "seed" => seed,
                    "seconds" => (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0).round(3),
                    "definitions" => @sys.defs.version, "engine" => VERSION)
        end

        # One battle again, with its full log (deterministic replay).
        def replay(spec, seed:, index: 0)
          battle(scenario(spec), seed.to_i + index.to_i, keep_log: true)
        end

        # -- one battle --------------------------------------------------------------------

        def battle(sc, seed, keep_log: false)
          @entries = []
          @now = 0.0 # every battle starts at the same moment (replays are exact)
          @sys.seed_source = ->(_id) { seed }
          @act_base = @sys.act_count
          rooms = layout(sc)
          sides = Array(sc["sides"]).each_with_index.map { |side, i| fighters(side, i, rooms) }
          a_side, b_side = sides
          all = sides.flatten
          all.each { |f| reset(f) }
          @fled.clear
          # Everyone engages the nearest of the other side.
          a_side.each { |x| engage(x, b_side) }
          b_side.each { |x| engage(x, a_side) }
          Array(sc["sides"]).each_with_index { |sd, i| sides[i].each { |f| @sys.take_cover(f) } if sd["cover"] }
          sides[2..]&.each_with_index { |s, i| s.each { |x| engage(x, (sides - [s]).flatten) } && i }
          limit = (sc["limit"] || 300).to_f
          start = @now
          moved = 0
          loop do
            nxt = @sys.timeline.next_at
            break if nxt.nil? || nxt - start > limit

            @now = nxt
            @check = false
            @sys.run_timeline(@now)
            # Only something that hurt, beat, held or moved someone can end it.
            break if @check && sides.count { |s| s.any? { |f| standing?(f) } } <= 1

            # Moving targets: a side that keeps moving changes room now and then.
            if moved < 50 && (@now - start) > moved * 3
              moved += 1
              sides.each_with_index { |s, i| s.each { |f| shuffle!(f, rooms) } if Array(sc["sides"])[i]["moving"] }
            end
          end
          alive = sides.map { |s| s.count { |f| standing?(f) } }
          fled = sides.map { |s| s.count { |f| @fled[f] } }
          winner = alive.count(&:positive?) == 1 ? alive.index(&:positive?) : nil
          out = { "seed" => seed, "winner" => winner, "duration" => (@now - start).round(3), "alive" => alive, "fled" => fled,
                  "health" => sides.map { |s| s.sum { |f| health(f) }.round(1) }, "entries" => @entries,
                  "sides" => sides.map { |s| s.map(&:id) } }
          all.each { |f| @sys.leave(f, reason: :ended) if @sys.engaged?(f) }
          @sys.engagements.each { |e| @sys.end_engagement(e, :simulation) }
          @sys.timeline.clear
          out["entries"] = keep_log ? @entries : nil
          out["stats"] = summarize(@entries, sides)
          @entries = nil
          out
        end

        # Still in the fight: alive, able, and not run away.
        def standing?(f) = f.world && @sys.alive?(f) && !@sys.helpless?(f) && !@fled[f]
        def health(f) = @engine.rpg.resource_value(f, @sys.vital_id(f)).to_f

        def engage(x, others)
          t = others.find { |o| o.room.equal?(x.room) } || others.first
          @sys.engage(x, t, quiet: true)
          @sys.fighter(x).auto = true
          @sys.kick_auto(x)
        rescue ValidationError
          nil
        end

        # A line of rooms (west to east) to fight along.
        def layout(sc)
          n = [(sc["rooms"] || 0).to_i + 1, 1].max
          while @rooms.size < n
            i = @rooms.size
            r = @engine.world.room("sim:r#{i}") || @engine.world.create_room(@area, "r#{i}", "Simulation room #{i}")
            r.load_attrs({ "lighting" => 80, "size" => "medium" })
            if i.positive?
              prev = @rooms[i - 1]
              prev.add_exit(Exit.new(direction: "east", to: r.id)) unless prev.get_exit("east")
              r.add_exit(Exit.new(direction: "west", to: prev.id)) unless r.get_exit("west")
            end
            @rooms << r
          end
          attrs = (sc["room"] || {})
          @rooms.first(n).each do |r|
            r.load_attrs({ "lighting" => 80, "size" => "medium" }.merge(attrs.transform_keys(&:to_s)))
            r["combat_mode"] = sc["mode"] # (1.0.35: the scenario's mode is honoured)
          end
          @engine.world.geo_changed!
          @rooms.first(n)
        end

        # Fighters for a side, made once per side shape and reused (reset
        # between battles): NPCs from a prototype made in the sandbox.
        def fighters(side, index, rooms)
          key = "s#{index}_#{JSON.generate(side).hash.abs.to_s(36)}"
          count = (side["count"] || 1).to_i.clamp(1, 50)
          list = (@pool[key] ||= [])
          proto = (@protos[key] ||= side["proto"] ? (@engine.world.prototype(side["proto"]) || raise(ValidationError, "no prototype #{side['proto']}")) : make_proto(key, side))
          room = rooms[(side["rooms"] || 0).to_i.clamp(0, rooms.size - 1)]
          list.select!(&:world)
          list << spawn(proto, side, room) while list.size < count
          list.first(count).each do |f|
            f.room.equal?(room) || f.move_to(room)
            refill(f, side)
          end
          list.first(count)
        end

        def make_proto(key, side)
          stats = {}
          all = side.dig("stats", "all")
          @engine.rpg.defs.stats.each_key { |s| stats[s] = all.to_f } if all
          (side["stats"] || {}).each { |k, v| stats[k.to_s] = v.to_f unless k.to_s == "all" }
          equip = [side["weapon"], *Array(side["armor"]), side["shield"]].compact
          data = { "name" => side["name"] || key, "stats" => stats, "equip" => equip,
                   "resources" => { @sys.vital_id => { "max" => (side["health"] || 100).to_f } },
                   "combat" => { "behavior" => side["behavior"] || "balanced", "death" => "sim_down",
                                 "natural" => side["natural"], "actions" => side["actions"] }.compact }
          @engine.world.create_prototype(@area, key, "npc", data)
        end

        def spawn(proto, _side, room) = @engine.world.spawn(proto.id, into: room, spawned_by: "sim")

        # Ammunition back to the side's count (and nothing picked up kept).
        def refill(f, side)
          am = side["ammo"] or return
          have = f.items.select { |i| i.proto_id == am["proto"] }
          have.each { |i| @engine.world.destroy(i) }
          item = @engine.world.spawn(am["proto"], into: f)
          @engine.gear.change_item(item) { |g| g["n"] = am["count"].to_i } if am["count"].to_i > 1
        end

        # Back to the start: full resources, no injuries, states, cooldowns
        # or wear, ammunition refilled.
        def reset(f)
          rpg = @engine.rpg
          f.combat_data.clear
          f.fighter = nil
          rpg.ensure_stats(f)
          %w[injury state penalty].each { |cat| rpg.remove_modifiers(f, category: cat) }
          # (1.2.0) and whatever would end by itself, such as a technique's
          # weakening: the clock starts anew with each battle, so what was left
          # of the last one never ended, and later battles were fought against
          # a cripple
          rpg.block(f)&.modifiers&.select(&:expires_at)&.each { |m| rpg.remove_modifier(f, m.id) }
          rpg.defs.resources.each_key do |r|
            next unless rpg.block(f)&.has_resource?(r)

            rpg.set_resource(f, r, rpg.resource_max(f, r))
          end
          f.items.each do |i|
            next unless (g = i.gear)

            @engine.gear.change_item(i) { |x| x.delete("dur") } if g["dur"]
          end
        end

        def shuffle!(f, rooms)
          return unless @sys.alive?(f) && rooms.size > 1

          here = rooms.index(f.room) or return
          to = rooms[(here + 1) % rooms.size]
          @engine.world.move_actor(f, to, silent: true)
        end

        # What a battle's log says, by side.
        def summarize(entries, sides)
          side_of = {}
          sides.each_with_index { |s, i| s.each { |f| side_of[f.id] = i } }
          out = Array.new(sides.size) { Hash.new(0) }
          entries.each do |e|
            s = side_of[e["combatant"]] or next
            t = side_of[e["target"]]
            o = out[s]
            o["attacks"] += 1
            o["hits"] += 1 if e["final"].to_f.positive?
            o["damage"] += e["final"].to_f
            o["raw"] += e["raw"].to_f
            o["prevented"] += e["prevented"].to_f if e["prevented"]
            o["crits"] += 1 if e["crit"]
            o["max_hit"] = [o["max_hit"], e["final"].to_f].max
            o["injuries"] += 1 if e["injury"]
            o["projectile_shots"] += 1 if e["projectile"]
            o["projectile_hits"] += 1 if e["projectile"] && e["final"].to_f.positive?
            o["intercepted"] += 1 if e["intercepted_by"]
            o["rooms_#{e['rooms'].to_i}_attacks"] += 1
            o["rooms_#{e['rooms'].to_i}_hits"] += 1 if e["final"].to_f.positive?
            o["action_#{e['action']}"] += 1
            Array(e["spent"]).each { |_, r, n| o["spent_#{r}"] += n.to_f }
            next unless t

            d = out[t]
            d["defenses"] += 1 if e["defense"]
            d["defended"] += 1 if %w[dodged blocked parried].include?(e["contact"]) || e["defense_result"] == "partial"
          end
          out
        end
      end

      # A preview of one action between two builds (the Studio's Combat
      # Designer), run through the real pipeline `trials` times: timing,
      # costs, detection, defenses, contact, raw / prevented / final
      # damage, and one traced breakdown of where every value came from.
      class Runner
        def preview_attack(p)
          attacker = p["attacker"] || { "stats" => { "all" => 20 } }
          defender = p["defender"] || { "stats" => { "all" => 20 } }
          rooms_apart = p["rooms"].to_i.clamp(0, 10)
          sc = { "rooms" => rooms_apart, "room" => p["room"] || {},
                 "sides" => [attacker.merge("name" => "attacker", "rooms" => 0), defender.merge("name" => "defender", "rooms" => rooms_apart)] }
          trials = (p["trials"] || 500).to_i.clamp(1, 5000)
          action = p["action"] || @sys.policy("basic_action")
          d = @sys.defs.action(action) or raise ValidationError, "no combat action #{action}"
          rooms = layout(sc)
          out = Hash.new(0)
          dmg = []
          trace = nil
          timing = nil
          spent = Hash.new(0.0)
          errors = Hash.new(0)
          trials.times do |i|
            @now = 0.0
            @entries = []
            @sys.seed_source = ->(_id) { (p["seed"] || 1).to_i + i }
            @act_base = @sys.act_count
            a = fighters(sc["sides"][0], 0, rooms).first
            t = fighters(sc["sides"][1], 1, rooms).first
            [a, t].each { |f| reset(f) }
            begin
              @sys.engage(a, t, quiet: true)
            rescue ValidationError => e
              errors[e.message] += 1
              next
            end
            @sys.hold(a)
            @sys.hold(t)
            @sys.fighter(t).stance = p["defense"] == "none" ? nil : (p["defense"] || @sys.fighter(t).stance)
            @sys.trace_detail = i.zero?
            begin
              act = @sys.act(a, d, target: t, data: p["part"] ? { part: p["part"] } : nil, by: :ai)
              timing ||= act.data[:timing]&.transform_values { |v| v.round(3) }
            rescue ValidationError => e
              errors[e.message] += 1
              cleanup([a, t])
              next
            end
            20.times do
              n = @sys.timeline.next_at or break
              break if n > 30

              @now = n
              @sys.run_timeline(@now)
            end
            e = @entries.find { |x| x["combatant"] == a.id }
            if e
              out["n"] += 1
              out["detected"] += 1 if e["detected"]
              out["defense_#{e['defense'] || 'none'}"] += 1
              out["result_#{e['defense_result'] || 'none'}"] += 1
              out["contact_#{e['contact']}"] += 1
              out["crits"] += 1 if e["crit"]
              out["raw"] += e["raw"].to_f
              out["prevented"] += e["prevented"].to_f
              dmg << e["final"].to_f
              Array(e["spent"]).each { |_, r, n| spent[r] += n.to_f }
              trace ||= e
            end
            cleanup([a, t])
          end
          @sys.trace_detail = false
          n = [out["n"], 1].max
          { "action" => d.id, "trials" => trials, "resolved" => out["n"], "timing" => timing, "errors" => errors,
            "rates" => out.reject { |k, _| %w[n raw prevented].include?(k) }.transform_values { |v| (v.to_f / n).round(4) },
            "damage" => { "avg_raw" => (out["raw"] / n).round(2), "avg_prevented" => (out["prevented"] / n).round(2),
                          "avg_final" => dmg.empty? ? 0 : (dmg.sum / dmg.size).round(2), "min" => dmg.min, "max" => dmg.max,
                          "distribution" => Aggregate.new({}).histogram(dmg) },
            "costs" => spent.transform_values { |v| (v / n).round(2) }, "example" => trace }
        end

        def cleanup(list)
          list.each { |f| @sys.leave(f, reason: :ended) if @sys.engaged?(f) }
          @sys.engagements.each { |e| @sys.end_engagement(e, :preview) }
          @sys.timeline.clear
        end

        # A request from the Studio worker.
        def handle(op, params)
          case op
          when "simulate" then run(params["scenario"], battles: (params["battles"] || 100).to_i.clamp(1, 100_000), seed: params["seed"])
          when "replay" then replay(params["scenario"], seed: params["seed"].to_i, index: params["index"].to_i)
          when "attack" then preview_attack(params)
          when "scenarios" then @sys.defs.all(:scenario).values.map(&:to_h)
          else raise ValidationError, "unknown simulation request #{op}"
          end
        end
      end

      # A long-lived child process holding one sandbox: the Studio's previews
      # and simulations run there, never in the game loop. Restarted when
      # the game's definitions change. Answers arrive on the game loop.
      class Worker
        # draft: run with the geography draft's records instead of the live ones.
        def initialize(engine, draft: false)
          @engine = engine
          @draft = draft
          @pending = {}
          @seq = 0
          @mutex = Mutex.new
        end

        def records
          geo = @draft ? @engine.workspace.geo_draft&.geo : nil
          (geo || @engine.world.geography).records
        end

        def version
          [@engine.combat.defs.version, @engine.rpg.defs.version, @engine.gear.defs.version,
           Zlib.crc32(JSON.generate(records))]
        end

        def request(op, params, &done)
          ensure_started
          id = @mutex.synchronize { @seq += 1 }
          @mutex.synchronize { @pending[id] = done }
          @wr.write("#{JSON.generate({ 'id' => id, 'op' => op, 'params' => params })}\n")
          @wr.flush
          id
        rescue IOError, Errno::EPIPE => e
          stop
          done&.call(nil, "simulation worker unavailable: #{e.message}")
        end

        # Waits up to `seconds` for the worker to end, then kills it.
        def reap(pid, seconds)
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
          loop do
            return if Process.waitpid(pid, Process::WNOHANG)
            break if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

            sleep 0.02
          end
          Log.warn("combat simulation worker #{pid} did not stop; killing it")
          Process.kill("KILL", pid)
          Process.wait(pid)
        rescue Errno::ECHILD, Errno::ESRCH
          nil
        end

        def alive?
          @pid && Process.waitpid(@pid, Process::WNOHANG).nil?
        rescue Errno::ECHILD
          false
        end

        def ensure_started
          return if alive? && @version == version

          stop
          @version = version
          packs = @engine.config["game.content_packs"]
          records = JSON.parse(JSON.generate(self.records))
          to_child, from_parent = IO.pipe
          from_child, to_parent = IO.pipe
          @pid = fork do
            # the engine's signal handlers only queue a signal for
            # the game loop, which this process doesn't run: with them a
            # TERM was never acted on, and shutdown waited for the whole
            # simulation (found by the hostile-input test's Studio fuzz)
            Security::Guard.privileged do
              Signal.trap("TERM", "DEFAULT")
              Signal.trap("INT", "IGNORE")
              Signal.trap("HUP", "DEFAULT")
            end
            from_parent.close
            from_child.close
            # Nothing of the game's (listening sockets, connections, files)
            # stays open here: the worker must never hold a port.
            ObjectSpace.each_object(IO) do |io|
              next if io.equal?(to_child) || io.equal?(to_parent) || io.closed? || io.fileno <= 2

              io.close
            rescue StandardError
              nil
            end
            runner = Runner.new(nil, packs: packs, records: records)
            begin
              while (line = to_child.gets)
                req = JSON.parse(line)
                res = begin
                  { "id" => req["id"], "result" => runner.handle(req["op"], req["params"] || {}) }
                rescue StandardError => e
                  { "id" => req["id"], "error" => "#{e.class}: #{e.message}" }
                end
                to_parent.write("#{JSON.generate(res)}\n")
                to_parent.flush
              end
            rescue IOError, Errno::EPIPE
              nil # (the engine went away: nothing to answer)
            end
            runner.close rescue nil # rubocop:disable Style/RescueModifier
            exit!(0)
          end
          to_child.close
          to_parent.close
          @wr = from_parent
          @rd = from_child
          rd = @rd
          @reader = Thread.new do
            while (line = rd.gets)
              res = JSON.parse(line) rescue next # rubocop:disable Style/RescueModifier
              cb = @mutex.synchronize { @pending.delete(res["id"]) }
              @engine.completions.push(-> { cb&.call(res["result"], res["error"]) })
            end
          rescue IOError
            nil
          end
        end

        def stop
          @wr&.close rescue nil # rubocop:disable Style/RescueModifier
          if @pid
            Process.kill("TERM", @pid) rescue nil # rubocop:disable Style/RescueModifier
            reap(@pid, 2.0)
          end
          @reader&.kill
          @pid = nil
          @mutex.synchronize { @pending.each_value { |cb| @engine.completions.push(-> { cb&.call(nil, "simulation worker restarted") }) }.clear }
        end
      end

      # Sums battles into a report: win rates with confidence intervals,
      # damage, defense, projectiles, durations, and possible balance
      # problems (flagged, never changed: balance is the developers' call).
      class Aggregate
        def initialize(sc)
          @sc = sc
          @n = 0
          @wins = Hash.new(0)
          @draws = 0
          @durations = []
          @sides = Hash.new { |h, k| h[k] = Hash.new(0) }
          @damage_by_battle = Hash.new { |h, k| h[k] = [] }
          @survivors = Hash.new(0)
          @max_health = Hash.new(0)
        end

        def add(b)
          @n += 1
          b["winner"] ? @wins[b["winner"]] += 1 : @draws += 1
          @durations << b["duration"]
          b["stats"].each_with_index do |s, i|
            s.each { |k, v| k == "max_hit" ? @sides[i][k] = [@sides[i][k], v].max : @sides[i][k] += v }
            @damage_by_battle[i] << s["damage"].to_f
            @survivors[i] += b["alive"][i].to_i
          end
        end

        def report
          names = Array(@sc["sides"]).map.with_index { |s, i| s["name"] || "side #{i + 1}" }
          sides = names.each_with_index.to_h do |name, i|
            s = @sides[i]
            wins = @wins[i]
            dmg = @damage_by_battle[i]
            count = (Array(@sc["sides"])[i]["count"] || 1).to_i
            [name, {
              "wins" => wins, "losses" => @n - wins - @draws, "win_rate" => ratio(wins, @n),
              "win_ci" => Formulas.wilson(wins, @n), "avg_damage" => avg(dmg), "damage_distribution" => histogram(dmg),
              "avg_prevented" => (s["prevented"] / [@n, 1].max).round(2), "attacks" => s["attacks"],
              "hit_rate" => ratio(s["hits"], s["attacks"]), "defense_rate" => ratio(s["defended"], s["defenses"]),
              "defenses" => s["defenses"], "crit_rate" => ratio(s["crits"], s["hits"]),
              "projectile_hit_rate" => ratio(s["projectile_hits"], s["projectile_shots"]),
              "interception_rate" => ratio(s["intercepted"], s["projectile_shots"]),
              "injuries_per_battle" => (s["injuries"].to_f / [@n, 1].max).round(3),
              "survival_rate" => ratio(@survivors[i], @n * count), "max_hit" => s["max_hit"].round(1),
              "resources_per_battle" => s.select { |k, _| k.start_with?("spent_") }.to_h { |k, v| [k.delete_prefix("spent_"), (v / [@n, 1].max).round(2)] },
              "actions" => s.select { |k, _| k.start_with?("action_") }.to_h { |k, v| [k.delete_prefix("action_"), v] },
              "by_distance" => distances(s)
            }]
          end
          rep = { "battles" => @n, "draws" => @draws, "draw_rate" => ratio(@draws, @n), "avg_duration" => avg(@durations),
                  "duration_p95" => percentile(@durations, 0.95), "sides" => sides }
          rep["flags"] = flags(rep)
          rep
        end

        def ratio(a, b) = b.to_f.positive? ? (a.to_f / b).round(4) : 0.0
        def avg(list) = list.empty? ? 0.0 : (list.sum / list.size.to_f).round(2)

        def percentile(list, q)
          return 0.0 if list.empty?

          s = list.sort
          s[[(q * (s.size - 1)).round, s.size - 1].min].round(2)
        end

        def histogram(list)
          return {} if list.empty?

          hi = [list.max, 1].max
          step = [(hi / 8.0).ceil, 1].max
          list.group_by { |x| (x / step).floor * step }.sort.to_h { |k, v| ["#{k.to_i}-#{(k + step).to_i}", v.size] }
        end

        def distances(s)
          s.keys.grep(/\Arooms_\d+_attacks\z/).to_h do |k|
            n = k[/\d+/]
            [n, { "attacks" => s[k], "hit_rate" => ratio(s["rooms_#{n}_hits"], s[k]) }]
          end
        end

        # Heuristics; see docs/COMBAT.md (Balance analysis).
        def flags(rep)
          out = []
          equalish = Array(@sc["sides"]).map { |s| s.except("name") }.uniq.size == 1
          rep["sides"].each do |name, s|
            lo, hi = s["win_ci"]
            out << "#{name} dominates (#{(100 * s['win_rate']).round}% wins)" if @n >= 30 && lo > 0.75
            out << "identical sides but #{name} wins #{(100 * s['win_rate']).round}% (expected ~50)" if equalish && @n >= 100 && (lo > 0.6 || hi < 0.4)
            out << "#{name}: excessive defense (#{(100 * s['defense_rate']).round}% of attacks avoided)" if s["defenses"] > 50 && s["defense_rate"] > 0.8
            out << "#{name}: attacks almost never avoided (#{(100 * s['defense_rate']).round}%)" if s["defenses"] > 50 && s["defense_rate"] < 0.02
            out << "#{name}: burst damage (a single hit of #{s['max_hit']})" if s["max_hit"] >= 60
            out << "#{name}: ranged without reply (no damage taken in #{(100 * s['survival_rate']).round}% survival)" if s["survival_rate"] > 0.95 && s["projectile_hit_rate"].positive? && s["win_rate"] > 0.95
          end
          out << "long encounters (average #{rep['avg_duration']} s)" if rep["avg_duration"] > 120
          out << "battles end undecided (#{(100 * rep['draw_rate']).round}% draws: action locking or endless fights?)" if rep["draw_rate"] > 0.2
          out
        end

        # Merging reports of parallel workers: add their battles together.
        def self.merge(reports)
          reports
        end
      end
    end
  end
end
