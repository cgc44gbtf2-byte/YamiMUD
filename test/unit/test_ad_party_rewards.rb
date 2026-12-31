# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"

# (1.0.40) A party beats a boss after one of them has fallen: the fallen one
# wakes at home, is told the fight goes on, and still gets what they earned
# (Legacy and the boss on their record), once. The rule itself:
# unit/test_parties_combat.rb.
class TestAdPartyRewards < Minitest::Test
  include AshenDominionSupport

  DEN = "ad_caverns:lithovore_den"

  def setup
    super
    ad_boot({ "combat" => { "mode" => "ad_rounds" } })
    @den = @world.room(DEN)
    @cs = %w[Arda Brin Corvo].map { |n| prepare!(ad_char(n)).tap { |c| @world.place_character(c, @den) } }
    p = @engine.parties.create(@cs[0])
    @cs.drop(1).each { |c| @engine.parties.join!(p, c, via: "test") }
    @den.npcs.dup.each { |n| @world.destroy(n) if n.proto_id == "ad_catalog:lithovore" }
    @boss = @world.spawn("ad_catalog:lithovore", into: @den)
    @rpg.ensure_stats(@boss)
    @cs.each { |c| @c.engage(c, @boss) }
    @reward = nil
    @engine.events.subscribe(:combat_reward_distributed, owner: :test) { |e| @reward = e if e[:victim].equal?(@boss) }
  end

  def aftermath(c)
    s = FakeSession.new(c, "player")
    @engine.dispatcher.dispatch(s, "aftermath")
    ANSI.strip(s.lines.join("\n")).gsub(/\s+/, " ")
  end

  def legacy(c) = @engine.gear.resource_balance(c, "legacy").to_i
  def beaten(c) = @engine.achievements.record_value(c, "ad_boss_lithovore").to_i

  # Struck down by the boss; the others hold on until they have woken.
  def fall!(c)
    @c.defeat!(c, by: @boss)
    120.times do
      advance(0.5)
      @c.run_timeline
      [@boss, *(@cs - [c])].each { |x| @rpg.set_resource(x, :health, @rpg.resource_max(x, :health)) }
      break if c.room && !c.room.equal?(@den) && !c.combat_data["def"]
    end
    refute_same @den, c.room
  end

  def win! = @c.defeat!(@boss, by: @cs[0])

  def test_who_fell_to_the_boss_shares_in_its_defeat
    @cs.each { |c| @c.engagement_of(@boss).note_damage(@boss, c, 200) }
    fall!(@cs[2])
    assert @engine.parties.fight_goes_on?(@cs[2])
    assert_match(/party is still fighting: if they win, you get the share you earned/, aftermath(@cs[2]))
    before = @cs.map { |c| legacy(c) }
    win!
    assert_equal @cs.map(&:id).sort, @reward[:shares].keys.sort
    gained = @cs.map { |c| legacy(c) }.zip(before).map { |a, b| a - b }
    assert_operator gained[2], :>, 0
    assert_equal [1, 1, 1], @cs.map { |c| beaten(c) }
    refute @engine.parties.fight_goes_on?(@cs[2])
    refute_match(/still fighting/, aftermath(@cs[2]))
  end

  def test_who_walked_away_or_did_nothing_does_not
    a, b, c = @cs
    [a, b].each { |x| @c.engagement_of(@boss).note_damage(@boss, x, 300) }
    fall!(c)
    @c.leave(b, reason: :left)
    @world.move_actor(b, @world.room("ad_frontier:concord_square"), silent: true)
    win!
    assert_equal [a.id], @reward[:shares].keys
    assert_equal [1, 0, 0], [beaten(a), beaten(b), beaten(c)]
  end
end
