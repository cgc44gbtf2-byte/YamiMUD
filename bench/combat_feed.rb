# frozen_string_literal: true

# (1.0.12) What the combat feed costs: ten prepared players in one room
# against Ashmaw for two minutes, every reader in the given modes, timing
# Combat::Presentation#strike_messages (everything told for one strike, to
# every reader) and the feed's own tick.
#
#   ruby -Ilib -Itest bench/combat_feed.rb [modes]   # e.g. "standard" or "compact standard cinematic detailed technical"
#
# Measured on 2 CPUs (docs/reports/1.0.12-combat-presentation.md): 1.0.11's
# strike messages 476 µs a strike (all standard); 1.0.12, all standard
# about 640 µs; all five modes at once 0.7-1.1 ms; the tick 30-50 µs.

require "test_helper"
require "ashen_dominion_support"

MODES = (ARGV.first || "standard").split
ARGV.clear

class BenchCombatFeed < Minitest::Test
  include AshenDominionSupport

  TIMES = Hash.new { |h, k| h[k] = [] }

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def test_feed_cost
    ad_boot
    room = @world.room("ad_wastes:old_highway")
    ps = %w[Aria Brin Cato Dara Eli Fenn Gale Hale Ivo Jun].map { |n| prepare!(ad_char(n)) }
    ps.each { |x| @world.place_character(x, room) }
    party = @engine.parties.create(ps.first)
    ps.drop(1).each { |x| @engine.parties.join!(party, x, via: "bench") }
    ps.each_with_index do |x, i|
      YamiMUD::Presentation::Prefs.set(@engine, x, "combat", MODES[i % MODES.size])
      x.define_singleton_method(:send_text) { |_t| nil }
    end
    @c.singleton_class.prepend(Module.new do
      define_method(:strike_messages) do |a, o|
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        super(a, o)
        TIMES[:strike] << Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
      end
      define_method(:feed_tick) do
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        super()
        TIMES[:tick] << Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
      end
    end)
    boss = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(boss)
    ps.each { |x| @c.engage(x, boss) }
    120.times do
      4.times do
        advance(0.25)
        @c.run_timeline
      end
      ps.each { |x| @c.engage(x, boss) if boss.world && @c.send(:alive?, boss) && !@c.engaged?(x) && @c.send(:alive?, x) }
    end
    report("strike_messages (#{MODES.join(', ')}, 10 players)", TIMES[:strike])
    report("feed tick", TIMES[:tick])
    refute_empty TIMES[:strike]
  end

  def report(label, list)
    s = list.sort
    us = ->(x) { (x * 1e6).round }
    puts format("%-50s n=%d mean=%dus p50=%dus p99=%dus max=%dus", label, s.size, us.(s.sum / s.size), us.(s[s.size / 2]),
                us.(s[(s.size * 0.99).floor]), us.(s.last))
  end
end
