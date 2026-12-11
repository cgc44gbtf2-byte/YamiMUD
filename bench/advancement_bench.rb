# frozen_string_literal: true

# Equipment advancement costs (0.23.0): item views with attribute scaling,
# equipment refreshes with resonance, and the operations themselves.
#
#   ruby -Ilib -Itest bench/advancement_bench.rb
#
# Each figure is microseconds per operation (median of 5 batches). The
# baseline rows load the same packs without the advancement pack.
require "test_helper"
require_relative "../test/advancement_support"

class AdvancementBench < Minitest::Test
  include AdvancementSupport

  def measure(n, batches: 5)
    times = Array.new(batches) do
      GC.start
      t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      n.times { yield }
      (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t) / n * 1e6
    end
    times.sort[batches / 2]
  end

  def kit(a, levels)
    items = %w[armory:steel_sword armory:mail_hauberk armory:round_shield armory:silver_ring armory:leather_coat].map { |p| give(a, p) }
    items.each { |i| @g.change_item(i) { |g| g["enh"] = levels } unless levels.empty? }
    items
  end

  def test_bench
    out = {}
    # baseline: equipment without the advancement pack
    boot(%w[example worldkit rpg resources equipment combat vehicles economy])
    a = hero("Base", "armory:smithy", stats: { strength: 40 })
    items = kit(a, {})
    items.each { |i| YamiMUD.best_effort("bench") { @g.equip(a, i) } }
    sword = items.first
    @g.change_item(sword) { |g| g["dur"] = 99 } # (state of its own: a real rebuild, not the shared view)
    out[:view_rebuild_plain] = measure(2000) { sword.gear_changed!; @g.view(sword) }
    out[:refresh_5_worn_base] = measure(500) { @g.state(a).signature = nil; @g.refresh(a) }
    @engine.shutdown!

    adv_boot
    a = hero("Ana", stats: { strength: 40 })
    items = kit(a, { "refinement" => 12, "ascension" => 2 })
    items.each { |i| YamiMUD.best_effort("bench") { @g.equip(a, i) } }
    sword = items.first
    out[:view_rebuild_2_tracks_scaled] = measure(2000) { sword.gear_changed!; @g.view(sword) }
    @g.instance_variable_set(:@attr_memo, nil)
    out[:view_rebuild_scaled_cold] = measure(200) { @g.instance_variable_set(:@attr_memo, nil); sword.gear_changed!; @g.view(sword) }
    out[:view_cached] = measure(20_000) { @g.view(sword) }
    out[:refresh_5_worn_resonance] = measure(500) { @g.state(a).signature = nil; @g.refresh(a) }
    out[:resonance_compute_5] = measure(2000) { @g.compute_resonance(a, @g.state(a).active) }
    out[:quote] = measure(2000) { @g.advancement_quote(a, sword, @g.defs.enhancement("refinement")) }

    b = hero("Bea", stats: { strength: 40 })
    give(b, "armory:iron_ingot", 200_000)
    s = give(b, "armory:steel_sword")
    t = @g.defs.enhancement("refinement")
    n = 0
    out[:advance] = measure(200) do
      Gear::ItemData.change(s) { |g| g.delete("enh") } if (n += 1) % 5 == 0 # (stay in the novice tier)
      @g.advance(b, s, t.id, seed: 1)
    end
    out[:deposit] = measure(2000) { @g.deposit_resource(b, "essence", 0.001) }
    jar = give(b, "forgehall:soul_jar")
    @g.deposit_resource(b, "essence", 900)
    out[:resource_transfer] = measure(1000) { @g.transfer_resource(b, b, jar, "essence", 0.01) }
    out.each { |k, v| puts format("BENCH %-30s %9.1f us", k, v) }
  end
end
