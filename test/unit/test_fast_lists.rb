# frozen_string_literal: true

require_relative "../test_helper"
require "bundled_support"

# The quick answers about techniques (1.0.31) are the full ones: `score`
# and a mistyped command used to work out why each of a thousand techniques
# is locked, only to throw it away.
class TestFastLists < Minitest::Test
  include BundledSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    full_boot
  end

  def teardown
    @engine&.shutdown!
    super
  end

  def assert_same_answers(c, who)
    full = @rpg.techniques_for(c)
    assert_equal full.select { |_, s, _| s == :learned }.map { |t, _, _| t.id }, @rpg.known_techniques(c).map(&:id), who
    assert_equal full.select { |_, s, _| %i[learned access lent].include?(s) }.map { |t, _, _| t.id }, @rpg.techniques_at_hand(c).map(&:id), who
    memo = {}
    ids = @c.defs.all(:action).values.map(&:id)
    slow = ids.select { |id| @rpg.technique_check(c, id).nil? }
    assert_equal slow, ids.select { |id| @rpg.technique_usable?(c, id, memo) }, "#{who}, one list"
    assert_equal slow, ids.select { |id| @rpg.technique_usable?(c, id) }, "#{who}, one at a time"
    full.map { |_, s, _| s }.tally
  end

  def test_they_agree_with_the_full_check
    seen = Hash.new(0)
    count = ->(h) { h.each { |k, v| seen[k] += v } }
    c = full_char("Fresh")
    count.(assert_same_answers(c, "a new character"))
    rng = Random.new(31)
    skills = @rpg.defs.techniques.values.flat_map { |t| t.skills.keys }.uniq.sort
    12.times do |i|
      c = full_char("Mixed#{('a'..'l').to_a[i]}")
      skills.sample(25, random: rng).each do |s|
        @rpg.learn_skill(c, s, via: "test", force: true) unless @rpg.learned_skill?(c, s)
        @rpg.award_skill_xp(c, s, rng.rand(1000), source: "test")
      end
      STATS.each { |s| @rpg.set_base(c, s.to_sym, 10 + rng.rand(20)) }
      @rpg.defs.techniques.values.sample(8, random: rng).each { |t| @rpg.learn_technique(c, t.id, via: "test", force: true) }
      count.(assert_same_answers(c, "a mixed character, wearing its kit"))
      c.items.each { |it| @g.unequip(c, it) rescue nil }
      count.(assert_same_answers(c, "the same, wearing nothing"))
      # something lent for a while
      lent = skills.reject { |s| @rpg.learned_skill?(c, s) }.first(8)
      lent.each { |s| @rpg.grant_skill_access(c, s, source: "test", value: 1000) }
      count.(assert_same_answers(c, "the same, with skills lent"))
    end
    assert_operator seen[:learned], :>, 50
    assert_operator seen[:locked], :>, 50
    assert_operator seen[:available], :>, 50, "every kind of answer was compared: #{seen}"
  end

  # The spelling distance against the plain textbook form of it.
  def test_the_spelling_distance
    plain = lambda do |a, b, limit|
      d = Array.new(a.size + 1) { |i| [i] + [0] * b.size }
      (0..b.size).each { |j| d[0][j] = j }
      (1..a.size).each do |i|
        (1..b.size).each do |j|
          d[i][j] = [d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)].min
          d[i][j] = [d[i][j], d[i - 2][j - 2] + 1].min if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]
        end
      end
      d[a.size][b.size] <= limit ? d[a.size][b.size] : nil
    end
    rng = Random.new(7)
    word = -> { Array.new(rng.rand(0..9)) { %w[a b c d é].sample(random: rng) }.join }
    4000.times do
      a = word.()
      b = word.()
      limit = rng.rand(1..3)
      want = plain.(a, b, limit)
      got = Commands::Suggestions.distance(a, b, limit)
      want.nil? ? assert_nil(got, "#{a} #{b} #{limit}") : assert_equal(want, got, "#{a} #{b} #{limit}")
    end
  end
end
