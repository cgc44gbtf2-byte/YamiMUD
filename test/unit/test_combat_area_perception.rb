# frozen_string_literal: true

require "test_helper"
require_relative "../appearance_support"

# An area attack made in the room (1.0.0) is told with its maker and its
# name ("Mage's shockwave") only to those who perceive the maker:
# appearance's rules decide, reader by reader (darkness, hiding,
# introductions, disguises), as they do for any other blow; the others
# hear only "the attack". The bundled combat pack's shockwave, the arena's
# training dummies and the wardrobe's iron mask.
class TestCombatAreaPerception < Minitest::Test
  include AppearanceSupport

  # (1.0.12: any verb narration gives a blow, by its damage type and severity)
  BLOW = YamiMUD::Presentation::Narration.blow_words
  # (1.0.12) an onlooker reads an area attack that reaches three or more as
  # one line ("Mage's shockwave catches Wren, Bram, and a training
  # dummy."), named as they would have named it blow by blow
  ON_DUMMY = /(?:#{BLOW} a training dummy|catches [^\n]*a training dummy)/
  # under the attack's own heading (1.0.12 layout): the maker named in the
  # heading, the rest "Also caught"
  def told_by(maker, text)
    text.match?(/#{maker}'s shockwave #{ON_DUMMY}/i) ||
      text.match?(/#{maker} — SHOCKWAVE\n(?:[^\n]*\n)*?\s*✷ Also caught:[^\n]*(?:a training dummy|training dummies)/i)
  end

  def yard = @world.room("arena:yard")
  def mage = @mage ||= person("Mage", "arena:yard", attrs: { "presentation" => "woman", "hair_color" => "red" })
  def wren = @wren ||= person("Wren", "arena:yard", attrs: { "presentation" => "woman" })
  def bram = @bram ||= person("Bram", "arena:yard", attrs: { "presentation" => "man" })

  # Mage's shockwave catches a dummy and Bram (a duel: the yard allows
  # it); Wren only watches.
  def quake!
    yard.set_flag("pvp")
    @rpg.set_base(mage, :strength, 40)
    dummy = @world.spawn("arena:dummy", into: yard)
    @c.engage(mage, dummy)
    @c.engage(mage, bram)
    @c.hold(mage)
    @c.hold(bram)
    @c.act(mage, "shockwave", target: dummy)
    run_for(3)
  end

  def heard(c) = c.heard.join("\n")

  def test_seen_in_good_light_it_is_named_for_everyone
    aboot
    [mage, wren, bram].each(&:itself)
    quake!
    # (1.0.12: an ability is told by its name, "Shockwave"; any narrated verb)
    assert_match(/Your shockwave #{BLOW}|shockwave/i, heard(mage))
    assert told_by("Mage", heard(wren)), heard(wren)
    assert_match(/Mage's shockwave #{BLOW} your|You (?:dodge|block|parry|twist away from|turn aside|catch) Mage's shockwave|Mage's shockwave (?:misses|goes wide of) you|Mage's shockwave finds only air/i, heard(bram))
    refute_match(/The attack/, heard(wren) + heard(bram))
  end

  def test_a_hidden_maker_stays_unnamed_except_to_those_who_see_hidden_things
    aboot
    seer = person("Seer", "arena:yard", attrs: { "presentation" => "man" })
    seer.set_flag("see_hidden")
    [wren, bram].each(&:itself)
    mage.set_flag("hidden")
    quake!
    assert_match(/The attack #{BLOW} a training dummy/, heard(wren))
    refute_match(/Mage/, heard(wren), "not who")
    assert_match(/The attack #{BLOW} your|You (?:dodge|block|parry) it/, heard(bram), "the one hit doesn't learn who either")
    refute_match(/Mage/, heard(bram))
    assert told_by("Mage", heard(seer)), heard(seer)
  end

  def test_in_the_dark_no_one_is_named
    aboot
    [mage, wren, bram].each(&:itself)
    yard.set_flag("dark")
    quake!
    assert_match(/The attack #{BLOW} /, heard(wren))
    refute_match(/Mage/, heard(wren) + heard(bram))
  end

  def test_strangers_see_a_description_and_a_mask_hides_the_name
    aboot(policy: "recognition: :introductions")
    [mage, wren, bram].each(&:itself)
    quake!
    seen = heard(wren)
    assert told_by("[^\\n]*", seen), seen
    refute_match(/Mage/, seen, "a name Wren never learned")
    assert_match(/red-haired woman's shockwave/i, seen, "she is told what she sees")
    @engine.shutdown!

    @mage = @wren = @bram = nil
    aboot
    [wren, bram].each(&:itself)
    @world.move_actor(mage, @world.room("wardrobe:dressing")) # (masked out of their sight)
    wear(mage, "wardrobe:iron_mask")
    @world.move_actor(mage, yard)
    assert @a.disguised?(mage)
    from = wren.heard.size
    quake!
    seen = wren.heard[from..].join("\n")
    refute_match(/Mage/, seen, "the mask hides who made it")
    assert told_by("[^\\n]*masked[^\\n]*", seen), seen
  end
end
