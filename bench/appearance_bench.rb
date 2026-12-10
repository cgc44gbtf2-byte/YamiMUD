# frozen_string_literal: true

# Appearance costs (docs/APPEARANCE.md, "Performance"): run with
#   ruby -Ilib -Itest bench/appearance_bench.rb
require "test_helper"
require_relative "../test/appearance_support"

class AppearanceBench < Minitest::Test
  include AppearanceSupport

  def measure(n)
    GC.start
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    n.times { yield }
    (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) / n * 1e6
  end

  def test_bench
    aboot(policy: "recognition: :introductions")
    room = @world.room("wardrobe:dressing")
    people = Array.new(20) do |i|
      person("P#{i}", attrs: { "presentation" => %w[man woman person][i % 3], "hair_color" => %w[red black silver][i % 3],
                               "height" => 150 + i * 3, "eye_color" => "grey", "build" => "lean" })
    end
    people.first(10).each { |p| wear(p, "wardrobe:black_coat") && wear(p, "wardrobe:leather_vest") }
    obs = people.first
    target = people[1]
    out = {}
    out[:short_cached] = measure(20_000) { @a.short(target) }
    out[:display_name] = measure(20_000) { @a.display_name(target, obs) }
    out[:describe_cached] = measure(5_000) { @a.describe(target, obs) }
    out[:describe_uncached] = measure(2_000) { @a.instance_variable_get(:@cache).clear; @a.describe(target, obs) }
    out[:room_listing_20] = measure(1_000) { Commands::Views.room(room, obs) }
    msg = "#{target.pn} arrives from the north."
    out[:resolve_one_reader] = measure(20_000) { @a.resolve(msg, obs) }
    out[:resolve_50_readers] = measure(500) { 50.times { |i| @a.resolve(msg, people[i % 20]) } }
    plain = "Nobody arrives from the north."
    out[:resolve_no_marker] = measure(100_000) { @a.resolve(plain, obs) }
    out.each { |k, v| puts format("BENCH %-20s %9.1f us", k, v) }
  end
end
