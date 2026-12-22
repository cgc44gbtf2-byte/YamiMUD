# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.12) How progress shows in Ashen Dominion (lib/looks.rb): every look
# comes from play. An heirloom's Lineage wakes its marks in its
# civilization's colour; a gem glows in an ascended weapon's socket; an
# evolved companion shows what it has become; Mirage Step makes the air
# waver; Ashmaw's Bane unlocks a mantle. Words only: no statistic moves.
class TestAshenDominionLooks < Minitest::Test
  include AshenDominionSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
    ad_boot
    @a = @engine.appearance
    @room = @world.room("ad_wastes:old_highway")
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def plain(t) = ANSI.strip(t.to_s)
  def heirloom(c) = c.items.find { |i| Array(@g.view(i).tags).include?("heirloom") }
  def lineage!(item, n) = @g.change_item(item) { |g| (g["enh"] ||= {})["lineage"] = n }
  def fx_ids(item, viewer) = @a.visible_item_effects(item, viewer).map { |x, _| x.id }

  def test_an_heirloom_wakes_with_its_lineage_in_its_civilizations_colour
    kael = ad_char("Kael")
    vex = ad_char("Vex", civ: "meridian_collective", profs: %w[pistol_mastery cybernetics])
    [kael, vex].each { |x| @world.place_character(x, @room) }
    blade = heirloom(kael)
    stats = %i[strength durability].to_h { |s| [s, @rpg.value(kael, s)] }
    refute_includes fx_ids(blade, vex), "ad_lineage_iron_dominion", "not before Lineage 4"
    lineage!(blade, 4)
    assert_includes fx_ids(blade, vex), "ad_lineage_iron_dominion"
    lineage!(blade, 12)
    ids = fx_ids(blade, vex)
    assert_includes ids, "ad_lineage_iron_dominion_legend"
    refute_includes ids, "ad_lineage_iron_dominion", "the legend replaces the waking"
    text = plain(@a.item_effect_lines(blade, vex).join(" "))
    assert_match(/ember light runs through every notch/i, text)
    duelist = heirloom(vex)
    lineage!(duelist, 12)
    assert_includes fx_ids(duelist, kael), "ad_lineage_meridian_collective_legend", "each civilization its own"
    # words only: the look moves no statistic beyond what Lineage itself gives
    @g.change_item(blade) { |g| g["enh"]["lineage"] = 0 }
    assert_equal stats, %i[strength durability].to_h { |s| [s, @rpg.value(kael, s)] }
  end

  def test_a_gem_glows_in_an_ascended_weapons_socket
    kael = ad_char("Kael")
    @world.place_character(kael, @room)
    bram = ad_char("Bram")
    @world.place_character(bram, @room)
    blade = heirloom(kael)
    @g.change_item(blade) { |g| g["enh"] = { "refinement" => 15, "ascension" => 3 } }
    assert_equal 1, @g.free_sockets(blade)["gem"], "Ascension III opens a socket"
    gem = @world.spawn("ad_catalog:ember_garnet", into: kael)
    @g.inventory_changed(kael)
    @g.attach(kael, blade, gem)
    ids = fx_ids(blade, bram)
    assert_includes ids, "ad_gem_ember_garnet"
    refute_includes ids, "socket_spark", "the gem's own light, not the generic spark"
    assert_match(/garnet set in it smoulders ember/, plain(@a.item_effect_lines(blade, bram).join(" ")))
    look = plain(act(kael, "look greatblade"))
    assert_match(/\[Ember garnet\]/, look)
    # each civilization's gem can be made from its own materials
    %w[ember_garnet veil_opal lattice_sapphire].each do |g|
      proto = @world.prototype("ad_catalog:#{g}")
      refute_nil proto, g
      assert_equal "gem", proto.data.dig("gear", "attachment", "type"), g
    end
  end

  def test_an_evolved_companion_shows_what_it_has_become
    kael = ad_char("Kael", companion: "bulwark_hound")
    vex = ad_char("Vex", civ: "meridian_collective", profs: %w[pistol_mastery cybernetics])
    @world.place_character(vex, kael.room)
    cs = @engine.companions
    hound = cs.companions_of(kael).first
    refute_nil hound
    assert_empty @a.visible_effects(hound, vex).map { |x, _| x.id }.grep(/ad_evolved/)
    cs.send(:change_form!, hound, cs.template_of(hound), cs.defs.template("ad_bulwark_hound_evolved"))
    assert_includes @a.visible_effects(hound, vex).map { |x, _| x.id }, "ad_evolved_iron_dominion"
    room = plain(act(vex, "look"))
    # (1.0.13: an evolved form has its own look, name included)
    assert_match(/A bastion hound is here beside Kael, glowing ember at the seams\./, room)
    look = plain(act(vex, "look hound"))
    assert_match(/Kael's companion · Bastion Hound · level \d+/, look)
    assert_match(/Plating along its flanks glows ember at the seams/, look)
  end

  def test_mirage_step_and_ashmaws_bane_show_on_the_person
    yami = ad_char("Yami", civ: "meridian_collective", profs: %w[sniper_mastery animal_handling], login: false)
    yami["ad"] = yami["ad"].merge("passive" => "mirage_step")
    @engine.events.publish(:character_login, character: yami)
    kael = ad_char("Kael")
    [yami, kael].each { |x| @world.place_character(x, @room) }
    assert yami.flag?("ad_mirage_step"), "the passive's flag"
    assert_match(/Yami is here, wavering like a mirage\./, plain(act(kael, "look")))
    # Ashmaw's Bane: its flag unlocks the mantle; the player puts it on
    refute @a.fx_unlocked?(kael, "ad_glassfang_mantle")
    told = []
    kael.define_singleton_method(:send_text) { |t| told << ANSI.strip(t.to_s) }
    @engine.achievements.record!(kael, "ad_boss_ashmaw", 1, trusted: true) # (as the boss's defeat records it)
    assert kael.flag?("ad_ashmaw_bane"), "the achievement's reward"
    assert @a.fx_unlocked?(kael, "ad_glassfang_mantle"), "unlocked as it is earned"
    assert(told.any? { |l| l.include?("You can now use Glassfang mantle.") }, told.inspect)
    used = plain(act(kael, "effects use glassfang mantle on me"))
    assert_match(/You now show Glassfang mantle/, used)
    assert_match(/Kael is here, mantled in glittering black glass\./, plain(act(yami, "look")))
    ach = YAML.safe_load_file(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "achievements.yml"))
    assert_includes ach.dig("achievements", "ashmaws_bane", "rewards", "flags"), "ad_ashmaw_bane"
  end
end
