# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../bundled_support"

# (1.1.2) Queues whose replaced entries wait for their time: they are cleared
# as they grow, and nothing that still counts is lost.
class TestQueuesStaySmall < Minitest::Test
  include BundledSupport

  def test_trimming_keeps_what_counts_in_order
    h = YamiMUD::World::MinHeap.new
    rng = Random.new(5)
    live = {}
    20_000.times do |i|
      key = rng.rand(50)
      live[key] = i
      h.push(rng.rand(1000), [key, i])
      h.trim { |k, n| live[k] == n }
      assert_operator h.size, :<=, 1024 + 101
    end
    left = []
    left << h.pop until h.empty?
    assert_equal live.to_a.sort, left.select { |k, n| live[k] == n }.sort, "each key's last entry is there"
    h2 = YamiMUD::World::MinHeap.new
    3000.times { |i| h2.push(i % 7, i) }
    h2.trim(&:even?)
    out = []
    out << h2.pop until h2.empty?
    assert_equal 1500, out.size
    assert_equal out.map { |i| i % 7 }.sort, out.map { |i| i % 7 }, "still in order of priority"
  end

  def test_decisions_and_thresholds_do_not_pile_up
    full_setup
    own_pack!
    full_boot(%w[bundledtest])
    me = full_char("Yami", "arena:yard")
    prepare!(me)
    heap = @rpg.instance_variable_get(:@threshold_heap)
    5000.times { |i| @rpg.set_resource(me, :stamina, 5 + (i % 2)) }
    assert_operator heap.size, :<, 1200
  end
end
