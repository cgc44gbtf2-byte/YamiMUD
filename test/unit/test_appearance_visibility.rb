# frozen_string_literal: true

require "test_helper"
require_relative "../appearance_support"

# 0.22.1: GMCP and targeting follow perception exactly as text does: full,
# vague (a shape) and none, with no detail, no name and no stable reference
# for what the observer can't currently see or doesn't know.
class TestAppearanceVisibility < Minitest::Test
  include AppearanceSupport

  def room = @world.room("wardrobe:dressing")
  def cy = @cy ||= person("Cy", attrs: { "presentation" => "woman", "hair_color" => "red", "height" => 210, "eye_color" => "green" })
  def bram = @bram ||= person("Bram", attrs: { "presentation" => "man" })

  def dim(&blk)
    @a.instance_variable_set(:@light_memo, {})
    @engine.environment.stub(:light, 30, &blk)
  ensure
    @a.instance_variable_set(:@light_memo, {}) # (the light comes back at once)
  end

  # -- GMCP --------------------------------------------------------------------------------------

  def test_gmcp_in_dim_light_carries_only_a_shape
    aboot
    cy
    dim do
      look = @a.look_payload(bram, cy, @a.describe(cy, bram))
      json = JSON.generate(look)
      %w[red green woman Cy].each { |w| refute_includes json, w, "a shape gives away no #{w}" }
      assert_equal "a very tall figure", look["short"]
      refute look.key?("equipment")
      occ = @a.occupants_payload(bram).find { |o| o["short"] == "a very tall figure" }
      assert occ
      refute_includes JSON.generate(occ), "Cy"
      assert_equal false, occ["known"]
    end
  end

  def test_gmcp_references_dont_let_clients_correlate_what_players_cant
    aboot(policy: "recognition: :introductions")
    cy
    stranger_ref = @a.gmcp_ref(bram, cy)
    shape_ref = dim { @a.gmcp_ref(bram, cy) }
    refute_equal stranger_ref, shape_ref, "a shape in the dark is not the woman seen in the light"
    @world.move_actor(cy, @world.room("wardrobe:barbershop"))
    @world.move_actor(cy, room)
    refute_equal stranger_ref, @a.gmcp_ref(bram, cy), "a stranger seen again is a new reference: no tracking people you don't know"
    @a.introduce(cy, [bram])
    known = @a.gmcp_ref(bram, cy)
    refute_equal stranger_ref, known, "learning her name doesn't connect her to the earlier stranger"
    @world.move_actor(cy, @world.room("wardrobe:barbershop"))
    @world.move_actor(cy, room)
    assert_equal known, @a.gmcp_ref(bram, cy), "someone you know keeps one reference"
    refute_equal known, dim { @a.gmcp_ref(bram, cy) }, "but not as a shape you can't make out"
    refute_match(/#{cy.id}/, known)
  end

  def test_gmcp_never_lists_the_unseen
    aboot
    cy.set_flag("invisible")
    assert_empty @a.occupants_payload(bram).select { |o| o["name"].include?("Cy") || o["short"].match?(/\bred\b/) }
    @world.room("wardrobe:dressing").set_flag("dark")
    assert(@a.occupants_payload(bram).none? { |o| o["short"].match?(/\bred\b/) })
    assert_nil @a.look_payload(bram, cy, "x"), "no look at someone you can't perceive"
  end

  def test_gmcp_look_matches_the_text
    aboot(policy: "recognition: :introductions")
    coat = wear(cy, "wardrobe:black_coat")
    wear(cy, "wardrobe:sheathed_dagger")
    @a.set_item_look(coat, "closed", true)
    text = @a.describe(cy, bram)
    look = @a.look_payload(bram, cy, text)
    assert_equal ANSI.strip(text), look["description"]
    look["equipment"].each { |e| assert_includes ANSI.strip(text), e, "every item in GMCP is in the text" }
    refute(look["equipment"].any? { |e| e.include?("dagger") })
  end

  # -- targeting ------------------------------------------------------------------------------------

  def test_a_shape_is_targeted_by_what_shows_not_by_name_or_detail
    aboot(policy: "recognition: :introductions")
    @a.introduce(cy, [bram])
    assert_match(/\ACy/, act(bram, "look cy"))
    dim do
      assert_match(/don't see/, act(bram, "look cy"), "her name can't be used on a shape you can't make out")
      assert_match(/don't see/, act(bram, "look red"), "nor her hair")
      assert_match(/don't see/, act(bram, "look woman"), "nor what she is")
      assert_match(/only a very tall figure/, act(bram, "look very"), "what shows can")
      assert_match(/only a very tall figure/, act(bram, "look a very tall figure"), "the whole of it too")
    end
  end

  def test_concealed_characteristics_and_unknown_names_dont_target
    aboot
    @world.move_actor(cy, @world.room("wardrobe:barbershop"))
    wear(cy, "wardrobe:great_helm")
    @world.move_actor(cy, room)
    assert_match(/don't see/, act(bram, "look red"), "her hair is under the helm")
    assert_match(/don't see/, act(bram, "look cy"), "and the helm hides who she is")
    assert_match(/armored/, act(bram, "look armored"))
  end

  def test_numbered_and_bulk_targeting_skip_the_unseen
    aboot
    a = person("Ana", attrs: { "presentation" => "woman" })
    b = person("Bea", attrs: { "presentation" => "woman" })
    a.set_flag("invisible")
    found = Targeting.as(bram) { Targeting.find(room.actors - [bram], "woman") }
    refute_equal a, found
    second = Targeting.as(bram) { Targeting.find(room.actors - [bram], "2.woman") }
    refute_equal a, second
    all = Targeting.as(bram) { Targeting.find_all(room.actors - [bram], "all") }
    refute_includes all, a, "'all' is everyone you can see"
    assert_includes all, b
    all_w = Targeting.as(bram) { Targeting.find_all(room.actors - [bram], "all.woman") }
    refute_includes all_w, a
  end

  def test_senses_still_target
    aboot(policy: "recognition: :introductions")
    @a.introduce(cy, [bram])
    @world.room("wardrobe:dressing").set_flag("dark")
    assert_match(/don't see/, act(bram, "look cy"))
    bram.set_flag("sense_darkvision")
    assert_match(/\ACy/, act(bram, "look cy"), "a sense that sees in the dark sees her fully")
  end

  def test_replies_to_commands_name_the_target_as_the_player_sees_them
    aboot(policy: "recognition: :introductions")
    cy
    @world.spawn("wardrobe:disguise_kit", into: bram)
    out = act(bram, "give kit to red-haired")
    assert_match(/You give a disguise kit to a very tall, red-haired woman/, out)
    refute_includes out, "Cy", "the reply doesn't teach him her name"
    out = act(bram, "talk red-haired")
    refute_includes out, "Cy"
    assert_match(/a player/, out)
  end

  def test_npc_interaction_by_id_needs_to_see_the_npc
    aboot
    barber = @world.spawn("wardrobe:barber", into: room)
    barber.set_flag("invisible")
    out = act(bram, "talk #{barber.id}")
    refute_match(/Mirela/, out)
  end
end
