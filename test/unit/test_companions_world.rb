# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../companion_support"

# Companions in the world (0.26.0): following, modes and commands,
# combat (sides, player-versus-player rules, rewards, defeat and recovery),
# summoning, synchronization, mounts, storage, owners leaving and
# returning, persistence across restarts, the protocol and staff commands.
class CompanionsWorldTest < Minitest::Test
  include CompanionSupport

  def wolf(o) = pet(o).tap { |w| cd(w)["p"] = "loyal" }
  def nm(c) = c.name.split.last

  # -- following and modes ----------------------------------------------------------------------------

  def test_followers_take_the_same_exit_and_stayers_stay
    cboot
    o = owner
    w = wolf(o)
    g = @cs.grant!(o, "clay_golem")
    ccmd(o, "companion stay golem")
    ccmd(o, "west")
    assert_equal croom("den"), w.room
    assert_equal croom("stable"), g.room
  end

  def test_no_following_through_a_closed_door
    cboot
    o = owner
    w = wolf(o)
    ex = croom("stable").get_exit("west")
    ex.set_flag("door")
    o.move_to(croom("den"))
    @engine.events.publish(:after_move, actor: o, from: croom("stable"), to: croom("den"), exit: ex.tap { |x| x.set_flag("closed") })
    assert_equal croom("stable"), w.room, "it can't pass a closed door"
    assert(o.heard.any? { |l| l.include?("can't follow") })
    assert_match(/must be here/, ccmd(o, "companion store #{nm(w)}"), "nor be stabled from afar")
  end

  def test_modes_obedience_and_refusals
    cboot
    o = owner
    w = wolf(o)
    assert_match(/Modes:/, ccmd(o, "companion behavior #{nm(w)}"))
    ccmd(o, "companion behavior #{nm(w)} protective")
    assert_equal "protective", @cs.mode(w)
    assert_equal "protective", w["combat_behavior"]
    assert_match(/Modes/, ccmd(o, "companion behavior #{nm(w)} flying"))
    @cs.rng = Dice.new(0.999)
    assert_match(/ignores you/, ccmd(o, "companion behavior #{nm(w)} passive"))
    assert_match(/still ignoring you/, ccmd(o, "companion behavior #{nm(w)} passive"))
    advance(3)
    @cs.rng = Dice.new(0.1)
    ccmd(o, "companion behavior #{nm(w)} passive")
    assert_equal "passive", @cs.mode(w)
  end

  def test_scouting_reports_and_returns
    cboot
    o = owner
    d = @cs.grant!(o, "scout_drone")
    out = ccmd(o, "companion scout drone east")
    assert_equal croom("workshop"), d.room
    assert(o.heard.any? { |l| l.include?("reaches The Workshop") && l.include?("tinker") })
    _ = out
    advance(21)
    assert_equal croom("stable"), d.room
  end

  def test_patrols_move_on_their_own_timer
    cboot
    o = owner
    d = @cs.grant!(o, "scout_drone")
    ccmd(o, "companion patrol drone")
    rooms = []
    4.times do
      advance(31)
      rooms << d.room.id
    end
    assert_operator rooms.uniq.size, :>=, 2
    assert_equal 1, @cs.timers_of(d).count(:patrol)
    ccmd(o, "companion follow drone")
    rescue_room = d.room
    advance(31)
    assert_equal rescue_room, d.room, "following again ends the patrol"
  end

  def test_rename_and_inventory_and_equipment
    cboot
    o = owner
    w = wolf(o)
    ccmd(o, "companion rename #{nm(w)} Ash")
    assert_equal "Ash", w.name
    assert_match(/2 to 30 letters/, ccmd(o, "companion rename ash x"))
    give(o, "companions:leather_collar")
    assert_match(/now wears/, ccmd(o, "companion equip ash collar"))
    assert_match(/collar/, ccmd(o, "companion inventory ash"))
    ccmd(o, "companion unequip ash collar")
    assert_equal 1, o.items.count { |i| i.proto_id == "companions:leather_collar" }
    assert_empty w.items
  end

  # -- combat -----------------------------------------------------------------------------------------

  def test_companions_defend_their_owner_by_mode
    cboot
    o = owner("Aria", "den")
    w = wolf(o)
    passive = @cs.grant!(o, "scout_drone")
    foe = croom("den").npcs.find { |n| n.proto_id == "companions:wolf_cub" && !@cs.companion?(n) }
    @c.engage(foe, o)
    assert @c.engaged?(w), "a defensive companion defends"
    assert_equal foe, @c.fighter(w).target
    refute @c.engaged?(passive), "a passive one does not"
  end

  def test_aggressive_companions_join_their_owners_attacks_and_defensive_ones_do_not
    cboot
    o = owner
    w = wolf(o)
    foe = at("companions:wolf_cub") # (alone: no kin to come to its aid and attack Aria)
    @c.engage(o, foe)
    refute @c.engaged?(w)
    @c.leave(o, reason: :left)
    @c.leave(foe, reason: :left) if @c.engaged?(foe)
    cd(w)["m"] = "aggressive"
    @cs.refresh(w)
    @c.engage(o, foe)
    assert @c.engaged?(w)
  end

  def test_player_versus_player_rules_hold_between_owners
    cboot
    a = owner("Aria")
    b = owner("Bran")
    w = wolf(a)
    err = assert_raises(ValidationError) { @cs.attack!(a, w, b) }
    assert_match(/other players here/, err.message)
    w2 = wolf(b)
    assert_match(/other players here/, assert_raises(ValidationError) { @cs.attack!(a, w, w2) }.message, "nor their companions")
    assert_match(/won't attack you/, assert_raises(ValidationError) { @cs.attack!(a, w, a) }.message)
    assert_equal "You can't attack your own companion.", @c.restriction(a, w)
  end

  def test_safe_rooms_protect_from_companions
    cboot
    o = owner
    w = wolf(o)
    foe = at("companions:wolf_cub")
    croom.set_flag(@c.policy("safe_flag"))
    assert_match(/safe place/, assert_raises(ValidationError) { @cs.attack!(o, w, foe) }.message)
  end

  def test_kills_reward_the_owner_once_and_give_the_companion_experience
    cboot
    o = owner("Aria", "den")
    w = wolf(o)
    foe = croom("den").npcs.find { |n| n.proto_id == "companions:wolf_cub" && !@cs.companion?(n) }
    @cs.attack!(o, w, foe)
    assert_equal o, @c.ext_value(:reward_to, w)
    assert_equal o, @c.reward_recipient(w)
    xp = cd(w)["xp"].to_f
    seen = watch(:combat_character_defeated)
    @c.defeat!(foe, by: w)
    assert_operator cd(w)["xp"].to_f, :>, xp
    once = cd(w)["xp"].to_f
    @engine.events.publish(:combat_character_defeated, **seen[:combat_character_defeated].first.data.slice(:entity, :by, :controller, :outcome, :defeat))
    assert_equal once, cd(w)["xp"].to_f, "a defeat counts once"
  end

  def test_defeat_follows_the_recovery_policy
    cboot
    o = owner
    w = wolf(o)
    seen = watch(:companion_defeated, :companion_recovered)
    @c.defeat!(w, by: nil)
    assert w.world, "a companion is not destroyed by defeat"
    assert_equal "recovering", @cs.status(w)
    assert_equal @world.room("companions:limbo"), w.room
    assert_equal 1, seen[:companion_defeated].size
    assert_match(/no state to fight/, @c.ext_value(:action_restriction, w, nil, nil))
    advance(121)
    assert_equal "active", @cs.status(w)
    assert_equal o.room, w.room
    assert_in_delta 50, @cs.health_pct(w), 1
    assert_equal 1, seen[:companion_recovered].size
  end

  def test_wrecked_constructs_need_rebuilding
    cboot
    o = owner("Aria", "workshop")
    g = @cs.grant!(o, "clay_golem")
    @c.defeat!(g, by: nil)
    assert_equal "recovering", @cs.status(g)
    advance(10_000)
    assert_equal "recovering", @cs.status(g), "it does not mend by itself"
    ccmd(o, "companion restore golem")
    assert_equal "active", @cs.status(g)
    assert_equal 980.0, crowns(o)
    assert_equal o.room, g.room
  end

  def test_familiars_withdraw_and_are_called_back
    cboot
    o = owner
    owl = @cs.grant!(o, "owl_familiar")
    @c.defeat!(owl, by: nil)
    assert_equal "stowed", @cs.status(owl)
    ccmd(o, "companion summon owl")
    assert_equal "active", @cs.status(owl)
    assert_equal o.room, owl.room
    ccmd(o, "companion dismiss owl")
    assert_equal "stowed", @cs.status(owl)
  end

  # -- summoning ------------------------------------------------------------------------------------------

  def test_summons_cost_last_and_end
    cboot
    o = owner
    @rpg.set_resource(o, :energy, 100)
    seen = watch(:companion_summoned, :companion_dismissed, :entity_summoned, :entity_dismissed)
    ccmd(o, "companion summon fire sprite")
    sprite = @cs.summons_of(o).first
    assert sprite
    assert sprite.flag?("ephemeral"), "never saved"
    assert_in_delta 90, @rpg.resource_value(o, :energy), 1
    assert_equal 1, seen[:companion_summoned].size
    assert_equal 1, seen[:entity_summoned].size
    advance(121)
    refute sprite.world, "gone when its time is up"
    assert_equal 1, seen[:companion_dismissed].size
    assert_equal 1, seen[:entity_dismissed].size
    assert_empty @cs.summons_of(o)
    assert_index_consistent
  end

  def test_unpaid_upkeep_ends_a_summon
    cboot
    o = owner
    @rpg.set_resource(o, :energy, 12)
    ccmd(o, "companion summon fire sprite")
    sprite = @cs.summons_of(o).first
    @rpg.set_resource(o, :energy, 0)
    @rpg.instance_variable_set(:@x, nil)
    advance(10.5)
    refute sprite.world
    assert(o.heard.any? { |l| l.include?("no longer sustain") })
  end

  def test_summons_are_limited_and_cannot_summon
    cboot
    o = owner
    @rpg.set_resource(o, :energy, 100)
    2.times { @cs.summon!(o, "fire_sprite") }
    assert_match(/already hold 2/, assert_raises(ValidationError) { @cs.summon!(o, "fire_sprite") }.message)
    sprite = @cs.summons_of(o).first
    assert_match(/can't summon/, assert_raises(ValidationError) { @cs.summon!(sprite, "fire_sprite") }.message)
  end

  # -- synchronization ------------------------------------------------------------------------------------

  def test_synchronization_needs_bond_applies_and_cleans_up
    cboot
    o = owner
    w = wolf(o)
    @rpg.set_resource(o, :energy, 100)
    assert_match(/isn't strong enough|hasn't opened/, ccmd(o, "companion synchronize #{nm(w)}"))
    @cs.change_bond(w, 55, :test)
    per = @rpg.value(o, :perception)
    str = @rpg.value(w, :strength)
    seen = watch(:companion_synchronized, :companion_synchronization_ended)
    ccmd(o, "companion synchronize #{nm(w)}")
    assert_equal per + 5, @rpg.value(o, :perception)
    assert_equal str + 3, @rpg.value(w, :strength)
    assert o.flag?("keen_scent")
    assert_match(/wait/, ccmd(o, "companion synchronize #{nm(w)}").then { |x| x =~ /already/ ? "wait" : x })
    advance(61)
    assert_equal per, @rpg.value(o, :perception)
    assert_equal str, @rpg.value(w, :strength)
    refute o.flag?("keen_scent")
    assert_equal 1, seen[:companion_synchronized].size
    assert_equal 1, seen[:companion_synchronization_ended].size
    assert_match(/wait before/, ccmd(o, "companion synchronize #{nm(w)}"))
  end

  def test_synchronized_companions_take_part_of_the_harm
    cboot
    o = owner
    w = wolf(o)
    @cs.change_bond(w, 55, :test)
    @rpg.set_resource(o, :energy, 100)
    @cs.synchronize!(o, w)
    hp = @rpg.resource_value(o, :health).to_f
    whp = @rpg.resource_value(w, :health).to_f
    foe = at("companions:wolf_cub")
    @c.engage(foe, o)
    act = Struct.new(:id, :actor, :engagement, :defn, :rng).new("t1", foe, nil, { "stagger" => 0 }, nil)
    out = Struct.new(:defender, :contact, :raw, :final, :prevented, :components, :projectile, :injury, :crit).new(o, "hit")
    def @c.wear!(*) = nil
    @c.send(:apply!, act, out, [{ "raw" => 20, "final" => 20 }], 1) # (a blow, through combat's own damage application)
    assert_in_delta hp - 15, @rpg.resource_value(o, :health).to_f, 0.01
    assert_in_delta whp - 5, @rpg.resource_value(w, :health).to_f, 0.01
  end

  def test_logging_out_ends_synchronization
    cboot
    o = owner
    w = wolf(o)
    @cs.change_bond(w, 55, :test)
    @rpg.set_resource(o, :energy, 100)
    per = @rpg.value(o, :perception)
    @cs.synchronize!(o, w)
    @engine.events.publish(:character_leaving, character: o)
    assert_equal per, @rpg.value(o, :perception)
    refute @cs.synced?(w)
    assert_empty @cs.timers_of(w)
  end

  # -- mounts -----------------------------------------------------------------------------------------------

  def test_a_bought_horse_becomes_a_mount_with_enough_bond
    cboot
    o = owner
    ccmd(o, "companion buy warhorse")
    h = @cs.companions_of(o).first
    refute @vs.owner?(o, h), "not before the bond the template asks"
    @cs.change_bond(h, 6, :test)
    @cs.refresh(h)
    assert @vs.owner?(o, h)
    @vs.prepare(h)
    @vs.board(o, h)
    assert_equal h, @vs.vehicle_of(o)
  end

  # Riding through an exit takes following companions along, as walking
  # does (a wolf no longer stays behind when its owner rides off).
  def test_followers_keep_up_with_a_riding_owner
    cboot
    o = owner
    w = wolf(o)
    g = @cs.grant!(o, "clay_golem")
    ccmd(o, "companion stay golem")
    h = @cs.grant!(o, "warhorse")
    @cs.change_bond(h, 6, :test)
    @cs.refresh(h)
    @vs.prepare(h)
    @vs.board(o, h, want: "control")
    @vs.drive(h, "west", by: o)
    20.times do
      @t += 0.5
      @engine.scheduler.run_due
    end
    assert_equal croom("den"), h.room, "the horse went west"
    assert_equal croom("den"), o.room
    assert_equal croom("den"), w.room, "the wolf followed its rider"
    assert_equal croom("stable"), g.room, "a staying companion stays"
  end

  def test_released_mounts_lose_their_rider_rights
    cboot
    o = owner
    h = @cs.grant!(o, "warhorse")
    @cs.change_bond(h, 6, :test)
    @cs.refresh(h)
    assert @vs.owner?(o, h)
    @cs.release!(o, h)
    refute @vs.owner?(o, h)
  end

  def test_tame_still_tames_mounts_the_vehicle_way
    cboot
    o = owner("Aria", "stable")
    out = ccmd(o, "tame stablemaster")
    refute_match(/no companions/, out)
  end

  # -- storage -------------------------------------------------------------------------------------------------

  def test_stables_keep_companions_for_a_fee
    cboot
    o = owner
    w = wolf(o)
    ccmd(o, "companion store #{nm(w)}")
    assert_equal "stored", @cs.status(w)
    assert_equal croom("pens"), w.room
    ccmd(o, "west")
    assert_match(/kept at the Kennels/, ccmd(o, "companion retrieve #{nm(w)}"))
    ccmd(o, "east")
    advance(86_400 * 2 + 10)
    before = crowns(o)
    ccmd(o, "companion retrieve #{nm(w)}")
    assert_equal "active", @cs.status(w)
    assert_equal o.room, w.room
    assert_equal 6.0, before - crowns(o), "three days started"
    assert_in_delta 100 - 4 * 48 * 0.5, @cs.need(w, "hunger"), 0.5, "half care while stabled"
  end

  def test_only_some_categories_go_to_a_storage
    cboot
    o = owner
    owl = @cs.grant!(o, "owl_familiar")
    assert_match(/can't be left here/, ccmd(o, "companion store owl"))
    assert_equal "active", @cs.status(owl)
  end

  # -- owners leaving and returning ---------------------------------------------------------------------------

  def test_owners_leaving_and_returning
    cboot
    o = owner
    w = wolf(o)
    @rpg.set_resource(o, :energy, 100)
    @cs.summon!(o, "fire_sprite")
    sprite = @cs.summons_of(o).first
    @engine.events.publish(:character_leaving, character: o)
    assert_equal "stowed", @cs.status(w)
    assert_equal @world.room("companions:limbo"), w.room
    refute sprite.world, "summons end with their summoner's visit"
    o.move_to(croom("den"))
    @engine.events.publish(:character_login, character: o)
    assert_equal "active", @cs.status(w)
    assert_equal croom("den"), w.room
  end

  # -- persistence ----------------------------------------------------------------------------------------------

  def test_companions_survive_a_restart_with_one_timer_each
    cboot
    o = owner
    w = wolf(o)
    g = @cs.grant!(o, "clay_golem")
    cd(w)["lvl"] = 7
    @cs.change_bond(w, 55, :test)
    @rpg.set_resource(o, :energy, 100)
    @cs.summon!(o, "fire_sprite")
    @c.defeat!(g, by: nil) # (wrecked: waits for rebuilding)
    @cs.dirty(w)
    @engine.events.publish(:character_leaving, character: o)
    ids = [w.id, g.id]
    crestart
    w2 = @world.find(ids[0])
    g2 = @world.find(ids[1])
    assert w2
    assert g2
    assert_equal 7, @cs.level(w2)
    assert_equal 55.0, @cs.bond(w2)
    assert_equal "stowed", @cs.status(w2)
    assert_equal "recovering", @cs.status(g2)
    assert_equal 2, @cs.instance_variable_get(:@by_owner)["c-aria"].size, "the summon was not saved"
    o2 = owner("Aria", "den", money: 0)
    @engine.events.publish(:character_login, character: o2)
    assert_equal "active", @cs.status(w2)
    assert_equal croom("den"), w2.room
    assert_index_consistent
    crestart
    assert_equal 1, @world.npcs.count { |n| n.id == ids[0] }, "never duplicated"
  end

  def test_restored_timers_are_not_duplicated
    cboot
    o = owner
    w = wolf(o)
    @c.defeat!(w, by: nil)
    assert_equal [:recover], @cs.timers_of(w)
    crestart
    w2 = @world.find(w.id)
    assert_equal [:recover], @cs.timers_of(w2)
    @cs.start
    assert_equal [:recover], @cs.timers_of(w2)
    assert_equal 1, @engine.scheduler.tasks_for(:companions).count { |t| t.name == "companion.recover" }
    advance(121)
    assert_equal "stowed", @cs.status(w2), "its owner is away"
  end

  # -- protocol ---------------------------------------------------------------------------------------------------

  def test_gmcp_goes_to_the_owner_only_and_coalesced
    cboot
    sent = []
    o = owner
    other = owner("Bran")
    [[o, "o"], [other, "b"]].each do |ch, tag|
      sess = Object.new
      sess.define_singleton_method(:gmcp) { |pkg, data| sent << [tag, pkg, data] }
      ch.define_singleton_method(:session) { sess }
    end
    w = wolf(o)
    @cs.change_bond(w, 3, :test)
    @cs.add_xp!(w, 5)
    advance(1.1)
    pkgs = sent.select { |t, _, _| t == "o" }.map { |_, p, _| p }
    assert_equal Companions::Protocol::PACKAGES.map { |p| "Companion.#{p}" }.sort, pkgs.sort, "each package once"
    assert(sent.none? { |t, _, _| t == "b" }, "nobody else hears about it")
    list = sent.find { |_, p, _| p == "Companion.List" }[2]
    assert_equal w.id, list["companions"].first["id"]
    sent.clear
    @cs.change_bond(w, 1, :test)
    advance(1.1)
    assert_equal ["Companion.Bond", "Companion.List"].sort, sent.map { |_, p, _| p }.uniq.sort - ["Companion.Status"] - ["Companion.Appearance"]
  end

  # -- commands and staff ---------------------------------------------------------------------------------------------

  def test_listing_and_status
    cboot
    o = owner
    assert_match(/no companions/, ccmd(o, "companions"))
    w = wolf(o)
    out = ccmd(o, "companions")
    assert_match(/Wolf/, out)
    assert_match(/1 active/, out)
    st = ccmd(o, "companion status #{nm(w)}")
    assert_match(/Mode\s+defensive/, st)
    assert_match(/Hunger/, st)
    assert_match(/Your bond with/, ccmd(o, "companion bond #{nm(w)}"))
    assert_match(/Strength/, ccmd(o, "companion statistics #{nm(w)}"))
  end

  def test_staff_commands
    cboot
    o = owner
    admin = owner("Root", money: 0)
    assert_match(/now has/, ccmd(admin, "companionadmin grant Aria wolf_pup"))
    w = @cs.companions_of(o).first
    ccmd(admin, "companionadmin level #{w.id} 12")
    assert_equal 12, @cs.level(w)
    assert_match(/"t": "wolf_pup"/, ccmd(admin, "companionadmin show #{w.id}"))
    assert_match(/#{w.id}/, ccmd(admin, "companionadmin list"))
    ccmd(admin, "companionadmin release #{w.id}")
    refute @cs.companion?(w)
  end

  # -- temporary control, personality, appearance ---------------------------------------------------------

  def test_lending_a_companion_for_a_while
    cboot
    a = owner("Aria")
    b = owner("Bran")
    w = wolf(a)
    ccmd(a, "companion lend #{nm(w)} Bran 2")
    assert_equal w, @cs.find_companion(b, nm(w))
    ccmd(b, "companion behavior #{nm(w)} protective")
    assert_equal "protective", @cs.mode(w)
    assert_match(/isn't yours|You have no companion/, ccmd(b, "companion release #{nm(w)} confirm"))
    assert_match(/You have no companion|isn't yours/, ccmd(b, "companion give #{nm(w)} Aria"))
    assert_equal a.id, cd(w)["o"]
    advance(121)
    assert_nil @cs.find_companion(b, nm(w)), "control ends"
    ccmd(a, "companion lend #{nm(w)} Bran 5")
    ccmd(a, "companion lend #{nm(w)} back")
    assert_nil @cs.find_companion(b, nm(w))
  end

  def test_personality_decides_following_and_fighting_style
    cboot
    o = owner
    w = @cs.grant!(o, "wolf_pup")
    cd(w)["p"] = "bold"
    cd(w)["m"] = "autonomous"
    @cs.refresh(w)
    assert_equal "aggressive", w["combat_behavior"], "an autonomous companion fights its own way"
    cd(w)["m"] = "defensive"
    @cs.refresh(w)
    assert_equal "defensive", w["combat_behavior"], "otherwise its mode decides"
    t = @cs.defs.template("wolf_pup")
    c = @cs.make_companion!(at("companions:wolf_cub"), owner("Bran"), t, source: "test", personality: "curious")
    refute cd(c)["f"], "a curious companion does not follow at first"
  end

  def test_appearance_follows_the_companion_and_its_template_effects
    pack("cfx", <<~RUBY)
      configure_companion_template :wolf_pup, fx: %w[crimson_eyes]
    RUBY
    cboot(%w[advancement effects cfx])
    o = owner
    w = pet(o)
    assert w.flag?("companion")
    assert_equal o.id, w["owner"]
    assert_equal "pup", w["stage"]
    assert_includes @a.wearer_effects(w).map(&:id), "crimson_eyes", "the template's effect"
    cd(w)["lvl"] = 10
    @cs.change_bond(w, 95, :test)
    give(o, "companions:shadow_essence")
    @cs.evolve!(o, w, "shadow_turn")
    assert_equal "shadow", w["stage"]
    assert_equal 95.0, w["bond"]
    ids = @a.wearer_effects(w).map(&:id)
    assert_includes ids, "drifting_shadows", "the shadow form's own (by its stage and bond)"
    assert_match(/shadow/, @a.describe(w, owner("Bran")).to_s)
  end
end
