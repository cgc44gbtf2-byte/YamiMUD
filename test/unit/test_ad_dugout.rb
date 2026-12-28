# frozen_string_literal: true

require_relative "../test_helper"
require "ashen_dominion_support"

# The homestead's dug-out (1.0.33): what its description names is there,
# and a hatch covers it.
class TestADDugout < Minitest::Test
  include AshenDominionSupport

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
    ANSI.strip(s.lines.join("\n")).gsub(/\s+/, " ")
  end

  def st(c) = @engine.construction.structure(c["ad"]["settlement"])
  def room(c, key) = @world.room(st(c)["room_keys"][key])
  def things(c) = room(c, "shelter").items.map(&:proto_id).tally
  FURNISHED = { "ad_catalog:homestead_strongbox" => 1, "ad_dugout:cot" => 1, "ad_dugout:lamp" => 1 }.freeze

  def test_the_furniture_is_there_and_works
    c = ad_char("Digger")
    assert_equal FURNISHED, things(c)
    @world.place_character(c, room(c, "yard"))
    run_line(c, "down")
    assert_same room(c, "shelter"), c.room, "a new shelter is open"
    assert_match(/cot.*lamp/i, run_line(c, "look"))
    assert_match(/You sleep on a canvas cot/, run_line(c, "sleep on cot"))
    assert_match(/You wake/, run_line(c, "wake"))
    assert_match(/You rest on a canvas cot/, run_line(c, "rest"), "what is there, before the ground")
    run_line(c, "stand")
    lamp = c.room.items.find { |i| i.proto_id == "ad_dugout:lamp" }
    assert lamp.flag?("light")
    run_line(c, "operate lamp douse")
    refute lamp.flag?("light")
    run_line(c, "operate lamp light")
    assert lamp.flag?("light")
    run_line(c, "get cot")
    assert_equal FURNISHED, things(c), "it stays"
  end

  def test_the_hatch
    c = ad_char("Digger")
    other = ad_char("Stranger")
    [c, other].each { |x| @world.place_character(x, room(c, "yard")) }
    assert_match(/covered/, run_line(c, "cover"))
    assert_match(/already closed/, run_line(c, "cover"))
    run_line(c, "down")
    assert_same room(c, "yard"), c.room, "closed is closed"
    assert_match(/isn't yours to work/, run_line(other, "uncover"))
    assert_match(/isn't yours to work/, run_line(other, "open hatch"))
    assert_match(/You lock the hatch/, run_line(c, "lock hatch"))
    assert_match(/You unlock the hatch.*You open the hatch/, run_line(c, "uncover"))
    run_line(c, "down")
    assert_same room(c, "shelter"), c.room
    assert_match(/covered/, run_line(c, "cover"), "from inside too")
    assert_match(/You open the hatch/, run_line(c, "open hatch"))
    @world.place_character(c, @world.room("ad_kharn:muster_yard"))
    assert_match(/There is no dug-out here/, run_line(c, "cover"))
  end

  # As 1.0.32 left them: no cot, no lamp, no door.
  def test_homesteads_that_stood_before_are_furnished_once
    c = ad_char("Settler")
    s = st(c)
    room(c, "shelter").items.select { |i| i.proto_id.start_with?("ad_dugout:") }.each { |i| @world.destroy(i) }
    s["doors"].each do |rid, d|
      ex = @world.room(rid).exits[d]
      ex.clear_flag("door")
      ex.door_name = nil
      @world.room(rid).area.room_changed(@world.room(rid))
    end
    s["doors"] = []
    s.delete("ad_furnished")
    @engine.construction.structure_dirty!(s)
    @engine.save_all!
    [false, true].each do |hot|
      ad_restart(hot: hot)
      c = ad_load("Settler")
      assert_equal FURNISHED, things(c), "hot: #{hot}"
      assert_equal 2, st(c)["doors"].size
      @world.place_character(c, room(c, "yard"))
      ex = c.room.exits["down"]
      assert ex.door?
      refute ex.closed?, "nobody is shut out by the update" unless hot
      run_line(c, "cover")
      assert ex.closed?
      run_line(c, "uncover")
      refute ex.closed?
    end
    # what is gone afterwards stays gone
    @world.destroy(room(c, "shelter").items.find { |i| i.proto_id == "ad_dugout:lamp" })
    @engine.save_all!
    ad_restart
    assert_equal FURNISHED.except("ad_dugout:lamp"), things(ad_load("Settler"))
  end
end
