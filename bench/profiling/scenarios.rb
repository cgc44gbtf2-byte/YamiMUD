# frozen_string_literal: true

# What bench/ips.rb and bench/memory.rb measure (1.0.30): the Ashen
# Dominion, all 25 packs, booted on a copy of the content in a temporary
# directory. Nothing listens on a port, nothing is loaded by a server, and
# the same seeds are used each time, so two runs do the same work.
#
#   BenchScenarios.open do |s|
#     s.names              # => ["command_parsing", ...]
#     s.prepare("combat")  # => a lambda doing one unit of that work
#   end
$LOAD_PATH.unshift(File.expand_path("../../lib", __dir__), File.expand_path("../../test", __dir__))
require "minitest"
Minitest.define_singleton_method(:autorun) { nil } # (the tests' helpers are used, no test is run)
require "test_helper"
require "ashen_dominion_support"

class BenchScenarios < Minitest::Test
  include AshenDominionSupport

  # name => what one unit is
  UNITS = {
    "command_parsing" => "a typed line: found, checked and run ('time')",
    "command_unknown" => "a line that is no command (spelling hint included)",
    "movement" => "one step between two rooms, events and all",
    "statistics" => "eight statistics of one character, after a change",
    "combat" => "one strike, resolved",
    "technique" => "one technique's effects and hooks",
    "npc_ai" => "one decision of an autonomous NPC",
    "companion_ai" => "a companion following its owner through an exit",
    "gmcp" => "Char.Vitals, Char.Resources and Char.Combat built and written as JSON",
    "extraction" => "one cycle of mining started, finished and paid out",
    "events" => "one event to every subscriber the packs have",
    "persistence" => "a character and all they carry as saved JSON",
    "equipment" => "a weapon taken off and put on, everything worked out again",
    "npc_spawning" => "a creature made, readied and removed",
    "sessions" => "one screen laid out for a client (the score sheet)",
    "content_loading" => "the Ashen Dominion pack read and checked (seconds each)"
  }.freeze

  def self.open
    s = new("scenarios")
    s.setup
    s.start
    yield s
  ensure
    s&.finish
  end

  def names = UNITS.keys
  attr_reader :engine

  def start
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    Kernel.srand(1)
    ad_boot
    @hero = prepare!(ad_char("Aria", profs: %w[swordsmanship mining]))
    @road = @world.room("ad_wastes:old_highway")
    @world.place_character(@hero, @road)
    quiet(@hero)
  end

  def finish
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    (@tmpdirs || []).each { |d| FileUtils.rm_rf(d) }
  end

  # Time passes, and what the server does on its own clock is done: due
  # timers, the combat timeline. Without it, queues only that clock empties
  # would look like leaks.
  def tick(seconds = 1)
    @top_up&.call
    advance(seconds)
    @c.run_timeline
  end

  # Everything put off is done and saved, as it is by the next autosave
  # (until then the world remembers what changed, destroyed things too).
  def settle
    120.times { tick }
    @engine.save_all!
    @engine.completions.drain
  end

  # A lambda that does one unit; what it needs is made here, unmeasured.
  def prepare(name)
    raise ArgumentError, "no scenario #{name.inspect} (#{names.join(', ')})" unless UNITS.key?(name)

    send(:"scenario_#{name}")
  end

  private

  # Nothing sent is kept: the tests' stand-in for a client remembers it all,
  # which would look like a leak.
  def quiet(char)
    char.define_singleton_method(:send_text) { |_t| nil }
    char.session.define_singleton_method(:gmcp) { |_pkg, _data| nil }
    char
  end

  def scenario_command_parsing
    sess = @hero.session
    -> { sess.lines.clear; @engine.dispatcher.dispatch(sess, "time") }
  end

  def scenario_command_unknown
    sess = @hero.session
    -> { sess.lines.clear; @engine.dispatcher.dispatch(sess, "xyzzle the thing") }
  end

  def scenario_movement
    walker = quiet(ad_char("Walker"))
    ex = @road.exits.values.find { |e| @world.room(e.to) && !e.closed? }
    rooms = [@world.room(ex.to), @road]
    @world.place_character(walker, @road)
    i = -1
    -> { @world.move_actor(walker, rooms[(i += 1) % 2]) }
  end

  def scenario_statistics
    v = 20
    -> { @rpg.set_base(@hero, :strength, v = v == 20 ? 21 : 20); ADVANCED_STATS.each { |s| @rpg.value(@hero, s.to_sym) } }
  end

  def foe
    m = @world.spawn("ad_catalog:ashmaw", into: @road)
    @rpg.ensure_stats(m)
    m
  end

  def scenario_combat
    boss = foe
    @c.engage(@hero, boss)
    full = @rpg.resource_max(boss, :health)
    drained = %i[health stamina energy hydration].select { |x| @rpg.resource_max(@hero, x).to_f.positive? }
    @top_up = lambda do
      @rpg.set_resource(boss, :health, full)
      drained.each { |x| @rpg.set_resource(@hero, x, @rpg.resource_max(@hero, x)) }
    end
    lambda do
      @top_up.call
      a = @c.act(@hero, "attack", target: boss, by: :ai)
      @c.strike(a, boss)
      @c.cancel(a, reason: :bench)
    end
  end

  def scenario_technique
    # (one that heals over time: effects, a cap, timed state)
    lib = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADLib")
    id = lib.const_get(:PROFS).values.flat_map { |p| Array(p["abilities"]) }.find { |a| a.dig("ad", "regen") }&.fetch("id")
    raise "no technique with a lasting effect" unless id

    -> { @engine.events.publish(:technique_used, entity: @hero, technique: id, action: id, act: nil) }
  end

  def scenario_npc_ai
    # (the packs' own NPCs keep routines; these are given minds: a home, work)
    proto = @world.create_prototype(@road.area, "bench_resident", "npc", "name" => "a resident")
    proto["mind"] = { "home" => @road.id, "work" => @road.id }
    minds = Array.new(20) { @world.spawn("ad_wastes:bench_resident", into: @road) }
    raise "the residents have no minds" unless minds.all? { |n| @engine.brain.attach(n) }

    i = -1
    -> { @engine.brain.think(minds[(i += 1) % minds.size]) }
  end

  def scenario_companion_ai
    owner = quiet(ad_char("Keeper"))
    ex = @road.exits.values.find { |e| @world.room(e.to) && !e.closed? }
    rooms = [@world.room(ex.to), @road]
    @world.place_character(owner, @road)
    cs = @engine.companions
    pet = cs.companions_of(owner).first or raise "no companion"
    pet.move_to(@road)
    i = -1
    -> { @world.move_actor(owner, rooms[(i += 1) % 2]) }
  end

  def scenario_gmcp
    lambda do
      JSON.generate(@rpg.vitals_payload(@hero))
      JSON.generate(@rpg.resources_payload(@hero))
      JSON.generate(@c.combat_payload(@hero))
    end
  end

  def scenario_extraction
    ex = @engine.extraction
    miner = quiet(ad_char("Digger", civ: "meridian_collective", profs: %w[mining prospecting]))
    @world.place_character(miner, @world.room("ad_fields:iron_teeth_quarry"))
    act = ex.activities_for_command("mine").first
    kit = miner.items.map(&:id)
    deposits = ex.deposits_in(miner.room).map(&:id)
    lambda do
      deposits.each { |d| ex.restore(d, 50) } # (so that it never runs out)
      %i[stamina energy].each { |x| @rpg.set_resource(miner, x, @rpg.resource_max(miner, x)) }
      ex.begin_activity(miner, act, "", cycles: 1)
      ex.finish_cycle(ex.project_of(miner)) if ex.busy?(miner)
      ex.stop_project(miner, quiet: true) if ex.busy?(miner)
      miner.items.reject { |i| kit.include?(i.id) }.each { |i| @world.destroy(i) }
    end
  end

  def scenario_events = -> { @engine.events.publish(:after_move, actor: @hero, from: @road, to: @road, exit: @road.exits.values.first) }

  def scenario_persistence = -> { JSON.generate(@hero.to_h) }

  def scenario_equipment
    sword = @g.worn_items(@hero).keys.find { |i| @g.view(i).weapon }
    -> { @g.unequip(@hero, sword); @g.equip(@hero, sword, force: true) }
  end

  def scenario_npc_spawning
    lambda do
      m = @world.spawn("ad_catalog:sand_jackal", into: @road)
      @rpg.ensure_stats(m)
      @world.destroy(m)
    end
  end

  def scenario_sessions
    sess = @hero.session
    -> { sess.lines.clear; @engine.dispatcher.dispatch(sess, "score") }
  end

  def scenario_content_loading = -> { @engine.loader.check("ashen_dominion") }
end
