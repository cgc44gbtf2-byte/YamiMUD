# frozen_string_literal: true

require "test_helper"
require_relative "../effects_support"

# Universal appearance effects (0.25.0): effects of characters, NPCs,
# companions, mounts, vehicles and mechs themselves, through the one
# framework equipment effects use. Roles, sources (species, prototypes,
# transformations, props, scores, conditions), attachment points,
# intensity, states, movement and action flourishes, observers, disguises,
# ownership and customization, events and rollback, persistence.
class TestEffectsEntities < Minitest::Test
  include EffectsSupport

  def horse(evolution = 2, owner: nil)
    h = spawn("motorpool:horse")
    @vs.prepare(h)
    @vs.set_owner(h, owner) if owner
    h["evolution"] = evolution
    h
  end

  def wolf(owner = nil, bond: 60, stage: "shadow")
    w = spawn("effects:shadow_wolf")
    w["bond"] = bond
    w["stage"] = stage
    w["owner"] = owner.id if owner
    w
  end

  def mech
    m = spawn("motorpool:war_mech")
    m
  end

  # -- definitions -----------------------------------------------------------------------------------

  def test_new_fields_validate
    fxboot
    assert_empty @a.defs.problems
    fx = Appearance::Effects
    bad = {
      { "intensity_from" => { "from" => "moon", "steps" => [1] } } => /intensity_from.from/,
      { "intensity_from" => { "from" => "score", "steps" => [5, 2] } } => /rise/,
      { "stages" => { "11" => { "text" => "x" } } } => /1 to 10/,
      { "stages" => { "2" => { "smell" => "x" } } } => /unknown fields/,
      { "stages" => { "2" => { "text" => "{send:x}" } } } => /send/,
      { "actions" => { "cast" => "\e[1m" } } => /control/,
      { "visibility" => "observer" } => /observers/,
      { "when" => { "motion" => %w[flying], "evolution" => 3 } } => /unknown condition/,
      { "scope" => "entity", "visibility" => "exposed" } => /needs something to cover/
    }
    bad.each { |d, why| assert_match why, assert_raises(ValidationError, d.inspect) { fx.check_effect!("x", d, nil) }.message, d.inspect }
    fx.check_effect!("x", { "scope" => "entity", "visibility" => "exposed", "attach" => %w[arms] }, nil) # (an entity effect on a point can be covered)
    assert_match(/not both/, assert_raises(ValidationError) { fx.check_score!({ "entities" => %w[mount], "applies" => %w[weapon], "thresholds" => { "1" => [] } }, nil) }.message)
    assert_match(/unknown fields/, assert_raises(ValidationError) { fx.check_score!({ "entities" => %w[mount], "points" => { "tracks" => {} }, "thresholds" => { "1" => [] } }, nil) }.message)
  end

  # -- roles and sources ------------------------------------------------------------------------------

  def test_roles_come_from_what_an_entity_is
    fxboot
    assert_equal %w[character], @a.entity_roles(hero)
    assert_equal %w[npc], @a.entity_roles(spawn("armory:bandit"))
    assert_equal %w[mount riding_animal], @a.entity_roles(horse).sort
    assert_equal %w[companion npc], @a.entity_roles(wolf).sort
    assert_equal %w[mech vehicle], @a.entity_roles(mech).sort
    assert_includes @a.entity_roles(spawn("forgehall:master_smith")), "npc"
    assert_includes @a.entity_roles(Item.new(id: "i-statue", name: "a statue")), "object", "an item that isn't equipment"
  end

  def test_sources_species_transformation_props_scores_and_own
    fxboot
    a = hero
    @a.transform(a, :vampire)
    x = @a.wearer_effects(a).find { |e| e.id == "crimson_eyes" }
    assert_equal ["transformation:vampire"], x.sources
    assert_equal "eyes", x.part, "her template's eye colour sits on the eyes"
    w = wolf
    assert_equal %w[auto], @a.wearer_effects(w).find { |e| e.id == "drifting_shadows" }.sources
    w["stage"] = "pup"
    refute_includes own_ids(w), "drifting_shadows", "its stage (its own prop) turns it off"
    h = horse(1)
    refute_includes own_ids(h), "flaming_hooves", "evolution 1: 10 points, under 20"
    h["evolution"] = 2
    assert_equal ["score:mount_glory"], @a.wearer_effects(h).find { |e| e.id == "flaming_hooves" }.sources
    b = spawn("armory:bandit")
    @a.apply_entity_effect(b, :radiant_halo) rescue nil
    refute_includes own_ids(b), "radiant_halo", "a character's effect doesn't suit an NPC"
    assert_raises(ValidationError) { @a.apply_entity_effect(b, :radiant_halo) }
    @a.apply_entity_effect(a, :radiant_halo)
    assert_includes own_ids(a), "radiant_halo"
    @a.remove_entity_effect(a, :crimson_eyes)
    refute_includes own_ids(a), "crimson_eyes", "switched off on her alone, though the transformation gives it"
    other = hero("Cy")
    @a.transform(other, :vampire)
    assert_includes own_ids(other), "crimson_eyes"
  end

  def test_independent_owner_companion_rider_mount_pilot_vehicle
    fxboot
    a = hero
    w = wolf(a)
    h = horse(2, owner: a)
    m = mech
    @vs.set_owner(m, a)
    @a.apply_entity_effect(a, :radiant_halo)
    @vs.power_on(m)
    @vs.board(a, h)
    assert_equal %w[radiant_halo], own_ids(a), "the rider's own"
    assert_equal %w[flaming_hooves], own_ids(h), "the mount's own"
    assert_equal %w[drifting_shadows], own_ids(w), "the companion's own"
    assert_equal %w[reactor_conduits], own_ids(m), "the mech's own"
    @vs.leave(a)
    @vs.board(a, m)
    assert_equal %w[radiant_halo], own_ids(a)
    assert_equal %w[reactor_conduits], own_ids(m), "the pilot adds nothing to the mech"
    b = hero("Bram", "man")
    refute_match(/halo/, plain(@a.describe(m, b)))
  end

  # -- attachment points ------------------------------------------------------------------------------

  def test_attachment_relocates_hides_damages_and_conceals
    fxboot
    a = hero
    b = hero("Bram", "man")
    @a.transform(a, :vampire)
    assert_match(/A dull crimson light burns in her eyes/, plain(@a.describe(a, b)))
    mask = wear(a, "wardrobe:iron_mask")
    assert_includes seen_ids(a, b), "crimson_eyes", "an iron mask covers the face, not the eyes"
    @g.unequip(a, mask)
    mask = wear(a, "wardrobe:great_helm")
    refute_includes seen_ids(a, b), "crimson_eyes", "covered: when_covered hide"
    assert_includes seen_ids(a, a), "crimson_eyes", "she knows"
    @g.unequip(a, mask)
    h = horse(2)
    @a.fx_moved(h)
    assert_equal "feet", @a.wearer_effects(h).find { |e| e.id == "flaming_hooves" }.part
    h.combat_data["lost"] = %w[legs] # (legs, and the feet they cover)
    @a.bump(h)
    refute_includes own_ids(h), "flaming_hooves", "no point left: hidden (when_missing hide)"
    h.combat_data["lost"] = []
    m = mech
    @vs.power_on(m)
    m.combat_data["disabled"] = %w[reactor]
    x = @a.wearer_effects(m).find { |e| e.id == "reactor_conduits" }
    assert_equal :damaged, x.part_state
    assert_match(/Sparks spit from its damaged reactor/, plain(@a.describe(m, b)))
    m.combat_data["disabled"] = []
    assert_match(/energy pulses through the conduits around its reactor/i, plain(@a.describe(m, b)))
  end

  # -- intensity and stages ---------------------------------------------------------------------------

  def test_intensity_from_props_and_scores_and_customization
    fxboot
    a = hero
    b = hero("Bram", "man")
    w = wolf(a, bond: 20)
    assert_equal 1, @a.wearer_effects(w).find { |e| e.id == "drifting_shadows" }.intensity
    assert_match(/Faint violet shadows drift/, plain(@a.describe(w, b)))
    w["bond"] = 60
    assert_equal 2, @a.wearer_effects(w).find { |e| e.id == "drifting_shadows" }.intensity
    assert_match(/Violet shadows drift from its coat with every movement/, plain(@a.describe(w, b)))
    w["bond"] = 95
    assert_match(/Thick violet shadow pours from it/, plain(@a.describe(w, b)))
    h = horse(4) # (40 points: intensity 2)
    @a.fx_moved(h)
    assert_equal 2, @a.wearer_effects(h).find { |e| e.id == "flaming_hooves" }.intensity
    h["evolution"] = 6
    assert_match(/Roaring crimson fire wraps their feet/, plain(@a.describe(h, b)))
    pay = @a.look_payload(b, h, "x")["effects"].find { |x| x["name"] == "Flaming hooves" }
    assert_equal 3, pay["intensity"]
    assert_equal "feet", pay["part"]
    assert_equal "self", pay["on"]
    @a.fx_check(a)
    @a.unlock_effect(a, :radiant_halo)
    @a.select_entity_effect(a, a, :radiant_halo)
    @a.customize_effect(a, a, :radiant_halo, intensity: 3)
    assert_match(/A blazing gold halo crowns her/, plain(@a.describe(a, b)))
    assert_raises(ValidationError) { @a.customize_effect(a, a, :radiant_halo, intensity: 9) }
  end

  # -- states -----------------------------------------------------------------------------------------

  def test_mount_states_choose_what_shows
    pack("fxstates", <<~RUBY)
      appearance_effect :saddle_sparks, scope: :entity, auto: true, entities: %w[mount], states: %w[mounted],
                                        text: "Sparks drift from {his} saddle."
    RUBY
    fxboot(%w[fxstates])
    b = hero("Bram", "man")
    h = horse(2)
    refute_includes seen_ids(h, b), "flaming_hooves", "standing idle: only while moving or fighting"
    @a.fx_moved(h)
    assert_includes @a.entity_states(h), "moving"
    assert_includes @a.entity_states(h), "unmounted", "asked about by a definition, so worked out"
    refute_includes @a.entity_states(h), "injured", "nothing asks: not worked out"
    assert_match(/Crimson flames dance around their feet/, plain(@a.describe(h, b)))
    @vs.set_movement_mode(h, "galloping")
    assert_includes @a.entity_states(h), "running"
    assert_match(/fire streams from their feet at every stride/, plain(@a.describe(h, b)), "its galloping text")
    @t += 20
    refute_includes seen_ids(h, b), "flaming_hooves", "idle again after the motion window"
    a = hero
    @vs.set_owner(h, a)
    @vs.board(a, h)
    assert_includes @a.entity_states(h), "mounted"
    assert_match(/Sparks drift from their saddle/, plain(@a.describe(h, b)), "a ridden mount's own")
  end

  def test_movement_trails_are_per_observer_and_rate_limited
    fxboot
    a = hero
    b = hero("Bram", "man")
    c = hero("Cy", "man")
    w = wolf(a)
    hall = @world.room("wardrobe:barbershop")
    [b, c].each { |x| @world.move_actor(x, hall, silent: true) }
    c.set_flag("blind")
    @world.move_actor(w, hall, direction: "east")
    assert(b.heard.any? { |l| l.match?(/arrives from the west, trailing wisps of violet shadow\./) }, b.heard.inspect)
    refute(c.heard.any? { |l| l.include?("wisps") }, "the blind don't see the trail")
    @world.move_actor(w, room, direction: "west")
    @world.move_actor(w, hall, direction: "east")
    assert_equal 1, b.heard.count { |l| l.include?("wisps") }, "rate-limited"
    @t += 30
    @world.move_actor(w, room, direction: "west")
    @world.move_actor(w, hall, direction: "east")
    assert_equal 2, b.heard.count { |l| l.include?("wisps") }
    assert_nil @world.find("trail"), "nothing is left in the world"
  end

  def test_action_and_summon_lines
    fxboot
    a = hero
    b = hero("Bram", "man")
    w = wolf(a)
    @engine.events.publish(:entity_summoned, entity: w)
    assert(b.heard.any? { |l| l.include?("Violet shadows gather and take shape.") }, b.heard.inspect)
    assert_includes @a.entity_states(w), "summoned"
    @engine.events.publish(:entity_summoned, entity: w)
    assert_equal 1, b.heard.count { |l| l.include?("gather and take shape") }, "rate-limited"
    m = mech
    @vs.power_on(m)
    assert(b.heard.any? { |l| l.include?("Azure light floods its conduits as the reactor wakes.") }, b.heard.inspect)
  end

  # -- observers --------------------------------------------------------------------------------------

  def test_observer_specific_disguise_vague_and_dark
    fxboot
    a = hero
    b = hero("Bram", "man")
    a.set_flag("bound_spirit")
    refute_includes seen_ids(a, b), "spirit_tether"
    refute_match(/thread of pale light/, plain(@a.describe(a, b)))
    b.set_flag("spirit_sight")
    assert_includes seen_ids(a, b), "spirit_tether", "only for observers who meet its conditions"
    assert_match(/thread of pale light/, plain(@a.describe(a, b)), "his cached description follows what he can now see")
    @a.transform(a, :vampire)
    assert_includes seen_ids(a, b), "crimson_eyes"
    @a.instance_variable_set(:@light_memo, {})
    @engine.environment.stub(:light, 30) do
      assert_match(/Two points of red light hang in the dark/, plain(@a.describe(a, b)), "vague: the vague text")
    end
    @a.instance_variable_set(:@light_memo, {})
    room.set_flag("dark")
    assert_empty @a.visible_effects(a, b)
    assert_nil @a.look_payload(b, a, "x")
    room.clear_flag("dark")
    hall = @world.room("wardrobe:barbershop")
    @world.move_actor(b, hall, silent: true) # (not watching her put it on)
    @a.apply_disguise(a, "illusion", force: true)
    @world.move_actor(b, room, silent: true)
    assert @a.disguised?(a)
    refute_nil @a.persona_for(b, a).instance, "he is taken in"
    refute_includes seen_ids(a, b), "crimson_eyes", "a disguise isn't given away by her own effects"
    refute_match(/crimson/, @a.look_payload(b, a, "x").to_s)
    assert_includes seen_ids(a, a), "crimson_eyes"
  end

  def test_gmcp_scores_only_for_owners
    fxboot
    a = hero
    b = hero("Bram", "man")
    h = horse(3, owner: a)
    assert_equal({ "mount_glory" => { "points" => 30.0, "thresholds" => ["20"] } }, @a.look_payload(a, h, "x")["effect_scores"])
    assert_nil @a.look_payload(b, h, "x")["effect_scores"], "not someone else's"
  end

  # -- customization and ownership --------------------------------------------------------------------

  def test_customizing_owned_entities_and_permissions
    fxboot
    a = hero
    b = hero("Bram", "man")
    w = wolf(a)
    @a.customize_effect(a, w, :drifting_shadows, colors: %w[emerald])
    assert_match(/emerald shadows drift/i, plain(@a.describe(w, b)))
    assert_match(/isn't yours/, assert_raises(ValidationError) { @a.customize_effect(b, w, :drifting_shadows, colors: %w[gold]) }.message)
    assert_match(/isn't yours/, assert_raises(ValidationError) { @a.set_hidden(b, :drifting_shadows, true, item: w) }.message)
    @a.set_hidden(a, :drifting_shadows, true, item: w)
    refute_includes seen_ids(w, b), "drifting_shadows"
    assert_includes seen_ids(w, a), "drifting_shadows", "an owner sees what they hid"
    out = plain(act(a, "effects inspect wolf"))
    assert_match(/Drifting shadows/, out)
    assert_match(/Nothing you can make out|shadow/i, plain(act(b, "effects inspect wolf")))
    assert_match(/isn't yours/, plain(act(b, "effects customize wolf drifting shadows color gold")))
    assert_match(/changed/, plain(act(a, "effects customize wolf drifting shadows color violet")))
  end

  def test_unlocks_by_condition_and_selection
    fxboot
    a = hero
    @a.fx_check(a)
    seen = watch(:appearance_effect_unlocked, :equipment_effect_unlocked)
    a.set_flag("blessed")
    @a.fx_check(a)
    assert @a.fx_unlocked?(a, "radiant_halo")
    assert_equal 1, seen[:appearance_effect_unlocked].size
    assert_equal 1, seen[:equipment_effect_unlocked].size, "and as before"
    @a.fx_check(a)
    assert_equal 1, seen[:appearance_effect_unlocked].size, "once"
    assert_match(/You now show Radiant halo/, plain(act(a, "effects use radiant halo on self")))
    b = hero("Bram", "man")
    assert_match(/haven't unlocked/, plain(act(b, "effects use radiant halo on self")))
  end

  # -- events and transactions ------------------------------------------------------------------------

  def test_events_name_entity_and_source_and_rollback_publishes_nothing
    fxboot
    a = hero
    h = horse(1)
    [a, h].each { |e| @a.fx_check(e) }
    seen = watch(:appearance_effect_activated, :appearance_effect_deactivated, :appearance_score_changed, :appearance_threshold_reached,
                 :combined_appearance_effect_changed)
    @eco.atomic do
      @eco.atomic do
        @a.apply_entity_effect(a, :radiant_halo)
        h["evolution"] = 2
        @a.fx_check(h)
      end
      assert_empty seen[:appearance_effect_activated], "not before the outer unit commits"
    end
    act = seen[:appearance_effect_activated].map { |e| [e[:entity].name, e[:effect], e[:source]] }.sort
    assert_equal [["Aria", "radiant_halo", "entity"], ["a chestnut horse", "flaming_hooves", "score:mount_glory"]], act
    assert_equal ["20"], seen[:appearance_threshold_reached].map { |e| e[:threshold] }
    assert_nil seen[:appearance_threshold_reached].first[:item_id], "the entity's own score"
    assert_equal 2, seen[:combined_appearance_effect_changed].size
    assert_raises(RuntimeError) do
      @eco.atomic do
        @a.remove_entity_effect(a, :radiant_halo)
        @eco.atomic do
          @a.apply_wearer_effect(a, :potion_glow, duration: 30)
        end
        raise "undo"
      end
    end
    assert_empty seen[:appearance_effect_deactivated], "a failed unit announces nothing"
    assert_equal %w[radiant_halo], own_ids(a), "and its changes are undone, nested ones too"
    assert_empty @engine.scheduler.tasks_for(:appearance_fx)
  end

  # -- text modes, separation, persistence -------------------------------------------------------------

  def test_modes_and_mechanics
    fxboot
    a = hero
    b = hero("Bram", "man")
    w = wolf(a)
    @a.set_fx_mode(b, "text")
    refute_match(/\{bmagenta\}/, @a.describe(w, b))
    assert_match(/Violet shadows/, @a.describe(w, b), "colours named in words")
    @a.set_fx_mode(b, "off")
    refute_match(/drift/i, plain(@a.describe(w, b)))
    assert_includes own_ids(w), "drifting_shadows", "still in force"
    m = mech
    before = [@engine.environment.light(room), @rpg.value(m, :speed), @rpg.value(w, :strength)]
    @vs.power_on(m)
    after = [@engine.environment.light(room), @rpg.value(m, :speed), @rpg.value(w, :strength)]
    assert_equal before, after, "glowing conduits light nothing and move nothing"
  end

  def test_entity_state_persists_and_derived_effects_are_rebuilt
    fxboot
    a = hero
    w = wolf(a)
    @a.customize_effect(a, w, :drifting_shadows, colors: %w[emerald])
    @a.set_hidden(a, :drifting_shadows, true, item: w)
    @a.unlock_effect(w, :radiant_halo)
    id = w.id
    h = @world.find(id).appearance_data
    assert_equal %w[emerald], h.dig("fx", "custom", "drifting_shadows", "colors")
    refute h.to_s.include?("auto"), "derived sources are not saved"
    restart
    w2 = @world.find(id)
    assert_equal %w[emerald], w2.appearance_data.dig("fx", "custom", "drifting_shadows", "colors")
    assert_equal true, @a.wearer_effects(w2).find { |e| e.id == "drifting_shadows" }.hidden
    assert @a.fx_unlocked?(w2, "radiant_halo")
  end

  # -- room listings ------------------------------------------------------------------------------------

  def test_room_listing_shows_each_entitys_own
    fxboot
    a = hero
    b = hero("Bram", "man")
    @a.apply_entity_effect(a, :radiant_halo)
    h = horse(2, owner: a)
    m = mech
    @vs.power_on(m)
    @vs.board(a, h)
    @a.fx_moved(h)
    out = plain(act(b, "look"))
    assert_match(/Aria is here, riding a chestnut horse, a soft gold halo above her head\./, out)
    assert_match(/A war mech is here, its vents glowing azure\./, out)
  end

  # -- randomized ---------------------------------------------------------------------------------------

  # Transformations, props (stage, bond, evolution), flags, power, motion,
  # lost and restored parts, entity effects applied for good or a while,
  # hidden, customized, failed units and time, at random, across a
  # character, a companion, a mount and a mech. After every step: cached
  # = rebuilt for each; events add up (activations minus deactivations =
  # what is in force); what an observer sees is in force and never hidden
  # from them; one timer per thing with temporary effects.
  def test_random_entity_changes
    fxboot
    a = hero
    b = hero("Bram", "man")
    w = wolf(a)
    h = horse(1, owner: a)
    m = mech
    @vs.set_owner(m, a)
    all = [a, w, h, m]
    rng = Random.new((ENV["FX_SEED"] || 5).to_i)
    steps = (ENV["FX_STEPS"] || 200).to_i
    all.each { |e| @a.fx_check(e) }
    base = {}
    all.each { |e| @a.fx_snapshot(e)[0].each { |k, v| base[[e.id, k.start_with?("i:") ? k.split(":")[1] : nil, v]] = 1 } }
    net = Hash.new(0)
    @engine.events.subscribe(:appearance_effect_activated, owner: :t) { |e| net[[e[:entity].id, e[:item_id], e[:effect]]] += 1 }
    @engine.events.subscribe(:appearance_effect_deactivated, owner: :t) { |e| net[[e[:entity].id, e[:item_id], e[:effect]]] -= 1 }
    ents = %i[radiant_halo potion_glow drifting_shadows frost_steps spirit_tether]
    steps.times do |step|
      e = all.sample(random: rng)
      op = rng.rand(14)
      begin
        case op
        when 0 then @a.transform(e, %i[vampire werewolf mutation].sample(random: rng), duration: [nil, 4, 12].sample(random: rng)) if e.is_a?(Character)
        when 1 then @a.untransform(e, %w[vampire werewolf mutation].sample(random: rng))
        when 2 then w["stage"] = %w[pup shadow abyssal].sample(random: rng)
        when 3 then w["bond"] = rng.rand(100)
        when 4 then h["evolution"] = rng.rand(7)
        when 5 then f = %w[blessed frostbound bound_spirit].sample(random: rng)
                    e.flag?(f) ? e.clear_flag(f) : e.set_flag(f)
        when 6 then @vs.powered?(m) ? @vs.power_off(m) : @vs.power_on(m)
        when 7 then @a.fx_moved(e)
        when 8 then e.combat_data["lost"] = rng.rand(3).zero? ? %w[legs] : []
                    e.combat_data["disabled"] = rng.rand(3).zero? ? %w[reactor] : []
        when 9 then @a.apply_entity_effect(e, ents.sample(random: rng), duration: [nil, 3, 9].sample(random: rng))
        when 10 then @a.remove_entity_effect(e, ents.sample(random: rng))
        when 11 then @a.set_hidden(a, own_ids(e).sample(random: rng) || :radiant_halo, rng.rand(2).zero?, item: e)
        when 12
          @eco.atomic do
            @a.apply_entity_effect(e, ents.sample(random: rng), duration: 5)
            @a.transform(a, :werewolf)
            raise "undo"
          end
        when 13 then advance(rng.rand(8))
        end
      rescue ValidationError, RuntimeError
        nil
      end
      all.each { |x| @a.fx_check(x) }
      all.each do |x|
        list = @a.wearer_effects(x).map(&:key)
        assert_equal list.uniq, list, "step #{step}: no duplicates"
        x.instance_variable_set(:@fx_wearer, nil)
        assert_equal list.sort, @a.wearer_effects(x).map(&:key).sort, "step #{step} (op #{op}): cached = rebuilt for #{x.name}"
        cached = @a.describe(x, b)
        @a.instance_variable_get(:@cache).clear
        assert_equal @a.describe(x, b), cached, "step #{step} (op #{op}): Bram's cached description of #{x.name} is current"
        inforce = @a.wearer_effects(x)
        @a.visible_effects(x, b).each do |v, _|
          assert inforce.any? { |y| y.key == v.key }, "step #{step}: seen means in force"
          refute v.hidden, "step #{step}: Bram never sees a hidden effect of #{x.name}"
        end
      end
      now = {}
      all.each { |x| @a.fx_snapshot(x)[0].each { |k, v| now[[x.id, k.start_with?("i:") ? k.split(":")[1] : nil, v]] = 1 } }
      assert_equal now, base.merge(net) { |_, p1, p2| p1 + p2 }.reject { |_, n| n.zero? }, "step #{step} (op #{op}): events add up"
      timed = []
      @world.each_entity { |x| timed << x unless @a.fx_temps(x).empty? }
      assert_equal timed.size, @engine.scheduler.tasks_for(:appearance_fx).size, "step #{step}: one timer per timed thing"
    end
  end
end
