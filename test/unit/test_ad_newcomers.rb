# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.14) The way home for a newcomer: wild creatures on the homestead
# outskirts don't start fights, a firearm heirloom comes with rounds, and
# the handbook opens on a short contents page with links.
class TestAdNewcomers < Minitest::Test
  include YamiMUD
  include AshenDominionSupport

  CIV = { "iron_dominion" => %w[swordsmanship engineering mining trading], "veiled_covenant" => %w[healing illusions psionics biomancy],
          "meridian_collective" => %w[hacking animal_handling vehicle_operation cybernetics] }.freeze

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def plain(t) = ANSI.strip(t.to_s)
  def pack(name) = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval(name)

  def play(seconds)
    (seconds * 2).to_i.times do
      tt = @t + 0.5
      while (n = @c.timeline.next_at) && n <= tt
        @t = n
        @c.run_timeline(@t)
      end
      @t = tt
      @engine.scheduler.run_due
    end
  end

  def exit_to(room)
    @world.rooms.each do |r|
      r.exits.each { |dir, e| return [r, dir] if e.to.to_s == room.id }
    end
    nil
  end

  # walks in, as a player does, with a fresh pair of the room's own creatures
  def walk_in(c, room, proto)
    room.contents.select { |e| e.is_a?(Mobile) && !@engine.companions.companion?(e) }.each { |m| @world.destroy(m) }
    2.times { @world.spawn(proto, into: room) }
    from, dir = exit_to(room)
    @world.place_character(c, from)
    act(c, dir.to_s)
    assert_equal room, c.room
  end

  def test_the_outskirts_are_quiet_but_creatures_still_fight_back
    ad_boot
    out = pack("ADOutskirts")
    sett = pack("ADSettlement")
    CIV.each_key do |civ|
      sett.trailheads(civ).each do |th|
        assert out.outskirts?(@api, @world.room(th["room"])), th["room"]
      end
    end
    far = @world.room("ad_wastes:redrock_gorge")
    refute out.outskirts?(@api, far), "the outskirts end"

    # every civilization's newcomer, with and without a weapon, walks to a trailhead unharmed
    CIV.each_with_index do |(civ, profs), i|
      [true, false].each do |armed|
        c = ad_char("New#{i}#{armed ? 'a' : 'b'}", civ: civ, profs: profs)
        unless armed
          w = @g.worn_items(c).find { |_, sl| Array(sl).any? { |q| q.to_s.include?("hand") } }&.first
          @g.unequip(c, w) if w
        end
        room = @world.room(sett.trailheads(civ).first["room"])
        walk_in(c, room, "ad_catalog:sand_jackal")
        play(30)
        refute @c.engaged?(c), "#{civ}: not set upon"
        assert_equal @rpg.resource_max(c, :health), @rpg.resource_value(c, :health)
        @world.move_actor(c, @world.room("ad_meridian:hab_ring"), silent: true)
      end
    end

    # attacked, a creature there fights back
    c = ad_char("Hunter", civ: "iron_dominion", profs: CIV["iron_dominion"])
    room = @world.room("ad_wastes:caravan_way")
    walk_in(c, room, "ad_catalog:sand_jackal")
    act(c, "kill jackal")
    play(20)
    assert_operator @rpg.resource_value(c, :health), :<, @rpg.resource_max(c, :health), "it bit back"
    @world.move_actor(c, @world.room("ad_meridian:hab_ring"), silent: true)

    # beyond the outskirts nothing changed
    d = ad_char("Roamer", civ: "iron_dominion", profs: CIV["iron_dominion"])
    walk_in(d, far, "ad_catalog:rock_raptor")
    play(5)
    assert @c.engaged?(d), "an aggressive creature further out still attacks"
  end

  def test_a_firearm_heirloom_comes_with_rounds
    ad_boot
    c = ad_char("Duel", civ: "meridian_collective", profs: CIV["meridian_collective"], heirloom: "meridian_duelist")
    rounds = c.items.find { |i| i.proto_id == "ad_catalog:pistol_rounds" }
    assert rounds, c.items.map(&:name).inspect
    assert_operator @g.view(rounds).count.to_i, :>=, 40 if @g.view(rounds).respond_to?(:count)

    # a character made before: once, at their next login, and only once
    old = ad_char("Olden", civ: "meridian_collective", profs: CIV["meridian_collective"], heirloom: "meridian_duelist")
    old.items.select { |i| i.proto_id == "ad_catalog:pistol_rounds" }.each { |i| @world.destroy(i) }
    pack("ADLib").update_state(old) do |s|
      s["kit_given"] = Array(s["kit_given"]) - ["ad_catalog:pistol_rounds"]
      s["done"] = Array(s["done"]) - ["heirloom_rounds"]
    end
    @engine.events.publish(:character_login, character: old)
    assert_equal 1, old.items.count { |i| i.proto_id == "ad_catalog:pistol_rounds" }
    assert(old.heard.any? { |h| h =~ /Rounds for the Meridian Duelist/ }, old.heard.last(5).inspect)
    refute(old.heard.any? { |h| h =~ /registered a homestead/ }, "nothing else told again")
    @engine.events.publish(:character_login, character: old)
    assert_equal 1, old.items.count { |i| i.proto_id == "ad_catalog:pistol_rounds" }

    # a sword heirloom gets nothing
    s = ad_char("Blade", civ: "iron_dominion")
    refute(s.items.any? { |i| @g.view(i).categories.include?("ammunition") rescue false })

    # and the newcomer can fight with it
    room = @world.room("ad_wastes:redrock_gorge")
    @world.place_character(c, room)
    @engine.companions.companions_of(c).each { |x| @world.move_actor(x, @world.room("ad_meridian:hab_ring"), silent: true) }
    room.contents.select { |e| e.is_a?(Mobile) }.each { |m| @world.destroy(m) }
    j = @world.spawn("ad_catalog:sand_jackal", into: room)
    act(c, "kill jackal")
    play(60)
    refute j.world && @rpg.resource_value(j, :health).to_f.positive?, "the jackal falls"
  end

  # out of rounds, a gun hand still fights: with fists, said once
  def test_an_empty_gun_falls_back_to_fists
    ad_boot
    c = ad_char("Empty", civ: "meridian_collective", profs: CIV["meridian_collective"], heirloom: "meridian_duelist")
    c.items.select { |i| @g.view(i).categories.include?("ammunition") }.each { |i| @world.destroy(i) }
    room = @world.room("ad_wastes:redrock_gorge")
    @world.place_character(c, room)
    @engine.companions.companions_of(c).each { |x| @world.move_actor(x, @world.room("ad_meridian:hab_ring"), silent: true) }
    room.contents.select { |e| e.is_a?(Mobile) }.each { |m| @world.destroy(m) }
    j = @world.spawn("ad_catalog:sand_jackal", into: room)
    c.heard.clear
    act(c, "kill jackal")
    play(30)
    assert_operator @rpg.resource_value(j, :health).to_f, :<, @rpg.resource_max(j, :health).to_f, "it was hurt: #{c.heard.last(6).inspect}"
    told = c.heard.grep(/fight with your fists/)
    assert_equal 1, told.size, c.heard.grep(/rounds/).inspect
    assert_match(/You have no pistol rounds\. You fight with your fists\./, told.first)
  end

  def test_the_handbook_opens_on_its_contents
    ad_boot
    c = ad_char("Reader", civ: "veiled_covenant")
    raw = act(c, "handbook")
    out = plain(raw)
    assert_match(/First steps.*Staying alive.*Making a living.*The wider world/m, out)
    refute_match(/Vehicles and Mechs/, out, "sections, not every chapter")
    assert_operator out.lines.size, :<=, 12
    sett = pack("ADSettlement")
    contents = sett.contents
    assert_includes contents, "{send:handbook first steps}First steps{/send}", "clickable sections"
    assert_includes contents, "{send:handbook 1}"

    sec = plain(act(c, "handbook staying"))
    assert_match(/4\. Combat and Equipment/, sec)
    assert_match(/7\. Heirlooms and Equipment Advancement/, sec)
    refute_match(/Vehicles/, sec)
    assert_includes sett.section_page(sett.section_for("staying alive")), "{send:handbook 5}"

    ch = plain(act(c, "handbook 2"))
    assert_match(/\AChapter 2: Character Statistics/, ch)
    assert_match(/< 1\. Getting Started.*Contents.*3\. Proficiencies and Abilities >/, ch)
    assert_match(/Contents.*2\. Character Statistics >/, plain(act(c, "handbook 1")))
    assert_match(/< 14\. .*Contents\s*\z/, plain(act(c, "handbook 15")))
    assert_match(/15\. Directions to Your Settlement/, plain(act(c, "handbook all")))
    assert_match(/No section or chapter/, plain(act(c, "handbook knitting")))

    # 'read handbook' shows the contents, not fifteen chapters; a page still reads alone
    read = plain(act(c, "read handbook"))
    assert_match(/First steps/, read)
    refute_match(/Chapter 3:/, read)
    assert_match(/Chapter 3: Proficiencies/, plain(act(c, "read handbook 3")))
  end
end
