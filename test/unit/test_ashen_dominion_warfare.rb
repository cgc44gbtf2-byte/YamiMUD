# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"

# (1.0.10) A whole war in the Ashen Dominion, through players' commands
# (docs/games/ASHEN_DOMINION.md#factions-territory-and-warfare): companies
# founded, a declaration on the Reavers, preparation, objectives captured
# (a capture point by standing on it, a control point by working it, the
# Reavers' stronghold only once its garrison is beaten), holdings changing
# hands, a defensive structure raised and fortified, the war won and its
# rewards paid once; then a second war between players, with offline
# protection and a holding taken from its owners. The capitals and the
# Concord stay protected throughout. The garrison is fought at its own
# strength by prepared characters.
class TestAshenDominionWarfare < Minitest::Test
  include AshenDominionSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
  end

  def boot
    ad_boot
    @ws = @engine.warfare
    @ws.clock = -> { 1_800_000_000.0 + @t }
    @engine.territories.clock = -> { 1_800_000_000.0 + @t }
    @engine.properties.clock = -> { 1_800_000_000.0 + @t }
    @engine.construction.clock = -> { 1_800_000_000.0 + @t }
  end

  def room(id) = @world.room(id)
  def go(cs, id) = Array(cs).each { |c| @world.place_character(c, room(id)) }
  def holder(ter) = @engine.territories.controller_of(ter)
  def objective(id) = @ws.objective_state(id)
  def offline!(c) = c.session = nil
  def online!(c) = c.session = NotesSupport::Sess.new([], c, [], nil, [])

  # Time passes in steps (the warfare tick runs on the scheduler).
  def wait(seconds, step: 5)
    (seconds / step).ceil.times { advance(step) }
  end

  # Works an objective (as a player keeps at it) until `faction` holds it,
  # or the limit passes. Returns the seconds it took.
  def take(c, oid, faction, limit: 1200)
    start = @t
    until objective(oid)["owner"] == faction || @t - start > limit
      act(c, "war capture")
      wait(30)
    end
    @t - start
  end

  # Prepared characters fight what stands in the room until it falls (or time runs out).
  def fight(cs, protos, limit: 900)
    foes = -> { cs.first.room.npcs.select { |n| protos.include?(n.proto_id) && n.world } }
    start = @t
    until foes.call.empty? || @t - start > limit
      cs.each do |c|
        next if @c.engaged?(c) || !foes.call.first

        @c.engage(c, foes.call.first)
        @c.act(c, "attack", target: foes.call.first)
      end
      play(1)
    end
    foes.call
  end

  # Fighting time: the combat timeline and the scheduler both run.
  def play(seconds)
    (seconds * 2).to_i.times do
      run_for(0.5)
      @engine.scheduler.run_due
    end
  end

  def test_a_war_for_the_reach_from_declaration_to_rewards
    boot
    # (1.0.35: one known fight; over eight seeds two characters beat the
    # garrison 8 times in rounds, 6 in the hybrid mode)
    seed = 977
    @c.seed_source = ->(_id) { seed += 1 }
    a = prepare!(ad_char("Ares"))
    b = prepare!(ad_char("Bel"))
    d = ad_char("Dax", civ: "meridian_collective")
    [a, b, d].each { |c| @eco.issue(to: c, cur: "drams", amount: 5000, source: "test", force: true) }

    # protected ground: no war, claims or fighting in the capitals and the Concord
    go([a, b], "ad_kharn:muster_yard")
    refute @c.pvp_allowed?(room("ad_kharn:muster_yard"))
    refute @c.pvp_allowed?(room("ad_frontier:concord_square"))
    assert_match(/can't|not|no /i, act(a, "territory found ad_settlement Kharnhold"))
    assert_nil(@engine.territories.at(room("ad_kharn:muster_yard")).find { |t| t.type.id == "ad_settlement" })
    refute(@ws.defs.all(:objective).values.any? { |o| o["room"].to_s.start_with?("ad_kharn:", "ad_hollowmere:", "ad_meridian:", "ad_frontier:") },
           "no objective in a capital or the Concord")

    # a company, and its declaration on the Reavers
    assert_match(/You found Ashwalkers and lead it/, act(a, "faction create Ashwalkers"))
    act(a, "faction invite Bel")
    assert_match(/You join Ashwalkers/, act(b, "faction accept ashwalkers"))
    assert_match(/War is declared \((w\d+)\)/, act(a, "war declare dune reavers rule:aetherite_war"))
    war = @ws.live_wars.first
    assert_equal "preparing", war["phase"], "the preparation comes first"
    go([a, b], "ad_contested:shardfall_plateau")
    assert_match(/isn.t being fought right now/, act(a, "war capture"), "nothing is taken while the sides prepare")
    wait(31 * 60, step: 30)
    assert_equal "active", war["phase"]
    assert_equal 7, war["objectives"].size, "every objective in the reach is in play"

    # a capture point: stand on it
    take(a, "shardfall_beacon", "ashwalkers")
    assert_equal "ashwalkers", objective("shardfall_beacon")["owner"]
    wait(65) # (held for the rule's capture duration, a minute)
    assert_equal "faction:ashwalkers", holder("shardfall"), "Shardfall changes hands"
    # a supply depot: stand on it (it feeds the holders' war: supplies are handed in there)
    go([a, b], "ad_contested:supply_depot")
    take(a, "reach_depot_stores", "ashwalkers")
    wait(65)
    assert_equal "faction:ashwalkers", holder("reach_depot")

    # the stronghold: its garrison holds it until beaten
    go([a, b], "ad_contested:thornwall_fort")
    act(a, "war capture")
    wait(150)
    refute_equal "ashwalkers", objective("thornwall_keep")["owner"], "not while its garrison stands"
    left = fight([a, b], %w[ad_catalog:reaver_sentry])
    assert_empty left, "two prepared characters beat the garrison at its own strength"
    take(a, "thornwall_keep", "ashwalkers")
    assert_equal "ashwalkers", objective("thornwall_keep")["owner"], "taken once its garrison is beaten: #{objective('thornwall_keep')}"

    # three holdings: the war is won, and its rewards are paid once
    wait(60)
    ended = @ws.wars.find { |w| w["id"] == war["id"] }
    assert_equal "ended", ended["phase"], ended.slice("phase", "score", "captures").inspect
    assert_equal %w[victory attackers], ended.values_at("outcome", "winner"), ended["why"]
    assert_equal %w[c-ares c-bel], ended.dig("recipients", "winners").sort
    paid = [a, b].map { |c| drams(c) - 5000 }
    assert(paid.all?(&:positive?), "winners and contributors are paid: #{paid}")
    wait(600)
    assert_equal paid, [a, b].map { |c| drams(c) - 5000 }, "once"
    assert_equal "faction:ashwalkers", holder("thornwall")

    # a defensive structure raised on held ground, and fortified
    # (the war's next round is between players: Saltborn on the Ashwalkers)
    assert_match(/You found Saltborn/, act(d, "faction create Saltborn"))
    wait(13 * 3600, step: 600) # the Reavers' cooldown, and Saltborn's own protection set aside by declaring
    assert_match(/newcomer protection/, @ws.participant_refusal(d, :capture).to_s) # (1.0.26: not while protected)
    d["ad_newcomer_until"] = nil # (those hours have passed: protection runs on the wall clock)
    assert_match(/War is declared/, act(d, "war declare ashwalkers rule:aetherite_war"))
    w2 = @ws.live_wars.find { |w| w["id"] != war["id"] }
    wait(31 * 60, step: 30)
    assert_equal "active", w2["phase"]
    # offline protection: nobody of the Ashwalkers is online, so nothing of theirs can be taken
    go(d, "ad_contested:shardfall_plateau")
    [a, b].each { |c| offline!(c) }
    take(d, "shardfall_beacon", "saltborn", limit: 300)
    assert_equal "ashwalkers", objective("shardfall_beacon")["owner"], "offline protection"
    assert_match(/offline protection/, act(d, "war capture") + objective("shardfall_beacon")["blocked"].to_s)
    # with a defender back, it can be fought over, and taken
    online!(a)
    go(a, "ad_kharn:muster_yard")
    take(d, "shardfall_beacon", "saltborn")
    assert_equal "saltborn", objective("shardfall_beacon")["owner"]
    wait(65)
    assert_equal "faction:saltborn", holder("shardfall"), "a holding taken from its owners"
    assert_equal "faction:ashwalkers", holder("thornwall"), "and only that one"
    # a defensive structure, raised for the company on the reach ground, in play in the war
    go(a, "ad_contested:cinder_pass")
    { "ashsteel_ingot" => 4, "alloy_scrap" => 6 }.each { |p, n| n.times { @world.spawn("ad_catalog:#{p}", into: a) } }
    @world.spawn("ad_catalog:multitool", into: a)
    @g.inventory_changed(a)
    pid = act(a, "build plan ad_watch_tower north for faction")[/project (p\d+)/, 1]
    assert pid, "a watch tower planned for the company"
    act(a, "build start #{pid}")
    assert_match(/You give 4 x an ashsteel ingot, 6 x a piece of alloy scrap/, act(a, "build contribute"))
    40.times do
      break if @engine.construction.project(pid)["status"] == "completed"

      act(a, "build work")
      wait(10)
    end
    tower = @engine.construction.owned_by("faction:ashwalkers").find { |x| x["blueprint"] == "ad_watch_tower" }
    assert tower, "the tower stands"
    oid = tower["objective"]
    assert_includes w2["objectives"], oid, "a fortification on the reach ground is fought over"
    # fortified with water handed in at the company's depot
    go(a, "ad_contested:supply_depot")
    4.times { @world.spawn("ad_catalog:water_cell", into: a) }
    @g.inventory_changed(a)
    assert_match(/Water for Ashwalkers/, act(a, "faction deposit water"))
    go(a, "ad_contested:cinder_pass")
    assert_match(/fortified \(330\)/, act(a, "war fortify watch tower"))
    assert_equal [330, 330], tower.values_at("max", "durability")
    # besieged: breaching charges bought at the outpost break it down a charge at a time
    go(d, "ad_contested:redline_outpost")
    6.times { act(d, "buy charge") }
    assert_equal 6, d.items.count { |i| i.proto_id == "ad_catalog:breaching_charge" }
    go(d, "ad_contested:cinder_pass")
    took = take(d, oid, "saltborn", limit: 300)
    assert_equal "ashwalkers", objective(oid)["owner"], "not taken while it stands and its holders defend it (#{took} s)"
    left = []
    a.heard.clear
    @engine.events.publish(:construction_damaged, structure: tower["id"], amount: 1, type: "weather", durability: 329, by: nil, source: "decay")
    refute_match(/horn sounds/, a.heard.join, "wind and weather are no attack")
    6.times do
      act(d, "war siege watch tower charge")
      left << tower["durability"]
      wait(10)
    end
    assert_equal left.sort.reverse, left, "the siege progresses: #{left}"
    assert_equal 0, left.last, "breached"
    assert_equal 1, a.heard.join("\n").scan(/horn sounds from the watch tower/).size, "its alarm (1.3.0), once in three minutes"
    refute(d.items.any? { |i| i.proto_id == "ad_catalog:breaching_charge" }, "each charge is spent")
    # its defender gone, the breach is taken: the tower is Saltborn's objective now
    go(a, "ad_contested:supply_depot")
    take(d, oid, "saltborn")
    assert_equal "saltborn", objective(oid)["owner"]

    # the capitals were never part of it
    refute(@ws.wars.any? { |w| Array(w["territories"]).any? { |t| t.to_s.end_with?("_capital") } })
  end
end
