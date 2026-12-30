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
    # (they leave once the save is written: on a busy machine that can take
    # seconds, and no more of the game's time)
    till = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 20
    n = 0
    while c.world && Process.clock_gettime(Process::CLOCK_MONOTONIC) < till
      sleep 0.01
      @engine.completions.drain
      tick(0.1) if (n += 1) <= 40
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

  # Equipment appearance effects (0.24.0): per-item caches, published
  # activation state, temporary effects with their timers, customization
  # through the economy, descriptions cached per observer.
  def test_equipment_effects
    vboot(%w[appearance economy advancement effects])
    app = @engine.appearance
    # (bounded by design: the description cache, at most its policy size;
    # the ledger's open segment, until it is rotated)
    check_leaks("effects", ignore: [/\Aengine\.@appearance\.@cache/, /@ledger\.@(seg_cache|current)/]) do |i|
      a = vchar("Aria#{i}", "mechbay")
      b = vchar("Bram#{i}", "mechbay")
      @engine.economy.issue(to: a, cur: "crowns", amount: 100, source: "test", force: true)
      s = @world.spawn("armory:steel_sword", into: a)
      @g.equip(a, s, force: true)
      @g.change_item(s) { |g| g["enh"] = { "refinement" => 15, "ascension" => 1 } }
      app.customize_effect(a, s, :ascendant_flame, colors: %w[azure])
      app.apply_effect(s, :oil_sheen, duration: 30)
      app.apply_wearer_effect(a, :potion_glow, duration: 30)
      app.describe(a, b)
      app.look_payload(b, a, "x")
      app.combat_flourish(a, s)
      tick(40)
      app.describe(a, b)
      [a, b].each { |c| logout(c) }
      tick(1)
      [a, b, s]
    end
  end

  # Entity appearance effects (0.25.0): companions, mounts and mechs with
  # their own effects, moving, summoned, described, then gone.
  def test_entity_effects
    vboot(%w[appearance economy advancement effects])
    app = @engine.appearance
    # (the scheduler's per-owner lists drop finished tasks in batches, at
    # twice what was live plus 16: bounded, but growing between batches)
    check_leaks("entity effects", ignore: [/\Aengine\.@appearance\.@cache/, /@ledger\.@(seg_cache|current)/, /\Aengine\.@scheduler\.@by_owner/]) do |i|
      a = vchar("Aria#{i}", "stable")
      b = vchar("Bram#{i}", "stable")
      w = @world.spawn("effects:shadow_wolf", into: a.room)
      w["owner"] = a.id
      h = vspawn("horse", "stable", owner: a)
      h["evolution"] = 4
      m = vspawn("war_mech", "stable", owner: a)
      @v.power_on(m)
      app.apply_entity_effect(a, :radiant_halo)
      app.apply_wearer_effect(w, :potion_glow, duration: 20)
      @engine.events.publish(:entity_summoned, entity: w)
      @world.move_actor(w, mp("yard"), direction: "south")
      [a, w, h, m].each { |e| app.describe(e, b) && app.look_payload(b, e, "x") }
      tick(30)
      [a, b].each { |c| logout(c) }
      [w, h, m].each { |e| @world.destroy(e) if e.world }
      tick(1)
      [a, b, w, h, m]
    end
  end

  # Companions (0.26.0): acquired, fed, trained, bonded, summoned,
  # synchronized, stabled and taken out, defeated and recovered, evolved,
  # fused, sent away with their owner, then gone; their index, timers,
  # offers, attempts and protocol state must go with them.
  def test_companions
    vboot(%w[appearance economy companions])
    cs = @engine.companions
    cs.rng = Object.new.tap { |r| def r.rand(*) = 0.05 } # (every chance succeeds)
    eco = @engine.economy
    check_leaks("companions", ignore: [/\Aengine\.@appearance\.@cache/, /@ledger\.@(seg_cache|current)/, /\Aengine\.@scheduler\.@by_owner/]) do |i|
      a = char("Aria#{i}", room_id: "companions:stable")
      b = char("Bram#{i}", room_id: "companions:stable")
      eco.atomic { eco.issue(to: a, cur: "crowns", amount: 500, source: "test") }
      @rpg.set_resource(a, :energy, 100)
      w = cs.grant!(a, "wolf_pup")
      g1 = cs.grant!(a, "clay_golem")
      g2 = cs.grant!(a, "clay_golem")
      meat = @world.spawn("companions:raw_meat", into: a)
      cs.feed!(a, w, meat)
      cs.change_bond(w, 60, :test)
      cs.add_xp!(w, 3000)
      cs.synchronize!(a, w)
      cs.summon!(a, "fire_sprite")
      cs.store!(a, w)
      cs.retrieve!(a, w)
      cs.offer!(a, w, b)
      tick(30)
      @world.move_actor(a, @world.room("companions:workshop"), silent: true)
      cs.place_with(g1, a)
      cs.place_with(g2, a)
      iron = cs.fuse!(a, [g1, g2])
      @c.defeat!(iron, by: nil)
      cs.restore!(a, iron)
      @c.defeat!(w, by: nil)
      tick(125)
      list = cs.companions_of(a)
      logout(a)
      logout(b)
      list.each { |c| @world.destroy(c) if c.world }
      tick(1)
      [a, b, w, g1, g2, iron, meat, *list]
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
