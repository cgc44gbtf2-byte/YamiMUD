# frozen_string_literal: true

require_relative "../test_helper"
require "ashen_dominion_support"

# (1.0.36) What a beginner can always buy (data/outfitting.yml), and that
# fighting teaches what one fights with.
class TestADOutfitting < Minitest::Test
  include AshenDominionSupport

  CAPITALS = %w[ad_kharn ad_hollowmere ad_meridian ad_frontier].freeze
  AMMO = %w[pistol_rounds rifle_rounds heavy_slugs shotgun_shells bone_arrows throwing_knives].freeze
  ROOMS = { "ad_kharn:muster_yard" => "ad_kharn:engine_works", "ad_hollowmere:hall_of_whispers" => "ad_wastes:windbreak_canyon",
            "ad_meridian:grand_concourse" => "ad_meridian:hangar_deck", "ad_frontier:concord_square" => "ad_frontier:motor_pool" }.freeze

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    ad_boot
  end

  def teardown
    @engine&.shutdown!
    super
  end

  def run_line(c, line)
    s = FakeSession.new(c, "player")
    @engine.dispatcher.dispatch(s, line)
    ANSI.strip(s.lines.join("\n"))
  end

  def shops(area) = @engine.gameplay.index.all("shop").select { |s| s["room"].to_s.start_with?("#{area}:") }
  def proficiencies = YAML.load_file(File.join(ROOT, "content/ashen_dominion/data/proficiencies.yml")).values.grep(Hash).flat_map(&:to_a).select { |_, p| p.is_a?(Hash) }
  def pay(c, n) = @eco.issue(to: c, cur: "drams", amount: n, source: "test", force: true)

  def test_every_capital_sells_everything_a_proficiency_starts_with
    kits = proficiencies.flat_map { |_, p| Array(p["kit"]) }.map { |k| k.split("*").first }.uniq
    assert_operator kits.size, :>, 30
    CAPITALS.each do |a|
      sold = shops(a).flat_map { |s| Array(s["sells"]) }
      assert_empty kits - sold, "#{a} lacks"
      AMMO.each { |x| assert(shops(a).any? { |s| s["stock"].to_h["ad_catalog:#{x}"].to_i >= 500 }, "#{a}: #{x} in quantity") }
    end
  end

  def test_whatever_shoots_can_be_fed
    fires = @engine.gameplay.index.all("shop").flat_map { |s| Array(s["sells"]) }.uniq.filter_map { |i| @world.prototype(i)&.data&.dig("gear", "weapon", "class") }.uniq
    needs = fires.flat_map { |k| (@g.defs.weapon_class(k)&.[]("profiles") || {}).values.filter_map { |p| p.dig("ammo", "type") } }.uniq
    has = AMMO.map { |x| @world.prototype("ad_catalog:#{x}").data.dig("gear", "ammo", "type") }
    assert_empty needs - has
  end

  def test_a_hundred_rounds_at_a_time
    c = ad_char("Buyer", civ: "iron_dominion", profs: %w[archery])
    pay(c, 5000)
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    had = c.items.select { |i| i.proto_id == "ad_catalog:bone_arrows" }.sum { |i| Gear::ItemData.qty(i) }
    out = run_line(c, "buy 100 bone arrows")
    assert_equal had + 100, c.items.select { |i| i.proto_id == "ad_catalog:bone_arrows" }.sum { |i| Gear::ItemData.qty(i) }, out
  end

  def test_each_capital_has_a_first_vehicle_and_a_first_mech_anyone_can_drive
    ROOMS.each_with_index do |(room, yard), i|
      ["patched trike", "training mech"].each_with_index do |name, j|
        c = ad_char("Driver#{(97 + i).chr}#{(97 + j).chr}", profs: %w[healing])
        pay(c, 1500)
        @world.place_character(c, @world.room(room))
        list = run_line(c, "list")
        assert_match(/\d+ +a #{name} +\d+ drams/, list, room)
        out = run_line(c, j.zero? ? "buy #{name}" : "buy #{list[/(\d+) +a #{name}/, 1]}")
        v = @world.room(yard).contents.find { |x| x.respond_to?(:proto_id) && x.proto_id == "ad_outfitters:#{name.tr(' ', '_')}" }
        assert v, "#{room}: #{out}"
        @world.place_character(c, @world.room(yard))
        out = run_line(c, "board #{name}")
        assert_equal c, @engine.vehicles.controller(v), "#{yard}: #{out}"
        way = @world.room(yard).exits.values.map(&:direction).first
        assert_match(/'start' powers it up/, run_line(c, way.to_s))
        run_line(c, "dismount")
        c.move_to(nil)
        v.move_to(nil)
      end
    end
  end

  # A server's saved shop knows nothing of goods added since.
  def test_goods_added_by_an_update_are_in_stock_and_ammunition_comes_back_in_bulk
    ge = @engine.gameplay.economy
    shop = @engine.gameplay.index.all("shop").find { |s| s["room"] == "ad_kharn:muster_yard" }
    st = ge.state(shop)["stock"]
    st.delete("ad_catalog:bone_arrows")
    st["ad_catalog:vibro_saber"] = 3
    assert_equal 1000, ge.stock(shop, "ad_catalog:bone_arrows")
    assert_equal 3, ge.stock(shop, "ad_catalog:vibro_saber"), "the rest is as it was"
    st["ad_catalog:bone_arrows"] = 0
    ge.restock(shop)
    assert_equal 250, ge.stock(shop, "ad_catalog:bone_arrows")
    assert_equal 8, ge.stock(shop, "ad_catalog:vibro_saber")
    9.times { ge.restock(shop) }
    assert_equal [1000, 53], [ge.stock(shop, "ad_catalog:bone_arrows"), ge.stock(shop, "ad_catalog:vibro_saber")]
  end

  # Until 1.0.36 whoever stood in the world at a start had bare hands and no
  # armour until killed and back.
  def test_creatures_there_at_the_start_have_their_weapons_and_armour
    armed = @world.npcs.select { |n| n.proto_id && Array(@world.prototype(n.proto_id)&.[]("equip")).any? }
    assert_operator armed.size, :>, 40
    # (all of it with them, and something of it worn: a sapper's charges aren't)
    bare = armed.reject { |n| n.items.size >= Array(@world.prototype(n.proto_id)["equip"]).size && @g.worn_items(n).any? }
    assert_empty bare.map(&:proto_id)
    korva = @world.npcs.find { |n| n.proto_id == "ad_catalog:drill_champion" }
    assert_equal 2, korva.items.size, "once"
    # one saved bare by an earlier version; one that has lost only a part
    raider = @world.npcs.find { |n| n.proto_id == "ad_catalog:reaver_raider" }
    raider.items.dup.each { |i| @world.destroy(i) }
    @world.destroy(korva.items.first)
    @g.outfit_spawned!([])
    assert_equal [2, 1], [raider.items.size, korva.items.size]
  end

  # An existing world's opponents get a release's new balance as they next
  # appear; one a builder changed doesn't.
  def test_a_world_seeded_earlier_gets_the_new_balance_unless_builders_changed_it
    id = "ad_catalog:drill_champion"
    now = @world.prototype(id)
    want = JSON.parse(JSON.generate(now.data.slice("stats", "resources")))
    before = { "stats" => now.data["stats"].transform_values { 22 }, "resources" => { "health" => { "max" => 190 } } } # (1.0.10 to 1.0.35)
    spawn_it = lambda do |change = {}|
      proto = YamiMUD::Prototype.from_h({ "id" => id, "kind" => "npc", "data" => JSON.parse(JSON.generate(now.data.merge(before).merge(change))) })
      @engine.events.publish(:before_reset_spawn, area: nil, reset: {}, room: @world.room("ad_kharn:drill_hall"), prototype: proto)
      proto.data
    end
    assert_equal want, spawn_it.call.slice("stats", "resources")
    mine = spawn_it.call("name" => "Korva the Changed")
    assert_equal 190, mine.dig("resources", "health", "max"), "a builder's is left alone"
    stronger = spawn_it.call("resources" => { "health" => { "max" => 200 } })
    assert_equal 200, stronger.dig("resources", "health", "max")
  end

  # -- training ---------------------------------------------------------------------------------

  def full(c) = %i[health stamina energy].each { |r| @rpg.set_resource(c, r, @rpg.resource_max(c, r)) }

  # Two raiders fought by whatever `each` does; what the skills grew by.
  def fight(c, *skills)
    was = skills.to_h { |s| [s, @rpg.skill_value(c, s).to_f] }
    road = @world.room("ad_wastes:old_highway")
    @world.place_character(c, road)
    2.times do
      foe = @world.spawn("ad_catalog:reaver_raider", into: road)
      @c.engage(c, foe)
      [c, foe].each { |x| @c.kick_auto(x) }
      80.times do
        break unless foe.world && @c.alive?(foe)

        full(c)
        yield foe if block_given?
        advance(0.5)
        @c.run_timeline
      end
      @c.leave(c, reason: :left) if c.fighter&.engagement
      @world.destroy(foe) if foe.world
    end
    skills.to_h { |s| [s, @rpg.skill_value(c, s).to_f - was[s]] }
  end

  def test_bare_hands_and_knuckles_teach_unarmed_combat
    c = prepare!(ad_char("Fister", profs: %w[unarmed_combat]))
    @g.worn_items(c).keys.select { |i| @g.view(i).weapon }.each { |i| @g.unequip(c, i) }
    assert_operator fight(c, "unarmed_combat")["unarmed_combat"], :>, 5, "ordinary punches"
    wraps = c.items.find { |i| i.proto_id == "ad_catalog:knuckle_wraps" }
    advance(400)
    @g.equip(c, wraps, force: true)
    got = fight(c, "unarmed_combat")
    assert_operator got["unarmed_combat"], :>, 5, "and with wraps on"
  end

  # An aether art that only harms was no practice before 1.0.36.
  def test_techniques_teach_what_they_belong_to
    { "pyrokinesis" => "fire_manipulation", "energy_manipulation" => "energy_manipulation", "telekinesis" => "telekinesis",
      "mech_piloting" => "mech_piloting", "geokinesis" => "earth_manipulation" }.each_with_index do |(prof, skill), i|
      c = prepare!(ad_char("Arts#{(97 + i).chr}", profs: [prof]))
      acts = @c.usable_actions(c).select { |a| Array(@rpg.technique_actions[a.id]).any? { |t| t.skills.key?(skill) } }
      acts = acts.sort_by { |a| a["kind"] == "attack" ? 0 : 1 }
      refute_empty acts, prof
      got = fight(c, skill) do |foe|
        a = acts.find { |x| @c.cooldown_left(@c.combatant_of(c), x) <= 0 }
        @c.act(c, a, target: a["kind"] == "attack" ? foe : c) if a && !c.fighter&.busy?
      rescue ValidationError
        nil
      end
      assert_operator got[skill], :>, 5, "#{prof} by its techniques"
      c.move_to(nil)
    end
  end

  # Every proficiency that fights has something in a fight that teaches it.
  def test_every_proficiency_with_attacks_is_taught_by_a_hit_or_a_technique
    none = proficiencies.reject do |id, p|
      skill = p["reuse"] || id
      rules = Array(@rpg.defs.skill(skill)&.skill&.[]("practice"))
      Array(p["abilities"]).empty? || rules.any? { |r| %w[combat_hit combat_defense technique treat].include?(r["on"].to_s) }
    end
    assert_empty none.map(&:first)
  end
end
