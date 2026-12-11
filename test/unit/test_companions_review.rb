# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../companion_support"

# Review fixes (0.26.1). Each test reproduces a reported issue:
#
#   1. one companion counted twice as fusion ingredients
#   2. synchronization surviving release, transfer and destruction
#   3. shared damage healing the owner beyond what the companion absorbs
#   4. temporary control allowing permanent changes
#   5. capacity checked inconsistently (retrieval, evolution, devolution, fusion)
#   6. trade offers accepted without revalidation
class CompanionsReviewTest < Minitest::Test
  include CompanionSupport

  def nm(c) = c.name.split.last

  def synced_wolf(o)
    w = pet(o)
    cd(w)["p"] = "loyal"
    @cs.change_bond(w, 55, :test)
    @rpg.set_resource(o, :energy, 100)
    @cs.synchronize!(o, w)
    w
  end

  # -- 1. fusion ingredients are distinct --------------------------------------------------------------

  def test_one_companion_cannot_be_fused_with_itself
    cboot
    o = owner("Aria", "workshop")
    g = @cs.grant!(o, "clay_golem")
    assert_match(/same companion/, assert_raises(ValidationError) { @cs.fuse!(o, [g, g]) }.message)
    assert_match(/same companion/, ccmd(o, "companion fuse golem golem confirm"))
    assert g.world
    assert_equal "clay_golem", cd(g)["t"]
    assert_equal 1, @cs.companions_of(o).size, "nothing made"
  end

  # -- 2. synchronization ends with ownership ----------------------------------------------------------

  def test_release_ends_synchronization_for_the_owner
    cboot
    o = owner
    per = @rpg.value(o, :perception)
    w = synced_wolf(o)
    assert_equal per + 5, @rpg.value(o, :perception)
    seen = watch(:companion_synchronization_ended)
    @cs.release!(o, w)
    assert_equal per, @rpg.value(o, :perception), "no lingering modifiers"
    refute o.flag?("keen_scent"), "no lingering senses"
    assert_nil o.instance_variable_get(:@companion_sync), "no lingering reference"
    assert_equal(0, @rpg.block(w).modifiers.count { |m| m.source == Companions::Synchronization::SYNC_SOURCE })
    assert_equal 1, seen[:companion_synchronization_ended].size
    assert_empty @cs.timers_of(w)
  end

  def test_transfer_ends_synchronization_and_damage_sharing
    cboot
    a = owner("Aria")
    b = owner("Bran", money: 100)
    per = @rpg.value(a, :perception)
    w = synced_wolf(a)
    @cs.offer!(a, w, b)
    @cs.accept_offer!(b)
    assert_equal b.id, cd(w)["o"]
    assert_equal per, @rpg.value(a, :perception)
    refute a.flag?("keen_scent")
    refute @cs.synced?(w)
    whp = @rpg.resource_value(w, :health).to_f
    foe = at("companions:wolf_cub")
    hit(foe, a, 20)
    assert_equal whp, @rpg.resource_value(w, :health).to_f, "the new owner's companion shares nothing of its old owner's harm"
  end

  def test_destroying_a_synchronized_companion_cleans_up
    cboot
    o = owner
    per = @rpg.value(o, :perception)
    w = synced_wolf(o)
    @world.destroy(w)
    assert_equal per, @rpg.value(o, :perception)
    refute o.flag?("keen_scent")
    assert_nil o.instance_variable_get(:@companion_sync)
  end

  def test_a_rolled_back_release_keeps_the_synchronization
    cboot
    o = owner
    per = @rpg.value(o, :perception)
    w = synced_wolf(o)
    assert_raises(RuntimeError) do
      @eco.atomic do
        @cs.release!(o, w)
        raise "abort"
      end
    end
    assert @cs.companion?(w)
    assert @cs.synced?(w), "the unit failed: nothing changed"
    assert_equal per + 5, @rpg.value(o, :perception)
    assert o.flag?("keen_scent")
    assert_equal [:sync], @cs.timers_of(w)
    advance(61)
    assert_equal per, @rpg.value(o, :perception), "and it still ends on time"
  end

  # -- 3. damage sharing conserves damage ------------------------------------------------------------

  # A real hit through the combat system's damage application.
  def hit(attacker, target, amount)
    @c.engage(attacker, target) unless @c.engaged?(attacker)
    act = Struct.new(:id, :actor, :engagement, :defn, :rng).new("t#{rand(1_000_000)}", attacker, nil, { "stagger" => 0 }, nil)
    o = Struct.new(:defender, :contact, :raw, :final, :prevented, :components, :projectile, :injury, :crit).new(target, "hit")
    def @c.wear!(*) = nil
    @c.send(:apply!, act, o, [{ "raw" => amount, "final" => amount }], 1)
  end

  def test_shared_damage_never_heals_beyond_what_the_companion_absorbs
    cboot
    o = owner
    w = synced_wolf(o)
    @rpg.set_resource(w, :health, 2)
    hp = @rpg.resource_value(o, :health).to_f
    foe = at("companions:wolf_cub")
    hit(foe, o, 100)
    # 25% would be 25, but the wolf has 2 health: it takes 2, its owner 98.
    assert_in_delta [hp - 98, 0].max, @rpg.resource_value(o, :health).to_f, 0.01
    assert_in_delta 0, @rpg.resource_value(w, :health).to_f, 0.01
    assert_equal "recovering", @cs.status(w), "its defeat goes through combat and its recovery policy"
    refute @cs.synced?(w), "and ends the synchronization"
  end

  def test_shared_damage_is_split_not_added
    cboot
    o = owner
    w = synced_wolf(o)
    hp = @rpg.resource_value(o, :health).to_f
    whp = @rpg.resource_value(w, :health).to_f
    hit(at("companions:wolf_cub"), o, 20)
    assert_in_delta hp - 15, @rpg.resource_value(o, :health).to_f, 0.01
    assert_in_delta whp - 5, @rpg.resource_value(w, :health).to_f, 0.01
  end

  def test_overkill_is_not_turned_into_healing
    cboot
    o = owner
    w = synced_wolf(o)
    @rpg.set_resource(o, :health, 5)
    whp = @rpg.resource_value(w, :health).to_f
    hit(at("companions:wolf_cub"), o, 1000)
    assert_in_delta 0, @rpg.resource_value(o, :health).to_f, 0.01, "the owner is not kept up by healing"
    assert_operator @rpg.resource_value(w, :health).to_f, :>=, 0
    assert_operator whp - @rpg.resource_value(w, :health).to_f, :<=, 250.001
  end

  # -- 4. temporary control commands, it does not own ----------------------------------------------------

  def test_a_borrower_can_command_but_not_change_a_companion
    cboot
    a = owner("Aria")
    b = owner("Bran")
    w = pet(a)
    cd(w)["lvl"] = 10
    @cs.learn_quietly(w, "rending_bite")
    collar = give(a, "companions:leather_collar").first
    ccmd(a, "companion equip #{nm(w)} collar")
    @cs.control!(w, b, 600)
    n = nm(w)
    ccmd(b, "companion behavior #{n} protective")
    assert_equal "protective", @cs.mode(w), "commanding is allowed"
    give(b, "companions:shadow_essence")
    @cs.change_bond(w, 60, :test)
    @rpg.set_resource(b, :energy, 100)
    {
      "companion unequip #{n} collar" => -> { collar.location.equal?(w) },
      "companion forget #{n} rending bite" => -> { @cs.abilities(w).map(&:id).include?("rending_bite") },
      "companion evolve #{n} dire_growth" => -> { cd(w)["t"] == "wolf_pup" },
      "companion rebirth #{n} confirm" => -> { cd(w)["rb"].to_i.zero? },
      "companion ascend #{n} confirm" => -> { cd(w)["as"].to_i.zero? },
      "companion synchronize #{n}" => -> { !@cs.synced?(w) },
      "companion rename #{n} Thief" => -> { w.name != "Thief" },
      "companion train #{n} strength" => -> { cd(w)["tr"].nil? },
      "companion store #{n}" => -> { @cs.status(w) == "active" },
      "companion release #{n} confirm" => -> { @cs.companion?(w) },
      "companion give #{n} Aria" => -> { true },
      "companion lend #{n} Aria 5" => -> { cd(w)["ctl"]["id"] == b.id }
    }.each do |line, unchanged|
      out = ccmd(b, line)
      assert_match(/isn't yours|only its owner/i, out, line)
      assert unchanged.call, "#{line} changed it"
    end
    assert_raises(ValidationError) { @cs.evolve!(b, w, "dire_growth") }
    assert_raises(ValidationError) { @cs.rebirth!(b, w) }
    assert_raises(ValidationError) { @cs.synchronize!(b, w) }
    assert_raises(ValidationError) { @cs.train!(b, w, "strength") }
    assert_equal a.id, cd(w)["o"]
  end

  # -- 5. capacity looks at the final state ----------------------------------------------------------------

  def test_retrieving_ones_own_companion_at_the_ownership_limit
    cboot
    @world.geography.records["companion_policy"] = { "default" => { "max_owned" => 2 } }
    @cs.rebuild!
    o = owner
    w = pet(o)
    @cs.grant!(o, "warhorse")
    @cs.store!(o, w)
    assert_equal 2, @cs.companions_of(o).size
    @cs.retrieve!(o, w)
    assert_equal "active", @cs.status(w), "already owned: retrieving it owns nothing new"
  end

  def test_evolving_into_another_group_counts_the_companion_once
    pack("ccap", <<~RUBY)
      companion_template :clockwork_hound, name: "Clockwork hound", category: :construct, proto: "companions:scout_drone"
      companion_evolution :rebuild_hound, from: %w[wolf_pup], to: :clockwork_hound, reversible: true
    RUBY
    cboot(%w[ccap])
    @world.geography.records["companion_policy"] = { "default" => { "max_owned" => 2 } }
    @cs.rebuild!
    o = owner
    w = pet(o)
    @cs.grant!(o, "wolf_pup")
    @cs.evolve!(o, w, "rebuild_hound")
    assert_equal "clockwork_hound", cd(w)["t"], "not a new companion: the limit of 2 holds"
    # Devolving back must respect the destination group's active limit.
    @cs.grant!(o, "wolf_pup") rescue nil
    @world.geography.records["companion_policy"] = { "default" => { "max_owned" => 5, "max_active" => { "combat" => 1 } } }
    @cs.rebuild!
    assert_match(/as many combat companions/, assert_raises(ValidationError) { @cs.devolve!(o, w) }.message)
    assert_equal "clockwork_hound", cd(w)["t"]
  end

  def test_fusion_checks_the_results_group
    pack("cfcap", <<~RUBY)
      companion_template :golem_steed, name: "Golem steed", category: :mount, proto: "companions:iron_golem"
      companion_fusion :steed_fusion, kind: :fusion, sources: %w[clay_golem], result: :golem_steed
    RUBY
    cboot(%w[cfcap])
    o = owner("Aria", "workshop")
    @cs.grant!(o, "warhorse") # (the one mount allowed)
    g1 = @cs.grant!(o, "clay_golem")
    g2 = @cs.grant!(o, "clay_golem")
    assert_match(/as many mount companions/, assert_raises(ValidationError) { @cs.fuse!(o, [g1, g2], "steed_fusion") }.message)
    assert g1.world
    assert g2.world
  end

  def test_fusing_at_the_ownership_limit_frees_room_for_the_result
    cboot
    @world.geography.records["companion_policy"] = { "default" => { "max_owned" => 2 } }
    @cs.rebuild!
    o = owner("Aria", "workshop")
    g1 = @cs.grant!(o, "clay_golem")
    g2 = @cs.grant!(o, "clay_golem")
    made = @cs.fuse!(o, [g1, g2])
    assert_equal "iron_golem", cd(made)["t"], "two go, one comes: within the limit"
  end

  # -- 6. accepting an offer revalidates everything ------------------------------------------------------

  def offered
    a = owner("Aria")
    b = owner("Bran", money: 100)
    w = pet(a)
    @cs.offer!(a, w, b, price: 10, currency: "crowns")
    [a, b, w]
  end

  def test_an_offer_bound_after_it_was_made_is_refused
    cboot
    a, b, w = offered
    @cs.bind!(w)
    assert_match(/bound/, assert_raises(ValidationError) { @cs.accept_offer!(b) }.message)
    assert_equal a.id, cd(w)["o"]
    assert_equal 100.0, crowns(b), "nothing paid"
  end

  def test_an_offer_whose_companion_went_to_fight_is_refused
    cboot
    a, b, w = offered
    @c.engage(w, at("companions:wolf_cub"))
    assert_match(/fighting/, assert_raises(ValidationError) { @cs.accept_offer!(b) }.message)
    assert_equal a.id, cd(w)["o"]
    assert_equal 100.0, crowns(b)
  end

  def test_an_offer_is_refused_once_the_players_are_apart
    cboot
    a, b, w = offered
    b.move_to(croom("den"))
    assert_match(/isn't here/, assert_raises(ValidationError) { @cs.accept_offer!(b) }.message)
    assert_equal a.id, cd(w)["o"]
    assert_equal 100.0, crowns(b)
  end

  def test_an_offer_is_refused_when_the_companion_is_summoned_away_or_released
    cboot
    a, b, w = offered
    @cs.release!(a, w)
    assert_raises(ValidationError) { @cs.accept_offer!(b) }
    refute @cs.companion?(w)
    assert_equal 100.0, crowns(b)
  end

  # Found by the randomized test while fixing 5: a companion coming back
  # from recovery was marked active before the capacity check, so the
  # check saw no change and let a second mount join.
  def test_a_recovered_companion_waits_when_its_group_is_full
    cboot
    o = owner
    h1 = @cs.grant!(o, "warhorse")
    @c.defeat!(h1, by: nil)
    assert_equal "recovering", @cs.status(h1)
    h2 = @cs.grant!(o, "warhorse") # (the one mount place is free while it heals)
    advance(121)
    assert_equal "active", @cs.status(h2)
    assert_equal "stowed", @cs.status(h1), "no room: it waits"
    assert cd(h1)["waiting"]
    assert_equal 1, @cs.active_companions(o).count { |c| @cs.capacity_group(c) == "mount" }
    @cs.store!(o, h2)
    ccmd(o, "companion active #{h1.name.split.last}")
    assert_equal "active", @cs.status(h1), "called when there is room"
  end

  # -- 0.26.2 -------------------------------------------------------------------------------------------------

  # 1. A dead companion that can be brought back still holds its place: it
  #    can't be replaced and then resurrected past the limit.
  def test_resurrection_cannot_exceed_the_ownership_limit
    pack("cdeath", <<~RUBY)
      companion_recovery :fallen, name: "Fallen", outcome: :death, npcs: %w[companions:stablemaster], costs: { money: { crowns: 10 } }, health: 50
      configure_companion_template :wolf_pup, recovery: :fallen
    RUBY
    cboot(%w[cdeath])
    @world.geography.records["companion_policy"] = { "default" => { "max_owned" => 2 } }
    @cs.rebuild!
    o = owner
    w = pet(o)
    @cs.grant!(o, "clay_golem")
    @c.defeat!(w, by: nil)
    assert_equal "dead", @cs.status(w)
    assert_match(/more than 2 companions/, assert_raises(ValidationError) { @cs.grant!(o, "warhorse") }.message,
                 "the dead wolf still holds its place")
    @cs.restore!(o, w)
    assert_equal "active", @cs.status(w)
    assert_equal 2, @cs.companions_of(o).size
  end

  def test_resurrection_is_checked_before_it_happens
    pack("cdeath2", <<~RUBY)
      companion_recovery :fallen, name: "Fallen", outcome: :death, npcs: %w[companions:stablemaster], costs: { money: { crowns: 10 } }, health: 50
      configure_companion_template :wolf_pup, recovery: :fallen
    RUBY
    cboot(%w[cdeath2])
    o = owner
    w = pet(o)
    @c.defeat!(w, by: nil)
    # The limit falls below what is held (a policy change, or a companion from before 0.26.2):
    @cs.grant!(o, "clay_golem")
    @world.geography.records["companion_policy"] = { "default" => { "max_owned" => 1 } }
    @cs.rebuild!
    before = crowns(o)
    @cs.restore!(o, w) # (no worse than now: it was already owned)
    assert_equal "active", @cs.status(w)
    assert_equal before - 10, crowns(o)
    assert_equal 2, @cs.companions_of(o).size, "nothing beyond what was already held"
  end

  # 2. A synchronization saved by 0.26.0 has no "o": restoring it fills it
  #    in and saves it, and damage sharing works for it.
  def test_legacy_synchronization_is_upgraded_when_restored
    cboot
    o = owner
    w = synced_wolf(o)
    cd(w)["sync"].delete("o") # (as 0.26.0 saved it)
    per = @rpg.value(o, :perception)
    @cs.start # (definitions changed, or a copyover: running synchronizations are restored)
    assert_equal o.id, cd(w)["sync"]["o"], "the partner recorded"
    assert_equal per, @rpg.value(o, :perception), "bonuses restored once, not twice"
    hp = @rpg.resource_value(o, :health).to_f
    whp = @rpg.resource_value(w, :health).to_f
    hit(at("companions:wolf_cub"), o, 20)
    assert_in_delta hp - 15, @rpg.resource_value(o, :health).to_f, 0.01, "and damage is shared"
    assert_in_delta whp - 5, @rpg.resource_value(w, :health).to_f, 0.01
  end

  def test_legacy_synchronization_upgrade_is_saved
    cboot
    o = owner
    w = synced_wolf(o)
    cd(w)["sync"].delete("o")
    rooms = @world.instance_variable_get(:@dirty_rooms)
    rooms.clear
    @cs.start
    assert_equal o.id, w.to_h.dig("companion", "sync", "o"), "in what is saved"
    assert_includes rooms.to_a, w.room.id, "and marked for saving"
  end

  # 3. Released companions keep nothing of what being a companion gave.
  def test_release_removes_companion_modifiers
    cboot
    o = owner
    w = pet(o)
    @cs.learn_quietly(w, "keen_nose")
    base_dur = @rpg.block(w).base("durability").to_f
    base_per = @rpg.block(w).base("perception").to_f
    assert_operator @rpg.value(w, :durability), :>, base_dur.floor, "Thick fur while a companion"
    @cs.release!(o, w)
    mods = @rpg.block(w).modifiers.select { |m| m.source.to_s.start_with?("companion:") }
    assert_empty mods.map(&:id)
    assert_equal base_dur.floor, @rpg.value(w, :durability)
    assert_equal base_per.floor, @rpg.value(w, :perception)
  end

  def test_a_failed_release_keeps_the_modifiers
    cboot
    o = owner
    w = pet(o)
    dur = @rpg.value(w, :durability)
    assert_raises(RuntimeError) do
      @eco.atomic do
        @cs.release!(o, w)
        raise "abort"
      end
    end
    assert @cs.companion?(w)
    assert_equal dur, @rpg.value(w, :durability)
  end
end
