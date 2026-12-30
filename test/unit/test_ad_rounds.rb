# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"

# The Ashen Dominion fights in rounds (1.0.35, data/rounds.yml). The
# system itself: test_combat_rounds.rb; what each technique is worth:
# test/integration/test_ad_technique_balance.rb.
class TestAdRounds < Minitest::Test
  include AshenDominionSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    ad_boot
    @begun = Hash.new { |h, k| h[k] = [] }
    @engine.events.subscribe(:combat_action_completed) { |e| (a = e[:act]).data[:reaction] || @begun[a.actor] << [a.data[:begins], a.data[:done_at], a.defn.id, a.channel] }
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

  def seconds(n)
    (n * 4).to_i.times do
      advance(0.25)
      @c.run_timeline
      yield if block_given?
    end
  end

  def rounds_of(id, who = @someone ||= ad_char("Someone"))
    d = @c.action_def(id)
    a = Combat::Act.new(id: "x", seq: 0, defn: d, actor: who, declared: 0)
    a.profile = {}
    @c.base_rounds(a, @c.defs.mode("ad_rounds"))
  end

  # Nobody, of any kind, began a thing while another of theirs was going on.
  def assert_one_at_a_time
    @begun.each do |who, acts|
      list = acts.reject { |x| x[3] || x[0].nil? }.sort_by(&:first)
      list.each_cons(2) { |x, y| assert_operator y[0], :>=, x[1] - 0.001, "#{who.name}: #{y[2]} during #{x[2]}" }
    end
  end

  def test_the_game_fights_in_rounds
    assert_equal "ad_rounds", @c.policy("default_mode")
    assert_empty @c.defs.problems
    m = @c.defs.mode("ad_rounds")
    assert_equal [2.0, 1], [@c.round_seconds(m), m["queue_limit"]]
  end

  def test_how_long_things_take
    { "attack" => [0, 1, 0], "ad_riving_cut" => [0, 1, 1], "ad_siege_barrage" => [2, 1, 1], "ad_heartseeker" => [2, 1, 1],
      "ad_last_cut_of_kharn" => [2, 1, 1], "ad_absolute_zero" => [2, 1, 1], "ad_braced_fire" => [1, 1, 1], "ad_long_shot" => [1, 1, 1],
      "ad_font_of_life" => [1, 1, 1], "ad_quickdraw" => [0, 1, 1], "flee" => [0, 1, 0], "reload" => [1, 1, 0], "ad_quake" => [2, 1, 1] }.each do |id, want|
      assert_equal want, rounds_of(id), id
    end
    m = @c.defs.mode("ad_rounds")["weapons"]
    assert_equal [1, 1, 0], m["heavy_gun"]["fire"]
    assert_equal [1, 1, 0], m["sniper_rifle"]["fire"]
  end

  # Every action there is: between one round and five; ultimates four; and
  # every technique, however quick, a round to recover from.
  def test_every_action_has_a_sensible_length
    seen = Hash.new(0)
    @c.defs.all(:action).each_value do |d|
      p, e, r = rounds_of(d.id)
      seen[p + e + r] += 1
      assert_includes 1..5, p + e + r, d.id
      assert_operator r, :>=, 1, "#{d.id}: recovery" if @rpg.technique_actions.key?(d.id) && !d["reaction"]
      next unless Hash(d["presentation"])["kind"] == "ultimate"

      assert_equal 4, p + e + r, d.id
      assert_operator d["interrupt_resist"].to_f, :>, 0, "#{d.id}: hard to break"
    end
    assert_operator seen[1], :>, 100
    assert_operator seen[2], :>, 200
    assert_operator seen[3] + seen[4], :>, 60
  end

  def test_creatures_companions_and_players_keep_to_the_same_rounds
    road = @world.room("ad_wastes:old_highway")
    party = Array.new(3) do |i|
      c = prepare!(ad_char("Ally#{%w[one two three][i]}", profs: [%w[swordsmanship engineering], %w[rifle_mastery medicine], %w[pyrokinesis tracking]][i]))
      @world.place_character(c, road)
      @engine.companions.companions_of(c).each { |x| x.move_to(road) unless x.room.equal?(road) }
      c
    end
    foes = [@world.spawn("ad_catalog:reaver_captain", into: road)] + Array.new(3) { @world.spawn("ad_catalog:ashmaw", into: road) }
    party.each { |c| run_line(c, "autotech on") }
    party.each_with_index { |c, i| run_line(c, "kill #{i.zero? ? 'captain' : 'ashmaw'}") }
    seconds(60) do
      (party + foes).each { |x| @rpg.set_resource(x, :health, @rpg.resource_max(x, :health)) if x.world && @c.alive?(x) }
    end
    assert_operator @begun.keys.count { |x| x.is_a?(Mobile) }, :>=, 4, "creatures and companions fought"
    party.each { |c| assert_operator @begun[c].size, :>=, 10, c.name }
    assert_one_at_a_time
    eng = party.map { |c| c.fighter.engagement }.compact.uniq
    @begun.each_value do |l|
      l.each { |b, _, id, _| assert(eng.any? { |e| (((b - e.started) / 2.0) % 1).then { |x| [x, 1 - x].min < 0.01 } }, "#{id} off the beat") if b && b > 55 }
    end
  end

  # Between two players, one mashing every key it has and one waiting for
  # its turns: the same basic attacks (1.0.36: Speed and the weapon decide
  # those), and one technique at a time beside them, however many are asked for.
  def test_mashing_gains_nothing_between_players
    ring = @world.room("ad_wastes:old_highway")
    a, b = %w[Masher Patient].map { |n| prepare!(ad_char(n, profs: %w[swordsmanship unarmed_combat])) }
    [a, b].each { |c| @world.place_character(c, ring) }
    ring.set_flag("arena")
    @engine.companions.then { |cs| [a, b].each { |c| cs.companions_of(c).each { |x| x["combat_behavior"] = "passive" } } }
    run_line(a, "kill patient")
    names = @c.usable_actions(a).select { |d| d["kind"] == "attack" && !d["auto"] }.map(&:name).first(8)
    seconds(60) do
      [a, b].each { |c| @rpg.set_resource(c, :health, @rpg.resource_max(c, :health)) }
      names.each { |n| run_line(a, "perform #{n}") }
    end
    basic, own = @begun[a].partition { |_, _, id, _| id == "attack" }
    theirs = @begun[b].select { |_, _, id, _| id == "attack" }
    assert_operator (basic.size - theirs.size).abs, :<=, 2, "#{basic.size} against #{theirs.size}"
    assert_operator basic.size, :>=, 30, "every round"
    assert_operator own.size, :<=, 15, "techniques take two rounds or more"
    assert_one_at_a_time
  end

  def test_a_heavy_weapon_is_told_as_it_is_brought_to_bear
    c = prepare!(ad_char("Yami", profs: %w[heavy_weapons swordsmanship]))
    other = ad_char("Watcher")
    road = @world.room("ad_wastes:old_highway")
    [c, other].each { |x| @world.place_character(x, road) }
    gun = c.items.find { |i| @g.gear?(i) && @g.view(i).weapon&.[]("class") == "heavy_gun" }
    @g.worn_items(c).keys.select { |i| @g.view(i).weapon }.each { |i| @g.unequip(c, i) }
    @g.equip(c, gun, force: true)
    @world.spawn("ad_catalog:reaver_captain", into: road)
    run_line(c, "kill captain")
    seconds(0.5)
    run_line(c, "queue braced fire")
    seconds(15) # (the technique, then basic shots with the hands free)
    said = c.heard.join("\n")
    assert_match(/COMBAT — The Old Highway\n.+ vs\. .+\n─+ ROUND 1 ─+/i, said)
    assert_match(/^You bring your thresher cannon to bear, aiming at the Reaver captain\.$/i, said, "(1.0.36: a basic shot, beside techniques)")
    assert_match(/^PREPARATION\nYou heave your heavy gun onto your shoulder, aiming toward the Reaver captain\.$/i, said)
    assert_match(/^EXECUTION\nLocked and loaded, you let it go\.$/, said)
    assert_match(/^RECOVERY\nYou steady your stance as smoke pours from the barrel\.\nBraced Fire is recovering\. Next action available in 1 round\.$/, said)
    assert_match(/Yami heaves|heaves (his|her|their|its) heavy gun/, other.heard.join("\n"))
    refute_match(/%\{|n-[a-z0-9]{8}/, said)
  end

  # ("vs." ends no sentence: "Yami vs. a Reaver raider")
  def test_who_fights_whom_is_written_as_names_are
    c = prepare!(ad_char("Yami"))
    foe = @world.spawn("ad_catalog:reaver_raider", into: c.room)
    line = @world.appearance.resolve("#{c.pn} vs. #{foe.pn}. #{foe.pn} waits.", c)
    assert_match(/ vs\. a Reaver raider\. A Reaver raider waits\.\z/, ANSI.strip(line))
  end

  # An instant technique: ready and used in one round, then the recovery.
  def test_an_instant_technique_is_told_by_its_stages_too
    c = prepare!(ad_char("Yami", profs: %w[swordsmanship tracking]))
    @world.place_character(c, @world.room("ad_wastes:old_highway"))
    @world.spawn("ad_catalog:reaver_captain", into: c.room)
    run_line(c, "kill captain")
    @c.hold(c)
    run_line(c, "queue riving cut")
    seconds(5)
    said = c.heard.join("\n")
    same = said[/^PREPARATION\nYou draw your blade back, shoulders turning behind it\.\nEXECUTION\nThe blade comes round in a sweeping arc!\n.*?(?=\n─+ ROUND)/m]
    refute_nil same, said
    refute_includes same, "ROUND"
    assert_match(/─+\n(?:.*\n)*?RECOVERY\nYou recover your footing.*\nRiving Cut is recovering\. Next action available in 1 round\./, said)
    refute_match(/◆/, said, "no second heading")
  end

  # Speed never does away with a technique's recovery, nor strength with a
  # creature's warning.
  def test_what_statistics_leave_alone
    c = prepare!(ad_char("Swift", profs: %w[swordsmanship tracking]))
    %w[speed strength energy_control intelligence].each { |st| @rpg.set_base(c, st, 200) }
    t = ->(who, id) { @c.timing(Combat::Act.new(id: "z", seq: 0, defn: @c.action_def(id), actor: who, declared: 0))[:rounds] }
    a = t.(c, "ad_riving_cut")
    assert_equal [0, 1, 1], a
    boss = @world.spawn("ad_catalog:ashmaw", into: c.room)
    @rpg.ensure_stats(boss)
    @rpg.set_base(boss, "strength", 200)
    assert_equal [2, 1, 1], t.(boss, "ad_quake")
  end

  # A boss's area attack is seen coming for as many rounds as it takes, can
  # be counted down, and lands on everyone in the round it was said to.
  def test_ashmaws_quake_is_counted_down
    a = prepare!(ad_char("Kael"))
    b = prepare!(ad_char("Mira"))
    pit = @world.room("ad_wastes:old_highway")
    boss = @world.spawn("ad_catalog:ashmaw", into: pit)
    @rpg.ensure_stats(boss)
    [a, b].each do |c|
      @world.place_character(c, pit)
      @c.engage(c, boss)
      @c.hold(c)
    end
    @c.hold(boss)
    struck = []
    @engine.events.subscribe(:combat_attack_connected) { |e| struck << [@t, e[:outcome].defender] if e[:act].defn.id == "ad_quake" }
    @engine.events.subscribe(:combat_attack_missed) { |e| struck << [@t, e[:outcome].defender] if e[:act].defn.id == "ad_quake" }
    a.heard.clear
    @c.act(boss, "ad_quake", target: a)
    begun = @t
    seconds(3.75)
    assert_empty struck
    said = a.heard.join("\n")
    assert_match(/⚠ ASHMAW — QUAKE\nAshmaw burrows beneath the sand.*\n  Incoming area attack! \(2 rounds, can be interrupted\)/, said)
    assert_match(/Ashmaw is still preparing Quake! \(2\/3\)/, said)
    seconds(0.5)
    assert_empty [a, b] - struck.map(&:last)
    assert(struck.all? { |t, _| (t - begun - 4.0).abs < 0.01 })
    heads = a.heard.join("\n").scan(/ROUND (\d+)/).flatten
    assert_equal heads.uniq, heads, "each round headed once"
  end

  # Something under way when a character's connection drops goes on or is
  # over; it is never done twice, and nothing of it is saved.
  def test_nothing_half_done_is_saved
    c = prepare!(ad_char("Gone", profs: %w[heavy_weapons swordsmanship]))
    @world.place_character(c, @world.room("ad_wastes:old_highway"))
    @world.spawn("ad_catalog:ashmaw", into: c.room)
    run_line(c, "kill ashmaw")
    seconds(1)
    saved = JSON.generate(c.to_h)
    refute_match(/"begins"|"queue"|"stalled"/, saved)
    stamina = @rpg.resource_value(c, :stamina)
    @c.cancel_all(c, reason: :left)
    assert_operator @rpg.resource_value(c, :stamina), :>=, stamina
  end
end
