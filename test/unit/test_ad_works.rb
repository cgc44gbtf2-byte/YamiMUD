# frozen_string_literal: true

require_relative "../test_helper"
require "ashen_dominion_support"

# (1.3.0) The Sealed Works and the alarms (data/works.yml,
# data/triggers.yml): the game's own use of conditions, triggers and timers.
class TestADWorks < Minitest::Test
  include AshenDominionSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    Clock.ahead = @t = 0
    ad_boot
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    Clock.ahead = 0
    super
  end

  # The timers' and triggers' clock goes with the scheduler's.
  module Clock
    class << self
      attr_accessor :ahead
    end
    self.ahead = 0
    def now = super + Clock.ahead
  end
  YamiMUD::Triggers::System.prepend(Clock)
  YamiMUD::Timers::System.prepend(Clock)

  def advance(dt)
    Clock.ahead = @t + dt
    super
  end

  def run_line(c, line)
    s = FakeSession.new(c, "player")
    c.heard.clear
    @engine.dispatcher.dispatch(s, line)
    (ANSI.strip(s.lines.join("\n")) + "\n" + c.heard.join("\n")).gsub(/\s+/, " ")
  end

  def go(c, room) = @world.place_character(c, @world.room(room))
  def skill_id = @skill_id ||= @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADLib.skill_of('hacking')")

  def hacker(name, value, civ: "iron_dominion")
    c = ad_char(name, civ: civ)
    @rpg.learn_skill(c, skill_id, force: true) unless @rpg.learned_skill?(c, skill_id)
    400.times { @rpg.skill_value(c, skill_id, :natural).to_f >= value ? break : @rpg.award_skill_xp(c, skill_id, 40) }
    c
  end

  def hatch = @world.room("ad_fields:survey_station").items.find { |i| i.proto_id == "ad_works:hatch" }
  def drones = @world.areas["ad_works"].rooms.values.flat_map(&:npcs).count { |m| m.proto_id == "ad_catalog:derelict_drone" }
  def cells(room) = @world.room(room).items.count { |i| i.proto_id == "ad_catalog:water_cell" }

  # -- the hatch: a card and a skill, or the faction's leave ------------------------------------------------

  def test_the_hatch_wants_card_and_skill_or_the_collectives_leave
    plain = ad_char("Plain")
    go(plain, "ad_fields:survey_station")
    assert_match(/card/i, run_line(plain, "use hatch"), "it says what is missing")
    assert_nil plain.room.get_exit("down")

    card_only = ad_char("Carder")
    @world.spawn("ad_works:works_card", into: card_only)
    go(card_only, "ad_fields:survey_station")
    run_line(card_only, "use hatch")
    assert_nil card_only.room.get_exit("down"), "the card alone is not enough"

    skill_only = hacker("Skiller", 20)
    go(skill_only, "ad_fields:survey_station")
    run_line(skill_only, "use hatch")
    assert_nil skill_only.room.get_exit("down"), "nor the skill alone"

    @world.spawn("ad_works:works_card", into: skill_only)
    out = run_line(skill_only, "use hatch")
    assert_match(/ladder leads down/, out)
    assert_equal "ad_works:lock", skill_only.room.get_exit("down").to
    run_line(skill_only, "down")
    assert_equal "ad_works:lock", skill_only.room.id
    assert_match(/Strip lights stutter awake/, skill_only.heard.join(" "))
  end

  def test_the_collectives_own_walk_in_and_the_hatch_closes_by_itself
    c = ad_char("Surveyor", civ: "meridian_collective")
    c.adjust_reputation("meridian_collective", 400)
    go(c, "ad_fields:survey_station")
    assert_match(/ladder leads down/, run_line(c, "use hatch"))
    assert_equal "open", @engine.interactions.state_of(hatch)
    c.heard.clear
    advance(91)
    assert_nil c.room.get_exit("down"), "the way is gone"
    assert_equal "shut", @engine.interactions.state_of(hatch)
    assert_match(/hatch slides back into place/, c.heard.join(" "))
    refute_match(/fades away/, c.heard.join(" "))
    # from below one can always leave
    go(c, "ad_works:lock")
    run_line(c, "up")
    assert_equal "ad_fields:survey_station", c.room.id
  end

  def test_the_hatch_is_shut_after_a_restart_too
    c = ad_char("Surveyor", civ: "meridian_collective")
    c.adjust_reputation("meridian_collective", 400)
    go(c, "ad_fields:survey_station")
    run_line(c, "use hatch")
    assert_equal "open", @engine.interactions.state_of(hatch)
    ad_restart
    advance(200)
    assert_equal "shut", @engine.interactions.state_of(hatch)
    assert_nil @world.room("ad_fields:survey_station").get_exit("down")
  end

  # -- the checkpoint and its terminal -------------------------------------------------------------------------

  def test_the_checkpoint_asks_for_a_friend_or_the_rota
    c = ad_char("Plain")
    go(c, "ad_works:checkpoint")
    assert_match(/Not on the rota/, run_line(c, "north"))
    assert_equal "ad_works:checkpoint", c.room.id
    c.adjust_reputation("meridian_collective", 400)
    run_line(c, "north")
    assert_equal "ad_works:control", c.room.id, "the Collective's friends may pass"
  end

  def test_a_little_hacking_writes_you_into_the_rota_for_a_while
    c = hacker("Skiller", 8)
    go(c, "ad_works:checkpoint")
    assert_match(/Not on the rota/, run_line(c, "north"))
    assert_match(/adds you to tonight's rota/, run_line(c, "use terminal"))
    run_line(c, "north")
    assert_equal "ad_works:control", c.room.id
    run_line(c, "south")
    advance(601)
    assert_match(/Not on the rota/, run_line(c, "north"), "the shift has changed")
    other = ad_char("Other")
    go(other, "ad_works:checkpoint")
    assert_match(/Not on the rota/, run_line(other, "north"), "it was for one person")
  end

  def test_a_technique_of_the_trade_does_as_well
    c = ad_char("Plain")
    go(c, "ad_works:checkpoint")
    @engine.events.publish(:technique_used, entity: c, technique: "ad_geyser", action: "ad_geyser", act: nil)
    assert_match(/Not on the rota/, run_line(c, "north"))
    @engine.events.publish(:technique_used, entity: c, technique: "ad_backdoor", action: "ad_backdoor", act: nil)
    run_line(c, "north")
    assert_equal "ad_works:control", c.room.id
    lib = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADTriggers::DATA")
    lib["triggers"]["ad_terminal_cracked"]["match"]["technique"].each { |t| refute_nil @rpg.defs.techniques[t], t }
  end

  # -- the lockdown ---------------------------------------------------------------------------------------------------

  def test_a_wrong_guess_brings_a_lockdown_that_ends_by_itself
    friend = ad_char("Friend")
    friend.adjust_reputation("meridian_collective", 400)
    c = ad_char("Plain")
    [friend, c].each { |x| go(x, "ad_works:checkpoint") }
    assert_match(/screen turns red.*Lockdown/, run_line(c, "use terminal"))
    assert_equal 1, drones
    assert_match(/shutter has dropped/, run_line(friend, "north"), "nobody passes, friend or not")
    3.times { run_line(c, "use terminal") }
    assert_equal 1, drones, "one alarm at a time"
    friend.heard.clear
    advance(121)
    assert_match(/klaxon winds down/, friend.heard.join(" "))
    assert_equal 0, drones
    run_line(friend, "north")
    assert_equal "ad_works:control", friend.room.id
  end

  def test_a_lockdown_ends_though_the_server_was_down
    c = ad_char("Plain")
    go(c, "ad_works:checkpoint")
    run_line(c, "use terminal")
    assert_equal 1, drones
    ad_restart
    advance(400)
    assert_equal 0, drones
    assert_nil @engine.timers.list.find { |t| t[:id].to_s == "ad_lockdown_ends" && t[:state].to_s == "running" } if @engine.timers.respond_to?(:list)
  end

  # -- the crate ------------------------------------------------------------------------------------------------------------

  def test_the_crate_gives_each_of_them_one_trap
    a = ad_char("Anna")
    b = ad_char("Berta")
    [a, b].each { |x| go(x, "ad_works:vault") }
    before = a.standing("meridian_collective")
    out = run_line(a, "use crate")
    assert_match(/moisture trap/, out)
    refute_match(/for other people/, out)
    3.times { assert_match(/for other people/, run_line(a, "use crate")) }
    run_line(b, "use crate")
    [a, b].each { |x| assert_equal 1, x.items.count { |i| i.proto_id == "ad_works:moisture_trap" }, x.name }
    assert_equal before + 5, a.standing("meridian_collective")
    ad_restart
    a = ad_load("Anna", "ad_works:vault")
    run_line(a, "use crate")
    assert_equal 1, a.items.count { |i| i.proto_id == "ad_works:moisture_trap" }, "nor after a restart"
  end

  # -- the condensers and the trap ----------------------------------------------------------------------------------------------

  def test_the_condensers_fill_three_cells_and_wait
    assert_equal 0, cells("ad_works:condensers")
    advance(1801)
    assert_equal 1, cells("ad_works:condensers")
    5.times { advance(1801) }
    assert_equal 3, cells("ad_works:condensers"), "no more than the trough holds"
    c = ad_char("Plain")
    go(c, "ad_works:condensers")
    run_line(c, "get cell")
    advance(1801)
    assert_equal 3, cells("ad_works:condensers")
  end

  def test_what_the_condensers_made_while_the_server_was_down
    advance(10)
    @engine.save_all!
    @engine.shutdown!
    Clock.ahead = @t += 20_000
    ad_boot
    advance(1)
    assert_operator cells("ad_works:condensers"), :<=, 3, "no endless catching up"
  end

  def test_a_moisture_trap_works_where_it_stands_and_only_when_it_is_on
    c = ad_char("Settler")
    st = @engine.construction.structure(c["ad"]["settlement"])
    yard = @world.room(st["room_keys"]["yard"])
    @world.place_character(c, yard)
    @world.spawn("ad_works:moisture_trap", into: c)
    before = cells(yard.id)
    advance(3601)
    assert_equal before, cells(yard.id), "nothing happens in a bag"
    run_line(c, "drop trap")
    advance(3601)
    assert_equal before, cells(yard.id), "it is off"
    assert_match(/It is now on/, run_line(c, "use trap"))
    4.times { advance(3601) }
    assert_equal before + 2, cells(yard.id), "two are waiting"
    run_line(c, "press trap")
    yard.items.select { |i| i.proto_id == "ad_catalog:water_cell" }.each { |i| @world.destroy(i) }
    advance(3601)
    assert_equal 0, cells(yard.id), "switched off"
  end

  # Its owner goes, and comes back days later with it in their bag.
  def test_a_moisture_trap_comes_back_with_its_owner
    c = ad_char("Settler")
    yard = @world.room(@engine.construction.structure(c["ad"]["settlement"])["room_keys"]["yard"])
    @world.place_character(c, yard)
    @world.spawn("ad_works:moisture_trap", into: c)
    advance(10)
    c.session = nil
    @engine.remove_character(c, "leaves.")
    300.times { c.world ? (sleep 0.01) && @engine.completions.drain && advance(0.1) : break }
    assert_nil c.world
    advance(200_000)
    c = ad_load("Settler", yard.id)
    before = cells(yard.id)
    run_line(c, "drop trap")
    run_line(c, "use trap")
    advance(3601)
    assert_equal before + 1, cells(yard.id)
  end

  # -- alarms ------------------------------------------------------------------------------------------------------------------------

  def test_the_siren_at_the_redline
    here = ad_char("Here")
    far = ad_char("Away")
    go(here, "ad_contested:redline_outpost")
    go(far, "ad_contested:shardfall_plateau")
    foe = @world.spawn("ad_catalog:derelict_drone", into: here.room)
    far.heard.clear
    @c.engage(here, foe)
    assert_match(/siren winds up/, far.heard.join(" "))
    far.heard.clear
    @c.disengage(here) if @c.respond_to?(:disengage)
    @c.engage(here, foe)
    refute_match(/siren/, far.heard.join(" "), "once in five minutes")
  end

  # -- the whole ----------------------------------------------------------------------------------------------------------------------

  def test_everything_is_sound_and_shown_to_builders
    assert_empty @engine.triggers.respond_to?(:problems) ? @engine.triggers.problems : []
    ids = ad_data("triggers")
    ids["triggers"].each_key { |id| refute_nil @engine.triggers.find(id), id }
    ids["timers"].each_key { |id| refute_nil @engine.timers.definition(id), id }
    ids["conditions"].each_key { |id| refute_nil @engine.conditions.find(id), id }
  end

  def test_no_room_of_the_old_world_is_changed
    seed = JSON.parse(File.read(File.join(ROOT, "content/ashen_dominion/world/ad_fields.json")))
    refute_match(/ad_works/, JSON.generate(seed))
  end
end
