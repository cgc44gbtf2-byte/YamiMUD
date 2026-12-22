# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.13) Companion techniques (data/companion_techniques.yml,
# lib/companion_techniques.rb): six of each companion's own (strike,
# defence, support, trick, signature, ultimate) beside its basic; learned by
# level and bond, the ultimate only by evolving; paid from the companion's
# own stamina and cooldowns, scaled by its own statistics; chosen in a fight
# by its mode and the state of the fight; ordered by hand with `tactics`.
class TestAdCompanionTechniques < Minitest::Test
  include AshenDominionSupport

  DATA = YAML.safe_load_file(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "companion_techniques.yml"))
  KINDS = %w[strike defend support utility signature ultimate].freeze

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
    ad_boot
    advance(1) # (the pack's hooks take the api from its one-second timer, as on a running server)
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def cs = @engine.companions
  def mod = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADCompTech")
  def known(comp) = Array(cs.send(:cd, comp)["ab"])
  def tid(cid, kind) = "ad_ct_#{cid}_#{kind}"

  def all_companions
    civ = ad_data("companions").values.reduce({}, :merge)
    civ.merge(ad_data("companions_frontier")).merge(ad_data("encounters")["companions"])
  end

  def owner_with(cid, name = "Owner")
    civ = ad_data("companions").find { |_, list| list.key?(cid) }&.first
    c = ad_char(name, civ: civ || "iron_dominion", companion: civ ? cid : nil)
    comp = cs.companions_of(c).first
    comp = cs.grant!(c, "ad_#{cid}", source: "test") unless comp && cs.send(:cd, comp)["t"] == "ad_#{cid}"
    @world.move_actor(comp, c.room, silent: true) unless comp.room.equal?(c.room)
    [c, comp]
  end

  def grow(comp, level: 12, bond: 60)
    d = cs.send(:cd, comp)
    d["lvl"] = level
    d["bd"] = bond.to_f
    cs.auto_learn(comp)
  end

  def play(secs)
    stop = @t + secs
    while @t < stop
      advance(0.25)
      @c.run_timeline(@t)
    end
  end

  def hurt(c, fraction)
    max = @rpg.resource_max(c, :health).to_f
    @rpg.set_resource(c, :health, (max * fraction).round)
  end

  # -- the data ------------------------------------------------------------------------------------------

  def test_every_companion_has_six_techniques_of_its_own
    comps = all_companions
    assert_equal comps.keys.sort, DATA["companions"].keys.sort, "every companion, no more"
    names = []
    DATA["companions"].each do |cid, rows|
      assert_equal KINDS.sort, rows.keys.sort, cid
      rows.each do |kind, (name, desc, _)|
        refute_empty desc.to_s, "#{cid} #{kind}"
        names << name.downcase
        a = cs.defs.ability(tid(cid, kind))
        refute_nil a, tid(cid, kind)
        assert_equal "active", a["kind"]
        d = @c.action_def(tid(cid, kind))
        refute_nil d, "#{tid(cid, kind)}: a combat action"
        assert_equal "npcs", d["users"].to_s, "a companion's own, not a player's"
        assert_equal ["stamina"], Hash(d["costs"]).keys, "its own stamina (companions have no energy)"
        assert d["cooldown"].to_f.positive?, "#{tid(cid, kind)} cools down"
      end
    end
    assert_equal names.size, names.uniq.size, "every name its own"
    # an attack's damage scales by the companion's own statistics, never anyone else's
    DATA["companions"].each_key do |cid|
      Array(@c.action_def(tid(cid, "strike"))["damage"]).each do |dm|
        dm["stat"].to_h.each_key { |k| assert_includes %w[perception ability_output], k.to_s }
      end
    end
    # six to ten each, counting its basic
    DATA["companions"].each_key do |cid|
      t = cs.defs.template("ad_#{cid}_evolved")
      n = Array(t["abilities"]).count { |id| cs.defs.ability(id)&.[]("kind").to_s == "active" }
      assert_includes 6..10, n, cid
    end
  end

  def test_a_player_cannot_use_a_companions_technique
    c = ad_char("Thief")
    e = assert_raises(YamiMUD::ValidationError) { @c.act(c, tid("bulwark_hound", "strike")) }
    refute_match(/ad_ct_/, e.message, "never an id")
  end

  # -- learning ------------------------------------------------------------------------------------------

  def test_a_new_companion_starts_with_its_beginner_pair_and_learns_the_rest
    c, comp = owner_with("bulwark_hound")
    assert_includes known(comp), "ad_guard_bite", "its basic"
    assert_includes known(comp), tid("bulwark_hound", "strike"), "its first technique"
    refute_includes known(comp), tid("bulwark_hound", "defend")
    grow(comp, level: 8, bond: 10)
    %w[defend support utility].each { |k| assert_includes known(comp), tid("bulwark_hound", k) }
    refute_includes known(comp), tid("bulwark_hound", "signature"), "a signature needs trust (bond 40)"
    grow(comp, level: 8, bond: 45)
    assert_includes known(comp), tid("bulwark_hound", "signature")
    refute_includes known(comp), tid("bulwark_hound", "ultimate"), "only by evolving"
    e = assert_raises(YamiMUD::ValidationError) { cs.learn!(comp, tid("bulwark_hound", "ultimate")) }
    assert_match(/can't learn/, e.message)
    grow(comp, level: 12, bond: 60)
    cs.evolve!(c, comp)
    assert_includes known(comp), tid("bulwark_hound", "ultimate"), "its evolution brings its ultimate"
    assert_operator cs.slots_used(comp), :<=, cs.slots_max(comp), "all of it fits"
  end

  # A companion from before 1.0.13 gets what its level, bond and evolution
  # have earned at its owner's next login, once.
  def test_older_companions_catch_up_at_login
    c, comp = owner_with("bulwark_hound")
    grow(comp)
    cs.evolve!(c, comp)
    d = cs.send(:cd, comp)
    d["ab"] = d["ab"].reject { |a| a.start_with?("ad_ct_") } # (as a 1.0.12 companion)
    passives = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADCompanionPassives")
    2.times { passives.settle!(@api, comp) }
    KINDS.each { |k| assert_includes known(comp), tid("bulwark_hound", k) }
    assert_equal known(comp).size, known(comp).uniq.size, "once"
  end

  # -- what they do --------------------------------------------------------------------------------------

  # A healer's basic aid heals its owner once (lib/balance.rb, since 1.0.12;
  # phase 3b briefly healed a second time), and the tactician uses it.
  def test_a_healers_basic_aid_heals_its_owner_once
    c, comp = owner_with("echo_wisp")
    @rpg.set_resource(c, :health, 1)
    before = @rpg.resource_value(c, :health)
    @c.act(comp, "ad_soothing_echo")
    play(3)
    spec = ad_data("balance").dig("companion_heals", "ad_soothing_echo")
    once = spec["amount"] + (spec["per_output"] * @rpg.value(comp, "ability_output").to_f)
    got = @rpg.resource_value(c, :health) - before
    assert_operator got, :>, 0, "it mends"
    assert_operator got, :<=, once.round + 6, "once, not twice (#{got} for #{once.round}; a passive may add a little)"
    assert(c.heard.any? { |l| l.include?("tends your wounds") }, c.heard.last(3).inspect)
    play(25) # (its cooldown)
    hurt(c, 0.7)
    assert_equal "mend", mod.choose(@api, comp, c, nil)["kind"], "the tactician uses it"
  end

  def test_healing_is_the_companions_own_never_its_owners
    c, comp = owner_with("echo_wisp")
    a = mod.heal_amount(@api, comp, 8)
    @api.rpg.apply_modifier(c, target: "stat", stat: "ability_output", op: "add", value: 40, source: "test", category: "companion", persistence: "transient")
    assert_equal a, mod.heal_amount(@api, comp, 8), "the owner's ability output changes nothing"
    @api.rpg.apply_modifier(comp, target: "stat", stat: "ability_output", op: "add", value: 10, source: "test", category: "companion", persistence: "transient")
    assert_operator mod.heal_amount(@api, comp, 8), :>, a, "the companion's own does"
  end

  def test_defence_guards_the_companion_and_shields_its_owner_for_a_while
    c, comp = owner_with("bulwark_hound")
    grow(comp, level: 5, bond: 0)
    play(6) # (its passives settle first)
    base = @rpg.value(c, :durability)
    @c.act(comp, tid("bulwark_hound", "defend"))
    play(2)
    assert @c.states(comp).key?("guarding"), "it guards"
    assert_equal base + 2, @rpg.value(c, :durability), "its owner is shielded"
    play(20)
    assert_equal base, @rpg.value(c, :durability), "for a while"
  end

  def test_a_signature_hit_leaves_its_mark_once
    c, comp = owner_with("forge_servitor")
    grow(comp, level: 9, bond: 50)
    foe = @world.spawn("ad_catalog:sand_jackal", into: c.room)
    @rpg.ensure_stats(foe)
    stub = Struct.new(:defn, :actor).new(Struct.new(:id).new(tid("forge_servitor", "signature").to_sym), comp)
    3.times { @engine.events.publish(:combat_damage_applied, act: stub, target: foe, amount: 6, outcome: :hit) }
    burns = @c.injuries(foe).select { |i| i["type"].to_s.start_with?("ad_dot_fire") }
    assert_equal 1, burns.size, "one burn, however often it lands"
    advance(0.1)
    assert(c.heard.any? { |l| l.include?("gives") }, "its owner sees it take hold")
    # a miss leaves nothing
    other = @world.spawn("ad_catalog:sand_jackal", into: c.room)
    @rpg.ensure_stats(other)
    @engine.events.publish(:combat_damage_applied, act: stub, target: other, amount: 0, outcome: :miss)
    assert_empty @c.injuries(other)
  end

  def test_a_bosses_control_window_holds_against_companions_too
    room = @world.room("ad_wastes:old_highway")
    c, comp = owner_with("veilmoth")
    @world.move_actor(c, room, silent: true)
    @world.move_actor(comp, room, silent: true)
    boss = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(boss)
    t = mod::TECH[tid("veilmoth", "signature")]
    assert_equal "stunned", t.dig("opts", "state")
    mod.on_hit!(@api, comp, t, boss)
    assert @c.states(boss).key?("stunned"), "the first takes"
    @c.clear_state(boss, "stunned")
    mod.on_hit!(@api, comp, t, boss)
    refute @c.states(boss).key?("stunned"), "a second, too soon, is shrugged off"
  end

  # -- choosing ------------------------------------------------------------------------------------------

  def test_it_tends_its_owner_first_and_saves_its_ultimate_for_the_big_ones
    c, comp = owner_with("bulwark_hound")
    grow(comp)
    cs.evolve!(c, comp)
    jackal = @world.spawn("ad_catalog:sand_jackal", into: c.room)
    @rpg.ensure_stats(jackal)
    cs.send(:cd, comp)["m"] = "aggressive" # (set directly: an order could be ignored)
    pick = mod.choose(@api, comp, c, jackal)
    refute_nil pick
    refute_equal "ultimate", pick["kind"], "not on a jackal"
    hurt(c, 0.5)
    assert_equal "support", mod.choose(@api, comp, c, jackal)["kind"], "its owner first"
    @rpg.restore(c, :health, 1000)
    room = @world.room("ad_wastes:old_highway")
    boss = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(boss)
    assert_equal "ultimate", mod.choose(@api, comp, c, boss)["kind"], "a world boss is worth it"
  end

  def test_one_technique_at_a_time_and_never_on_cooldown_or_without_stamina
    c, comp = owner_with("echo_wisp")
    grow(comp)
    cs.evolve!(c, comp)
    hurt(c, 0.3)
    ult = tid("echo_wisp", "ultimate")
    assert_equal ult, mod.choose(@api, comp, c, nil)["id"], "its party heal, when its owner is badly hurt"
    @c.act(comp, ult)
    refute_includes mod.known_tech(@api, comp).select { |t| mod.ready?(@api, comp, t) }.map { |t| t["id"] }, ult, "not while it is under way"
    play(4)
    t = mod.known_tech(@api, comp).find { |x| x["id"] == ult }
    refute mod.ready?(@api, comp, t), "nor while it cools down"
    # and none without the stamina
    @rpg.set_resource(comp, :stamina, 0)
    assert_empty mod.known_tech(@api, comp).select { |x| x["kind"] != "mend" && mod.ready?(@api, comp, x) }, "nothing to pay with"
  end

  def test_modes_are_respected
    c, comp = owner_with("bulwark_hound")
    grow(comp)
    jackal = @world.spawn("ad_catalog:sand_jackal", into: c.room)
    @rpg.ensure_stats(jackal)
    cs.send(:cd, comp)["m"] = "manual"
    hurt(c, 0.3)
    assert_nil mod.choose(@api, comp, c, jackal), "a manual companion waits for orders"
    cs.send(:cd, comp)["m"] = "passive"
    assert_includes %w[support defend], mod.choose(@api, comp, c, jackal)["kind"], "a passive one still tends its owner"
    @rpg.restore(c, :health, 1000)
    assert_nil mod.choose(@api, comp, c, jackal), "but never attacks"
  end

  def test_in_a_real_fight_companions_use_their_techniques
    room = @world.room("ad_wastes:old_highway")
    room.npcs.each { |n| @world.destroy(n) } # (the boss alone)
    c, comp = owner_with("bulwark_hound")
    grow(comp)
    cs.evolve!(c, comp)
    @world.move_actor(c, room, silent: true)
    @world.move_actor(comp, room, silent: true)
    boss = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(boss)
    used = Hash.new(0)
    @engine.events.subscribe(:combat_action_started) { |e| used[e[:act].defn.id.to_s] += 1 if e[:actor].equal?(comp) }
    @engine.events.subscribe(:combat_action_performed) { |e| used[e[:act].defn.id.to_s] += 1 if e[:actor].equal?(comp) }
    @engine.events.subscribe(:combat_damage_applied) { |e| used[e[:act].defn.id.to_s] += 1 if e[:act].actor.equal?(comp) }
    @c.engage(c, boss)
    play(30)
    mine = used.keys.select { |k| k.start_with?("ad_ct_bulwark_hound") }
    assert_operator mine.size, :>=, 2, used.inspect
    assert(used.keys.any? { |k| k.end_with?("_ultimate") }, "its ultimate, against a world boss: #{used.inspect}")
  end

  # -- the sheet and orders ------------------------------------------------------------------------------

  def test_tactics_shows_them_in_words_and_takes_orders
    c, comp = owner_with("echo_wisp")
    grow(comp, level: 6, bond: 100)
    out = run_cmd(c, "tactics")
    assert_match(/techniques/, out)
    assert_match(/Mending Chorus/, out)
    assert_match(/level 8, bond 40/, out, "what it still needs")
    assert_match(/when it evolves/, out)
    refute_match(/ad_ct_|ad_cp_/, out, "never an id")
    hurt(c, 0.5)
    before = @rpg.resource_value(c, :health)
    # (a companion may ignore an order, as with any other: it trusts you, so not often)
    out = nil
    5.times do
      out = run_cmd(c, "tactics #{comp.name.split.last.downcase} mending")
      break unless out.include?("ignores you")
    end
    assert_match(/You signal/, out)
    play(3)
    assert_operator @rpg.resource_value(c, :health), :>, before
    out = run_cmd(c, "tactics #{comp.name.split.last.downcase} nonsense")
    assert_match(/doesn't know that/, out)
  end

  def run_cmd(c, line) = YamiMUD::ANSI.strip(act(c, line).to_s)
end
