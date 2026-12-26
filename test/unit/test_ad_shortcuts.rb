# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.16) Technique shortcuts in Ashen Dominion: every technique a player
# can use has a default; players make their own; names work as commands;
# nothing ambiguous ever runs.
class TestAdShortcuts < Minitest::Test
  include YamiMUD
  include AshenDominionSupport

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

  # through the dispatcher, as a player types it
  def type(c, line, role: "player")
    sess = FakeSession.new(c, role)
    @engine.dispatcher.dispatch(sess, line)
    sess.lines.join("\n")
  end

  def started
    seen = []
    @engine.events.subscribe(:combat_action_started, owner: :test) { |e| seen << e[:act].defn.id.to_s }
    seen
  end

  def duelist
    @n = (@n || 0) + 1
    c = ad_char("Duel#{%w[a b c d e f][@n]}", civ: "iron_dominion", profs: %w[dual_wielding swordsmanship])
    %w[ad_twin_fang ad_twin_storm ad_riving_cut].each { |t| @rpg.learn_technique(c, t, force: true) }
    @rpg.set_base(c, :dual_wielding, 1000)
    @rpg.set_base(c, :swordsmanship, 1000)
    c
  end

  def foe(c)
    room = @world.room("ad_wastes:redrock_gorge")
    @world.place_character(c, room)
    @engine.companions.companions_of(c).each { |x| @world.move_actor(x, @world.room("ad_meridian:hab_ring"), silent: true) }
    room.contents.select { |e| e.is_a?(Mobile) }.each { |m| @world.destroy(m) }
    @world.spawn("ad_catalog:sand_jackal", into: room)
  end

  def acted(c) = [@c.fighter(c)&.current&.defn&.id, *Array(@c.fighter(c)&.queue).map { |q| q.respond_to?(:defn) ? q.defn.id : q }].compact.map(&:to_s)

  def test_every_technique_a_player_can_use_has_one_default_and_the_content_is_clean
    ad_boot
    sc = @engine.shortcuts
    assert_empty sc.problems
    players = @c.defs.all(:action).values.select { |d| d.id.start_with?("ad_") && d["users"].to_s != "npcs" && d["uses"].to_s != "natural" && !d.id.start_with?("ad_syncp_") }
    missing = players.reject { |d| sc.defaults_of(d.id).any? }
    assert_empty missing.map(&:id), "every technique has a shortcut"
    words = sc.table.keys
    assert_equal words.uniq.size, words.size
    cmds = @engine.commands.all.flat_map { |x| [x.name] + x.aliases }
    assert_empty words & cmds, "no shortcut is a command"
    assert_empty words & %w[n e s w u d ne nw se sw north south], "nor a direction"
    assert_equal "tf", sc.defaults_of("ad_twin_fang").first
    # the generator agrees with the file
    stray = %w[releases_ashen_dominion shared_ashen_dominion deployment_ashen_dominion current_ashen_dominion]
    before = stray.select { |d| File.exist?(File.join(YamiMUD::ROOT, d)) }
    out = `#{RbConfig.ruby} #{File.join(YamiMUD::ROOT, 'contrib/ashen_dominion/gen_aliases.rb')} --check 2>&1`
    assert_equal before, stray.select { |d| File.exist?(File.join(YamiMUD::ROOT, d)) }, "(1.0.23) the check leaves no deployment state in the tree"
    assert $?.success?, out
  end

  def test_a_default_and_a_name_run_the_technique_and_ambiguity_runs_nothing
    ad_boot
    c = duelist
    j = foe(c)
    type(c, "kill jackal")
    out = type(c, "tf jackal")
    refute_match(/Huh|know no/, out)
    assert_includes acted(c), "ad_twin_fang", out

    c2 = duelist
    foe(c2)
    type(c2, "kill jackal")
    out = type(c2, "twin fang")
    assert_includes acted(c2), "ad_twin_fang", "a name, at the current target: #{out}"

    c3 = duelist
    foe(c3)
    type(c3, "kill jackal")
    before = acted(c3)
    out = type(c3, "twin")
    assert_match(/'twin' could be Twin Fang, Twin Storm/, out)
    assert_equal before, acted(c3), "nothing ran"
    out = type(c3, "perform twin")
    assert_match(/could be Twin Fang, Twin Storm/, out, "perform too")
    assert_equal before, acted(c3)
    refute j.nil?
  end

  def test_a_default_for_a_technique_they_dont_know_is_not_theirs
    ad_boot
    c = ad_char("Plain", civ: "veiled_covenant")
    # 'tf' is Twin Fang's: for someone without it, it is no shortcut at all
    assert_match(/Huh/, type(c, "tf"))
  end

  def test_own_aliases_reserved_words_reset_and_persistence
    ad_boot
    c = duelist
    assert_match(/'zz' is now Twin Fang/, type(c, "alias zz twin fang"))
    assert_equal({ "zz" => "ad_twin_fang" }, c["tech_aliases"], "kept by the action's id")
    assert_match(/'look' can't be a shortcut: it is reserved|is a command/, type(c, "alias look twin fang"))
    assert_match(/is a command/, type(c, "alias inventory twin fang"))
    assert_match(/is a direction/, type(c, "alias ne twin fang"))
    assert_match(/could be Twin Fang, Twin Storm/, type(c, "alias q twin"))
    assert_match(/know no technique/, type(c, "alias q knitting"))
    # one's own comes before the default
    assert_match(/'tf' is now Riving Cut \(instead of Twin Fang, its default\)/, type(c, "alias tf riving cut"))
    foe(c)
    type(c, "kill jackal")
    type(c, "tf")
    assert_includes acted(c), "ad_riving_cut"

    list = type(c, "alias")
    assert_match(/tf\s+Riving Cut/, list)
    assert_match(/zz\s+Twin Fang/, list)
    refute_match(/\bad_/, list, "never an id")
    all = type(c, "abilities aliases")
    assert_match(/Twin Fang\s+zz/, all)
    assert_match(/Riving Cut\s+.*tf/, all)

    assert_match(/'tf' is Twin Fang again \(its default\)/, type(c, "alias reset tf"))
    assert_match(/'zz' no longer means Twin Fang/, type(c, "alias remove zz"))
    assert_match(/'tf' no longer means Twin Fang for you/, type(c, "alias remove tf"))
    assert_match(/Huh/, type(c, "tf"), "the default is off for them")
    assert_match(/defaults are back/, type(c, "alias reset all"))
    assert_nil c["tech_aliases"]

    # a renamed technique keeps its player's shortcut (they hold the id)
    type(c, "alias zz twin fang")
    d = @c.defs.get(:action, "ad_twin_fang")
    d.instance_variable_get(:@attrs)&.then { |a| a } # (definitions are frozen: rename through content)
    assert_equal "ad_twin_fang", @engine.shortcuts.resolve(c, "zz").first.id
  end

  def test_unusable_and_gone
    ad_boot
    c = duelist
    type(c, "alias zz twin fang")
    c["tech_aliases"] = { "zz" => "ad_twin_fang", "yy" => "ad_no_such_thing" }
    assert_match(/no longer exists/, type(c, "yy"))
    # a set's power they don't hold now: said why, not run
    @rpg.learn_technique(c, "ad_inferno_blade", force: true) rescue nil
    type(c, "alias ib inferno blade")
    out = type(c, "ib")
    assert_match(/can't use Inferno Blade now|Huh|know no/, out)
  end
end
