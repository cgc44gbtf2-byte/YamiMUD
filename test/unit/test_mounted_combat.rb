# frozen_string_literal: true

require "test_helper"
require_relative "../vehicle_support"

# Mounted combat modes (1.0.0): who fights when a rider holds a living
# mount's reins: auto, rider, mount. The bundled content throughout: the
# motorpool's paddock horse and war mech, the arena's training dummies,
# the armory's steel sword, the combat pack's firebolt, kick and bite.
class TestMountedCombat < Minitest::Test
  include VehicleSupport

  def saddle(name = "Aria", stats: { strength: 30, ability_output: 30, energy_control: 30 })
    a = vchar(name, "paddock")
    stats.each { |k, v| set_stat(a, k, v) }
    h = vspawn("horse", "paddock", owner: a)
    @v.board(a, h, want: "control")
    [a, h]
  end

  def sword_for(a)
    s = @world.spawn("armory:steel_sword", into: a)
    @g.equip(a, s, force: true)
    s
  end

  def dummy = @world.spawn("arena:dummy", into: mp("paddock"))
  def blows(by, on) = @c.history(by, 50).select { |e| e["combatant"] == by.id && e["target"] == on.id }
  # Equipping mid-fight waits for a free moment (combat refuses it
  # during an action's recovery).
  def when_free
    20.times do
      return yield
    rescue ValidationError
      tick(0.25)
    end
    flunk "never free"
  end

  def busy?(e) = (f = e.fighter) && (f.current || !f.queue.empty?)
  # Orders not yet carried out: queued, or still being prepared (a blow
  # already being delivered finishes, recovery and all).
  def pending?(e) = (f = e.fighter) && (!f.queue.empty? || f.current&.phase == "preparing")

  # -- modes ------------------------------------------------------------------------------------

  def test_the_three_modes
    vboot
    a, h = saddle
    assert_match(/auto \(#{h.pn} fights for you\)/, cmd(a, "mounted"))
    assert_equal h, @c.combatant_of(a), "auto, empty-handed: the mount"
    sword_for(a)
    assert_equal a, @c.combatant_of(a), "auto, armed: the rider"
    assert_match(/mount/, cmd(a, "mounted mount"))
    assert_equal h, @c.combatant_of(a), "mount: the horse, sword or not"
    assert_equal "mount", a["mounted_combat"], "the choice is the rider's, kept on the character"
    cmd(a, "mounted rider")
    assert_equal a, @c.combatant_of(a)
    assert_match(/ERR Mounted combat modes/, cmd(a, "mounted sideways"))
    @v.leave(a)
    @v.board(a, h, want: "control")
    assert_equal a, @c.combatant_of(a), "kept across dismounting"
  end

  # Unarmed, in rider mode: the rider's own fists and martial arts.
  def test_a_rider_fights_unarmed_and_casts_without_a_weapon
    vboot
    a, h = saddle
    cmd(a, "mounted rider")
    d = dummy
    cmd(a, "attack dummy")
    tick(5)
    mine = blows(a, d)
    refute_empty mine, "the rider's own blows"
    assert(mine.none? { |e| e["weapon"] }, "with no weapon: unarmed")
    assert_empty blows(h, d), "the horse carries, it doesn't attack"
    before = res(a, :energy)
    out = cmd(a, "perform firebolt dummy")
    refute_match(/ERR/, out)
    tick(4)
    assert_operator res(a, :energy), :<, before, "a spell costs the rider's energy"
    assert_operator @c.cooldown_left(a, @c.action_def("firebolt")), :>, 0
    assert_match(/ERR Only .*horse.*'mounted mount' or 'mounted auto'/, cmd(a, "perform bite dummy"))
  end

  def test_a_mount_mode_rider_leaves_the_fighting_to_the_mount
    vboot
    a, h = saddle
    sword_for(a)
    cmd(a, "mounted mount")
    d = dummy
    cmd(a, "attack dummy")
    tick(5)
    refute_empty blows(h, d), "the horse fights"
    assert_empty blows(a, d), "the sword stays in hand"
    assert_match(/ERR You are leaving the fighting to .*'mounted rider' or 'mounted auto'/, cmd(a, "perform firebolt dummy"))
    assert_match(/ERR You are leaving the fighting/, cmd(a, "perform kick dummy"))
  end

  # -- auto: settled when the fight starts ------------------------------------------------------

  def test_equipment_changes_never_switch_who_fights_mid_fight
    vboot
    a, h = saddle
    s = sword_for(a)
    d = dummy
    cmd(a, "attack dummy")
    tick(2)
    assert_equal a, @c.combatant_of(a), "armed when it started: the rider"
    @g.unequip(a, s, reason: :disarmed) # (knocked from the hand mid-fight)
    assert_equal a, @c.combatant_of(a), "losing the weapon doesn't hand the fight to the horse"
    when_free { @g.equip(a, s, force: true) }
    @g.degrade(s, 10_000)
    refute @g.view(s).functional
    assert_equal a, @c.combatant_of(a), "nor does the sword breaking"
    tick(3)
    assert_empty blows(h, d)
    @c.end_engagement(@c.engagement_of(a))
    assert_equal h, @c.combatant_of(a), "after the fight, a broken sword is no weapon: the horse"
    # (mended by a smith: the repair's own change and event)
    @g.change_item(s) { |g| g.delete("dur") }
    @engine.events.publish(:item_repaired, actor: a, item: s, points: 100, paid: "a smith")
    assert @g.view(s).functional
    assert_equal a, @c.combatant_of(a), "repaired, out of a fight: the rider again"
    # the other way round: unarmed at the start, a sword drawn mid-fight
    @g.unequip(a, s)
    before = blows(a, d).size
    cmd(a, "attack dummy")
    tick(1)
    assert_equal h, @c.combatant_of(a)
    when_free { @g.equip(a, s, force: true) }
    assert_equal h, @c.combatant_of(a), "drawing a sword mid-fight doesn't either"
    tick(3)
    assert_equal before, blows(a, d).size, "the horse fights on"
  end

  # A spell asked for while the horse fights hands the fight over: the
  # horse's queued and pending actions go, it stops attacking on its own,
  # the rider takes up its target at its distance. A bite asked for hands it
  # back. Cooldowns, resources and injuries stay each one's own.
  def test_auto_hands_over_safely_for_what_only_the_other_can_do
    vboot
    a, h = saddle
    d = dummy
    cmd(a, "attack dummy")
    tick(1)
    assert_equal h, @c.combatant_of(a)
    @c.act(a, "bite", target: d)
    @c.act(a, "bite", target: d)
    assert busy?(h), "the horse has work queued"
    assert @c.bands?, "the combat pack has range bands"
    far = @c.defs.bands.size - 1
    @c.set_band(h, d, far)
    switched = []
    @engine.events.subscribe(:combat_combatant_switched, owner: :t) { |e| switched << [e[:from], e[:to], e[:reason]] }
    hp = res(h, :health)
    out = cmd(a, "perform firebolt dummy")
    refute_match(/ERR/, out)
    assert_equal [[h, a, :action]], switched
    assert_equal a, @c.combatant_of(a)
    refute pending?(h), "the horse's queued bites are cancelled"
    assert @c.hostile?(a, d), "the rider takes up the fight"
    assert_equal d, @c.fighter(a).target
    assert_equal far, @c.band_between(a, d), "at the horse's distance"
    @c.set_band(a, d, 0)
    assert_equal 0, @c.band_between(h, d), "closing in, the rider brings the horse along"
    assert @c.passive?(h)
    n = blows(h, d).size
    tick(8)
    assert_equal n, blows(h, d).size, "the horse no longer attacks on its own"
    assert_equal hp, res(h, :health), "the dummy hits back at the rider, not the horse"
    assert_operator res(a, :health), :<=, @rpg.resource_max(a, :health)
    cd = @c.cooldown_left(a, @c.action_def("firebolt"))
    cmd(a, "perform bite dummy")
    assert_equal h, @c.combatant_of(a), "a bite hands it back"
    assert_equal [h, a, :action], switched.first
    assert_equal [a, h, :action], switched.last
    assert @c.passive?(a)
    assert_in_delta cd, @c.cooldown_left(a, @c.action_def("firebolt")), 0.01, "the rider's cooldown is still the rider's"
    tick(3)
    refute_empty blows(h, d)
  end

  def test_changing_mode_mid_fight_hands_over_and_auto_keeps_who_fights
    vboot
    a, h = saddle
    d = dummy
    cmd(a, "attack dummy")
    tick(1)
    assert_equal h, @c.combatant_of(a)
    cmd(a, "mounted rider")
    assert_equal a, @c.combatant_of(a)
    assert @c.hostile?(a, d)
    cmd(a, "mounted auto")
    assert_equal a, @c.combatant_of(a), "auto keeps whoever is fighting"
    # refused while grappling: nothing changes
    @c.fighter(a).grapple = { "target" => d.id }
    assert_match(/ERR Not while you are grappling/, cmd(a, "mounted mount"))
    assert_equal "auto", a["mounted_combat"]
    assert_equal a, @c.combatant_of(a)
    @c.fighter(a).grapple = nil
  end

  # -- reins taken and let go -----------------------------------------------------------------

  def test_dismounting_hands_the_fight_back_and_mounting_hands_it_over
    vboot
    a, h = saddle
    cmd(a, "mounted mount")
    d = dummy
    cmd(a, "attack dummy")
    tick(1)
    @c.act(a, "bite", target: d)
    @v.leave(a)
    assert_nil @c.controlled(a)
    assert_equal a, @c.combatant_of(a)
    assert @c.hostile?(a, d), "on foot, the rider fights on"
    assert_equal d, @c.fighter(a).target
    refute pending?(h), "what the horse was told to do is cancelled"
    refute @c.passive?(h), "a riderless horse is its own again"
    # mounting mid-fight in mount mode: the horse takes over
    @c.end_engagement(@c.engagement_of(a)) if @c.engaged?(a)
    cmd(a, "attack dummy")
    tick(1)
    @v.board(a, h, want: "control")
    assert_equal h, @c.combatant_of(a)
    assert @c.hostile?(h, d)
    assert @c.passive?(a)
    tick(1.5) # (a blow already being delivered finishes)
    n = blows(a, d).size
    tick(4)
    assert_equal n, blows(a, d).size, "the rider no longer swings on their own"
  end

  def test_an_auto_rider_fighting_on_foot_keeps_fighting_in_person_after_mounting
    vboot
    a, h = saddle
    @v.leave(a)
    d = dummy
    cmd(a, "attack dummy")
    tick(1)
    @v.board(a, h, want: "control")
    assert_equal a, @c.combatant_of(a), "unarmed, but already fighting: no surprise hand-over"
  end

  # -- moving together ---------------------------------------------------------------------------

  def test_rider_and_mount_flee_and_disengage_together
    vboot
    a, h = saddle
    sword_for(a)
    d = dummy
    cmd(a, "attack dummy")
    tick(1)
    @c.engage(d, h)
    assert @c.engaged?(h)
    ex = mp("paddock").exits.values.find { |x| @c.exit_usable?(h, x) }
    cmd(a, "flee #{ex.direction}")
    tick(4)
    assert_equal ex.to, h.room.id
    assert_equal h.room, a.room
    refute @c.engaged?(a)
    refute @c.engaged?(h), "the horse got away too"
  end

  # -- configuration ------------------------------------------------------------------------------

  def test_a_game_configures_the_modes_per_control_policy
    pack("lancers", "configure_control_policy :mount, mounted_modes: %w[rider mount], mounted_combat: :rider\n")
    vboot(%w[lancers])
    a, h = saddle
    assert_equal a, @c.combatant_of(a), "the policy's default: rider"
    assert_match(/ERR .*can only be fought rider or mount/, cmd(a, "mounted auto"))
    cmd(a, "mounted mount")
    assert_equal h, @c.combatant_of(a)
    out = cmd(a, "mounted")
    assert_match(/Allowed here: rider, mount/, out)
  end

  def test_the_old_rider_weapons_switch_still_means_mount_only
    pack("nolance", "configure_control_policy :mount, rider_weapons: false\n")
    vboot(%w[nolance])
    a, h = saddle
    sword_for(a)
    assert_equal h, @c.combatant_of(a)
    assert_match(/ERR .*can only be fought mount/, cmd(a, "mounted rider"))
  end

  def test_bad_mounted_settings_are_refused
    [["badmode", "configure_control_policy :mount, mounted_modes: %w[rider sideways]\n", /sideways is not a mode/],
     ["notallowed", "configure_control_policy :mount, mounted_modes: %w[mount], mounted_combat: :rider\n", /not one of its mounted_modes/],
     ["clash", "configure_control_policy :mount, rider_weapons: false, mounted_combat: :rider\n", /rider_weapons false/],
     ["badchoice", "configure_control_policy :mount, mounted_combat: :lance\n", /mounted_combat/]].each do |name, src, why|
      pack(name, src)
      err = assert_raises(StandardError, name) { vboot([name]) }
      assert_match(why, err.message, name)
      FileUtils.rm_rf(File.join(@root, "content", name))
    end
  end

  # An action may say whose it is.
  def test_an_action_can_name_who_performs_it
    pack("trample", "combat_action :trample, name: \"Trample\", category: :special, kind: :attack, uses: :none, mounted: :mount, " \
                    "damage: [{ type: \"blunt\", base: [4, 8], stat: { strength: 0.5 } }], order: 95\n")
    vboot(%w[trample])
    a, h = saddle
    sword_for(a)
    d = dummy
    cmd(a, "attack dummy")
    tick(1)
    assert_equal a, @c.combatant_of(a)
    cmd(a, "perform trample dummy")
    assert_equal h, @c.combatant_of(a), "trample is the horse's (uses none would make it the rider's)"
  end

  # -- machines are untouched -------------------------------------------------------------------

  def test_machines_are_always_fought_through
    vboot
    a = vchar("Aria", "mechbay")
    m = vspawn("war_mech", "mechbay", owner: a)
    @v.board(a, m, want: "control")
    sword_for(a)
    cmd(a, "mounted rider")
    assert_equal m, @c.combatant_of(a), "a pilot fights through the mech"
    assert_nil @c.ext_value(:passive?, m)
    assert_nil @c.ext_value(:passive?, a)
    assert_equal m, @c.ready_combatant(a, @c.action_def("firebolt")), "no hand-overs for machines"
    assert_match(/Mounted combat: rider \(when you ride/, cmd(a, "mounted"))
  end
end
