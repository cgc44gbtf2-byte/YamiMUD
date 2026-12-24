# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.16) Automatic techniques with Ashen Dominion's: classified by type,
# ultimates (Grandmaster), summonings and transformations need permission,
# and a duelist's rotation runs through the same checks as typing it.
class TestAdAutoTech < Minitest::Test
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

  def type(c, line)
    sess = FakeSession.new(c, "player")
    c.session ||= sess
    @engine.dispatcher.dispatch(sess, line)
    sess.lines.join("\n")
  end

  def play(seconds)
    (seconds * 2).to_i.times do
      tt = @t + 0.5
      while (n = @c.timeline.next_at) && n <= tt
        @t = n
        @c.run_timeline(@t)
      end
      @t = tt
      @engine.scheduler.run_due
    end
  end

  def test_classification
    ad_boot
    tech = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("AD_TECH")
    gm = tech.values.select { |a| a["rank"].to_s == "Grandmaster" }
    refute_empty gm
    gm.each { |a| assert_equal "permission", @c.defs.get(:action, a["id"])["automation"], a["id"] }
    summons = tech.values.select { |a| a.dig("ad", "summon") || a.dig("ad", "transform") }
    summons.each { |a| assert_equal "permission", @c.defs.get(:action, a["id"])["automation"], a["id"] }
    heal = tech.values.find { |a| a["type"] == "heal" }
    assert_equal :ally, @engine.autotech.kind_of(@c.defs.get(:action, heal["id"]))
    strike = tech.values.find { |a| a["type"] == "strike" }
    assert_equal :enemy, @engine.autotech.kind_of(@c.defs.get(:action, strike["id"]))
    assert_equal :area, @engine.autotech.kind_of(@c.defs.get(:action, tech.values.find { |a| a["type"] == "area" }["id"]))
    # companions' techniques: an ultimate needs permission; a defence is for itself, support for an ally
    ct = @c.defs.all(:action).values.select { |d| d.id.to_s.start_with?("ad_ct_") }
    refute_empty ct
    ct.select { |d| d.id.to_s.end_with?("_ultimate") }.each { |d| assert_equal "permission", d["automation"], d.id }
    ct.select { |d| d.id.to_s.end_with?("_defend") }.each { |d| assert_equal "self", d["auto_target"], d.id }
    ct.select { |d| d.id.to_s.end_with?("_support") }.each { |d| assert_equal :ally, @engine.autotech.kind_of(d), d.id }
    ct.select { |d| d.id.to_s.end_with?("_strike") }.each { |d| assert_includes %i[enemy ally], @engine.autotech.kind_of(d), d.id }
  end

  def test_a_duelists_rotation
    ad_boot
    c = ad_char("Rota", civ: "iron_dominion", profs: %w[dual_wielding swordsmanship])
    %w[ad_twin_fang ad_riving_cut].each { |t| @rpg.learn_technique(c, t, force: true) }
    @rpg.set_base(c, :dual_wielding, 1000)
    @rpg.set_base(c, :swordsmanship, 1000)
    used = []
    @engine.events.subscribe(:combat_action_started, owner: :test) { |e| used << e[:act].defn.id.to_s if e[:act].data[:autotech] }
    room = @world.room("ad_wastes:redrock_gorge")
    @world.place_character(c, room)
    @engine.companions.companions_of(c).each { |x| @world.move_actor(x, @world.room("ad_meridian:hab_ring"), silent: true) }
    room.contents.select { |e| e.is_a?(Mobile) }.each { |m| @world.destroy(m) }
    j = @world.spawn("ad_catalog:dune_scavenger", into: room)
    assert_match(/Twin Fang is 1st/, type(c, "autotech add tf"))
    assert_match(/Riving Cut is 2nd/, type(c, "autotech add riving cut"))
    type(c, "autotech on")
    type(c, "kill scavenger")
    play(20)
    assert(used.include?("ad_twin_fang") || used.include?("ad_riving_cut"), "a technique used for them: #{used.inspect}")
    box = ANSI.strip(type(c, "autotech"))
    assert_match(/Twin Fang\s+TF/, box)
    refute_match(/\bad_/, box)
    refute_nil j
  end

  def test_a_companions_own_list_uses_its_own_resources
    ad_boot
    c = ad_char("Keeper", civ: "meridian_collective", profs: %w[animal_handling hacking])
    cs = @engine.companions
    comp = cs.companions_of(c).first
    cs.cd(comp)["lvl"] = cs.level_cap(comp)
    cs.change_bond(comp, 100 - cs.bond(comp), :admin)
    cs.auto_learn(comp)
    techs = @engine.autotech.companion_candidates(comp).select { |d| d.id.start_with?("ad_ct_") && d["automation"].to_s != "permission" }
    refute_empty techs, "it has techniques to use"
    word = comp.name.split.last.downcase
    room = @world.room("ad_wastes:redrock_gorge")
    @world.place_character(c, room)
    @world.move_actor(comp, room, silent: true)
    room.contents.select { |e| e.is_a?(Mobile) && !cs.companion?(e) }.each { |m| @world.destroy(m) }
    foe = @world.spawn("ad_catalog:dune_scavenger", into: room)
    at = @engine.autotech
    @c.engage(comp, foe)
    # Only one its body allows: a drone has no jaws (the technique's own check).
    tech = techs.select { |d| at.kind_of(d) == :enemy }.find do |d|
      at.judge(comp, at.data(c), at.normal_entry("id" => d.id, "priority" => 1), foe, owner: c, dry: true).first == :ready
    end
    refute_nil tech, "a technique it can use"
    other = @c.defs.all(:action).values.find { |d| d.id.to_s.start_with?("ad_ct_bulwark_hound_strike") }
    refute(techs.any? { |d| d.id.to_s.include?("bulwark_hound") }, "never another companion's techniques") unless comp.name.include?("hound")
    assert_match(/knows no technique/, type(c, "companion autotech #{word} add #{other.name}")) unless comp.name.include?("hound")
    out = type(c, "companion autotech #{word} add #{tech.name}")
    assert_match(/#{Regexp.escape(tech.name)} is 1st in #{Regexp.escape(comp.name)}'s automatic techniques/i, out)
    assert_match(/automatic techniques are on/, type(c, "companion autotech #{word} on"))
    assert_match(/set for you, not for each companion/, type(c, "companion autotech #{word} reserve stamina 20%"))
    used = []
    @engine.events.subscribe(:combat_action_started, owner: :test) { |e| used << [e[:actor], e[:act].defn.id.to_s] if e[:act].data[:autotech] }
    @engine.events.subscribe(:combat_damage_applied, owner: :test) do |e|
      d = e[:outcome]&.defender
      @rpg.set_resource(d, :health, @rpg.resource_max(d, :health)) if d.equal?(foe)
    end
    type(c, "kill scavenger")
    owner_sta = @rpg.resource_value(c, :stamina)
    play(30)
    mine = used.select { |a, id| a.equal?(comp) && id == tech.id }
    refute_empty mine, "the companion used it: #{used.map(&:last).inspect}"
    assert_operator @rpg.resource_value(c, :stamina), :>=, owner_sta - 40, "the owner didn't pay for it"
    box = ANSI.strip(type(c, "companion autotech #{word}"))
    assert_match(/#{Regexp.escape(comp.name)}'s automatic techniques: on/i, box)
    refute_match(/\bad_/, box)
  end

  def test_a_synchronized_technique_needs_its_partner
    ad_boot
    c = ad_char("Syncer", civ: "meridian_collective", profs: %w[animal_handling hacking])
    sync = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADLib::SYNC").values.first
    @rpg.learn_technique(c, sync["id"], force: true)
    d = @c.defs.get(:action, sync["id"])
    at = @engine.autotech
    data = at.data(c)
    e = at.normal_entry("id" => d.id, "priority" => 1)
    data["ultimates"] = true
    room = @world.room("ad_wastes:redrock_gorge")
    @world.place_character(c, room)
    @engine.companions.companions_of(c).each { |x| @world.move_actor(x, @world.room("ad_meridian:hab_ring"), silent: true) }
    room.contents.select { |x| x.is_a?(Mobile) }.each { |m| @world.destroy(m) }
    foe = @world.spawn("ad_catalog:dune_scavenger", into: room)
    @c.engage(c, foe)
    st, = at.judge(c, data, e, foe)
    refute_equal :ready, st, "no partner here: never ready (the technique's own check)"
  end

  # Every line of the build examples in docs/games/ASHEN_DOMINION.md, typed.
  def build_examples
    doc = File.read(File.join(YamiMUD::ROOT, "docs", "games", "ASHEN_DOMINION.md"), encoding: "UTF-8")
    sec = doc[/^### Build examples\n(.*?)(?=^## )/m, 1] or flunk("no build examples")
    sec.scan(/^```text\n(.*?)^```/m).map { |(b)| b.lines.map(&:strip).reject(&:empty?) }
  end

  def test_the_build_examples_work
    ad_boot
    c = ad_char("Builder", profs: %w[swordsmanship engineering])
    lines = File.readlines(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "techniques.yml"), encoding: "UTF-8")
    want = %w[swordsmanship rifle_mastery pyrokinesis healing engineering]
    cur = nil
    lines.each do |l|
      if l =~ /^  ([a-z_]+):$/ then cur = Regexp.last_match(1)
      elsif want.include?(cur) && l =~ /^\s+- \[(ad_\w+),/ then @rpg.learn_technique(c, Regexp.last_match(1), force: true)
      end
    end
    cs = @engine.companions
    comp = cs.companions_of(c).first
    assert_match(/hound/, comp.name)
    cs.cd(comp)["lvl"] = cs.level_cap(comp)
    cs.change_bond(comp, 100 - cs.bond(comp), :admin)
    cs.auto_learn(comp)
    blocks = build_examples
    assert_equal 6, blocks.size
    bad = /Usage|Huh\?|could be|knows? no|isn't|aren't|not allowed|doesn't read|can't be|Choose|no rotation/i
    blocks.each do |block|
      type(c, "autotech clear")
      block.each do |line|
        out = ANSI.strip(type(c, line))
        refute_match(bad, out, "'#{line}': #{out}")
        refute_empty out.strip, line
      end
      adds = block.count { |l| l.match?(/\A(companion autotech \w+ )?autotech add |\Acompanion autotech \w+ add /) }
      if block.first.start_with?("companion")
        assert_equal adds, @engine.autotech.data(c)["companions"].values.first["entries"].size
      else
        assert_equal adds, @engine.autotech.data(c)["entries"].size, block.first
      end
    end
    assert_equal %w[Blade Embers Engineer Medic Rifle], @engine.autotech.profile_names(c).sort
  end
end

