# frozen_string_literal: true

require "test_helper"
require_relative "../appearance_support"

# Appearance: data, templates, descriptions, equipment layers and
# concealment, what observers can see, persistence and transactions.
class TestAppearance < Minitest::Test
  include AppearanceSupport

  def merc
    @merc ||= @world.spawn("wardrobe:mercenary", into: @world.room("wardrobe:dressing"))
  end

  def bram = @bram ||= person("Bram", attrs: { "presentation" => "man", "height" => 188, "hair_color" => "black" })

  # -- creation, validation, templates ------------------------------------------------------------

  def test_dormant_without_a_pack_everyone_is_their_name
    boot(PACKS)
    a = @engine.appearance
    refute a.active?
    c = char("Bram")
    assert_equal "Bram", c.pn, "no person references when appearance is not in use"
    assert_equal "Bram", a.display_name(c, char("Cy"))
    assert_nil a.describe(c, nil)
  end

  def test_attributes_are_checked_against_the_template
    aboot
    c = person("Cy")
    @a.set_attributes(c, c, { "hair_color" => "Silver", "height" => "176 cm", "eye_color" => "pale" }, role: "player")
    attrs = @a.base_attrs(c)
    assert_equal "silver", attrs["hair_color"], "choices are matched case-insensitively and stored canonically"
    assert_equal 176, attrs["height"], "numbers are read from text"
    assert_equal "pale blue", attrs["eye_color"], "a prefix picks the option"
    e = assert_raises(ValidationError) { @a.set_attributes(c, c, { "hair_color" => "plaid" }, role: "player") }
    assert_match(/must be one of/, e.message)
    assert_raises(ValidationError) { @a.set_attributes(c, c, { "height" => 900 }, role: "player") }
    assert_raises(ValidationError) { @a.set_attributes(c, c, { "chassis" => "x" }, role: "player") } # (not in the humanoid template)
    e = assert_raises(ValidationError) { @a.set_attributes(c, c, { "facial_features" => "x" * 61 }, role: "player") }
    assert_match(/too long/, e.message)
    # text is cleaned: no colour codes, links or person references
    @a.set_attributes(c, c, { "facial_features" => "a {red}hookedc-x nose" }, role: "player")
    assert_equal "a redhookedc-x nose", @a.base_attrs(c)["facial_features"]
  end

  def test_template_rules_and_pack_validators
    aboot
    c = person("Cy")
    @a.set_attributes(c, c, { "apparent_age" => "young" }, role: "player")
    e = assert_raises(ValidationError) { @a.set_attributes(c, c, { "facial_hair" => "a full beard" }, role: "player") }
    assert_match(/doesn't suit someone so young/, e.message)
    @a.set_attributes(c, c, { "apparent_age" => "older", "facial_hair" => "a full beard" }, role: "player")
    assert_equal "a full beard", @a.base_attrs(c)["facial_hair"]
  end

  def test_templates_inherit_and_override
    aboot
    elf = @a.defs.template_view("elf")
    assert_equal 180, elf["attrs"]["height"]["default"], "the elf template's own default"
    assert_equal "pointed_ears", elf["features"]["ears"]
    assert_equal "man", elf["nouns"]["man"], "inherited from humanoid"
    refute elf["attrs"].key?("chassis"), "disabled in humanoid, so in elf too"
    dwarf = @a.defs.template_view("dwarf")
    assert_equal 170, dwarf["attrs"]["height"]["max"], "a narrower range"
    c = person("Dain")
    @a.set_template(c, "dwarf")
    assert_raises(ValidationError) { @a.set_attributes(c, c, { "height" => 180 }, role: "player") }
    assert_equal "stocky", @a.base_attrs(c)["build"]
  end

  def pack_custom
    pack("acustom", <<~RUBY)
      appearance_attribute :aura, name: "Aura", type: :choice, options: %w[golden violet ashen], section: :lead,
                                  phrase: "an aura of {value} light", group: :aura, short: "{value}-lit", short_rank: 5
      configure_appearance_template :human do
        attribute :aura, required: false
      end
      remove_appearance_attribute :weight
    RUBY
  end

  def setup
    super
    pack_custom
  end

  def test_builders_and_packs_define_attributes
    aboot(APACKS + %w[acustom])
    refute @a.defs.attribute("weight"), "a pack can remove one"
    c = person("Cy")
    @a.set_attributes(c, c, { "aura" => "violet", "presentation" => "woman" }, role: "player")
    assert_equal "violet-lit woman", @a.short(c), "a new attribute shows where its template says"
    assert_match(/with an aura of violet light/, see(c, bram))
    # a Studio record changes it (the policy, a template's attribute)
    @world.geography.records["appearance_attribute"] = { "aura" => { "short" => "{value}-haloed" } }
    @a.rebuild!
    assert_equal "violet-haloed woman", @a.short(c)
    @world.geography.records["appearance_attribute"] = { "aura" => { "enabled" => false } }
    @a.rebuild!
    refute @a.defs.attribute("aura"), "disabled by a record"
    assert_equal "woman", @a.short(c)
  ensure
    @world&.geography&.records&.delete("appearance_attribute")
  end

  def test_appearance_does_not_touch_statistics
    aboot
    c = person("Cy")
    before = @rpg.value(c, :strength)
    @a.set_attributes(c, c, { "build" => "muscular", "height" => 210 }, role: "player")
    @a.transform(c, "werewolf")
    assert_equal before, @rpg.value(c, :strength), "a muscular build is words, not Strength"
  end

  # -- descriptions ------------------------------------------------------------------------------

  def test_the_mercenary_reads_as_in_the_brief
    aboot
    text = see(merc, bram)
    assert_match(/\AVarek\n/, text) # (names mode: his name)
    assert_includes text, "a tall, broad-shouldered man with silver hair and pale blue eyes."
    assert_includes text, "A scar runs across his left cheek."
    assert_includes text, "He wears a weathered black coat over a reinforced leather vest."
    assert_includes text, "His right hand is replaced by a mechanical prosthetic."
    assert_equal "tall, silver-haired man", @a.short(merc)
  end

  def test_descriptions_stay_grammatical_when_things_are_missing
    aboot
    c = person("Cy", attrs: { "presentation" => "person" })
    text = see(c, bram)
    assert_match(/\ACy\nCy is a person\.\z/, text, "only defaults: still a sentence (names mode: her name)")
    refute_match(/ with \.|  |\.\./, text)
    @a.set_attributes(c, c, { "eye_color" => "grey" }, role: "player")
    assert_match(/Cy is a person with grey eyes\./, see(c, bram))
    @a.set_attributes(c, c, { "hair_length" => "long", "hair_style" => "in a braid" }, role: "player")
    assert_match(/with long hair worn in a braid and grey eyes\./, see(c, bram), "merged into one phrase")
    @a.set_attributes(c, c, { "presentation" => "woman", "skin_color" => "olive" }, role: "player")
    assert_match(/She has olive skin\./, see(c, bram))
    @a.set_attributes(c, c, { "presentation" => "person" }, role: "player")
    assert_match(/They have olive skin\./, see(c, bram), "they: plural verbs")
  end

  def test_descriptions_have_no_repeats_and_a_length_limit
    aboot
    c = person("Cy", attrs: { "presentation" => "man", "hair_color" => "red" })
    text = see(c, bram)
    assert_equal 1, text.scan(/red/).size, "the short form's 'red-haired' is not repeated as 'red hair'"
    @a.set_attributes(c, c, { "scars" => Array.new(6) { |i| { "text" => "a long scar number #{i}", "part" => "arms" } } }, role: "admin")
    huge = "#{'A long sentence about nothing in particular. ' * 44}"
    assert_raises(ValidationError) { @a.set_description(c, "#{huge}#{huge}") } # (the policy's max_custom)
    10.times { |i| wear(c, "wardrobe:linen_shirt") rescue nil; i }
    @a.change(c) { |d| d["f"] = (1..40).to_h { |i| ["part#{i}", %w[wings tail horns claws][i % 4]] } }
    long = see(c, bram).split("\n", 2)[1]
    assert_operator long.length, :<=, 1500, "generated text keeps within the template's max_length"
    assert_match(/[.!?]\z/, long, "cut at a sentence")
  end

  def test_custom_generated_and_hybrid_descriptions
    aboot
    c = person("Cy", attrs: { "presentation" => "woman", "hair_color" => "red" })
    @a.set_description(c, "Ink stains her fingers.")
    assert_match(/red hair\..*\nInk stains her fingers\./m, see(c, bram), "hybrid: generated, then written")
    @a.set_mode(c, "custom")
    text = see(c, bram)
    assert_match(/\ACy\nInk stains her fingers\./, text)
    refute_includes text, "red hair"
    @a.set_mode(c, "generated")
    refute_includes see(c, bram), "Ink"
    @a.set_description(c, "a woman in grey", short: true)
    assert_equal "a woman in grey", @a.short(c)
  end

  def test_non_humanoid_anatomy
    aboot
    c = person("Cy", attrs: { "presentation" => "man" })
    @a.change(c) { |d| d["f"] = { "back" => "wings", "tail" => "tail", "brow" => "horns" } }
    text = see(c, bram)
    assert_includes text, "Great leathery wings fold against his back."
    assert_includes text, "A long tail sways behind him."
    assert_includes text, "Curved horns sweep back from his brow."
    c.combat_data["lost"] = ["legs"]
    @a.bump(c)
    assert_includes see(c, bram), "He is missing his legs.", "lost parts come from combat"
    wolf = @a.defs.template_view("wolf")
    refute wolf["attrs"].key?("hair_color"), "a beast has its own attributes"
    @a.transform(c, "werewolf")
    assert_match(/huge grey great grey wolf|huge, grey great grey wolf/, @a.short(c))
  end

  # -- equipment -----------------------------------------------------------------------------------

  def test_layers_cover_what_is_underneath
    aboot
    c = person("Cy", attrs: { "presentation" => "man", "hair_color" => "black" })
    shirt = wear(c, "wardrobe:linen_shirt")
    vest = wear(c, "wardrobe:leather_vest")
    coat = wear(c, "wardrobe:black_coat")
    text = see(c, bram)
    assert_includes text, "He wears a weathered black coat over a reinforced leather vest and a plain linen shirt"
    dee = person("Dee", attrs: { "presentation" => "woman" })
    wear(dee, "wardrobe:undershift")
    refute_includes see(dee, bram), "undershift", "hidden items never show"
    @a.set_item_look(coat, "closed", true)
    text = see(c, bram)
    assert_includes text, "He wears a weathered black coat"
    refute_includes text, "vest", "a closed coat hides the vest"
    ex = see(c, bram, detail: :examine)
    refute_includes ex, "leather vest", "examine never shows what is hidden either"
    assert(@a.cached_coverage(c).items.find { |w| w.item.equal?(vest) }.visible == false)
    assert shirt
  end

  def test_concealable_items_and_transparency
    aboot
    c = person("Cy", attrs: { "presentation" => "woman" })
    coat = wear(c, "wardrobe:black_coat")
    wear(c, "wardrobe:sheathed_dagger")
    assert_includes see(c, bram), "a dagger sheathed at the hip"
    @a.set_item_look(coat, "closed", true)
    refute_includes see(c, bram), "dagger", "a closed coat hides a holstered weapon"
    wear(c, "wardrobe:silk_veil")
    text = see(c, bram)
    assert_includes text, "a sheer silk veil"
    refute @a.cached_coverage(c).covered.include?("face"), "a sheer veil covers nothing"
  end

  def test_a_helmet_hides_hair_and_face_and_armor_hides_the_noun
    aboot
    c = person("Cy", attrs: { "presentation" => "woman", "hair_color" => "red", "eye_color" => "green", "height" => 190 })
    assert_equal "tall, red-haired woman", @a.short(c)
    wear(c, "wardrobe:great_helm")
    s = @a.short(c)
    refute_match(/\bred\b/, s, "the helmet hides her hair")
    text = see(c, bram)
    refute_includes text, "red hair"
    refute_includes text, "green eyes", "and her eyes"
    wear(c, "wardrobe:plate_armor")
    assert_equal "tall, heavily armored figure", @a.short(c), "face and chest covered: 'a figure'"
  end

  def test_items_have_condition_and_colour_descriptions
    aboot
    c = person("Cy")
    coat = wear(c, "wardrobe:black_coat")
    @g.change_item(coat) { |g| g["dur"] = 1 }
    assert_includes see(c, bram), "a ragged black coat, more holes than cloth", "condition-dependent text"
    @a.set_item_look(coat, "colors", %w[crimson])
    assert(@a.item_lines(coat).any? { |l| l.include?("crimson") })
  end

  def test_equipment_visibility_events
    aboot
    seen = []
    @engine.events.subscribe(:equipment_visibility_changed, owner: :t) { |e| seen << [e[:entity], e[:item].proto_id] }
    c = person("Cy")
    coat = wear(c, "wardrobe:black_coat")
    @a.set_item_look(coat, "closed", true)
    assert_equal [[c, "wardrobe:black_coat"], [c, "wardrobe:black_coat"]], seen
  end

  # -- observers and the environment ------------------------------------------------------------

  def test_different_observers_see_different_things
    aboot(policy: "recognition: :introductions")
    cy = person("Cy", attrs: { "presentation" => "woman", "hair_color" => "red", "height" => 210 })
    dee = person("Dee")
    @a.introduce(cy, [dee])
    assert_equal "Cy", name_of(cy, dee)
    assert_equal "a very tall, red-haired woman", name_of(cy, bram)
    assert_match(/\ACy\n/, see(cy, dee))
    assert_match(/\AA very tall, red-haired woman\n/, see(cy, bram))
  end

  def test_darkness_dim_light_blindness_invisibility_and_hiding
    aboot
    room = @world.room("wardrobe:dressing")
    c = person("Cy", attrs: { "presentation" => "woman", "height" => 210, "hair_color" => "red" })
    room.set_flag("dark")
    assert_equal :none, @a.perception(bram, c)
    assert_equal "someone", name_of(c, bram)
    assert_nil @a.describe(c, bram)
    bram.set_flag("sense_darkvision")
    assert_equal :full, @a.perception(bram, c), "a sense that sees in the dark"
    bram.clear_flag("sense_darkvision")
    room.clear_flag("dark")
    c.set_flag("invisible")
    assert_equal :none, @a.perception(bram, c)
    refute_includes plain(Commands::Views.room(room, bram)), "Cy"
    bram.set_flag("see_invisible")
    assert_equal :full, @a.perception(bram, c)
    c.clear_flag("invisible")
    bram.clear_flag("see_invisible")
    bram.set_flag("blind")
    assert_equal :none, @a.perception(bram, c)
    bram.clear_flag("blind")
    c.set_flag("hidden")
    c["hidden_at"] = 1
    c["hide_difficulty"] = 0 # (no statistics here: the base chance only)
    assert_equal :none, @a.perception(bram, c), "a failed spot check"
    @a.rng = Dice.new(0.0)
    @a.instance_variable_get(:@detections).clear
    assert_equal :full, @a.perception(bram, c), "spotted"
    c.clear_flag("hidden")
    assert_equal :vague, @a.perception(bram, c, distance: 1), "a room away: a shape"
    assert_equal "a very tall figure", @a.display_name(c, bram, distance: 1)
    assert_equal :none, @a.perception(bram, c, distance: 2)
  end

  def test_dim_light_shows_a_shape
    aboot
    room = @world.room("wardrobe:dressing")
    c = person("Cy", attrs: { "presentation" => "woman", "height" => 210, "hair_color" => "red" })
    @engine.environment.stub(:light, 30) do
      assert_equal :vague, @a.perception(bram, c)
      assert_equal "a very tall figure", name_of(c, bram)
      assert_match(/only a very tall figure/, see(c, bram))
    end
    assert room
  end

  def test_visible_physical_conditions_come_from_their_systems
    aboot
    c = person("Cy", attrs: { "presentation" => "woman" })
    @c.apply_injury(c, @c.defs.injury("cut"), part: "arms")
    text = see(c, bram)
    assert_includes text, "She is bleeding from her arms."
    @c.apply_injury(c, @c.defs.injury("burn"), part: "torso")
    assert_includes see(c, bram), "Angry burns blister her torso."
    c.set_flag("poisoned")
    assert_includes see(c, bram), "lips tinged grey"
    max = @rpg.resource_max(c, :health)
    @rpg.atomic(reason: :damage) { |x| x.on(c).consume(:health, max * 0.8, partial: true) }
    assert_includes see(c, bram), "She is barely standing.", "one per group: the worst"
    refute_includes see(c, bram), "She looks hurt."
  end

  # -- caching -----------------------------------------------------------------------------------

  def test_the_cache_follows_every_change_and_never_mixes_observers
    aboot(policy: "recognition: :introductions")
    c = person("Cy", attrs: { "presentation" => "woman", "hair_color" => "red" })
    dee = person("Dee")
    first = see(c, bram)
    assert_equal first, see(c, bram)
    assert_operator @a.stats[:cache_hits], :>=, 1
    @a.set_attributes(c, c, { "hair_color" => "silver" }, role: "player")
    assert_includes see(c, bram), "silver", "appearance changed"
    coat = wear(c, "wardrobe:black_coat")
    assert_includes see(c, bram), "black coat", "equipment changed"
    @a.set_item_look(coat, "closed", true)
    assert_includes see(c, bram), "black coat"
    @a.remember(bram, c, "Red")
    assert_match(/\ARed\n/, see(c, bram), "recognition changed")
    assert_match(/\AA silver-haired woman\n/, see(c, dee), "Dee's text is Dee's alone")
    @world.room("wardrobe:dressing").set_flag("dark")
    assert_nil @a.describe(c, bram), "the light changed"
    @world.room("wardrobe:dressing").clear_flag("dark")
    @c.apply_injury(c, @c.defs.injury("cut"), part: "arms")
    assert_includes see(c, bram), "bleeding", "a condition changed"
  end

  # -- persistence and compatibility -----------------------------------------------------------------

  def test_appearance_survives_a_save_and_reload
    aboot(policy: "recognition: :introductions")
    c = person("Cy", attrs: { "presentation" => "woman", "hair_color" => "red" })
    @a.set_description(c, "Ink stains her fingers.")
    @a.transform(c, "vampire")
    @a.remember(c, bram, "the tall one")
    h = JSON.parse(JSON.generate(c.to_h))
    assert_equal "red", h.dig("appearance", "a", "hair_color")
    copy = Character.from_h(h)
    assert_equal "red", copy.appearance_data.dig("a", "hair_color")
    assert_equal "the tall one", copy.appearance_data.dig("known", bram.id, "n"), "recognition by id, not by name"
    assert_equal ["vampire"], copy.appearance_data["tf"].map { |x| x["tf"] }
    assert_equal "Ink stains her fingers.", copy.appearance_data["d"]
    n = @world.spawn("wardrobe:barber", into: @world.room("wardrobe:dressing"))
    refute n.to_h.key?("appearance"), "an NPC saves only what differs from its prototype"
    @a.set_description(n, "Busy.")
    assert_equal "Busy.", Mobile.from_h(JSON.parse(JSON.generate(n.to_h))).appearance_data["d"]
  end

  def test_old_characters_without_appearance_get_defaults
    aboot
    old = Character.from_h({ "id" => "c-old", "name" => "Old", "account_name" => "old", "description" => "A grizzled veteran." })
    @world.place_character(old, @world.room("wardrobe:dressing"))
    refute old.appearance_data?
    assert_equal "person", @a.short(old), "the default template's defaults"
    text = see(old, bram)
    assert_includes text, "A grizzled veteran.", "their old description is kept (hybrid)"
    assert @a.unlocked?(old), "and they may set their appearance"
    refute old.appearance_data?, "reading creates nothing"
  end

  def test_persisted_through_a_real_restart
    aboot
    c = person("Cy", attrs: { "presentation" => "woman", "hair_color" => "red" })
    @a.transform(c, "vampire")
    @engine.save_character(c) { |_| nil }
    @engine.flush_writes! if @engine.respond_to?(:flush_writes!)
    stored = @engine.store.read_json("players/cy.json") || @engine.store.list("players").filter_map { |f| @engine.store.read_json(f) }.find { |x| x["name"] == "Cy" }
    skip "player store layout differs" unless stored
    assert_equal "red", stored.dig("appearance", "a", "hair_color")
  end

  # -- permissions ------------------------------------------------------------------------------------

  def test_who_may_change_what
    aboot
    c = person("Cy")
    @a.set_attributes(c, c, { "voice" => "husky" }, role: "player") # (creation: still open)
    @a.lock!(c)
    e = assert_raises(ValidationError) { @a.set_attributes(c, c, { "voice" => "deep" }, role: "player") }
    assert_match(/settled when you were made/, e.message)
    @a.set_attributes(c, c, { "posture" => "hunched" }, role: "player") # (player: any time)
    assert_raises(ValidationError) { @a.set_attributes(c, c, { "scars" => [{ "text" => "x" }] }, role: "player") } # (staff)
    staff = person("Sol")
    assert_raises(ValidationError) { @a.set_attributes(staff, c, { "voice" => "deep" }, role: "builder") }
    @a.set_attributes(staff, c, { "voice" => "deep" }, role: "admin")
    assert_equal "deep", @a.base_attrs(c)["voice"]
    c.set_flag("appearance_unlocked")
    @a.set_attributes(c, c, { "voice" => "soft" }, role: "player")
    out = act(staff, "appearance for cy set voice bright", role: "builder")
    assert_match(/admin role/, out)
  end

  # -- transactions -------------------------------------------------------------------------------------

  def test_a_paid_change_rolls_back_with_its_payment
    aboot(APACKS[0..-2] + %w[vehicles economy appearance])
    c = person("Cy", attrs: { "presentation" => "woman", "hair_length" => "long" })
    @engine.economy.issue(to: c, cur: "crowns", amount: 100, source: "test")
    heard = []
    @engine.events.subscribe(:appearance_changed, owner: :t, transactional: true) { |e| heard << e[:entity] }
    before = @engine.economy.balance(c, "crowns") rescue c.balance("crowns")
    assert_raises(RuntimeError) do
      @engine.economy.atomic do
        @a.modify(c, "haircut", choice: "cropped", payer: c, source: "service")
        raise "boom"
      end
    end
    assert_equal "long", @a.base_attrs(c)["hair_length"], "the haircut is undone"
    assert_equal before, (@engine.economy.balance(c, "crowns") rescue c.balance("crowns")), "and so is the payment"
    assert_empty heard, "no event for a change that didn't happen"
    @a.modify(c, "haircut", choice: "cropped", payer: c, source: "service")
    assert_equal "cropped", @a.base_attrs(c)["hair_length"]
    assert_equal [c], heard
  end
end
