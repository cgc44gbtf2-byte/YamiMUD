# frozen_string_literal: true

require_relative "../test_helper"

# (1.0.10) Repeatable quests with reset periods, and negated requirements
# for branching questlines (Gameplay::Quests).
class TestQuestResets < Minitest::Test
  include YamiMUD

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    cfg = build_config(@root, { "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall" } })
    @engine = Engine.new(cfg).boot!
    @world = @engine.world
    area = @world.room("sanctum:hall").area
    recs = (area.records["quest"] ||= {})
    recs["daily_bounty"] = { "name" => "A Daily Bounty", "repeatable" => true, "reset" => 3600, "objectives" => ["visit:sanctum:hall"],
                             "rewards" => { @engine.gameplay.default_currency => 5 } }
    recs["left_path"] = { "name" => "The Left Path", "requires" => ["!quest:right_path"], "objectives" => ["visit:sanctum:hall"] }
    recs["right_path"] = { "name" => "The Right Path", "requires" => ["!quest:left_path"], "objectives" => ["visit:sanctum:hall"] }
    recs["no_marks"] = { "name" => "Unmarked", "requires" => ["!flag:marked"], "objectives" => ["visit:sanctum:hall"] }
    @engine.gameplay.records_changed!
    @c = Character.new(id: "c-tess", account_name: "tester", name: "Tess")
    @world.place_character(@c, @world.room("sanctum:hall"))
    @q = @engine.gameplay.quests
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def quest(k) = @q.get(k)

  def test_a_repeatable_quest_waits_for_its_reset_period
    q = quest("daily_bounty")
    @q.accept(@c, q)
    @q.complete(@c, q)
    assert_match(/can be taken again in 1 hour/, @q.refusal(@c, q))
    { 3 => "1 hour(s)", 45 => "1 hour(s)", 75 => "59 minute(s)", 3550 => "1 minute(s)" }.each do |ago, left|
      @c.quest_log["last"][q.key] = (Time.now - ago).utc.iso8601
      assert_includes @q.refusal(@c, q), "again in #{left}", "#{ago} seconds ago"
    end
    @c.quest_log["last"][q.key] = (Time.now - 3601).utc.iso8601
    assert_nil @q.refusal(@c, q), "after the reset period"
    @q.accept(@c, q)
    @q.complete(@c, q)
    assert_equal 2, @q.completions(@c, q)
    back = Character.new(id: "c-tess", account_name: "tester", name: "Tess")
    back.load_gameplay(JSON.parse(JSON.generate(@c.to_h)))
    assert_equal @c.quest_log["last"], back.quest_log["last"], "the last completion survives a restart"
    refute_nil @q.refusal(back, q)
  end

  def test_negated_requirements_close_a_branch
    left = quest("left_path")
    right = quest("right_path")
    assert_nil @q.refusal(@c, left)
    assert_nil @q.refusal(@c, right)
    @q.accept(@c, left)
    @q.complete(@c, left)
    assert_match(/not after taking The Left Path/, @q.refusal(@c, right))
    @c.set_flag("marked")
    assert_match(/not with marked/, @q.refusal(@c, quest("no_marks")))
    assert_raises(ValidationError) { Gameplay::Rules.requirement("!bogus:x") }
  end
end

# (1.0.10) Per-reset respawn periods and the cancellable before_reset_spawn
# event (World#reset_area).
class TestResetRespawn < Minitest::Test
  include YamiMUD

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @cfg = build_config(@root, { "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall" } })
    @engine = Engine.new(@cfg).boot!
    @world = @engine.world
    @area = @world.room("sanctum:hall").area
    @reset = @area.resets.find { |r| r["id"] == "keeper1" }
    @reset["respawn"] = 600
    @area.meta_changed!
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def keepers = @world.room("sanctum:hall").npcs.select { |n| n.proto_id == "sanctum:keeper" }

  def test_a_defeated_npc_returns_after_its_respawn_period
    assert_equal 1, keepers.size
    @world.destroy(keepers.first)
    tag = "sanctum#keeper1"
    assert @world.reset_vacancies[tag], "the vacancy is timed from the defeat"
    @world.reset_area(@area)
    assert_empty keepers, "not before the respawn period"
    @world.reset_vacancies[tag] = Time.now - 601
    @world.reset_area(@area)
    assert_equal 1, keepers.size
    assert_nil @world.reset_vacancies[tag]
    # the timer survives a restart
    @world.destroy(keepers.first)
    @engine.save_all!
    @engine.shutdown!
    @engine = Engine.new(@cfg).boot!
    @world = @engine.world
    assert @world.reset_vacancies.key?("sanctum#keeper1")
    assert_empty keepers, "a restart doesn't bring it back early"
  end

  def test_a_content_pack_can_refuse_a_spawn
    @world.destroy(keepers.first)
    @world.reset_vacancies["sanctum#keeper1"] = Time.now - 601
    @engine.events.subscribe(:before_reset_spawn) { |e| e.cancel!("only at night") if e[:prototype].id == "sanctum:keeper" }
    @world.reset_area(@area)
    assert_empty keepers
  end
end
