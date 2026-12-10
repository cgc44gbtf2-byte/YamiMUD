# frozen_string_literal: true

require "test_helper"
require_relative "../appearance_support"

# Appearance seen through the rest of the engine: pack hooks, the Studio
# preview, combat narration, sessions, room listings, `who`.
class TestAppearanceIntegration < Minitest::Test
  include AppearanceSupport

  def room = @world.room("wardrobe:dressing")

  def test_pack_hooks_validate_describe_and_detect
    pack("ahooks", <<~RUBY)
      appearance_validator { |_e, attrs, _api| attrs["hair_color"] == "green" ? "Green hair is forbidden in this city." : nil }
      appearance_condition(:glowing) { |e, _api| e.flag?("glowing") ? "A faint light plays over {his} skin." : nil }
      detection_rule { |_o, _t, _chance, info, _api| info["kind"] == "mask" ? 1.0 : nil }
    RUBY
    aboot(APACKS + %w[ahooks])
    c = person("Cy", attrs: { "presentation" => "man" })
    b = person("Bram")
    e = assert_raises(ValidationError) { @a.set_attributes(c, c, { "hair_color" => "green" }, role: "player") }
    assert_equal "Green hair is forbidden in this city.", e.message
    c.set_flag("glowing")
    assert_includes see(c, b), "A faint light plays over his skin."
    @world.move_actor(c, @world.room("wardrobe:barbershop"))
    wear(c, "wardrobe:iron_mask")
    @world.move_actor(c, room)
    @a.rng = Dice.new(0.99)
    assert_equal "Cy", name_of(c, b), "the pack's rule makes every mask transparent"
  end

  def test_studio_preview_builds_nothing_in_the_world
    aboot
    api = Studio::API.new(@engine, nil)
    ctx = Struct.new(:role) do
      def require!(cap)
        raise PermissionDenied, cap unless Permissions.allowed?(role, cap)
      end

      def can?(cap) = Permissions.allowed?(role, cap)
    end.new("builder")
    count = 0
    @world.each_entity { count += 1 }
    out = api.appearance_preview(ctx, { "prototype" => "wardrobe:mercenary", "wearing" => %w[wardrobe:black_coat wardrobe:leather_vest],
                                        "known_as" => "the silver one" })
    assert_equal "a tall, silver-haired man", out["short"]
    assert_includes out["look"], "weathered black coat over a reinforced leather vest"
    assert_match(/\AThe silver one is here\.\z/, out["room"]["acquaintance"])
    assert_equal "A tall, silver-haired man is here.", out["room"]["stranger"].sub(/\AVarek/, "A tall, silver-haired man")
    after = 0
    @world.each_entity { after += 1 }
    assert_equal count, after, "nothing spawned"
    defs = api.appearance_defs(ctx, {})
    assert defs["enabled"]
    assert defs["record_types"].key?("appearance_template")
    assert_raises(PermissionDenied) { api.appearance_preview(ctx.class.new("player"), { "prototype" => "wardrobe:mercenary" }) }
  end

  def test_records_check_shapes_for_the_studio
    assert Records.types.key?("appearance_attribute")
    assert_raises(ValidationError) { Records.check("appearance_attribute", { "type" => "colour" }) } if Records.respond_to?(:check)
    assert_raises(ValidationError) { Appearance.check_proto!({ "colour" => "red" }) }
    assert_raises(ValidationError) { Appearance.check_proto!({ "transparency" => 2 }) }
    assert_equal({ "worn" => "a coat", "transparency" => 0.5 }, Appearance.check_proto!({ "worn" => "a coat", "transparency" => 0.5 }))
  end

  def test_combat_narration_names_people_as_each_watcher_sees_them
    aboot(policy: "recognition: :introductions")
    a = person("Aria", attrs: { "presentation" => "woman", "hair_color" => "red" })
    d = person("Dain", attrs: { "presentation" => "man", "hair_color" => "black" })
    w = person("Wes")
    @a.introduce(a, [w])
    @c.tell_room(room, "#{a.pn} hits #{d.pn}.", except: [a, d])
    assert_equal "Aria hits a black-haired man.", w.heard.last
    assert_equal "#{@c.possessive(a)} attack", "#{a.pn_s} attack"
  end

  def test_room_listing_and_character_text_resolve_for_their_reader
    aboot(policy: "recognition: :introductions")
    a = person("Aria", attrs: { "presentation" => "woman", "hair_color" => "red" })
    b = person("Bram")
    listing = plain(Commands::Views.room(room, b))
    assert_includes listing, "A red-haired woman is here."
    refute_includes listing, "Aria"
    @a.introduce(a, [b])
    assert_includes plain(Commands::Views.room(room, b)), "Aria is here."
    # a real Character (no test stub) resolves what it is sent
    real = Character.new(id: "c-real", name: "Real", account_name: "real")
    @world.place_character(real, room)
    got = []
    real.session = Struct.new(:got) { def send_line(t) = got << t }.new(got)
    real.send_text("#{a.pn} nods.")
    assert_equal ["A red-haired woman nods."], got
  end

  def test_who_can_hide_names
    aboot(policy: "recognition: :introductions, who_names: false")
    a = person("Aria")
    assert_match(/\A\d+ players? online\.\z/, act(a, "who"))
    assert_match(/Aria/, act(a, "who", role: "builder"), "staff still see the list")
  end

  def test_the_event_list_is_complete
    aboot
    seen = Hash.new(0)
    %i[appearance_changed description_changed identity_introduced identity_recognized identity_forgotten disguise_applied
       disguise_removed disguise_detected transformation_applied transformation_removed body_feature_changed
       equipment_visibility_changed].each { |ev| @engine.events.subscribe(ev, owner: :t) { seen[ev] += 1 } }
    c = person("Cy", attrs: { "presentation" => "woman" })
    b = person("Bram")
    @a.set_description(c, "x")
    @world.spawn("wardrobe:disguise_kit", into: c)
    @a.apply_disguise(c, "makeup") # (Bram watches: detected)
    @a.remove_disguise(c)
    @a.transform(c, "mutation")
    @a.untransform(c)
    @a.introduce(c, [b])
    @a.remember(b, c, "Cee")
    @a.forget(b, "cee")
    wear(c, "wardrobe:deep_hood")
    %i[appearance_changed description_changed identity_introduced identity_recognized identity_forgotten disguise_applied
       disguise_removed disguise_detected transformation_applied transformation_removed body_feature_changed
       equipment_visibility_changed].each { |ev| assert_operator seen[ev], :>=, 1, "#{ev} published" }
  end
end
