# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../combat_support"
require_relative "../ashen_dominion_support"
require_relative "../vehicle_support"

# (1.0.12) The combat feed (Combat::Feed, Presentation::Narration,
# Presentation::CombatText; docs/PRESENTATION.md#combat-presentation):
# display modes, narration, ability headers, the damage breakdown, filters
# and condensed party lines, boss announcements, telegraphs, phases and
# victories, effects, cooldowns, summaries, the HUD, builders' templates
# and settings, accessibility, persistence; and above all that none of it
# changes a fight: the same seeded fight, told in every mode with every
# option, resolves to the same numbers, timers, targets, costs, AI
# choices and rewards as with nobody reading.
class TestADCombatFeed < Minitest::Test
  include CombatSupport

  P = YamiMUD::Presentation
  CT = YamiMUD::Presentation::CombatText

  # Raw lines (tags kept) for one reader.
  def raw(c)
    out = []
    c.define_singleton_method(:send_text) { |t| out << t.to_s }
    out
  end

  def plain(lines) = lines.map { |l| ANSI.strip(l.to_s) }
  def set(c, name, value) = P::Prefs.set(@engine, c, name, value)

  # -- modes ---------------------------------------------------------------------------------------

  def strikes(modes)
    fixed(", pvp: true")
    a = char("Aria")
    b = char("Bo")
    w = char("Wen")
    modes.each { |who, m| set({ a: a, b: b, w: w }[who], "combat", m) }
    logs = [a, b, w].map { |c| raw(c) }
    wield(a, "armory:steel_sword")
    %i[strength speed reflexes].each { |x| set_stat(a, x, 40) }
    log = []
    @c.log_hook = ->(e) { log << e }
    @c.engage(a, b)
    run_for(6)
    [*logs.map { |l| plain(l) }, log]
  end

  # One blow told the four ways: compact one line; standard the sentence
  # and, for those involved, its result line with the logged amount;
  # detailed with the breakdown down to that amount; onlookers never a
  # number in any mode.
  def test_each_mode_tells_the_same_blow
    %w[compact standard cinematic detailed technical].each do |mode|
      mine, theirs, others, log = strikes(a: mode, b: mode, w: mode)
      hits = log.select { |e| e["combatant"] == "c-aria" && e["final"].to_f.positive? }
      refute_empty hits, mode
      if mode == "compact"
        assert(mine.all? { |l| !l.include?("\n") }, "compact: one line each: #{mine.first(3)}")
        hits.each { |h| assert(mine.any? { |l| l.match?(/\A> Bo -#{h['final'].round}!?\z/) }, "#{h['final']} in #{mine}") }
      else
        hits.each { |h| assert(mine.any? { |l| l.match?(/\n  ↳ #{h['final'].round} slashing damage/) }, "#{mode}: #{h['final']} in #{mine}") }
        hits.each { |h| assert(theirs.any? { |l| l.match?(/\n  ↳ #{h['final'].round} slashing damage/) }, "#{mode}: the defender's amount") }
      end
      if %w[detailed technical].include?(mode)
        assert(mine.any? { |l| l.match?(/base [\d.]+ \(a steel sword\).*→ \d+/) }, "#{mode}: the attacker's breakdown: #{mine}")
        assert(theirs.any? { |l| l.match?(/[\d.]+ incoming.*→ \d+/) }, "#{mode}: the defender's breakdown")
        refute(mine.any? { |l| l.match?(/armour -|durability -/) }, "the attacker never learns what the defender's protection took, by source")
      end
      refute(others.any? { |l| l.match?(/↳|\d+ slashing|-\d/) }, "#{mode}: onlookers learn no numbers: #{others}")
      @engine.shutdown!
    end
  end

  # -- filters -------------------------------------------------------------------------------------

  def test_filters_hide_routine_lines_never_important_ones
    pack("duels", "combat_policy pvp: true\n") # (chance left in: some blows miss)
    boot(PACKS + %w[duels])
    a = char("Aria")
    b = char("Bo")
    set(b, "combat_misses", "hide")
    theirs = raw(b)
    wield(a, "armory:steel_sword")
    log = []
    @c.log_hook = ->(e) { log << e }
    @c.engage(a, b)
    run_for(20)
    missed = log.count { |e| e["combatant"] == "c-aria" && e["contact"] == "missed" }
    hit = log.count { |e| e["combatant"] == "c-aria" && e["final"].to_f.positive? }
    assert_operator missed, :>, 0, "some missed"
    refute(plain(theirs).any? { |l| l.match?(/Aria's slash (?:misses|goes wide)/) }, "misses hidden")
    assert_equal hit, plain(theirs).count { |l| l.include?("↳") && l.start_with?("Aria") }, "every blow that landed is still told"
    assert_raises(ValidationError) { set(b, "combat_allies", "sometimes") }
  end

  # -- accessibility -------------------------------------------------------------------------------

  def test_ascii_screen_readers_and_colour_free_themes
    %w[ascii screenreader monochrome].each do |how|
      fixed(", pvp: true")
      a = char("Aria")
      b = char("Bo")
      case how
      when "ascii" then set(a, "charset", "ascii")
      when "screenreader" then set(a, "screenreader", "on")
      when "monochrome" then set(a, "theme", "monochrome")
      end
      out = raw(a)
      wield(a, "armory:steel_sword")
      @c.engage(a, b)
      @c.act(a, "heavy", target: b)
      run_for(8)
      refute_empty out
      case how
      when "ascii" then assert(out.all? { |l| l.ascii_only? }, "ASCII only: #{out.reject(&:ascii_only?).first}")
      when "screenreader" then refute(out.any? { |l| l.match?(/[↳◆⚠✦★]|->/) }, "words, not marks: #{out.first(4)}")
      when "monochrome" then refute(out.any? { |l| l.match?(/\{(?:b?(?:red|green|yellow|blue|magenta|cyan|white)|#\h{6})\}/) }, out.first(3).inspect)
      end
      @engine.shutdown!
    end
    t = P::Theme::BUILTIN["colorblind"]
    %w[you_hit hit_you dmg_out dmg_in ally hostile].each { |r| refute_match(/red|green/, t[r], "#{r}: no red against green") }
  end

  # -- builders ------------------------------------------------------------------------------------

  # A pack's narration for a creature is told when it attacks; the
  # Studio's record wins; settings and templates are checked.
  def test_builders_narration_and_settings
    pack("tales", <<~RUBY)
      combat_narration :wolf_bite, when: { creature: "arena:wolf", contact: :hit }, text: ["%{attacker} sink%{s} %{attackers} fangs into %{location}!"]
      combat_presentation labels: { ability: "MOVE" }, terms: { party_damage: "Pack damage" }, defaults: { combat_summary: "on" }
    RUBY
    boot(PACKS + %w[tales])
    a = char("Aria")
    out = raw(a)
    wolf = npc("arena:wolf")
    @c.engage(wolf, a)
    run_for(20)
    assert(plain(out).any? { |l| l.match?(/\AA grey wolf sinks a grey wolf's fangs into your \w+!/) }, plain(out).first(8).inspect)
    assert_equal "MOVE", @c.ability_label(@c.defs.action("firebolt"))
    assert_equal "Pack damage", @c.term("party_damage")
    assert_equal "on", P::Prefs.get(@engine, a, "combat_summary"), "a pack's display default"
    # checks
    assert_raises(ContentError) { boot_with("bad1", "combat_narration :x, when: { creature: 'a:b' }, text: ['%{nonsense}']") }
    assert_raises(ContentError) { boot_with("bad2", "combat_narration :x, when: { colour: 'red' }, text: ['hi']") }
    assert_raises(ContentError) { boot_with("bad3", "combat_presentation terms: { nothing: 'x' }") }
    assert_raises(ContentError) { boot_with("bad4", "combat_presentation defaults: { theme: 'plain' }") }
    assert_raises(ValidationError) { P.check_record("combat_narration", { "when" => {}, "text" => ["{send:x}"] }) }
    P.check_record("combat_presentation", { "labels" => { "boss" => "TYRANT" } })
    # an action's own lines with a severity range: told only for blows that hard
    n = P::Narration
    assert_raises(ValidationError) { n.check_own!({ "hit" => [{ "text" => "x", "min_severity" => 7 }] }) }
    assert_raises(ValidationError) { n.check_own!({ "hit" => [{ "text" => "x", "min_severity" => 4, "max_severity" => 2 }] }) }
    assert_raises(ValidationError) { n.check_own!({ "hit" => [{ "words" => "x" }] }) }
    assert_raises(ContentError) do
      boot_with("bad5", "combat_action :zap, type: 'attack', messages: { hit: [{ text: 'x', min_severity: 9 }] }")
    end
    own = { "hit" => [{ "text" => "%{attacker} nick%{s} %{location}.", "max_severity" => 1 },
                      { "text" => "%{attacker} devastate%{s} %{location}.", "min_severity" => 5 }] }
    narr = @engine.presentation.narration
    told = ->(tier) { narr.send(:own_texts, own["hit"], Struct.new(:tier).new(tier)) }
    assert_equal ["%{attacker} nick%{s} %{location}."], told.(0)
    assert_equal [], told.(3), "no line for this severity: the built-in narration is used"
    assert_equal ["%{attacker} devastate%{s} %{location}."], told.(5)
  end

  def boot_with(name, src)
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    pack(name, "#{src}\n")
    boot(PACKS + [name], { "game" => { "strict_content" => true } })
  ensure
    FileUtils.rm_rf(File.join(@root, "content", name))
  end

end

# Machines, transformations and the surroundings.
class TestADCombatFeedVehicles < Minitest::Test
  include VehicleSupport

  # A mech's crew is told the damage to its systems as one block, the
  # systems it takes offline, and their return; its wreck is a defeat.
  def test_system_damage_is_told_to_the_crew
    vboot
    a = vchar("Aria", "mechbay")
    m = vspawn("war_mech", "mechbay", owner: a)
    @v.board(a, m, want: "control")
    heard = []
    a.define_singleton_method(:send_text) { |t| heard << ANSI.strip(t.to_s) }
    cannon = @v.installed(m).keys.find { |i| i.proto_id == "motorpool:autocannon" }
    @g.degrade(cannon, @g.view(cannon).max_durability * 0.8)
    @v.evaluate_damage(m)
    block = heard.find { |l| l.include?("SYSTEM DAMAGE") }
    refute_nil block, heard.inspect
    assert_match(/▣ SYSTEM DAMAGE — #{Regexp.escape(ANSI.strip(m.name).upcase)}/, block)
    lost = Array(@v.vd(m)["dis"]) + Array(@v.vd(m)["dhp"])
    refute_empty lost, "the damaged cannon's hardpoint is disabled"
    assert_match(/Offline: .*mech right arm weapons/, block)
    heard.clear
    @v.evaluate_damage(m)
    assert_empty heard, "told once, not again for the same damage"
    # mended: what came back online, as one line
    YamiMUD::Gear::ItemData.change(cannon) { |g| g.delete("dur") }
    @g.item_changed(cannon)
    @v.evaluate_damage(m)
    assert(heard.any? { |l| l.match?(/▣ Back online: mech right arm weapons/) }, heard.inspect)
  end

  # A transformation in a fight is announced, named in narration (the
  # cinematic mode) and listed among effects with its time left.
  def test_a_transformation_in_a_fight
    vboot(%w[appearance])
    a = vchar("Aria")
    d = @world.spawn("arena:dummy", into: mp("yard")) rescue @world.spawn("arena:dummy", into: @world.room("arena:yard"))
    @world.move_actor(a, d.room) unless a.room.equal?(d.room)
    heard = []
    a.define_singleton_method(:send_text) { |t| heard << ANSI.strip(t.to_s) }
    @engine.combat.engage(a, d)
    @engine.appearance.transform(a, "werewolf")
    assert(heard.any? { |l| l.include?("TRANSFORMATION — WOLF SHAPE") }, heard.inspect)
    fx = @engine.combat.active_effects(a).find { |e| e["kind"] == "transformation" }
    assert_equal "Wolf shape", fx["name"]
    assert_operator fx["left"], :>, 500
    assert_equal "In wolf shape form", @engine.combat.transformation_phrase(a)
    # (1.0.12) the surroundings at most once in a while, not on every blow
    @engine.environment.stub(:dark_for?, true) do
      assert_equal "in the darkness", @engine.combat.environment_phrase(a)
      assert_nil @engine.combat.environment_phrase(a), "not again at once"
    end
    # the surroundings: their own colour and filter
    heard.clear
    @engine.combat.present_environment(a, "The ground burns underfoot.", amount: 4, resource: "health")
    assert_includes heard, "≈ The ground burns underfoot. (4 health)"
    YamiMUD::Presentation::Prefs.set(@engine, a, "combat_environment", "hide")
    heard.clear
    @engine.combat.present_environment(a, "The ground burns underfoot.", amount: 4)
    assert_empty heard
  end
end

# Ids that repeat from run to run, while a test asks for them (NPC ids seed
# their AI's timing): two runs of one fight are then the same fight.
module FixedIds
  class << self
    attr_accessor :counter
  end

  def generate(prefix)
    return super if FixedIds.counter.nil?

    "#{prefix}-t#{(FixedIds.counter += 1).to_s(36)}"
  end
end
YamiMUD::ID.singleton_class.prepend(FixedIds)

# The same, in the Ashen Dominion: six players, companions, a healer and
# Ashmaw (data/combat_presentation.yml).
class TestADCombatFeedAshen < Minitest::Test
  include AshenDominionSupport

  P = YamiMUD::Presentation
  CT = YamiMUD::Presentation::CombatText

  # The feed as it is told in seconds (every mode but rounds). (1.0.35) The
  # game itself now fights in rounds: that feed is in test_ad_rounds.rb and
  # test_combat_rounds.rb.
  def ad_boot(config = {}, **kw) = super(Config.deep_merge({ "combat" => { "mode" => "hybrid" } }, config), **kw)

  # Raw lines (tags kept) for one reader, names as that reader knows them.
  def raw(c)
    out = []
    app = @engine.appearance
    c.define_singleton_method(:send_text) { |t| out << app.resolve(t.to_s, self) }
    out
  end

  def plain(lines) = lines.map { |l| ANSI.strip(l.to_s) }
  def set(c, name, value) = P::Prefs.set(@engine, c, name, value)

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
  end

  def teardown
    FixedIds.counter = nil
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  # -- helpers -------------------------------------------------------------------------------------

  def ad_room = @world.room("ad_wastes:old_highway")

  def ad_advance(seconds) = (seconds * 4).to_i.times { advance(0.25) && @c.run_timeline }


  def party_of(players)
    party = @engine.parties.create(players.first)
    players.drop(1).each { |x| @engine.parties.join!(party, x, via: "test") }
    party
  end


  # Fixed ids and a fixed seed: two runs of the same fight are the same
  # fight (NPC ids seed their AI's timing; skill practice draws on rand).
  def deterministic!
    FixedIds.counter = 0
    srand(7)
  end

  # Two runs compared number by number must depend on nothing but the
  # fight. Outside the fight, two things go by the machine rather than the
  # test's clock:
  #   - the world's clock and weather follow real time (a sandstorm or
  #     nightfall arriving during one run and not the other changes
  #     Ashmaw's damage);
  #   - loops with a wall-clock budget (the ambient AI's decisions per
  #     tick, effects expiring per tick) leave work for the next tick when
  #     the machine is busy, whatever keeps it busy;
  #   - companions roll their growth and obedience on a generator of their
  #     own (1.0.12: eight companions in the fight).
  # Here the world keeps the test's time with seeded weather, and those
  # budgets are unlimited, so the comparison is of outcomes, not of real
  # time or CPU time. (Found by the full suite: one run in a loaded
  # process had one strike fewer.)
  def steady_clocks!
    env = @engine.environment
    env.instance_variable_set(:@now, -> { 1_800_000_000.0 + @t })
    env.rng = Random.new(7)
    env.instance_variable_get(:@weather).clear
    if (brain = @engine.instance_variable_get(:@brain))
      brain.instance_variable_set(:@budget_ms, 1e9)
      brain.instance_variable_set(:@catchup_ms, 1e9)
    end
    @rpg.instance_variable_set(:@expiry_budget, 1e9)
    # companions roll their growth and obedience on their own generator
    @engine.companions.instance_variable_set(:@rng, Random.new(7))
  end

  # Six players and their companions against Ashmaw for a minute: every
  # strike logged in full, everyone's resources, cooldowns and states, the
  # boss, rewards. `present` sets up how each player reads the fight.
  def ashmaw_fight(present)
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
    deterministic!
    ad_boot
    steady_clocks!
    room = ad_room
    ps = %w[Kael Vex Darius Mira Ren Oda].map { |n| prepare!(ad_char(n)) }
    healer = prepare!(ad_char("Sela", civ: "veiled_covenant", profs: %w[healing biological_manipulation]))
    @rpg.set_base(healer, :restoration, 500)
    @rpg.learn_technique(healer, "ad_font_of_life", force: true)
    # (1.0.12) the eighth, and every companion in the fight
    yami = prepare!(ad_char("Yami", civ: "meridian_collective", profs: %w[sniper_mastery animal_handling], companion: "splice_hound"))
    ps << yami
    everyone = ps + [healer]
    everyone.each { |x| @world.place_character(x, room) }
    everyone.each { |x| @engine.companions.companions_of(x).each { |cp| @world.move_actor(cp, room, silent: true) } }
    party_of(everyone)
    present.call(everyone)
    log = []
    @c.log_hook = ->(e) { log << e.reject { |k, _| %w[t seed].include?(k) } }
    rewards = []
    @engine.events.subscribe(:combat_reward_distributed, owner: :feed_test) do |e|
      rewards << { "shares" => e[:shares], "given" => e[:given], "contribution" => e[:contribution] }
    end
    boss = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(boss)
    ps.each { |x| @c.engage(x, boss) }
    # each companion sent in, as its owner orders ('companion attack')
    cs = @engine.companions
    everyone.each { |x| cs.companions_of(x).each { |cp| YamiMUD.best_effort("test: order") { cs.attack!(x, cp, boss) } } }
    60.times do |i|
      ps.each { |x| @c.engage(x, boss) if boss.world && @c.send(:alive?, boss) && !@c.engaged?(x) && @c.send(:alive?, x) }
      if (i % 6).zero? && @c.engaged?(ps.first)
        begin
          @c.act(ps.first, "ad_riving_cut", target: boss)
        rescue YamiMUD::ValidationError
          nil
        end
      end
      if (i % 9).zero? && @c.engagement_of(boss)
        begin
          @c.act(healer, "ad_font_of_life")
        rescue YamiMUD::ValidationError
          nil
        end
      end
      ad_advance(1)
    end
    state = everyone.to_h do |x|
      [x.name, { "res" => %i[health stamina energy].to_h { |r| [r, @rpg.resource_value(x, r).to_f.round(3)] },
                 "cd" => x.combat_data["cd"], "states" => @c.states(x).keys.sort }]
    end
    out = { "log" => log, "state" => state, "boss" => boss.world ? @rpg.resource_value(boss, :health).to_f.round(3) : :gone,
            "rewards" => rewards, "companions" => everyone.flat_map { |x| @engine.companions.companions_of(x).map(&:id) } }
    heard = everyone.to_h { |x| [x.name, x.heard.dup] }
    @engine.events.unsubscribe_owner(:feed_test)
    @engine.shutdown!
    FixedIds.counter = nil
    [out, heard]
  end

  # -- the guarantee -------------------------------------------------------------------------------

  # The same seeded fight, once read by nobody in particular (every player
  # compact, every filter hiding, no summary) and once in every mode with
  # every option (cinematic, detailed, technical, condensed party lines,
  # summaries, the combat line, a screen reader, ASCII): every strike
  # (damage, chances, contact, parts, criticals, timing, costs, targets,
  # the AI's actions), every resource, cooldown and state, and every
  # reward are the same. Presentation reads outcomes; it never takes part.
  def test_presentation_never_changes_the_fight
    quiet, = ashmaw_fight(lambda do |all|
      all.each do |x|
        set(x, "combat", "compact")
        set(x, "combat_summary", "off")
        CT::FILTERS.each { |k, f| set(x, CT.filter_pref(k), f[:values].include?("hide") ? "hide" : f[:default]) }
      end
    end)
    told, heard = ashmaw_fight(lambda do |all|
      modes = %w[cinematic detailed technical standard compact cinematic standard detailed]
      spacing = %w[roomy normal tight auto auto roomy tight normal]
      all.each_with_index do |x, i|
        set(x, "combat", modes[i])
        set(x, "combat_spacing", spacing[i])
        set(x, "combat_summary", "on")
        set(x, "combat_hud", "on")
        set(x, "combat_allies", "condense")
      end
      set(all[3], "screenreader", "on")
      set(all[4], "charset", "ascii")
    end)
    refute_empty quiet["log"], "there was a fight"
    assert_operator quiet["log"].size, :>=, 100, "a minute of seven fighters, a healer and their companions"
    assert(quiet["log"].any? { |e| quiet["companions"].include?(e["combatant"]) }, "the companions fought too")
    assert_operator quiet["companions"].size, :>=, 8, "eight companions"
    assert_equal quiet["log"].size, told["log"].size, "as many strikes"
    quiet["log"].each_with_index { |e, i| assert_equal e, told["log"][i], "strike #{i}" }
    assert_equal quiet["state"], told["state"], "resources, cooldowns, states"
    assert_equal quiet["boss"], told["boss"]
    assert_equal quiet["rewards"], told["rewards"]
    assert(quiet["log"].any? { |e| e["action"] == "ad_riving_cut" }, "an ability was used")
    assert(quiet["log"].any? { |e| e["combatant"].to_s.start_with?("n-") && e["action"] != "bite" }, "the boss used its own abilities")
    # and the second fight was told in full
    all = heard.values.flatten.join("\n")
    %w[↳ ◆ ⚠ WORLD\ BOSS].each { |s| assert_includes all, s }
    assert_includes heard["Kael"].join("\n"), "TECHNIQUE — RIVING CUT"
  end

  # -- party ---------------------------------------------------------------------------------------

  # Six in a party: each sees the others' basic attacks condensed (auto: four
  # or more allies), the totals adding up to what the log says they did;
  # critical hits and abilities still told one by one; a stranger in the
  # room sees no numbers and nothing condensed.
  def test_a_party_reads_condensed_lines_that_add_up
    ad_boot
    room = ad_room
    ps = %w[Kael Vex Darius Mira Ren Oda].map { |n| prepare!(ad_char(n)) }
    ps.each { |x| @world.place_character(x, room) }
    party_of(ps)
    stranger = ad_char("Wanderer")
    @world.place_character(stranger, room)
    kael = raw(ps.first)
    seen = raw(stranger)
    log = []
    @c.log_hook = ->(e) { log << e }
    boss = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(boss)
    ps.each { |x| @c.engage(x, boss) }
    ad_advance(20)
    @c.flush_condensed(force: true)
    lines = plain(kael)
    party = lines.grep(/Party damage: /)
    refute_empty party, lines.last(20).inspect
    told = party.sum { |l| l[/Party damage: ([\d,]+)/, 1].delete(",").to_i }
    allies = ps.drop(1).map(&:id)
    crits = log.select { |e| allies.include?(e["combatant"]) && e["crit"] }
    basic = log.select { |e| allies.include?(e["combatant"]) && e["action"] == "attack" && !e["crit"] }
    assert_equal basic.sum { |e| e["final"].to_f.round }, told, "condensed lines add up to the log (rounded per blow)"
    if crits.any?
      assert_operator lines.count { |l| l.include?("[CRITICAL]") && !l.start_with?("Your") }, :>=, crits.size, "critical hits are told one by one"
    end
    others = plain(seen).select { |l| l.match?(/\A(?:Kael|Vex|Darius|Mira|Ren|Oda)\b/) }
    refute_empty others, "the stranger watched them fight"
    refute(plain(seen).any? { |l| l.include?("Party damage") }, "nothing condensed for a stranger")
    refute(others.any? { |l| l.include?("↳") }, "a stranger: no numbers for others' blows")
  end

  # -- abilities -----------------------------------------------------------------------------------

  # Riving Cut: its header, the line it is used with, its result; the
  # detailed modes add what it cost and its cooldown, as the action has
  # them. An Aether art is headed as one; a heal is told with the amount
  # the healed one's health actually rose by.
  # A party member's technique reaches the rest of the party in every
  # mode: a one-line header (the activation too in cinematic), and its
  # blow on its own, never folded into the condensed party line.
  def test_party_members_techniques_are_seen_in_every_mode
    ad_boot
    room = ad_room
    ps = %w[Kael Vex Darius Mira].map { |n| prepare!(ad_char(n)) }
    ps.each { |x| @world.place_character(x, room) }
    party_of(ps)
    modes = %w[compact standard cinematic detailed]
    outs = ps.drop(1).zip(modes).map do |x, m|
      set(x, "combat", m)
      set(x, "combat_allies", "condense")
      [m, raw(x)]
    end
    kael = ps.first
    boss = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(boss)
    ps.each { |x| @c.engage(x, boss) }
    @c.act(kael, "ad_riving_cut", target: boss)
    ad_advance(4)
    @c.flush_condensed(force: true)
    outs.each do |m, out|
      text = plain(out).join("\n")
      if m == "compact"
        assert_includes text, "◆ Kael: Riving Cut", "compact"
      else
        assert_includes text, "◆ Kael — RIVING CUT", m
      end
      if m == "cinematic"
        assert_match(/◆ Kael — RIVING CUT\n *Kael unleashes a sweeping arc against/, text) # (under its heading)
      end
      assert_match(/(?i:riving cut)[^\n]*\n(?:[^\n]*\n)? *Kael[^\n]*Ashmaw/, text, "#{m}: the technique's own result, told by itself")
    end
  end

  def test_abilities_are_headed_and_their_results_told
    ad_boot
    room = ad_room
    kael = prepare!(ad_char("Kael"))
    healer = prepare!(ad_char("Sela", civ: "veiled_covenant", profs: %w[healing biological_manipulation]))
    [kael, healer].each { |x| @world.place_character(x, room) }
    party_of([kael, healer])
    set(kael, "combat", "detailed")
    out = raw(kael)
    foe = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(foe)
    @c.engage(kael, foe)
    @c.act(kael, "ad_riving_cut", target: foe)
    ad_advance(3)
    text = plain(out).join("\n")
    assert_includes text, "◆ TECHNIQUE — RIVING CUT"
    assert_match(/You unleash a sweeping arc against/, text)
    refute_match(/devastating arc through Ashmaw/, text, "a cut that barely dents Ashmaw is not told as devastating")
    d = @c.defs.action("ad_riving_cut")
    assert_match(/4 stamina · cooldown #{d['cooldown'].to_i}s/, text, "the detailed mode: its cost and cooldown, as defined")
    assert_equal "TECHNIQUE", @c.ability_label(d)
    assert_equal "AETHER ART", @c.ability_label(@c.defs.action("ad_font_of_life")), "supernatural abilities are Aether arts"
    assert_equal "DEFENSE", @c.ability_label(@c.defs.action("ad_rampart_stance"))
    # what narration calls a ranged art: an energy one a beam, others by name
    noun = ->(id) { @c.send(:ability_noun, Struct.new(:defn, :profile, :name).new(@c.defs.action(id), {}, id)) }
    assert_equal "Drone Strike", noun.("ad_drone_strike")
    assert_equal "Kinetic Lance", noun.("ad_kinetic_lance")
    refute_equal "Aether Bolt", noun.("ad_aether_bolt"), "an energy bolt is still told as what it looses"
    # how hard a blow sounds: against at most 200 health (a boss's 56-point
    # cut is a wound, not a scratch), or a pack's own reference
    assert_equal 200.0, @c.send(:severity_health, 4000.0)
    assert_equal 90.0, @c.send(:severity_health, 90.0)
    assert_operator P::Narration.tier(100.0 * 56 / @c.send(:severity_health, 4000.0)), :>=, 3
    assert_raises(ValidationError) { CT.check_config!({ "severity_health" => 0 }) }
    assert_raises(ValidationError) { CT.check_config!({ "severity_health" => "lots" }) }
    assert_equal 500.0, CT.check_config!({ "severity_health" => 500 })["severity_health"]
    # healing: the amount told is the amount the restore gave
    @rpg.set_base(healer, :restoration, 500)
    @rpg.learn_technique(healer, "ad_font_of_life", force: true)
    @rpg.set_resource(kael, :health, 60)
    healed = raw(healer)
    gained = 0.0
    @engine.events.subscribe(:resource_changed, owner: :feed_test) do |e|
      gained += e[:value].to_f - e[:was].to_f if e[:entity].equal?(kael) && e[:resource].to_s == "health" && e[:value].to_f > e[:was].to_f
    end
    @c.act(healer, "ad_font_of_life")
    ad_advance(6)
    @engine.events.unsubscribe_owner(:feed_test)
    line = plain(healed).find { |l| l.include?("Font of Life restores") && l.include?("Kael") }
    refute_nil line, plain(healed).inspect
    n = line[/restores (\d+) health/, 1].to_i
    assert_operator n, :>, 0
    assert_in_delta gained, n, 1.0, "told what it healed"
  end

  # -- bosses --------------------------------------------------------------------------------------

  # Ashmaw: announced with its health, phase and target; its Quake
  # telegraphed as an area attack with the time its wind-up really takes;
  # its 66% phase told as Enraged; its fall as a victory. The HUD carries
  # the same, as data. A creature that is no boss never shows a number.
  def test_ashmaw_is_announced_telegraphed_and_its_phases_told
    ad_boot
    room = ad_room
    kael = prepare!(ad_char("Kael"))
    @world.place_character(kael, room)
    out = raw(kael)
    boss = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(boss)
    @c.engage(kael, boss)
    text = plain(out).join("\n")
    assert_includes text, "The dunes heave. Something vast is moving beneath the sand."
    assert_match(/━━━━ WORLD BOSS: ASHMAW ━+\nHealth +\[█+\] 100%\nPhase +I\nTarget +you/, text)
    assert_equal "world_boss", @c.combat_rank(boss)
    # its quake: an area attack, the time its preparation takes
    out.clear
    quake = @c.act(boss, "ad_quake", target: kael)
    prep = quake.data[:timing][:prep]
    text = plain(out).join("\n")
    assert_match(/⚠ ASHMAW — QUAKE\nAshmaw burrows beneath the sand.*\n  Incoming area attack! \(#{format('%g', prep.round(1))}s, can be interrupted\)/, text)
    # the 66% phase
    out.clear
    hp = @rpg.resource_max(boss, :health).to_f
    enc = @engine.loader.loaded["ashen_dominion"].singleton_class.const_get(:ADEncounters)
    @rpg.set_resource(boss, :health, hp * 0.67)
    enc.phases!(@api, boss)
    refute(plain(out).any? { |l| l.include?("PHASE") }, "not yet")
    @rpg.set_resource(boss, :health, hp * 0.6)
    enc.phases!(@api, boss) # (the pack's own threshold check, as its damage hook runs it)
    text = plain(out).join("\n")
    assert_includes text, "⚠ PHASE II — ENRAGED"
    assert_includes text, "Ashmaw dives under the sand and erupts beneath you."
    st = @c.boss_status(boss)
    assert_equal 2, st[:phase]
    assert_equal "Enraged", st[:label]
    # the HUD's data
    pay = @c.combat_payload(kael)
    assert_equal 60, pay["boss"]["health"]
    assert_equal "WORLD BOSS", pay["boss"]["label"]
    assert_equal "Enraged", pay["boss"]["phase_label"]
    assert_equal 60, pay["target"]["health"]
    # victory: told to everyone who fought it, wherever they are by then
    out.clear
    @c.engagement_of(boss).note_damage(boss, kael, 25)
    @world.place_character(kael, @world.room("ad_meridian:hab_ring"))
    refute kael.room.equal?(boss.room), "away from the fight"
    @c.defeat!(boss, by: kael)
    ad_advance(1)
    assert(plain(out).any? { |l| l.include?("★ VICTORY — Ashmaw is defeated!") }, plain(out).inspect)
    @world.place_character(kael, room)
    # not a boss: words only
    jackal = @world.spawn("ad_catalog:sand_jackal", into: room)
    @rpg.ensure_stats(jackal)
    @c.engage(kael, jackal)
    pay = @c.combat_payload(kael)
    assert_nil pay["boss"]
    assert_nil pay.dig("target", "health"), "an ordinary foe: a condition word, never a number"
    assert pay.dig("target", "condition")
  end

  # -- effects and cooldowns -----------------------------------------------------------------------

  def test_effects_cooldowns_and_what_ends_are_told
    ad_boot
    room = ad_room
    kael = prepare!(ad_char("Kael", profs: %w[shield_mastery swordsmanship]))
    @world.place_character(kael, room)
    out = raw(kael)
    foe = @world.spawn("ad_catalog:sand_jackal", into: room)
    @rpg.ensure_stats(foe)
    @c.engage(kael, foe)
    @c.act(kael, "ad_rampart_stance")
    ad_advance(2)
    list = @c.active_effects(kael)
    stance = list.find { |e| e["name"] == "Rampart Stance" }
    refute_nil stance, list.inspect
    assert_equal "buff", stance["kind"]
    assert_operator stance["left"], :>, 10
    block = ANSI.strip(@c.effects_block(kael, @engine.presentation.format_for(kael)))
    assert_match(/ACTIVE EFFECTS/, block)
    assert_match(/Rampart Stance +1\ds/, block)
    # two injuries of a kind are one line, with stacks
    cut = @c.defs.all(:injury).values.find { |i| i["bleed"] } || @c.defs.all(:injury).values.first
    2.times { @c.apply_injury(kael, cut, part: @c.parts_of(kael).keys.first) }
    assert(@c.active_effects(kael).any? { |e| e["name"] == cut.name && e["stacks"] == 2 }, @c.active_effects(kael).inspect)
    # the stance ends (one line), and its cooldown runs out (told once)
    out.clear
    ad_advance(25)
    lines = plain(out)
    assert_equal 1, lines.count { |l| l.include?("Rampart Stance fades.") }, lines.inspect
    assert_equal 1, lines.count { |l| l.include?("Rampart Stance is ready.") }, lines.inspect
    cds = ANSI.strip(@c.cooldowns_block(kael, @engine.presentation.format_for(kael)))
    assert_match(/Rampart Stance +ready/, cds)
    set(kael, "combat_cooldowns", "hide")
    out.clear
    @c.act(kael, "ad_rampart_stance")
    ad_advance(25)
    refute(plain(out).any? { |l| l.include?("is ready") }, "the cooldowns filter")
  end

  # (1.0.12) The four from the eight-player preview: an area attack's blows
  # on others are one line for an onlooker (their own hit, their own
  # companion's, and a killing blow by themselves); a verb never echoes its
  # noun; the boss's target in the HUD is a name once resolved, as a session
  # sends it; the sky at night speaks of stars, not the sun.
  def test_the_eight_player_fixes
    ad_boot
    room = ad_room
    ps = %w[Kael Vex Darius Mira].map { |n| prepare!(ad_char(n, companion: nil)) }
    ps.each { |x| @world.place_character(x, room) }
    ps.each { |x| @engine.companions.companions_of(x).each { |cp| @world.move_actor(cp, room, silent: true) } }
    party_of(ps)
    kael = ps.first
    out = raw(kael)
    boss = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(boss)
    ps.each { |x| @c.engage(x, boss) }
    out.clear
    @c.act(boss, "ad_quake", target: kael)
    ad_advance(3)
    lines = plain(out).grep(/Quake/).reject { |l| l.include?("QUAKE") || l.include?("burrows") }
    # (under the attack's heading: "Also caught: ...")
    gathered = plain(out).flat_map { |l| l.split("\n") }.grep(/\A\s*✷ (?:Ashmaw's Quake (?:catches|misses)|Also caught:|Misses)/)
    assert_equal 1, gathered.size, lines.inspect
    refute_match(/\b(Kael|you)\b/, gathered.first, "their own blow is not in it")
    mine = @engine.companions.companions_of(kael).first
    if mine
      refute_includes gathered.first, mine.pn, "their own companion's blow is told by itself"
    end
    others = lines.grep(/\A\s*Ashmaw's Quake \w+ (Vex|Darius|Mira)\b/)
    assert_empty others, "the others' blows are not told one by one: #{others.inspect}"
    # an area attack that reaches only one or two: its own lines, as they are
    out.clear
    info = { key: "solo", attacker: ps[3], name: "Nova Burst", defender: boss, hit: true, crit: false }
    @c.send(:gather_area!, kael, info, { "standard" => "Mira's Nova Burst sears Ashmaw's body.", side: :others }, nil)
    ad_advance(1)
    assert_equal ["Mira's Nova Burst sears Ashmaw's body."], plain(out).grep(/Nova Burst/)
    # a verb never echoes its noun
    narr = @engine.presentation.narration
    f = P::Narration::Facts.new(attacker: "Kael", attackers: "Kael's", defender: "Ashmaw", defenders: "Ashmaw's", part: "legs", weapon: "slash",
                                type: "slashing", tier: 3, contact: "hit", crit: false, basic: false, att_you: true, def_you: false, mode: "standard", seed: 1)
    text = narr.send(:fill, "%{attackers} %{weapon} %{verb3} %{location}.", f)
    refute_match(/slash slashes/i, text)
    assert_match(/\AYour slash rakes Ashmaw's legs\.\z/, text)
    # the HUD's boss target: resolved to a name, as a session sends it
    pay = @engine.appearance.resolve_data(@c.combat_payload(kael), kael)
    target = pay.dig("boss", "target")
    refute_nil target
    refute_match(/[\ue000\ue001]|\Ac-|\An-/, target.to_s, "a name, never an id")
    # (1.0.13: companions now fight with techniques of their own, so the boss
    # may turn on one of them; it is still told by name)
    pets = ps.flat_map { |x| @engine.companions.companions_of(x) }.map { |cp| cp.name.sub(/\A./, &:upcase) }
    assert_includes ["you", "Vex", "Darius", "Mira", *pets], target
    # the sky
    env = @engine.environment
    assert_equal "A wall of sand roars across the sky, blotting out the stars.", env.sky_text(
      { day: "A wall of sand roars across the sky, blotting out the sun.", night: "A wall of sand roars across the sky, blotting out the stars." }, "night")
    assert_equal "Plain.", env.sky_text("Plain.", "night")
    assert_equal "Day.", env.sky_text({ day: "Day." }, "dusk"), "dawn and dusk as day"
  end

  # (1.0.12) Layout: an ability is a block (its heading, then its
  # narration and results indented under it, every hit of a multi-hit
  # attack under the one heading); a blank line before a block and before
  # a major event, never between ordinary blows; tight: none; roomy: after
  # a block too; compact: no indents, no blank lines.
  def test_ability_blocks_and_spacing
    ad_boot
    room = ad_room
    kael = prepare!(ad_char("Kael"))
    vex = prepare!(ad_char("Vex", civ: "meridian_collective", profs: %w[pistol_mastery cybernetics]))
    [kael, vex].each { |x| @world.place_character(x, room) }
    party_of([kael, vex])
    @world.spawn("ad_catalog:pistol_rounds", into: vex) # (her heirloom pistol in hand)
    @g.inventory_changed(vex)
    @rpg.learn_technique(vex, "ad_double_tap", force: true)
    readers = { "standard" => raw(kael) }
    foe = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(foe)
    @c.seed_source = ->(_id) { 6 } # (one known fight: both shots connect or miss in one block)
    [kael, vex].each { |x| @c.engage(x, foe) }
    ad_advance(3)
    out = readers["standard"]
    out.clear
    @c.act(kael, "ad_riving_cut", target: foe)
    ad_advance(3)
    i = out.index { |m| m.include?("RIVING CUT") }
    refute_nil i, plain(out).inspect
    block = plain([out[i]]).first
    assert block.start_with?("\n"), "a blank line before the block: #{block.inspect}"
    hit = plain(out[(i + 1)..]).find { |m| m.include?("Riving Cut") }
    assert_match(/\A  (?:Your Riving Cut|You )/, hit, "its narration indented under it")
    assert_match(/\n    ↳ \d+ slashing damage/, hit, "its result further in") if hit.include?("↳")
    blows = plain(out).reject { |m| m.include?("Riving Cut") || m.include?("RIVING") }.grep(/\AYour slash/)
    blows.each { |m| refute m.start_with?("\n"), "no blank line before an ordinary blow" }
    # a multi-hit technique: one heading, each hit under it
    out.clear
    @c.act(vex, "ad_double_tap", target: foe)
    ad_advance(3)
    lines = plain(out).join("\n").split("\n")
    h = lines.index { |l| l.include?("DOUBLE TAP") }
    refute_nil h, lines.inspect
    assert_equal 1, lines.count { |l| l.include?("DOUBLE TAP") }, "the heading once"
    under = lines[(h + 1)..].take_while { |l| l.start_with?("  ") }
    assert_operator under.count { |l| l.match?(/\A  Vex's Double Tap/) }, :>=, 2, "both hits under it: #{lines.inspect}"
    # tight: no blank lines; compact: no indent either
    set(kael, "combat_spacing", "tight")
    out.clear
    @c.cooldowns_reset!(kael) rescue kael.combat_data["cd"]&.clear
    @c.act(kael, "ad_riving_cut", target: foe)
    ad_advance(3)
    refute(plain(out).any? { |m| m.start_with?("\n") }, "tight")
    set(kael, "combat", "compact")
    set(kael, "combat_spacing", "auto")
    out.clear
    kael.combat_data["cd"]&.clear
    @c.act(kael, "ad_riving_cut", target: foe)
    ad_advance(3)
    refute(plain(out).any? { |m| m.start_with?("\n") || m.start_with?("  ") && !m.start_with?("  ↳") }, plain(out).inspect)
    # roomy: a blank line after a block too
    set(kael, "combat", "standard")
    set(kael, "combat_spacing", "roomy")
    out.clear
    kael.combat_data["cd"]&.clear
    @c.act(kael, "ad_riving_cut", target: foe)
    ad_advance(4)
    msgs = plain(out)
    j = msgs.rindex { |m| m.start_with?("  ") } || msgs.index { |m| m.include?("RIVING") }
    after = msgs[(j + 1)..].find { |m| !m.start_with?("  ") }
    assert after.nil? || after.start_with?("\n"), "roomy: a blank line after the block: #{msgs.inspect}"
  end

  # (1.0.12) An area attack is one block: its heading once, the reader's
  # own blow and their companion's by themselves under it, the rest
  # gathered; the detailed mode shows every hit. Achievements earned during
  # the fight wait for its end, in order, after the summary.
  def test_area_blocks_and_achievements_after_the_fight
    ad_boot
    room = ad_room
    ps = %w[Kael Vex Darius Mira].map { |n| prepare!(ad_char(n)) }
    ps.each { |x| @world.place_character(x, room) }
    party_of(ps)
    kael, vex = ps
    std = raw(kael)
    det = raw(vex)
    set(vex, "combat", "detailed")
    boss = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(boss)
    ps.each { |x| @c.engage(x, boss) }
    std.clear
    det.clear
    @c.act(boss, "ad_quake", target: kael)
    ad_advance(3)
    s = plain(std).join("\n").split("\n")
    h = s.index { |l| l.include?("ASHMAW — QUAKE") && !l.include?("⚠") }
    refute_nil h, s.inspect
    under = s[(h + 1)..].take_while { |l| l.start_with?("  ") }
    assert(under.any? { |l| l.match?(/\A  ✷ (Also caught|Misses)/) }, "the others gathered under the heading: #{s.inspect}")
    d = plain(det).join("\n")
    refute_includes d, "✷", "detailed: every hit"
    assert_operator d.scan(/Ashmaw's Quake \w+ (?:Kael|Darius|Mira)/).size + d.scan(/(?:Kael|Darius|Mira) (?:dodges|twists away|dives clear)/).size, :>=, 1
    # an achievement earned in the fight waits for its end
    kael.singleton_class.send(:remove_method, :send_text) # (the real path: held texts are a character's)
    sess = kael.session
    sess.lines.clear
    @engine.achievements.record!(kael, "ad_boss_ashmaw", 1, trusted: true)
    refute(sess.lines.any? { |l| l.include?("Achievement earned") }, "not in the middle of the fight")
    refute_empty @c.held_notices(kael)
    # skill progress waits too; what a technique does is told at once
    @rpg.send(:tell, kael, "{bgreen}You have learned Unarmed Combat.{x}", progress: true)
    @rpg.send(:tell, kael, "You set your shield like a wall.")
    assert(sess.lines.any? { |l| l.include?("You set your shield like a wall.") }, "told now")
    refute(sess.lines.any? { |l| l.include?("You have learned Unarmed Combat.") }, "held")
    set(kael, "combat_summary", "on")
    @c.defeat!(boss, by: kael)
    ad_advance(3)
    text = sess.lines.join("\n")
    a = text.index("COMBAT COMPLETE")
    w = text.index("While you fought")
    e = text.index("Achievement earned: Ashmaw's Bane")
    refute_nil w, text
    refute_nil e, text
    assert_operator w, :<, e
    assert_operator a, :<, w, "after the summary" if a
    assert_operator text.index("You have learned Unarmed Combat."), :>, w, "after the fight, in order"
    assert_empty @c.held_notices(kael), "nothing left behind"
  end

  # (1.0.12) A narrow screen: an indented line wraps under itself (a result
  # under its words, not its arrow); an unindented one is the client's.
  def test_narrow_screens_keep_indents
    ad_boot
    kael = ad_char("Kael")
    set(kael, "width", "40")
    r = @c.reader_of(kael)
    long = "  {!result} 27 slashing damage [CRITICAL] (12 absorbed by the Bastion Aegis) · deep cut on the left forearm"
    out = @c.send(:wrap_feed, kael, long, r).split("\n")
    assert_operator out.size, :>, 1
    assert(out.all? { |l| l.gsub(/\{[^}]*\}/, "").length <= 40 }, out.inspect)
    assert out[0].start_with?("  {!result} ")
    assert(out.drop(1).all? { |l| l.start_with?("    ") && !l.start_with?("     ") }, "under its words: #{out.inspect}")
    flat = "Your slash rakes Ashmaw's legs and the dunes shake as the great worm recoils from the blow."
    assert_equal flat, @c.send(:wrap_feed, kael, flat, r), "the client wraps an unindented line"
    set(kael, "charset", "ascii")
    r = @c.reader_of(kael)
    refute_match(/[^\x00-\x7f]/, CT.glyphs("{!area} {!result} {!crit} {!companion}", r), "ASCII readers: ASCII marks")
  end

  # (1.0.12 review) Three things a reader's text is measured by: their own
  # allies (not the first reader's in the engagement), their window as it
  # is now, and the names as they read them.
  def test_ally_counts_windows_and_names_are_each_readers_own
    ad_boot
    kael = ad_char("Kael")
    mira = ad_char("Mira")
    foe = ad_char("Brask")
    # ally counts: one engagement, sides of different sizes
    eng = Struct.new(:members).new({ kael => 1, mira => 1, foe => 1 }.compare_by_identity)
    @c.define_singleton_method(:combatant_of) { |r| r }
    @c.define_singleton_method(:engagement_of) { |_| eng }
    @c.define_singleton_method(:alive?) { |_| true }
    @c.define_singleton_method(:ally?) { |a, b| [a, b].all? { |x| !x.equal?(foe) } }
    assert_equal 1, @c.send(:allies_fighting, kael), "Kael fights beside Mira"
    assert_equal 0, @c.send(:allies_fighting, foe), "the other side counts its own: none (not Kael's one)"
    assert_equal 1, @c.send(:allies_fighting, mira)
    # the window: resized, read at its new width at once
    win = Struct.new(:width).new(100)
    kael.session.define_singleton_method(:protocols) { win }
    set(kael, "width", "auto")
    assert_equal 100, @c.reader_of(kael).width
    win.width = 50
    assert_equal 50, @c.reader_of(kael).width, "a resized Telnet window: no stale width"
    # names: wrapped as Kael reads them, not by the length of a reference
    ap = @world.appearance
    long = "a tall, broad-shouldered woman in a long dust-grey coat"
    real = ap.method(:display_name)
    ap.define_singleton_method(:display_name) { |t, r| t.equal?(mira) ? long : real.(t, r) }
    out = raw(kael)
    @c.send(:deliver, kael, "  {!result} #{mira.pn_s} shot clips Ashmaw's shoulder for 12 piercing damage.", nil)
    lines = ANSI.strip(out.join).split("\n")
    assert_includes lines.join(" ").squeeze(" ").downcase, long
    assert(lines.all? { |l| l.length <= 50 }, "every line within the window: #{lines.inspect}")
    assert_operator lines.size, :>=, 2
    refute_match(/c-mira/, out.join, "never an internal id")
    # measured in terminal columns: a wide name takes two a character
    wide = "  {!result} #{'王' * 12}の一撃が灰喰らいの肩をかすめる for 12 piercing damage."
    cut = @c.send(:wrap_feed, kael, wide, @c.reader_of(kael)).split("\n")
    assert(cut.all? { |l| ANSI.display_width(l.gsub(/\{![a-z_]+\}/, "*").gsub(/\{[^}]*\}/, "")) <= 50 }, cut.inspect)
  end

  # Lines that once flooded a long fight: a buff given to many is one line;
  # the same refusal ("not enough stamina") is told once in ten seconds;
  # a party member's wind-up names the technique.
  def test_long_fights_stay_readable
    ad_boot
    room = ad_room
    ps = %w[Kael Vex Darius Mira Ren].map { |n| prepare!(ad_char(n)) }
    ps.each { |x| @world.place_character(x, room) }
    party_of(ps)
    kael = ps.first
    out = raw(kael)
    @c.present_effect(kael, ps[1], kind: :buff, name: "Bulwark of Kharn", duration: 20)
    ps.drop(2).each { |x| @c.present_effect(kael, x, kind: :buff, name: "Bulwark of Kharn", duration: 20) }
    @c.feed_tick
    given = plain(out).grep(/Bulwark of Kharn/)
    assert_equal ["● You give Bulwark of Kharn (20s) to Vex, Darius and 2 others."], given
    foe = @world.spawn("ad_catalog:sand_jackal", into: room)
    @rpg.ensure_stats(foe)
    @c.engage(kael, foe)
    n = 0
    4.times { |i| n += 1 unless @c.send(:repeat_note?, kael, "You do not have enough stamina (#{i % 2} of 1).") }
    assert_equal 1, n, "told once, whatever the numbers"
    ad_advance(11)
    refute @c.send(:repeat_note?, kael, "You do not have enough stamina (0 of 1)."), "and again after ten seconds"
    # a party member's technique wind-up, by its name
    mira = ps[3]
    @rpg.learn_skill(mira, "telekinesis", force: true)
    @rpg.learn_technique(mira, "ad_kinetic_lance", force: true)
    @c.engage(mira, foe)
    out.clear
    @c.act(mira, "ad_kinetic_lance", target: foe)
    ad_advance(0.5)
    assert(plain(out).any? { |l| l == "Mira readies Kinetic Lance." }, plain(out).inspect)
  end

  # -- summary -------------------------------------------------------------------------------------

  # The summary's numbers are the log's; it never changes what anyone got.
  def test_the_summary_adds_up_to_the_log
    ad_boot
    room = ad_room
    ps = %w[Kael Vex].map { |n| prepare!(ad_char(n)) }
    ps.each { |x| @world.place_character(x, room) }
    party_of(ps)
    set(ps.first, "combat_summary", "on")
    set(ps.last, "combat_summary", "off")
    log = []
    @c.log_hook = ->(e) { log << e }
    foe = @world.spawn("ad_catalog:sand_jackal", into: room)
    @rpg.ensure_stats(foe)
    ps.each { |x| @c.engage(x, foe) }
    ad_advance(60)
    ad_advance(2)
    text = ps.first.heard.join("\n")
    assert_match(/COMBAT COMPLETE/, text)
    dealt = log.select { |e| e["combatant"] == ps.first.id }.sum { |e| e["final"].to_f }
    taken = log.select { |e| e["target"] == ps.first.id }.sum { |e| e["final"].to_f }
    assert_match(/Damage dealt: +#{CT.num(dealt)}\b/, text)
    assert_match(/Damage received: +#{CT.num(taken)}\b/, text)
    # a narrow screen: short labels, nothing cut short
    set(ps.first, "width", "44")
    narrow = ANSI.strip(@c.summary_text(ps.first, @c.last_summary(ps.first)))
    assert_match(/Dealt: +#{CT.num(dealt)}\b/, narrow)
    assert_match(/Taken: +#{CT.num(taken)}\b/, narrow)
    refute_includes narrow, "…", narrow
    assert(narrow.lines.all? { |l| l.chomp.length <= 44 }, narrow)
    refute_match(/COMBAT COMPLETE/, ps.last.heard.join("\n"), "summary off")
    t = @c.last_summary(ps.last)
    refute_nil t, "kept for 'combat summary' even when not shown"
    assert_in_delta log.select { |e| e["combatant"] == ps.last.id }.sum { |e| e["final"].to_f }, t.dealt, 0.01
  end

  # -- persistence ---------------------------------------------------------------------------------

  def test_preferences_survive_a_restart_and_a_copyover
    ad_boot
    kael = prepare!(ad_char("Kael"))
    set(kael, "combat", "cinematic")
    set(kael, "combat_allies", "condense")
    set(kael, "combat_hud", "on")
    @engine.save_character(kael)
    [false, true].each do |hot|
      ad_restart(hot: hot)
      k = ad_load("Kael", "ad_wastes:old_highway")
      assert_equal "cinematic", P::Prefs.get(@engine, k, "combat")
      assert_equal "condense", P::Prefs.get(@engine, k, "combat_allies")
      assert_equal "on", P::Prefs.get(@engine, k, "combat_hud")
      assert_equal "cinematic", @c.reader_of(k).mode
      @engine.save_character(k)
    end
  end

  # -- commands ------------------------------------------------------------------------------------

  def test_commands
    ad_boot
    room = ad_room
    kael = prepare!(ad_char("Kael"))
    @world.place_character(kael, room)
    assert_match(/Combat display/, act(kael, "combat settings"))
    act(kael, "combat cinematic")
    assert_equal "cinematic", P::Prefs.get(@engine, kael, "combat")
    act(kael, "combat filter misses hide")
    assert_equal "hide", P::Prefs.get(@engine, kael, "combat_misses")
    act(kael, "combat summary off")
    assert_equal "off", P::Prefs.get(@engine, kael, "combat_summary")
    act(kael, "combat hud on")
    assert_equal "on", P::Prefs.get(@engine, kael, "combat_hud")
    assert_match(/You have no target/, act(kael, "target"))
    boss = @world.spawn("ad_catalog:ashmaw", into: room)
    @rpg.ensure_stats(boss)
    @c.engage(kael, boss)
    assert_match(/WORLD BOSS: ASHMAW/, act(kael, "target"))
    assert_match(/Cooldowns/, act(kael, "cooldowns"))
    assert_match(/ACTIVE EFFECTS/, act(kael, "affects"))
    assert_match(/ACTIVE EFFECTS/, act(kael, "effects active"))
    assert_match(/WORLD BOSS: ASHMAW/, act(kael, "combat hud"))
    sess = Struct.new(:character).new(kael)
    assert_match(/⚔ Ashmaw .*100%/, ANSI.strip(@engine.presentation.prompt(sess)), "the combat line above the prompt")
  end
end
