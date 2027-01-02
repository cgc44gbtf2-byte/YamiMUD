# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../environs_support"

# (1.1.5) What places are like and what they do: conditions and their
# inheritance, exposure in stages, protection, recovery, the switches; and
# that nothing at all happens where nothing is unusual.
class TestEnvironsExposure < Minitest::Test
  include EnvironsSupport

  # -- places -----------------------------------------------------------------------------------------------

  def test_without_the_pack_nothing_happens
    boot
    e = @engine.environs
    refute e.active?
    make("vale:void", attrs: { "map_layer" => "space", "gravity" => 0, "oxygen" => 0, "temperature" => -200 })
    a = walker("Aria", "vale:void")
    pump(60, step: 1)
    assert_equal 100.0, health(a)
    assert_nil @engine.commands.find("dive"), "no command that nobody can use"
    assert_match(/Huh|don't|unknown|not a command/i, type(a, "dive"))
    assert_empty e.tracks
    assert_equal [2.5, 1.0], e.figures(a, a.room, nil, a.room, 2.5, 1.0)
  end

  def test_values_come_down_from_the_type_the_air_the_space_the_area_and_the_room
    environs_boot(own: 'map_space :belt, name: "The Belt", layer: :space, env: { radiation: 7 }')
    a = area("vale")
    make("vale:one", attrs: { "map_layer" => "space" })
    x = @env.at(rm("vale:one"))
    assert_equal ["space", "space", 0, 0, 0, -150.0, 2], [x.type, x.medium, x["gravity"], x["pressure"], x["oxygen"], x["temperature"], x["radiation"]]
    make("vale:two", attrs: { "map_space" => "belt", "gravity" => 0.4 })
    y = @env.at(rm("vale:two"))
    assert_equal [0.4, 7, 0], [y["gravity"], y["radiation"], y["oxygen"]], "the room, its map space, its kind"
    a.replace_env({ "atmosphere" => "toxic", "temperature" => 30 })
    make("vale:three", attrs: { "temperature" => 5 })
    make("vale:four", attrs: { "toxicity" => 0 })
    geo!
    z = @env.at(rm("vale:three"))
    assert_equal [40, 5.0, 1], [z["toxicity"], z["temperature"], z["gravity"]]
    assert_equal "chlorine", z["composition"].keys.last
    assert_equal [0, 30.0], [@env.at(rm("vale:four"))["toxicity"], @env.at(rm("vale:four"))["temperature"]]
    # depth presses, unless the builder says otherwise
    make("vale:deep", attrs: { "map_layer" => "underwater", "water_depth" => 40, "temperature" => 9 })
    make("vale:dome", attrs: { "map_layer" => "underwater", "water_depth" => 40, "pressure" => 1 })
    geo!
    assert_equal [5.0, 1], [@env.at(rm("vale:deep"))["pressure"], @env.at(rm("vale:dome"))["pressure"]]
  end

  def test_weather_stirs_wind_and_waves_only_under_the_sky
    environs_boot
    area("vale").replace_env({ "climate" => "temperate", "wind" => "east 10" })
    place("vale:sea", :water_surface, water_depth: 30)
    place("vale:deep", :underwater, water_depth: 30)
    place("vale:hut", :building, indoors: true)
    geo!
    e = @world.environment
    e.weather(rm("vale:sea"))
    e.set_weather("area:vale", "storm")
    s = @env.at(rm("vale:sea"))
    assert_equal [["east", 70.0], 5.0], [@env.wind(s), s["waves"]]
    assert_equal [nil, 0.0], @env.wind(@env.at(rm("vale:deep")))
    assert_equal ["east", 10.0], @env.wind(@env.at(rm("vale:hut")))
    e.set_weather("area:vale", "clear")
    assert_equal 0.0, @env.at(rm("vale:sea"))["waves"].to_f
  end

  # -- exposure ----------------------------------------------------------------------------------------------

  def test_an_ordinary_room_costs_nothing
    environs_boot
    20.times { |i| place("vale:r#{i}", :surface, [i, 0, 0]) }
    19.times { |i| join("vale:r#{i}", "east", "vale:r#{i + 1}") }
    a = walker("Aria", "vale:r0")
    19.times { type(a, "east") }
    assert_equal "vale:r19", a.room.id
    assert_empty @env.tracks, "nobody is looked after who is not affected"
    assert_empty @env.candidates(@env.at(a.room))
    assert_empty @engine.scheduler.tasks_for(a).select { |t| t.name.to_s.start_with?("environment") }
  end

  def test_cold_in_stages_and_warmth_again
    environs_boot
    place("vale:hall", :building, [0, 0, 0], indoors: true)
    place("vale:ice", :surface, [1, 0, 0], temperature: -30)
    join("vale:hall", "east", "vale:ice")
    a = walker("Aria", "vale:hall")
    type(a, "east")
    assert_match(/It is freezing/, said(a))
    pump(10, step: 1)
    assert_nil stage(a, "cold"), "not at once"
    pump(15, step: 1)
    assert_equal 0, stage(a, "cold")
    assert_match(/You shiver/, said(a))
    before = @rpg.value(a, "reflexes")
    pump(120, step: 2)
    assert_equal 1, stage(a, "cold")
    assert_operator @rpg.value(a, "reflexes"), :<, before
    assert_equal 100.0, health(a)
    pump(150, step: 2)
    assert_operator health(a), :<, 100
    base = @rpg.value(a, "reflexes", :natural)
    @rpg.set_resource(a, "stamina", 100)
    type(a, "west")
    assert_equal "vale:hall", a.room.id
    assert_nil @env.tracks[a], "over"
    assert_equal [before, base], [@rpg.value(a, "reflexes"), @rpg.value(a, "reflexes", :natural)], "statistics as they were"
    assert_match(/begin to feel warm/, said(a))
  end

  def test_clothes_protect_only_while_they_are_worn_and_whole
    environs_boot
    place("vale:ice", :surface, temperature: -30)
    a = walker("Aria", "vale:ice")
    assert @env.exposed?(a)
    coat = suit(a, "a fur coat", protects: { cold: 40 })
    refute @env.exposed?(a), "warm at once"
    pump(300, step: 5)
    assert_equal 100.0, health(a)
    @engine.gear.change_item(coat) { |g| g["dur"] = 0 }
    @engine.events.publish(:item_broken, actor: a, item: coat)
    assert @env.exposed?(a), "a torn one does not help"
    @engine.gear.change_item(coat) { |g| g.delete("dur") }
    @engine.events.publish(:item_repaired, actor: a, item: coat)
    refute @env.exposed?(a)
    @engine.gear.unequip(a, coat)
    assert @env.exposed?(a)
  end

  def test_holding_ones_breath_a_tank_and_a_mask
    environs_boot
    place("vale:air", :surface, [0, 0, 0], flags: %w[air_station])
    place("vale:mine", :subterranean, [1, 0, 0], atmosphere: "carbon_dioxide")
    place("vale:marsh", :surface, [0, 1, 0], atmosphere: "toxic")
    join("vale:air", "east", "vale:mine")
    join("vale:air", "north", "vale:marsh")
    a = walker("Aria", "vale:air")
    type(a, "east")
    pump(12, step: 1)
    assert_in_delta 52, breath(a), 8
    assert_equal 100.0, health(a), "breath first"
    pump(20, step: 1)
    assert_equal 0.0, breath(a)
    assert_operator health(a), :<, 100
    assert_match(/You are suffocating/, said(a))
    type(a, "west")
    pump(10, step: 1)
    assert_operator breath(a), :>, 90
    # a tank: no breath spent, its air is
    tank = suit(a, "an air tank", air: { seconds: 60 })
    type(a, "east")
    a.heard.clear
    pump(20, step: 1)
    assert_operator breath(a), :>, 99
    assert_in_delta 40, @env.air_left(tank), 3
    pump(16, step: 1)
    assert_match(/air tank has air for \d+ seconds left/, said(a))
    pump(30, step: 1)
    assert_equal 0.0, @env.air_left(tank)
    assert_match(/is empty/, said(a))
    assert_operator breath(a), :<, 100
    assert_match(/nowhere to fill/, type(a, "refill tank"))
    type(a, "west")
    assert_match(/You fill/, type(a, "refill tank"))
    assert_equal 60.0, @env.air_left(tank)
    # a mask keeps poison out, and makes no air
    @engine.gear.unequip(a, tank)
    type(a, "north")
    pump(20, step: 1)
    assert_operator @env.level(a, "toxic"), :>, 10
    mask = suit(a, "a mask", slot: "face", blocks: { toxic: 1 })
    level = @env.level(a, "toxic")
    pump(10, step: 1)
    assert_operator @env.level(a, "toxic"), :<, level, "it wears off again"
    type(a, "south")
    type(a, "east")
    pump(6, step: 1)
    assert_operator breath(a), :<, 100
    assert mask
  end

  def test_radiation_adds_up_and_wears_off_slowly
    environs_boot
    place("vale:out", :surface, [0, 0, 0])
    place("vale:pit", :surface, [1, 0, 0], radiation: 40)
    join("vale:out", "east", "vale:pit")
    a = walker("Aria", "vale:out")
    type(a, "east")
    pump(20, step: 1)
    had = @env.level(a, "radiation")
    assert_in_delta 40, had, 6
    assert_equal 1, stage(a, "radiation")
    type(a, "west")
    pump(100, step: 2)
    assert_in_delta had - 3, @env.level(a, "radiation"), 1.5
    assert @env.exposed?(a), "still wearing off"
    assert_match(/Radiation is wearing off \(nauseous, level \d+ of 100\)/, type(a, "environment"))
    assert_equal had.round, @env.clear_exposures(a, "radiation") && had.round
    pump(3)
    assert_equal 0.0, @env.level(a, "radiation")
    # a shield takes a share
    suit(a, "a lead vest", blocks: { radiation: 0.9 })
    type(a, "east")
    pump(20, step: 1)
    assert_in_delta had / 10, @env.level(a, "radiation"), 1.5
  end

  def test_the_vacuum
    environs_boot("space")
    place("vale:dock", :building, [0, 0, 0], indoors: true)
    place("vale:void", :space, [1, 0, 0])
    join("vale:dock", "east", "vale:void")
    a = walker("Aria", "vale:dock")
    assert_match(/nothing to move with out there/, type(a, "east"))
    @env.grant(a, "zero_g")
    type(a, "east")
    pump(1)
    assert_equal "vale:void", a.room.id
    pump(8, step: 1)
    assert_operator health(a), :<, 100
    assert_match(/vacuum tears at you/, said(a))
    b = walker("Bram", "vale:dock")
    @env.grant(b, "zero_g")
    suit(b, "a space suit", protects: { vacuum: 1, cold: 300 }, blocks: { radiation: 0.95 }, air: { seconds: 600 })
    type(b, "east")
    pump(60, step: 2)
    assert_equal [100.0, "vale:void"], [health(b), b.room.id]
  end

  { "warn" => [100.0, false], "penalty" => [100.0, true], "damage" => [1.0, true] }.each do |severity, (left, weaker)|
    define_method("test_how_far_it_may_go_#{severity}") do
      environs_boot(config: { "environments" => { "severity" => severity } })
      place("vale:ice", :surface, temperature: -90)
      a = walker("Aria", "vale:ice")
      reflexes = @rpg.value(a, "reflexes")
      pump(900, step: 3)
      assert_equal left, health(a).round.to_f
      assert_equal weaker, @rpg.value(a, "reflexes") < reflexes
      assert_match(/You shiver/, said(a))
      assert_equal "vale:ice", a.room.id
    end
  end

  def test_switches
    environs_boot(config: { "environments" => { "temperature" => false, "aquatic" => false } })
    place("vale:ice", :surface, [0, 0, 0], temperature: -90)
    place("vale:lake", :water_surface, [1, 0, 0], water_depth: 5)
    place("vale:pit", :surface, [0, 1, 0], radiation: 30)
    join("vale:ice", "east", "vale:lake")
    join("vale:ice", "north", "vale:pit")
    a = walker("Aria", "vale:ice")
    refute @env.exposed?(a)
    type(a, "east")
    assert_equal "vale:lake", a.room.id
    pump(60, step: 2)
    assert_operator stamina(a), :>, 95, "no swimming, no treading water"
    type(a, "west")
    type(a, "north")
    assert @env.exposed?(a), "the others are as they were"
  end

  def test_death_by_it_is_an_ordinary_death
    environs_boot
    place("vale:pit", :subterranean, atmosphere: "none")
    a = walker("Aria", "vale:pit")
    fell = []
    @engine.events.subscribe(:combat_character_defeated, owner: self) { |e| fell << [e[:entity], e[:by]] }
    pump(40, step: 1)
    assert_equal [[a, nil]], fell
    20.times { pump(1, step: 1); @c.run_timeline }
    refute_equal "vale:pit", a.room&.id
    assert_equal 0.0, @env.level(a, "radiation")
    pump(5)
    refute @env.exposed?(a)
  end

  def test_who_else_is_affected
    environs_boot
    place("vale:pit", :subterranean, atmosphere: "carbon_dioxide")
    npc = @world.spawn("example:guard", into: rm("vale:pit")) rescue nil
    npc ||= @world.spawn(@world.create_prototype(area("vale"), "wolf", "npc", { "name" => "a wolf", "resources" => { "health" => 50 } }).id, into: rm("vale:pit"))
    pump(30, step: 1)
    refute @env.exposed?(npc), "an NPC stands where its builder put it"
    brave = @world.spawn(@world.create_prototype(area("vale"), "canary", "npc", { "name" => "a canary", "resources" => { "health" => 50 },
                                                                                "props" => { "environment" => { "exposed" => true } } }).id, into: rm("vale:pit"))
    @env.look(brave)
    pump(10, step: 1)
    assert @env.exposed?(brave)
    assert_operator @rpg.resource_value(brave, "health"), :<, 50
    fish = @world.spawn(@world.create_prototype(area("vale"), "eel", "npc", { "name" => "an eel", "resources" => { "health" => 50 },
                                                                            "props" => { "environment" => { "exposed" => true, "breathes" => %w[none], "immune" => %w[vacuum] } } }).id, into: rm("vale:pit"))
    @env.look(fish)
    refute @env.exposed?(fish)
  end

  # -- going away and coming back ------------------------------------------------------------------------------

  def test_it_waits_while_the_player_is_gone_and_is_kept
    environs_boot
    place("vale:pit", :surface, radiation: 40)
    a = walker("Aria", "vale:pit")
    pump(10, step: 1)
    had = @env.level(a, "radiation")
    assert_operator had, :>, 10
    s = a.session
    a.session = nil
    @engine.events.publish(:character_linkdead, character: a)
    refute @env.exposed?(a)
    pump(60, step: 2)
    assert_equal had, @env.level(a, "radiation"), "nothing while the connection is gone"
    a.session = s
    @engine.events.publish(:character_reconnect, character: a)
    assert @env.exposed?(a)
    pump(4)
    assert_operator @env.level(a, "radiation"), :>, had
    # it is part of the character, and nothing is counted twice
    doc = JSON.parse(JSON.generate(a.to_h))
    assert_in_delta @env.level(a, "radiation"), doc["props"]["environs"]["levels"]["radiation"], 0.01
    refute doc.to_s.include?("env_radiation"), "penalties are not saved: they follow from the level"
  end

  # -- given, and asked for ------------------------------------------------------------------------------------------

  def test_grants_traits_and_conditions
    environs_boot(own: 'environment_trait :selkie, name: "Selkie", when: { flag: "selkie" }, breathes: %w[water air], protects: { cold: 30 }')
    place("vale:lake", :underwater, water_depth: 5)
    a = walker("Aria", "vale:lake")
    assert_equal :none, @env.breathing(a, @env.at(a.room))[0]
    a.set_flag("selkie")
    @env.changed(a)
    assert_equal :natural, @env.breathing(a, @env.at(a.room))[0]
    refute @env.exposed?(a)
    a.clear_flag("selkie")
    @env.changed(a)
    assert_raises(YamiMUD::ValidationError) { @env.grant(a, "nonsense") }
    refute @env.owned?(a, @env.defs.capability("fly"))
    @env.grant(a, "fly", seconds: 30, source: "potion")
    assert @env.owned?(a, @env.defs.capability("fly"))
    pump(31)
    refute @env.owned?(a, @env.defs.capability("fly"))
    cond = ->(h) { YamiMUD::Gear::Conditions.check(@engine, a, h) }
    assert cond.({ "environment" => "underwater" })[0]
    assert cond.({ "medium" => %w[water underwater], "depth" => { "max" => 10 } })[0]
    assert_equal [false, "depth at least 20"], cond.({ "depth" => { "min" => 20 } })
    assert cond.({ "capability" => "dive" })[0]
    refute cond.({ "capability" => "zero_g" })[0]
    refute cond.({ "gravity" => { "max" => 0.5 } })[0]
    refute cond.({ "aboard" => true })[0]
  end

  def test_what_packs_and_builders_say_is_checked
    environs_boot
    r = ->(type, h) { YamiMUD::Records.check(type, h) }
    { "exposure" => [{ "measure" => { "attribute" => "luck", "below" => 1 } }, { "measure" => { "attribute" => "gravity" } }, { "when" => { "weather" => "bad" } },
                     { "when" => { "breathing" => false }, "severity" => "fun" }, { "when" => { "breathing" => false }, "stages" => [{ "at" => 0, "boom" => 1 }] }, {}],
      "atmosphere" => [{ "composition" => { "oxygen" => 80, "nitrogen" => 40 } }, { "env" => { "size" => "huge" } }],
      "movement_capability" => [{ "media" => %w[lava] }, { "gravity" => [2, 1] }, { "speed" => 0 }],
      "gravity_profile" => [{}, { "min" => 2, "max" => 1 }],
      "hull_profile" => [{ "sinks" => "maybe" }, { "sink_at" => 120 }, { "shielding" => { "radiation" => 2 } }],
      "environment_type" => [{ "medium" => "jelly" }], "vehicle_drive" => [{ "charge" => 9999 }] }.each do |type, list|
      list.each { |h| assert_raises(YamiMUD::ValidationError, "#{type} #{h}") { r.(type, h) } }
    end
    @world.geography.records["exposure"] = { "cold" => { "enabled" => false }, "damp" => { "measure" => { "attribute" => "humidity", "above" => 90 }, "stages" => [{ "at" => 0, "message" => "It drips." }] } }
    @world.geography.dirty = true
    @engine.world_definitions_changed
    assert_empty @env.problems
    assert_equal false, @env.defs.exposure("cold")["enabled"]
    refute_includes @env.defs.exposures.map(&:id), "cold"
    place("vale:fog", :surface, humidity: 95, temperature: -50)
    a = walker("Aria", "vale:fog")
    pump(5)
    assert_match(/It drips/, said(a))
    assert_equal %w[damp], @env.exposures_on(a).map { |x, _| x.id }
  end

  def test_packs_change_what_earlier_ones_said
    environs_boot(own: <<~RUBY)
      configure_exposure :cold, delay: 0
      remove_exposure :heat
      environment_policy oxygen_min: 10
      configure_movement_capability :swim, everyone: false
    RUBY
    assert_equal [0, nil, 10], [@env.defs.exposure("cold")["delay"], @env.defs.exposure("heat"), @env.policy("oxygen_min")]
    place("vale:lake", :water_surface, water_depth: 5)
    place("vale:shore", :surface)
    join("vale:shore", "east", "vale:lake")
    a = walker("Aria", "vale:shore")
    assert_match(/You would have to swim there/, type(a, "east"))
    a.set_flag("swim")
    @env.changed(a)
    type(a, "east")
    pump(2)
    assert_equal "vale:lake", a.room.id
  end
end
