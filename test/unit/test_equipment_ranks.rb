# frozen_string_literal: true

require "test_helper"
require_relative "../advancement_support"
require_relative "../effects_support"
require "json"

# Equipment ranks (1.0.0): an armor score added up from worn gear that is
# not a weapon (slot weights), each weapon scored and ranked on its own,
# configurable factors and thresholds, recalculation on every change, no
# bonuses unless the game asks, displays, GMCP, leaderboards and the
# appearance effects a rank brings. docs/ADVANCEMENT.md#equipment-ranks
class TestEquipmentRanks < Minitest::Test
  include AdvancementSupport

  # Small numbers that are easy to follow: a piece of armor is 10 (+2 a
  # refinement level), twice that on the chest; a weapon 5 (+3 a level).
  RK = <<~RUBY
    equipment_rank :plate, name: "Plate rank", measures: :armor, leaderboard: true, order: 1 do
      factor :base, 10
      factor :tracks, { refinement: 2 }
      factor :condition, true
      slot_weights chest: 2
      rank :low, min: 10, name: "Low", color: "{yellow}"
      rank :high, min: 30, name: "High", color: "{bgreen}", look: "{His} armor gleams.",
                  mods: [{ stat: :strength, op: :add, value: 5 }]
    end
    equipment_rank :blade, name: "Blade rank", measures: :weapon, order: 2 do
      factor :base, 5
      factor :tracks, { refinement: 3 }
      rank :keen, min: 5, name: "Keen"
      rank :deadly, min: 20, name: "Deadly"
    end
  RUBY

  def rboot(policy: nil)
    pack("rk", RK + (policy ? "gear_policy #{policy}\n" : ""))
    adv_boot(%w[rk])
  end

  def wearer(name = "Ana") = hero(name, stats: { strength: 40 })
  def rank(a, t = "plate") = @g.ranks(a)[t]&.values_at("score", "rank")
  def refine(i, n) = @g.change_item(i) { |g| g["enh"] = { "refinement" => n } }

  def test_validation_names_what_is_wrong
    rboot
    assert_empty @g.defs.to_h["problems"]
    ok = { "measures" => "armor", "ranks" => [{ "id" => "a", "min" => 1 }] }
    bad = {
      { "ranks" => [{ "id" => "a", "min" => 5 }, { "id" => "b", "min" => 5 }] } => /above the rank before/,
      { "ranks" => [{ "id" => "a", "min" => 1 }, { "id" => "a", "min" => 2 }] } => /twice|duplicate|unique/,
      { "ranks" => [] } => /1 to 32|at least one|ranks/,
      { "ranks" => [{ "id" => "a", "min" => 1, "look" => "{send:quit}" }] } => /send/,
      { "ranks" => [{ "id" => "a", "min" => 1, "color" => "red" }] } => /colou?r/,
      { "ranks" => [{ "id" => "a", "min" => 1, "effects" => ["Not an id!"] }] } => /effects/,
      { "factors" => { "luck" => 3 } } => /luck/,
      { "factors" => { "tracks" => { "nope" => 1 } } } => /nope/,
      { "factors" => { "attributes" => { "luck.x" => 1 } } } => /start with/,
      { "factors" => { "quality" => { "fine" => "lots" } } } => /quality/,
      { "slot_weights" => { "chest" => -1 } } => /negative/,
      { "holders" => %w[dragon] } => /dragon/
    }
    defs = @g.defs.instance_variable_get(:@defs)
    Gear::Ranks.check!(ok, defs)
    bad.each do |change, msg|
      e = assert_raises(ValidationError, change.inspect) { Gear::Ranks.check!(ok.merge(change), defs) }
      assert_match msg, e.message, change.inspect
    end
  end

  def test_armor_adds_up_with_slot_weights_and_recalculates
    rboot
    a = wearer
    @g.refresh(a)
    assert_equal [0.0, nil], rank(a), "nothing worn: unranked"
    mail = give(a, "armory:mail_hauberk")
    @g.equip(a, mail)
    assert_equal [20.0, "low"], rank(a), "10, twice on the chest"
    refine(mail, 5)
    assert_equal [40.0, "high"], rank(a), "enhancing recalculates: (10 + 2×5) × 2"
    @g.degrade(mail, @g.view(mail).max_durability.to_f / 2)
    assert_in_delta 20.0, rank(a)[0], 0.5, "half its durability: half its worth"
    assert_equal "low", rank(a)[1]
    @g.change_item(mail) { |g| g.delete("dur") }
    assert_equal [40.0, "high"], rank(a), "repaired"
    @g.degrade(mail, 1_000_000)
    assert_equal [0.0, nil], rank(a), "a broken piece counts for nothing"
    @g.change_item(mail) { |g| g.delete("dur") }
    @g.unequip(a, mail)
    assert_equal [0.0, nil], rank(a), "removing it"
  end

  def test_weapons_are_ranked_on_their_own
    rboot
    a = wearer
    sword = give(a, "armory:steel_sword")
    dagger = give(a, "armory:iron_dagger")
    refine(dagger, 5)
    [sword, dagger].each { |i| @g.equip(a, i) }
    info = @g.ranks(a)["blade"]
    assert_equal [20.0, "deadly"], [info["score"], info["rank"]], "the best weapon's own score, never a sum"
    assert_equal({ dagger.id => "deadly", sword.id => "keen" }, info["weapons"].to_h { |w| [w["item"], w["rank"]] })
    assert_equal [0.0, nil], rank(a), "weapons are not armor"
    mail = give(a, "armory:mail_hauberk")
    @g.equip(a, mail)
    assert_equal 20.0, @g.ranks(a)["blade"]["score"], "armor is not a weapon"
    assert_equal({ "blade" => "deadly" }, @g.item_ranks(dagger).transform_values { |x| x["rank"] })
  end

  def test_ranks_grant_nothing_unless_the_game_says_so
    rboot
    a = wearer
    mail = give(a, "armory:mail_hauberk")
    @g.equip(a, mail)
    base = stat(a, :strength)
    refine(mail, 5)
    assert_equal "high", rank(a)[1]
    other = (@rpg.block(a)&.modifiers || []).map(&:source)
    assert_empty other.grep(/\Arank:/), "no modifiers by default"
    assert_equal base, stat(a, :strength), "unchanged by the rank"

    @engine.shutdown!
    rboot(policy: "rank_bonuses: true")
    b = wearer("Bea")
    mail = give(b, "armory:mail_hauberk")
    @g.equip(b, mail)
    before = stat(b, :strength)
    refine(mail, 5)
    assert_equal before + 5, stat(b, :strength), "the game asked for them"
    refine(mail, 0)
    assert_equal before, stat(b, :strength), "and they go with the rank"
  end

  def test_other_bonuses_are_untouched
    rboot
    a = wearer
    mail = give(a, "armory:mail_hauberk")
    sword = give(a, "armory:steel_sword")
    [mail, sword].each { |i| @g.equip(a, i) }
    refine(mail, 3)
    mods = ->(x) { (@rpg.block(x)&.modifiers || []).map { |m| [m.source.sub(/\Aitem:.*/) { @world.find(m.source[5..])&.proto_id }, m.stat, m.value] }.sort_by(&:to_s) }
    with = mods.call(a)
    pack("rk", "")
    @engine.shutdown!
    adv_boot(%w[rk])
    b = wearer("Ana")
    mail = give(b, "armory:mail_hauberk")
    sword = give(b, "armory:steel_sword")
    [mail, sword].each { |i| @g.equip(b, i) }
    refine(mail, 3)
    assert_empty @g.ranks(b)
    assert_equal mods.call(b), with, "sets, resonance and items' own modifiers are the same with or without ranks"
  end

  def test_events_and_messages_only_for_changes
    rboot
    a = wearer
    seen = watch(:equipment_rank_changed)
    @g.refresh(a)
    mail = give(a, "armory:mail_hauberk")
    @g.equip(a, mail)
    refine(mail, 5)
    3.times { @g.refresh(a) }
    ev = seen[:equipment_rank_changed].select { |e| e[:track] == "plate" }
    assert_equal [[nil, "low"], %w[low high]], ev.map { |e| [e[:was], e[:rank]] }
    assert(a.heard.any? { |l| l =~ /plate rank rises to High/i }, a.heard.inspect)
    @g.unequip(a, mail)
    assert(a.heard.any? { |l| l =~ /plate rank falls/i }, a.heard.inspect)
  end

  def test_displays_and_gmcp
    rboot
    a = wearer
    mail = give(a, "armory:mail_hauberk")
    dagger = give(a, "armory:iron_dagger")
    refine(mail, 5)
    [mail, dagger].each { |i| @g.equip(a, i) }
    assert_match(/Plate rank: High.*score 40/, act(a, "equipment"))
    assert_match(/Blade rank: Keen \(an iron dagger\)/, act(a, "equipment"))
    assert_match(/Plate rank: High/, act(a, "stats"))
    assert_match(/blade rank: Keen \(score 5\)/i, act(a, "inspect dagger"))
    assert_match(/plate rank: scores 20 \(x2 where it is worn: adds 40\)/i, act(a, "inspect hauberk"))
    out = act(a, "ranks")
    assert_match(/Plate rank: High/, out)
    assert_match(/mail hauberk\s+20\s+x2/, out)
    assert_match(/Blade rank: Keen/, out)
    assert_match(/to Deadly/, out)
    pl = @g.equipment_payload(a)["ranks"]
    assert_equal({ "name" => "Plate rank", "measures" => "armor", "score" => 40.0, "rank" => "high", "rank_name" => "High" },
                 pl["plate"].slice("name", "measures", "score", "rank", "rank_name"))
    assert_equal [5.0, "keen", "deadly", 20], pl["blade"].values_at("score", "rank", "next", "next_at")
    assert_equal "Keen", pl["blade"]["weapons"].first["rank_name"]
  end

  def test_leaderboard_keeps_the_best_and_persists
    rboot
    a = wearer
    b = wearer("Bram")
    [[a, 5], [b, 1]].each do |who, n|
      m = give(who, "armory:mail_hauberk")
      @g.equip(who, m)
      refine(m, n)
    end
    m = a.items.find { |i| i.proto_id == "armory:mail_hauberk" }
    @g.unequip(a, m)
    board = @g.rank_leaderboard("plate")
    assert_equal [["Ana", 40.0, "high"], ["Bram", 24.0, "low"]], board.map { |x| x.values_at("name", "score", "rank") }, "her best, not her now"
    assert_empty @g.rank_leaderboard("blade"), "a track without a leaderboard keeps none"
    top = act(b, "ranks top")
    assert_match(/1\.\s+Ana\s+High\s+40/, top)
    assert_match(/2\.\s+Bram/, top)
    assert_match(/no leaderboard/, act(a, "ranks top blade"))
    @engine.events.publish(:saving_all)
    @engine.shutdown!
    rboot
    assert_equal %w[Ana Bram], @g.rank_leaderboard("plate").map { |x| x["name"] }, "kept across restarts"
  end

  # (1.0.0 review) One rounding rule: an item's score to rank_precision,
  # what it adds (score × weight) rounded, the total the rounded sum; the
  # rank is decided on the number shown. Every display agrees.
  FINE = <<~RUBY
    equipment_rank :fine, name: "Fine rank", measures: :armor, leaderboard: true do
      factor :base, 1.234
      factor :tracks, { refinement: 0.333 }
      slot_weights chest: 1.55
      rank :a, min: 2.05, name: "Alpha"
      rank :b, min: 2.45, name: "Beta"
      rank :c, min: 9.875, name: "Gamma"
    end
  RUBY

  def test_one_rounding_rule_everywhere
    pack("fine", FINE)
    adv_boot(%w[fine])
    a = wearer
    mail = give(a, "armory:mail_hauberk")
    @g.equip(a, mail)
    refine(mail, 1) # 1.567 → 1.6; × 1.55 = 2.48 → 2.5 (raw: 2.43)
    i = @g.ranks(a)["fine"]
    assert_equal [2.5, "b"], i.values_at("score", "rank"), "decided on the score shown, not 2.43"
    assert_equal [1.6, 1.55, 2.5], i["items"][0].values_at("score", "weight", "adds")
    assert_equal({ "fine" => { "score" => 1.6, "rank" => nil } }, @g.item_ranks(mail))
    assert_match(/Fine rank: Beta  score 2\.5, Gamma at 9\.875/, act(a, "equipment"), "a threshold as written")
    assert_match(/fine rank: scores 1\.6 \(x1\.55 where it is worn: adds 2\.5\)/i, act(a, "inspect hauberk"))
    assert_match(/mail hauberk\s+1\.6\s+x1\.55\s+2\.5/, act(a, "ranks"))
    assert_equal 2.5, @g.equipment_payload(a)["ranks"]["fine"]["score"]
    assert_equal 2.5, @g.rank_leaderboard("fine")[0]["score"]
    assert_match(/Ana\s+Beta\s+2\.5/, act(a, "ranks top"))

    # sums of rounded parts, no float noise: 3 × 0.1-ish parts
    t = @g.defs.rank("fine")
    fake = Struct.new(:id, :name)
    parts = Array.new(3) { |n| [fake.new("i#{n}", "x"), 0.1, 1.0] }
    assert_equal 0.3, @g.rank_summary(t, parts)["score"]
    assert_equal "0.3", @g.fmt_score(0.1 + 0.2)
    assert_equal "0", @g.fmt_score(-0.01), "no -0"
    assert_equal "0.0", @g.rank_round(-0.01).to_s, "(not -0.0, in GMCP either)"

    # a leaderboard kept by an older rule reads by today's
    @g.rank_board["fine"]["c-old"] = { "name" => "Old", "score" => 2.04999, "rank" => "a" }
    assert_equal 2.0, @g.rank_leaderboard("fine").find { |x| x["name"] == "Old" }["score"]

    # the precision is the game's: two decimals
    @engine.shutdown!
    pack("fine", FINE + "gear_policy rank_precision: 2\n")
    adv_boot(%w[fine])
    a = wearer
    mail = give(a, "armory:mail_hauberk")
    @g.equip(a, mail)
    refine(mail, 1)
    i = @g.ranks(a)["fine"]
    assert_equal [1.57, 2.43, 2.43, "a"], [i["items"][0]["score"], i["items"][0]["adds"], i["score"], i["rank"]]
    assert_match(/score 2\.43/, act(a, "equipment"))
  end

  def test_turned_off_by_policy
    rboot(policy: "ranks: false")
    a = wearer
    @g.equip(a, give(a, "armory:mail_hauberk"))
    assert_empty @g.ranks(a)
    assert_match(/no equipment ranks/, act(a, "ranks"))
    refute_match(/rank/i, act(a, "equipment"))
  end
end

# The ranks pack with appearance: rank effects and looks, the
# equipment_rank condition, what observers can see, companions and mounts.
class TestEquipmentRanksPack < Minitest::Test
  include EffectsSupport

  def plain(s) = ANSI.strip(s.to_s)
  def wear(e, proto, at: nil) = spawn(proto, e).tap { |i| @g.equip(e, i, at: at, force: true) }
  def refine(i, enh) = @g.change_item(i) { |g| g["enh"] = enh }
  def own(e) = @a.wearer_effects(e).reject(&:item).map(&:id)

  def mythic(e)
    plate = wear(e, "wardrobe:plate_armor")
    sword = wear(e, "armory:steel_sword")
    refine(plate, { "refinement" => 15, "ascension" => 2 })
    refine(sword, { "refinement" => 15, "ascension" => 3 })
    [plate, sword]
  end

  def test_rank_effects_looks_and_what_observers_see
    fxboot(%w[ranks])
    a = hero
    b = hero("Bram", "man")
    seen = watch(:equipment_effect_activated)
    plate, = mythic(a)
    assert_equal %w[mythic gold], %w[armor weapon].map { |t| @g.ranks(a)[t]["rank"] }
    assert_includes own(a), "mythic_presence"
    assert_includes own(a), "honed_menace"
    refute_includes own(a), "gilded_bearing", "one look per group: the highest"
    assert_equal({ "mythic_presence" => "armor", "honed_menace" => "weapon" }, @g.rank_effects(a))
    assert(seen[:equipment_effect_activated].any? { |e| e[:effect] == "mythic_presence" })
    text = plain(@a.describe(a, b))
    assert_match(/Her armor is the stuff of legend/, text)
    assert_match(/no ordinary one/, text)
    refine(plate, {})
    refute_includes own(a), "mythic_presence", "it goes with the rank"
    refute_match(/stuff of legend/, plain(@a.describe(a, b)))
  end

  def test_the_equipment_rank_condition
    pack("rkfx", <<~RUBY)
      configure_equipment_rank :weapon, ranks: [{ id: "keen", min: 1, effects: %w[no_such_effect] }]
      appearance_effect :rank_glow, name: "Rank glow", category: :aura, scope: :wearer, auto: true,
                                    text: "A glow hangs about {him}.", short: "glowing",
                                    when: { equipment_rank: { track: :armor, min: :gold } }
    RUBY
    fxboot(%w[ranks rkfx])
    assert_empty @a.defs.problems
    a = hero
    plate = wear(a, "wardrobe:plate_armor")
    refute_includes @a.wearer_effects(a).map(&:id), "rank_glow"
    refine(plate, { "refinement" => 15, "ascension" => 2 })
    assert_includes @a.wearer_effects(a).map(&:id), "rank_glow"
    refine(plate, { "refinement" => 2 })
    refute_includes @a.wearer_effects(a).map(&:id), "rank_glow"
    wear(a, "armory:steel_sword")
    assert_equal "keen", @g.ranks(a)["weapon"]["rank"]
    refute_includes @a.wearer_effects(a).map(&:id), "no_such_effect", "a rank naming an effect the game lacks shows nothing"
    assert_match(/Aria/, plain(@a.describe(a, hero("Bram", "man"))))
  end

  def test_companions_and_mounts_have_their_own
    fxboot(%w[companions ranks])
    a = hero
    mythic(a)
    pup = @engine.companions.grant!(a, "wolf_pup", source: "test")
    collar = wear(pup, "companions:leather_collar")
    refine(collar, { "refinement" => 15 })
    h = spawn("motorpool:horse")
    @vs.prepare(h)
    @vs.set_owner(h, a)
    helm = wear(h, "wardrobe:great_helm", at: "head")
    refine(helm, { "refinement" => 10 })
    assert_equal %w[companion], @g.holder_kinds(pup)
    assert_includes @g.holder_kinds(h), "mount"
    ranks = [a, pup, h].map { |e| @g.ranks(e).transform_values { |i| i["score"] } }
    assert_equal 3, ranks.uniq.size, "each its own: #{ranks.inspect}"
    assert_equal %w[armor], @g.ranks(h).keys, "the pack's weapon rank is not for mounts"
    assert_operator @g.ranks(pup)["armor"]["score"], :>, 0
    sword_score = @g.ranks(a)["weapon"]["score"]
    @vs.board(a, h)
    assert_equal sword_score, @g.ranks(a)["weapon"]["score"], "riding changes neither"
    assert_match(/Armor rank/, plain(@engine.vehicles.status_text(h, a)))
    assert_match(/Armor rank/, plain(act(a, "ranks #{pup.name.split.last}")))
    status = plain(act(a, "companion status"))
    assert_match(/Armor rank: \w+/, status)
    refute_match(/Weapon rank/, status, "no weapon, no weapon rank on a companion")
    assert_match(/Weapon rank: Unranked/, plain(act(hero("Cid", "man"), "equipment")), "a player sees theirs even so")
  end

  # -- (1.0.0 review) turning ranks off; concealment ---------------------------------------------

  RKFX = <<~RUBY
    appearance_effect :rank_glow, name: "Rank glow", category: :aura, scope: :wearer, auto: true,
                                  text: "A glow hangs about {him}.", short: "glowing",
                                  when: { equipment_rank: { track: :armor, min: :iron } }
  RUBY

  def policy!(h)
    @world.geography.records["gear_policy"] = { "default" => h }
    @g.rebuild!
  end

  def test_turning_ranks_off_removes_them_everywhere
    pack("rkfx", RKFX)
    fxboot(%w[companions ranks rkfx])
    a = hero
    heard = []
    a.define_singleton_method(:send_text) { |t| heard << ANSI.strip(t.to_s) }
    b = hero("Bram", "man")
    _, sword = mythic(a)
    pup = @engine.companions.grant!(a, "wolf_pup", source: "test")
    refine(wear(pup, "companions:leather_collar"), { "refinement" => 15 })
    h = spawn("motorpool:horse")
    @vs.prepare(h)
    @vs.set_owner(h, a)
    refine(wear(h, "wardrobe:great_helm", at: "head"), { "refinement" => 10 })
    checks = lambda do
      { "equipment" => act(a, "equipment"), "stats" => act(a, "stats"), "inspect" => act(a, "inspect sword"),
        "companion" => act(a, "companion status"), "mount" => plain(@vs.status_text(h, a)),
        "look" => plain(@a.describe(a, b)) }
    end
    on = checks.call
    on.each { |k, v| assert_match(/rank|legend|ordinary one/i, v, "#{k} shows ranks while on") }
    assert_includes @a.wearer_effects(h).map(&:id), "rank_glow", "the mount's own"
    h.gear_state.fresh = true # (a holder no rebuild refreshes, as one offline)
    assert_includes own(a), "mythic_presence"
    assert_includes @a.wearer_effects(a).map(&:id), "rank_glow"
    refute_empty @g.rank_leaderboard("armor")
    seen = watch(:equipment_rank_changed)
    heard.clear

    policy!("ranks" => false)
    refute @g.ranks_on?
    checks.call.each do |k, v|
      # (stats has a Rank column of its own: statistic ranks, not equipment ranks)
      pattern = k == "stats" ? /armor rank|weapon rank|plate rank|blade rank|Equipment|stuff of legend|ordinary one/i : /\brank\b|Ranks|stuff of legend|ordinary one/i
      refute_match(pattern, v, "#{k}: #{v}")
    end
    assert_empty @g.ranks(a)
    assert_empty @g.item_ranks(sword)
    assert_empty @g.rank_effects(a)
    assert_empty @g.ranks(h), "even where nothing was recomputed"
    refute_includes @a.wearer_effects(h).map(&:id), "rank_glow"
    refute_includes own(a), "mythic_presence"
    refute_includes own(a), "honed_menace"
    refute_includes @a.wearer_effects(a).map(&:id), "rank_glow", "the equipment_rank condition fails"
    refute @g.equipment_payload(a).key?("ranks"), "GMCP"
    assert_match(/no equipment ranks/, act(a, "ranks"))
    assert_match(/no equipment ranks/, act(a, "ranks top"))
    assert_empty heard.grep(/rank/i), "no 'falls to Unranked' for everyone online"
    refute_empty @g.rank_board["armor"], "the leaderboard keeps what it had"

    policy!("ranks" => true)
    assert_equal "mythic", @g.ranks(a)["armor"]["rank"]
    assert_includes own(a), "mythic_presence"
    assert_empty heard.grep(/rank/i), "nor 'rises to Mythic' when they come back"
    assert_operator seen[:equipment_rank_changed].size, :>=, 2, "packs still hear of both"
  end

  BLADES = {
    "format" => 1, "key" => "rkblades", "name" => "Blades", "builders" => [], "reset_interval" => 600, "flags" => [], "props" => {},
    "rooms" => [], "resets" => [],
    "prototypes" => [{ "id" => "rkblades:belt_knife", "kind" => "item", "data" => {
      "name" => "a belt knife", "keywords" => %w[knife belt], "description" => "A knife in a belt sheath.",
      "appearance" => { "covers" => ["waist"], "visibility" => "concealable", "worn" => "a knife sheathed at the hip" },
      "gear" => { "category" => "weapon", "subcategory" => "dagger", "material" => "steel", "weight" => 0.5, "slots" => [["waist"]], "layer" => 1,
                  "weapon" => { "class" => "dagger" } }
    } }]
  }.freeze

  def test_rank_marks_follow_the_equipment_auras_project
    pack("rkblades", "")
    FileUtils.mkdir_p(File.join(@root, "content", "rkblades", "world"))
    File.write(File.join(@root, "content", "rkblades", "world", "rkblades.json"), JSON.generate(BLADES))
    fxboot(%w[ranks rkblades])
    a = hero
    b = hero("Bram", "man")
    steel = wear(a, "wardrobe:leather_vest")
    refine(steel, { "refinement" => 15, "ascension" => 1 })
    assert_includes %w[steel gold], @g.ranks(a)["armor"]["rank"]
    mark = @g.rank_effects(a).keys.find { |k| k.end_with?("bearing") }
    assert_equal "equipment", @a.effect_visibility(@a.defs.effect(mark))
    assert_includes seen_ids(a, b), mark, "a mark on armor in plain sight"
    coat = wear(a, "wardrobe:black_coat")
    @a.set_item_look(coat, "closed", true, by: a)
    refute_includes seen_ids(a, b), mark, "the closed coat hides the armor and its mark"
    refute_match(/Ranks|armor is good work|marks her as/i, plain(@a.describe(a, b)))
    assert_includes @a.visible_effects(a, a).map { |x, _| x.id }, mark, "she knows her own"

    # a mythic aura projects past the coat; its look (words about the armor) doesn't
    refine(steel, { "refinement" => 15, "ascension" => 9 })
    assert_equal "mythic", @g.ranks(a)["armor"]["rank"]
    assert_equal "projected", @a.effect_visibility(@a.defs.effect("mythic_presence"))
    assert_includes seen_ids(a, b), "mythic_presence", "a projected aura shows through"
    refute_match(/stuff of legend/, plain(@a.describe(a, b)), "but what the armor looks like doesn't")
    @a.set_item_look(coat, "closed", false, by: a)
    assert_match(/stuff of legend/, plain(@a.describe(a, b)), "open: the armor itself")

    # judged by what shows: gold in all (vest, helm, coat), but under the
    # closed coat the helm alone says steel: no gold mark, steel's words
    refine(steel, { "refinement" => 15, "ascension" => 1 })
    helm = wear(a, "wardrobe:great_helm")
    refine(helm, { "refinement" => 15, "ascension" => 1 })
    assert_equal "gold", @g.ranks(a)["armor"]["rank"]
    assert_includes seen_ids(a, b), "gilded_bearing"
    @a.set_item_look(coat, "closed", true, by: a)
    seen = @a.seen_ranks(a, @a.send(:cached_coverage, a)).to_h { |t, x| [t.id, x] }["armor"]
    assert_equal ["steel", false], seen.values_at("rank", "full"), "the vest's share is hidden"
    assert_match(/armor is good work/, plain(@a.describe(a, b)), "the look of the rank she seems to have")
    refute_includes seen_ids(a, b), "gilded_bearing", "the gold mark needs gold in sight"
    refute_includes seen_ids(a, b), "steel_bearing", "a mark is only the rank's own"
    @g.unequip(a, helm)
    @a.set_item_look(coat, "closed", false, by: a)

    # a concealed blade: no weapon rank to tell, no mark; drawn into the open, both
    knife = wear(a, "rkblades:belt_knife")
    refine(knife, { "refinement" => 15, "ascension" => 1 })
    @a.set_item_look(coat, "closed", true, by: a)
    w = @g.ranks(a)["weapon"]
    assert_equal knife.id, w["weapons"][0]["item"]
    refute_nil w["rank"]
    cov = @a.send(:cached_coverage, a)
    refute cov.items.find { |x| x.item.equal?(knife) }.visible, "concealed under the coat"
    refute_includes seen_ids(a, b), "honed_menace"
    refute_match(/weapon is plainly no ordinary one/, plain(@a.describe(a, b)))
    @a.set_item_look(coat, "closed", false, by: a)
    @g.unequip(a, coat)
    assert_equal "gold", w["rank"]
    assert_includes seen_ids(a, b), "honed_menace", "in the open"
    assert_match(/weapon is plainly no ordinary one/, plain(@a.describe(a, b)))
  end

  # -- (1.0.0 review, edge cases) poor light; averaged tracks -------------------------------------

  def dark(level = 30, &blk)
    @a.instance_variable_set(:@light_memo, {})
    @engine.environment.stub(:light, level, &blk)
  ensure
    @a.instance_variable_set(:@light_memo, {})
  end

  EDGE = <<~RUBY
    appearance_effect :faint_sheen, name: "Faint sheen", category: :aura, scope: :item, visibility: :transparent,
                                    text: "A sheen runs over {his} {item}.", short: "sheened", vague: "A sheen moves in the dark."
    equipment_rank :poise, name: "Poise", measures: :armor, aggregate: :average, order: 9 do
      factor :base, 10
      factor :tracks, { refinement: 5 }
      rank :low, min: 5, name: "Low"
      rank :mid, min: 30, name: "Mid", look: "{His} bearing is steady."
      rank :top, min: 45, name: "Top", look: "{His} poise is complete."
    end
  RUBY

  def coat_on(a)
    wear(a, "wardrobe:black_coat").tap { |c| @a.set_item_look(c, "closed", true, by: a) }
  end

  def test_poor_light_never_shows_what_full_light_would_hide
    pack("rkedge", EDGE)
    fxboot(%w[ranks rkedge])
    a = hero
    b = hero("Bram", "man")
    vest = wear(a, "wardrobe:leather_vest")
    refine(vest, { "refinement" => 15, "ascension" => 1 })
    refine(wear(a, "wardrobe:great_helm"), { "refinement" => 15, "ascension" => 1 })
    @a.apply_effect(vest, "faint_sheen")
    assert_equal "gold", @g.ranks(a)["armor"]["rank"]
    assert_equal "equipment", @a.effect_visibility(@a.defs.effect("gilded_bearing"))
    dark do
      text = plain(@a.describe(a, b))
      assert_match(/warm glint of gold moves in the dark/i, text, "in the open: the mark's vague text")
      assert_equal :vague, @a.visible_effects(a, b).to_h { |x, how| [x.id, how] }["faint_sheen"], "and the vest's"
    end
    coat = coat_on(a)
    refute_includes seen_ids(a, b), "gilded_bearing"
    dark do
      assert_equal :vague, @a.perception(b, a)
      text = plain(@a.describe(a, b))
      refute_match(/glint of gold/i, text, "the gear behind the mark is out of sight: no glimpse of it either")
      refute_match(/sheen/i, text, "an effect on a covered item: none in the dark")
      refute_includes seen_ids(a, b), "gilded_bearing"
      refute_includes seen_ids(a, b), "faint_sheen"
      assert_includes @a.visible_effects(a, a).map { |x, _| x.id }, "faint_sheen", "she knows her own"
    end
    @a.set_item_look(coat, "closed", false, by: a)
    @g.unequip(a, coat)
    # a projected aura still glimmers through, vague or not
    refine(vest, { "refinement" => 15, "ascension" => 9 })
    coat_on(a)
    assert_equal "mythic", @g.ranks(a)["armor"]["rank"]
    dark { assert_match(/feels heavier/, plain(@a.describe(a, b)), "an aura projects") }
  end

  def test_hiding_weak_pieces_cannot_raise_an_averaged_rank
    pack("rkedge", EDGE)
    fxboot(%w[ranks rkedge])
    a = hero
    b = hero("Bram", "man")
    refine(wear(a, "wardrobe:great_helm"), { "refinement" => 15 }) # 85
    wear(a, "wardrobe:leather_vest")                                 # 10, under the coat
    coat = coat_on(a)                                                # 10, in sight
    own = @g.ranks(a)["poise"]
    assert_equal [35.0, "mid"], own.values_at("score", "rank"), "(85 + 10 + 10) / 3"
    seen = @a.seen_ranks(a, @a.send(:cached_coverage, a)).to_h { |t, x| [t.id, x] }["poise"]
    assert_operator seen["score"], :<=, own["score"], "never more than her own"
    assert_equal ["mid", 31.7, true], seen.values_at("rank", "score", "full"), "the vest counts as nothing, not as absent: (85 + 0 + 10) / 3"
    text = plain(@a.describe(a, b))
    assert_match(/bearing is steady/, text)
    refute_match(/poise is complete/, text, "not (85 + 10) / 2 = 47.5")
    @a.set_item_look(coat, "closed", false, by: a)
    assert_equal 35.0, @a.seen_ranks(a, @a.send(:cached_coverage, a)).to_h { |t, x| [t.id, x] }["poise"]["score"], "all in sight: her own"
  end

  def act(actor, line)
    out = []
    sess = Struct.new(:lines, :character) do
      def send_line(l) = lines << YamiMUD::ANSI.strip(l.to_s)
      def account = nil
      def gmcp(*) = nil
    end.new(out, actor)
    verb, args = line.split(" ", 2)
    command = @engine.commands.lookup(verb, "player") or return "Huh?"
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: command, verb: verb, args: args.to_s)
    @engine.instance_variable_get(:@dispatcher).execute(ctx)
    out.join("\n")
  end
end
