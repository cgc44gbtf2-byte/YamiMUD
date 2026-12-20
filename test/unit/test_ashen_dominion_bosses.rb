# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"

# (1.0.11) Every regional and world boss of the Ashen Dominion is
# recognised: a defeat record that counts every defeat, an achievement
# earned exactly once, a title of its own, rewards by contribution, kept
# across a restart. 1.0.10 recorded seven regional bosses (the Brood
# Matriarch, the Hollow Colossus, the Reaver Warlord, the Storm Sovereign,
# the Slag Leviathan, the Archon of Ammar-Tal, the Lithovore) under records
# that didn't exist, so nothing was kept and no achievement or title
# followed.
class TestAshenDominionBosses < Minitest::Test
  include AshenDominionSupport

  CORRECTED = %w[brood_matriarch hollow_colossus reaver_warlord storm_sovereign slag_leviathan archon_of_ammar lithovore].freeze

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
  end

  def bosses
    all = ad_data("creatures")["creatures"].merge(ad_data("encounters")["creatures"])
    all.select { |_, c| %w[boss world_boss].include?(c["rank"]) }
  end

  def table = @engine.loader.loaded["ashen_dominion"].singleton_class.const_get(:ADBossRecognition).table
  def ach = @engine.achievements

  # The boss falls to the two of them: the healer strikes no blow.
  def defeat(boss_id, fighter, healer)
    room = @world.room("ad_wastes:old_highway")
    boss = @world.spawn("ad_catalog:#{boss_id}", into: room)
    [fighter, healer].each { |x| @world.place_character(x, room) }
    @c.engage(fighter, boss)
    eng = @c.engagement_of(boss)
    eng.note_damage(boss, fighter, 500)
    eng.note_damage(fighter, boss, 120)
    assert @c.note_support(healer, fighter, 80), "#{boss_id}: the healer's support counted"
    got = []
    @engine.events.subscribe(:combat_reward_distributed, owner: :boss_test) { |e| got << e if e[:victim].equal?(boss) }
    @c.defeat!(boss, by: fighter)
    @engine.events.unsubscribe_owner(:boss_test)
    got.first
  end

  def test_every_boss_has_a_record_an_achievement_and_a_title_of_its_own
    ad_boot
    assert_equal 29, bosses.size
    assert_equal 23, bosses.count { |_, c| c["rank"] == "boss" }
    assert_equal 6, bosses.count { |_, c| c["rank"] == "world_boss" }
    assert_equal bosses.keys.sort, table.keys.sort, "every boss is in the recognition table"
    titles = []
    table.each do |boss, (rec, aid, tid)|
      assert ach.defs.record(rec), "#{boss}: defeat record #{rec}"
      a = ach.defs.achievement(aid)
      assert a, "#{boss}: achievement #{aid}"
      tdef = ach.defs.title(tid)
      assert tdef, "#{boss}: title #{tid}"
      assert_includes Array(a.dig("rewards", "titles")).map(&:to_s), tid, "#{aid} gives #{tid}"
      titles << ach.title_text(tdef)
      proto = @world.prototype("ad_catalog:#{boss}")
      assert_equal "ad_encounter", proto["combat"]["reward"], "#{boss}: rewards by contribution"
    end
    assert_equal titles.size, titles.uniq.size, "every title's words differ: #{titles.tally.select { |_, n| n > 1 }}"
    CORRECTED.each { |b| assert table.key?(b), b }
    # the achievements earned before 1.0.11 are the same ones
    assert_equal %w[ad_boss_ashmaw ad_ashmaws_bane ad_ashmaw_slayer], table["ashmaw"]
    assert_equal %w[ad_boss_starfall_dreadnought ad_starfall ad_skybreaker], table["starfall_dreadnought"]
  end

  # Each of the 29, defeated twice by the same pair: the record counts two,
  # the achievement and the title come once, the healer is recognised as
  # much as the fighter, and all of it is still there after a restart.
  def test_every_boss_is_recognised_once_and_counted_every_time
    ad_boot
    fighter = prepare!(ad_char("Fighter"))
    healer = prepare!(ad_char("Healer", civ: "veiled_covenant", profs: %w[healing biological_manipulation]))
    party = @engine.parties.create(fighter)
    @engine.parties.join!(party, healer, via: "test")
    earned = Hash.new(0)
    @engine.events.subscribe(:achievement_earned, owner: :test) { |e| earned[[e[:character].id, e[:achievement]]] += 1 }
    table.each do |boss, (rec, aid, tid)|
      2.times do |i|
        r = defeat(boss, fighter, healer)
        assert r, "#{boss}: defeat #{i + 1} rewarded"
        assert_includes r[:shares].keys, healer.id, "#{boss}: the healer shares"
        [fighter, healer].each { |x| ach.check!(x) }
        [fighter, healer].each do |x|
          assert_equal i + 1, ach.record_value(x, rec).to_i, "#{boss}: #{x.name}'s record after #{i + 1}"
          assert ach.earned?(x, aid), "#{boss}: #{x.name} earned #{aid}"
          assert ach.holds_title?(x, tid), "#{boss}: #{x.name} holds #{tid}"
        end
      end
      [fighter, healer].each { |x| assert_equal 1, earned[[x.id, aid]], "#{boss}: #{aid} earned exactly once by #{x.name}" }
    end
    @engine.save_character(fighter)
    @engine.save_character(healer)
    ad_restart
    f = ad_load("Fighter", "ad_wastes:old_highway")
    table.each do |boss, (rec, aid, tid)|
      assert_equal 2, ach.record_value(f, rec).to_i, "#{boss}: kept across a restart"
      assert ach.earned?(f, aid)
      assert ach.holds_title?(f, tid)
    end
  end
end
