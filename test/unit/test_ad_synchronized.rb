# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.13) Synchronized techniques (data/synchronized_techniques.yml,
# lib/synchronized.rb) and companion behaviour modes (data/settings.yml
# companion_modes, the tactician in lib/companion_techniques.rb).
class TestAdSynchronized < Minitest::Test
  include AshenDominionSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
    ad_boot
    advance(1) # (the pack's hooks take the api from its one-second timer)
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def cs = @engine.companions
  def pack(name) = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval(name)
  def sync = pack("ADLib::SYNC")
  def mod = pack("ADSync")
  def tact = pack("ADCompTech")
  def modes = pack("ADCompanionModes")
  def prof = pack("ADCompProf")
  def plain(t) = ANSI.strip(t.to_s)
  def stage_value(st) = [0, 200, 400, 650, 900, 1000][st - 1]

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

  def rank!(comp, pid, rank)
    prof.xp_of(@api, comp)[pid.to_s] = [0, 20, 60, 140, 300][rank - 1]
  end

  def raise_to(c, pid, value)
    sid = pack("ADLib").skill_of(pid)
    @rpg.learned_skill?(c, sid) || @rpg.learn_skill(c, sid, force: true)
    2000.times { @rpg.skill_value(c, sid, :natural).to_f >= value ? break : @rpg.award_skill_xp(c, sid, 60) }
  end

  def ready_for(c, a)
    a["combined"].each { |pid, st| raise_to(c, pid, stage_value(st)) }
    STATS.each { |s| @rpg.set_base(c, s, 40) }
    c
  end

  STATS = %i[strength speed durability reflexes perception energy_control ability_output intelligence].freeze

  def play(secs)
    stop = @t + secs
    while @t < stop
      advance(0.25)
      @c.run_timeline(@t)
    end
  end

  def foe(room, proto = "ad_catalog:sand_jackal")
    f = @world.spawn(proto, into: room)
    @rpg.ensure_stats(f)
    f
  end

  # A gunner, a drone that fits Crossfire Protocol, and its technique learned.
  def crossfire_pair(name = "Gunner")
    c, comp = owner_with("rampart_drone", name)
    a = sync["ad_sync_crossfire_protocol"]
    ready_for(c, a)
    grow(comp, level: 8, bond: 50)
    rank!(comp, "ballistics", 2)
    mod.teach_all!(@api, c)
    [c, comp, a]
  end

  # A pyrokinetic, a beast that fits Burning Hunt, and its technique learned.
  def burning_pair(name = "Burner")
    c, comp = owner_with("bulwark_hound", name)
    a = sync["ad_sync_burning_hunt"]
    ready_for(c, a)
    grow(comp, level: 8, bond: 50)
    rank!(comp, "hunting", 2)
    mod.teach_all!(@api, c)
    assert @rpg.technique_known?(c, a["id"]), "learned"
    [c, comp, a]
  end

  # -- the set -------------------------------------------------------------------------------------------

  def test_twenty_to_thirty_each_for_a_character_and_companion_together
    assert_includes 20..30, sync.size
    others = @rpg.defs.techniques.values.reject { |x| sync.key?(x.id.to_s) }.map { |x| x.name.downcase }
    sync.each_value { |a| refute_includes others, a["name"].downcase, "#{a['name']}: a name of its own" }
    sync.each_value do |a|
      s = a["sync"]
      %w[with bond stamina part].each { |k| refute_nil s[k], "#{a['id']} #{k}" }
      t = @rpg.defs.techniques[a["id"]]
      refute_nil t, a["id"]
      assert_equal "script", t["mode"].to_s, "learned only together, never from a trainer"
      refute_match(/ad_|_/, t["hint"].to_s, "its hint is words")
      # a companion that could ever take part, and its half for each kind
      cats = mod.cats_for(a)
      refute_empty cats, a["id"]
      cats.each do |cat|
        d = @c.action_def(mod.part_id(a["id"], cat))
        refute_nil d, "#{a['id']}: its #{cat} half"
        assert_equal "npcs", d["users"].to_s, "a companion's half is the companion's"
      end
      # the character's half: lighter and slower than the same row as a combined technique
      assert_operator @c.action_def(a["id"])["cooldown"].to_f, :>, 0
    end
    # the eight the design names
    %w[Coordinated\ Ambush Crossfire\ Protocol Aegis\ Formation Neural\ Synchronization Biological\ Overdrive
       Remote\ Suppression Precision\ Strike Emergency\ Restoration].each do |n|
      assert(sync.values.any? { |a| a["name"] == n }, n)
    end
  end

  def test_the_characters_half_is_lighter_than_a_combined_techniques
    raw = YAML.safe_load_file(File.join(@root, "content", "ashen_dominion", "data", "synchronized_techniques.yml"))["techniques"]
    gen = pack("ADTechGen")
    specs = pack("ADLib::TECHNIQUES").values.reduce({}, :merge)
    profs = pack("ADLib::PROFICIENCIES").reject { |k, _| k == "general" }.flat_map { |cat, ps| ps.map { |id, p| [id, p.merge("category" => cat)] } }.to_h
    raw.each do |row|
      opt = row[5].reject { |k, _| %w[with bond stamina part modes].include?(k) }.merge("learn" => ["milestone"])
      plain = gen.combined([*row[0, 5], opt], specs, profs)
      a = sync[row[0]]
      assert_operator a["cooldown"], :>, plain["cooldown"], row[0]
      assert_operator a["mult"].to_f, :<, plain["mult"].to_f, row[0] if plain["mult"].to_f.positive?
    end
  end

  # -- learning ------------------------------------------------------------------------------------------

  def test_learned_only_together_once_ready_and_trusted
    c, comp = owner_with("rampart_drone")
    a = sync["ad_sync_crossfire_protocol"]
    refute sync.keys.any? { |id| @rpg.technique_known?(c, id) }, "none at creation"
    mod.teach_all!(@api, c)
    refute @rpg.technique_known?(c, a["id"]), "not before the character is ready"
    ready_for(c, a)
    grow(comp, level: 8, bond: 20)
    rank!(comp, "ballistics", 2)
    mod.teach_all!(@api, c)
    refute @rpg.technique_known?(c, a["id"]), "not before the companion trusts them"
    grow(comp, level: 8, bond: 50)
    rank!(comp, "ballistics", 1)
    mod.teach_all!(@api, c)
    refute @rpg.technique_known?(c, a["id"]), "not before the companion has practised"
    rank!(comp, "ballistics", 2)
    @world.move_actor(comp, @world.room("ad_wastes:old_highway"), silent: true)
    mod.teach_all!(@api, c)
    refute @rpg.technique_known?(c, a["id"]), "only beside it"
    @world.move_actor(comp, c.room, silent: true)
    mod.teach_all!(@api, c)
    assert @rpg.technique_known?(c, a["id"])
    assert(c.heard.any? { |l| l.include?("learned to move as one") && l.include?("Crossfire Protocol") }, c.heard.last(3).inspect)
    # never from a trainer
    e = assert_raises(YamiMUD::ValidationError) { @rpg.learn_technique(c, "ad_sync_pack_hunt", via: "trainer") }
    refute_match(/ad_sync/, e.message)
  end

  def test_mastery_synchronized_lists_them_in_words
    c, comp, a = burning_pair("Reader")
    out = plain(act(c, "mastery synchronized"))
    assert_match(/Synchronized techniques/, out)
    assert_match(/1 of #{sync.size} learned/, out)
    assert_match(/Burning Hunt\s+ready/, out)
    assert_match(/Crossfire Protocol\s+locked/, out)
    assert_match(/together with a construct companion with Ballistics at Practised, at bond 35/, out)
    refute_match(/ad_sync|ad_syncp|_part_/, out, "never an id")
    @world.move_actor(comp, @world.room("ad_wastes:caravan_way"), silent: true)
    assert_match(/Burning Hunt\s+known/, plain(act(c, "mastery synchronized")), "known, but no partner here")
    help = plain(act(c, "help companions"))
    assert_match(/protective/, help)
  end

  # -- using ---------------------------------------------------------------------------------------------

  def test_with_a_valid_partner_both_act_and_both_pay
    c, comp, a = burning_pair
    room = @world.room("ad_wastes:old_highway")
    room.npcs.each { |n| @world.destroy(n) }
    [c, comp].each { |x| @world.move_actor(x, room, silent: true) }
    f = foe(room)
    @c.engage(c, f)
    halves = []
    at_half = nil
    @engine.events.subscribe(:combat_action_started) do |e|
      next unless e[:actor].equal?(comp)

      halves << e[:act].defn.id.to_s
      at_half ||= @rpg.resource_value(comp, :stamina) if e[:act].defn.id.to_s.start_with?("ad_syncp_")
    end
    @rpg.set_resource(comp, :stamina, 100)
    cs.send(:cd, comp)["m"] = "manual" # (only the move: none of its own)
    before = @rpg.resource_value(comp, :stamina)
    xp = prof.xp_of(@api, comp)["hunting"].to_i
    @c.act(c, a["id"], target: f)
    play(6)
    assert_includes halves, mod.part_id(a["id"], "beast"), "its half"
    assert_operator at_half, :<=, before - a.dig("sync", "stamina") + 1, "paid from its own stamina"
    assert_operator prof.xp_of(@api, comp).values.sum.to_i, :>, xp, "and it practised"
    # a use is joined once, however often it is reported
    act = Struct.new(:defn, :target).new(Struct.new(:id).new(a["id"].to_sym), f)
    st = @rpg.resource_value(comp, :stamina)
    2.times { @engine.events.publish(:combat_action_completed, act: act, actor: c) }
    assert_operator st - @rpg.resource_value(comp, :stamina), :<=, a.dig("sync", "stamina") + 0.5, "once"
  end

  def test_without_a_partner_able_to_act_it_is_refused_in_words
    c, comp, a = burning_pair
    room = @world.room("ad_wastes:old_highway")
    room.npcs.each { |n| @world.destroy(n) }
    [c, comp].each { |x| @world.move_actor(x, room, silent: true) }
    f = foe(room)
    @c.engage(c, f)
    refuse = lambda do |pattern|
      paid = @rpg.resource_value(c, :stamina)
      e = assert_raises(YamiMUD::ValidationError) { @c.act(c, a["id"], target: f) }
      assert_match(pattern, e.message)
      refute_match(/ad_|_part_|ad_syncp/, e.message, "never an id")
      assert_equal paid, @rpg.resource_value(c, :stamina), "costs nothing"
    end
    @world.move_actor(comp, @world.room("ad_wastes:caravan_way"), silent: true)
    refuse.(/isn't with you|no companion with you/)
    @world.move_actor(comp, room, silent: true)
    @c.set_state(comp, "stunned", duration: 5)
    refuse.(/is stunned/)
    @c.clear_state(comp, "stunned")
    @rpg.set_resource(comp, :stamina, 3)
    refuse.(/too tired/)
    @rpg.set_resource(comp, :stamina, 100)
    cs.send(:cd, comp)["m"] = "passive"
    refuse.(/passive mode/)
    cs.send(:cd, comp)["m"] = "aggressive"
    cs.send(:cd, comp)["bd"] = 10.0
    refuse.(/doesn't trust you enough/)
    cs.send(:cd, comp)["bd"] = 50.0
    cs.send(:cd, comp)["s"] = "stowed"
    refuse.(/isn't with you|no companion with you/)
    cs.send(:cd, comp)["s"] = "active"
    @rpg.set_resource(comp, :health, 0)
    refuse.(/isn't with you|is down/) unless @c.alive?(comp)
  end

  def test_a_companion_that_does_not_fit_cannot_take_part
    c, comp = owner_with("echo_wisp", "Healer")
    a = sync["ad_sync_crossfire_protocol"]
    ready_for(c, a)
    @rpg.learn_technique(c, a["id"], via: "script", force: true)
    grow(comp, level: 8, bond: 90)
    _, why = mod.partner(@api, c, a)
    assert_match(/isn't a construct companion/, why)
  end

  def test_an_unavailable_companion_uses_nothing
    c, comp = owner_with("bulwark_hound", "Lone")
    grow(comp)
    room = @world.room("ad_wastes:old_highway")
    room.npcs.each { |n| @world.destroy(n) }
    @world.move_actor(c, room, silent: true)
    f = foe(room)
    @c.engage(c, f)
    started = []
    @engine.events.subscribe(:combat_action_started) { |e| started << e[:act].defn.id.to_s if e[:actor].equal?(comp) }
    play(8) # (it is elsewhere)
    assert_empty started.grep(/ad_ct_/), "nothing from a companion that isn't here"
    out = plain(act(c, "tactics #{comp.name.split.last.downcase} plated"))
    assert_match(/isn't here/, out)
  end

  # -- behaviour modes -----------------------------------------------------------------------------------

  def test_every_companion_has_the_six_modes_aggressive_by_bond
    c, comp = owner_with("lens_drone", "Spotter")
    list = cs.modes_for(comp)
    %w[passive defensive support protective utility].each { |m| assert_includes list, m }
    refute_includes list, "aggressive", "earned with trust"
    grow(comp, level: 5, bond: 15)
    cs.send(:check_milestones, comp) if cs.respond_to?(:check_milestones, true)
    cs.change_bond(comp, 1, "test", quiet: true)
    assert_includes cs.modes_for(comp), "aggressive"
    assert_equal "protective", modes.name("guard"), "the engine's other modes fight as one of the six"
  end

  # Indoors and out of the weather, so each mode's profile is its own.
  CALM = "ad_hollowmere:hall_of_whispers"

  def test_each_mode_chooses_by_its_own_lights
    c, comp = owner_with("bulwark_hound", "Moder")
    grow(comp)
    [c, comp].each { |x| @world.move_actor(x, @world.room(CALM), silent: true) }
    j = foe(c.room)
    modes::PROFILES.each_key do |m|
      cs.send(:cd, comp)["m"] = m
      assert_equal modes::PROFILES[m]["reserve"], modes.profile(@api, comp, c)["reserve"], "no weather indoors (#{m})"
    end
    max = @rpg.resource_max(c, :health)
    pick = lambda do |mode, owner_hp|
      cs.send(:cd, comp)["m"] = mode
      @rpg.set_resource(c, :health, (max * owner_hp).round)
      @rpg.set_resource(comp, :stamina, 100)
      tact.choose(@api, comp, c, j)&.[]("kind")
    end
    assert_includes %w[signature strike], pick.("aggressive", 1.0), "aggressive presses on"
    assert_nil pick.("defensive", 1.0), "defensive holds back against a jackal"
    assert_nil pick.("passive", 1.0), "passive stays out"
    assert_equal "support", pick.("support", 0.75), "support tends sooner than the rest"
    assert_nil pick.("aggressive", 0.75)&.then { |k| k == "support" ? k : nil }, "aggressive doesn't, at three quarters"
    assert_equal "utility", pick.("utility", 1.0), "utility plays its trick"
    assert_equal "defend", pick.("protective", 0.5), "protective shields its owner early"
    assert_nil pick.("manual", 0.2), "manual waits for orders"
  end

  def test_protective_goes_for_whoever_is_on_its_owner
    c, comp = owner_with("bulwark_hound", "Ward")
    grow(comp)
    room = @world.room("ad_wastes:old_highway")
    room.npcs.each { |n| @world.destroy(n) }
    [c, comp].each { |x| @world.move_actor(x, room, silent: true) }
    a = foe(room)
    b = foe(room)
    @c.engage(c, a)
    @c.engage(b, c)
    b.fighter.target = c if b.fighter.respond_to?(:target=)
    a.fighter.target = comp if a.fighter.respond_to?(:target=)
    c.fighter.target = a if c.fighter.respond_to?(:target=)
    cs.send(:cd, comp)["m"] = "protective"
    assert_equal b, tact.target_of(@api, comp, c), "the one attacking its owner"
    cs.send(:cd, comp)["m"] = "defensive"
    assert_equal a, tact.target_of(@api, comp, c), "otherwise its owner's target"
  end

  def test_it_keeps_a_reserve_and_the_weather_has_its_say
    c, comp = owner_with("rampart_drone", "Weathered")
    grow(comp)
    room = @world.room("ad_wastes:old_highway")
    room.npcs.each { |n| @world.destroy(n) }
    [c, comp].each { |x| @world.move_actor(x, room, silent: true) }
    boss = foe(room, "ad_catalog:ashmaw")
    cs.send(:cd, comp)["m"] = "defensive"
    @rpg.set_resource(comp, :stamina, 20) # (reserve 14: no attack that costs more than 6)
    k = tact.choose(@api, comp, c, boss)&.[]("kind")
    refute_includes %w[strike signature ultimate], k, "attacks never dig into the reserve"
    scope = @engine.environment.weather_scope(room)
    skip "no weather here" unless scope
    @engine.environment.set_weather(scope, "clear")
    base = modes.profile(@api, comp, c)
    @engine.environment.set_weather(scope, "sandstorm")
    sand = modes.profile(@api, comp, c)
    assert_operator sand["defend_owner_at"], :>, base["defend_owner_at"], "a sandstorm: it guards sooner"
    assert_includes sand["blind"], "construct"
    cs.send(:cd, comp)["m"] = "utility"
    @rpg.set_resource(comp, :stamina, 100)
    refute_equal "utility", tact.choose(@api, comp, c, boss)&.[]("kind"), "a machine's tricks are blind in a sandstorm"
    @engine.environment.set_weather(scope, "heatwave")
    heat = modes.profile(@api, comp, c)
    assert_operator heat["reserve"], :>, modes::PROFILES["utility"]["reserve"], "a heatwave: it paces itself"
  end

  def test_it_never_spams
    c, comp = owner_with("bulwark_hound", "Calm")
    grow(comp)
    room = @world.room("ad_wastes:old_highway")
    room.npcs.each { |n| @world.destroy(n) }
    [c, comp].each { |x| @world.move_actor(x, room, silent: true) }
    @c.engage(c, foe(room))
    cs.send(:cd, comp)["m"] = "aggressive"
    picks = []
    @engine.events.subscribe(:combat_action_started) { |e| picks << @t if e[:actor].equal?(comp) && e[:act].defn.id.to_s.start_with?("ad_ct_") }
    play(20)
    refute_empty picks
    picks.each_cons(2) { |x, y| assert_operator y - x, :>=, modes::SET["min_gap"].to_f - 0.01, "never closer than its gap" }
  end

  # -- in words ------------------------------------------------------------------------------------------

  # Every bonus and penalty Ashen Dominion gives is named in words in a
  # statistic's breakdown: a companion's passive, its technique's boost and
  # hindrance, a synchronized shield, survival's conditions.
  def test_every_bonus_is_named_in_words
    c, comp = owner_with("bulwark_hound", "Named")
    grow(comp)
    play(6) # (its passives settle: Thick Hide, +1 durability)
    tact.boost!(@api, c, [["durability", 2]], "ad_comptech:#{comp.id}:defend")
    f = foe(c.room)
    tact.boost!(@api, f, [["perception", -3]], "ad_comptech:#{comp.id}:utility")
    tact.boost!(@api, c, [["strength", 3]], "ad_sync:#{comp.id}")
    surv = pack("ADSurvival")
    surv.penalty(c, @api, "sandblind")
    surv.threshold_changed(c, @api, "parched", true)
    seen = []
    %w[durability strength perception reflexes].each do |st|
      out = plain(act(c, "stats #{st}"))
      seen << out
      out.scan(/^\s*Modifier:.*$/).each do |line|
        refute_match(/\bad[ _]|_|\bn-[a-z0-9]{6,}/, line, "in words: #{line}")
      end
    end
    all = seen.join("\n")
    assert_match(/from .*\(your bulwark hound\)/, all, "a companion's passive, by name")
    assert_match(/Brace the Line \(your bulwark hound\)/, all, "a companion technique, by name")
    assert_match(/moving as one with your bulwark hound/, all)
    assert_match(/sandblindness/, all)
    assert_match(/being parched/, all)
    out = plain(act(c, "stats perception")) # (the hindrance is on the foe; its breakdown is a staff's view)
    refute_match(/ad_comptech/, out)
  end

  # -- persistence ---------------------------------------------------------------------------------------

  def test_companion_cooldowns_survive_a_restart_and_a_copyover
    [false, true].each do |hot|
      name = hot ? "Hotter" : "Cooler"
      c, comp = owner_with("bulwark_hound", name)
      grow(comp, level: 5, bond: 0)
      id = "ad_ct_bulwark_hound_defend"
      @c.act(comp, id)
      play(8) # (its cooldown starts when it is done)
      d = @c.action_def(id)
      left = @c.cooldown_left(comp, d)
      assert_operator left, :>, 3, "cooling down"
      @engine.save_character(c)
      ad_restart(hot: hot)
      advance(1)
      c = ad_load(name)
      comp = cs.companions_of(c).first
      refute_nil comp, "it came back"
      assert_operator @c.cooldown_left(comp, @c.action_def(id)), :>, 0, "still cooling down after a #{hot ? 'copyover' : 'restart'}"
    end
  end

  # -- in solo and party fights --------------------------------------------------------------------------

  def test_solo_and_party_fights_with_companions_and_synchronized_moves
    room = @world.room("ad_wastes:old_highway")
    room.npcs.each { |n| @world.destroy(n) }
    g, drone, a = burning_pair("Lead")
    h, wisp = owner_with("echo_wisp", "Mender")
    grow(wisp)
    cs.evolve!(h, wisp, cs.evolution_options(h, wisp).first&.id) rescue cs.evolve!(h, wisp)
    [g, drone, h, wisp].each { |x| @world.move_actor(x, room, silent: true) }
    @engine.parties.create(g) rescue nil
    party = @engine.parties.party_of(g)
    @engine.parties.add(party, h) rescue nil if party
    boss = foe(room, "ad_catalog:ashmaw")
    [g, h].each { |x| @c.engage(x, boss) }
    used = Hash.new(0)
    @engine.events.subscribe(:combat_action_started) { |e| used[e[:act].defn.id.to_s] += 1 if [drone, wisp].any? { |x| x.equal?(e[:actor]) } }
    warns = []
    sub = YamiMUD::Log.respond_to?(:on_warn) ? YamiMUD::Log.on_warn { |m| warns << m if m.include?("ashen_dominion") } : nil
    @c.act(g, a["id"], target: boss)
    @rpg.set_resource(h, :health, (@rpg.resource_max(h, :health) * 0.4).round)
    play(30)
    assert(used.keys.any? { |k| k.start_with?("ad_ct_bulwark_hound") }, "the hound fought: #{used.inspect}")
    assert(used.keys.any? { |k| k.start_with?("ad_ct_echo_wisp") || k == "ad_soothing_echo" }, "the wisp tended: #{used.inspect}")
    assert(used.keys.any? { |k| k.start_with?("ad_syncp_burning_hunt") }, "the synchronized move: #{used.inspect}")
    assert_empty warns if sub
  end
end
