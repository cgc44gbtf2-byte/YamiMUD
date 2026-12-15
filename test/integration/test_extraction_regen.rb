# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../extraction_support"

# Resource extraction, part two: regeneration models, depletion,
# persistence and restart exploits, machines, the Studio and scale.
class TestExtractionRegen < Minitest::Test
  include ExtractionSupport

  REGEN = <<~'RUBY'
    extraction_policy base_chance: 1.0, min_chance: 1.0, max_chance: 1.0, crit_chance: 0.0
    deposit_type :t_cont, resources: { granite: 1 }, capacity: 100, regen: { model: :continuous, rate: 10 }
    deposit_type :t_int, resources: { granite: 1 }, capacity: 100, regen: { model: :interval, every: 600, amount: 5 }
    deposit_type :t_pct, resources: { granite: 1 }, capacity: 200, regen: { model: :percent, every: 3600, percent: 10 }
    deposit_type :t_season, resources: { granite: 1 }, capacity: 100, regen: { model: :seasonal, rate: 10, seasons: { summer: 1, winter: 0 } }
    deposit_type :t_env, resources: { granite: 1 }, capacity: 100, regen: { model: :environmental, rate: 10, weather: { rain: 2 } }
    deposit_type :t_assist, resources: { granite: 1 }, capacity: 100, restorable: true, regen: { model: :assisted }
    deposit_type :t_cond, resources: { granite: 1 }, capacity: 100, regen: { model: :conditional, rate: 10, rule: :wet }
    deposit_type :t_delay, resources: { granite: 1 }, capacity: 100, regen: { model: :continuous, rate: 10, delay: 3600 }
    deposit_type :t_none, kind: :nonrenewable, resources: { granite: 1 }, capacity: 100, regen: { model: :continuous, rate: 10 }
    deposit_type :t_gone, kind: :exhaustible, resources: { granite: 1 }, capacity: 3
    regen_rule(:wet) { |_d, _room, api| api.engine.instance_variable_get(:@wet) ? 1 : 0 }
    %w[cont int pct season env assist cond delay none gone].each do |k|
      deposit :"d_#{k}", type: :"t_#{k}", room: "wilds:depot", initial: 0
    end
  RUBY

  def rboot(extra = "", packs: PACKS, config: {})
    pack("xregen", REGEN + extra)
    xboot(packs + %w[xregen], config)
  end

  def hours(n) = advance(n * 3600.0)

  # -- models -----------------------------------------------------------------------------------

  def test_continuous_interval_and_percent
    rboot
    %w[d_cont d_int d_pct].each { |d| qty(d) } # (state made: empty at the start)
    hours(2)
    assert_in_delta 20.0, qty("d_cont"), 0.01
    assert_in_delta 60.0, qty("d_int"), 0.01, "twelve intervals of five"
    assert_in_delta 40.0, qty("d_pct"), 0.01, "ten percent of 200, twice"
    advance(300) # half an interval: carried over, not lost or doubled
    assert_in_delta 60.0, qty("d_int"), 0.01
    advance(300)
    assert_in_delta 65.0, qty("d_int"), 0.01
    hours(100)
    assert_in_delta 100.0, qty("d_cont"), 0.01, "never above capacity"
  end

  def test_seasonal_environmental_conditional_and_assisted
    rboot
    env = @engine.environment
    season = "winter"
    weather = "clear"
    env.define_singleton_method(:season) { |_r| season }
    env.define_singleton_method(:weather) { |_r| weather }
    %w[d_season d_env d_cond d_assist].each { |d| qty(d) }
    hours(1)
    assert_in_delta 0.0, qty("d_season"), 0.01, "nothing grows in winter"
    assert_in_delta 0.0, qty("d_env"), 0.01, "environmental regrowth only in the weather it lists"
    assert_in_delta 0.0, qty("d_cond"), 0.01
    season = "summer"
    weather = "rain"
    @engine.instance_variable_set(:@wet, true)
    hours(1)
    assert_in_delta 10.0, qty("d_season"), 0.01
    assert_in_delta 20.0, qty("d_env"), 0.01, "rain doubles it"
    assert_in_delta 10.0, qty("d_cond"), 0.01
    assert_in_delta 0.0, qty("d_assist"), 0.01, "only tending makes it grow"
    @ex.restore("d_assist", 15)
    assert_in_delta 15.0, qty("d_assist"), 0.01
  end

  def test_nonrenewable_exhaustible_and_delay
    rboot
    qty("d_none")
    hours(10)
    assert_in_delta 0.0, qty("d_none"), 0.01
    @ex.admin("test", "d_gone", "set", 3)
    a = player("Alice", "wilds:depot")
    give(a, "wilds:pickaxe")
    ev = watch(:deposit_exhausted)
    act(a, "quarry d_gone x5") # (by its id: "d_gone" matches)
    work(120)
    assert dep("d_gone").exhausted?
    assert_equal 1, ev[:deposit_exhausted].size
    refute_includes @ex.visible_deposits(a).map(&:id), "d_gone", "worked out for good"
    @ex.admin("test", "d_delay", "set", 50)
    @ex.withdraw("d_delay", 10)
    hours(0.5)
    assert_in_delta 40.0, qty("d_delay"), 0.01, "no regrowth within the hour after extraction"
    hours(1)
    assert_in_delta 45.0, qty("d_delay"), 0.1, "then it counts from the end of the delay (less a little degradation)"
  end

  def test_no_timer_per_deposit
    extra = (1..300).map { |i| "deposit :many_#{i}, type: :t_cont, room: \"wilds:depot\"\n" }.join
    rboot(extra)
    tasks = @engine.scheduler.instance_variable_get(:@queue)&.size || 0
    @ex.monitor
    hours(5)
    @ex.monitor
    after = @engine.scheduler.instance_variable_get(:@queue)&.size || 0
    assert_operator after, :<=, tasks + 2, "deposits are worked out when looked at, never ticked one by one"
  end

  # -- persistence and restart exploits ----------------------------------------------------------------------

  def test_state_survives_restarts_and_downtime_counts_once
    rboot
    qty("d_cont")
    hours(1)
    assert_in_delta 10.0, qty("d_cont"), 0.01
    xrestart(PACKS + %w[xregen])
    assert_in_delta 10.0, qty("d_cont"), 0.01, "a restart gives nothing"
    hours(1)
    xrestart(PACKS + %w[xregen])
    assert_in_delta 20.0, qty("d_cont"), 0.01, "time is time: counted once, before or after a restart"
    3.times { xrestart(PACKS + %w[xregen]) }
    assert_in_delta 20.0, qty("d_cont"), 0.01, "restarting over and over gives nothing"
  end

  def test_downtime_regen_off_and_a_clock_that_goes_back
    rboot("extraction_policy downtime_regen: false\n")
    qty("d_cont")
    @engine.save_all!
    @engine.shutdown!
    @t += 7200 # (the game is down for two hours)
    xboot(PACKS + %w[xregen])
    assert_in_delta 0.0, qty("d_cont"), 0.01, "no regrowth while the game was down"
    hours(1)
    assert_in_delta 10.0, qty("d_cont"), 0.01
    @ex.clock = -> { 1_800_000_000.0 + @t - 86_400 } # (the clock jumps back a day)
    assert_in_delta 10.0, qty("d_cont"), 0.01, "never negative time"
  end

  # The deposit's state and the items taken from it go in one snapshot:
  # the deposit document is queued into the world's next snapshot, the
  # same one that writes the character who now carries the items.
  def test_extraction_and_items_are_saved_together
    rboot
    @ex.admin("test", "quarry_vein", "set", 50)
    a = player("Alice", "wilds:quarry")
    give(a, "wilds:pickaxe")
    @engine.save_all!
    act(a, "mine vein x2")
    work(30)
    before = qty("quarry_vein")
    carried = ore_total(a)
    assert_operator carried, :>, 0
    assert @world.pending_writes.key?("extraction/deposits/wilds.json"), "queued into the world's snapshot"
    assert_includes @world.instance_variable_get(:@dirty_characters).to_a, a, "with the character who carries the items"
    writes = []
    @engine.store.singleton_class.prepend(Module.new do
      define_method(:transaction) do |*args, **kw, &blk|
        super(*args, **kw) do |tx|
          blk.call(tx)
          writes << tx.ops.map { |op| op["path"].to_s }
        end
      end
    end)
    @engine.save_all!
    batch = writes.find { |w| w.include?("extraction/deposits/wilds.json") }
    assert batch, "the deposit was written"
    assert(batch.any? { |p| p.include?("alice") }, "in the same transaction as Alice")
    xrestart(PACKS + %w[xregen])
    assert_in_delta before, qty("quarry_vein"), 0.01
    doc = @engine.store.read_json(YamiMUD::PlayerStore.path_for("Alice"))
    assert_includes JSON.generate(doc), "wilds:iron_ore"
  end

  # -- machines --------------------------------------------------------------------------------------

  def driller
    c = player("Alice", "wilds:quarry")
    drill = @world.spawn("wilds:drill", into: room("wilds:quarry"))
    5.times { give(c, "wilds:coal") }
    [c, drill]
  end

  def test_a_machine_runs_on_fuel_into_its_storage_and_is_collected
    rboot
    c, drill = driller
    assert_match(/no fuel|Install/, act(c, "machine start drill"))
    assert_match(/install/, act(c, "machine install drill on vein"))
    assert_match(/add 5 fuel/, act(c, "machine refuel drill"))
    before = qty("quarry_vein")
    assert_match(/starts up/, act(c, "machine start drill"))
    hours(1)
    st = @ex.machine_status(drill)
    assert_equal 12, st["stored"], "twelve an hour"
    assert_in_delta 3.0, st["fuel"], 0.01
    assert_in_delta before - 12, qty("quarry_vein"), 0.01, "out of the deposit as it is stored"
    hours(3) # fuel lasts 2.5 hours in all
    st = @ex.machine_status(drill)
    refute st["running"]
    assert_equal 30, st["stored"]
    assert_match(/collect 30/, act(c, "machine collect drill"))
    assert_equal 30, ore_total(c)
    assert_equal 0, @ex.machine_status(drill)["stored"]
  end

  def test_a_machine_never_takes_more_than_the_deposit_or_its_storage
    rboot("configure_extraction_machine :steam_drill, rate: 1000, storage: 50, fuel: { item: \"wilds:coal\", per_hour: 0.1, capacity: 10 }\n")
    c, drill = driller
    @ex.admin("test", "quarry_vein", "set", 30)
    act(c, "machine install drill")
    act(c, "machine refuel drill")
    act(c, "machine start drill")
    hours(1)
    st = @ex.machine_status(drill)
    assert_equal 30, st["stored"]
    assert_equal 0.0, qty("quarry_vein")
    refute st["running"], "it stops when there is nothing left"
    @ex.admin("test", "quarry_vein", "refill")
    act(c, "machine start drill")
    hours(1)
    assert_equal 50, @ex.machine_status(drill)["stored"], "and when it is full"
  end

  def test_machines_keep_running_across_restarts_without_their_own_timers
    rboot
    c, drill = driller
    act(c, "machine install drill")
    act(c, "machine refuel drill")
    act(c, "machine start drill")
    id = drill.id
    xrestart(PACKS + %w[xregen])
    hours(1)
    st = @ex.machine_status(@world.find(id))
    assert st["running"]
    assert_equal 12, st["stored"]
    tasks = @engine.scheduler.instance_variable_get(:@queue)&.count { |t| t.respond_to?(:name) && t.name.to_s.start_with?("extraction") }
    assert_operator tasks.to_i, :<=, 1
  end

  # -- Studio ----------------------------------------------------------------------------------------

  Req = YamiMUD::Studio::HTTP::Request

  def studio(account, verb, path, params = {})
    sess = @engine.studio.sessions.create(account, "127.0.0.1")
    headers = { "content-type" => "application/json", "host" => "localhost", "x-csrf-token" => sess.csrf }
    req = Req.new(method: verb, path: path, query: verb == "GET" ? params.transform_values(&:to_s) : {}, headers: headers,
                  body: verb == "POST" ? JSON.generate(params) : "", host: "127.0.0.1",
                  cookies: { YamiMUD::Studio::Sessions::COOKIE => sess.token })
    out = nil
    @engine.studio.api.handle(req, nil, ->(st, payload, *_) { out = [st, payload] })
    out
  end

  def ok(r)
    assert_equal 200, r[0], r[1].inspect
    r[1]
  end

  def test_studio_monitoring_simulation_and_audited_controls
    rboot("", config: { "studio" => { "enabled" => true, "port" => 0 } })
    bob = @engine.accounts.create("Bob", "secret123", role: "builder")
    ada = @engine.accounts.create("Ada", "secret123", role: "admin")
    d = ok(studio(bob, "GET", "/api/extraction/defs"))
    assert(d["live"]["extraction_resource"].any? { |r| r["id"] == "iron_ore" })
    m = ok(studio(bob, "GET", "/api/extraction/deposits", { "area" => "wilds" }))
    assert(m["deposits"].any? { |x| x["id"] == "quarry_vein" })
    r = ok(studio(bob, "GET", "/api/extraction/room", { "id" => "wilds:quarry" }))
    assert(r["deposits"].any? { |x| x["id"] == "quarry_vein" })
    sim = ok(studio(bob, "POST", "/api/extraction/simulate", { "activity" => "mining", "deposit" => "iron_vein", "skill" => 50, "trials" => 500 }))
    assert_equal 500, sim["success"], "this world's policy makes every attempt succeed"
    assert_operator sim["per_cycle"], :>, 1
    before = qty("quarry_vein")
    sim = ok(studio(bob, "POST", "/api/extraction/simulate", { "activity" => "mining", "deposit" => "quarry_vein", "trials" => 100 }))
    assert_equal before, qty("quarry_vein"), "a simulation touches nothing"
    refute_nil sim
    assert_equal 403, studio(bob, "POST", "/api/extraction/admin", { "deposit" => "quarry_vein", "action" => "exhaust" })[0]
    ok(studio(ada, "POST", "/api/extraction/admin", { "deposit" => "quarry_vein", "action" => "set", "quantity" => 7, "why" => "test" }))
    assert_in_delta 7.0, qty("quarry_vein"), 0.01
    log = ok(studio(ada, "GET", "/api/extraction/log"))["log"]
    assert(log.any? { |e| e["action"] == "set" && e["by"] == "Studio:Ada" })
  end

  def test_builders_place_deposits_in_their_own_areas
    rboot
    area = @world.areas["wilds"]
    area.records["extraction_deposit"] = { "pond" => { "type" => "river_shoal", "room" => "wilds:depot", "name" => "a rain barrel" },
                                           "elsewhere" => { "type" => "river_shoal", "room" => "sanctum:hall" } }
    @engine.world_definitions_changed
    assert dep("wilds.pond"), "an area record places a deposit"
    assert_includes @ex.deposits_in(room("wilds:depot")).map(&:id), "wilds.pond"
    assert_nil dep("wilds.elsewhere")
    assert(@ex.defs.problems.any? { |p| p.include?("wilds.elsewhere") }, "only in that area")
  end

  # -- scale ----------------------------------------------------------------------------------------

  def test_many_deposits_stay_quick
    n = 5000
    extra = (1..n).map { |i| "deposit :big_#{i}, type: :t_cont, room: \"wilds:depot\", initial: 0\n" }.join
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    rboot(extra)
    boot = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
    @ex.monitor # (a deposit's clock starts the first time it is looked at)
    hours(1)
    t1 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    all = @ex.monitor
    settle = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t1
    assert_operator all.size, :>=, n
    assert_in_delta 10.0, qty("big_4321"), 0.01
    xrestart(PACKS + %w[xregen])
    assert_in_delta 10.0, qty("big_4321"), 0.01
    assert_operator boot, :<, 30
    assert_operator settle, :<, 5, "working out #{n} deposits"
  end
end
