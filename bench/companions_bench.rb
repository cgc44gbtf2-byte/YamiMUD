# frozen_string_literal: true

# Companion costs (0.26.0): what companions cost when nothing happens (the
# framework is event-driven: no loop over companions), what each owner
# action costs, and what the world pays with many of them.
#
#   ruby -Ilib -Itest bench/companions_bench.rb
#   COMPANIONS_BENCH_OWNERS=500 ruby -Ilib -Itest bench/companions_bench.rb
#
# Figures are microseconds per operation (median of 5 batches) unless the
# row says otherwise. "baseline" rows load the same packs without the
# companions pack (the system is dormant there).
require "test_helper"
require_relative "../test/companion_support"

class CompanionsBench < Minitest::Test
  include CompanionSupport

  BASE = (CPACKS - %w[companions]).freeze

  def measure(n, batches: 5)
    times = Array.new(batches) do
      GC.start
      t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      n.times { yield }
      (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) / n * 1e6
    end
    times.sort[batches / 2]
  end

  def wall
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) * 1000.0
  end

  def walk_cost(o)
    w = croom("stable").get_exit("west")
    e = croom("den").get_exit("east")
    measure(100) do
      o.move_to(croom("den"))
      @engine.events.publish(:after_move, actor: o, from: croom("stable"), to: croom("den"), exit: w)
      o.move_to(croom("stable"))
      @engine.events.publish(:after_move, actor: o, from: croom("den"), to: croom("stable"), exit: e)
    end / 2
  end

  def test_bench
    owners_n = ENV.fetch("COMPANIONS_BENCH_OWNERS", "200").to_i
    out = {}

    # -- baseline: the same packs, no companions -------------------------------------------------
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0.0
    cfg = Config.deep_merge({ "game" => { "content_packs" => BASE + %w[companions_world_only], "start_room" => "sanctum:hall" } }, {})
    pack("companions_world_only", "") # (no definitions: the companions area is not loaded either)
    @engine = Engine.new(build_config(@root, cfg))
    @engine.scheduler.instance_variable_set(:@clock, -> { @t })
    @engine.rpg.clock = -> { 1_800_000_000.0 + @t }
    @engine.boot!
    @world = @engine.world
    base_tasks = @engine.scheduler.size
    a = Character.new(id: "c-base", name: "Base", account_name: "base")
    @world.place_character(a, @world.room("sanctum:hall"))
    ex = @world.room("sanctum:hall").exits.values.first
    out["baseline: after_move event (no companions system)"] = measure(5000) do
      @engine.events.publish(:after_move, actor: a, from: a.room, to: a.room, exit: ex)
    end
    out["baseline: scheduler tasks (count)"] = base_tasks
    @engine.shutdown!

    # -- companions --------------------------------------------------------------------------------------------
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0.0
    out["boot with the companions pack (ms)"] = wall { cboot }
    @cs.rng = Dice.new(0.1)
    @world.geography.records["companion_storage"] = { "stable" => { "capacity" => 10_000 } } # (room for everyone's horses)
    out["definitions rebuild (ms)"] = wall { @cs.rebuild! }

    # Many owners, each with two active companions and three stabled.
    owners = Array.new(owners_n) { |i| owner("Own#{i}", "stable", money: 100_000) }
    made = 0
    refused = nil
    out["#{owners_n * 5} companions acquired (ms, total)"] = wall do
      owners.each do |o|
        2.times { @cs.grant!(o, "wolf_pup") && made += 1 }
        3.times do
          c = @cs.grant!(o, "warhorse")
          @cs.store!(o, c)
          made += 1
        end
      rescue ValidationError => e
        (refused ||= Hash.new(0))[e.message] += 1
      end
    end
    out["companions in the world (count)"] = made
    warn "refused: #{refused}" if refused
    # (everyone else goes elsewhere: the walks below are not broadcast to a crowd)
    hall = @world.room("sanctum:hall")
    owners.drop(1).each do |x|
      @cs.companions_of(x, "active").each { |c| c.move_to(hall) }
      x.move_to(hall)
    end
    out["companion timers while idle (count)"] = @engine.scheduler.tasks_for(:companions).size
    out["reindex + refresh of every companion (ms)"] = wall { @cs.reindex! }
    start_ms = wall { @cs.start }
    out["system start with every companion (ms)"] = start_ms
    out["companion timers after start (count)"] = @engine.scheduler.tasks_for(:companions).size
    t0 = @engine.scheduler.size
    idle = wall { advance(600) }
    out["ten idle minutes of game time, scheduler (ms)"] = idle
    out["scheduler tasks added in those minutes, all systems (count)"] = @engine.scheduler.size - t0
    out["companion timers after them (count)"] = @engine.scheduler.tasks_for(:companions).size
    nobody = Character.new(id: "c-nobody", name: "Nobody", account_name: "nobody")
    @world.place_character(nobody, @world.room("sanctum:hall"))
    hex = @world.room("sanctum:hall").exits.values.first
    out["after_move event, owner of nothing (compare with baseline)"] = measure(5000) do
      @engine.events.publish(:after_move, actor: nobody, from: nobody.room, to: nobody.room, exit: hex)
    end

    o = owners.first
    w = @cs.companions_of(o, "active").first
    out["owner walks with 2 followers (per step)"] = walk_cost(o)
    lone = owner("Lone", "stable", money: 0)
    out["owner without companions walks (per step)"] = walk_cost(lone)
    out["companions_of (5 companions)"] = measure(20_000) { @cs.companions_of(o) }
    out["status text"] = measure(2000) { Commands::Builtin::CompanionCommands.status_text(@cs, w, o) }
    out["need (lazy care)"] = measure(50_000) { @cs.need(w, "hunger") }
    out["obedience"] = measure(20_000) { @cs.obedience(w, o) }
    out["bond change"] = measure(20_000) { @cs.change_bond(w, 0.001, :bench) }
    out["experience (no level)"] = measure(20_000) { @cs.add_xp!(w, 0.001) }
    out["apply modifiers (unchanged)"] = measure(20_000) { @cs.apply_passives(w) }
    out["refresh (derived props, modifiers, mount)"] = measure(5000) { @cs.refresh(w) }
    2100.times { @world.spawn("companions:raw_meat", into: o) } # (they stack: one is taken each time)
    out["feed (one economy unit)"] = measure(400) { @cs.feed!(o, w, o.items.find { |i| i.proto_id == "companions:raw_meat" }) }
    out["extra combat actions (per AI decision)"] = measure(50_000) { @c.ext_value(:extra_actions, w) }
    out["combat side lookup (owner_of)"] = measure(50_000) { @c.ext_value(:owner_of, w) }
    foe = at("companions:wolf_cub")
    out["hostility with companions around (no assist)"] = measure(5000) { @cs.hostility(foe, owners.last) }
    payloads = measure(1000) { @cs.payloads(o) }
    out["protocol payloads for an owner (5 companions)"] = payloads
    out["summon + dismiss"] = measure(300) do
      @rpg.set_resource(o, :energy, 100)
      s = @cs.summon!(o, "fire_sprite")
      @cs.dismiss_summon!(s, reason: :quiet)
    end
    out["leave + return (stow and unstow 2)"] = measure(300) do
      @engine.events.publish(:character_leaving, character: o)
      @engine.events.publish(:character_login, character: o)
    end

    w_ = out.keys.map(&:size).max
    puts
    out.each { |k, v| puts format("%-#{w_}s %10.1f", k, v) }
    path = File.join(__dir__, "results", "companions-#{YamiMUD::VERSION}-#{owners_n}.txt")
    File.write(path, out.map { |k, v| format("%-#{w_}s %10.1f", k, v) }.join("\n") + "\n")
  end
end
