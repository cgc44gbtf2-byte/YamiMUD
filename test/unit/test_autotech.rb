# frozen_string_literal: true

require "test_helper"
require "combat_support"

# (1.0.16) Automatic techniques in the engine (Combat::AutoTech): used
# through Combat#act, in priority order, when conditions and reserves allow,
# never outside a fight or against anyone not fighting, never an ultimate
# without permission; manual actions first; a failure pauses an entry, it
# never stalls the rest.
class TestAutoTech < Minitest::Test
  include YamiMUD
  include CombatSupport

  Sess = Struct.new(:character, :account, :lines) do
    def send_line(l) = lines << ANSI.strip(l.to_s)
    def gmcp(pkg, data) = (@gmcp ||= []) << [pkg, JSON.parse(JSON.generate(data))]
    def sent_gmcp = @gmcp || []
    def closed? = false
    def protocols = nil
  end
  Acct = Struct.new(:role, :name)

  MOVES = <<~RUBY
    combat_policy random: 0, crit: { enabled: false }
    combat_action :jab, name: "Jab", kind: :attack, uses: :unarmed, cooldown: 4, aliases: %w[jb], order: 900
    combat_action :hook, name: "Hook", kind: :attack, uses: :unarmed, cooldown: 4, costs: { stamina: 30 }, aliases: %w[hk], order: 901
    combat_action :mend, name: "Mend", kind: :utility, cooldown: 2, aliases: %w[md], order: 902
    combat_action :guard_up, name: "Guard Up", kind: :utility, cooldown: 1, sets_state: :guarded, aliases: %w[gu], order: 903
    combat_action :cataclysm, name: "Cataclysm", kind: :attack, uses: :unarmed, cooldown: 30, automation: :permission, aliases: %w[cx], order: 904
    combat_action :forbidden, name: "Forbidden Art", kind: :attack, uses: :unarmed, automation: :never, aliases: %w[fa], order: 905
    combat_state :guarded, name: "Guarded", duration: 20
    area_pattern :whirl, shape: :room
    combat_action :sweep, name: "Sweep", kind: :attack, uses: :unarmed, cooldown: 4, pattern: :whirl, auto_target: :area, aliases: %w[swp], order: 906
  RUBY

  def setup
    super
    @used = []
  end

  def go(extra = {}, policy: "")
    pack("moves", MOVES.sub("crit: { enabled: false }", "crit: { enabled: false }#{policy}"))
    boot(PACKS + %w[moves], extra)
    @engine.events.subscribe(:combat_action_started, owner: :test) do |e|
      @used << [e[:act].defn.id.to_s, @t.round(2), e[:act].data[:autotech] ? :auto : :manual] if e[:actor].is_a?(Character)
    end
    @engine.events.subscribe(:combat_action_performed, owner: :test) do |e|
      a = e[:act]
      @rpg.set_resource(a.actor, :health, @rpg.resource_max(a.actor, :health)) if a.defn.id.to_s == "mend"
    end
  end

  def player(name = "Aria")
    c = char(name)
    c.session = Sess.new(c, Acct.new("player", name.downcase), [])
    c
  end

  def type(c, line)
    s = c.session
    s.lines.clear
    @engine.dispatcher.dispatch(s, line)
    s.lines.join("\n")
  end

  def ids = @used.map(&:first)
  def autos = @used.select { |u| u[2] == :auto }.map(&:first)

  def fight(c, foe = npc)
    # the sparring partner never falls: the fight goes on as long as a test needs
    @engine.events.subscribe(:combat_damage_applied, owner: :test) do |e|
      o = e[:outcome]
      d = o&.defender
      @rpg.set_resource(d, :health, @rpg.resource_max(d, :health)) if d && !d.is_a?(Character)
    end
    type(c, "kill sparrer")
    foe
  end

  def test_priority_order_cooldowns_and_the_basic_attack_between
    go
    a = player
    type(a, "autotech add jab")
    type(a, "autotech add hook")
    type(a, "autotech on")
    fight(a)
    run_for(20)
    seq = autos
    assert_equal "jab", seq.first, "the first in the list first"
    assert_includes seq, "hook", "the next while the first cools: #{@used.inspect}"
    # Jab never sooner than its cooldown
    jabs = @used.select { |u| u[0] == "jab" }.map { |u| u[1] }
    jabs.each_cons(2) { |x, y| assert_operator y - x, :>=, 4.0 }
    assert(ids.include?("attack") || ids.include?("punch"), "the basic attack between: #{ids.inspect}")
    # one action at a time, as the combat system allows
    times = @used.map { |u| u[1] }
    assert_equal times.size, times.uniq.size, "never two at once: #{@used.inspect}"
  end

  def test_conditional_heal_at_its_threshold
    go
    a = player
    type(a, "autotech add mend")
    assert_match(/Mend is used when self.hp < 40%/, type(a, "autotech condition mend self.hp < 40%"))
    type(a, "autotech on")
    fight(a)
    max = @rpg.resource_max(a, :health)
    @rpg.set_resource(a, :health, max * 0.5)
    run_for(3)
    refute_includes autos, "mend", "50%: not yet"
    @rpg.set_resource(a, :health, max * 0.3)
    run_for(4)
    assert_includes autos, "mend", "30%: mended"
  end

  def test_reserves_and_override
    go
    a = player
    type(a, "autotech add hook")
    type(a, "autotech on")
    assert_match(/keep 50% of your stamina/, type(a, "autotech reserve stamina 50%"))
    fight(a)
    max = @rpg.resource_max(a, :stamina)
    @rpg.set_resource(a, :stamina, max * 0.6)
    run_for(3)
    refute_includes autos, "hook", "60% - 30 would leave less than 50%"
    assert_match(/Below reserve/, type(a, "autotech"))
    assert_match(/may dip below your reserves/, type(a, "autotech reserve override hook on"))
    run_for(6)
    assert_includes autos, "hook"
  end

  def test_an_unusable_entry_never_stalls_the_rest_and_ultimates_need_permission
    go
    a = player
    assert_match(/never used automatically/, type(a, "autotech add forbidden art"))
    out = type(a, "autotech add cataclysm")
    assert_match(/ultimate: it is used only with 'autotech ultimates on'/, out)
    type(a, "autotech add jab")
    type(a, "autotech on")
    fight(a)
    run_for(3)
    refute_includes autos, "cataclysm"
    assert_includes autos, "jab", "the ultimate first in the list doesn't stall the next"
    assert_match(/Needs ultimates on/, type(a, "autotech"))
    type(a, "autotech ultimates on")
    run_for(6)
    assert_includes autos, "cataclysm"
  end

  def test_a_buff_is_not_refreshed_unless_asked
    go
    a = player
    type(a, "autotech add guard up")
    type(a, "autotech on")
    fight(a)
    run_for(12)
    assert_equal 1, autos.count("guard_up"), "once, while it lasts: #{@used.inspect}"
    type(a, "autotech refresh guard up on")
    run_for(6)
    assert_operator autos.count("guard_up"), :>, 1
  end

  def test_manual_actions_come_first
    go
    a = player
    type(a, "autotech add jab")
    type(a, "autotech on")
    fight(a)
    run_for(0.2)
    type(a, "hk") # typed while the jab may be under way: queued, and first after it
    run_for(8)
    first_hook = @used.index { |u| u[0] == "hook" }
    assert first_hook, @used.inspect
    assert_equal :manual, @used[first_hook][2]
    nxt = @used[0...first_hook].select { |u| u[2] == :auto }
    assert_operator nxt.size, :<=, 1, "at most the one already begun before the manual one: #{@used.inspect}"
  end

  def test_never_outside_a_fight_never_unprovoked_never_disconnected
    go
    a = player
    type(a, "autotech add jab")
    type(a, "autotech on")
    npc # standing there, not fighting
    run_for(15)
    assert_empty @used, "nothing without a fight; no fight begun"
    fight(a)
    run_for(3)
    assert_includes autos, "jab"
    @used.clear
    a.session = nil # disconnected (link-dead): the existing policy goes on, autotech doesn't
    run_for(10)
    assert_empty autos
  end

  def test_pvp_can_be_switched_off_and_targets
    go({ "combat" => { "autotech" => { "pvp" => false } } }, policy: ", pvp: true")
    a = player
    b = player("Brom")
    type(a, "autotech add jab")
    type(a, "autotech on")
    @c.engage(a, b)
    run_for(6)
    refute_includes autos, "jab", "not at a player when PvP automation is off"
    assert(ids.include?("attack") || ids.include?("punch"), "the fight itself goes on as the rules say")
    assert_match(/is for enemies: self doesn't fit/, type(a, "autotech target jab self"))
    assert_match(/Mend|not in your list|No technique/, type(a, "autotech target mend opponent"))
  end

  def test_settings_persist_and_status_box
    go
    a = player
    type(a, "autotech add jab")
    type(a, "autotech add mend")
    type(a, "autotech priority mend 1")
    type(a, "autotech condition mend self.hp < 40% and enemies >= 1 or self.hp < 20%")
    assert_match(/Mend: self/, type(a, "autotech target mend self"))
    type(a, "autotech reserve stamina 25%")
    type(a, "autotech disable jab")
    box = type(a, "autotech")
    assert_match(/AUTOMATIC TECHNIQUES/, box)
    assert_match(/1\s+Mend\s+MD\s+/, box)
    assert_match(/2\s+Jab\s+JB\s+Always\s+Disabled/, box)
    assert_match(/Stamina reserve: 25%/, box)
    assert_match(/Ultimate automation: Disabled/, box)
    refute_match(/\bmend\b|\bjab\b/, box.gsub(/Mend|Jab/, ""), "never an id")
    assert(box.lines.all? { |l| ANSI.strip(l).chomp.size <= 66 }, "fits 66 columns")
    back = Character.from_h(JSON.parse(JSON.generate(a.to_h)))
    d = @engine.autotech.data(back)
    assert_equal %w[mend jab], d["entries"].map { |e| e["id"] }
    assert_equal 25.0, d["reserves"]["stamina"]
    assert_equal "self", d["entries"].first["target"]
    refute d["entries"].last["on"]
    # a condition that doesn't read is refused, in words
    assert_match(/I don't understand 'self.hp is low'/, type(a, "autotech condition jab self.hp is low"))
    assert_match(/'luck' isn't a resource/, type(a, "autotech condition jab self.luck < 5"))
    assert_match(/no state called 'guardd'/, type(a, "autotech condition jab self lacks guardd"), "a misspelt state is refused")
    assert_match(/used when self lacks guarded/, type(a, "autotech condition jab self lacks guarded"))
    assert_match(/used when self lacks guarded/, type(a, "autotech condition jab self lacks Guarded"))
    type(a, "autotech condition jab always")
    assert_match(/7 parts; 6 at most/, type(a, "autotech condition jab always and always and always and always and always and always and always"))
    assert_match(/cleared/, type(a, "autotech clear"))
    assert_empty @engine.autotech.data(a)["entries"]
  end

  def test_off_globally
    go({ "combat" => { "autotech" => { "enabled" => false } } })
    a = player
    assert_match(/aren't allowed here/, type(a, "autotech add jab"))
  end

  def test_rotations_keep_settings_and_never_reset_a_cooldown
    go
    a = player
    type(a, "autotech add jab")
    type(a, "autotech condition jab enemies >= 1")
    type(a, "autotech reserve stamina 20%")
    type(a, "autotech on")
    assert_match(/Rotation Solo keeps your automatic techniques/, type(a, "rotation create Solo"))
    assert_match(/You have a rotation called Solo already/, type(a, "rotation create solo"))
    type(a, "autotech clear")
    type(a, "autotech add hook")
    type(a, "autotech reserve stamina off")
    type(a, "rotation create Boss Fights")
    assert_match(/Rotations: .*Boss Fights.*\(in use\).*Solo|Rotations: .*Solo/, type(a, "rotation"))
    insp = type(a, "rotation inspect solo")
    assert_match(/Rotation Solo/, insp)
    assert_match(/1\s+Jab\s+enemies >= 1/, insp)
    assert_match(/Reserves: stamina 20%/, insp)

    type(a, "rotation load solo")
    fight(a)
    jab = @c.defs.get(:action, "jab")
    t0 = @t
    run_for(0.25) until @c.cooldown_left(a, jab).positive? || @t - t0 > 10
    left = @c.cooldown_left(a, jab)
    assert_operator left, :>, 0, "jab is cooling: #{@used.inspect}"
    assert_match(/Rotation Boss Fights is in use/, type(a, "rotation load boss fights"))
    assert_in_delta left, @c.cooldown_left(a, jab), 0.01, "switching never resets a cooldown"
    assert_match(/Rotation Solo is in use \(cooldowns and what you are doing are unchanged\)/, type(a, "rotation load solo"))
    assert_in_delta left, @c.cooldown_left(a, jab), 0.01
    d = @engine.autotech.data(a)
    assert_equal ["jab"], d["entries"].map { |e| e["id"] }
    assert_equal 20.0, d["reserves"]["stamina"]
    assert_equal "Solo", d["profile"]

    assert_match(/Rotation Boss Fights is now Bosses/, type(a, "rotation rename boss fights Bosses"))
    assert_match(/Rotation Bosses is deleted/, type(a, "rotation delete bosses"))
    assert_match(/no rotation called nothing/, type(a, "rotation load nothing"))
    back = Character.from_h(JSON.parse(JSON.generate(a.to_h)))
    assert_equal ["Solo"], @engine.autotech.profile_names(back), "rotations are kept with the character"
  end

  def test_profiles_are_limited
    go({ "combat" => { "autotech" => { "max_profiles" => 2 } } })
    a = player
    type(a, "rotation create one")
    type(a, "rotation create two")
    assert_match(/You have 2 rotations already/, type(a, "rotation create three"))
    assert_match(/1 to 24 letters/, type(a, "rotation create #{'x' * 30}"))
  end

  def test_gmcp_for_clients
    go
    a = player
    type(a, "autotech add jab")
    pkgs = a.session.sent_gmcp
    auto = pkgs.reverse.find { |p, _| p == "Char.Autotech" }
    assert auto, pkgs.map(&:first).inspect
    e = auto[1]["entries"].first
    assert_equal "Jab", e["name"]
    assert_equal "jb", e["alias"]
    assert_equal 1, e["priority"]
    assert_equal "Ready", e["status_text"]
    refute_includes JSON.generate(auto[1]), "\"jab\"", "names, not ids"
    type(a, "alias zz hook")
    tech = a.session.sent_gmcp.reverse.find { |p, _| p == "Char.Techniques" }
    assert tech
    hook = tech[1]["techniques"].find { |t| t["name"] == "Hook" }
    assert_includes hook["aliases"], "zz"
  end

  # Ten players, each with a rotation, fighting at once: every one is
  # served by their own automatic attack, never two actions of one fighter
  # at the same moment, and the same fight twice gives the same sequence.
  def ten_at_once
    @used = []
    @t = 0.0
    go({}, policy: "")
    log = Hash.new { |h, k| h[k] = [] }
    @engine.events.subscribe(:combat_action_started, owner: :test2) do |e|
      log[e[:actor].name] << [e[:act].defn.id.to_s, @t.round(3), e[:act].data[:autotech] ? :auto : :manual] if e[:actor].is_a?(Character)
    end
    @engine.events.subscribe(:combat_damage_applied, owner: :test2) do |e|
      d = e[:outcome]&.defender
      @rpg.set_resource(d, :health, @rpg.resource_max(d, :health)) if d
    end
    players = (1..10).map do |i|
      p = player("Fighter#{i}")
      type(p, "autotech add jab")
      type(p, "autotech add hook")
      type(p, "autotech add mend")
      type(p, "autotech condition mend self.hp < 40%")
      type(p, "autotech on")
      foe = npc
      @c.engage(p, foe)
      p
    end
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    run_for(60)
    wall = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
    [players, log, wall]
  end

  def test_ten_players_at_once
    players, log, wall = ten_at_once
    players.each do |p|
      mine = log[p.name]
      autos = mine.select { |u| u[2] == :auto }.map(&:first)
      assert_includes autos, "jab", "#{p.name}: #{mine.inspect}"
      assert_includes autos, "hook", p.name
      times = mine.map { |u| u[1] }
      assert_equal times.size, times.uniq.size, "#{p.name} never acts twice at once"
      jabs = mine.select { |u| u[0] == "jab" }.map { |u| u[1] }
      jabs.each_cons(2) { |x, y| assert_operator y - x, :>=, 4.0, "#{p.name}: cooldowns kept" }
      assert(mine.any? { |u| %w[attack punch].include?(u[0]) }, "#{p.name}: the basic attack between")
    end
    assert_operator wall, :<, 30.0, "60 s of ten fights with automation in #{wall.round(2)} s"
    @engine.shutdown!
    FileUtils.rm_rf(File.join(@root, "data"))
    again = ten_at_once[1]
    assert_equal log.transform_values { |v| v.map { |u| u.first(2) } }, again.transform_values { |v| v.map { |u| u.first(2) } }, "deterministic"
  end

  def test_stops_when_the_fight_ends_and_for_the_fallen
    go
    a = player
    type(a, "autotech add jab")
    type(a, "autotech on")
    foe = npc
    @c.engage(a, foe)
    run_for(3)
    assert_includes autos, "jab"
    # the fight ends: nothing more
    @c.defeat!(foe, by: a)
    run_for(1)
    @used.clear
    run_for(15)
    assert_empty autos, "after the fight: #{@used.inspect}"
    # a new fight, and the player falls: nothing for them
    b = player("Brin")
    type(b, "autotech add jab")
    type(b, "autotech on")
    foe2 = npc
    @c.engage(b, foe2)
    run_for(3)
    @used.clear
    @c.defeat!(b, by: foe2)
    run_for(15)
    assert_empty @used.select { |u| u[2] == :auto }, "nothing for one who has fallen"
    # what they chose is kept; only memory (last use, a pause) is not
    assert_equal true, @engine.autotech.data(b)["on"]
  end

  # (1.0.18) An automatic area attack lands only on those already fighting
  # the user's side: never a bystander in the room (so never a new fight).
  def test_automatic_area_attacks_hit_only_the_fight
    go
    a = player
    foe = npc
    hit = []
    @engine.events.subscribe(:combat_damage_applied, owner: :test3) do |e|
      d = e[:outcome]&.defender
      hit << [d, e[:outcome].act&.data&.dig(:autotech)] if d && !d.is_a?(Character)
    end
    type(a, "autotech add sweep")
    type(a, "autotech on")
    fight(a, foe)
    run_for(0.1)
    bystander = npc # (after the fight began: not in it)
    refute_includes @c.opponents(a), bystander
    t0 = @t
    run_for(0.25) until autos.include?("sweep") || @t - t0 > 10
    run_for(2)
    assert_includes autos, "sweep"
    assert(hit.any? { |d, auto| d.equal?(foe) && auto }, "the foe is hit")
    refute(hit.any? { |d, _| d.equal?(bystander) }, "the bystander is not")
    refute_includes @c.opponents(a), bystander, "and no new fight begins"
    # typed, the same sweep reaches the room as it always did
    t0 = @t
    run_for(0.25) until @c.cooldown_left(a, @c.defs.get(:action, "sweep")).zero? || @t - t0 > 10
    type(a, "autotech off")
    hit.clear
    out = type(a, "swp")
    run_for(3)
    assert(hit.any? { |d, auto| d.equal?(bystander) && !auto }, "typed: unchanged (#{out}; #{@used.last(3).inspect}; #{hit.size})")
  end

  # (1.0.18) PvP off: another player's companion is theirs; one's own
  # companion's foes are one's own side's.
  def test_pvp_counts_companions_as_their_owners
    go({ "combat" => { "autotech" => { "pvp" => false } } })
    at = @engine.autotech
    a = player
    b = player("Brin")
    foe = npc
    assert at.pvp_barred?(a, b), "another player"
    refute at.pvp_barred?(a, foe), "a creature"
    cs = @engine.companions
    def_owner = ->(c, o) { cs.define_singleton_method(:companion?) { |e| e.equal?(c) || super(e) rescue e.equal?(c) }; cs.define_singleton_method(:owner_of) { |e| e.equal?(c) ? o : nil } }
    pet = npc
    def_owner.call(pet, b)
    assert_same b, at.player_behind(pet)
    assert at.pvp_barred?(a, pet), "another player's companion"
    refute at.pvp_barred?(b, pet), "one's own"
    assert at.pvp_barred?(pet, a), "a companion's foe is judged by its owner: another player"
    refute at.pvp_barred?(pet, b)
    refute at.pvp_barred?(pet, foe)
  end

  # (1.0.18) A companion's list keeps the owner's reserves back from the
  # companion's own pools.
  def test_companion_reserves_are_the_owners
    go
    at = @engine.autotech
    a = player
    type(a, "autotech reserve stamina 50%")
    comp = npc
    foe = npc
    @c.engage(comp, foe)
    hook = @c.defs.get(:action, "hook")
    d = at.data(a)
    @rpg.set_resource(comp, :stamina, @rpg.resource_max(comp, :stamina))
    assert_nil at.dry_run(comp, hook, foe, d, { "override" => false }), "plenty"
    max = @rpg.resource_max(comp, :stamina).to_f
    @rpg.set_resource(comp, :stamina, (max * 0.5) + 10)
    assert_equal :reserve, at.dry_run(comp, hook, foe, d, { "override" => false }), "would dip under half"
    assert_nil at.dry_run(comp, hook, foe, d, { "override" => true })
    src = File.read(File.join(YamiMUD::ROOT, "lib/yamimud/combat/autotech.rb"))
    refute_match(/"reserves" => \{\}/, src, "no empty reserves for companions")
  end

  # (1.0.18) Unreachable (no distance) is neither near nor in melee nor at range.
  def test_unreachable_is_not_near
    go
    at = @engine.autotech
    a = player
    foe = npc
    @c.engage(a, foe)
    assert_equal [foe], at.enemies(a)
    far = npc(room_id: "arena:yard")
    @c.engage(a, far)
    @c.define_singleton_method(:distance_rooms) { |x, y| y.equal?(far) || x.equal?(far) ? nil : 0 }
    far.define_singleton_method(:room) { nil }
    refute_includes at.enemies(a), far, "no route: not nearby"
    r = at.rules
    %w[target\ in\ melee target\ at\ range target.distance\ <=\ 5 target.distance\ >=\ 0].each do |cond|
      cond = cond.delete("\\")
      refute r.holds?(cond, a, far), "#{cond}: unreachable"
    end
    assert r.holds?("target.distance <= 0", a, foe)
  end

  # (1.0.18) A rotation named by the start of two is named back, never guessed.
  def test_ambiguous_rotation_names_are_refused
    go
    a = player
    type(a, "autotech add jab")
    type(a, "rotation create Boss")
    type(a, "autotech add hook")
    type(a, "rotation create Bossfight")
    type(a, "rotation create Solo")
    assert_match(/'bo' could be Boss or Bossfight: give more of the name/, type(a, "rotation load bo"))
    assert_match(/Rotation Solo is in use/, type(a, "rotation load so"), "one that fits: fine")
    assert_match(/Rotation Boss is in use/, type(a, "rotation load boss"), "a whole name, though another starts with it")
    assert_match(/could be Boss or Bossfight/, type(a, "rotation inspect bo"))
    assert_match(/could be Boss or Bossfight/, type(a, "rotation rename bo Big"))
    assert_match(/deleting takes its whole name/, type(a, "rotation delete bossf"))
    assert_equal %w[Boss Bossfight Solo], @engine.autotech.profile_names(a), "nothing deleted"
    assert_match(/Rotation Bossfight is deleted/, type(a, "rotation delete bossfight"))
  end

  # (1.0.18) Char.Techniques again when it changes: a cooldown begun, a
  # technique learned, cooldowns restored.
  def test_techniques_are_sent_again_when_they_change
    go
    a = player
    @engine.autotech.send_techniques(a)
    n = a.session.sent_gmcp.count { |p, _| p == "Char.Techniques" }
    fight(a)
    type(a, "jb")
    t0 = @t
    run_for(0.25) until @c.cooldown_left(a, @c.defs.get(:action, "jab")).positive? || @t - t0 > 10
    @c.send(:flush_protocols) # (what the scheduler runs every 0.25 s)
    msgs = a.session.sent_gmcp.select { |p, _| p == "Char.Techniques" }
    assert_operator msgs.size, :>, n, "sent when the cooldown began"
    jab = msgs.last[1]["techniques"].find { |t| t["name"] == "Jab" }
    assert_equal true, jab["usable"]
    assert_equal false, jab["ready"]
    assert_operator jab["cooldown"], :>, 0
    k = a.session.sent_gmcp.size
    @engine.events.publish(:technique_learned, entity: a, technique: "x", kind: :x, via: "test")
    assert_equal "Char.Techniques", a.session.sent_gmcp[k]&.first, "and when a technique is learned"
    k = a.session.sent_gmcp.size
    @engine.events.publish(:staff_restored, entity: a, by: a)
    assert_equal "Char.Techniques", a.session.sent_gmcp[k]&.first, "and when staff restore cooldowns"
    # several actions finishing together: one update; none for a client
    # that doesn't take the package (nothing is even built)
    at = @engine.autotech
    k = a.session.sent_gmcp.size
    3.times { @engine.events.publish(:combat_action_completed, act: Struct.new(:defn).new(@c.defs.get(:action, "jab")), actor: a) }
    at.flush_techniques(a)
    at.flush_techniques(a)
    assert_equal 1, a.session.sent_gmcp.size - k
    a.session.define_singleton_method(:gmcp?) { |_pkg| false }
    built = 0
    sh = @engine.shortcuts
    orig = sh.method(:payload)
    sh.define_singleton_method(:payload) { |c| built += 1; orig.call(c) }
    at.send_techniques(a)
    assert_equal 0, built, "not built for a client without the package"
  end
end

