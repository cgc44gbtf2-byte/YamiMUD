# frozen_string_literal: true

require "test_helper"
require_relative "../advancement_support"

# Equipment ascension hardening (docs/ASCENSION.md#persistence-and-integrity):
# stacks never carry ascension, operation ids are kept by a journal at the
# shared advancement entry point, refund previews are the refunds, and
# specializations and confirmations are checked again when anything changes.
class TestAscensionHardening < Minitest::Test
  include AdvancementSupport

  PACK = <<~RUBY
    configure_enhancement :ascension, applies: %w[jewelry]
    ascension_track :gleam, name: "Gleam" do
      applies %w[gem]; chance 1; on_failure :none
      ascension_tier "Bright", money: { crowns: 10 }
      ascension_tier "Brilliant", money: { crowns: 10 }
      reversion allowed: true, money: 1
    end
    specialization :facet, name: "Facet", applies: %w[gem], tracks: %w[gleam], money: { crowns: 7 }, remove: { refund: 1 }
    ascension_track :flicker, name: "Flicker" do
      applies %w[shield]; chance 1; on_failure :none
      ascension_tier "On"
      reversion allowed: true
    end
    ascension_track :tempered, name: "Tempered" do
      applies %w[weapon armor]; chance 1; on_failure :none
      capacity specialized: 1, sockets: 1
      ascension_tier "Hard", materials: [{ item: "armory:iron_ingot", qty: 1 }], money: { crowns: 3 }, resources: { essence: 7 }
      ascension_tier "Harder", materials: [{ item: "armory:iron_ingot", qty: 1 }], money: { crowns: 3 }, resources: { essence: 7 },
                               capacity: { sockets: 1 }, sockets: { gem: 1 }, enhancement_capacity: 1
      reversion allowed: true, materials: 0.5, money: 0.5, resources: 0.5, keep: { specializations: false, sockets: false }
    end
    specialization :edge, name: "Edge", applies: %w[weapon], tracks: %w[tempered], money: { crowns: 5 },
                          mods: [{ stat: :perception, op: :add, value: 3 }], remove: { refund: 0.5 }
    specialization :ward, name: "Ward", applies: %w[armor], tracks: %w[tempered]
  RUBY

  def setup
    super
    pack("hard", PACK)
  end

  # (1.0.9) controlled outcomes: unseeded rolls use seed 1 (rand 0.417),
  # so the master's 95% ascension never fails by chance here
  def hboot(extra = [], config = {})
    adv_boot(%w[appearance effects ascension hard] + extra, config).tap { @g.seed_source = -> { 1 } }
  end

  def player(name = "Ann")
    a = hero(name, stats: { strength: 80 })
    money(a, 1000)
    a
  end

  def stack_of(holder, proto, n)
    i = @world.spawn(proto, into: holder) { |f| Gear::ItemData.change(f) { |g| g["n"] = n } if n > 1 }
    @g.item_changed(i)
    i
  end

  def tier(item, track) = @g.ascension_tier(item, @g.defs.enhancement(track))

  def tempered_sword(a, tiers)
    s = give(a, "armory:steel_sword")
    give(a, "armory:iron_ingot", tiers)
    @g.deposit_resource(a, "essence", 7 * tiers, source: "admin")
    tiers.times { @g.ascend(a, s, "tempered") }
    s
  end

  # -- 1. stacks --------------------------------------------------------------------------------------

  def test_ascension_never_rides_on_a_stack
    hboot
    a = player
    stack = stack_of(a, "armory:ruby", 5)
    r = @g.ascend(a, stack, "gleam")
    one = @world.find(r["item"])
    refute one.equal?(stack), "one unit split off"
    assert_equal [1, 4], [Gear::ItemData.qty(one), Gear::ItemData.qty(stack)]
    assert_equal [1, 0], [tier(one, "gleam"), tier(stack, "gleam")]
    assert_equal 990, crowns(a), "paid once, for one unit"
    refute @g.view(one).stackable, "an ascended item never stacks"
    @g.merge_stack(a, stack_of(a, "armory:ruby", 2))
    assert_equal [1, 6], [Gear::ItemData.qty(one), Gear::ItemData.qty(stack)], "new rubies join the plain stack, never the ascended one"
    @g.merge_stack(a, one)
    assert_equal [1, 6], [Gear::ItemData.qty(one), Gear::ItemData.qty(stack)], "nor is it merged into one"
    # (two staff-given at the same tier, nothing recorded: the same state, still never one stack)
    twins = Array.new(2) { @world.spawn("armory:ruby", into: a) { |f| Gear::ItemData.change(f) { |g| g["enh"] = { "gleam" => 1 } } } }
    twins.each { |t| @g.merge_stack(a, t) }
    assert_equal [1, 1], twins.map { |t| t.world ? Gear::ItemData.qty(t) : 0 }
    # specializing a stack: one unit is specialized and pays, the rest stay plain
    @g.specialize(a, one, "facet")
    assert_equal({ "facet" => 1 }, @g.view(one).specializations)
    assert_equal 983, crowns(a)
    # an older save: a stack that carries ascension can't be worked on or split
    old = @world.spawn("armory:ruby", into: a) do |f|
      Gear::ItemData.change(f) { |g| g["n"] = 3; g["enh"] = { "gleam" => 1 }; g["spec"] = { "facet" => 1 }; g["asc"] = { "sp" => { "facet" => [{ "$" => { "crowns" => 7 }, "id" => "x" }] } } }
    end
    @g.item_changed(old)
    refute @g.view(old).stackable
    err = assert_raises(ValidationError) { @g.split_stack(old, 1) }
    assert_match(/ascended or specialized and can't be split/, err.message)
    err = assert_raises(ValidationError) { @g.specialize(a, old, "facet") }
    assert_match(/a stack with ascension on it/, err.message)
    err = assert_raises(ValidationError) { @g.ascend(a, old, "gleam") }
    assert_match(/can't be split/, err.message)
    err = assert_raises(ValidationError) { @g.revert(a, old, "gleam") }
    assert_match(/a stack with ascension on it/, err.message)
    assert_equal [3, 983], [Gear::ItemData.qty(old), crowns(a)], "nothing paid, nothing given"
    # and the ascended unit survives a restart as itself
    id = one.id
    holder = @world.spawn("armory:bandit", into: room)
    @world.transfer(one, holder)
    @engine.shutdown!
    hboot
    one = @world.find(id)
    refute @g.view(one).stackable
    assert_equal({ "facet" => 1 }, @g.view(one).specializations)
  end

  def test_refunded_goods_never_outlive_a_failed_unit_in_a_stack
    hboot
    a = player
    s = tempered_sword(a, 2)
    give(a, "armory:iron_ingot", 3) # (a stack the refund would join)
    before = [count(a, "armory:iron_ingot"), a.items.count { |i| i.proto_id == "armory:iron_ingot" }, crowns(a), essence(a)]
    @g.define_singleton_method(:note_operation!) { |*| raise ValidationError, "boom" }
    assert_raises(ValidationError) { @g.revert(a, s, "tempered", full: true, op: "r1") }
    @g.singleton_class.remove_method(:note_operation!)
    assert_equal before, [count(a, "armory:iron_ingot"), a.items.count { |i| i.proto_id == "armory:iron_ingot" }, crowns(a), essence(a)],
                 "no iron left merged into the stack, no money, no essence"
    assert_equal 2, tier(s, "tempered")
    @g.revert(a, s, "tempered", full: true, op: "r1")
    assert_equal before[0] + 1, count(a, "armory:iron_ingot")
    assert_equal 1, a.items.count { |i| i.proto_id == "armory:iron_ingot" }, "joined to the stack once the unit succeeded"
  end

  # -- 2. operation ids ----------------------------------------------------------------------------------

  def test_operation_ids_are_kept_by_the_shared_entry_point
    hboot
    a = player
    # a plain advancement track, through advance itself
    s = give(a, "armory:steel_sword")
    give(a, "armory:iron_ingot", 6)
    @g.advance(a, s, "refinement", op: "adv-1")
    assert @g.advance(a, s, "refinement", op: "adv-1")["duplicate"]
    assert_equal 1, @g.enhancement_level(s, "refinement")
    # a split stack: the repeat names the stack, not the unit that was split off
    stack = stack_of(a, "armory:ruby", 4)
    @g.ascend(a, stack, "gleam", op: "st-1")
    r = @g.ascend(a, stack, "gleam", op: "st-1")
    assert r["duplicate"]
    assert_equal [3, 0, 990], [Gear::ItemData.qty(stack), tier(stack, "gleam"), crowns(a)], "the stack is left alone"
    # a failed attempt is an operation carried out: repeating it doesn't try again
    adv = give(a, "armory:silver_ring")
    @g.deposit_resource(a, "essence", 500, source: "admin")
    @g.change_item(adv) { |g| g["enh"] = { "refinement" => 5 } }
    fail_r = @g.ascend(a, adv, "ascension", seed: 4, op: "f-1")
    assert_equal "failed", fail_r["outcome"]
    again = @g.ascend(a, adv, "ascension", seed: 1, op: "f-1")
    assert_equal ["failed", true, 0], [again["outcome"], again["duplicate"], tier(adv, "ascension")], "not tried again"
    # a transformed item
    t = give(a, "armory:steel_sword")
    give(a, "armory:iron_ingot", 1)
    @g.deposit_resource(a, "essence", 7, source: "admin")
    @g.ascend(a, t, "tempered", op: "tr-1")
    fresh = @g.transform_item(a, t, "armory:war_hammer")
    assert @g.ascend(a, fresh, "tempered", op: "tr-1")["duplicate"]
    assert_equal 1, tier(fresh, "tempered")
    # a history longer than the item keeps: the first operation is still known
    sh = give(a, "armory:round_shield")
    20.times do |i|
      @g.ascend(a, sh, "flicker", op: "fl-a#{i}")
      @g.revert(a, sh, "flicker", op: "fl-r#{i}")
    end
    assert_operator Gear::ItemData.get(sh)["asc"]["ops"].size, :<=, Gear::Ascension::MAX_OPS
    refute(Gear::ItemData.get(sh)["asc"]["ops"].any? { |o, _| o == "fl-a0" }, "trimmed from the item")
    assert @g.ascend(a, sh, "flicker", op: "fl-a0")["duplicate"], "still refused: the journal never forgets an id"
    assert_equal 0, tier(sh, "flicker")
    # (a result thinned to a marker is still a known id)
    @g.operations.instance_variable_get(:@ops)["thinned"] = 1
    assert_equal({ "outcome" => "done", "duplicate" => true }, @g.ascend(a, sh, "flicker", op: "thinned"))
    assert_equal 0, tier(sh, "flicker")
    # and after a restart
    sid = s.id
    rid = stack.id
    @world.transfer(s, room) # (on the floor: the world keeps it)
    @world.transfer(stack, room)
    @engine.shutdown!
    hboot
    a2 = hero("Bea", stats: { strength: 80 })
    s = @world.find(sid)
    @world.transfer(s, a2)
    give(a2, "armory:iron_ingot", 3)
    assert @g.advance(a2, s, "refinement", op: "adv-1")["duplicate"], "remembered across a restart"
    assert_equal 1, @g.enhancement_level(s, "refinement")
    st = @world.find(rid)
    @world.transfer(st, a2)
    money(a2, 100)
    assert @g.ascend(a2, st, "gleam", op: "st-1")["duplicate"], "the stack's repeat: only the journal knows it (the unit split off has the record)"
    assert_equal [3, 0, 100], [Gear::ItemData.qty(st), tier(st, "gleam"), crowns(a2)]
  end

  def test_a_failed_unit_forgets_its_operation_id
    hboot
    a = player
    s = give(a, "armory:steel_sword")
    @g.define_singleton_method(:note_ascension_paid) { |*| raise ValidationError, "boom" }
    give(a, "armory:iron_ingot", 1)
    @g.deposit_resource(a, "essence", 7, source: "admin")
    assert_raises(ValidationError) { @g.ascend(a, s, "tempered", op: "once") }
    @g.singleton_class.remove_method(:note_ascension_paid)
    refute @g.operations.seen?("once"), "nothing happened, so it may be asked again"
    # (nor when a larger unit around it fails after it)
    assert_raises(ValidationError) do
      @eco.atomic do
        @g.ascend(a, s, "tempered", op: "outer")
        raise ValidationError, "the rest failed"
      end
    end
    refute @g.operations.seen?("outer")
    assert_equal 0, tier(s, "tempered")
    assert_equal "success", @g.ascend(a, s, "tempered", op: "once")["outcome"]
  end

  # -- 3. refunds -------------------------------------------------------------------------------------------

  def test_refund_previews_are_exactly_the_refunds
    hboot
    a = player
    s = tempered_sword(a, 2)
    2.times { @g.attach(a, s, give(a, "armory:ruby")) }
    @g.specialize(a, s, "edge")
    # half of two tiers of 1 iron, 3 crowns and 7 essence, added up then
    # rounded once (1 iron, 3 crowns, 7 essence: not 0, 2 and 7 by tier),
    # Edge's half of 5 crowns (2.5, in the same sum), and the ruby back
    pv = @g.revert_preview(a, s, "tempered", full: true)
    assert_equal [["armory:iron_ingot", 1]], pv["refund"]["materials"]
    assert_equal({ "crowns" => 5 }, pv["refund"]["money"], "3 + 2.5, rounded down once")
    assert_equal({ "essence" => 7.0 }, pv["refund"]["resources"])
    assert_equal ["a ruby"], pv["refund"]["attachments"]
    assert_equal ["edge"], pv["remove_specs"]
    before = [count(a, "armory:iron_ingot"), crowns(a), essence(a), count(a, "armory:ruby")]
    @g.revert(a, s, "tempered", full: true)
    assert_equal [before[0] + 1, before[1] + 5, before[2] + 7, before[3] + 1],
                 [count(a, "armory:iron_ingot"), crowns(a), essence(a), count(a, "armory:ruby")]
    assert_empty @g.view(s).specializations
    # no room for essence, a material that no longer exists: shown as lost, not an error
    s2 = tempered_sword(a, 1)
    Gear::ItemData.change(s2) { |g| g["asc"]["paid"]["tempered"]["1"]["m"] = [["armory:iron_ingot", 2], ["gone:thing", 4]] }
    @g.deposit_resource(a, "essence", 1000 - essence(a) - 2, source: "admin") # (room for 2)
    pv = @g.revert_preview(a, s2, "tempered")
    assert_equal({ "materials" => [["gone:thing", 2]], "resources" => { "essence" => 1.5 } }, pv["refund"]["lost"])
    assert_equal({ "essence" => 2.0 }, pv["refund"]["resources"])
    out = ANSI.strip(act(a, "revert preview 2.sword"))
    assert_match(/lost: 2 x gone:thing, 1.5 Essence/, out)
    iron = count(a, "armory:iron_ingot")
    @g.revert(a, s2, "tempered")
    assert_equal [1000.0, iron + 1], [essence(a), count(a, "armory:iron_ingot")]
  end

  def test_replacing_and_removing_specializations_refund_what_the_quote_said
    hboot
    a = player
    s = tempered_sword(a, 1)
    @g.specialize(a, s, "edge")
    @g.specialize(a, s, "edge") rescue nil # rubocop:disable Style/RescueModifier
    q = @g.specialization_removal_quote(a, s, @g.defs.specialization("edge"))
    cash = crowns(a)
    @g.unspecialize(a, s)
    assert_equal cash + q["refund"]["money"].fetch("crowns", 0) - q["fee"].fetch("crowns", 0), crowns(a)
    assert_equal({ "crowns" => 2 }, q["refund"]["money"], "half of 5, rounded down")
  end

  # -- 4. specializations and confirmations ---------------------------------------------------------------------

  def test_specializations_that_no_longer_suit_are_dormant_or_removed
    hboot
    a = player
    s = tempered_sword(a, 1)
    @g.specialize(a, s, "edge")
    assert_includes @g.view(s).mods.map { |m| m["label"] }, "Edge"
    # a definition change: Edge is now armor's
    recs = @world.geography.records
    recs["equipment_specialization"] = { "edge" => { "applies" => ["armor"] } }
    @g.rebuild!
    info = @g.view(s).ascension["specs"]["edge"]
    assert_equal [false, true, "no longer suits it"], [info["active"], info["incompatible"], info["why"]]
    refute_includes @g.view(s).mods.map { |m| m["label"] }, "Edge", "dormant: gives nothing"
    @g.equip(a, s, force: true)
    assert_equal({ "edge" => 1 }, @g.item_specializations(s), "the default policy keeps it, dormant")
    recs.delete("equipment_specialization")
    @g.rebuild!
    assert_includes @g.view(s).mods.map { |m| m["label"] }, "Edge", "active again"
    @g.unequip(a, s)
    # transformed into armor, with the policy "remove": it comes off, refunded by its own remove policy
    @engine.shutdown!
    pack("remove_policy", "gear_policy incompatible_specializations: :remove\n")
    hboot(%w[remove_policy])
    a = player
    s = tempered_sword(a, 1)
    @g.specialize(a, s, "edge")
    seen = watch(:specialization_removed)
    cash = crowns(a)
    fresh = @g.transform_item(a, s, "armory:mail_hauberk")
    assert_empty @g.item_specializations(fresh)
    assert_equal [["edge", "transformed"]], seen[:specialization_removed].map { |e| [e[:specialization], e[:reason]] }
    assert_equal cash + 2, crowns(a), "half of Edge's 5"
    # a prototype's category changed under it: removed when next equipped
    s2 = tempered_sword(a, 1)
    @g.specialize(a, s2, "edge")
    @g.change_item(s2) { |g| g["o"] = { "category" => "armor", "slots" => [["chest"]] } }
    @g.equip(a, s2, force: true)
    assert_empty @g.item_specializations(s2)
  end

  def test_a_confirmation_is_bound_to_exactly_what_was_shown
    hboot
    a = player
    a.instance_variable_set(:@asc_pending, nil)
    s = give(a, "armory:steel_sword")
    give(a, "armory:iron_ingot", 4)
    @g.deposit_resource(a, "essence", 100, source: "admin")
    assert_match(/Type 'ascend sword tempered confirm'/, act(a, "ascend sword tempered"))
    @g.degrade(s, 5) # (the item changed)
    assert_match(/Something has changed since you looked/, act(a, "ascend sword tempered confirm"))
    assert_equal 0, tier(s, "tempered")
    assert_match(/Nothing to confirm/, act(a, "ascend sword tempered confirm"), "a new preview is needed")
    act(a, "ascend sword tempered")
    @g.rebuild! # (the definitions changed: a new version)
    assert_match(/Something has changed/, act(a, "ascend sword tempered confirm"))
    act(a, "ascend sword tempered")
    act(a, "ascend sword tempered confirm")
    assert_equal 1, tier(s, "tempered")
    # specializing: what it replaces and what it costs
    act(a, "specialize sword edge")
    act(a, "specialize sword edge confirm")
    assert_equal({ "edge" => 1 }, @g.item_specializations(s))
    out = act(a, "specialize remove sword")
    assert_match(/Given back: 2 /, out)
    money(a, 1) # (the actor's purse is not part of the terms: confirming still needs the same item and refund)
    @g.change_item(s) { |g| g["asc"]["sp"]["edge"] = [] } # (the refund changed: nothing recorded now)
    assert_match(/Something has changed/, act(a, "specialize remove sword confirm"))
    assert_equal({ "edge" => 1 }, @g.item_specializations(s))
    # reverting: the refund changes when there is no more room
    act(a, "revert sword")
    @g.deposit_resource(a, "essence", 1000 - essence(a), source: "admin")
    assert_match(/Something has changed/, act(a, "revert sword confirm"))
    assert_equal 1, tier(s, "tempered")
    act(a, "revert sword")
    act(a, "revert sword confirm")
    assert_equal 0, tier(s, "tempered")
  end

  def test_a_confirmation_is_bound_to_who_would_do_it
    adv_boot(%w[appearance effects ascension])
    @g.seed_source = -> { 1 } # (1.0.9: the 95% roll no longer decides this test)
    a = player
    s = give(a, "armory:steel_sword")
    @g.deposit_resource(a, "essence", 1000, source: "admin")
    @g.change_item(s) { |g| g["enh"] = { "refinement" => 5 } }
    out = act(a, "ascend sword")
    assert_match(/master smith/, out)
    smith = room.contents.find { |e| e.is_a?(Mobile) && e.proto_id == "forgehall:master_smith" }
    @world.transfer(smith, @world.room("sanctum:hall")) # (the master leaves)
    assert_match(/Something has changed/, act(a, "ascend sword confirm"))
    @world.transfer(smith, room)
    act(a, "ascend sword")
    act(a, "ascend sword confirm")
    assert_operator essence(a), :<, 1000.0, "with the master back, after a new look"
  end
end
