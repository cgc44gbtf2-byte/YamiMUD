# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../extraction_support"

# Resource extraction (docs/EXTRACTION.md): extraction and delivery,
# shared quantities, limits, tools, requirements, costs, interruption,
# disconnection, overflow, quality, permissions, fees, world rules.
class TestExtraction < Minitest::Test
  include ExtractionSupport

  SURE = "extraction_policy base_chance: 1.0, min_chance: 1.0, max_chance: 1.0, crit_chance: 0.0\n"

  def sure_boot(extra_pack = "", packs: PACKS, config: {})
    pack("xtest", SURE + extra_pack)
    xboot(packs + %w[xtest], config)
  end

  # -- optional ---------------------------------------------------------------------------------

  def test_dormant_without_the_pack_and_old_gathering_unchanged
    pack("nodes", "")
    FileUtils.mkdir_p(File.join(@root, "content", "nodes", "world"))
    File.write(File.join(@root, "content", "nodes", "world", "grove.json"), JSON.generate(
      { "format" => 2, "key" => "grove", "name" => "Grove", "builders" => [], "flags" => [], "props" => {},
        "rooms" => [{ "kind" => "room", "id" => "grove:glade", "name" => "Glade", "description" => "A glade.", "keywords" => [],
                      "flags" => [], "props" => {}, "exits" => [] }],
        "prototypes" => [{ "id" => "grove:bush", "kind" => "item", "data" => { "name" => "a berry bush", "keywords" => %w[bush berry],
                                                                                   "flags" => ["no_take"], "resource" => { "yields" => "grove:berry", "amount" => 1, "quantity" => 5, "max" => 5 } } },
                         { "id" => "grove:berry", "kind" => "item", "data" => { "name" => "a berry", "keywords" => ["berry"] } }],
        "resets" => [{ "id" => "b", "type" => "item", "proto" => "grove:bush", "room" => "grove:glade", "limit" => 1 }] }))
    xboot(%w[example worldkit nodes])
    refute @ex.active?
    a = player("Alice", "grove:glade")
    assert_match(/You gather a berry/, act(a, "gather bush"), "the 0.9.0 gather is untouched")
    assert_match(/nothing to extract/, act(a, "deposits"))
    assert_match(/aren't doing anything/, act(a, "stop"))
    assert_match(/Health|resources|Resources|no resources/i, act(a, "resources"), "resources is still the RPG command")
    @engine.save_all!
    refute @engine.store.list("extraction/deposits").any?
  end

  # -- extracting ---------------------------------------------------------------------------------

  def test_mining_delivers_items_and_takes_exactly_that_from_the_deposit
    sure_boot
    a = miner
    before = qty("quarry_vein")
    ev = watch(:resource_extracted, :extraction_started, :extraction_stopped)
    assert_match(/set to work/, act(a, "mine vein x4"))
    assert @ex.busy?(a)
    assert_equal 0, ore_total(a), "nothing before the first cycle ends"
    work(60)
    refute @ex.busy?(a)
    taken = before - qty("quarry_vein")
    assert_equal taken.round, ore_total(a), "every unit taken is an item, and every item came out of the deposit"
    assert_equal 4, ev[:resource_extracted].size
    assert_equal ev[:resource_extracted].sum { |e| e[:amount] }, taken.round
    assert_equal :done, ev[:extraction_stopped].last[:reason]
    item = a.items.find { |i| i.proto_id == "wilds:iron_ore" }
    assert_equal "iron_ore", item["resource"]
    assert item["purity"].between?(0, 100)
    assert_includes %w[poor common fine superior pristine], item["quality"]
    assert_includes %w[poor standard fine superior exceptional], item.gear.dig("o", "quality"), "the equipment system's quality, for crafting"
  end

  def test_players_share_one_deposit_and_it_never_goes_below_zero
    sure_boot("configure_deposit_type :iron_vein, capacity: 5, extractors: 0\n")
    a = miner("Alice")
    b = miner("Bob")
    act(a, "mine vein x10")
    act(b, "mine vein x10")
    work(200)
    assert_equal 0, qty("quarry_vein").floor
    assert_operator qty("quarry_vein"), :>=, 0
    assert_equal 5, ore_total(a) + count_of(b, "wilds:iron_ore") + count_of(b, "wilds:copper_ore"), "five units, however they were shared"
    assert_match(/nothing left/, act(a, "mine vein"))
  end

  def test_simultaneous_finishes_cannot_over_extract
    sure_boot("configure_deposit_type :iron_vein, capacity: 3, extractors: 0\nconfigure_extraction_resource :iron_ore, yield: [3, 3]\n" \
              "configure_extraction_resource :copper_ore, yield: [3, 3]\n")
    players = %w[Ann Ben Cat Dan].map { |n| miner(n) }
    players.each { |p| act(p, "mine vein") } # all four finish in the same tick
    work(30)
    got = players.sum { |p| count_of(p, "wilds:iron_ore") + count_of(p, "wilds:copper_ore") }
    assert_equal 3, got
    assert_equal 0.0, qty("quarry_vein")
  end

  def test_a_take_never_exceeds_what_is_left
    sure_boot
    @ex.admin("test", "quarry_vein", "set", 3)
    res = @ex.defs.resource("iron_ore")
    got = @ex.take(nil, dep("quarry_vein"), res, 10, 0, by: "test", deliver: false)
    assert_equal 3, got[:units]
    assert_equal 0.0, qty("quarry_vein")
    assert_equal 0, @ex.take(nil, dep("quarry_vein"), res, 5, 0, by: "test", deliver: false)[:units]
  end

  def test_a_cycle_delivers_nothing_to_someone_who_is_not_there
    sure_boot
    a = miner
    before = qty("quarry_vein")
    act(a, "mine vein x3")
    @world.place_character(a, room("wilds:trailhead")) # (moved by some means that announces nothing)
    work(60)
    assert_equal before, qty("quarry_vein")
    assert_equal 0, ore_total(a)
    refute @ex.busy?(a)
  end

  def test_extractor_limit_counts_everyone_working
    sure_boot("configure_deposit_type :iron_vein, extractors: 1\n")
    a = miner("Alice")
    b = miner("Bob")
    act(a, "mine vein x3")
    assert_match(/as many people working it/, act(b, "mine vein"))
    act(a, "stop")
    assert_match(/set to work/, act(b, "mine vein"))
  end

  def test_tools_requirements_and_costs
    sure_boot("configure_extraction_activity :mining, requires: { stat: :strength, min: 999 }\n")
    a = player("Alice", "wilds:quarry")
    assert_match(/You need a pick/, act(a, "mine vein"))
    give(a, "wilds:pickaxe")
    assert_match(/Strength/, act(a, "mine vein"), "a classless requirement, from the statistics")
    @engine.shutdown!
    sure_boot
    a = miner
    @engine.rpg.consume(a, "stamina", @engine.rpg.resource_value(a, "stamina"), partial: true)
    assert_match(/too tired/, act(a, "mine vein"))
  end

  def test_each_cycle_spends_effort_and_wears_the_tool
    sure_boot
    a = miner
    pick = a.items.find { |i| i.proto_id == "wilds:pickaxe" }
    sta = @engine.rpg.resource_value(a, "stamina")
    dur = @engine.gear.view(pick).durability
    act(a, "mine vein x2")
    work(30)
    assert_operator @engine.rpg.resource_value(a, "stamina"), :<, sta
    assert_operator @engine.gear.view(pick).durability, :<, dur
  end

  # Equipment a mount carries works for activities that allow it (logging:
  # mounted), and a vehicle's for those that allow vehicles (mining), the
  # vehicle running; never the other way round.
  def test_mounted_and_vehicle_equipment
    sure_boot
    a = player("Alice", "wilds:forest")
    axe = @world.spawn("wilds:woodaxe", into: room("wilds:depot"))
    steed = Struct.new(:items, :name).new([axe], "a horse") # (what a mount or vehicle carries)
    bio = true
    @ex.define_singleton_method(:vehicle_of) { |_c| steed }
    vs = @engine.vehicles
    vs.define_singleton_method(:biological?) { |_v| bio }
    vs.define_singleton_method(:operational?) { |_v| true }
    assert_match(/begin to chop/, act(a, "chop grove"), "the axe on the mount")
    act(a, "stop")
    bio = false
    assert_match(/need an axe/, act(a, "chop grove"), "logging doesn't take a vehicle's equipment")
  end

  def test_fishing_uses_bait_and_without_bait_cannot
    sure_boot
    a = player("Alice", "wilds:riverbank")
    give(a, "wilds:rod")
    assert_match(/You need a tin of worms/, act(a, "fish"))
    give(a, "wilds:bait")
    give(a, "wilds:bait")
    act(a, "fish x5")
    work(120)
    assert_equal 0, count_of(a, "wilds:bait"), "one bait a cast"
    assert_equal 2, count_of(a, "wilds:trout") + count_of(a, "wilds:muddy_trout")
  end

  # -- interruption and disconnection ------------------------------------------------------------

  def test_moving_away_stops_without_a_yield
    sure_boot
    a = miner
    before = qty("quarry_vein")
    act(a, "mine vein x5")
    act(a, "south")
    work(60)
    refute @ex.busy?(a)
    assert_equal before, qty("quarry_vein")
    assert_equal 0, ore_total(a)
  end

  def test_disconnecting_never_duplicates
    sure_boot
    a = miner
    before = qty("quarry_vein")
    act(a, "mine vein x5")
    @engine.events.publish(:character_logout, character: a)
    work(60)
    assert_equal before, qty("quarry_vein")
    assert_equal 0, ore_total(a)
    refute @ex.person(a).proj, "nothing left to resume"
    @engine.events.publish(:character_login, character: a)
    refute @ex.busy?(a)
  end

  def test_a_fight_stops_extraction
    sure_boot
    a = miner
    act(a, "mine vein x5")
    eng = Struct.new(:members).new({ a.id => Struct.new(:actor).new(a) })
    @engine.events.publish(:combat_started, engagement: eng)
    refute @ex.busy?(a)
    assert_match(/in a fight/, heard(a))
  end

  def test_hot_reboot_resumes_and_crash_drops
    sure_boot
    a = miner
    act(a, "mine vein x3")
    assert @ex.person(a).proj
    xrestart(PACKS + %w[xtest], hot: true)
    a = reload_player("Alice", "wilds:quarry") # (a hot reboot restores sessions: no login, the same items)
    @engine.events.publish(:character_restored, character: a, session: nil)
    assert @ex.busy?(a), "a hot reboot carries on"
    work(60)
    assert_operator ore_total(a), :>, 0
    act(a, "mine vein x3")
    xrestart(PACKS + %w[xtest])
    a = miner("Alice")
    @engine.events.publish(:character_login, character: a)
    refute @ex.busy?(a)
    assert_match(/interrupted/, heard(a))
  end

  # -- overflow ----------------------------------------------------------------------------------

  def full_hands!
    @world.instance_variable_set(:@transfer_guard, lambda { |_e, dest, _actor, reason|
      raise YamiMUD::ValidationError, "full" if dest.is_a?(YamiMUD::Character) && reason == :extraction
    })
  end

  def test_overflow_drop_puts_it_on_the_ground
    sure_boot("extraction_policy overflow: :drop\n")
    a = miner
    full_hands!
    before = qty("quarry_vein")
    act(a, "mine vein")
    work(20)
    on_floor = floor_count("wilds:quarry", "wilds:iron_ore") + floor_count("wilds:quarry", "wilds:copper_ore")
    assert_operator on_floor, :>, 0
    assert_equal (before - qty("quarry_vein")).round, on_floor
    assert_match(/at your feet/, heard(a))
  end

  def test_overflow_refuse_takes_nothing
    sure_boot("extraction_policy overflow: :refuse\n")
    a = miner
    full_hands!
    before = qty("quarry_vein")
    act(a, "mine vein")
    work(20)
    assert_equal before, qty("quarry_vein"), "what can't be carried stays in the deposit"
    assert_equal 0, floor_count("wilds:quarry", "wilds:iron_ore")
    assert_match(/can't carry/, heard(a))
  end

  # -- access and permissions ----------------------------------------------------------------------

  def test_licences_and_fees_and_world_rules_apply_to_everyone
    sure_boot
    a = miner
    assert_match(/licence/, act(a, "quarry face"))
    give(a, "wilds:licence")
    assert_match(/set to work|begin/, act(a, "quarry face")) # (fee: no currency in this world, so free)
    act(a, "stop")
    @world.define_singleton_method(:restricted?) { |r, flag| flag == "no_extraction" && r.id == "wilds:quarry" }
    assert_match(/isn't allowed/, act(a, "mine vein"))
    s = player("Sam", "wilds:quarry", role: "admin")
    give(s, "wilds:pickaxe")
    assert_match(/isn't allowed/, act(s, "mine vein"), "staff and owners don't bypass the world")
  end

  def test_owners_private_deposits_and_access_rules
    sure_boot(<<~RUBY)
      configure_deposit :quarry_vein, owner: "c:c-bob", access: { public: false }
      configure_deposit :oakwood, access: { rules: %w[claim] }
      extraction_access_rule(:claim) { |c, _d, _api| c.name == "Cara" ? true : "The Guild claims this grove." }
    RUBY
    a = miner("Alice")
    b = miner("Bob")
    assert_match(/isn't yours/, act(a, "mine vein"))
    assert_match(/set to work/, act(b, "mine vein"))
    f = player("Fay", "wilds:forest")
    give(f, "wilds:woodaxe")
    assert_match(/Guild claims/, act(f, "chop grove"))
    c = player("Cara", "wilds:forest")
    give(c, "wilds:woodaxe")
    refute_match(/claims/, act(c, "chop grove"))
    act(c, "stop")
    @engine.events.subscribe(:before_extract, owner: :test) { |e| e.cancel!("The war closes the woods.") if e[:deposit] == "oakwood" }
    assert_match(/war closes/, act(c, "chop grove"), "any system may still refuse (claims, territory, war)")
  end

  def test_fees_are_charged_per_unit_taken
    pack("xtest", SURE)
    xboot(%w[example worldkit rpg resources equipment economy extraction xtest])
    skip "no currency in the economy pack" unless (cur = @engine.economy.default_currency(room("wilds:quarry")))
    a = miner
    give(a, "wilds:licence")
    @engine.economy.reward(a, cur, 100, source: "test")
    money = @engine.economy.carried(a, cur)
    before = qty("quarry_face")
    act(a, "quarry face x2")
    work(60)
    units = (before - qty("quarry_face")).round
    assert_operator units, :>, 0
    assert_equal money - units, @engine.economy.carried(a, cur), "one a unit, for exactly what was taken"
  end

  # (1.0.9) An object that is a deposit (the scrapyard's wrecked cart: an
  # item prototype with "deposit" data). Before 1.0.9 the prototype check
  # demanded a room or area of every deposit, so the cart's deposit was
  # dropped with a warning and nothing could be salvaged from it.
  def test_an_object_deposit_is_salvaged_where_it_stands
    sure_boot
    cart = @world.room("wilds:scrapyard").contents.find { |i| i.respond_to?(:proto_id) && i.proto_id == "wilds:wreck" }
    assert cart, "the cart is placed"
    a = player("Alice", "wilds:scrapyard")
    give(a, "wilds:crowbar")
    assert_match(/wrecked cart/, act(a, "deposits"))
    assert_match(/begin to salvage a wrecked cart/, act(a, "salvage cart x2"))
    work(60)
    scrap = a.items.count { |i| i.proto_id == "wilds:scrap" }
    assert_operator scrap, :>, 0, "scrap from the cart"
    # an object deposit can't name a room of its own
    err = assert_raises(YamiMUD::ValidationError) { YamiMUD::Extraction.check_object_deposit!({ "type" => "wreck", "room" => "wilds:depot" }) }
    assert_match(/where the object is/, err.message)
  end

  # -- discovery -----------------------------------------------------------------------------------

  def test_concealed_deposits_are_found_only_by_their_methods_tools_or_maps
    sure_boot
    a = miner
    refute_match(/gem pocket/, act(a, "deposits"))
    refute(a.session.gmcps.any? { |p, d| p == "Extraction.Deposits" && d.to_s.include?("gem") }, "nor in GMCP")
    act(a, "survey")
    work(10)
    refute_match(/gem pocket/, act(a, "deposits"), "a survey doesn't find what is concealed")
    b = miner("Bob")
    give(b, "wilds:detector")
    assert_match(/gem pocket/, act(b, "deposits"), "a detecting tool shows it")
    c = player("Cara", "wilds:depot")
    map = give(c, "wilds:survey_map")
    assert_match(/gem pocket/, act(c, "deposits study map"))
    assert @ex.known?(c, dep("gem_pocket"))
    refute_nil map
  end

  def test_hidden_deposits_are_found_by_prospecting
    sure_boot(<<~RUBY)
      deposit :buried, type: :iron_vein, room: "wilds:quarry", name: "a buried seam", visibility: :hidden, discovery: { difficulty: 0 }
    RUBY
    a = miner
    refute_match(/buried seam/, act(a, "deposits"))
    10.times do
      break if @ex.known?(a, dep("buried"))

      act(a, "prospect")
      work(10)
    end
    assert @ex.known?(a, dep("buried"))
    assert_match(/buried seam/, act(a, "deposits"))
    b = miner("Bob")
    refute_match(/buried seam/, act(b, "deposits"), "what one finds is theirs")
    assert_match(/no buried|There is no/, act(b, "mine buried"))
  end

  def test_discoveries_can_be_shared_with_a_party
    sure_boot("deposit :buried, type: :iron_vein, room: \"wilds:quarry\", name: \"a buried seam\", visibility: :hidden\n",
              packs: PACKS + %w[parties])
    a = miner
    b = player("Bob", "wilds:trailhead")
    @ex.reveal(a, dep("buried"), by: "test")
    assert_match(/not in a party/, act(a, "deposits share seam"))
    act(a, "party invite bob")
    act(b, "party accept")
    assert_match(/tell your party/, act(a, "deposits share seam"))
    assert @ex.known?(b, dep("buried"))
  end

  def test_estimates_get_closer_with_skill
    sure_boot
    a = miner
    lo, hi = @ex.estimate(a, dep("quarry_vein"))
    @engine.rpg.set_base(a, "perception", 1000) rescue nil # rubocop:disable Style/RescueModifier
    lo2, hi2 = @ex.estimate(a, dep("quarry_vein"))
    assert_operator hi2 - lo2, :<=, hi - lo
    q = qty("quarry_vein").floor
    assert lo <= q && q <= hi
  end

  # -- restoring and environment ----------------------------------------------------------------------

  def test_overworked_grove_is_deforested_and_replanting_restores_it
    sure_boot("configure_deposit_type :oak_grove, capacity: 10\nconfigure_extraction_resource :oak, yield: [2, 2]\n")
    a = player("Alice", "wilds:forest")
    give(a, "wilds:woodaxe")
    act(a, "chop grove x4")
    work(80)
    assert_operator dep("oakwood").fraction, :<, 0.3
    assert @engine.environment.condition?(room("wilds:forest"), "deforested")
    give(a, "wilds:shovel")
    give(a, "wilds:sapling")
    act(a, "replant grove")
    work(20)
    assert_operator dep("oakwood").fraction, :>=, 0.6
    refute @engine.environment.condition?(room("wilds:forest"), "deforested")
  end

  # -- configuration -----------------------------------------------------------------------------------

  def test_commands_are_content_and_config
    sure_boot("configure_extraction_activity :mining, command: :dig, aliases: %w[excavate]\n",
              config: { "extraction" => { "commands" => { "resources" => "nodes" } } })
    a = miner
    assert_match(/set to work/, act(a, "dig vein"))
    act(a, "stop")
    assert_match(/set to work/, act(a, "excavate vein"))
    act(a, "stop")
    assert_match(/rust-red vein/, act(a, "nodes"))
    refute_equal :extraction, @engine.commands.find("mine")&.owner
  end
end
