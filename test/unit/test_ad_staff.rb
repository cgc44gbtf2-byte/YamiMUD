# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.14) Staff tools (goto, where, rooms, restore; Ashen Dominion's max
# and profset), the who list's columns, the title screen and the tidier
# character creation.
class TestAdStaff < Minitest::Test
  include YamiMUD
  include AshenDominionSupport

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
  def admin(c, line) = plain(act(c, line, role: "admin"))
  def step(id) = @engine.content.get(:chargen_step, id)

  def test_goto_by_room_player_npc_object_and_number
    ad_boot
    a = ad_char("Ada", civ: "meridian_collective")
    b = ad_char("Bram", civ: "iron_dominion")
    assert_match(/Huh\?|not allowed|permission/i, act(a, "goto bram"), "players can't")

    out = admin(a, "goto Bram")
    assert_equal b.room, a.room, out
    assert_match(/to Bram/, out)
    admin(a, "goto ad_meridian:hab_ring")
    assert_equal "ad_meridian:hab_ring", a.room.id
    admin(a, "goto br") # a player by the start of their name
    assert_equal b.room, a.room

    # an NPC anywhere, by name
    npc = @world.npcs.find { |m| m.room && m.room.id.start_with?("ad_hollowmere") }
    word = npc.name.split.last.downcase
    out = admin(a, "goto npc #{npc.name}")
    assert_equal npc.room, a.room, out

    # a room by its name; several matches are numbered for 'goto #n'
    out = admin(a, "goto room concourse")
    assert_match(/Concourse/, out)
    out = admin(a, "rooms hall")
    assert_match(/#1 /, out)
    assert_match(/goto #n/, out)
    second = out.lines.find { |l| l =~ /#2 / }
    assert second, out
    admin(a, "goto #2")
    assert_includes second, a.room.id

    # 'where' finds people and things, numbered too
    out = admin(a, "where")
    assert_match(/Ada.*\n.*Bram|Bram/m, out)
    out = admin(a, "where #{word}")
    assert_match(/npc/, out)
    admin(a, "goto #1")
    refute_nil a.room
    assert_match(/Nothing called/, admin(a, "goto zzqqxx"))
    admin(a, "rooms hall")
    assert_match(/Choose #1 to #/, admin(a, "goto #0"), "#0 is not the last entry")
    assert_match(/Choose #1 to #/, admin(a, "goto #99"))
    assert_match(/No #9/, admin(a, "goto #9")) if out.lines.count { |l| l =~ /#\d/ } < 9
  end

  def test_restore_refills_and_heals
    ad_boot
    a = ad_char("Ada", civ: "meridian_collective")
    b = ad_char("Bram")
    @rpg.set_resource(b, :health, 5)
    @rpg.set_resource(b, :stamina, 0)
    assert_match(/Huh\?|not allowed|permission/i, act(a, "restore bram"))
    assert_match(/Bram is restored/, admin(a, "restore bram"))
    assert_equal @rpg.resource_max(b, :health), @rpg.resource_value(b, :health)
    assert_equal @rpg.resource_max(b, :stamina), @rpg.resource_value(b, :stamina)
    assert(b.heard.any? { |h| h =~ /restored/ })
  end

  def test_restore_resets_every_cooldown_for_them_and_their_companions
    ad_boot
    a = ad_char("Ada", civ: "iron_dominion")
    staff = ad_char("Sela")
    comp = @engine.companions.companions_of(a).first
    far = Time.now.to_f + 600
    a.combat_data["cd"] = { "ad_t_some_technique" => far }
    comp.combat_data["cd"] = { "ad_ct_some_trick" => far } if comp
    sets = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADSets")
    sets.cool!(a, "rebirth", 600)
    sets.cool!(comp, "guard", 600) if comp
    refute sets.ready?(a, "rebirth")
    admin(staff, "restore ada")
    assert_nil a.combat_data["cd"]
    assert sets.ready?(a, "rebirth"), "a set power's cooldown"
    if comp
      assert_nil comp.combat_data["cd"], "their companion's too"
      assert sets.ready?(comp, "guard")
    end
  end

  def test_who_shows_civilization_and_mastery_in_words
    ad_boot
    a = ad_char("Ada", civ: "meridian_collective", profs: %w[hacking animal_handling])
    ad_char("Bram", civ: "iron_dominion", profs: %w[swordsmanship engineering])
    out = plain(act(a, "who"))
    assert_match(/Name\s+Civilization\s+Mastery/, out)
    assert_match(/Ada\s+Meridian Collective\s+\S/, out)
    assert_match(/Bram\s+Iron Dominion/, out)
    refute_match(/\bad_|meridian_collective|iron_dominion/, out, "words, never ids")
    refute(out.lines.any? { |l| l.chomp.end_with?(" ") }, "no trailing spaces")
    admin(a, "profset ada hacking grandmaster")
    assert_match(/Ada\s+Meridian Collective\s+Hacking \(Grandmaster\)/, plain(act(a, "who")))
  end

  def test_max_own_raises_their_proficiencies_techniques_companion_mount_heirloom_and_gear
    ad_boot
    a = ad_char("Ada", civ: "meridian_collective", profs: %w[hacking animal_handling])
    staff = ad_char("Sela", civ: "veiled_covenant")
    assert_match(/Huh\?|not allowed|permission/i, act(staff, "max ada"))
    # (balance tests) nothing they didn't name is raised: no statistic, no other skill
    stats = %w[strength agility endurance intelligence wisdom willpower perception energy_control]
    before = stats.to_h { |st| [st, @rpg.block(a).base(st)] }
    others = -> { @rpg.defs.skills.keys.map(&:to_s).reject { |sk| %w[hacking animal_handling].include?(sk) }.to_h { |sk| [sk, @rpg.learned_skill?(a, sk) && @rpg.skill_value(a, sk, :natural)] } }
    skills = others.()
    out = admin(staff, "max ada")
    assert_equal before, stats.to_h { |st| [st, @rpg.block(a).base(st)] }, "no statistic raised"
    assert_equal skills, others.(), "no other skill raised"
    refute_match(/raised/, out)
    assert_match(/2 proficiencies at Grandmaster/, out)
    %w[hacking animal_handling].each do |p|
      assert_equal 1000, @rpg.skill_value(a, p, :natural).round, p
    end
    refute @rpg.learned_skill?(a, "pyrokinesis"), "own: not every proficiency"
    lib = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADLib")
    lib.abilities("hacking").each { |t| assert known?(a, t["id"]), t["id"] }
    assert_match(/techniques? learned/, out)
    assert_match(/standing 1000 with Meridian Collective/, out)

    cs = @engine.companions
    comp = cs.companions_of(a).first
    assert_equal cs.level_cap(comp), cs.level(comp)
    assert_equal 100, cs.bond(comp).round
    assert_match(/level \d+, bond 100/, out)
    assert(cs.cd(comp)["ev"]&.any?, "evolved: #{out}")

    assert_match(/hover skiff/i, out)
    skiff = @engine.vehicles.vehicles.find { |v| v.proto_id == "ad_catalog:hover_skiff" }
    assert skiff && @engine.vehicles.owner?(a, skiff)
    assert_match(/already owns/, admin(staff, "max ada mount"), "no second skiff")

    heir = a.items.find { |i| Array(@g.view(i).tags).include?("heirloom") }
    enh = YamiMUD::Gear::ItemData.get(heir)["enh"]
    assert_operator enh.size, :>=, 1, enh.inspect

    assert_match(/set, ascended and worn/, out)
    worn = @g.worn_items(a).keys
    assert(worn.any? { |i| Array(@g.view(i).tags).include?("ad_set_piece") }, worn.map(&:name).inspect)
    refute_match(/\bad_[a-z]|c-ada|\bn-/, out, "no ids")
    assert(a.heard.any? { |h| h =~ /Staff raised you/ })
  end

  def test_max_meet_raises_what_gear_and_vehicle_ask_and_says_so
    ad_boot
    a = ad_char("Ada", civ: "meridian_collective", profs: %w[hacking animal_handling])
    staff = ad_char("Sela")
    out = admin(staff, "max ada gear mount set=ghost_circuit")
    assert_match(/'meet' raises it/, out, "what it lacks, reported")
    assert_match(/needs .* to drive it/, out)
    lacking = out[/asks for what they lack: ([^;]+);/, 1]
    assert lacking, out
    out = admin(staff, "max ada gear mount set=ghost_circuit meet")
    assert_match(/raised to wear it: /, out)
    assert_match(/raised .* to drive it|raised Driving|raised .* (Apprentice|Novice)/, out)
    refute_match(/'meet' raises it/, out)
  end

  def test_max_all_and_parts_and_profset
    ad_boot
    a = ad_char("Ada", civ: "veiled_covenant", profs: %w[healing illusions])
    staff = ad_char("Sela")
    out = admin(staff, "max ada all proficiencies")
    lib = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADLib")
    assert_match(/#{lib::PROFS.size} proficiencies at Grandmaster/, out)
    lib::PROFS.each_key { |p| assert_equal 1000, @rpg.skill_value(a, lib.skill_of(p), :natural).round, p }
    refute_match(/technique|standing|set/, out, "only what was asked")
    assert_match(/I don't know 'wings'/, admin(staff, "max ada wings"))
    assert_match(/No player/, admin(staff, "max nobody"))

    assert_match(/Ada: Pyrokinesis Apprentice \(200/, admin(staff, "profset ada pyro apprentice"))
    assert_equal 200, @rpg.skill_value(a, lib.skill_of("pyrokinesis"), :natural).round
    assert_match(/Expert \(700/, admin(staff, "profset ada pyrokinesis 700"))
    assert_match(/No proficiency/, admin(staff, "profset ada knitting master"))
  end

  def test_title_screen_and_creation_spacing
    ad_boot
    banner = File.read(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "banner.txt"))
    filled = @engine.banner_fill(banner)
    assert_match(/No one is online yet/, filled)
    assert_match(/YamiMUD #{Regexp.escape(YamiMUD::VERSION)}/, filled)
    refute_match(/%\{/, filled)
    assert(ANSI.strip(banner).lines.all? { |l| l.chomp.size <= 80 }, "fits 80 columns")
    %w[config/yamimud.yml config/ashen_dominion.yml].each do |f|
      cfg = YAML.safe_load_file(File.join(YamiMUD::ROOT, f))
      # (1.0.23) every release ships with deployment on for this game's
      # repository, and nothing automatic, no token in the file
      dep = cfg["deployment"]
      assert_equal true, dep["enabled"], "#{f}: deployment on"
      assert_equal "cgc44gbtf2-byte/YamiMUD-Ashen-Dominion", dep["repository"], f # (renamed on GitHub, January 2027)
      assert_equal false, dep["auto_check"], f
      assert_equal false, dep["automatic_deploy"], f
      assert_nil dep["token"], f
      assert_nil dep["token_file"], f
      assert_equal "YAMIMUD_GITHUB_TOKEN", dep["token_env"], f
      # (1.0.25) the game's address, kept by every release
      assert_equal "yamimud.duckdns.org, 146.190.156.182", cfg.dig("tls", "hostname"), f
      # (1.0.32: each world advertises the port it listens on)
      port = { "config/yamimud.yml" => 4080, "config/ashen_dominion.yml" => 5080 }.fetch(f)
      assert_equal port, cfg.dig("websocket", "port"), f
      assert_equal "ws://yamimud.duckdns.org:#{port}/", cfg.dig("websocket", "public_url"), f
      assert_equal "yamimud.duckdns.org", cfg.dig("mssp", "HOSTNAME"), f
      assert_equal "content/ashen_dominion/banner.txt", cfg.dig("server", "banner_file"), f
      assert File.file?(File.join(YamiMUD::ROOT, cfg.dig("server", "motd_file"))), f
    end

    c = Character.new(id: "c-new", name: "Nadia", account_name: "nadia")
    civ = plain(step(:ad_civilization).call(:prompt, nil, c))
    assert_match(/Civilization\s+step 1 of 6/, civ)
    assert_equal true, step(:ad_civilization).call(:handle, nil, c, "3")
    menu = plain(step(:ad_proficiencies).call(:prompt, nil, c))
    assert_match(/step 2 of 6/, menu)
    assert_match(/Hacking\*/, menu)
    refute(menu.lines.any? { |l| l.chomp.end_with?(" ") && !l.chomp.end_with?(": ") }, "no trailing spaces")
    assert(menu.lines.all? { |l| l.chomp.size <= 80 }, menu.lines.max_by(&:size))
    assert_match(%r{1/4}, step(:ad_proficiencies).call(:handle, nil, c, "hacking"))
    again = plain(step(:ad_proficiencies).call(:prompt, nil, c))
    assert_operator again.lines.size, :<, 6, "after a pick: a short reminder, not the whole menu"
    assert_match(%r{1/4 chosen: Hacking}, again)
    assert_match(/Choose 3 more/, again)
    assert_nil step(:ad_proficiencies).call(:handle, nil, c, "list")
    assert_match(/Swordsmanship/, plain(step(:ad_proficiencies).call(:prompt, nil, c)), "'list' shows the menu again")
    assert_equal true, step(:ad_proficiencies).call(:handle, nil, c, "animal handling, vehicle operation, cybernetics")
    stats = plain(step(:ad_statistics).call(:prompt, nil, c))
    assert_match(/energy control/, stats)
    refute_match(/energy_control/, stats)
  end
end
