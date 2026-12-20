# frozen_string_literal: true

require "test_helper"
require_relative "../appearance_support"

# Equipment appearance effects (0.24.0, docs/EFFECTS.md): definitions,
# activation, stacking, per-instance state, who sees what, text modes,
# customization through the economy, temporary effects, unlocks, events
# after commit, and that effects stay cosmetic.
class TestEffects < Minitest::Test
  include AppearanceSupport

  FPACKS = %w[example worldkit rpg resources equipment combat appearance vehicles economy advancement effects].freeze

  def fboot(extra = [], policy: nil)
    aboot(FPACKS + extra, {}, policy: policy)
    @eco = @engine.economy
    @engine
  end

  def hero(name = "Aria") = person(name, attrs: { "presentation" => "woman" }).tap { |c| @rpg.set_base(c, :strength, 40) }
  def give(holder, proto) = @world.spawn(proto, into: holder)
  def refine(item, enh) = @g.change_item(item) { |g| g["enh"] = enh.transform_keys(&:to_s) }
  def ids(list) = list.map(&:id)
  def money(c, n) = @eco.issue(to: c, cur: "crowns", amount: n, source: "test", force: true)

  def dark(level = 0, &blk)
    @a.instance_variable_set(:@light_memo, {})
    @engine.environment.stub(:light, level, &blk)
  ensure
    @a.instance_variable_set(:@light_memo, {})
  end

  def watch(*names)
    seen = Hash.new { |h, k| h[k] = [] }
    names.each { |ev| @engine.events.subscribe(ev, owner: :test) { |e| seen[ev] << e } }
    seen
  end

  def flaming(owner)
    s = give(owner, "armory:steel_sword")
    @g.equip(owner, s, force: true)
    refine(s, refinement: 15, ascension: 1)
    s
  end

  # -- definitions ------------------------------------------------------------------------------

  def test_definitions_validate
    fboot
    assert_empty @a.defs.problems
    fx = Appearance::Effects
    defs = { effect: { "glow" => true } }
    bad = {
      { "text" => "{send:look}click" } => /send/,
      { "text" => "esc \e[31m" } => /control/,
      { "text" => "x" * 500 } => /at most/,
      { "ansi" => %w[chartreuse] } => /colour code/,
      { "when" => { "sorcery" => 1 } } => /unknown condition/,
      { "when" => { "all" => [{ "not" => { "wizardry" => 1 } }] } } => /unknown condition/,
      { "scope" => "wearer", "visibility" => "exposed" } => /needs something to cover/,
      { "visibility" => "audible" } => /sound/,
      { "visibility" => "senses" } => /senses/,
      { "customize" => { "paint" => true } } => /unknown fields/,
      { "styles" => { "cold" => { "flavor" => "x" } } } => /unknown fields/
    }
    bad.each { |d, why| assert_match why, assert_raises(ValidationError, d.inspect) { fx.check_effect!("x", d, defs) }.message, d.inspect }
    assert_match(/unknown appearance_effect/, assert_raises(ValidationError) { fx.check_score!({ "thresholds" => { "5" => %w[nope] } }, defs) }.message)
    assert_match(/unknown fields/, assert_raises(ValidationError) { fx.check_score!({ "points" => { "luck" => 1 }, "thresholds" => { "5" => %w[glow] } }, defs) }.message)
    pack("badfx", "appearance_effect :bad, text: \"{send:quit}\"\n")
    @engine.shutdown!
    err = assert_raises(StandardError) { aboot(FPACKS + %w[badfx]) }
    assert_match(/send/, err.message, "a bad pack definition is refused at boot")
  end

  # -- activation, stacking ---------------------------------------------------------------------

  def test_effects_follow_advancement_with_replacement_and_groups
    fboot
    a = hero
    s = give(a, "armory:steel_sword")
    @g.equip(a, s, force: true)
    assert_empty @a.item_effects(s)
    refine(s, refinement: 5)
    assert_equal %w[keen_gleam], ids(@a.item_effects(s))
    refine(s, refinement: 10)
    assert_equal %w[inner_glow], ids(@a.item_effects(s)), "one light per blade: the glow outranks the gleam (group)"
    refine(s, refinement: 15, ascension: 1)
    assert_equal %w[ascendant_flame old_runes], ids(@a.item_effects(s)), "flames replace the rest; the splendour score adds runes"
    3.times { assert_equal ids(@a.item_effects(s)), ids(@a.resolve_stack(@a.item_effects(s).reverse, 3)), "deterministic" }
    refine(s, refinement: 3)
    assert_empty @a.item_effects(s), "and off again when the level drops"
  end

  def test_instances_are_independent_and_prototypes_give_effects
    fboot
    a = hero
    b1 = give(a, "effects:runed_blade")
    b2 = give(a, "effects:runed_blade")
    assert_equal %w[old_runes], ids(@a.item_effects(b1)), "from the prototype"
    @a.apply_effect(b1, :starlight)
    @a.remove_effect(b1, :old_runes)
    assert_equal %w[starlight], ids(@a.item_effects(b1))
    assert_equal %w[old_runes], ids(@a.item_effects(b2)), "the other blade is untouched"
    @a.remove_effect(b1, :starlight)
    assert_empty @a.item_effects(b1)
    @a.apply_effect(b1, :old_runes)
    assert_equal %w[old_runes], ids(@a.item_effects(b1)), "a prototype effect switched back on"
  end

  def test_activation_events_once_after_commit_and_never_for_rollbacks
    fboot
    a = hero
    s = give(a, "armory:steel_sword")
    @g.equip(a, s, force: true)
    @a.fx_check(a) # (the first look publishes nothing)
    seen = watch(:equipment_effect_activated, :equipment_effect_deactivated, :equipment_effect_applied)
    @eco.atomic do
      @a.apply_effect(s, :starlight)
      assert_empty seen[:equipment_effect_activated], "not before the unit commits"
    end
    assert_equal %w[starlight], seen[:equipment_effect_activated].map { |e| e[:effect] }
    assert_equal 1, seen[:equipment_effect_applied].size
    assert_raises(RuntimeError) do
      @eco.atomic do
        @a.remove_effect(s, :starlight)
        raise "boom"
      end
    end
    assert_empty seen[:equipment_effect_deactivated], "a rolled-back removal announces nothing"
    assert_equal %w[starlight], ids(@a.item_effects(s)), "and the effect is back"
    @a.fx_check(a)
    assert_empty seen[:equipment_effect_deactivated], "nor later: nothing changed"
    assert_equal 1, seen[:equipment_effect_activated].size, "no duplicates"
  end

  # -- who sees what ------------------------------------------------------------------------------

  def test_darkness_vague_blindness_and_invisibility
    fboot
    a = hero
    b = hero("Bram")
    flaming(a)
    assert_match(/flames run along her steel sword/, see(a, b))
    dark(30) { assert_match(/Firelight dances about her/, see(a, b), "a shape in the gloom: only the vague text") }
    dark(30) { refute_match(/flames|crimson|steel sword/, see(a, b)) }
    a.room.set_flag("dark")
    assert_empty @a.visible_effects(a, b), "pitch dark: nothing"
    assert_nil @a.look_payload(b, a, "x")
    a.room.clear_flag("dark")
    b.set_flag("blind")
    assert_empty @a.visible_effects(a, b)
    b.clear_flag("blind")
    a.set_flag("invisible")
    assert_empty @a.visible_effects(a, b)
    assert_nil @a.room_line(a, b)
    a.clear_flag("invisible")
    assert_equal %w[ascendant_flame old_runes], ids(@a.visible_effects(a, a).map(&:first)), "the owner sees their own"
  end

  def test_coverage_exposed_transparent_opaque
    fboot
    a = hero
    b = hero("Bram")
    vest = give(a, "wardrobe:leather_vest")
    @g.equip(a, vest, force: true)
    refine(vest, refinement: 10)
    @a.apply_effect(vest, :old_runes)
    assert_equal({ "inner_glow" => :full, "old_runes" => :full }, @a.visible_effects(a, b).to_h { |x, h| [x.id, h] })
    coat = wear(a, "wardrobe:black_coat")
    @a.set_item_look(coat, "closed", true)
    got = @a.visible_effects(a, b).to_h { |x, h| [x.id, h] }
    assert_equal({ "inner_glow" => :covered }, got, "runes (exposed) hidden; the glow (opaque) shows through as its covered text")
    assert_match(/faint azure light shows through her clothing/, see(a, b))
    refute_match(/leather vest/, see(a, b))
    pay = @a.look_payload(b, a, "x")["effects"]
    assert_equal [{ "category" => "glow", "perceived" => "covered", "text" => "A faint azure light shows through her clothing." }], pay,
                 "GMCP: the covered text only, no name, item or colours"
    @a.set_item_look(coat, "closed", false)
  end

  def test_senses_and_sounds
    fboot
    a = hero
    b = hero("Bram")
    %w[armory:shadow_hood armory:shadow_mask].each { |pc| wear(a, pc) }
    assert_includes ids(@a.wearer_effects(a)), "shadow_veil"
    refute_includes ids(@a.visible_effects(a, b).map(&:first)), "shadow_veil", "needs a magic sense"
    b.set_flag("sense_magic")
    @a.instance_variable_get(:@cache)&.clear
    assert_includes ids(@a.visible_effects(a, b).map(&:first)), "shadow_veil"
  end

  def test_audible_effects_are_heard_in_the_dark_not_by_the_deaf
    fboot
    a = hero
    b = hero("Bram")
    s = flaming(a)
    pack_hum = @a.defs.effect("reactor_hum")
    item_fx = Appearance::Effects::Active.new(defn: pack_hum, item: s, sources: [])
    cov = @a.cached_coverage(a)
    by = cov.items.to_h { |w| [w.item, w] }
    assert_equal :sound, @a.effect_seen(item_fx, b, owner: false, level: :none, worn: by[s], cov: cov), "heard though unseen"
    b.set_flag("deaf")
    assert_nil @a.effect_seen(item_fx, b, owner: false, level: :full, worn: by[s], cov: cov)
    owner = Appearance::Effects::Active.new(defn: Gear::Def.new(:effect, "o", { "visibility" => "owner" }, "test"), item: s, sources: [])
    b.clear_flag("deaf")
    assert_nil @a.effect_seen(owner, b, owner: false, level: :full, worn: by[s], cov: cov), "owner-only effects: nobody else"
  end

  def test_hidden_effects_are_the_owners_alone
    fboot
    a = hero
    b = hero("Bram")
    s = flaming(a)
    act(a, "effects hide ascendant flame on sword")
    assert_equal %w[old_runes], ids(@a.visible_effects(a, b).map(&:first))
    assert_includes ids(@a.visible_effects(a, a).map(&:first)), "ascendant_flame"
    refute_match(/flames/, see(a, b))
    assert_equal %w[ascendant_flame old_runes], ids(@a.item_effects(s)), "still active: only not shown"
    act(a, "effects show ascendant flame on sword")
    assert_match(/flames/, see(a, b))
  end

  # -- text modes and accessibility ---------------------------------------------------------------

  def test_display_modes_and_no_colour_only_information
    fboot
    a = hero
    b = hero("Bram")
    flaming(a)
    full = @a.describe(a, b)
    assert_match(/\{red\}/, full)
    @a.set_fx_mode(b, "text")
    t = @a.describe(a, b)
    refute_match(/\{(red|byellow|bold)\}/, t, "text mode: words only")
    assert_match(/crimson flames run along/i, t, "colours still named in words")
    @a.set_fx_mode(b, "simple")
    assert_match(/Her steel sword is wreathed in crimson flame/, plain(@a.describe(a, b)))
    @a.set_fx_mode(b, "color")
    sess = Object.new
    sess.define_singleton_method(:color) { false }
    b.define_singleton_method(:session) { sess }
    assert_equal "simple", @a.fx_mode(b), "colour-only falls back to words without colour"
    @a.set_fx_mode(b, "off")
    refute_match(/flame|rune/, plain(@a.describe(a, b)))
    assert_nil @a.look_payload(b, a, "x")["effects"]
    assert_match(/flame/, plain(@a.describe(a, hero("Cy"))), "one observer's choice changes nothing for another")
  end

  def test_repetition_is_bounded
    fboot(policy: "max_effect_sentences: 1, effect_layout: 'prose'")
    a = hero
    b = hero("Bram")
    flaming(a)
    vest = give(a, "wardrobe:leather_vest")
    @g.equip(a, vest, force: true)
    refine(vest, refinement: 10)
    text = plain(@a.describe(a, b))
    assert_equal 1, text.scan(/flames|azure|runes|aura/).size, text
    assert_match(/Other effects play about her equipment/, text)
    ex = plain(@a.describe(a, b, detail: :examine))
    assert_match(/Effects:/, ex)
    assert_match(/azure/, ex, "examining lists them all")
  end

  # (1.0.12) the lines layout (the default): a line each, in its own
  # colour, under a divider; at most max_effect_lines, the rest counted
  def test_effects_each_on_a_line_of_their_own
    fboot(policy: "max_effect_lines: 1")
    a = hero
    b = hero("Bram")
    flaming(a)
    vest = give(a, "wardrobe:leather_vest")
    @g.equip(a, vest, force: true)
    refine(vest, refinement: 10)
    raw = @a.describe(a, b)
    text = plain(raw)
    body, *rest = text.split("\n").drop(1)
    refute_match(/flames|azure|runes/, body, "not in the prose")
    fx = rest.drop_while { |l| !l.match?(/\A[─-]+\z/) }
    refute_empty fx, text
    assert_equal 1, fx.drop(1).count { |l| !l.start_with?("...") }, text
    assert_match(/^\.\.\.and \d+ more \(examine to see them all\)\.$/, text)
    line = raw.split("\n").find { |l| l.include?("aura hangs about") }
    assert_match(/\A\{byellow\}/, line, "the whole line in the effect's colour")
    ex = plain(@a.describe(a, b, detail: :examine))
    assert_match(/azure/, ex, "examining lists them all")
  end

  # (1.0.12) a room: each person in the colour of their strongest effect;
  # while few people have effects, those effects on lines under them; an
  # item looked at shows its badges and its effects a line each
  def test_rooms_and_items_show_effects_in_lines
    fboot
    a = hero
    b = hero("Bram")
    s = flaming(a)
    out = plain(act(b, "look"))
    i = out.lines.index { |l| l.start_with?("Aria is here") }
    refute_nil i, out
    assert_match(/\A {4}Crimson flames run along her steel sword/, out.lines[i + 1], out)
    # more people with effects than room_effect_people: one line each, no lines under them
    %w[Cy Dee Eli].each { |n| flaming(hero(n)) }
    out = plain(act(b, "look"))
    i = out.lines.index { |l| l.start_with?("Aria is here") }
    refute_match(/\A {4}/, out.lines[i + 1].to_s, out)
    # an item: its badges, then its effects
    look = plain(act(a, "look sword"))
    assert_match(/\[Ascension I\]/, look)
    assert_match(/\[Refinement 15\]/, look)
    assert_match(/^[─-]{10,}$/, look, "a divider before its effects")
  end

  def test_the_prose_layout_is_a_policy_away
    fboot(policy: "effect_layout: 'prose'")
    a = hero
    b = hero("Bram")
    flaming(a)
    refute_match(/\A {4}/, plain(act(b, "look")).lines.drop_while { |l| !l.start_with?("Aria is here") }[1].to_s)
  end

  # -- customization, economy ---------------------------------------------------------------------

  def test_customization_is_paid_bounded_and_rolled_back
    fboot
    a = hero
    s = flaming(a)
    err = assert_raises(ValidationError) { @a.customize_effect(a, s, :ascendant_flame, colors: %w[azure]) }
    assert_match(/don't have/, err.message, "the fee needs money")
    assert_equal({}, @a.item_fx(s), "nothing changed")
    money(a, 100)
    @a.customize_effect(a, s, :ascendant_flame, colors: %w[azure gold])
    assert_equal 75, a.balance("crowns")
    assert_match(/azure flames run along/i, plain(@a.describe(a, hero("Bram"))))
    assert_raises(ValidationError) { @a.customize_effect(a, s, :ascendant_flame, colors: %w[plaid]) }
    @a.customize_effect(a, s, :ascendant_flame, text: "{send:quit}Ghost fire{x}\e[31m wraps {his} {item}\u0001 \uE000c-x\uE001")
    t = @a.item_fx(s).dig("custom", "ascendant_flame", "text")
    refute_match(/send|\e|\[31m|\{x\}|\u0001|\uE000|c-x/, t)
    assert_match(/Ghost fire.*wraps \{his\} \{item\}/, t)
    assert_raises(ValidationError) { @a.customize_effect(a, s, :ascendant_flame, text: "x" * 500) }
    @a.customize_effect(a, s, :ascendant_flame, reset: true)
    @a.customize_effect(a, s, :ascendant_flame, style: "cold", colors: %w[azure])
    assert_match(/Cold azure fire/, plain(@a.describe(a, hero("Cy"))))
    other = flaming(a)
    assert_nil @a.item_fx(other)["custom"], "per instance"
  end

  # -- temporary, unlocks ---------------------------------------------------------------------------

  def test_temporary_effects_override_and_expire
    fboot
    a = hero
    s = flaming(a)
    @a.fx_check(a)
    seen = watch(:equipment_effect_deactivated)
    @a.apply_effect(s, :oil_sheen, duration: 5)
    assert_equal %w[oil_sheen old_runes], ids(@a.item_effects(s)), "overrides its group while it lasts"
    timers = @engine.scheduler.tasks_for(:appearance_fx)
    assert_equal 1, timers.size, "a timer ends it even if nobody looks"
    @t += 6
    assert_equal %w[ascendant_flame old_runes], ids(@a.item_effects(s)), "over when its time is up, whenever anyone looks"
    timers.each { |tk| @engine.scheduler.send(:execute, tk) }
    assert_equal %w[ascendant_flame oil_sheen], seen[:equipment_effect_deactivated].map { |e| e[:effect] },
                 "the flames give way to the oil, and the oil runs out"
    assert_empty Array(@a.item_fx(s)["temp"]), "expired entries are cleaned up"
  end

  def test_unlocks_from_services_items_and_advancement
    fboot
    a = hero
    smith = @world.spawn("forgehall:master_smith", into: @world.room("wardrobe:dressing")) rescue nil
    skip "no smith" unless smith
    assert_raises(ValidationError) { @a.buy_effect(a, :starlight) }
    money(a, 60)
    @a.buy_effect(a, :starlight)
    assert @a.fx_unlocked?(a, "starlight")
    assert_equal 10, a.balance("crowns")
    scroll = give(a, "effects:starlight_scroll")
    assert_equal 1, a.items.count { |i| i.proto_id == "effects:starlight_scroll" }
    @a.learn_from_item(a, scroll)
    assert_equal 0, a.items.count { |i| i.proto_id == "effects:starlight_scroll" }, "used up"
    @a.fx_advanced(a, "ascension", 3)
    assert @a.fx_unlocked?(a, "master_mark")
    s = give(a, "armory:steel_sword")
    act(a, "effects use master mark on sword")
    assert_equal %w[master_mark], ids(@a.item_effects(s))
    bram = hero("Bram")
    give(bram, "armory:steel_sword")
    assert_match(/haven't unlocked/, act(bram, "effects use starlight on sword"))
  end

  # -- combined effects --------------------------------------------------------------------------

  def test_resonance_aura_reads_the_equipment_systems_result
    fboot
    a = hero
    b = hero("Bram")
    seen = watch(:combined_equipment_effect_changed, :equipment_effect_activated)
    @a.fx_check(a)
    s = give(a, "armory:steel_sword")
    refine(s, refinement: 15)
    m = give(a, "armory:mail_hauberk")
    refine(m, refinement: 15)
    @g.equip(a, s, force: true)
    refute_includes ids(@a.wearer_effects(a)), "resonant_aura"
    @g.equip(a, m, force: true)
    assert_includes @g.resonance(a)["attunement"]["thresholds"], "25"
    assert_includes ids(@a.wearer_effects(a)), "resonant_aura"
    assert_equal 1, seen[:equipment_effect_activated].count { |e| e[:effect] == "resonant_aura" }
    assert_equal 1, seen[:combined_equipment_effect_changed].size
    assert_match(/Aria is here, wreathed in a faint gold aura/, plain(@a.room_line(a, b)))
    @g.unequip(a, m)
    refute_includes ids(@a.wearer_effects(a)), "resonant_aura"
  end

  def test_scores_and_thresholds
    fboot
    a = hero
    s = give(a, "armory:steel_sword")
    @a.fx_check(a)
    seen = watch(:appearance_threshold_reached, :appearance_score_changed)
    refine(s, refinement: 14)
    v = @g.view(s)
    pts = @a.item_scores(s, v, a, {})["splendour"]["points"]
    assert_equal 14 + 3 * 2, pts, "14 levels, its tier (master, the third) ×2; an empty socket counts nothing"
    ruby = give(a, "armory:ruby")
    @g.attach(a, s, ruby)
    assert_equal 14 + 3 * 2 + 2 + 1, @a.item_scores(s, @g.view(s), a, {})["splendour"]["points"], "a gem: 2 a socket, 1 for its type"
    refine(s, refinement: 15, ascension: 1)
    assert_includes ids(@a.item_effects(s)), "old_runes"
    assert_equal %w[20], seen[:appearance_threshold_reached].map { |e| e[:threshold] }.uniq
    refute_empty seen[:appearance_score_changed]
  end

  # -- environment ----------------------------------------------------------------------------------

  def test_environment_conditions_recheck_on_change
    fboot
    a = hero
    ring = give(a, "armory:silver_ring")
    @g.equip(a, ring, force: true)
    @a.fx_check(a)
    refute_includes ids(@a.item_effects(ring)), "moonlit"
    seen = watch(:equipment_effect_activated)
    dark(20) do
      @a.fx_env_changed
      assert_includes ids(@a.item_effects(ring)), "moonlit"
    end
    assert_equal %w[moonlit], seen[:equipment_effect_activated].map { |e| e[:effect] }
  end

  # -- cosmetic only --------------------------------------------------------------------------------

  def test_effects_never_change_mechanics
    fboot
    a = hero
    s = flaming(a)
    before = [@rpg.value(a, :strength), @g.view(s).weapon, @engine.environment.light(a.room)]
    @a.apply_effect(s, :starlight)
    @a.apply_wearer_effect(a, :potion_glow, duration: 30)
    @a.set_fx_mode(a, "off")
    after = [@rpg.value(a, :strength), @g.view(s).weapon, @engine.environment.light(a.room)]
    assert_equal before, after
    assert_includes ids(@a.wearer_effects(a)), "potion_glow", "turning display off keeps them in force"
  end

  # -- persistence ----------------------------------------------------------------------------------

  def test_instance_and_character_state_persist
    fboot
    a = hero
    s = flaming(a)
    money(a, 100)
    @a.customize_effect(a, s, :ascendant_flame, colors: %w[violet])
    @a.unlock_effect(a, :starlight)
    @a.set_fx_mode(a, "simple")
    item2 = Item.from_h(JSON.parse(JSON.generate(s.to_h)))
    assert_equal %w[violet], item2["appearance"]["fx"]["custom"]["ascendant_flame"]["colors"]
    h = JSON.parse(JSON.generate(a.to_h))
    assert_equal %w[starlight], h["appearance"]["fx"]["unlocked"]
    assert_equal "simple", h["appearance"]["fx"]["mode"]
    refute h.to_s.include?("ascendant_flame\"=>{\"active"), "derived effects aren't saved"
  end

  # -- commands ---------------------------------------------------------------------------------------

  def test_commands
    fboot
    a = hero
    flaming(a)
    out = act(a, "effects")
    assert_match(/steel sword: Ascendant flame/, out)
    assert_match(/Splendour: \d+/, act(a, "effects inspect sword"))
    assert_match(/simple/, act(a, "effects mode simple"))
    assert_match(/wreathed in crimson flame/, act(a, "effects preview ascendant flame"))
    assert_match(/not permitted/i, act(a, "effects staff apply starlight on sword"))
    assert_match(/shows Starlight/, act(a, "effects staff apply starlight on sword 30", role: "builder"))
    assert_match(/showing/, act(a, "effects staff test starlight on sword", role: "builder"))
    assert_match(/wreathed in crimson flame/, act(a, "equipment"))
  end

  def test_combat_flourish_is_rate_limited
    fboot
    a = hero
    b = hero("Bram")
    s = flaming(a)
    # (1.0.12) others' flourishes are for the cinematic display
    YamiMUD::Presentation::Prefs.set(@engine, b, "combat", "cinematic")
    3.times { @a.combat_flourish(a, s) }
    assert_equal 1, b.heard.count { |l| l.include?("fire trails") }, b.heard.inspect
    assert_equal 1, a.heard.count { |l| l.include?("fire trails your") }
    @t += 11
    @a.combat_flourish(a, s)
    assert_equal 2, b.heard.count { |l| l.include?("fire trails Aria's") }
    # in the standard display: your own weapon's, never others'; compact: none
    YamiMUD::Presentation::Prefs.set(@engine, b, "combat", "standard")
    YamiMUD::Presentation::Prefs.set(@engine, a, "combat", "compact")
    @t += 11
    @a.combat_flourish(a, s)
    assert_equal 2, b.heard.count { |l| l.include?("fire trails Aria's") }, "standard: not another's"
    assert_equal 2, a.heard.count { |l| l.include?("fire trails your") }, "compact: not even your own"
    YamiMUD::Presentation::Prefs.set(@engine, a, "combat", "standard")
    @t += 11
    @a.combat_flourish(a, s)
    assert_equal 3, a.heard.count { |l| l.include?("fire trails your") }, "standard: your own"
  end

  def test_caches_are_per_observer
    fboot
    a = hero
    b = hero("Bram")
    c = hero("Cy")
    flaming(a)
    b.set_flag("blind")
    refute_match(/flame/, see(a, b))
    assert_match(/flame/, see(a, c))
    b.clear_flag("blind")
    assert_match(/flame/, see(a, b))
  end

  # -- vehicles, listings, GMCP ------------------------------------------------------------------

  def test_vehicle_effects_are_the_vehicles_own_and_enclosure_hides_the_pilot
    fboot
    room = @world.room("wardrobe:dressing")
    mech = @world.spawn("motorpool:war_mech", into: room)
    pilot = hero
    b = hero("Bram")
    assert_match(/fusion core glows azure through the vents/, see(mech, b))
    assert_match(/A war mech is here, its vents glowing azure/, plain(@a.room_line(mech, b)))
    hum = @a.look_payload(b, mech, "x")["effects"].find { |e| e["perceived"] == "sound" }
    assert_equal({ "category" => "hum", "perceived" => "sound", "text" => "A low hum comes from it." }, hum)
    @a.apply_wearer_effect(pilot, :potion_glow, duration: 60)
    before = see(mech, b)
    @engine.vehicles.board(pilot, mech)
    assert_equal before.sub(/ Aria is aboard\./, ""), see(mech, b).sub(/ Aria is aboard\./, ""), "the pilot's effects aren't the mech's"
    assert_includes @a.visible_effects(pilot, b).map { |x, _| x.id }, "potion_glow", "an open cockpit: the pilot is seen"
    @a.change(mech, quiet: true) { |d| d["enclosure"] = "sealed" }
    assert_empty @a.visible_effects(pilot, b), "sealed in: nothing of the pilot shows"
    assert_nil @a.look_payload(b, pilot, "x")
  end

  def test_listings_and_own_gmcp
    fboot
    a = hero
    s = flaming(a)
    floor = give(a, "armory:steel_sword")
    @a.apply_effect(floor, :starlight)
    floor.move_to(a.room)
    plainer = give(a, "armory:steel_sword")
    @g.equip(a, plainer, force: true)
    carried = give(a, "armory:steel_sword")
    @a.apply_effect(carried, :starlight)
    assert_match(/a steel sword \(shimmering with starlight\)/, act(a, "inventory"))
    assert_match(/a steel sword \(wreathed in crimson flame and\s+rune-carved\)/, act(a, "equipment"))
    eq = @g.equipment_payload(a)["slots"].flat_map { |sl| sl["items"] }.find { |x| x["id"] == s.id }
    assert_equal %w[ascendant_flame old_runes], eq["effects"]["active"].map { |x| x["id"] }
    assert eq["effects"]["scores"]["splendour"]["points"].positive?
    other = @g.equipment_payload(a)["slots"].flat_map { |sl| sl["items"] }.find { |x| x["id"] == plainer.id }
    assert_nil other&.dig("effects"), "plain items carry no effects field"
    b = hero("Bram")
    assert_match(/a steel sword \(shimmering with starlight\)/, act(b, "look"), "on the floor: a brief tag")
    @a.set_fx_mode(b, "off")
    refute_match(/starlight/, act(b, "look"))
  end

  # Random sequences of everything that changes effects: no duplicates,
  # the same answer however it is reached, and activation events that
  # always add up to what is in force (each on, each off, once).
  def test_random_sequences_stay_consistent
    fboot
    a = hero
    money(a, 1_000_000)
    rng = Random.new((ENV["FX_SEED"] || 7).to_i)
    items = %w[armory:steel_sword armory:mail_hauberk armory:silver_ring effects:runed_blade].map { |pr| give(a, pr) }
    @a.fx_check(a)
    base = @a.fx_snapshot(a)[0].to_h { |k, v| [[k.start_with?("i:") ? k.split(":")[1] : nil, v], 1] }
    on = Hash.new(0)
    @engine.events.subscribe(:equipment_effect_activated, owner: :t) do |e|
      on[[e[:item]&.id, e[:effect]]] += 1
    end
    @engine.events.subscribe(:equipment_effect_deactivated, owner: :t) { |e| on[[e[:item]&.id, e[:effect]]] -= 1 }
    effects = @a.defs.all(:effect).keys
    300.times do
      i = items.sample(random: rng)
      e = effects.sample(random: rng)
      YamiMUD.best_effort("fx random") do
        case ($fx_op = rng.rand(9))
        when 0 then @g.equip(a, i, force: true) rescue nil
        when 1 then @g.unequip(a, i) rescue nil
        when 2 then refine(i, refinement: rng.rand(16), ascension: rng.rand(4))
        when 3 then @a.apply_effect(i, e) rescue nil
        when 4 then @a.remove_effect(i, e) rescue nil
        when 5 then @a.apply_effect(i, e, duration: 1 + rng.rand(5)) rescue nil
        when 6 then @t += rng.rand(4)
                    @engine.scheduler.tasks_for(:appearance_fx).each { |tk| @engine.scheduler.send(:execute, tk) if tk.at <= @engine.scheduler.now + 10 }
        when 7 then @eco.atomic { @a.apply_effect(i, e); raise "undo" } rescue nil
        when 8 then @a.customize_effect(a, i, e, colors: %w[azure]) rescue nil
        end
      end
      @a.fx_check(a)
      if ENV["FX_DEBUG"]
        snap = @a.fx_snapshot(a)[0].to_h { |k, v| [[k.start_with?("i:") ? k.split(":")[1] : nil, v], 1] }
        netd = base.merge(on) { |_, x, y| x + y }.reject { |_, n| n.zero? }
        raise "diverged after op #{$fx_op}: #{(snap.to_a - netd.to_a).inspect} vs #{(netd.to_a - snap.to_a).inspect} pub=#{a.instance_variable_get(:@fx_pub)[0].size}" if snap != netd
      end
      items.each do |it|
        list = ids(@a.item_effects(it))
        assert_equal list.uniq, list, "no duplicates"
        it.instance_variable_set(:@fx_cache, nil)
        assert_equal list, ids(@a.item_effects(it)), "cached = rebuilt"
      end
    end
    now = @a.fx_snapshot(a)[0].to_h { |k, v| [[k.start_with?("i:") ? k.split(":")[1] : nil, v], 1] }
    net = base.merge(on) { |_, x, y| x + y }.reject { |_, n| n.zero? }
    assert_equal now, net, "activations minus deactivations = what is in force"
  end
end
