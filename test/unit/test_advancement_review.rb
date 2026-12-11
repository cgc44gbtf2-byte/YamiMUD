# frozen_string_literal: true

require "test_helper"
require_relative "../advancement_support"

# 0.23.1 review of equipment advancement: each test reproduced a defect
# before its fix.
class TestAdvancementReview < Minitest::Test
  include AdvancementSupport

  def test_mutual_overflow_conversion_terminates
    pack("loop", <<~RUBY)
      advancement_resource :yin, capacity: 10, overflow: :convert, overflow_to: :yang, conversions: { yang: 2 }
      advancement_resource :yang, capacity: 10, overflow: :convert, overflow_to: :yin, conversions: { yin: 2 }
    RUBY
    adv_boot(%w[loop])
    a = hero("Ana")
    @g.deposit_resource(a, "yin", 10)
    @g.deposit_resource(a, "yang", 10)
    err = assert_raises(ValidationError) { @g.deposit_resource(a, "yin", 5) }
    assert_match(/can hold only 0 more/, err.message, "an overflow already converted once is refused, not converted back")
    assert_equal [10.0, 10.0], [@g.resource_balance(a, "yin"), @g.resource_balance(a, "yang")], "nothing stored"
  end

  def test_a_runaway_formula_never_breaks_an_item
    pack("runaway", <<~RUBY)
      advancement_formula(:broken) { |_vars, _ctx| raise "pack bug" }
      enhancement :boom, max_level: 900, uses_capacity: false, attributes: [
        { path: "weapon.damage", op: :mult, value: { type: :exponential, base: 2, factor: 100 }, total: true },
        { path: "value", op: :add, value: { type: :custom, rule: :broken } },
        { path: "durability", op: :percent, value: 10 }
      ]
    RUBY
    adv_boot(%w[runaway])
    a = hero("Ana")
    s = give(a, "armory:steel_sword")
    base = @g.view(s).weapon["profiles"]["slash"]["damage"]
    @g.change_item(s) { |g| g["enh"] = { "boom" => 800 } }
    v = @g.view(s) # (2 × 100^799 is not a number; the pack's rule raises)
    assert_equal base, v.weapon["profiles"]["slash"]["damage"], "the broken modifiers are left out"
    assert_operator v.max_durability, :>, 150, "the sound one still applies"
    assert_match(/a steel sword/, act(a, "inventory"))
  end

  def test_no_announcements_for_what_a_failed_unit_did
    pack("duo", <<~RUBY)
      item_set :duo, min_condition: 50 do
        piece "armory:steel_sword"; piece "armory:mail_hauberk"
        bonus 2, mods: [{ stat: :perception, op: :add, value: 1 }]
      end
      enhancement :risky, max_level: 5, uses_capacity: false, chance: 0.0, on_failure: :durability, durability_loss: 80
    RUBY
    adv_boot(%w[duo])
    a = hero("Ana", stats: { strength: 40 })
    sword = give(a, "armory:steel_sword")
    mail = give(a, "armory:mail_hauberk")
    give(a, "armory:iron_ingot", 5)
    [sword, mail].each { |i| @g.change_item(i) { |g| g["enh"] = { "refinement" => 3 } } }
    [sword, mail].each { |i| @g.equip(a, i) }
    seen = watch(:set_bonus_changed, :resonance_changed)
    heard = a.heard.size
    begin
      @eco.atomic do
        @g.advance(a, mail, "refinement", seed: 1) # resonance up
        @g.advance(a, sword, "risky", seed: 1)     # durability down: the set's minimum lost
        raise ValidationError, "the whole thing fails"
      end
    rescue ValidationError => e
      assert_equal "the whole thing fails", e.message, "(both advancements ran)"
    end
    assert_empty seen[:set_bonus_changed], "no set event for a bonus that was never lost"
    assert_empty seen[:resonance_changed], "no resonance event for points that never counted"
    assert_empty a.heard.drop(heard).grep(/bonus|resonance/), "and no messages"
    @g.advance(a, sword, "risky", seed: 1) # committed this time
    assert_equal [[2], []], seen[:set_bonus_changed].map { |e| [e[:lost], e[:gained]] }.first, "lost once, after the commit"
  end

  def test_amounts_are_bounded
    adv_boot
    a = hero("Ana")
    assert_raises(ValidationError) { @g.deposit_resource(a, "ember", 1e13) }
    assert_raises(ValidationError) { @g.withdraw_resource(a, "ember", Float::NAN) }
  end

  def test_a_player_doing_their_own_work_pays_no_service_fee
    pack("selfwork", <<~RUBY)
      advancement_service :own_forge, tracks: %w[refinement], performer: { stat: :strength, min: 50 }, fee: { crowns: 25 }
    RUBY
    adv_boot(%w[selfwork])
    a = hero("Ana", "armory:smithy", stats: { strength: 60 })
    s = give(a, "armory:steel_sword")
    give(a, "armory:iron_ingot", 2)
    money(a, 30)
    @g.advance(a, s, "refinement", service: "own_forge", seed: 1)
    assert_equal 30, crowns(a), "no one to pay but herself"
  end

  # Found while testing 0.24.0: an item's used capacity counted levels of
  # advancement tracks that don't use capacity, so a sword at refinement 14
  # could take no gem.
  def test_advancement_levels_dont_fill_the_items_capacity
    adv_boot
    a = hero("Ana", stats: { strength: 40 })
    s = give(a, "armory:steel_sword")
    @g.change_item(s) { |g| g["enh"] = { "refinement" => 14 } }
    assert_equal 0, @g.view(s).used_capacity
    @g.attach(a, s, give(a, "armory:ruby"))
    assert_equal 1, @g.view(s).socketed.size
    @g.change_item(s) { |g| g["enh"]["sharpen"] = 1 }
    assert_equal 2, @g.view(s).used_capacity, "0.13-style enhancement levels still count, with the gem"
  end

  # The scaling memo was shared by items of one prototype at the same
  # levels, though an item's own overrides change what "if" filters match.
  def test_scaling_follows_each_items_own_overrides
    pack("gilt", <<~RUBY)
      enhancement :gild, max_level: 5, uses_capacity: false, attributes: [
        { path: "durability", op: :add, value: 50, if: { materials: %w[gold] } }
      ]
    RUBY
    adv_boot(%w[gilt])
    a = hero("Ana")
    plain = give(a, "armory:steel_sword")
    gilded = give(a, "armory:steel_sword")
    @g.change_item(gilded) { |g| g["o"] = { "material" => "gold" } }
    base = @g.view(gilded).max_durability
    [plain, gilded].each { |i| @g.change_item(i) { |g| g["enh"] = { "gild" => 1 } } }
    @g.view(plain) # (the plain sword's scaling is worked out first)
    assert_equal base + 50, @g.view(gilded).max_durability, "the gold sword's own material counts"
  end
end
