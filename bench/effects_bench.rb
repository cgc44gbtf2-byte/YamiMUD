# frozen_string_literal: true

# Equipment appearance effects costs (0.24.0): an item's effects (cached
# and rebuilt), a wearer's, what an observer sees, a description with and
# without effects, the activation check an equipment refresh runs, and the
# refresh itself.
#
#   ruby -Ilib -Itest bench/effects_bench.rb
#
# Each figure is microseconds per operation (median of 5 batches). The
# baseline rows load the same packs without the effects pack.
require "test_helper"
require_relative "../test/appearance_support"

class EffectsBench < Minitest::Test
  include AppearanceSupport

  BASE = %w[example worldkit rpg resources equipment combat appearance vehicles economy advancement].freeze

  def measure(n, batches: 5)
    times = Array.new(batches) do
      GC.start
      t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      n.times { yield }
      (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) / n * 1e6
    end
    times.sort[batches / 2]
  end

  def outfit(a)
    s = @world.spawn("armory:steel_sword", into: a)
    m = @world.spawn("armory:mail_hauberk", into: a)
    r = @world.spawn("armory:silver_ring", into: a)
    [s, m, r].each { |i| @g.equip(a, i, force: true) }
    @g.change_item(s) { |g| g["enh"] = { "refinement" => 15, "ascension" => 1 } }
    @g.change_item(m) { |g| g["enh"] = { "refinement" => 15 } }
    [s, m, r]
  end

  def run_set(label, out)
    a = person("Aria", attrs: { "presentation" => "woman" })
    @rpg.set_base(a, :strength, 40)
    b = person("Bram", attrs: { "presentation" => "man" })
    s, = outfit(a)
    out["#{label} describe (cached)"] = measure(5000) { @a.describe(a, b) }
    out["#{label} describe (rebuilt)"] = measure(500) { @a.bump(a); @a.describe(a, b) }
    out["#{label} refresh"] = measure(1000) { @g.refresh(a) }
    shard = @world.spawn("forgehall:essence_shard", into: a.room)
    out["#{label} stack key (plain)"] = measure(20_000) { @g.stack_key(shard) }
    return unless @a.effects_on?

    fancy = @world.spawn("forgehall:essence_shard", into: a.room)
    @a.apply_effect(fancy, :starlight)
    @a.change_item_fx(fancy) { |fx| fx["custom"] = { "starlight" => { "colors" => %w[azure] } } }
    out["#{label} stack key (customized)"] = measure(20_000) { @g.stack_key(fancy) }
    floor = @world.spawn("effects:runed_blade", into: a.room)
    out["#{label} floor item tag, observer"] = measure(5000) { @a.item_tag(floor, b) }
    out["#{label} floor item look lines, observer"] = measure(5000) { @a.item_effect_lines(floor, b) }

    out["#{label} item effects (cached)"] = measure(20_000) { @a.item_effects(s) }
    out["#{label} item effects (rebuilt)"] = measure(2000) { s.instance_variable_set(:@fx_cache, nil); @a.item_effects(s) }
    out["#{label} wearer effects"] = measure(5000) { @a.wearer_effects(a) }
    out["#{label} visible to an observer"] = measure(5000) { @a.visible_effects(a, b) }
    out["#{label} GMCP payload"] = measure(2000) { @a.effects_payload(a, b, :full) }
    out["#{label} activation check"] = measure(2000) { @a.fx_check(a) }
  end

  # A busy room (0.25.0): 6 characters (some vampires with halos), 4
  # companions, 3 evolved horses on the move, 2 powered mechs; one
  # observer's room listing, every description and every GMCP look.
  def scene(label, out)
    r = @world.room("wardrobe:dressing")
    viewer = person("Watcher", attrs: { "presentation" => "man" })
    people = Array.new(6) { |i| person("P#{i}", attrs: { "presentation" => "woman" }) }
    on = @a.effects_on?
    people.each_with_index do |c, i|
      next unless on

      @a.transform(c, :vampire) if i.even?
      @a.apply_entity_effect(c, :radiant_halo) if i < 3
    end
    wolves = Array.new(4) { @world.spawn(on ? "effects:shadow_wolf" : "arena:wolf", into: r) }
    horses = Array.new(3) { @world.spawn("motorpool:horse", into: r).tap { |h| h["evolution"] = 4 } }
    mechs = Array.new(2) { @world.spawn("motorpool:war_mech", into: r).tap { |m| @engine.vehicles.power_on(m) } }
    all = people + wolves + horses + mechs
    horses.each { |h| @a.fx_moved(h) } if on
    out["#{label} scene: room listing (15 entities)"] = measure(300) { Commands::Views.room(r, viewer) }
    out["#{label} scene: every description, cached"] = measure(300) { all.each { |e| @a.describe(e, viewer) } }
    out["#{label} scene: every description, rebuilt"] = measure(30) { all.each { |e| @a.bump(e); @a.describe(e, viewer) } }
    out["#{label} scene: every GMCP look"] = measure(100) { all.each { |e| @a.look_payload(viewer, e, "x") } }
    return unless on

    out["#{label} scene: every entity's effects (memoized)"] = measure(1000) { all.each { |e| @a.wearer_effects(e) } }
    out["#{label} scene: every entity's effects (rebuilt)"] = measure(100) { all.each { |e| e.instance_variable_set(:@fx_wearer, nil); @a.wearer_effects(e) } }
    out["#{label} scene: activation checks"] = measure(100) { all.each { |e| @a.fx_check(e) } }
  end

  def test_bench
    out = {}
    aboot(BASE)
    run_set("baseline", out)
    scene("baseline", out)
    @engine.shutdown!
    aboot(BASE + %w[effects])
    run_set("effects", out)
    scene("effects", out)
    w = out.keys.map(&:size).max
    puts
    out.each { |k, v| puts format("%-#{w}s %8.1f µs", k, v) }
    path = File.join(__dir__, "results", "effects-#{YamiMUD::VERSION}.txt")
    File.write(path, out.map { |k, v| format("%-#{w}s %8.1f us", k, v) }.join("\n") + "\n")
  end
end
