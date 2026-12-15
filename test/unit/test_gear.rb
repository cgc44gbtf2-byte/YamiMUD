# frozen_string_literal: true

require_relative "../test_helper"

# Universal Equipment, Crafting and Item Set System (0.13.0).
class TestGear < Minitest::Test
  include YamiMUD

  PACKS = %w[example rpg resources equipment].freeze

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 1_800_000_000.0
  end

  def teardown
    @engine.shutdown! if @engine && @engine.state != :stopped
    super
  end

  def pack(name, source)
    dir = File.join(@root, "content", name)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "pack.rb"), source)
  end

  def boot(packs = PACKS, extra = {})
    cfg = Config.deep_merge({ "game" => { "content_packs" => packs, "start_room" => "sanctum:hall" } }, extra)
    @engine = Engine.new(build_config(@root, cfg)).boot!
    @g = @engine.gear
    @rpg = @engine.rpg
    @rpg.clock = -> { @t }
    @world = @engine.world
    @engine
  end

  def char(name = "Tess", room: "armory:smithy")
    c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    @world.place_character(c, @world.room(room))
    @rpg.ensure_stats(c)
    c
  end

  def give(actor, proto, n = 1)
    stack = @world.prototype(proto)["gear"]&.[]("stackable")
    if stack
      i = @world.spawn(proto, into: actor.room)
      @g.change_item(i) { |g| g["n"] = n } if n > 1
      @world.transfer(i, actor, actor: actor, reason: :get)
      return i.world ? i : actor.items.find { |x| x.proto_id == proto }
    end
    Array.new(n) { @world.spawn(proto, into: actor) }.then { |l| n == 1 ? l.first : l }
  end

  def proto(key, data, kind: "item")
    @world.create_prototype(@world.areas["armory"], key, kind, data)
  end

  def stat(e, s) = @rpg.value(e, s)

  # -- definitions -------------------------------------------------------------------

  def test_default_definitions_load_and_are_content
    boot
    assert @g.enabled?
    assert_empty @g.defs.problems
    assert_equal %w[weapon armor shield accessory clothing tool consumable material component ammunition container quest misc],
                 @g.defs.ids(:category).first(13)
    %w[blunt slashing piercing fire cold lightning poison acid psychic spiritual energy explosive].each { |d| assert @g.defs.damage(d), d }
    assert_equal %w[crude poor standard fine superior exceptional masterwork perfect], @g.defs.ranked(:quality).map(&:id)
    assert_equal %w[common uncommon rare epic legendary mythic unique], @g.defs.ranked(:rarity).map(&:id)
    assert_equal 2, @g.defs.layout_slots("humanoid")["finger"]
    assert_equal 2, @g.defs.layout_slots("many_armed")["primary_hand"]
    assert_equal %w[slash thrust], @g.defs.weapon_class("sword")["profiles"].keys
  end

  def test_dormant_without_a_pack
    boot(%w[example rpg])
    refute @g.enabled?
    c = char("Ann", room: "sanctum:hall")
    lantern = @world.spawn("sanctum:lantern", into: c)
    @world.transfer(lantern, c.room, actor: c, reason: :drop)
    assert_equal c.room, lantern.location, "items behave as before"
  end

  def test_pack_validation_and_records
    pack("bad", "item_category :x, slots: [[:nowhere]]\n")
    boot(PACKS + %w[bad])
    assert_nil @g.defs.category("x"), "a pack with an invalid definition is refused whole"
    problems = @g.check_records({ "item_set" => { "s" => { "pieces" => ["armory:steel_sword"] } } })
    refute_empty problems, "a set without bonuses"
    problems = @g.check_records({ "loot_table" => { "l" => { "entries" => [{ "table" => "l" }] } } })
    assert(problems.any? { |p| p.include?("cannot contain itself") })
    recs = { "material" => { "mithril" => { "weight" => 0.5, "durability" => 3, "value" => 50 } },
             "quality_level" => { "crude" => { "enabled" => false } } }
    reg = Gear::Registry.build(@g.flat_ops, recs)
    assert reg.material("mithril")
    assert_nil reg.quality("crude")
  end

  # A weapon profile's noun (1.0.0) names its blow in combat. It is
  # checked wherever profiles are: a pack's weapon class, records edited in
  # the Studio, and an item prototype's own profiles. The bundled weapon
  # classes that shoot without ammunition name what they fire.
  def test_weapon_profile_nouns_are_validated_everywhere
    pack("goodnoun", "weapon_class :wand, category: :weapon, hands: 1, damage: %w[energy] do\n" \
                     "  profile :zap, noun: \"lance of light\", damage: [2, 4], types: %w[energy], range: [1, 20]\nend\n")
    pack("badnoun", "weapon_class :rod, category: :weapon, hands: 1, damage: %w[energy] do\n" \
                    "  profile :zap, noun: \"{red}zap{x}\", damage: [2, 4], types: %w[energy]\nend\n")
    boot(PACKS + %w[goodnoun badnoun])
    assert_equal "lance of light", @g.defs.weapon_class("wand")["profiles"]["zap"]["noun"]
    assert_nil @g.defs.weapon_class("rod"), "markup in a noun refuses the pack"
    assert_equal "beam", @g.defs.weapon_class("energy")["profiles"]["beam"]["noun"], "the bundled energy weapon"
    assert_equal "shot", @g.defs.weapon_class("firearm")["profiles"]["fire"]["noun"]
    ["", " arrow", "arrow ", "two  spaces", "x" * 41, 7, "bolt\nof doom", "%{x}"].each do |bad|
      assert_raises(ValidationError, bad.inspect) { Gear.check_profile!({ "noun" => bad }, "p", {}) }
      problems = @g.check_records({ "weapon_class" => { "w" => { "profiles" => { "hit" => { "noun" => bad } } } } })
      assert(problems.any? { |x| x.include?("noun") }, "the Studio's records check refuses #{bad.inspect}")
    end
    assert_equal({ "noun" => "fang of frost" }, Gear.check_profile!({ "noun" => "fang of frost" }, "p", {}))
    err = assert_raises(ValidationError) do
      Gear.check_item!({ "category" => "weapon", "weapon" => { "class" => "sword", "profiles" => { "slash" => { "noun" => "<b>" } } } }, "proto")
    end
    assert_match(/proto\.weapon\.profiles\.slash\.noun/, err.message)
    item = Gear.check_item!({ "category" => "weapon", "weapon" => { "class" => "bow", "profiles" => { "shoot" => { "noun" => "storm arrow" } } } }, "proto")
    assert_equal "storm arrow", item["weapon"]["profiles"]["shoot"]["noun"]
    # what the Studio's preview shows, from the same rule combat follows
    { "bow" => %w[shoot arrow], "crossbow" => %w[shoot bolt], "firearm" => %w[fire shot], "energy" => %w[beam beam],
      "sword" => %w[slash slash] }.each do |cls, (prof, word)|
      assert_equal word, Gear.profile_noun(prof, @g.defs.weapon_class(cls)["profiles"][prof]), cls
    end
  end

  # -- items --------------------------------------------------------------------------

  def test_prototype_independence
    boot
    c = char
    a, b = give(c, "armory:steel_sword", 2)
    @g.change_item(a) { |g| (g["o"] ||= {})["quality"] = "masterwork"; g["name"] = "Ashbringer" }
    va = @g.view(a)
    vb = @g.view(b)
    assert_equal ["Ashbringer", "masterwork"], [va.name, va.quality.id]
    assert_equal ["a steel sword", "standard"], [vb.name, vb.quality.id], "another instance is unchanged"
    refute @world.prototype("armory:steel_sword")["gear"].key?("quality"), "the prototype is unchanged"
    assert_operator va.value, :>, vb.value
  end

  def test_materials_quality_rarity_and_condition
    boot
    c = char
    iron = give(c, "armory:iron_dagger")
    steel = give(c, "armory:iron_dagger")
    @g.change_item(steel) { |g| g["o"] = { "material" => "steel" } }
    vi = @g.view(iron)
    vs = @g.view(steel)
    assert_equal 80.0, vi.max_durability
    assert_equal 120.0, vs.max_durability, "steel: durability x1.5"
    assert_equal vi.base_value * 2.5, vs.value, "steel: value x2.5"
    spear = @g.view(give(c, "armory:hunting_spear"))
    assert_in_delta 3 * (0.3 * 1.0 + 0.7 * 0.8), spear.weight, 1e-9, "weighted by composition"
    # rarity does not make an item stronger
    common = give(c, "armory:steel_sword")
    legend = give(c, "armory:steel_sword")
    @g.change_item(legend) { |g| g["o"] = { "rarity" => "legendary" } }
    assert_equal @g.view(common).mods, @g.view(legend).mods
    assert_operator @g.view(legend).value, :>, @g.view(common).value
    # condition
    @g.degrade(common, 100) # of 150
    v = @g.view(common)
    assert_equal "damaged", v.condition.id
    assert_in_delta 2 * 0.8, v.mods.first["value"], 1e-9, "modifiers follow condition"
    @g.degrade(common, 100)
    refute @g.view(common).functional, "broken: disabled"
  end

  # -- equipment ------------------------------------------------------------------------

  def test_equip_modifiers_and_no_leftover_bonuses
    boot
    c = char
    base = stat(c, :strength)
    sword = give(c, "armory:steel_sword")
    @g.equip(c, sword)
    assert_equal base + 2, stat(c, :strength)
    assert_raises(ValidationError) { @g.equip(c, sword) }
    assert_equal base + 2, stat(c, :strength), "no duplicate"
    20.times do
      @g.unequip(c, sword)
      @g.equip(c, sword)
    end
    assert_equal base + 2, stat(c, :strength)
    assert_equal 1, @rpg.block(c).modifiers.count { |m| m.source == "item:#{sword.id}" }
    @world.destroy(sword)
    @engine.completions.drain
    assert_equal base, stat(c, :strength), "destroyed: bonus gone"
    s2 = give(c, "armory:steel_sword")
    @g.equip(c, s2)
    @g.degrade(s2, 1000)
    assert_equal base, stat(c, :strength), "broken: bonus gone"
    @g.change_item(s2) { |g| g.delete("dur") }
    assert_equal base + 2, stat(c, :strength), "repaired: back"
  end

  def test_slots_multiple_two_handed_dual_wield_and_layout
    boot
    c = char
    r1, r2, r3 = give(c, "armory:silver_ring", 3)
    proto("ring2", { "name" => "a gold ring", "gear" => { "category" => "jewelry", "slots" => [["finger"]] } })
    rings = [r1, r2, r3].each { |r| @g.change_item(r) { |g| g["o"] = { "slots" => [["finger"]] } } }
    assert_equal ["finger"], @g.equip(c, rings[0])
    assert_equal ["finger.2"], @g.equip(c, rings[1])
    e = assert_raises(ValidationError) { @g.equip(c, rings[2]) }
    assert_match(/finger/, e.message)
    hammer = give(c, "armory:war_hammer")
    assert_equal %w[primary_hand secondary_hand], @g.equip(c, hammer), "two-handed takes both hands"
    dagger = give(c, "armory:iron_dagger")
    assert_raises(ValidationError) { @g.equip(c, dagger) }
    @g.unequip(c, hammer)
    sword = give(c, "armory:steel_sword")
    assert_equal ["primary_hand"], @g.equip(c, sword)
    assert_equal ["secondary_hand"], @g.equip(c, dagger), "dual wielding"
    # another body: four arms
    c["layout"] = "many_armed"
    @g.refresh(c)
    d2 = give(c, "armory:iron_dagger")
    assert_equal ["primary_hand.2"], @g.equip(c, d2, at: "primary_hand.2")
    # a disabled slot: what is worn there stops working
    base = stat(c, :strength)
    c["disabled_slots"] = %w[primary_hand]
    @g.refresh(c)
    assert_equal base - 2, stat(c, :strength), "the sword in a lost hand gives nothing"
    assert_match(/no primary hand/, @g.state(c).inactive[sword])
  end

  def test_layering_coverage_and_exclusions
    boot
    c = char
    shirt = give(c, "armory:linen_shirt")
    mail = give(c, "armory:mail_hauberk")
    coat = give(c, "armory:leather_coat")
    @g.equip(c, shirt)
    @g.equip(c, mail)
    @g.equip(c, coat)
    assert_equal 3, @g.worn_in(c, "chest").size, "three layers"
    shirt2 = give(c, "armory:linen_shirt")
    e = assert_raises(ValidationError) { @g.equip(c, shirt2) }
    assert_match(/taken|layer/, e.message)
    proto("robe", { "name" => "a robe", "gear" => { "category" => "clothing", "slots" => [["back"]], "excludes" => ["armor"] } })
    robe = @world.spawn("armory:robe", into: c)
    e = assert_raises(ValidationError) { @g.equip(c, robe) }
    assert_match(/can't be worn with/, e.message)
  end

  def test_requirements_and_policies
    boot
    c = char
    @rpg.set_base(c, :strength, 3)
    sword = give(c, "armory:steel_sword")
    e = assert_raises(ValidationError) { @g.equip(c, sword) }
    assert_match(/Strength 5/, e.message)
    @rpg.set_base(c, :strength, 10)
    @g.equip(c, sword)
    assert_equal 12, stat(c, :strength)
    @rpg.set_base(c, :strength, 2) # no longer met: disable (default)
    assert_equal 2, stat(c, :strength)
    assert_equal "requirements not met", @g.state(c).inactive[sword]
    @rpg.set_base(c, :strength, 10)
    assert_equal 12, stat(c, :strength)
    # unequip policy
    @g.change_item(sword) { |g| (g["o"] ||= {})["on_unmet"] = "unequip" }
    @rpg.set_base(c, :strength, 2)
    refute Gear::ItemData.worn?(sword)
    # extension point: a requirement type a pack defines (races later)
    @g.change_item(sword) { |g| g["o"] = { "requires" => { "race" => "elf" } } }
    @rpg.set_base(c, :strength, 10)
    e = assert_raises(ValidationError) { @g.equip(c, sword) }
    assert_match(/race elf/, e.message)
  end

  def test_resource_modifiers_and_conditional_modifiers
    boot
    c = char
    proto("amulet", { "name" => "an amulet", "gear" => { "category" => "accessory",
                                                         "mods" => [{ "resource" => "health", "target" => "max", "op" => "add", "value" => 50 },
                                                                    { "resource" => "stamina", "target" => "regen", "op" => "mult", "value" => 2 },
                                                                    { "stat" => "perception", "op" => "add", "value" => 5, "when" => { "room_flag" => "holy" } }] } })
    a = @world.spawn("armory:amulet", into: c)
    p0 = stat(c, :perception)
    @g.equip(c, a)
    assert_equal 150.0, @rpg.resource_max(c, :health), "resource capacity"
    assert(@rpg.block(c).modifiers.any? { |m| m.target == "regen" && m.source == "item:#{a.id}" }, "regeneration")
    assert_equal p0, stat(c, :perception), "not in a holy place"
    store = @world.room("armory:store")
    store.set_flag("holy")
    @world.move_actor(c, store, silent: true)
    @engine.events.publish(:actor_entered, actor: c, room: store)
    assert_equal p0 + 5, stat(c, :perception), "conditional: re-checked when it moves"
    @world.move_actor(c, @world.room("armory:smithy"), silent: true)
    @engine.events.publish(:actor_entered, actor: c, room: c.room)
    assert_equal p0, stat(c, :perception)
    @g.unequip(c, a)
    assert_equal 100.0, @rpg.resource_max(c, :health)
  end

  def test_item_sets
    boot
    c = char
    base = %i[perception speed reflexes].to_h { |s| [s, stat(c, s)] }
    hood, mask, cloak, gloves, boots = %w[shadow_hood shadow_mask shadow_cloak shadow_gloves shadow_boots].map { |k| give(c, "armory:#{k}") }
    @g.equip(c, hood)
    assert_equal base[:perception], stat(c, :perception), "one piece: nothing"
    @g.equip(c, mask)
    assert_equal base[:perception] + 10, stat(c, :perception), "two pieces"
    @g.equip(c, cloak)
    assert_equal base[:speed] + 15, stat(c, :speed)
    @g.equip(c, gloves)
    assert_equal base[:reflexes] + 20, stat(c, :reflexes)
    info = @g.active_sets(c)["shadowstalker"]
    assert_equal [2, 3, 4], info["thresholds"]
    assert_equal 5, info["next"]
    # alternative piece: wraps instead of gloves (same piece; not double counted)
    wraps = give(c, "armory:shadow_wraps")
    @g.unequip(c, gloves)
    @g.equip(c, wraps)
    assert_equal 4, @g.active_sets(c)["shadowstalker"]["count"]
    # duplicates do not count twice
    hood2 = give(c, "armory:shadow_hood")
    c["extra_slots"] = { "head" => 1 }
    @g.equip(c, hood2)
    assert_equal 4, @g.active_sets(c)["shadowstalker"]["count"], "the same piece twice counts once"
    # broken pieces do not count
    @g.degrade(cloak, 1000)
    assert_equal 3, @g.active_sets(c)["shadowstalker"]["count"]
    assert_equal base[:reflexes], stat(c, :reflexes)
    @g.unequip(c, boots) rescue nil # rubocop:disable Style/RescueModifier
    # no persistent bonuses after removing everything
    @g.worn_items(c).keys.each { |i| @g.unequip(c, i) }
    assert_equal base, %i[perception speed reflexes].to_h { |s| [s, stat(c, s)] }
    assert_empty @rpg.block(c).modifiers.select { |m| m.source.start_with?("set:") }
  end

  def test_set_modes_quality_and_exclusive_sets
    pack("sets", <<~RUBY)
      item_set :duo, mode: :replace, min_quality: :fine do
        piece "armory:silver_ring"
        piece "armory:steel_sword"
        bonus 1, mods: [{ stat: :perception, op: :add, value: 1 }]
        bonus 2, mods: [{ stat: :perception, op: :add, value: 5 }]
      end
      item_set :rival, exclusive: %w[duo] do
        piece "armory:steel_sword"
        bonus 1, mods: [{ stat: :speed, op: :add, value: 3 }]
      end
    RUBY
    boot(PACKS + %w[sets])
    c = char
    p0 = stat(c, :perception)
    ring = give(c, "armory:silver_ring")
    sword = give(c, "armory:steel_sword")
    @g.equip(c, ring)
    @g.equip(c, sword)
    assert_nil @g.active_sets(c)["duo"], "standard quality is below fine"
    set_bonus = ->(sid) { @rpg.block(c).modifiers.select { |m| m.source == "set:#{sid}" }.sum(&:value) }
    assert_equal 0, set_bonus.("duo"), "no set bonus from pieces below the minimum quality"
    [ring, sword].each { |i| @g.change_item(i) { |g| (g["o"] ||= {})["quality"] = "fine" } }
    assert_equal [2], @g.active_sets(c)["duo"]["thresholds"], "replace: only the highest"
    assert @g.active_sets(c)["duo"]
    refute @g.active_sets(c)["rival"], "exclusive: the set with more pieces wins"
    assert_equal 5, set_bonus.("duo"), "replace: the 2-piece bonus alone, not 1 + 5"
    assert_equal 0, set_bonus.("rival"), "the excluded set gives nothing"
    @g.unequip(c, ring)
    assert_equal [1], @g.active_sets(c)["duo"]["thresholds"], "one piece left: the 1-piece bonus replaces it"
    assert_equal 1, set_bonus.("duo")
    @g.unequip(c, sword)
    assert_equal 0, set_bonus.("duo")
    assert_equal p0, stat(c, :perception), "nothing left over"
  end

  # -- inventory ---------------------------------------------------------------------

  def test_encumbrance_and_restrictions
    boot
    c = char
    ingots = give(c, "armory:iron_ingot", 40)
    assert_nil @g.encumbrance(c)["state"]
    @g.change_item(ingots) { |g| g["n"] = 90 }
    assert_equal "moderate", @g.encumbrance(c)["state"]
    s0 = @rpg.block(c).modifiers.count { |m| m.source == "encumbrance" }
    assert_equal 1, s0
    @g.change_item(ingots) { |g| g["n"] = 140 }
    assert_equal "heavy", @g.encumbrance(c)["state"]
    assert_in_delta 3.0, @world.move_time_hook.call(c, 2.0), 1e-9, "heavy: move_time 1.5 (the default pack)"
    assert_in_delta 0.0, @world.move_time_hook.call(c, 0.0), 1e-9, "no travel time: none added without move_delay"
    @g.change_item(ingots) { |g| g["n"] = 200 }
    assert_equal "overburdened", @g.encumbrance(c)["state"]
    ev = @engine.events.publish(:before_move, actor: c, from: c.room, to: c.room, exit: nil, cost: 1)
    assert ev.cancelled?
    @g.change_item(ingots) { |g| g["n"] = 10 }
    assert_nil @g.encumbrance(c)["state"]
    assert_in_delta 2.0, @world.move_time_hook.call(c, 2.0), 1e-9
    assert_equal 0, @rpg.block(c).modifiers.count { |m| m.source == "encumbrance" }
  end

  def test_strength_capacity_only_if_a_pack_says_so
    pack("carry", "carry_capacity_rule { |e, cap, api| cap + api.rpg.value(e, :strength).to_f * 5 }\n")
    boot(PACKS + %w[carry])
    c = char
    assert_equal 100 + stat(c, :strength) * 5, @g.carry_capacity(c)
  end

  def test_containers_stacks_and_nesting
    boot
    c = char
    pack_ = give(c, "armory:backpack")
    ingots = give(c, "armory:iron_ingot", 5)
    more = give(c, "armory:iron_ingot", 3)
    assert_same ingots, more, "a stack joined the one already carried"
    assert_equal 8, Gear::ItemData.qty(ingots)
    part = @g.split_stack(ingots, 3)
    assert_equal [5, 3], [Gear::ItemData.qty(ingots), Gear::ItemData.qty(part)]
    @world.transfer(part, pack_, actor: c, reason: :put)
    w = @g.carried(c)[0]
    assert_in_delta 0.4 + 5 + 3 * 0.75, w, 1e-9, "a cloth backpack (1 x 0.4), and it makes its contents lighter"
    big = give(c, "armory:war_hammer")
    proto("pouch", { "name" => "a pouch", "flags" => ["container"], "gear" => { "category" => "container", "container" => { "volume" => 1 } } })
    pouch = @world.spawn("armory:pouch", into: c)
    @g.change_item(big) { |g| g["o"] = { "volume" => 5 } }
    e = assert_raises(ValidationError) { @world.transfer(big, pouch, actor: c, reason: :put) }
    assert_match(/won't fit/, e.message)
    assert_raises(ValidationError) { @world.transfer(pack_, part, actor: c, reason: :put) }
  end

  def test_ownership_and_binding
    boot
    a = char("Ann")
    b = char("Bob")
    proto("signet", { "name" => "a signet", "gear" => { "category" => "jewelry", "bind" => { "mode" => "character", "on" => "equip" },
                                                        "no_drop" => true } })
    s = @world.spawn("armory:signet", into: a)
    @world.transfer(s, b, actor: a, reason: :give)
    @world.transfer(s, a, actor: b, reason: :give)
    @g.equip(a, s)
    assert_equal({ "mode" => "character", "id" => "Ann" }, Gear::ItemData.bound(s))
    @g.unequip(a, s)
    e = assert_raises(ValidationError) { @world.transfer(s, b, actor: a, reason: :give) }
    assert_match(/bound to Ann/, e.message)
    assert_raises(ValidationError) { @world.transfer(s, a.room, actor: a, reason: :drop) }
    @world.transfer(s, b, actor: nil, reason: :admin)
    assert_equal b, s.location, "staff recovery"
    @g.rebind(s, mode: "character", to: "Bob", by: "test")
    assert_equal "Bob", Gear::ItemData.bound(s)["id"]
    proto("crown", { "name" => "a crown", "gear" => { "category" => "accessory", "unique" => "owner" } })
    c1 = @world.spawn("armory:crown", into: a)
    c2 = @world.spawn("armory:crown", into: b)
    e = assert_raises(ValidationError) { @world.transfer(c2, a, actor: b, reason: :give) }
    assert_match(/only have one/, e.message)
    _ = c1
  end

  # -- crafting --------------------------------------------------------------------------

  def craftsman
    c = char
    give(c, "armory:smith_hammer")
    give(c, "armory:leather_strip", 2)
    give(c, "armory:iron_ingot", 3)
    c
  end

  def test_immediate_and_timed_crafting
    boot
    c = craftsman
    job = @g.craft(c, "iron_dagger", seed: 7)
    assert job["ends"], "a timed job"
    ingot = c.items.find { |i| i.proto_id == "armory:iron_ingot" && Gear::ItemData.reserved(i) }
    assert ingot, "materials are reserved"
    assert_raises(ValidationError) { @world.transfer(ingot, c.room, actor: c, reason: :drop) }
    assert_raises(ValidationError) { @g.equip(c, ingot) }
    @t += 25
    res = @g.complete_job(c, job["id"])
    assert res
    assert_nil @g.complete_job(c, job["id"]), "completes once"
    assert_equal 2, c.items.select { |i| i.proto_id == "armory:iron_ingot" }.sum { |i| Gear::ItemData.qty(i) }
    if res["outcome"] == "failure"
      assert_empty c.items.select { |i| i.proto_id == "armory:iron_dagger" }
    else
      d = c.items.find { |i| i.proto_id == "armory:iron_dagger" }
      assert d
      assert_equal "Tess", Gear::ItemData.get(d)["crafted"]["by"]
    end
  end

  def test_seeded_outcomes_are_reproducible
    boot
    results = 2.times.map do |k|
      c = char("Cr#{%w[a b][k]}")
      give(c, "armory:smith_hammer")
      give(c, "armory:iron_ingot", 2)
      j = @g.craft(c, "steel_ingot", seed: 1234)
      @g.complete_job(c, j["id"])["score"]
    end
    assert_equal results[0], results[1]
    odds = @g.outcome_odds(craftsman, @g.defs.recipe("steel_sword"), samples: 500)
    assert_in_delta 100, odds.values.sum, 0.5
  end

  def test_deterministic_recipe
    pack("det", <<~RUBY)
      recipe :plank do
        deterministic true
        output item: "armory:slag"
      end
    RUBY
    boot(PACKS + %w[det])
    c = char
    tiers = 5.times.map { @g.craft(c, "plank")["result"]["outcome"] }
    assert_equal 1, tiers.uniq.size
  end

  def test_cancel_returns_everything
    boot
    c = craftsman
    @rpg.set_resource(c, :stamina, 100)
    @g.change_item(c.items.find { |i| i.proto_id == "armory:iron_ingot" }) { |g| g["n"] = 3 }
    pack_cost = @g.defs.recipe("iron_dagger")
    _ = pack_cost
    c.adjust_balance("coins", 100)
    job = @g.craft(c, "iron_dagger", seed: 1)
    @g.cancel_job(c, job["id"])
    assert_empty c.items.select { |i| Gear::ItemData.reserved(i) }
    assert_equal 3, c.items.select { |i| i.proto_id == "armory:iron_ingot" }.sum { |i| Gear::ItemData.qty(i) }
    assert_equal 1, c.items.count { |i| i.proto_id == "armory:iron_ingot" }, "stacks join again"
    assert_equal 100, c.balance("coins")
  end

  def test_interruption_by_moving
    boot
    c = craftsman
    job = @g.craft(c, "iron_dagger", seed: 1)
    @world.move_actor(c, @world.room("armory:store"), silent: true)
    @engine.events.publish(:actor_entered, actor: c, room: c.room)
    assert_nil @g.find_job(c, job["id"]), "walking away cancels (policy)"
    assert_empty c.items.select { |i| Gear::ItemData.reserved(i) }
  end

  def test_recipe_knowledge_and_station
    pack("learn", "configure_recipe :steel_sword, discovery: :learn\n")
    boot(PACKS + %w[learn])
    c = craftsman
    give(c, "armory:steel_ingot", 3)
    e = assert_raises(ValidationError) { @g.craft(c, "steel_sword") }
    assert_match(/don't know/, e.message)
    @g.learn(c, "steel_sword")
    @world.move_actor(c, @world.room("armory:store"), silent: true)
    e = assert_raises(ValidationError) { @g.craft(c, "steel_sword") }
    assert_match(/forge/, e.message)
  end

  def test_components_and_salvage
    boot
    c = char
    give(c, "armory:smith_hammer")
    %w[blade guard grip pommel].each { |p| give(c, "armory:sword_#{p}") }
    @world.spawn("armory:anvil", into: c.room) unless c.room.items.any? { |i| i.proto_id == "armory:anvil" }
    res = @g.craft(c, "assembled_sword", seed: 99)
    res = @g.complete_job(c, res["id"]) if res["ends"]
    sword = c.items.find { |i| i.proto_id == "armory:built_sword" }
    if res["outcome"] == "failure"
      assert_nil sword
      return
    end
    v = @g.view(sword)
    assert_equal %w[blade guard grip pommel], v.components.keys.sort.then { |k| %w[blade guard grip pommel] & k }
    assert_equal "Steel sword", v.name.capitalize, "generated name from the blade's material"
    assert(v.mods.any? { |m| m["label"] == "blade" }, "component modifiers")
    assert_operator v.weight, :>, 0.5
    made = @g.salvage(c, sword)
    assert_equal 4, made.count { |i| i.proto_id.to_s.start_with?("armory:sword_") }, "components come back"
  end

  def test_salvage_is_never_profitable_by_default
    boot
    c = char
    give(c, "armory:iron_ingot", 3)
    give(c, "armory:smith_hammer")
    give(c, "armory:leather_strip", 1)
    3.times do
      r = @g.craft(c, "iron_dagger", seed: 5)
      @t += 25
      @g.complete_job(c, r["id"]) if r["ends"]
      d = c.items.find { |i| i.proto_id == "armory:iron_dagger" } or next
      @g.salvage(c, d)
      give(c, "armory:leather_strip", 1)
    end
    assert_operator c.items.select { |i| i.proto_id == "armory:iron_ingot" }.sum { |i| Gear::ItemData.qty(i) }, :<, 3
  end

  def test_enhancement_sockets_and_durability
    boot
    c = char
    sword = give(c, "armory:steel_sword")
    give(c, "armory:whetstone", 3)
    s0 = @g.view(sword).mods.size
    @g.enhance(c, sword, "sharpen", seed: 1)
    lvl = @g.enhancement_level(sword, "sharpen")
    assert_includes [0, 1], lvl
    if lvl == 1
      assert_equal s0 + 1, @g.view(sword).mods.size
      @g.revert_enhancement(c, sword, "sharpen")
      assert_equal 0, @g.enhancement_level(sword, "sharpen")
    end
    ruby = give(c, "armory:ruby")
    @g.attach(c, sword, ruby)
    assert_nil ruby.world, "the gem now lives in the sword"
    assert_equal 1, @g.view(sword).socketed.size
    e = assert_raises(ValidationError) { @g.attach(c, sword, give(c, "armory:ruby")) }
    assert_match(/no free gem socket/, e.message)
    back = @g.detach(c, sword, "ruby")
    assert back, "gems are kept (removal: keep)"
    assert_empty @g.view(sword).socketed
    @g.degrade(sword, 40)
    missing, = @g.repair_quote(sword)
    assert_equal 40.0, missing
  end

  def test_repair_with_materials
    boot
    c = char
    give(c, "armory:smith_hammer")
    give(c, "armory:iron_ingot", 1)
    sword = give(c, "armory:steel_sword")
    @g.degrade(sword, 50)
    @g.repair(c, sword)
    assert_equal @g.view(sword).max_durability, @g.view(sword).durability
    assert_empty c.items.select { |i| i.proto_id == "armory:iron_ingot" }
  end

  def test_loot_tables_seeded_and_nested
    boot
    a = @g.roll_loot("armory_chest", seed: 42).map(&:to_h)
    b = @g.roll_loot("armory_chest", seed: 42).map(&:to_h)
    assert_equal a, b, "seeded"
    assert(a.any? { |d| d[:proto] == "armory:iron_ingot" }, "guaranteed entry")
    odds = @g.loot_odds("bandit_pockets", samples: 2000)
    assert_operator odds["nothing"], :>, 10
    chest = @world.spawn("sanctum:chest", into: @world.room("sanctum:hall"))
    made = @g.generate_loot("armory_chest", into: chest, seed: 3)
    refute_empty made
    proto("relic", { "name" => "the relic", "gear" => { "category" => "misc", "unique" => "world" } })
    pack_ = [{ "item" => "armory:relic" }]
    t = Gear::Registry.build(@g.flat_ops, { "loot_table" => { "r" => { "guaranteed" => pack_, "entries" => [{ "nothing" => true }] } } })
    @g.instance_variable_set(:@defs, t)
    2.times { @g.generate_loot("r", into: chest, seed: 1) }
    assert_equal 1, chest.items.count { |i| i.proto_id == "armory:relic" }, "unique items exist once"
  end

  def relic_pack
    dir = File.join(@root, "content", "relics", "world")
    FileUtils.mkdir_p(dir)
    File.write(File.join(@root, "content", "relics", "pack.rb"), "# relics\n")
    File.write(File.join(dir, "relics.json"), JSON.generate(
      { "format" => 1, "key" => "relics", "name" => "Relics", "builders" => [], "reset_interval" => 0, "flags" => [], "props" => {},
        "rooms" => [{ "kind" => "room", "id" => "relics:vault", "name" => "Vault", "description" => "", "keywords" => [], "flags" => [],
                      "props" => {}, "exits" => [] }],
        "prototypes" => [{ "id" => "relics:crown", "kind" => "item", "data" => { "name" => "the Sun Crown", "value" => 500,
                                                                                    "gear" => { "category" => "misc", "unique" => "world" } } }],
        "resets" => [{ "id" => "r1", "type" => "item", "room" => "relics:vault", "proto" => "relics:crown", "limit" => 1 }] }
    ))
    PACKS + %w[relics]
  end

  def test_world_unique_items_everywhere
    boot(relic_pack)
    vault = @world.room("relics:vault")
    crown = vault.contents.find { |i| i.respond_to?(:proto_id) && i.proto_id == "relics:crown" }
    assert crown, "the reset made it"
    assert_equal [crown.id], @g.unique_holders("relics:crown")
    c = char
    @world.transfer(crown, c, actor: c, reason: :get)
    @world.reset_area(@world.areas["relics"])
    assert_equal 1, @world.each_entity.count { |e| e.is_a?(Item) && e.proto_id == "relics:crown" }, "the reset does not make a second"
    err = assert_raises(ValidationError) { @world.spawn("relics:crown", into: c) }
    assert_match(/one of a kind/, err.message)
    refute @world.spawn_allowed?("relics:crown")
    assert_empty @g.generate_loot("r", into: c) rescue nil # rubocop:disable Style/RescueModifier

    # the holder leaves the game: their save file keeps the claim
    doc = { "name" => "Ghost", "contents" => [crown.to_h.except("location")] }
    @world.destroy(crown)
    assert_empty @g.unique_holders("relics:crown"), "destroyed: free again"
    @engine.store.write_json("players/ghost.json", doc)
    @engine.shutdown!
    FileUtils.rm_f(File.join(@engine.store.root, "gear", "unique.json")) # first run of a registry: scanned from saves
    boot(relic_pack)
    assert_equal [crown.id], @g.unique_holders("relics:crown"), "found in an offline player's save file"
    assert_raises(ValidationError) { @world.spawn("relics:crown", into: char("Ula")) }
    assert_equal 0, @world.each_entity.count { |e| e.is_a?(Item) && e.proto_id == "relics:crown" }, "not reset while a player has it"

    # the claim survives a restart from its own file; staff can release a lost one
    @engine.shutdown!
    boot(relic_pack)
    assert_equal [crown.id], @g.unique_holders("relics:crown")
    assert_equal [crown.id], @g.release_all_uniques("relics:crown")
    assert @world.spawn("relics:crown", into: char("Vel"))
  end

  def test_npc_spawned_wearing_and_shop_value
    boot
    smith = @world.spawn("armory:smith", into: @world.room("armory:smithy"))
    assert_equal ["armory:linen_shirt"], @g.worn_items(smith).keys.map(&:proto_id), "NPC prototype equip: worn at spawn"
    assert(smith.items.any? { |i| i.proto_id == "armory:smith_hammer" }, "tools are carried")
    c = char
    s1 = give(c, "armory:steel_sword")
    s2 = give(c, "armory:steel_sword")
    @g.change_item(s2) { |g| g["o"] = { "quality" => "masterwork" } }
    assert_operator @g.sell_value(s2), :>, @g.sell_value(s1)
    sound = @g.sell_value(s1)
    @g.degrade(s1, 140)
    assert_in_delta sound * 0.4, @g.sell_value(s1), 1e-6, "critical condition: 40% of the value"
  end

  def test_persistence_of_items_and_jobs
    boot
    c = craftsman
    sword = give(c, "armory:steel_sword")
    @g.change_item(sword) { |g| g["o"] = { "quality" => "fine" }; g["enh"] = { "sharpen" => 2 } }
    @g.equip(c, sword)
    job = @g.craft(c, "iron_dagger", seed: 3)
    h = JSON.parse(JSON.generate(c.to_h))
    c2 = Character.from_h(h.merge("name" => "Tess"))
    s2 = c2.items.find { |i| i.proto_id == "armory:steel_sword" }
    assert_equal({ "sharpen" => 2 }, Gear::ItemData.get(s2)["enh"])
    assert_equal ["primary_hand"], Gear::ItemData.worn(s2)
    assert_equal job["id"], c2.craft_data["jobs"].first["id"]
    assert(c2.items.any? { |i| Gear::ItemData.reserved(i) == job["id"] })
    assert_empty @rpg.block(c).to_h.fetch("mods", []).select { |m| m["src"].to_s.start_with?("item:") }, "equipment bonuses are not saved"
  end

  def test_npc_bonuses_are_there_on_first_read_after_a_restart
    boot
    npc = @world.spawn("armory:bandit", into: @world.room("armory:smithy"))
    ring = @world.spawn("armory:silver_ring", into: npc)
    assert @g.equip(npc, ring)
    eq = ->(e) { @rpg.block(e).modifiers.count { |m| m.category == "equipment" } }
    before = eq.(npc)
    per = @rpg.value(npc, :perception)
    assert_operator before, :>, 0
    id = npc.id
    @engine.shutdown!
    boot
    again = @world.find(id)
    assert again.instance_variable_get(:@gear_pending), "waiting for its background turn (the loop has not run)"
    assert_equal per, @rpg.value(again, :perception), "the first read derives its bonuses"
    assert_equal before, eq.(again)
    refute again.instance_variable_get(:@gear_pending)
    assert_equal 0, @g.instance_variable_get(:@boot_refresh).count { |a| a.instance_variable_get(:@gear_pending) && a.equal?(again) }
  end

  def test_old_items_without_gear_keep_working
    boot
    c = char("Old", room: "sanctum:hall")
    lantern = @world.spawn("sanctum:lantern", into: c)
    refute @g.gear?(lantern)
    @world.transfer(lantern, c.room, actor: c, reason: :drop)
    @world.transfer(lantern, c, actor: c, reason: :get)
    assert_equal c, lantern.location
    v = @g.view(lantern)
    assert_empty v.slots
    assert_equal 0.0, v.weight
  end

  def test_schema_migration_keeps_old_data
    dir = tmpdir
    store = Store.new(dir)
    store.write_json("meta.json", { "schema" => 5, "snapshot_seq" => 3 })
    store.write_json("players/old.json", { "name" => "Old", "contents" => [{ "id" => "i-1", "name" => "a lantern", "kind" => "item" }] })
    m = Migrator.new(store)
    assert_equal (5...Migrator::CURRENT).to_a, m.migrate!
    assert_equal Migrator::CURRENT, m.schema
    assert_equal "a lantern", store.read_json("players/old.json")["contents"][0]["name"], "nothing rewritten"
    store.write_json("meta.json", { "schema" => Migrator::CURRENT + 1 })
    assert_raises(StorageError) { Migrator.new(store).migrate! }
  ensure
    store&.close rescue nil # rubocop:disable Style/RescueModifier
  end

  # -- custom names (1.0.0) ----------------------------------------------------------------------

  def run_line(actor, line, role: "player")
    out = []
    sess = Struct.new(:lines) do
      def send_line(l = "") = lines << l.to_s
      def account = nil
      def character = nil
      def gmcp(*) = nil
    end.new(out)
    verb, args = line.split(" ", 2)
    command = @engine.commands.lookup(verb, role) or return "no command #{verb}"
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: command, verb: verb, args: args.to_s)
    begin
      command.handler.call(ctx)
    rescue CommandError => e
      out << e.message
    end
    ANSI.strip(out.join("\n"))
  end

  def test_an_items_custom_name_is_its_name_everywhere
    boot
    a = char
    ring = give(a, "armory:silver_ring")
    @g.change_item(ring) { |g| g["name"] = "the Ring of Hollow Stars" }
    assert_equal "the Ring of Hollow Stars", ring.name
    assert_equal "a silver ring", ring.base_name
    assert_match(/You wear the Ring of Hollow Stars/, run_line(a, "wear ring"), "found by its keywords, named by its name")
    assert_match(/You remove the Ring of Hollow Stars/, run_line(a, "remove ring"))
    assert_match(/You drop the Ring of Hollow Stars/, run_line(a, "drop ring"))
    h = ring.to_h
    assert_equal "a silver ring", h["name"], "saved under its base name"
    back = Item.from_h(h)
    assert_equal "the Ring of Hollow Stars", back.name, "and named again when loaded"
    @g.change_item(ring) { |g| g.delete("name") }
    assert_equal "a silver ring", ring.name, "without a custom name: the original"
    plain = give(a, "armory:iron_dagger")
    assert_equal "an iron dagger", plain.name, "items without one are as before"
  end
end
