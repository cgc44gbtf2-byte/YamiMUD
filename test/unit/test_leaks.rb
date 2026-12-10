# frozen_string_literal: true

require "test_helper"
require_relative "../vehicle_support"
require_relative "../leak_support"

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
  include LeakSupport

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
