# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../combat_support"
require_relative "../bundled_support"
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
class TestCombatFeed < Minitest::Test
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
class TestCombatFeedVehicles < Minitest::Test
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

# The same with every bundled pack on: a party, its companions and a boss
# of the test's own (test/bundled_support.rb).
class TestCombatFeedParty < Minitest::Test
  include BundledSupport

  P = YamiMUD::Presentation
  CT = YamiMUD::Presentation::CombatText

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
    full_setup
    own_pack!
  end

  def teardown
    FixedIds.counter = nil
    super
  end

  def feed_boot = full_boot(%w[bundledtest])
  def arena_room = @world.room("arena:yard")
  def feed_advance(seconds) = (seconds * 4).to_i.times { advance(0.25) && @c.run_timeline }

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

  # Six in a party: each sees the others' basic attacks condensed (auto: four
  # or more allies), the totals adding up to what the log says they did;
  # critical hits and abilities still told one by one; a stranger in the
  # room sees no numbers and nothing condensed.
  def test_a_party_reads_condensed_lines_that_add_up
    feed_boot
    room = arena_room
    ps = %w[Kael Vex Darius Mira Ren Oda].map { |n| prepare!(full_char(n)) }
    ps.each { |x| @world.place_character(x, room) }
    party_of(ps)
    stranger = full_char("Wanderer")
    @world.place_character(stranger, room)
    kael = raw(ps.first)
    seen = raw(stranger)
    log = []
    @c.log_hook = ->(e) { log << e }
    boss = @world.spawn("bundledtest:grimjaw", into: room)
    @rpg.ensure_stats(boss)
    ps.each { |x| @c.engage(x, boss) }
    feed_advance(20)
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

  # (1.0.12) A narrow screen: an indented line wraps under itself (a result
  # under its words, not its arrow); an unindented one is the client's.
  def test_narrow_screens_keep_indents
    feed_boot
    kael = full_char("Kael")
    set(kael, "width", "40")
    r = @c.reader_of(kael)
    long = "  {!result} 27 slashing damage [CRITICAL] (12 absorbed by the Bastion Aegis) · deep cut on the left forearm"
    out = @c.send(:wrap_feed, kael, long, r).split("\n")
    assert_operator out.size, :>, 1
    assert(out.all? { |l| l.gsub(/\{[^}]*\}/, "").length <= 40 }, out.inspect)
    assert out[0].start_with?("  {!result} ")
    assert(out.drop(1).all? { |l| l.start_with?("    ") && !l.start_with?("     ") }, "under its words: #{out.inspect}")
    flat = "Your slash rakes Grimjaw's legs and the dunes shake as the great worm recoils from the blow."
    assert_equal flat, @c.send(:wrap_feed, kael, flat, r), "the client wraps an unindented line"
    set(kael, "charset", "ascii")
    r = @c.reader_of(kael)
    refute_match(/[^\x00-\x7f]/, CT.glyphs("{!area} {!result} {!crit} {!companion}", r), "ASCII readers: ASCII marks")
  end

  # (1.0.12 review) Three things a reader's text is measured by: their own
  # allies (not the first reader's in the engagement), their window as it
  # is now, and the names as they read them.
  def test_ally_counts_windows_and_names_are_each_readers_own
    feed_boot
    kael = full_char("Kael")
    mira = full_char("Mira")
    foe = full_char("Brask")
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
    @c.send(:deliver, kael, "  {!result} #{mira.pn_s} shot clips Grimjaw's shoulder for 12 piercing damage.", nil)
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
    feed_boot
    room = arena_room
    ps = %w[Kael Vex Darius Mira Ren].map { |n| prepare!(full_char(n)) }
    ps.each { |x| @world.place_character(x, room) }
    party_of(ps)
    kael = ps.first
    out = raw(kael)
    @c.present_effect(kael, ps[1], kind: :buff, name: "Bulwark of Iron", duration: 20)
    ps.drop(2).each { |x| @c.present_effect(kael, x, kind: :buff, name: "Bulwark of Iron", duration: 20) }
    @c.feed_tick
    given = plain(out).grep(/Bulwark of Iron/)
    assert_equal ["● You give Bulwark of Iron (20s) to Vex, Darius and 2 others."], given
    foe = @world.spawn("bundledtest:jackal", into: room)
    @rpg.ensure_stats(foe)
    @c.engage(kael, foe)
    n = 0
    4.times { |i| n += 1 unless @c.send(:repeat_note?, kael, "You do not have enough stamina (#{i % 2} of 1).") }
    assert_equal 1, n, "told once, whatever the numbers"
    feed_advance(11)
    refute @c.send(:repeat_note?, kael, "You do not have enough stamina (0 of 1)."), "and again after ten seconds"
  end

  # The summary's numbers are the log's; it never changes what anyone got.
  def test_the_summary_adds_up_to_the_log
    feed_boot
    room = arena_room
    ps = %w[Kael Vex].map { |n| prepare!(full_char(n)) }
    ps.each { |x| @world.place_character(x, room) }
    party_of(ps)
    set(ps.first, "combat_summary", "on")
    set(ps.last, "combat_summary", "off")
    log = []
    @c.log_hook = ->(e) { log << e }
    foe = @world.spawn("bundledtest:jackal", into: room)
    @rpg.ensure_stats(foe)
    ps.each { |x| @c.engage(x, foe) }
    feed_advance(60)
    feed_advance(2)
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

  def test_preferences_survive_a_restart_and_a_copyover
    feed_boot
    kael = prepare!(full_char("Kael"))
    set(kael, "combat", "cinematic")
    set(kael, "combat_allies", "condense")
    set(kael, "combat_hud", "on")
    @engine.save_character(kael)
    [false, true].each do |hot|
      full_restart(hot: hot)
      k = full_load("Kael", "arena:yard")
      assert_equal "cinematic", P::Prefs.get(@engine, k, "combat")
      assert_equal "condense", P::Prefs.get(@engine, k, "combat_allies")
      assert_equal "on", P::Prefs.get(@engine, k, "combat_hud")
      assert_equal "cinematic", @c.reader_of(k).mode
      @engine.save_character(k)
    end
  end

  def test_commands
    feed_boot
    room = arena_room
    kael = prepare!(full_char("Kael"))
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
    boss = @world.spawn("bundledtest:grimjaw", into: room)
    @rpg.ensure_stats(boss)
    @c.engage(kael, boss)
    assert_match(/WORLD BOSS: GRIMJAW/, act(kael, "target"))
    assert_match(/Cooldowns/, act(kael, "cooldowns"))
    assert_match(/ACTIVE EFFECTS/, act(kael, "affects"))
    assert_match(/ACTIVE EFFECTS/, act(kael, "effects active"))
    assert_match(/WORLD BOSS: GRIMJAW/, act(kael, "combat hud"))
    sess = Struct.new(:character).new(kael)
    assert_match(/⚔ Grimjaw .*100%/, ANSI.strip(@engine.presentation.prompt(sess)), "the combat line above the prompt")
  end

  # -- the guarantee -------------------------------------------------------------------------------

  # A seeded fight, its strikes logged in full. `present` sets up how each
  # player reads it.
  def boss_fight(present)
    full_setup
    own_pack!
    deterministic!
    feed_boot
    env = @engine.environment
    env.instance_variable_set(:@now, -> { 1_800_000_000.0 + @t })
    env.rng = Random.new(7)
    @engine.companions.instance_variable_set(:@rng, Random.new(7))
    ps = %w[Kael Vex Darius Mira].map { |n| prepare!(full_char(n)) }
    ps.each { |x| @world.place_character(x, arena_room) }
    @rpg.learn_skill(ps.first, "swordsmanship", force: true)
    @rpg.learn_technique(ps.first, "quick_slash", force: true)
    party_of(ps)
    present.call(ps)
    log = []
    @c.log_hook = ->(e) { log << e.reject { |k, _| %w[t seed].include?(k) } }
    boss = @world.spawn("bundledtest:grimjaw", into: arena_room)
    @rpg.ensure_stats(boss)
    ps.each { |x| @c.engage(x, boss) }
    40.times do |i|
      begin
        @c.act(ps.first, "quick_slash", target: boss) if (i % 6).zero?
      rescue YamiMUD::ValidationError
        nil
      end
      feed_advance(1)
    end
    state = (ps + [boss]).to_h { |x| [x.name, %i[health stamina energy].map { |r| @rpg.resource_value(x, r).to_f.round(3) }] }
    heard = ps.flat_map(&:heard).join("\n")
    @engine.shutdown!
    FixedIds.counter = nil
    [log, state, heard]
  end

  # Read by everyone as little as possible, then in every mode with every
  # option: the same strikes, damage, targets and resources.
  def test_presentation_never_changes_the_fight
    quiet, before, = boss_fight(lambda do |all|
      all.each do |x|
        set(x, "combat", "compact")
        set(x, "combat_summary", "off")
        CT::FILTERS.each { |k, f| set(x, CT.filter_pref(k), f[:values].include?("hide") ? "hide" : f[:default]) }
      end
    end)
    told, after, heard = boss_fight(lambda do |all|
      all.zip(%w[cinematic detailed technical standard]).each do |x, m|
        set(x, "combat", m)
        set(x, "combat_summary", "on")
        set(x, "combat_hud", "on")
        set(x, "combat_allies", "condense")
      end
      set(all.last, "screenreader", "on")
    end)
    assert_operator quiet.size, :>=, 40, "there was a fight"
    assert(quiet.any? { |e| e["action"] == "quick_slash" }, "a technique was used")
    assert_equal quiet, told
    assert_equal before, after
    assert_match(/QUICK SLASH/, heard)
  end
end
