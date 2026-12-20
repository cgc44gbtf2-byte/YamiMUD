# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"

# (1.0.11) Mutually exclusive quest branches (docs/WORLD_BUILDING.md,
# quests' "branch" and "branch_lock"), through every branching
# civilization storyline of the Ashen Dominion: the Iron Oath (Kharn), the
# Veiled Path (Hollowmere) and the Founders' Ledger (Meridian).
#
# The defect: "!quest:x" only looked at completed quests, so a character
# could take both paths at once and complete both, paid twice.
class TestAshenDominionBranches < Minitest::Test
  include AshenDominionSupport

  STORYLINES = {
    "kharn_iron_oath" => { civ: "iron_dominion", giver: "ad_kharn:war_marshal", before: "kharn_oath_trenches",
                           paths: %w[kharn_oath_hammer kharn_oath_shield], lock: "accept" },
    "hollow_veiled_path" => { civ: "veiled_covenant", giver: "ad_hollowmere:high_seer", before: "hollow_veil_heretic",
                              paths: %w[hollow_veil_mercy hollow_veil_silence], lock: "complete" },
    "meridian_founders_ledger" => { civ: "meridian_collective", giver: "ad_meridian:trade_commissioner", before: "meridian_ledger_claim_jumping",
                                    paths: %w[meridian_ledger_buyout meridian_ledger_seizure], lock: "accept" }
  }.freeze

  NAMES = { "kharn_iron_oath" => "Oathtaker", "hollow_veiled_path" => "Veilwalker", "meridian_founders_ledger" => "Ledgerkeeper" }.freeze

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
  end

  def qs = @engine.gameplay.quests
  def quest(id) = qs.get(id) || flunk("no quest #{id}")
  def giver(line) = @world.spawn(line[:giver], into: @world.room("ad_wastes:old_highway"))

  # Everything before the branch point, done (its own completion is tested elsewhere).
  def ready(name, line)
    c = ad_char(name, civ: line[:civ])
    chain = [line[:before]]
    while (q = quest(chain.last)) && (req = Array(q["requires"]).find { |r| r.start_with?("quest:") })
      chain << req.delete_prefix("quest:")
    end
    chain.each { |k| c.quest_log["completed"][quest(k).key] = 1 }
    c
  end

  # Meets every objective of an active quest, the way play would.
  def satisfy!(c, q)
    qs.objectives(q).each do |o|
      case o.kind
      when "kill" then o.count.times { qs.note_kill(c, o.ref) }
      when "flag" then c.set_flag(o.ref)
      when "visit", "talk" then qs.note(c, o.kind, o.ref)
      else
        o.count.times { @world.spawn(o.ref, into: c) }
        @g.inventory_changed(c)
      end
    end
  end

  def test_the_storylines_are_branch_groups
    ad_boot
    STORYLINES.each do |group, line|
      paths = line[:paths].map { |k| quest(k) }
      paths.each do |q|
        assert_equal group, q["branch"], q.key
        assert_equal line[:lock], qs.branch_lock(q), q.key
      end
      assert_equal paths.map(&:key).sort, qs.branch_quests(group).map(&:key).sort
    end
  end

  # Each storyline: one path taken, the other refused while it is active
  # and after it is completed; completion pays once; the choice is kept
  # across a restart and a copyover; abandoning follows the lock.
  def test_every_storyline_takes_one_path
    ad_boot
    STORYLINES.each do |group, line|
      a, b = line[:paths].map { |k| quest(k) }
      npc = giver(line)
      c = ready(NAMES[group], line)
      assert_nil qs.refusal(c, a), "#{group}: the first path is open"
      assert_nil qs.refusal(c, b), "#{group}: and so is the other, until one is taken"
      qs.accept(c, a, giver: npc)
      assert_match(/you chose #{Regexp.escape(a.name)} instead/, qs.refusal(c, b).to_s, "#{group}: not both at once")
      assert_raises(YamiMUD::ValidationError) { qs.accept(c, b, giver: npc) }
      # abandoning: an oath sworn on acceptance stands; a path chosen on completion is free again
      qs.abandon(c, a)
      if line[:lock] == "accept"
        assert_match(/you chose/, qs.refusal(c, b).to_s, "#{group}: the choice stands")
        assert_equal a.key, qs.branch_choice(c, group)["quest"]
        qs.accept(c, a, giver: npc)
      else
        assert_nil qs.refusal(c, b), "#{group}: abandoned before completion, the other path is open"
        assert_nil qs.branch_choice(c, group)
        qs.accept(c, a, giver: npc)
      end
      satisfy!(c, a)
      before = drams(c)
      qs.complete(c, a, giver: npc)
      paid = drams(c) - before
      assert_equal a["rewards"]["drams"].to_i, paid, "#{group}: paid once"
      assert_equal a.key, qs.branch_choice(c, group)["quest"]
      assert_match(/you chose/, qs.refusal(c, b).to_s, "#{group}: closed for good")
      @engine.save_character(c)
    end
    # kept across a restart and a copyover
    [false, true].each do |hot|
      ad_restart(hot: hot)
      STORYLINES.each do |group, line|
        c = ad_load(NAMES[group], "ad_wastes:old_highway")
        assert_equal line[:paths].first, qs.branch_choice(c, group)&.dig("quest").to_s.split(":").last, "#{group} after #{hot ? 'a copyover' : 'a restart'}"
        assert_match(/you chose/, qs.refusal(c, quest(line[:paths].last)).to_s)
        @engine.save_character(c)
      end
    end
  end

  # Completion checks again: a character holding both paths (as one could
  # before 1.0.11) can't be paid for the second.
  def test_completion_is_checked_again
    ad_boot
    line = STORYLINES["kharn_iron_oath"]
    a, b = line[:paths].map { |k| quest(k) }
    npc = giver(line)
    c = ready("Twopaths", line)
    c.quest_log["active"][a.key] = { "done" => [], "since" => "2026-11-01T10:00:00Z" }
    c.quest_log["active"][b.key] = { "done" => [], "since" => "2026-11-01T11:00:00Z" } # (written by 1.0.10)
    satisfy!(c, a)
    satisfy!(c, b)
    before = drams(c)
    err = assert_raises(YamiMUD::ValidationError) { qs.complete(c, b, giver: npc) }
    assert_match(/set aside: you had already chosen another path/, err.message)
    assert_equal before, drams(c), "nothing paid for the path taken second"
    assert_equal 0, qs.completions(c, b)
    assert c.quest_log.dig("suspended", b.key), "it is set aside, not deleted"
    qs.complete(c, a, giver: npc)
    assert_equal before + a["rewards"]["drams"].to_i, drams(c), "the path taken first completes, once"
  end

  # Characters saved by 1.0.10 with opposing paths are reconciled when they
  # come in: the first choice stands, the other quest is set aside (kept,
  # not deleted), and nothing earned is taken away.
  def test_existing_characters_are_reconciled
    ad_boot
    lines = STORYLINES.values
    # both paths active: the one accepted first stands
    c = ready("Bothactive", lines[0])
    a, b = lines[0][:paths].map { |k| quest(k) }
    c.quest_log["active"][b.key] = { "done" => [], "since" => "2026-11-01T10:00:00Z" }
    c.quest_log["active"][a.key] = { "done" => [], "since" => "2026-11-02T10:00:00Z" }
    @engine.save_character(c)
    # one path completed, the other active: the completed one stands
    d = ready("Donethen", lines[1])
    m, s = lines[1][:paths].map { |k| quest(k) }
    d.quest_log["completed"][s.key] = 1
    d.quest_log["active"][m.key] = { "done" => [], "since" => "2026-11-03T10:00:00Z" }
    d_drams = drams(d)
    @engine.save_character(d)
    # both completed (paid twice before 1.0.11): both stay completed, rewards kept
    e = ready("Paidtwice", lines[2])
    x, y = lines[2][:paths].map { |k| quest(k) }
    e.quest_log["completed"][x.key] = 1
    e.quest_log["completed"][y.key] = 1
    e.set_flag("ad_ledger_buyout")
    e.set_flag("ad_ledger_seizure")
    @engine.save_character(e)
    ad_restart
    c = ad_load("Bothactive", "ad_wastes:old_highway")
    assert_equal [b.key], c.quest_log["active"].keys & [a.key, b.key], "the path taken first stands"
    assert c.quest_log.dig("suspended", a.key), "the other is set aside, not deleted"
    assert_equal b.key, qs.branch_choice(c, lines[0].then { |_| "kharn_iron_oath" })["quest"]
    assert(c.heard.any? { |t| t.include?("set aside") }, "and the player is told")
    d = ad_load("Donethen", "ad_wastes:old_highway")
    refute d.quest_log["active"].key?(m.key)
    assert_equal 1, qs.completions(d, s)
    assert_equal d_drams, drams(d)
    e = ad_load("Paidtwice", "ad_wastes:old_highway")
    assert_equal [1, 1], [qs.completions(e, x), qs.completions(e, y)], "nothing earned is taken away"
    assert e.flag?("ad_ledger_buyout") && e.flag?("ad_ledger_seizure")
    assert qs.branch_choice(e, "meridian_founders_ledger"), "the branch is recorded"
    # and it is idempotent: a second login changes nothing
    3.times { qs.reconcile_branches!(c) }
    assert_equal [b.key], c.quest_log["active"].keys & [a.key, b.key]
  end
end
