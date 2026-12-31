# frozen_string_literal: true

require_relative "../test_helper"
require "ashen_dominion_support"

# (1.0.37) What the hardening pass found: characters kept in memory after
# they left, skill lists that told of skills nobody can learn, a crash on
# huge numbers, text cut short in the data.
class TestHardening137 < Minitest::Test
  include AshenDominionSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    ad_boot({ "combat" => { "mode" => "ad_rounds" } })
  end

  def teardown
    @engine&.shutdown!
    super
  end

  def run_line(c, line)
    s = FakeSession.new(c, "player")
    @engine.dispatcher.dispatch(s, line)
    ANSI.strip(s.lines.join("\n"))
  end

  def leave(c)
    @engine.remove_character(c, "leaves.")
    300.times do
      break unless c.world

      sleep 0.01
      @engine.completions.drain
      advance(0.1)
    end
    assert_nil c.world
  end

  # -- nothing of a character stays once they have left ---------------------------------------

  def test_nothing_keeps_a_character_who_left
    c = prepare!(ad_char("Leaver", civ: "iron_dominion", profs: %w[swordsmanship]))
    s = c.session
    @world.place_character(c, @world.room("ad_wastes:old_highway"))
    foe = @world.spawn("ad_catalog:reaver_raider", into: c.room)
    run_line(c, "kill raider")
    60.times do
      %i[health stamina energy].each { |r| @rpg.set_resource(c, r, @rpg.resource_max(c, r)) if @rpg.resource_max(c, r) }
      advance(0.5)
      @c.run_timeline
      break unless foe.world
    end
    @rpg.set_resource(c, :stamina, 20)
    assert @rpg.instance_variable_get(:@practice_mem)&.key?(c), "practised (or this shows nothing)"
    heap = @rpg.instance_variable_get(:@threshold_heap).instance_variable_get(:@v)
    assert(heap.any? { |e| e[1].equal?(c) }, "a look ahead queued (or this shows nothing)")
    @c.leave(c, reason: :left)
    leave(c)
    refute(@rpg.instance_variable_get(:@threshold_heap).instance_variable_get(:@v).any? { |e| e[1].equal?(c) }, "the threshold queue")
    refute @rpg.instance_variable_get(:@practice_mem).key?(c), "what they practised"
    refute @c.instance_variable_get(:@last_summary)&.key?(c), "their last fight's summary"
    refute @c.instance_variable_get(:@remembered).key?(c), "the fight they left"
    refute @rpg.instance_variable_get(:@sent_skills)&.key?(s), "what their session was sent"
  end

  def test_a_hunt_does_not_keep_its_kills
    c = prepare!(ad_char("Hunter", civ: "iron_dominion", profs: %w[swordsmanship]))
    @world.place_character(c, @world.room("ad_wastes:old_highway"))
    killed = Array.new(6) do
      foe = @world.spawn("ad_catalog:rust_crawler", into: c.room)
      @c.engage(c, foe)
      @c.kick_auto(c)
      @c.kick_auto(foe)
      200.times do
        break unless foe.world && @c.alive?(foe)

        %i[health stamina energy].each { |r| @rpg.set_resource(c, r, @rpg.resource_max(c, r)) if @rpg.resource_max(c, r) }
        advance(0.5)
        @c.run_timeline
        @rpg.set_resource(foe, :health, 5) if foe.world
      end
      refute @c.alive?(foe), "killed"
      @c.leave(c, reason: :left) if c.fighter&.engagement
      advance(2)
      foe
    end
    foe = @world.spawn("ad_catalog:rust_crawler", into: c.room)
    @c.engage(c, foe)
    told = c.fighter.engagement.damage
    assert_empty(killed.select { |x| told.key?(x) || told[c]&.key?(x) })
  end

  def test_what_was_done_to_a_living_foe_is_still_carried
    c = prepare!(ad_char("Returner", civ: "iron_dominion", profs: %w[swordsmanship]))
    @world.place_character(c, @world.room("ad_wastes:old_highway"))
    foe = @world.spawn("ad_catalog:reaver_raider", into: c.room)
    @c.engage(c, foe)
    c.fighter.engagement.note_damage(foe, c, 7)
    @c.leave(c, reason: :left)
    @c.engage(c, foe)
    assert_operator c.fighter.engagement.damage[foe][c], :>=, 7
  end

  def test_one_look_ahead_per_character
    c = prepare!(ad_char("Looker", profs: %w[swordsmanship]))
    40.times do |i|
      @rpg.set_resource(c, :stamina, 20 + (i % 7))
      @rpg.set_resource(c, :energy, 20 + (i % 5))
      advance(1)
    end
    v = @rpg.instance_variable_get(:@threshold_heap).instance_variable_get(:@v)
    assert_equal 1, v.count { |e| e[1].equal?(c) }
  end

  def test_thresholds_are_still_told
    c = prepare!(ad_char("Teller", profs: %w[swordsmanship]))
    told = []
    @engine.events.subscribe(:resource_threshold, owner: :t137) { |e| told << [e[:resource].to_s, e[:entered]] if e[:entity].equal?(c) }
    d = @rpg.defs.resources.values.find { |r| r.thresholds.any? && @rpg.resource_max(c, r.id) && @rpg.block(c).net_rate(r.id).positive? }
    assert d, "something with thresholds that comes back"
    @rpg.set_resource(c, d.id, d.min)
    1200.times do
      advance(5)
      @rpg.fire_thresholds
      break if told.include?([d.id.to_s, false])
    end
    assert_includes told, [d.id.to_s, true]
    assert_includes told, [d.id.to_s, false]
  ensure
    @engine.events.unsubscribe_owner(:t137)
  end

  # -- skills -----------------------------------------------------------------------------------

  def test_a_skill_is_shown_once_and_without_ruby
    c = ad_char("Reader", profs: %w[swordsmanship])
    out = run_line(c, "skill swordsmanship")
    assert_match(/swordsmanship/i, out)
    refute_match(/#<|=>|\bnil\b/, out)
    assert_equal 1, out.scan("Blades in close").size
    assert_equal 1, out.scan("120/1000").size
  end

  def test_mastered_only_at_the_rank_that_says_so
    c = ad_char("Novice", profs: %w[swordsmanship])
    refute @rpg.skill_mastered?(c, "swordsmanship")
    @rpg.set_base(c, "swordsmanship", 950)
    assert_operator @rpg.skill_value(c, "swordsmanship", :natural), :>=, 900
    assert @rpg.skill_mastered?(c, "swordsmanship")
  end

  def test_skills_out_of_play_are_not_told_of
    d = @rpg.defs
    out = d.skills.keys.reject { |k| d.skill_in_play?(k) }
    refute_empty out
    c = ad_char("Asker", profs: %w[swordsmanship])
    assert_empty out & (@engine.presentation.help.reference).all("skill").map { |x| x.respond_to?(:id) ? x.id.to_s : x.to_s }
    id = out.include?("firearms") ? "firearms" : out.first
    refute_match(/Rank/, run_line(c, "skill #{id.tr("_", " ")}"))
    taught = d.techniques.values.select { |t| t.skills.keys.any? { |k| !d.skill_in_play?(k) } }.map(&:id)
    assert_empty taught, "techniques that need a skill nobody can learn"
  end

  def test_every_trainer_only_technique_has_a_trainer
    d = @rpg.defs
    taught = d.trainers.values.select { |t| t.id.end_with?("_trainers") }.flat_map(&:techniques).map(&:to_s)
    assert_empty d.techniques.values.select { |t| t.mode.to_s == "trainer" }.map(&:id) - taught
  end

  # -- commands ---------------------------------------------------------------------------------

  def test_absurd_numbers_do_no_harm
    c = ad_char("Bignum", profs: %w[swordsmanship])
    huge = "9" * 40
    ["feed #{huge}", "companion status #{huge}", "drop #{huge} coins", "buy #{huge} arrows", "unequip #{huge}", "quest info #{huge}", "help #{huge}"].each do |l|
      refute_match(/went wrong/i, run_line(c, l), l)
    end
  end

  def test_the_shortcuts_follow_the_commands
    r = @engine.commands
    v = r.version
    r.register("t137cmd", owner: :t137) { |ctx| ctx.reply("x") }
    refute_equal v, r.version
    v = r.version
    r.unregister_owner(:t137) if r.respond_to?(:unregister_owner)
    refute_equal v, r.version if r.respond_to?(:unregister_owner)
  end

  # -- the text --------------------------------------------------------------------------------

  # A comma in an unquoted flow value ends it: the rest became a key of its
  # own, and the sentence was cut short.
  def test_no_sentence_is_cut_short_by_a_comma
    bad = []
    walk = lambda do |o, path|
      case o
      when Hash
        o.each do |k, v|
          bad << "#{path}: #{k}" if v.nil? && k.is_a?(String) && k.match?(/\s|[.!?]\z/)
          walk.(v, "#{path}/#{k}")
        end
      when Array then o.each_with_index { |v, i| walk.(v, "#{path}/#{i}") }
      end
    end
    Dir[File.join(ROOT, "content/ashen_dominion/data/*.yml")].each { |f| walk.(YAML.load_file(f, aliases: true), File.basename(f)) }
    assert_empty bad
  end

  def test_help_outfitters_says_where_and_what
    c = ad_char("Shopper", profs: %w[swordsmanship])
    t = run_line(c, "help outfitters")
    %w[Hesk Hollowmere Oru Sabbat ammunition trike].each { |w| assert_includes t, w }
  end
end
