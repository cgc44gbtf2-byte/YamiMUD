# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../bundled_support"

# (1.1.1, from 1.0.36) What the world and its shops have from the start;
# buying by a full name and by the hundred; vehicles at their dealer's; and
# techniques that only do harm teach their skill.
class TestStockAndOutfits < Minitest::Test
  include BundledSupport

  def setup
    super
    full_setup
    own_pack!
    area = { "format" => 2, "key" => "depot", "name" => "Depot", "builders" => [], "reset_interval" => 0, "flags" => [], "props" => {},
             "rooms" => %w[shop yard].map { |k| { "kind" => "room", "id" => "depot:#{k}", "name" => "Depot #{k}", "description" => "Bare.", "exits" => [] } },
             "prototypes" => [], "resets" => [{ "id" => "guard", "type" => "npc", "proto" => "arena:sparrer", "room" => "depot:yard", "limit" => 1 }],
             "records" => { "shop" => { "depot" => {
               "name" => "The Depot", "room" => "depot:shop", "delivery" => "depot:yard", "currency" => "crowns", "wallet" => 10_000,
               "sells" => %w[arena:bolt arena:arrow armory:steel_sword motorpool:jeep], "stock" => { "arena:bolt" => 1000, "armory:steel_sword" => 5 },
               "max_stock" => 20, "restock_every" => 600, "restock_amount" => 5
             } } } }
    pack("depot", "")
    FileUtils.mkdir_p(File.join(@root, "content", "depot", "world"))
    File.write(File.join(@root, "content", "depot", "world", "depot.json"), JSON.generate(area))
    full_boot(%w[bundledtest depot])
    @me = full_char("Yami", "depot:shop")
    @eco.issue(to: @me, cur: "crowns", amount: 10_000_000, source: "test", force: true)
  end

  def qty(id) = @me.items.select { |i| i.proto_id == id }.sum { |i| YamiMUD::Gear::ItemData.qty(i) }

  def test_whoever_is_there_at_the_start_is_armed
    guard = @world.npcs.find { |n| n.proto_id == "arena:sparrer" }
    assert_equal %w[armory:leather_coat armory:steel_sword], guard.items.map(&:proto_id).sort, "each once"
    assert_equal 2, @g.worn_items(guard).size
    # saved bare by an earlier version: given it; one that lost only a part: not
    @world.destroy(guard.items.first)
    @g.outfit_spawned!([])
    assert_equal 1, guard.items.size
    @world.destroy(guard.items.first)
    @g.outfit_spawned!([])
    assert_equal 2, guard.items.size
    full_restart
    guards = @world.npcs.select { |n| n.proto_id == "arena:sparrer" }
    assert_equal [2], guards.map { |n| n.items.size }, "and not twice after a restart"
  end

  def test_by_its_full_name_and_by_the_hundred
    had = qty("arena:bolt")
    out = type(@me, "buy 100 crossbow bolts")
    assert_equal had + 100, qty("arena:bolt"), out
    out = type(@me, "buy steel sword")
    assert_equal 1, qty("armory:steel_sword"), out
    assert_match(/doesn't sell that/, type(@me, "buy steel bolt"), "every word counts")
  end

  def test_new_goods_open_with_their_stock_and_bulk_comes_back_in_bulk
    ge = @engine.gameplay.economy
    shop = @engine.gameplay.index.all("shop").find { |s| s["room"] == "depot:shop" }
    st = ge.state(shop)["stock"]
    st.delete("arena:bolt") # (as a world saved before it was sold has it)
    st["armory:steel_sword"] = 3
    assert_equal [1000, 3], [ge.stock(shop, "arena:bolt"), ge.stock(shop, "armory:steel_sword")]
    st["arena:bolt"] = 0
    ge.restock(shop)
    assert_equal [250, 8], [ge.stock(shop, "arena:bolt"), ge.stock(shop, "armory:steel_sword")]
    9.times { ge.restock(shop) }
    assert_equal [1000, 20], [ge.stock(shop, "arena:bolt"), ge.stock(shop, "armory:steel_sword")]
  end

  def test_a_dealer_lists_and_sells_its_vehicles
    name = @world.prototype("motorpool:jeep").name
    list = type(@me, "list")
    assert_match(/#{Regexp.escape(name)}/, list)
    out = type(@me, "buy #{name.sub(/\A(an?|the) /, '')}")
    car = @world.room("depot:yard").contents.find { |x| x.respond_to?(:proto_id) && x.proto_id == "motorpool:jeep" }
    assert car, "delivered to the yard: #{out}"
    @world.place_character(@me, @world.room("depot:yard"))
    out = type(@me, "board #{name.sub(/\A(an?|the) /, '')}")
    assert_equal car, @engine.vehicles.vehicle_of(@me), out
  end

  def test_a_technique_that_only_harms_is_practised_when_it_lands
    prepare!(@me)
    %w[energy_mastery fire_manipulation flame_projection].each { |s| @rpg.learn_skill(@me, s, force: true) if @rpg.defs.skill(s) }
    @rpg.learn_technique(@me, "flame_bolt", force: true)
    seen = []
    svc = @rpg
    old = svc.method(:award_rules)
    svc.define_singleton_method(:award_rules) { |actor, on, *a, **k| seen << [actor, on, a[2]] and old.call(actor, on, *a, **k) }
    @world.place_character(@me, @world.room("arena:yard"))
    foe = @world.spawn("bundledtest:grimjaw", into: @me.room)
    landed = 0
    @engine.events.subscribe(:combat_damage_applied) { |e| landed += 1 if e[:act].defn.id == "flame_bolt" }
    80.times do
      @c.act(@me, "flame_bolt", target: foe) if landed.zero? && @me.fighter&.current.nil?
      advance(0.25)
      @c.run_timeline
      %i[health energy].each { |r| @rpg.set_resource(@me, r, @rpg.resource_max(@me, r)) }
    rescue YamiMUD::ValidationError
      next
    end
    assert_operator landed, :>, 0
    assert_includes seen, [@me, "technique", { "techniques" => ["flame_bolt"] }]
  end
end
