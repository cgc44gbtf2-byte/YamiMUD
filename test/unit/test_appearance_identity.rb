# frozen_string_literal: true

require "test_helper"
require_relative "../appearance_support"
require_relative "../vehicle_support"

# Identity: who people are taken for, introductions, recognition, aliases,
# disguises and their detection, transformations, person references in
# text, targeting, GMCP, commands.
class TestAppearanceIdentity < Minitest::Test
  include AppearanceSupport

  def intro_boot = aboot(policy: "recognition: :introductions")
  def room = @world.room("wardrobe:dressing")

  def cy = @cy ||= person("Cy", attrs: { "presentation" => "woman", "hair_color" => "red", "height" => 210 })
  def bram = @bram ||= person("Bram", attrs: { "presentation" => "man", "hair_color" => "black", "height" => 170 })
  def dee = @dee ||= person("Dee", attrs: { "presentation" => "woman", "hair_color" => "silver" })

  # -- identity and recognition --------------------------------------------------------------------

  def test_strangers_are_known_by_their_looks_until_introduced
    intro_boot
    assert_equal "a very tall, red-haired woman", name_of(cy, bram)
    refute @a.recognized?(bram, cy)
    @a.introduce(cy, [bram])
    assert_equal "Cy", name_of(cy, bram)
    assert @a.recognized?(bram, cy)
    assert_equal "a very tall, red-haired woman", name_of(cy, dee), "only those introduced know"
    assert_equal({ "n" => "Cy", "how" => "introduced" }, @a.record(bram, cy.id).slice("n", "how"), "keyed by her id")
  end

  def test_names_mode_shows_names
    aboot
    assert_equal "Cy", name_of(cy, bram)
    assert @a.recognized?(bram, cy)
    cy.name = "Cyra"
    assert_equal "Cyra", name_of(cy, bram), "a rename shows at once"
  end

  def test_introductions_can_use_aliases_and_several_people_know_several_names
    intro_boot
    @a.introduce(cy, [bram], as: "Vex")
    @a.introduce(cy, [dee], as: "Mara")
    assert_equal "Vex", name_of(cy, bram)
    assert_equal "Mara", name_of(cy, dee)
    refute_includes [name_of(cy, bram), name_of(cy, dee)], "Cy", "an alias never reveals the real name"
    @a.remember(bram, dee, "the silver one")
    assert_equal "the silver one", name_of(dee, bram)
    assert_equal %w[Vex], @a.identities(bram).map { |r| r["name"] }.grep(/Vex/)
    assert(@a.identities(bram).none? { |r| r.key?("key") }, "no internal keys in what players see")
    @a.forget(bram, "vex")
    assert_equal "a very tall, red-haired woman", name_of(cy, bram)
  end

  def test_recognition_survives_a_rename
    intro_boot
    @a.introduce(cy, [bram])
    cy.name = "Cyra"
    assert_equal "Cy", name_of(cy, bram), "records are by id: what Bram was told stays"
  end

  def test_names_in_text_are_resolved_for_each_reader
    intro_boot
    @a.introduce(cy, [bram])
    msg = "#{cy.pn} waves. #{cy.pn_s} hand is raised."
    assert_includes msg, Appearance::MARK_OPEN
    assert_equal "Cy waves. Cy's hand is raised.", @a.resolve(msg, bram)
    assert_equal "A very tall, red-haired woman waves. A very tall, red-haired woman's hand is raised.", @a.resolve(msg, dee)
    room.broadcast("#{cy.pn} arrives.", except: cy)
    assert_equal "Cy arrives.", bram.heard.last
    assert_equal "A very tall, red-haired woman arrives.", dee.heard.last
    refute_includes dee.heard.join, cy.id, "no internal id in anything heard"
  end

  def test_forged_references_in_player_input_are_removed
    intro_boot
    line = "say #{cy.id} is here"
    assert_equal "say #{cy.id} is here", ANSI.clean_input(line)
    @a.set_attributes(bram, bram, { "facial_features" => "a #{cy.id} nose" }, role: "player")
    refute_includes @a.base_attrs(bram)["facial_features"], Appearance::MARK_OPEN
  end

  def test_movement_and_speech_name_people_as_each_sees_them
    intro_boot
    dee
    @a.introduce(cy, [bram])
    @world.move_actor(cy, @world.room("wardrobe:barbershop"), direction: "east")
    assert_equal "Cy leaves east.", bram.heard.last
    assert_equal "A very tall, red-haired woman leaves east.", dee.heard.last
    @world.move_actor(cy, room, direction: "west")
    assert_match(/\ACy arrives/, bram.heard.last)
    act(cy, "say hello")
    assert_equal "Cy says, 'hello'", bram.heard.last
    assert_equal "A very tall, red-haired woman says, 'hello'", dee.heard.last
    act(cy, "emote stretches.")
    assert_equal "A very tall, red-haired woman stretches.", dee.heard.last
  end

  def test_people_are_targeted_by_what_you_see_not_by_names_you_never_learned
    intro_boot
    cy
    out = act(bram, "look cy")
    assert_match(/don't see/, out, "her real name means nothing to a stranger")
    out = act(bram, "look red-haired")
    assert_match(/very tall, red-haired woman/, out)
    out = act(bram, "look woman")
    assert_match(/red-haired woman/, out)
    @a.introduce(cy, [bram], as: "Vex")
    assert_match(/\AVex/, act(bram, "look vex"))
    assert_match(/don't see/, act(bram, "look cy"), "an alias doesn't reveal the name either")
  end

  def test_npcs_follow_the_npc_names_policy
    intro_boot
    barber = @world.spawn("wardrobe:barber", into: room)
    merc = @world.spawn("wardrobe:mercenary", into: room)
    assert_equal "Mirela the barber", name_of(barber, bram), "her prototype says she is known"
    assert_equal "a tall, silver-haired man", name_of(merc, bram), "his says he isn't"
  end

  def test_who_respects_the_policy
    aboot(policy: "recognition: :introductions, who_names: false")
    assert_equal false, @a.policy("who_names")
  end

  # -- disguises ---------------------------------------------------------------------------------------

  def test_a_mask_hides_who_you_are_and_reveals_nothing_when_detection_fails
    aboot
    @a.introduce(cy, [bram]) rescue nil
    away = @world.room("wardrobe:barbershop")
    @world.move_actor(cy, away)
    wear(cy, "wardrobe:iron_mask")
    @world.move_actor(cy, room)
    assert @a.disguised?(cy)
    refute_includes name_of(cy, bram), "Cy", "even in names mode, a masked stranger is a stranger"
    assert_match(/masked/, name_of(cy, bram))
    text = see(cy, bram)
    refute_includes text, "Cy"
    events = []
    @engine.events.subscribe(:disguise_detected, owner: :t) { |e| events << e }
    @a.rng = Dice.new(0.99)
    out = act(bram, "recognize masked")
    assert_equal "You don't recognise them.", out
    refute_includes out, "Cy"
    assert_empty events
    assert_match(/give it \d+ more second/, act(bram, "recognize masked"), "a cooldown before trying again")
  end

  def test_seeing_through_a_disguise
    aboot
    @world.move_actor(cy, @world.room("wardrobe:barbershop"))
    wear(cy, "wardrobe:iron_mask")
    @world.move_actor(cy, room)
    set_stat(bram, :perception, 100) # (0.1 + (100 - 40) / 200 = 0.4)
    @a.rng = Dice.new(0.0)
    events = []
    @engine.events.subscribe(:disguise_detected, owner: :t) { |e| events << e[:how] }
    assert_equal "Cy", name_of(cy, bram), "the passive check succeeds"
    assert_includes see(cy, bram), "disguised, but you see through it"
    assert_equal ["noticed"], events
    @a.rng = Dice.new(0.99)
    assert_equal "Cy", name_of(cy, bram), "remembered: no new roll"
    assert_equal ["noticed"], events
  end

  def test_watching_someone_put_on_a_mask_means_you_know_who_it_is
    aboot
    bram
    wear(cy, "wardrobe:iron_mask")
    assert_equal "Cy", name_of(cy, bram), "he saw her put it on"
    dee_late = person("Late", "wardrobe:barbershop")
    @world.move_actor(dee_late, room)
    refute_equal "Cy", name_of(cy, dee_late)
  end

  def test_senses_beat_some_disguises
    aboot
    @world.move_actor(cy, @world.room("wardrobe:barbershop"))
    wear(cy, "wardrobe:iron_mask")
    @world.move_actor(cy, room)
    bram.set_flag("sense_scent")
    assert_equal "Cy", name_of(cy, bram), "the mask is defeated by scent"
    refute_equal "Cy", name_of(cy, dee)
  end

  def test_applied_disguises_need_their_kit_and_can_choose_attributes
    aboot
    e = assert_raises(ValidationError) { @a.apply_disguise(cy, "makeup") }
    assert_match(/disguise kit/, e.message)
    @world.spawn("wardrobe:disguise_kit", into: cy)
    @a.apply_disguise(cy, "makeup")
    assert @a.disguised?(cy)
    @a.apply_disguise(cy, "wig", as: { "hair_color" => "blond" })
    assert_equal "blond", @a.cached_look(cy).attrs["hair_color"]
    assert_equal "red", @a.base_attrs(cy)["hair_color"], "the character underneath is unchanged"
    assert_raises(ValidationError) { @a.apply_disguise(cy, "wig", as: { "eye_color" => "blue" }) }
    @a.remove_disguise(cy)
    refute @a.disguised?(cy)
    assert_equal "red", @a.cached_look(cy).attrs["hair_color"]
    e = assert_raises(ValidationError) { @a.apply_disguise(cy, "illusion") }
    assert_match(/glamour_caster|needs/, e.message)
  end

  def test_illusions_fall_to_truesight_and_expire
    aboot
    cy.set_flag("glamour_caster")
    @world.move_actor(cy, @world.room("wardrobe:barbershop"))
    @a.apply_disguise(cy, "illusion")
    @world.move_actor(cy, room)
    refute_equal "Cy", name_of(cy, bram)
    dee.set_flag("sense_truesight")
    assert_equal "Cy", name_of(cy, dee)
    removed = []
    @engine.events.subscribe(:disguise_removed, owner: :t) { |e| removed << e[:reason] }
    @rpg.clock = -> { 1_800_000_000.0 + 2000 }
    refute @a.disguised?(cy), "expired"
    assert_equal [:expired], removed
  end

  def test_a_closed_helmet_hides_the_face_like_a_disguise
    aboot
    @world.move_actor(cy, @world.room("wardrobe:barbershop"))
    wear(cy, "wardrobe:great_helm")
    @world.move_actor(cy, room)
    p = @a.persona(cy)
    assert_equal "cover", p.kind
    refute_equal "Cy", name_of(cy, bram)
  end

  def test_introducing_yourself_masked_teaches_the_mask_not_you
    intro_boot
    @world.move_actor(cy, @world.room("wardrobe:barbershop"))
    wear(cy, "wardrobe:iron_mask")
    @world.move_actor(cy, room)
    @a.introduce(cy, [bram], as: "the Crow")
    assert_equal "the Crow", name_of(cy, bram)
    @g.unequip(cy, cy.items.find { |i| i.proto_id == "wardrobe:iron_mask" })
    assert_equal "a very tall, red-haired woman", name_of(cy, bram), "unmasked, she is a stranger to him"
  end

  # -- transformations ------------------------------------------------------------------------------

  def test_transformations_overlay_stack_conflict_and_expire
    aboot
    applied = []
    removed = []
    @engine.events.subscribe(:transformation_applied, owner: :t) { |e| applied << e[:transformation] }
    @engine.events.subscribe(:transformation_removed, owner: :t) { |e| removed << [e[:transformation], e[:reason]] }
    @a.transform(cy, "vampire")
    assert_equal "deathly pale", @a.cached_look(cy).attrs["complexion"]
    assert_includes see(cy, bram), "eyes gleam faintly red"
    assert_raises(ValidationError) { @a.transform(cy, "demonic") } # (same group, refuse)
    @a.transform(cy, "mutation")
    @a.transform(cy, "werewolf")
    look = @a.cached_look(cy)
    assert_equal "wolf", look.template["id"], "the shape's template"
    assert_match(/great grey wolf/, @a.short(cy))
    assert_equal "unrecognizable", look.recognition
    refute_equal "Cy", name_of(cy, bram), "a wolf is not recognisably Cy"
    @a.transform(cy, "polymorph_toad")
    assert_equal [["werewolf", :replaced]], removed, "same group, replace"
    assert_match(/toad/, @a.short(cy))
    @rpg.clock = -> { 1_800_000_000.0 + 100 }
    @a.cached_look(cy)
    assert_includes removed, ["polymorph_toad", :expired]
    assert_equal "deathly pale", @a.cached_look(cy).attrs["complexion"], "restored to what was underneath (still a vampire)"
    @a.untransform(cy, "vampire")
    assert_nil @a.cached_look(cy).attrs["complexion"]
    assert_equal %w[vampire mutation werewolf polymorph_toad], applied
    assert_equal "red", @a.base_attrs(cy)["hair_color"], "never touched"
  end

  def test_transformations_change_senses
    aboot
    @world.room("wardrobe:dressing").set_flag("dark")
    assert_equal :none, @a.perception(bram, cy)
    @a.transform(bram, "vampire")
    assert_equal :full, @a.perception(bram, cy), "a vampire sees in the dark"
  end

  def test_scheduled_expiry_tells_the_entity
    aboot
    @a.transform(cy, "werewolf", duration: 5)
    @rpg.clock = -> { 1_800_000_000.0 + 10 }
    @engine.scheduler.instance_variable_set(:@clock, -> { 1_000_000.0 }) rescue nil
    @a.live_list(cy, "tf")
    assert_includes cy.heard.join("\n"), "You shudder back into your own shape."
  end

  # -- modifications ----------------------------------------------------------------------------------

  def test_modifications_from_many_sources
    aboot
    @a.modify(cy, "scar", source: "quest", mark_part: "left_cheek")
    assert_equal 1, Array(@a.base_attrs(cy)["scars"]).size
    assert_includes see(cy, bram), "A jagged scar runs across her left cheek."
    e = assert_raises(ValidationError) { @a.modify(cy, "scar", source: "service") }
    assert_match(/can't be done that way/, e.message)
    @a.modify(cy, "magical_alteration", source: "ability")
    assert_equal "youthful", @a.cached_look(cy).attrs["apparent_age"]
    @rpg.clock = -> { 1_800_000_000.0 + 4000 }
    assert_nil @a.cached_look(cy).attrs["apparent_age"], "temporary: worn off"
    @a.modify(cy, "prosthetic_hand", source: "admin")
    assert_includes see(cy, bram), "mechanical prosthetic"
    @a.modify(cy, "corruption", source: "quest")
    assert_equal %w[demonic], @a.transformations(cy).map { |_, d| d.id }
  end

  # -- commands -----------------------------------------------------------------------------------------

  def test_introduction_commands
    intro_boot
    bram
    dee
    out = act(cy, "introduce self as Vex to red")
    assert_match(/don't see/, out, "she can't target herself by her looks")
    out = act(cy, "introduce self as Vex to black-haired")
    assert_match(/introduce yourself to Bram\b|introduce yourself to a .*man as Vex/, out)
    assert_equal "Vex", name_of(cy, bram)
    assert_match(/introduces themselves as Vex/, bram.heard.last)
    act(cy, "introduce self")
    assert_equal "Cy", name_of(cy, dee), "everyone here"
    assert_match(/remember them as Tall Girl/, act(bram, "remember cy as Tall Girl")) # (she introduced herself to all as Cy)
    assert_match(/Tall Girl/, act(bram, "identities"))
    assert_match(/You forget Tall Girl/, act(bram, "forget tall girl"))
    assert_match(/don't know anyone/, act(bram, "identities"))
  end

  def test_names_mode_refuses_pointless_introductions
    aboot
    bram
    assert_match(/already goes by their names/, act(cy, "introduce self"))
  end

  def test_appearance_and_describe_commands
    aboot
    c = person("Eve")
    out = act(c, "appearance set hair silver")
    assert_match(/Your hair colour: silver/, out)
    assert_match(/Choices: black, brown/, act(c, "appearance options hair_color"))
    assert_match(/Others see/, act(c, "appearance"))
    act(c, "appearance done")
    assert_match(/settled when you were made/, act(c, "appearance set hair_length long"))
    assert_match(/Description set/, act(c, "describe A woman of few words."))
    assert_match(/A woman of few words/, act(c, "describe self"))
    assert_match(/As others see you/, act(c, "visible"))
    coat = wear(c, "wardrobe:black_coat")
    wear(c, "wardrobe:sheathed_dagger")
    act(c, "appearance close coat")
    assert_match(/Hidden from view: a sheathed dagger/, act(c, "visible"))
    assert @a.closed?(coat, @a.item_look(coat))
    assert_match(/Visible equipment:.*<outerwear>\s+a weathered black coat/m, act(bram, "inspect eve"))
    refute_match(/dagger/, act(bram, "inspect eve"))
  end

  def test_disguise_commands
    aboot
    bram
    @world.spawn("wardrobe:disguise_kit", into: cy)
    assert_match(/You could use: .*theatrical makeup/, act(cy, "disguise"))
    assert_match(/You put on your theatrical makeup/, act(cy, "disguise makeup"))
    assert_match(/Cy changes how she looks/, bram.heard.last, "named as she was before")
    assert_equal "Cy", name_of(cy, bram), "and he watched: he knows"
    assert_match(/You take off your theatrical makeup/, act(cy, "undisguise"))
    assert_match(/aren't disguised/, act(cy, "undisguise"))
  end

  def test_services_cost_money_through_the_economy
    aboot(APACKS[0..-2] + %w[vehicles economy appearance])
    shop = @world.room("wardrobe:barbershop")
    @world.spawn("wardrobe:barber", into: shop)
    c = person("Eve", "wardrobe:barbershop", attrs: { "presentation" => "woman", "hair_length" => "long" })
    assert_match(/Haircut .* from Mirela/, act(c, "appearance services"))
    assert_match(/crowns|money|have/, act(c, "appearance order haircut cropped"), "no money yet")
    assert_equal "long", @a.base_attrs(c)["hair_length"]
    @engine.economy.issue(to: c, cur: "crowns", amount: 50, source: "test")
    act(c, "appearance order haircut cropped")
    assert_equal "cropped", @a.base_attrs(c)["hair_length"]
    assert_equal 45, c.balance("crowns")
    act(c, "appearance order tattoo a coiled serpent on left_arm")
    assert_equal [{ "text" => "a coiled serpent", "part" => "left_arm" }], @a.base_attrs(c)["tattoos"]
    assert_equal 5, c.balance("crowns")
  end

  def test_staff_commands_are_audited_and_permissioned
    aboot
    staff = person("Sol")
    cy
    bram
    out = act(staff, "appearance for cy set hair_color blue", role: "player")
    assert_match(/not permitted/, out)
    out = act(staff, "appearance for cy set hair_color blue", role: "admin")
    assert_match(/Cy's hair colour: blue/, out)
    out = act(staff, "appearance for cy transform werewolf 30", role: "admin")
    assert_match(/transformed/, out)
    assert_match(/As Bram sees Cy/, act(staff, "appearance preview cy as bram", role: "builder"))
    merc = @world.spawn("wardrobe:mercenary", into: room)
    # (0.27.1: an NPC's looks are its area's builders', as in every staff command)
    assert_match(/don't build the area/, act(staff, "appearance for varek describe A hard man.", role: "builder"))
    room.area.builders << "Sol"
    assert_match(/set/, act(staff, "appearance for varek describe A hard man.", role: "builder"))
    vareks = room.actors.select { |x| x.name == "Varek" }
    assert_includes vareks, merc
    assert(vareks.any? { |x| @a.data_of(x)["d"] == "A hard man." }, "the first Varek here")
  end

  # -- GMCP -----------------------------------------------------------------------------------------------

  def test_gmcp_shows_only_what_the_player_can_see
    intro_boot
    @world.move_actor(cy, @world.room("wardrobe:barbershop"))
    wear(cy, "wardrobe:iron_mask")
    coat = wear(cy, "wardrobe:black_coat")
    wear(cy, "wardrobe:sheathed_dagger")
    @a.set_item_look(coat, "closed", true)
    @world.move_actor(cy, room)
    invis = person("Ghost")
    invis.set_flag("invisible")
    occ = @a.occupants_payload(bram)
    json = JSON.generate(occ)
    refute_includes json, cy.id, "no internal ids"
    refute_includes json, "Cy", "no undiscovered identity"
    refute_includes json, "Ghost", "no invisible people"
    assert_equal room.actors.count { |x| !x.equal?(bram) && !x.equal?(invis) }, occ.size
    look = @a.look_payload(bram, cy, @a.describe(cy, bram))
    lj = JSON.generate(look)
    refute_includes lj, "dagger", "no hidden equipment"
    refute_includes lj, cy.id
    refute_includes lj, "Cy"
    refute_includes lj, "disguise", "nothing about the disguise as such (the mask itself is visible equipment)"
    refute_includes lj, "She ", "the figure's pronoun gives nothing away"
    assert_equal @a.gmcp_ref(bram, cy), look["ref"]
    refute_equal @a.gmcp_ref(dee, cy), @a.gmcp_ref(bram, cy), "refs differ per observer"
    @g.unequip(cy, cy.items.find { |i| i.proto_id == "wardrobe:iron_mask" })
    refute_equal look["ref"], @a.gmcp_ref(bram, cy), "and per persona: the mask's ref is not hers"
  end

  def test_gmcp_messages_naming_people_are_resolved_per_reader
    intro_boot
    cy
    act(bram, "say hi")
    sess = AppearanceSupport::FakeSession.new(dee, "player", @a)
    sess.gmcp("Comm.Channel.Text", { "talker" => bram.pn, "text" => "#{bram.pn} says, 'hi'" })
    assert_equal({ "talker" => "A black-haired man", "text" => "A black-haired man says, 'hi'" }, sess.gmcps.last[1])
  end

  # -- events and transactions ---------------------------------------------------------------------------

  def test_identity_events
    intro_boot
    seen = []
    %i[identity_introduced identity_recognized identity_forgotten].each { |ev| @engine.events.subscribe(ev, owner: :t) { |e| seen << ev } }
    @a.introduce(cy, [bram])
    @a.remember(dee, cy, "Red")
    @a.forget(dee, "red")
    assert_equal %i[identity_introduced identity_recognized identity_forgotten], seen
  end

  def test_a_disguise_applied_in_a_failed_unit_is_undone_and_unannounced
    aboot(APACKS[0..-2] + %w[vehicles economy appearance])
    heard = []
    @engine.events.subscribe(:disguise_applied, owner: :t, transactional: true) { |e| heard << e }
    @world.spawn("wardrobe:disguise_kit", into: cy)
    assert_raises(RuntimeError) do
      @engine.economy.atomic do
        @a.apply_disguise(cy, "makeup")
        raise "boom"
      end
    end
    refute @a.disguised?(cy)
    assert_empty heard
  end
end

# Pilots and their vehicles are separate entities with separate looks.
class TestAppearanceVehicles < Minitest::Test
  include VehicleSupport

  def setup
    super
    @t = 0.0
  end

  def app = @engine.appearance

  def test_pilot_and_mech_have_separate_appearances
    vboot(%w[appearance])
    a = app
    pilot = vchar("Aria", "mechbay")
    a.set_attributes(pilot, pilot, { "presentation" => "woman", "hair_color" => "red", "height" => 210, "build" => "muscular" }, role: "admin")
    mech = vspawn("war_mech", "mechbay")
    a.set_template(mech, "mech")
    a.set_attributes(pilot, mech, { "paint_finish" => "scorched", "color_scheme" => "olive-drab", "insignia" => "a white wolf's head" }, role: "admin")
    assert_equal "scorched olive-drab mech", a.short(mech)
    before = a.short(pilot)
    @v.board(pilot, mech, want: "control")
    assert_equal before, a.short(pilot), "the pilot doesn't change"
    assert_equal "scorched olive-drab mech", a.short(mech), "and the mech doesn't take her looks"
    assert_equal({}, a.data_of(mech)["a"].select { |k, _| %w[hair_color build height].include?(k) })
    watcher = vchar("Bo", "mechbay")
    a.set_attributes(watcher, watcher, { "presentation" => "man" }, role: "admin")
    assert_equal :none, a.perception(watcher, pilot), "a mech's cockpit is sealed"
    text = ANSI.strip(a.describe(mech, watcher))
    assert_includes text, "Its flanks bear a white wolf's head."
    refute_includes text, "Aria"
    refute_includes text, "red"
    watcher.set_flag("sense_thermal")
    assert_equal :full, a.perception(watcher, pilot), "thermal sight sees into enclosed vehicles"
  end

  def test_open_mounts_show_their_riders
    vboot(%w[appearance])
    a = app
    rider = vchar("Aria", "paddock")
    a.set_attributes(rider, rider, { "presentation" => "woman", "hair_color" => "red" }, role: "admin")
    horse = vspawn("horse", "paddock", owner: rider)
    a.set_template(horse, "horse")
    a.set_attributes(rider, horse, { "coat_color" => "dappled", "size" => "large" }, role: "admin")
    assert_equal "large, dappled horse", a.short(horse)
    @v.board(rider, horse)
    watcher = vchar("Bo", "paddock")
    assert_equal :full, a.perception(watcher, rider)
    text = ANSI.strip(a.describe(horse, watcher))
    assert_includes text, "Aria is riding it.", "names mode: she is named"
  end
end
