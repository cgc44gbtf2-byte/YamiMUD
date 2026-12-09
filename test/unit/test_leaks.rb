# frozen_string_literal: true

require "test_helper"
require "weakref"
require_relative "../vehicle_support"

# Leaks: what a round of play creates and then removes must become garbage,
# and no collection inside the engine may grow with the number of rounds.
#
# Each scenario runs WARMUP rounds (caches fill, first-time setup), then two
# measured batches. Two checks:
#
#   collected  weak references to what the measured rounds created and then
#              removed (rooms, items, drafts, sessions, characters): at most
#              a few may survive (Ruby scans the machine stack conservatively,
#              so the last round's objects can linger), never one per round
#   growth     every Hash/Array/Set reachable from the engine is measured
#              after each batch; one that grew by about a round's worth per
#              round is reported with its path
#
# LEAK_ROUNDS=n raises the number of rounds per batch.
class TestLeaks < Minitest::Test
  include CombatSupport
  include VehicleSupport

  # Collections that are bounded by design, whatever the rounds do:
  # metric reservoirs (fixed size), the combat log archive (combat_log
  # "retained"), the rewarded-defeats guard (10,000 ids).
  BOUNDED = [/\Aengine\.@metrics\./, /\Aengine\.@combat\.@archive/, /\Aengine\.@combat\.@rewarded\z/].freeze

  WARMUP = 4
  ROUNDS = (ENV["LEAK_ROUNDS"] || 12).to_i

  # -- the checks ---------------------------------------------------------------------------

  # Sizes of every collection reachable from `root`, by a path that is the
  # same in every snapshot (ivar names; hash keys only when they are short
  # symbols or strings, else "[*]", whose sizes are summed).
  def collection_sizes(root, max_nodes: 400_000)
    sizes = Hash.new(0)
    seen = {}.compare_by_identity
    queue = [[root, "engine"]]
    i = 0
    while i < queue.size && i < max_nodes
      obj, path = queue[i]
      i += 1
      next if seen[obj]

      seen[obj] = true
      case obj
      when Hash
        sizes[path] += obj.size
        obj.each do |k, v|
          label = (k.is_a?(Symbol) || (k.is_a?(String) && k.size <= 24 && k.match?(/\A[a-z_]+\z/))) ? k.to_s : "*"
          queue << [v, "#{path}[#{label}]"] unless leaf?(v)
          queue << [k, "#{path}{key}"] unless leaf?(k)
        end
        next
      when Array
        sizes[path] += obj.size
        obj.each { |v| queue << [v, "#{path}[]"] unless leaf?(v) }
        next
      when Set
        sizes[path] += obj.size
        next
      when YamiMUD::Entity
        next # world data: rooms, items, characters (checked by the collected check)
      end
      next if leaf?(obj)

      obj.instance_variables.each do |iv|
        v = obj.instance_variable_get(iv)
        queue << [v, "#{path}.#{iv}"] unless leaf?(v)
      end
    end
    sizes
  end

  def leaf?(v)
    v.nil? || v.is_a?(String) || v.is_a?(Symbol) || v.is_a?(Numeric) || v == true || v == false ||
      v.is_a?(Module) || v.is_a?(Proc) || v.is_a?(Method) || v.is_a?(IO) || v.is_a?(Thread) || v.is_a?(Mutex) ||
      v.is_a?(Queue) || v.is_a?(Time)
  end

  # Runs the scenario; `round` returns the objects the round created and
  # removed again (they must be collected).
  def check_leaks(name, ignore: [], &round)
    WARMUP.times { |i| Thread.new { round.call(i) }.join }
    refs = []
    run = lambda do |from|
      ROUNDS.times { |i| refs.concat(Thread.new { Array(round.call(from + i)).map { |o| WeakRef.new(o) } }.value) }
      settle
      GC.start(full_mark: true, immediate_sweep: true)
      collection_sizes(@engine)
    end
    a = run.call(WARMUP)
    b = run.call(WARMUP + ROUNDS)
    5.times { GC.start(full_mark: true, immediate_sweep: true) }

    grown = b.filter_map do |path, n|
      next if (BOUNDED + ignore).any? { |re| path.match?(re) }

      d = n - a[path]
      "#{path}: #{a[path]} -> #{n}" if d >= ROUNDS / 2
    end
    alive = refs.count(&:weakref_alive?)
    assert_empty grown, "#{name}: collections growing with every round"
    assert_operator refs.size, :>=, ROUNDS, "#{name}: the scenario creates something to check" unless refs.empty?
    assert_operator alive, :<=, [6, refs.size / 10].max,
                    "#{name}: #{alive} of #{refs.size} objects removed during the rounds are still alive"
  end

  # What is bounded by time or by the next save is given both: two hours
  # pass (corpses decay, consents and offers expire, metric windows move
  # on) and everything is saved.
  def settle
    24.times { tick(300) }
    @engine.save_all!
    20.times do
      @engine.completions.drain
      break if @world.instance_variable_get(:@pending_writes).to_a.empty?

      sleep 0.02
    end
  end

  def logout(c)
    @engine.remove_character(c, "leaves.")
    40.times do
      break unless c.world

      sleep 0.01
      @engine.completions.drain
      tick(0.1)
    end
    flunk "#{c.name} never left" if c.world
  end

  # -- scenarios ----------------------------------------------------------------------------

  def test_combat_gear_vehicles_and_logouts
    vboot
    check_leaks("play") do |i|
      a = vchar("Aria#{i}", "mechbay")
      b = vchar("Bram#{i}", "mechbay")
      d = @world.spawn("arena:dummy", into: a.room)
      @c.engage(a, d)
      @rpg.set_resource(d, :health, 0)
      @c.check_defeat(d, by: a, act: nil)
      @c.offer(a, b, "spar")
      @c.accept(b, a, "spar")
      @c.offer(b, a, "duel")
      k = @world.spawn("arena:throwing_knife", into: a)
      @g.equip(a, k, force: true)
      @g.unequip(a, k)
      j = vspawn("jeep", "garage", owner: a)
      @world.move_actor(a, j.room, silent: true)
      @v.board(a, j)
      @v.leave(a)
      dr = vspawn("drone", "yard", owner: b)
      @v.remote_control(b, dr)
      tick(2)
      [a, b].each { |c| logout(c) }
      @world.destroy(d) if d.world
      [j, dr].each { |v| @world.destroy(v) if v.world }
      tick(1)
      [a, b, d, j, dr, k]
    end
  end

  def test_crafting_and_construction
    vboot
    check_leaks("crafting") do |i|
      a = char("Cara#{i}", room_id: "armory:smithy")
      6.times { @world.spawn("armory:iron_ingot", into: a) }
      done = @g.craft(a, "steel_ingot") # finished by time
      gone = @g.craft(a, "steel_ingot")
      @g.cancel_job(a, gone["id"], reason: "test")
      tick(15)
      made = a.items.select { |it| it.proto_id == "armory:steel_ingot" }
      @world.move_actor(a, @world.room("motorpool:mechbay"), silent: true)
      2.times { @world.spawn("armory:iron_ingot", into: a) }
      @v.start_project(a, "scout_mech")
      @v.cancel_project(a)
      @v.start_project(a, "scout_mech")
      tick(62)
      mech = @v.vehicle(@v.projects(a).find { |p| p["state"] == "done" }["vehicle"])
      out = [a, mech, *made, *a.items]
      logout(a)
      @world.destroy(mech) if mech&.world
      _ = done
      out.compact
    end
  end

  def test_world_building_publish_and_remove_rooms
    vboot
    check_leaks("building", ignore: [/@revisions|@rev_index/]) do |i|
      area = @world.areas["motorpool"]
      draft = World::Publishing.detached_area(JSON.parse(JSON.generate(area.to_h)))
      n = Room.new(id: "motorpool:tmp#{i}", name: "Temporary #{i}", area: draft)
      draft.rooms[n.id] = n
      @world.apply_area(draft)
      added = @world.room(n.id)
      it = @world.spawn("armory:iron_ingot", into: added)
      back = World::Publishing.detached_area(JSON.parse(JSON.generate(@world.areas["motorpool"].to_h)))
      back.rooms.delete(n.id)
      @world.apply_area(back) # the room goes; its contents move, not lost
      @world.destroy(it) if it.world
      [draft, back, added, it]
    end
  end

  def test_studio_sessions_drafts_and_publishing
    vboot
    acct = @engine.accounts.create("Builder", "secret123", role: "owner")
    sessions = Studio::Sessions.new(@engine)
    api = Studio::API.new(@engine, sessions)
    check_leaks("studio", ignore: [/@revisions|@rev_index|@history/]) do |i|
      s = sessions.create(acct, "127.0.0.1")
      ctx = Studio::Ctx.new(@engine, s, acct)
      api.draft_start(ctx, { "area" => "motorpool" })
      room = api.room_create(ctx, { "area" => "motorpool", "key" => "studio#{i}", "name" => "Studio #{i}" })
      api.draft_validate(ctx, { "area" => "motorpool" })
      api.draft_publish(ctx, { "area" => "motorpool", "message" => "round #{i}" })
      published = @world.room(room["id"])
      api.draft_start(ctx, { "area" => "motorpool" })
      api.room_delete(ctx, { "id" => room["id"] })
      api.draft_publish(ctx, { "area" => "motorpool" })
      api.draft_start(ctx, { "area" => "motorpool" })
      draft = @engine.workspace.draft("motorpool")&.area
      api.draft_discard(ctx, { "area" => "motorpool" })
      sessions.delete(s.token)
      [s, published, draft].compact
    end
  end
end
