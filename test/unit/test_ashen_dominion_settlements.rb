# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"

# Ashen Dominion's starter settlements and the Frontier Survival Handbook
# (docs/games/ASHEN_DOMINION.md#starter-settlements): allocation (once, by
# region, never past the account's share), the construction system's own
# structures and checks, the territory claim, protection, respawn, the
# handbook's chapters and its directions from the real exits, persistence.
class TestAshenDominionSettlements < Minitest::Test
  include AshenDominionSupport

  def cs = @engine.construction
  def homestead(c) = cs.structure(ad_state(c)["settlement"])
  def yard(c) = @world.room(homestead(c)["room_keys"]["yard"])
  def shelter(c) = @world.room(homestead(c)["room_keys"]["shelter"])
  def homesteads = cs.structures.select { |s| %w[ad_homestead ad_homestead_hold].include?(s["blueprint"]) }
  def authored?(room_id)
    @authored ||= Dir[File.expand_path("../../content/ashen_dominion/world/*.json", __dir__)].flat_map { |f| JSON.parse(File.read(f))["rooms"].map { |r| r["id"] } }
    @authored.include?(room_id)
  end

  # Walks a route as a player would type it.
  def walk(c, dirs) = dirs.each { |d| act(c, d) }

  def directions(c)
    out = act(c, "handbook 15")
    out[/the walking directions in order: ([a-z, ]+)\)/, 1].split(", ")
  end

  def test_each_character_gets_one_homestead_outside_their_capital_as_construction_structures
    ad_boot
    starts = {}
    ad_data("civilizations").each_with_index do |(civ, cdef), i|
      c = ad_char("Settler#{%w[a b c][i]}", civ: civ)
      st = homestead(c)
      assert st, "#{civ}: a homestead"
      assert_equal "c:#{c.id}", st["owner"]
      assert st["protected"], "protected while new"
      assert_equal cdef["start"], c.room.id, "the start is still the capital"
      trailheads = ad_data("settlements")["trailheads"][civ].map { |t| t["room"] }
      assert_includes trailheads, st["ad_trailhead"], "#{civ}: by its own capital"
      # the rooms are the construction system's, not authored ones
      st["rooms"].each do |rid|
        refute authored?(rid), "#{rid} is not an authored room"
        assert @world.room(rid), rid
      end
      %w[ad_catalog:claim_marker ad_catalog:water_condenser ad_catalog:station_fabricator].each do |fx|
        assert(yard(c).contents.any? { |i| i.respond_to?(:proto_id) && i.proto_id == fx }, "#{civ}: #{fx}")
      end
      assert(shelter(c).contents.any? { |i| i.respond_to?(:proto_id) && i.proto_id == "ad_catalog:homestead_strongbox" })
      assert shelter(c).flag?("bed")
      assert @world.env(shelter(c))["indoors"], "the shelter is shelter"
      starts[civ] = st["ad_trailhead"]
    end
    assert_equal 3, starts.values.uniq.size, "each civilization's frontier is its own"
    authored?("x")
    assert_equal 205, @authored.size, "the authored world: 200, and the five of the Sealed Works"
    assert_operator (@world.rooms.map(&:id).count { |id| id.start_with?("ad_") } - 205), :>=, 3 * 2 + 3, "settlement rooms are counted apart"
  end

  def test_rows_grow_and_homesteads_spread_over_both_trailheads
    ad_boot
    names = %w[Aa Bb Cc Dd Ee Ff Gg]
    chars = names.map { |n| ad_char("Row#{n.downcase}", civ: "meridian_collective") }
    sts = chars.map { |c| homestead(c) }
    assert_equal sts.size, sts.map { |s| s["id"] }.uniq.size, "seven homesteads, none shared"
    by_head = sts.group_by { |s| s["ad_trailhead"] }
    assert_equal 2, by_head.size, "both trailheads are used"
    assert_operator (by_head.values.map(&:size).max - by_head.values.map(&:size).min), :<=, 1, "evenly"
    rows = cs.structures.select { |s| s["blueprint"] == "ad_homestead_row" }
    assert_operator rows.size, :>=, 3, "rows are added as they fill"
    rows.each do |r|
      assert_equal "gov:meridian_collective", r["owner"]
      assert r["protected"]
    end
    # every one of them can be walked to from the capital, by the directions
    chars.each do |c|
      @world.place_character(c, @world.room("ad_meridian:grand_concourse"))
      walk(c, directions(c))
      assert_equal yard(c), c.room, "#{c.name} arrives by the handbook's directions"
    end
  end

  def test_a_homestead_is_granted_once_and_never_beyond_the_accounts_share
    ad_boot
    c = ad_char("Once")
    first = ad_state(c)["settlement"]
    3.times { @engine.events.publish(:character_login, character: c) }
    c["ad"] = c["ad"].merge("done" => c["ad"]["done"] - %w[settlement complete])
    @engine.events.publish(:character_login, character: c)
    assert_equal first, ad_state(c)["settlement"]
    assert_equal 1, homesteads.count { |s| s["owner"] == "c:#{c.id}" }
    # a lost homestead is not granted again by logging in
    cs.admin_remove!("test", homestead(c))
    c["ad"] = c["ad"].merge("done" => c["ad"]["done"] - %w[settlement complete])
    @engine.events.publish(:character_login, character: c)
    assert_equal 0, homesteads.count { |s| s["owner"] == "c:#{c.id}" }, "no second grant"
    # an account's characters: at most its share
    max = ad_data("settlements")["max_per_account"]
    alts = Array.new(max + 1) do |i|
      a = Character.new(id: "c-alt#{i}", name: "Alt#{%w[a b c d e f][i]}", account_name: "farmer")
      a["ad"] = { "civ" => "iron_dominion", "proficiencies" => %w[mining salvaging], "stats" => { "strength" => 10, "durability" => 10 },
                  "companion" => "bulwark_hound", "heirloom" => "kharn_greatblade" }
      @world.place_character(a, @world.room("ad_kharn:muster_yard"))
      @rpg.ensure_stats(a)
      a.session = NotesSupport::Sess.new([], a, [], nil, [])
      @engine.events.publish(:character_login, character: a)
      a
    end
    assert_equal max, homesteads.count { |s| s["ad_account"] == "farmer" }
    assert_equal "account limit", ad_state(alts.last)["settlement_refused"]
  end

  # A character made before settlements (1.0.6) gets its homestead and
  # handbook at its next login, and isn't welcomed as a new character again.
  def test_an_existing_character_receives_its_homestead_and_handbook_once
    ad_boot
    c = ad_char("Veteran")
    homestead_id = ad_state(c)["settlement"]
    cs.admin_remove!("test", homestead(c))
    c.items.select { |i| i.proto_id == "ad_catalog:frontier_handbook" }.each { |b| @world.destroy(b) }
    c["ad"] = c["ad"].merge("done" => c["ad"]["done"] - %w[settlement handbook]).reject { |k, _| k.start_with?("settlement") }
    c.heard.clear
    @engine.events.publish(:character_login, character: c)
    refute_equal homestead_id, ad_state(c)["settlement"]
    assert_equal "c:#{c.id}", homestead(c)["owner"]
    assert_equal 1, c.items.count { |i| i.proto_id == "ad_catalog:frontier_handbook" }
    assert(c.heard.any? { |l| l.include?("registered a homestead to you") })
    refute(c.heard.any? { |l| l.include?("You wake in") }, "no second welcome")
    2.times { @engine.events.publish(:character_login, character: c) }
    assert_equal 1, homesteads.count { |s| s["owner"] == "c:#{c.id}" }
    # a lost handbook comes back at login
    c.items.select { |i| i.proto_id == "ad_catalog:frontier_handbook" }.each { |b| @world.destroy(b) }
    @engine.events.publish(:character_login, character: c)
    assert_equal 1, c.items.count { |i| i.proto_id == "ad_catalog:frontier_handbook" }
  end

  def test_homesteads_and_rows_cannot_be_built_by_hand_and_rows_take_nothing_else
    ad_boot
    c = ad_char("Builder")
    @eco.issue(to: c, cur: "drams", amount: 5000, source: "test", force: true)
    @world.place_character(c, @world.room("ad_wastes:caravan_way"))
    err = assert_raises(ValidationError) { cs.plan!(c, cs.defs.blueprint("ad_homestead"), c.room, dir: "east") }
    assert_match(/granted/, err.message)
    row = @world.room(homestead(c)["site"])
    @world.place_character(c, row)
    err = assert_raises(ValidationError) { cs.plan!(c, cs.defs.blueprint("ad_dune_shelter"), row, dir: row.exits.key?("north") ? "south" : "north") }
    refute_nil err
    other = ad_char("Neighbour")
    assert_raises(ValidationError) { cs.admin_owner!(other, homestead(c), "c:#{other.id}") }
    assert_raises(ValidationError) { cs.dismantle!(other, homestead(c)) }
    assert_equal 0, cs.damage!(homestead(c), 100), "protected: no damage"
  end

  def test_the_owner_claims_names_upgrades_expands_and_wakes_there
    ad_boot
    c = ad_char("Owner")
    @eco.issue(to: c, cur: "drams", amount: 5000, source: "test", force: true)
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    walk(c, directions(c))
    assert_equal yard(c), c.room
    t = @engine.territories.territory(ad_state(c)["settlement_territory"])
    assert t, "the claim is registered on arrival"
    assert_equal "c:#{c.id}", t.controller
    assert_equal "protected", t.state, "protected from conquest while new"
    assert_equal "ad_homestead", t.type.id
    # water from the condenser
    @rpg.set_resource(c, :hydration, 30)
    act(c, "drink")
    assert_operator @rpg.resource_value(c, :hydration), :>, 30
    # a name
    act(c, "build rename #{homestead(c)['id']} Sandreach")
    assert_equal "Sandreach", homestead(c)["name"]
    assert_match(/Settlement:\s+Sandreach/, act(c, "handbook 15"))
    # upgrade and an annex, through the ordinary construction commands
    {"ad_catalog:alloy_scrap" => 30, "ad_catalog:carbon_composite" => 20, "ad_catalog:ashsteel_ingot" => 4}.each { |p, n| give(c, p, n) }
    out = act(c, "build upgrade #{homestead(c)['id']}")
    p = cs.instance_variable_get(:@projects).values.find { |x| x["structure"] == homestead(c)["id"] && x["kind"] == "upgrade" }
    assert p, out
    cs.admin_complete!("test", p)
    assert_equal "ad_homestead_hold", homestead(c)["blueprint"]
    assert homestead(c)["room_keys"]["cistern"], "the hold's new room"
    out = act(c, "build plan homestead annex east")
    pa = cs.instance_variable_get(:@projects).values.find { |x| x["blueprint"] == "ad_homestead_annex" }
    assert pa, out
    cs.admin_complete!("test", pa)
    annex = @world.room(homestead(c)["room_keys"].find { |k, _| k.start_with?("annex") }&.last.to_s)
    assert annex, "the annex is part of the homestead"
    assert_includes @engine.territories.at(annex), t, "and of its claim"
    # respawn
    act(c, "respawn settlement")
    assert_equal shelter(c).id, c["home"]
    assert_match(/wake in A Dug-Out Shelter|wake in A Fused-Sand Hall/, act(c, "respawn"))
    act(c, "respawn capital")
    assert_equal "ad_kharn:barracks", c["home"]
  end

  def test_protection_ends_on_time
    ad_boot
    c = ad_char("Expiring")
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    walk(c, directions(c))
    st = homestead(c)
    st["ad_intro"]["until"] = Time.now.to_f - 1
    @engine.scheduler.run_due
    @t += 400
    @engine.scheduler.run_due
    refute homestead(c)["protected"], "the structure can be damaged again"
    assert_equal "claimed", @engine.territories.territory(ad_state(c)["settlement_territory"]).state
    assert_operator cs.damage!(homestead(c), 10), :>, 0
  end

  # An owner offline when protection ends: the structure and the territory
  # are both released, found from persistent records, and the owner is
  # told once at their next login.
  def test_protection_ends_for_an_offline_owner
    ad_boot
    c = ad_char("Absent")
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    walk(c, directions(c))
    id = ad_state(c)["settlement"]
    tid = ad_state(c)["settlement_territory"]
    assert_equal tid, homestead(c)["ad_territory"], "the structure records its territory"
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    @engine.save_character(c)
    ad_restart # (she is not logged in again)
    refute(@world.players.any? { |p| p.name == "Absent" }, "offline")
    st = cs.structure(id)
    assert st["ad_intro"]["until"], "the deadline survives a restart"
    assert_equal "protected", @engine.territories.territory(tid).state
    st["ad_intro"]["until"] = Time.now.to_f - 1
    @t += 400
    @engine.scheduler.run_due
    refute cs.structure(id)["protected"]
    assert_equal "claimed", @engine.territories.territory(tid).state, "the territory is released too, owner offline"
    b = ad_load("Absent")
    @engine.events.publish(:character_login, character: b)
    @engine.events.publish(:character_login, character: b)
    assert_equal 1, b.heard.count { |l| l.include?("protection has ended") }, "told once, at login"
  end

  # A territory an earlier version left protected after its homestead's
  # protection ended (no recorded link) is found and released.
  def test_a_territory_left_protected_is_released
    ad_boot
    c = ad_char("Stuck")
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    walk(c, directions(c))
    tid = ad_state(c)["settlement_territory"]
    st = homestead(c)
    # as 1.0.7 left it: no record, no link, the structure released, the
    # territory still protected (by the settlers' introduction)
    st.delete("ad_territory")
    st.delete("ad_intro")
    st.delete("ad_protected_until")
    st.delete("protected")
    assert_equal "protected", @engine.territories.territory(tid).state
    @t += 400
    @engine.scheduler.run_due
    assert_equal "claimed", @engine.territories.territory(tid).state
  end

  # -- protection hardening (1.0.9) -------------------------------------------------------------------------

  def settle(name)
    c = ad_char(name)
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    walk(c, directions(c))
    c
  end

  def expire!(c)
    homestead(c)["ad_intro"]["until"] = Time.now.to_f - 1
    @t += 400
    @engine.scheduler.run_due
  end

  def territory(c) = @engine.territories.territory(ad_state(c)["settlement_territory"])

  # Another territory of the same owner (and of the same type) is never
  # taken for the homestead's, even when the recorded id is lost or points
  # at it: the homestead's territory must contain its yard.
  def test_only_the_homesteads_own_territory_is_released
    ad_boot
    c = settle("Holder")
    own = territory(c)
    other = nil
    %w[ad_wastes:bone_flats ad_wastes:mirage_oasis ad_wastes:glassfields ad_wastes:sunscar_ridge].each do |rid|
      @world.place_character(c, @world.room(rid))
      other = @engine.territories.found!(c, "ad_homestead", "Holder's Outpost #{rid[-4..]}")
      break
    rescue YamiMUD::ValidationError
      next
    end
    assert other, "a second holding of the same type"
    @engine.territories.change_state!(other, "protected", by: "staff:Ada", why: "event zone", force: true)
    # a recorded id that points at the wrong holding is not believed
    homestead(c)["ad_territory"] = other.id
    expire!(c)
    assert_equal "claimed", own.state, "the homestead's own territory is released"
    assert_equal "protected", other.state, "the other holding is untouched"
    assert_equal own.id, homestead(c)["ad_territory"], "the link is corrected"
  end

  # Staff protection is never lifted: of the structure or the territory,
  # applied during the introduction or after it.
  def test_administrator_protection_is_never_removed
    ad_boot
    a = settle("Guarded")
    b = settle("Shielded")
    cs.admin_protect!("staff:Ada", homestead(a), true) # (staff re-protect the structure during its introduction)
    @engine.territories.change_state!(territory(b), "claimed", by: "staff:Ada", why: "review", force: true)
    @engine.territories.change_state!(territory(b), "protected", by: "staff:Ada", why: "event", force: true)
    expire!(a)
    expire!(b)
    assert homestead(a)["protected"], "staff's structure protection stays"
    assert_equal "admin", homestead(a)["ad_intro"]["structure"]
    assert_equal "claimed", territory(a).state, "its territory was the introduction's: released"
    refute homestead(b)["protected"], "B's structure protection was the introduction's"
    assert_equal "protected", territory(b).state, "staff's territory protection stays"
    # after the introduction: staff protect again; the timer never lifts it
    @engine.territories.change_state!(territory(a), "protected", by: "staff:Ada", why: "later", force: true)
    cs.admin_protect!("staff:Ada", homestead(b), true)
    3.times { @t += 400; @engine.scheduler.run_due }
    assert_equal "protected", territory(a).state
    assert homestead(b)["protected"]
  end

  # 1.0.7 and 1.0.8 left homesteads without an intro record. Reconciled:
  # a territory whose last protection was the settlers' introduction is
  # released; one whose protection was staff's (or isn't on record) stays.
  def test_territories_left_by_earlier_releases_are_reconciled_safely
    ad_boot
    a = settle("Oldtimer")
    b = settle("Oldguard")
    [a, b].each do |c|
      st = homestead(c)
      st.delete("ad_intro")
      st.delete("protected")
      st.delete("ad_territory") if c == a # (1.0.7 recorded no link)
    end
    @engine.territories.change_state!(territory(b), "claimed", by: "staff:Ada", why: "x", force: true)
    @engine.territories.change_state!(territory(b), "protected", by: "staff:Ada", why: "dispute", force: true)
    @t += 400
    @engine.scheduler.run_due
    assert_equal "claimed", territory(a).state
    assert_equal "protected", territory(b).state
    @engine.save_all!
    ad_restart
    a2 = ad_load("Oldtimer")
    b2 = ad_load("Oldguard")
    @t += 400
    @engine.scheduler.run_due
    assert_equal "claimed", @engine.territories.territory(ad_state(a2)["settlement_territory"]).state
    assert_equal "protected", @engine.territories.territory(ad_state(b2)["settlement_territory"]).state, "still, after a restart"
  end

  # -- the handbook --------------------------------------------------------------------------------------------

  def test_the_handbook_is_bound_complete_and_uses_real_commands
    ad_boot
    c = ad_char("Reader")
    book = c.items.find { |i| i.proto_id == "ad_catalog:frontier_handbook" }
    assert book
    v = @g.view(book)
    assert v.bind
    assert v.no_trade
    assert v.no_drop
    assert v.no_destroy
    titles = ["Getting Started and Basic Commands", "Character Statistics", "Proficiencies and Abilities", "Combat and Equipment",
              "Survival, Hydration and Environmental Hazards", "Companions and Mounts", "Heirlooms and Equipment Advancement",
              "Resource Extraction and Crafting", "Economy, Banking and Trading", "Vehicles and Mechs", "Property and Construction",
              "Factions and Territorial Warfare", "Parties and Cooperative Gameplay", "Achievements and Character Progression",
              "Directions to Your Settlement"]
    pages = book["doc"]["pages"]
    assert_equal 15, pages.size
    titles.each_with_index { |t, i| assert pages[i].start_with?("Chapter #{i + 1}: #{t}"), t }
    # every command it quotes is one the game has
    words = pages.join("\n").scan(/'([a-z]+)[^']*'/).flatten.uniq - %w[x]
    missing = words.reject { |w| @engine.commands.lookup(w, "player") || %w[north south east west up down northeast].include?(w) }
    assert_empty missing, "commands the handbook names that don't exist"
    # read through the notes system, chapter 15 current
    out = act(c, "read handbook 15")
    assert_match(/Directions to Your Settlement/, out)
    assert_match(/Settlement:\s+#{Regexp.escape(homestead(c)['name'])}/, out)
    # lost: replaced, never doubled
    act(c, "handbook replace")
    assert_equal 1, c.items.count { |i| i.proto_id == "ad_catalog:frontier_handbook" }
    @world.destroy(book)
    act(c, "handbook replace")
    assert_equal 1, c.items.count { |i| i.proto_id == "ad_catalog:frontier_handbook" }
    assert_match(/Directions to Your Settlement/, act(c, "read handbook 15"))
  end

  def all_handbooks
    out = []
    @world.each_item { |i| out << i if i.proto_id == "ad_catalog:frontier_handbook" }
    out
  end

  # A copy put in a bag, a strongbox or anywhere else is recovered, never
  # duplicated.
  def test_replacing_the_handbook_recovers_a_mislaid_copy_and_never_duplicates
    ad_boot
    c = ad_char("Mislaid")
    book = c.items.find { |i| i.proto_id == "ad_catalog:frontier_handbook" }
    bag = @world.spawn("armory:backpack", into: c)
    act(c, "put handbook in backpack")
    assert_equal bag, book.location, "in her bag"
    assert_match(/already have|returned/, act(c, "handbook replace"))
    assert_equal 1, all_handbooks.size
    # in her shelter's strongbox
    @world.place_character(c, shelter(c))
    box = shelter(c).contents.find { |i| i.respond_to?(:proto_id) && i.proto_id == "ad_catalog:homestead_strongbox" }
    @world.transfer(book, box)
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    assert_match(/returned to you/, act(c, "handbook replace"))
    assert_equal c, book.location
    assert_equal 1, all_handbooks.size
    # at login too
    @world.transfer(book, box)
    @engine.events.publish(:character_login, character: c)
    assert_equal c, book.location
    assert_equal 1, all_handbooks.size
  end

  # A copy that was out of reach when a new one was issued (in storage that
  # wasn't loaded) is superseded: withdrawn when it surfaces.
  def test_a_superseded_copy_is_withdrawn_when_it_surfaces
    ad_boot
    c = ad_char("Hoarder")
    current = c.items.find { |i| i.proto_id == "ad_catalog:frontier_handbook" }
    old = @world.spawn("ad_catalog:frontier_handbook", into: shelter(c).contents.find { |i| i.respond_to?(:proto_id) && i.proto_id == "ad_catalog:homestead_strongbox" })
    old["ad_owner"] = c.id
    old["ad_serial"] = "0ld"
    act(c, "handbook replace")
    assert old.world.nil? || !all_handbooks.include?(old), "the old copy is withdrawn"
    assert_equal [current], all_handbooks
    bag = @world.spawn("armory:backpack", into: @world.room("ad_kharn:muster_yard"))
    old2 = @world.spawn("ad_catalog:frontier_handbook", into: bag)
    old2["ad_owner"] = c.id
    old2["ad_serial"] = "0ld"
    @world.transfer(bag, c) # (it surfaces: her old pack, picked up)
    @world.transfer(old2, c)
    assert_equal [current], all_handbooks
    assert(c.heard.any? { |l| l.include?("crumbles") })
    # the one copy keeps its identity across a restart
    @engine.save_character(c)
    ad_restart
    b = ad_load("Hoarder")
    @engine.events.publish(:character_login, character: b)
    assert_equal 1, all_handbooks.size
    assert_equal ad_state(b)["handbook_serial"], all_handbooks.first["ad_serial"]
  end

  def test_directions_follow_the_world_as_it_is
    ad_boot
    c = ad_char("Pathfinder")
    before = directions(c)
    assert_equal %w[south south west], before.first(3)
    # the road is cut: the directions say so rather than send them wrong
    gate = @world.room("ad_kharn:gate")
    exit_s = gate.remove_exit("south")
    assert_match(/no way is known/, act(c, "handbook 15"))
    # a new way opens (a staff-built track from the gate straight to the
    # row): the directions take it
    row = @world.room(homestead(c)["site"])
    @world.link(gate, "southwest", row)
    after = directions(c)
    assert_equal %w[south southwest north], after
    refute_equal before, after
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    walk(c, after)
    assert_equal yard(c), c.room
    gate.remove_exit("southwest")
    gate.add_exit(exit_s)
    assert_equal before, directions(c)
    # concealed exits are never given
    refute_match(/hidden|secret/i, act(c, "handbook 15"))
  end

  def test_the_handbook_follows_a_moved_settlement
    ad_boot
    c = ad_char("Mover")
    old = homestead(c)
    before = directions(c)
    # staff move the homestead to another (here: a newer one built for them)
    other = ad_char("Spare")
    spare = homestead(other)
    @engine.construction.admin_owner!("staff", old, "gov:iron_dominion")
    @engine.construction.admin_owner!("staff", spare, "c:#{c.id}")
    out = act(c, "handbook 15")
    assert_match(/Settlement:\s+Spare's Homestead/, out)
    refute_equal before, directions(c)
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    walk(c, directions(c))
    assert_equal @world.room(spare["room_keys"]["yard"]), c.room
    assert_equal spare["id"], ad_state(c)["settlement"], "the record follows the move"
  end

  # -- persistence ------------------------------------------------------------------------------------------------

  def test_ownership_survives_restart_copyover_and_reload
    ad_boot
    c = ad_char("Keeper")
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    walk(c, directions(c))
    id = ad_state(c)["settlement"]
    tid = ad_state(c)["settlement_territory"]
    rooms = homestead(c)["rooms"]
    @engine.save_character(c)
    ad_restart
    b = ad_load("Keeper")
    st = cs.structure(id)
    assert_equal "c:#{b.id}", st["owner"]
    assert_equal rooms, st["rooms"]
    rooms.each { |r| assert @world.room(r), "#{r} after a restart" }
    assert_equal "c:#{b.id}", @engine.territories.territory(tid).controller
    @engine.events.publish(:character_login, character: b)
    assert_equal 1, homesteads.count { |s| s["owner"] == "c:#{b.id}" }, "no second homestead"
    assert_equal 1, b.items.count { |i| i.proto_id == "ad_catalog:frontier_handbook" }, "no second book"
    @engine.save_character(b)
    ad_restart(hot: true)
    d = ad_load("Keeper")
    assert_equal "c:#{d.id}", cs.structure(id)["owner"]
    @engine.loader.reload("ashen_dominion")
    assert_equal "c:#{d.id}", cs.structure(id)["owner"]
    assert_match(/Directions to Your Settlement/, act(d, "handbook 15"))
  end
end
