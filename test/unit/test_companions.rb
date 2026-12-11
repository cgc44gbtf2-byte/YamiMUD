# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../companion_support"

# The Universal Companion Framework (0.26.0): definitions, acquisition,
# ownership, care, bond, progression, abilities, evolution, rebirth,
# fusion, breeding (this file); behaviour, combat, summoning,
# synchronization, mounts, storage, persistence and protocol are in
# test_companions_world.rb.
class CompanionsTest < Minitest::Test
  include CompanionSupport

  # -- dormant, definitions -----------------------------------------------------------------------

  def test_dormant_without_definitions
    boot(%w[example rpg resources equipment combat])
    cs = @engine.companions
    refute cs.active?
    assert_empty @engine.scheduler.tasks_for(:companions)
    refute(@engine.combat.extensions.any? { |e| e.is_a?(Companions::CombatLink) })
    c = Character.new(id: "c-x", name: "X", account_name: "x")
    @world.place_character(c, @world.room("sanctum:hall"))
    cmd = @engine.commands.lookup("companions", "admin")
    ctx = Commands::Context.new(engine: @engine, session: nil, actor: c, command: cmd, verb: "companions", args: "")
    err = assert_raises(CommandError) { cmd.handler.call(ctx) }
    assert_match(/no companions in this world/, err.message)
  end

  def test_templates_inherit_without_being_classes
    cboot
    d = @cs.defs
    dire = d.template("dire_wolf")
    assert_equal "beast", dire["category"]                  # inherited
    assert_equal "predator", dire["growth"]
    assert_equal [16, 20], dire["stats"]["strength"]         # overridden
    assert_equal [12, 16], dire["stats"]["speed"]            # kept
    assert_equal "dire", dire["props"]["stage"]
    spirit = d.template("spirit_wolf")
    assert_equal [16, 20], spirit["stats"]["strength"]       # through two levels
    assert_equal 12, spirit["stats"]["energy_control"]
    refute(@cs.defs.all(:template).values.any? { |t| (t["stats"] || {}).key?("luck") })
  end

  def test_inheritance_loops_and_bad_references_are_reported
    pack("cbad", <<~RUBY)
      companion_template :loop_a, inherits: :loop_b, category: :beast
      companion_template :loop_b, inherits: :loop_a, category: :beast
      companion_evolution :nowhere, from: %w[wolf_pup], to: :no_such_template
    RUBY
    err = assert_raises(ContentError) { cboot(%w[cbad]) }
    assert_match(/loop/, err.message)
    assert_match(/no_such_template/, err.message)
    @engine = nil
    CombatSupport::ERRORS.clear
    # Records from the Studio are checked the same way, and only the bad ones are left out.
    cboot
    @world.geography.records["companion_template"] = { "loop_a" => { "inherits" => "loop_b", "category" => "beast" },
                                                       "loop_b" => { "inherits" => "loop_a", "category" => "beast" } }
    assert_match(/loop/, @cs.check_records(@world.geography.records).join)
    @cs.rebuild!
    assert @cs.defs.template("wolf_pup"), "valid definitions still load"
    refute @cs.defs.template("loop_a")
  end

  def test_studio_records_refine_pack_definitions
    cboot
    @world.geography.records["companion_template"] = { "wolf_pup" => { "ability_slots" => 2 } }
    @world.geography.records["companion_policy"] = { "default" => { "max_owned" => 3 } }
    @cs.rebuild!
    assert_equal 2, @cs.defs.template("wolf_pup")["ability_slots"]
    assert_equal "beast", @cs.defs.template("wolf_pup")["category"]
    assert_equal 3, @cs.policy("max_owned")
    assert_raises(ValidationError) { Companions.check_record("companion_template", { "stats" => { "strength" => [5] } }) }
  end

  # -- statistics -------------------------------------------------------------------------------------

  def test_companion_has_its_own_eight_statistics
    cboot
    o = owner
    w = pet(o)
    t = @cs.defs.template("wolf_pup")
    %w[strength speed durability reflexes perception energy_control ability_output intelligence].each do |s|
      spec = t["stats"][s]
      base = @rpg.block(w).base(s).to_f
      lo, hi = spec.is_a?(Array) ? spec : [spec, spec]
      assert_operator base, :>=, lo, s
      assert_operator base, :<=, hi, s
    end
    refute @rpg.defs.stats.key?("luck")
    before = @rpg.value(w, :strength)
    @rpg.set_base(o, :strength, 500)
    assert_equal before, @rpg.value(w, :strength), "an owner's statistics are not its companion's"
    assert_in_delta 2, @rpg.value(w, :durability) - @rpg.block(w).base("durability").floor, 1, "passive Thick fur"
  end

  # -- taming ---------------------------------------------------------------------------------------------

  def test_taming_builds_trust_over_attempts_and_takes_time
    cboot
    o = owner("Aria", "den")
    cub = den_cub
    seen = watch(:companion_tamed, :companion_acquired)
    assert_match(/need something to offer/, ccmd(o, "tame cub"))
    give(o, "companions:raw_meat", 3)
    ccmd(o, "tame cub")
    assert_match(/slowly approach/, o.heard.last)
    refute @cs.companion?(cub), "not before the attempt's time"
    advance(4.1)
    assert_equal 1.0, @cs.trust_of(cub, o)
    refute @cs.companion?(cub)
    2.times do
      ccmd(o, "tame cub")
      advance(4.1)
    end
    assert @cs.companion?(cub)
    assert_equal o.id, cd(cub)["o"]
    assert_equal 1, seen[:companion_tamed].size
    assert_equal 1, seen[:companion_acquired].size
    assert_equal 0, @cs.carried_qty(o, "companions:raw_meat"), "bait offered each time"
    assert_equal "tamed", cd(cub)["h"].last["how"]
    assert_nil cub.spawned_by, "no longer its reset's"
    assert_index_consistent
  end

  def test_taming_is_interrupted_by_moving
    cboot
    o = owner("Aria", "den")
    cub = den_cub
    give(o, "companions:raw_meat", 1)
    ccmd(o, "tame cub")
    ccmd(o, "east")
    assert(o.heard.any? { |l| l.include?("interrupted") })
    advance(5)
    assert_equal 0.0, @cs.trust_of(cub, o)
    assert_equal 1, @cs.carried_qty(o, "companions:raw_meat"), "nothing consumed"
  end

  def test_failed_taming_costs_trust
    cboot
    o = owner("Aria", "den")
    cub = den_cub
    give(o, "companions:raw_meat", 3)
    ccmd(o, "tame cub")
    advance(4.1)
    @cs.rng = Dice.new(0.99)
    ccmd(o, "tame cub")
    advance(4.1)
    assert(o.heard.any? { |l| l.include?("snaps at your hand") })
    assert_equal 0.0, @cs.trust_of(cub, o)
  end

  def test_capture_needs_a_tool_and_a_weakened_target
    cboot
    o = owner("Aria", "den")
    cub = den_cub
    assert_match(/need a snare net/, ccmd(o, "capture cub"))
    give(o, "companions:snare_net")
    assert_match(/must be weaker/, ccmd(o, "capture cub"))
    @rpg.set_resource(cub, :health, 10)
    ccmd(o, "capture cub")
    assert @cs.companion?(cub)
    assert_equal 0, @cs.carried_qty(o, "companions:snare_net"), "the net is used up"
  end

  # -- eggs ------------------------------------------------------------------------------------------------

  def test_eggs_incubate_and_hatch_exactly_once
    cboot
    o = owner
    egg = give(o, "companions:drake_egg").first
    assert_match(/begin keeping/, ccmd(o, "hatch egg"))
    assert_match(/isn't ready yet/, ccmd(o, "hatch egg"))
    advance(301)
    seen = watch(:companion_hatched)
    assert_match(/is born/, ccmd(o, "hatch egg"))
    refute egg.world, "the egg is consumed"
    assert_equal 1, @cs.companions_of(o).size
    assert_equal "drakeling", cd(@cs.companions_of(o).first)["t"]
    assert_match(/aren't carrying/, ccmd(o, "hatch egg"))
    assert_raises(ValidationError) { @cs.hatch!(o, egg) }
    assert_equal 1, seen[:companion_hatched].size
  end

  def test_a_failed_hatch_keeps_the_egg_and_makes_nothing
    cboot
    o = owner
    egg = give(o, "companions:drake_egg").first
    @cs.hatch!(o, egg)
    advance(301)
    count = @world.npcs.size
    @world.geography.records["companion_policy"] = { "default" => { "max_owned" => 0 } }
    @cs.rebuild!
    assert_raises(ValidationError) { @cs.hatch!(o, egg) }
    assert egg.world
    assert_equal o, egg.location
    assert_equal count, @world.npcs.size
  end

  # -- buying, building, hiring, rescue ---------------------------------------------------------------------

  def test_buying_is_one_transaction
    cboot
    o = owner("Aria", "stable", money: 300)
    seen = watch(:companion_acquired)
    ccmd(o, "companion buy warhorse")
    assert_equal 50.0, crowns(o)
    horse = @cs.companions_of(o).first
    assert_equal "warhorse", cd(horse)["t"]
    assert_equal 1, seen[:companion_acquired].size
    count = @world.npcs.size
    assert_match(/ERR/, ccmd(o, "companion buy warhorse"))
    assert_equal count, @world.npcs.size, "nothing spawned when payment fails"
    assert_equal 50.0, crowns(o)
    assert_equal 1, seen[:companion_acquired].size, "no event for what did not happen"
    assert_index_consistent
  end

  def test_building_a_golem_needs_the_workshop_and_materials
    cboot
    o = owner("Aria", "stable")
    give(o, "companions:clay_lump", 3)
    assert_match(/proper place/, ccmd(o, "companion buy golem"))
    ccmd(o, "east")
    assert_match(/Clay golem/, ccmd(o, "companion offers"))
    ccmd(o, "companion buy clay golem")
    assert_equal 1, @cs.companions_of(o).size
    assert_equal 0, @cs.carried_qty(o, "companions:clay_lump")
  end

  def test_hirelings_draw_wages_and_leave_unpaid
    cboot
    o = owner("Aria", "barracks", money: 65)
    ccmd(o, "companion recruit sellsword")
    sw = @cs.companions_of(o).first
    assert sw
    assert_equal 15.0, crowns(o)
    advance(3601)
    assert_equal 5.0, crowns(o)
    advance(3601)
    refute @cs.companion?(sw), "unpaid, it leaves"
    assert(o.heard.any? { |l| l.include?("leaves your service") })
    refute sw.flag?("companion")
  end

  def test_rescue_respects_its_condition
    cboot
    o = owner("Aria", "barracks")
    cap = @world.room("companions:barracks").npcs.find { |n| n.proto_id == "companions:captive" }
    cap.set_flag("chained")
    assert_match(/Not yet/, ccmd(o, "companion recruit villager"))
    cap.clear_flag("chained")
    ccmd(o, "companion recruit villager")
    assert @cs.companion?(cap)
  end

  # -- limits and ownership ---------------------------------------------------------------------------------

  def test_capacity_groups_limit_active_companions_separately
    cboot
    o = owner
    pet(o)
    pet(o)
    err = assert_raises(ValidationError) { pet(o) }
    assert_match(/as many combat companions/, err.message)
    @cs.grant!(o, "warhorse") # (another group)
    @cs.grant!(o, "clay_golem")
    assert_equal 4, @cs.companions_of(o).size
  end

  def test_transfers_with_price_and_binding
    cboot
    a = owner("Aria")
    b = owner("Bran", money: 100)
    w = pet(a)
    assert_match(/offer/, ccmd(a, "companion give #{w.name.split.last} Bran 40 crowns"))
    ccmd(b, "companion accept")
    assert_equal b.id, cd(w)["o"]
    assert_equal 60.0, crowns(b)
    assert_equal 1040.0, crowns(a)
    assert_empty @cs.companions_of(a)
    owl = @cs.grant!(a, "owl_familiar")
    assert_match(/bound to you/, ccmd(a, "companion give owl Bran"))
    assert_equal "bought", cd(w)["h"].last["how"]
    assert_equal a.id, cd(owl)["o"]
    assert_index_consistent
  end

  def test_release_needs_confirmation_and_returns_an_npc
    cboot
    o = owner
    w = pet(o)
    name = w.name.split.last
    assert_match(/confirm/, ccmd(o, "companion release #{name}"))
    assert @cs.companion?(w)
    ccmd(o, "companion release #{name} confirm")
    refute @cs.companion?(w)
    h = @cs.grant!(o, "warhorse")
    @cs.store!(o, h)
    @cs.release!(o, h)
    assert_equal o.room, h.room, "released where its owner is, not in the pens"
    refute w.flag?("companion")
    assert_nil w["owner"]
    assert_empty @cs.companions_of(o)
  end

  # -- care --------------------------------------------------------------------------------------------------

  def test_care_falls_lazily_and_feeding_restores
    cboot
    o = owner
    w = pet(o)
    tasks = @engine.scheduler.tasks_for(:companions).size
    advance(10 * 3600)
    assert_in_delta 60, @cs.need(w, "hunger"), 0.01
    assert_equal 0, tasks
    assert_equal 0, @engine.scheduler.tasks_for(:companions).size, "nothing ticks for care"
    advance(10 * 3600)
    assert_in_delta 20, @cs.need(w, "hunger"), 0.01
    full = @cs.obedience(w, o)
    assert_operator @cs.care_obey(w), :<, 0
    give(o, "companions:raw_meat")
    ccmd(o, "companion feed #{w.name.split.last} meat")
    assert_in_delta 60, @cs.need(w, "hunger"), 0.01
    assert_operator @cs.obedience(w, o), :>, full
    assert_match(/no use for/, (give(o, "companions:oats") && ccmd(o, "companion feed #{w.name.split.last} oats")))
  end

  def test_care_is_slower_while_the_owner_is_away
    cboot
    o = owner
    w = pet(o)
    @engine.events.publish(:character_leaving, character: o)
    assert_equal "stowed", @cs.status(w)
    advance(10 * 3600)
    assert_in_delta 90, @cs.need(w, "hunger"), 0.01, "a quarter of the decay"
  end

  # -- bond --------------------------------------------------------------------------------------------------

  def test_bond_milestones_unlock_once
    cboot
    o = owner
    w = pet(o)
    seen = watch(:companion_bond_threshold_reached)
    refute_includes @cs.modes_for(w), "aggressive" unless @cs.defs.template("wolf_pup")["modes"].nil?
    @cs.change_bond(w, 26, :test)
    assert_equal %w[10 25], cd(w)["bm"]
    assert_includes @cs.abilities(w).map(&:id), "flanking_strike"
    assert_includes @cs.modes_for(w), "aggressive"
    @cs.change_bond(w, -20, :test)
    @cs.change_bond(w, 20, :test)
    assert_equal 2, seen[:companion_bond_threshold_reached].size, "each milestone once"
    per = @rpg.value(w, :perception)
    @cs.change_bond(w, 30, :test)
    assert_equal per + 2, @rpg.value(w, :perception), "only declared milestone modifiers"
    @cs.change_bond(w, 1000, :test)
    assert_equal 100.0, @cs.bond(w)
  end

  def test_feeding_and_favourites_build_bond
    cboot
    o = owner
    w = pet(o)
    cd(w)["p"] = "greedy"
    give(o, "companions:raw_meat")
    give(o, "companions:honeycake")
    ccmd(o, "companion feed #{w.name.split.last} meat")
    assert_equal 1.0, @cs.bond(w)
    ccmd(o, "companion feed #{w.name.split.last} honeycake")
    assert_equal 3.0, @cs.bond(w)
  end

  # -- progression -------------------------------------------------------------------------------------------

  def test_levels_follow_the_curve_and_growth_stays_in_range
    cboot
    o = owner
    w = pet(o)
    base = @rpg.block(w).base("speed").to_f
    assert_equal 100.0, @cs.xp_needed(w, 1)
    assert_equal 125.0, @cs.xp_needed(w, 2)
    seen = watch(:companion_leveled, :companion_ability_learned)
    @cs.add_xp!(w, 100 + 125 + 1)
    assert_equal 3, @cs.level(w)
    gain = @rpg.block(w).base("speed").to_f - base
    assert_operator gain, :>=, 2 * 0.5 * 1.2 - 0.001
    assert_operator gain, :<=, 2 * 1.2 * 1.2 + 0.001
    assert_includes @cs.abilities(w).map(&:id), "rending_bite", "learned on its own at level 3"
    assert_equal 1, seen[:companion_leveled].size
    @cs.add_xp!(w, 10**9)
    assert_equal 50, @cs.level(w)
    assert_equal 0, cd(w)["xp"]
  end

  def test_training_diminishes_and_has_limits
    cboot
    o = owner
    w = pet(o)
    gains = []
    7.times do
      advance(61)
      cd(w)["cr"]["hunger"] = [100, @cs.wall_now]
      gains << @cs.train!(o, w, "strength")
    end
    assert_in_delta 0.6, gains[0], 0.001
    assert_operator gains[6], :<, gains[0]
    assert_match(/rest first/, assert_raises(ValidationError) { @cs.train!(o, w, "strength") }.message)
    assert_match(/can't be trained in/, ccmd(o, "companion train #{w.name.split.last} intelligence"))
    advance(61)
    cd(w)["tr"]["strength"] = 20
    assert_match(/all it can/, ccmd(o, "companion train #{w.name.split.last} strength"))
  end

  def test_ability_slots_and_requirements
    cboot
    o = owner
    w = pet(o)
    assert_match(/level 5/, ccmd(o, "companion learn #{w.name.split.last} keen nose"))
    cd(w)["lvl"] = 5
    ccmd(o, "companion learn #{w.name.split.last} keen nose")
    assert_includes @cs.abilities(w).map(&:id), "keen_nose"
    assert_equal 1, @cs.slots_used(w)
    @world.geography.records["companion_template"] = { "wolf_pup" => { "ability_slots" => 1 } }
    @cs.rebuild!
    cd(w)["lvl"] = 6
    assert_match(/another ability/, ccmd(o, "companion learn #{w.name.split.last} rending bite"))
    ccmd(o, "companion forget #{w.name.split.last} keen nose")
    refute_includes @cs.abilities(w).map(&:id), "keen_nose"
  end

  def test_active_abilities_become_combat_actions
    cboot
    o = owner
    w = pet(o)
    assert_nil @c.ext_value(:extra_actions, w)
    @cs.learn_quietly(w, "rending_bite")
    assert_equal %w[rending_bite], @c.ext_value(:extra_actions, w)
    @cs.learn_quietly(w, "flanking_strike")
    assert_includes @c.ext_value(:extra_actions, w), "flanking_strike", "owner beside it"
    o.move_to(croom("den"))
    refute_includes @c.ext_value(:extra_actions, w), "flanking_strike", "cooperative: not without its owner"
  end

  def test_mastery_by_use
    cboot
    o = owner
    w = pet(o)
    @cs.learn_quietly(w, "rending_bite")
    str = @rpg.value(w, :strength)
    10.times { @cs.practiced(w, "rending_bite") }
    assert_equal 10, cd(w)["mu"]["rending_bite"]
    assert_equal str + 1, @rpg.value(w, :strength)
  end

  # -- evolution ---------------------------------------------------------------------------------------------

  def test_branching_evolution
    cboot
    o = owner
    w = pet(o)
    name = w.name.split.last
    out = ccmd(o, "companion evolve #{name}")
    assert_match(/Dire wolf/, out)
    assert_match(/Shadow wolf/, out)
    assert_match(/level 10/, out)
    cd(w)["lvl"] = 10
    str = @rpg.block(w).base("strength").to_f
    seen = watch(:companion_evolved)
    ccmd(o, "companion evolve #{name} dire_growth")
    assert_equal "dire_wolf", cd(w)["t"]
    assert_equal "a dire wolf", w.name
    assert_equal "companions:dire_wolf", w.proto_id
    assert_equal "dire", w["stage"]
    assert_in_delta str + 8, @rpg.block(w).base("strength").to_f, 0.001, "the new form's statistics"
    assert_equal 1, seen[:companion_evolved].size
    assert_match(/can't be undone/, ccmd(o, "companion evolve wolf revert"))
  end

  def test_reversible_evolution_with_costs
    cboot
    o = owner
    w = pet(o)
    cd(w)["lvl"] = 10
    @cs.change_bond(w, 41, :test)
    assert_raises(ValidationError) { @cs.evolve!(o, w, "shadow_turn") }
    give(o, "companions:shadow_essence")
    @cs.evolve!(o, w, "shadow_turn")
    assert_equal "shadow_wolf", cd(w)["t"]
    assert_includes @cs.abilities(w).map(&:id), "shadow_veil"
    assert_equal 0, @cs.carried_qty(o, "companions:shadow_essence")
    @cs.devolve!(o, w)
    assert_equal "wolf_pup", cd(w)["t"]
    assert_equal "pup", w["stage"]
  end

  def test_evolution_into_another_body_takes_off_what_no_longer_fits
    pack("cbody", <<~RUBY)
      companion_template :clockwork_hound, name: "Clockwork hound", category: :construct, proto: "companions:scout_drone", layout: :machine
      companion_evolution :rebuild_hound, from: %w[wolf_pup], to: :clockwork_hound
    RUBY
    cboot(%w[cbody])
    o = owner
    w = pet(o)
    collar = @world.spawn("companions:leather_collar", into: o)
    ccmd(o, "companion equip #{w.name.split.last} collar")
    assert Gear::ItemData.worn?(collar)
    assert_equal w, collar.location
    @cs.evolve!(o, w, "rebuild_hound")
    assert_equal "machine", w["layout"]
    refute Gear::ItemData.worn?(collar), "no neck on the new body"
    assert_equal w, collar.location, "kept in its inventory"
  end

  # -- rebirth and ascension -------------------------------------------------------------------------------

  def test_rebirth_keeps_part_of_its_growth_and_needs_confirmation
    cboot
    o = owner
    w = pet(o)
    name = w.name.split.last
    assert_match(/Not yet/, ccmd(o, "companion rebirth #{name} confirm"))
    start = @rpg.block(w).base("speed").to_f
    @cs.add_xp!(w, 10**9)
    cd(w)["lvl"] = 30
    grown = @rpg.block(w).base("speed").to_f - start
    assert_match(/can't be undone/, ccmd(o, "companion rebirth #{name}"))
    assert_equal 30, @cs.level(w)
    ccmd(o, "companion rebirth #{name} confirm")
    assert_equal 1, @cs.level(w)
    assert_equal 1, cd(w)["rb"]
    assert_in_delta start + grown / 2, @rpg.block(w).base("speed").to_f, 0.01
    assert_in_delta 0.1, cd(w)["gbm"], 1e-9
    assert_equal 500.0, 1000.0 - crowns(o)
  end

  def test_ascension_tiers
    cboot
    o = owner
    w = pet(o)
    cd(w)["lvl"] = 40
    assert_raises(ValidationError) { @cs.rebirth!(o, w, :ascension) } # (needs a rebirth first)
    cd(w)["rb"] = 1
    str = @rpg.value(w, :strength)
    @cs.rebirth!(o, w, :ascension)
    assert_equal 1, cd(w)["as"]
    assert_equal str + 3, @rpg.value(w, :strength), "ascension tier 1: +3"
    cd(w)["as"] = 3
    assert_match(/as far as it can/, assert_raises(ValidationError) { @cs.rebirth!(o, w, :ascension) }.message)
  end

  # -- fusion, augmentation, breeding ------------------------------------------------------------------------

  def test_fusion_consumes_its_sources_atomically
    cboot
    o = owner("Aria", "workshop")
    g1 = @cs.grant!(o, "clay_golem")
    g2 = @cs.grant!(o, "clay_golem")
    seen = watch(:companion_fused)
    assert_match(/confirm/, ccmd(o, "companion fuse 1 2"))
    ccmd(o, "companion fuse 1 2 confirm")
    refute g1.world
    refute g2.world
    list = @cs.companions_of(o)
    assert_equal ["iron_golem"], list.map { |c| cd(c)["t"] }
    assert_equal 1, seen[:companion_fused].size
    assert_index_consistent
  end

  def test_a_failed_fusion_keeps_both
    cboot
    o = owner("Aria", "workshop")
    @cs.grant!(o, "clay_golem")
    @cs.grant!(o, "clay_golem")
    @cs.rng = Dice.new(0.95)
    assert_match(/fails/, ccmd(o, "companion fuse 1 2 confirm"))
    assert_equal %w[clay_golem clay_golem], @cs.companions_of(o).map { |c| cd(c)["t"] }
  end

  def test_augmentation_has_a_limit
    cboot
    o = owner("Aria", "workshop")
    g = @cs.grant!(o, "clay_golem")
    give(o, "companions:plating_kit", 3)
    dur = @rpg.value(g, :durability)
    2.times { ccmd(o, "companion augment golem plating") }
    assert_equal dur + 6, @rpg.value(g, :durability)
    assert_match(/no more of that/, ccmd(o, "companion augment golem plating"))
    assert_equal 1, @cs.carried_qty(o, "companions:plating_kit")
  end

  def test_breeding_cooldowns_and_generations
    cboot
    o = owner
    a = pet(o)
    b = pet(o)
    assert_match(/No room for the young/, assert_raises(ValidationError) { @cs.breed!(o, a, b) }.message)
    assert_nil cd(a)["bc"], "nothing spent on a refusal"
    @world.geography.records["companion_policy"] = { "default" => { "max_active" => { "combat" => 3 } } }
    @cs.rebuild!
    seen = watch(:companion_bred)
    young = @cs.breed!(o, a, b)
    assert_equal "wolf_pup", cd(young)["t"]
    assert_equal 1, cd(young)["gen"]
    assert_equal [a.id, b.id], cd(young)["parents"]
    assert_raises(ValidationError) { @cs.breed!(o, a, b) }
    advance(3601)
    cd(a)["gen"] = 5
    assert_match(/no further/, assert_raises(ValidationError) { @cs.breed!(o, a, b) }.message)
    assert_equal 1, seen[:companion_bred].size
  end

  def test_drakes_lay_eggs_that_carry_their_lineage
    cboot
    @world.geography.records["companion_policy"] = { "default" => { "max_active" => { "combat" => 3 } } }
    @cs.rebuild!
    o = owner
    a = @cs.grant!(o, "drakeling")
    b = @cs.grant!(o, "drakeling")
    egg = @cs.breed!(o, a, b)
    assert_kind_of Item, egg
    assert_equal "drakeling", egg["egg"]["template"]
    assert_equal 1, egg["egg"]["gen"]
    @cs.hatch!(o, egg)
    advance(601)
    _, young = @cs.hatch!(o, egg)
    assert_equal 1, cd(young)["gen"]
    assert_equal [a.id, b.id], cd(young)["parents"]
  end

  def test_a_fusion_that_fails_half_way_changes_nothing
    pack("cfuse", <<~RUBY)
      companion_template :formless, name: "Formless", category: :construct
      companion_fusion :bad_fusion, kind: :fusion, sources: %w[scout_drone], result: :formless
    RUBY
    cboot(%w[cfuse])
    o = owner("Aria", "workshop")
    d1 = @cs.grant!(o, "scout_drone")
    d2 = @cs.grant!(o, "scout_drone")
    seen = watch(:companion_fused, :companion_acquired)
    count = @world.npcs.size
    assert_match(/No prototype/, assert_raises(ValidationError) { @cs.fuse!(o, [d1, d2]) }.message)
    assert d1.world
    assert d2.world
    assert_equal [o.id, o.id], [cd(d1)["o"], cd(d2)["o"]]
    assert_equal count, @world.npcs.size
    assert_empty seen[:companion_fused]
    assert_empty seen[:companion_acquired], "no event for what was undone"
    assert_index_consistent
  end
end
