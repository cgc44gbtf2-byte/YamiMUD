# frozen_string_literal: true

require "test_helper"
require_relative "../party_support"

# (1.0.11) Contribution to a defeat (docs/COMBAT.md#contribution): damage
# dealt, damage taken from the victim, healing and other support, through
# merged engagements, several enemies at once, parties, companions and a
# disconnect; and the ways support could be gamed: refreshing a buff,
# healing strangers or enemies, healing more than was lost, unrelated
# fights merging, and a companion and its owner rewarded twice.
class TestCombatContribution < Minitest::Test
  include PartySupport

  POLICY = <<~RUBY
    reward_policy :shared_test, distribution: :contribution, min_share: 1, purse: false, loot: false,
                                contribution: { damage: 1, taken: 0.5, support: 1 }
    combat_policy reward: :shared_test
  RUBY

  def cboot(extra = "")
    pack("ctrib", POLICY + extra)
    pboot(PACKS + ["ctrib"])
    @rewards = []
    @engine.events.subscribe(:combat_reward_distributed, owner: :test) { |e| @rewards << e }
  end

  def reward_for(victim) = @rewards.find { |e| e[:victim].equal?(victim) }
  def part(victim, who, kind) = reward_for(victim)[:contribution].dig(who.id, kind).to_f

  # A fight: `fighters` attack `victim`; each line of `hits` is [attacker, target, amount].
  def fight(pairs)
    pairs.each { |a, b| @c.engage(a, b) }
  end

  def hit(victim, attacker, n) = @c.engagement_of(victim).note_damage(victim, attacker, n)

  # -- merged engagements ------------------------------------------------------------------------------

  # The defect: merging two engagements kept damage but dropped the support
  # recorded in the smaller one, so a healer lost their part.
  def test_support_survives_a_merge
    cboot
    ann, hal = %w[Ann Hal].map { |n| player(n) }
    ben, cid = %w[Ben Cid].map { |n| player(n, "arena:ring") }
    party_of(ann, hal)
    x = npc
    y = npc("arena:dummy", "arena:ring")
    z = npc("arena:dummy", "arena:ring")
    fight([[ann, x]])                      # small engagement: Ann and X, in the yard
    fight([[ben, y], [cid, z], [ben, z]])  # a bigger one in the ring
    hit(x, ann, 40)
    hit(ann, x, 30)
    assert @c.note_support(hal, ann, 25), "healing a party member in a fight"
    small = @c.engagement_of(ann)
    refute small.equal?(@c.engagement_of(ben)), "two separate fights"
    fight([[ann, y]])                      # Ann joins the other fight: the two merge
    merged = @c.engagement_of(ann)
    refute merged.equal?(small), "the small engagement was merged into the big one"
    assert merged.equal?(@c.engagement_of(ben))
    @c.defeat!(x, by: ann)
    assert_in_delta 40, part(x, ann, "damage"), 0.01, "damage kept"
    assert_in_delta 30, part(x, ann, "taken"), 0.01, "damage taken kept"
    assert_in_delta 25, part(x, hal, "support"), 0.01, "healing kept through the merge"
    assert_includes reward_for(x)[:shares].keys, hal.id, "the healer shares without striking"
  end

  # Support given to someone who fought a different enemy is no part of
  # this enemy's defeat, however the engagements were merged.
  def test_unrelated_fights_merging_share_nothing
    cboot
    ann, hal = %w[Ann Hal].map { |n| player(n) }
    ben = player("Ben", "arena:ring")
    party_of(ann, hal)
    x = npc
    y = npc("arena:dummy", "arena:ring")
    fight([[ann, x], [ben, y]])
    refute @c.engagement_of(ann).equal?(@c.engagement_of(ben))
    hit(x, ann, 30)
    hit(ann, x, 20)
    hit(y, ben, 50)
    @c.note_support(hal, ann, 20)
    fight([[ben, x]]) # the fights merge
    @c.defeat!(y, by: ben)
    assert_equal 0.0, part(y, hal, "support"), "Hal helped against X, not Y"
    refute_includes reward_for(y)[:shares].keys, hal.id
    @c.defeat!(x, by: ann)
    assert_in_delta 20, part(x, hal, "support"), 0.01
  end

  # Several enemies at once: each defeat counts only what was done in it.
  def test_several_enemies_each_their_own_contribution
    cboot
    ann, ben = %w[Ann Ben].map { |n| player(n) } # (no party: a party shares its members' part by its own rules)
    x = npc
    y = npc
    fight([[ann, x], [ann, y], [ben, y]])
    hit(x, ann, 60)
    hit(y, ann, 10)
    hit(y, ben, 70)
    hit(ben, y, 40)
    @c.defeat!(x, by: ann)
    @c.defeat!(y, by: ben)
    assert_equal [ann.id], reward_for(x)[:shares].keys
    assert_in_delta 70, part(y, ben, "damage"), 0.01
    assert_in_delta 40, part(y, ben, "taken"), 0.01
    assert_in_delta 10, part(y, ann, "damage"), 0.01
  end

  # -- what isn't support --------------------------------------------------------------------------------

  def test_strangers_enemies_oneself_and_bystanders_are_not_supported
    cboot
    ann, hal, xan = %w[Ann Hal Xan].map { |n| player(n) }
    x = npc
    fight([[ann, x]])
    refute @c.note_support(hal, ann, 20), "a stranger (no party, not in the fight) healing a fighter is not support"
    refute @c.note_support(ann, ann, 20), "nor healing oneself"
    refute @c.note_support(hal, xan, 20), "nor healing someone who isn't fighting"
    refute @c.note_support(ann, x, 20), "nor healing the enemy"
    party_of(ann, hal)
    assert @c.note_support(hal, ann, 20)
    room.set_flag("pvp")
    fight([[hal, xan]])
    refute @c.note_support(xan, hal, 20), "nor someone one is fighting"
  end

  # Healing counts up to the harm the ally suffered, and all support
  # together no more than the damage the enemy received: refreshing a buff,
  # topping up health that was never lost, or drawing a fight out to heal
  # more earn nothing more.
  def test_support_is_bounded_by_the_fight
    cboot
    ann, hal = %w[Ann Hal].map { |n| player(n) }
    party_of(ann, hal)
    x = npc
    fight([[ann, x]])
    hit(x, ann, 50)
    hit(ann, x, 15)
    10.times { @c.note_support(hal, ann, 30) } # 300 healed, 15 lost
    @c.defeat!(x, by: ann)
    assert_in_delta 15, part(x, hal, "support"), 0.01, "healing counted up to the harm suffered"

    y = npc
    fight([[ann, y]])
    hit(y, ann, 10)
    hit(ann, y, 200)
    @c.note_support(hal, ann, 200)
    @c.defeat!(y, by: ann)
    assert_in_delta 10, part(y, hal, "support"), 0.01, "no more support than the enemy took damage"
  end

  # (Refreshing a buff: test/unit/test_ashen_dominion_campaign.rb, with a real technique.)

  # -- companions, parties, disconnects ---------------------------------------------------------------------

  def test_a_companion_and_its_owner_are_rewarded_once
    cboot
    ann, ben = %w[Ann Ben].map { |n| player(n) }
    party_of(ann, ben)
    wolf = @engine.companions.grant!(ann, "wolf_pup", source: "test")
    x = npc
    fight([[ann, x], [wolf, x], [ben, x]])
    hit(x, ann, 20)
    hit(x, wolf, 30)
    hit(x, ben, 50)
    refute @c.note_support(ann, wolf, 20), "healing one's own companion is not support (it is oneself, for rewards)"
    @c.defeat!(x, by: wolf)
    r = reward_for(x)
    assert_equal %w[c-ann c-ben], r[:shares].keys.sort, "the wolf's part is Ann's; it has no share of its own"
    assert_in_delta 50, part(x, ann, "damage"), 0.01, "Ann's and her wolf's damage, together, once"
    assert_equal 1, @rewards.count { |e| e[:victim].equal?(x) }, "one defeat, one reward"
  end

  def test_a_disconnected_fighter_keeps_their_part
    cboot
    ann, ben = %w[Ann Ben].map { |n| player(n) }
    x = npc
    fight([[ann, x], [ben, x]])
    hit(x, ann, 40)
    hit(x, ben, 40)
    go_offline(ann) # (link-dead: still in the world)
    @c.defeat!(x, by: ben)
    assert_equal %w[c-ann c-ben], reward_for(x)[:shares].keys.sort, "a dropped connection costs no one their part"
    assert_in_delta 40, part(x, ann, "damage"), 0.01
  end

  # A fight broken off and taken up again is one encounter: a foe that
  # slipped away and was caught again rewards everything done to it (found
  # while testing 1.0.11: 1.0.10 rewarded only the last exchange); after
  # five minutes it is a new fight.
  def test_a_resumed_fight_keeps_what_was_done
    cboot
    ann, hal = %w[Ann Hal].map { |n| player(n) }
    party_of(ann, hal)
    x = npc
    fight([[ann, x]])
    hit(x, ann, 60)
    hit(ann, x, 20)
    @c.note_support(hal, ann, 15)
    @c.leave(x) # (it breaks away: the engagement ends)
    refute @c.engaged?(ann)
    @t += 30
    fight([[ann, x]])
    hit(x, ann, 10)
    @c.defeat!(x, by: ann)
    assert_in_delta 70, part(x, ann, "damage"), 0.01, "before and after"
    assert_in_delta 20, part(x, ann, "taken"), 0.01
    assert_in_delta 15, part(x, hal, "support"), 0.01
    y = npc
    fight([[ann, y]])
    hit(y, ann, 40)
    @c.leave(y)
    @t += YamiMUD::Combat::Engagements::CARRY_SECONDS + 1
    fight([[ann, y]])
    hit(y, ann, 5)
    @c.defeat!(y, by: ann)
    assert_in_delta 5, part(y, ann, "damage"), 0.01, "a fight long over is not carried"
  end
end
