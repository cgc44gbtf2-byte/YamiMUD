# frozen_string_literal: true

require_relative "support"
require_relative "../deployment_support"
require_relative "../supervisor_harness"
require "rbconfig"
require "timeout"
require "zlib"
require "rubygems/package"

# (1.0.10) An Ashen Dominion universe made by an earlier release, upgraded
# to this release's world through the deployment workflow, with the real
# supervisor and real processes (docs/DEPLOYMENT.md#world-expansions).
#
# Production runs the earlier release's Ashen Dominion pack
# (test/fixtures/ad_packs/ashen_dominion-<release>.tar.gz: the pack exactly
# as that release shipped it; every other pack is unchanged since 1.0.8)
# from a shared content directory, so the world is seeded and played the
# way that release did it. The new release is this tree. Then, as an
# administrator would: fetch, validate (the expansion previewed on a copy
# of this world), hot reboot refused, apply refused without approval,
# apply with approval (maintenance: verified backup, expansion, validation,
# start, verification), and afterwards a rollback to the old release
# refused because the old packs don't know the expansion.
class TestAshenDominionDeployment < Minitest::Test
  include DeploymentSupport
  include SupervisorHarness
  include SwallowedErrors::Checks

  NEW = YamiMUD::VERSION

  PACKS = %w[example worldkit rpg resources equipment combat vehicles economy advancement appearance effects ranks skills skill_combat
             ascension companions parties notes extraction territory property warfare construction achievements ashen_dominion].freeze

  def ad_config = { "game" => { "content_packs" => PACKS, "start_room" => "ad_meridian:hab_ring", "strict_content" => true },
                    "world" => { "currency" => "drams" },
                    "deployment" => { "boot_timeout" => 120, "health_check_timeout" => 3 } }

  def install_pack!(release)
    dir = File.join(@root, "content", "ashen_dominion")
    FileUtils.rm_rf(dir)
    tgz = File.join(__dir__, "..", "fixtures", "ad_packs", "ashen_dominion-#{release}.tar.gz")
    Zlib::GzipReader.open(tgz) do |gz|
      Gem::Package::TarReader.new(gz).each do |e|
        path = File.join(@root, "content", e.full_name)
        if e.directory?
          FileUtils.mkdir_p(path)
        elsif e.file?
          FileUtils.mkdir_p(File.dirname(path))
          File.binwrite(path, e.read)
        end
      end
    end
  end

  # With YAMIMUD_RELEASE_TREE_<release> (e.g. YAMIMUD_RELEASE_TREE_1_0_8)
  # naming an unpacked earlier release, its own engine seeds the
  # production world first (bin/yamimud --boot-check), so the universe is
  # one that release's engine wrote, not only its pack.
  def seed_with_old_engine!(release)
    tree = ENV["YAMIMUD_RELEASE_TREE_#{release.tr('.', '_')}"] or return
    config_file(ad_config)
    cfg = File.join(@root, "old-engine.yml")
    File.write(cfg, YAML.dump(YamiMUD::Config.deep_merge(YAML.load_file(@cfg_path = File.join(@root, "shared", "config", "yamimud.yml")),
                                                         { "deployment" => { "enabled" => false } })))
    out = IO.popen([RbConfig.ruby, File.join(tree, "bin", "yamimud"), "--config", cfg, "--boot-check"], err: %i[child out], &:read)
    assert $?.success?, "the #{release} engine seeded the world: #{out.lines.last(5).join}"
    assert_match(/"version":"#{Regexp.escape(release)}"/, out)
    @old_engine = true
  end

  # The owner's character, made through the Ashen Dominion's creation.
  def create_owner
    c = TestClient.new(@port)
    @clients << c
    c.expect("Account name:", timeout: 15)
    c.cmd("Alice", "(y/n)", timeout: 15)
    c.cmd("y", "Choose a password:", timeout: 15)
    c.cmd("secret123", "Repeat the password:", timeout: 15)
    c.cmd("secret123", "Choice:", timeout: 15)
    c.cmd("new", "Character name:", timeout: 15)
    c.cmd("Aria", /Choose 1-3/, timeout: 15)
    # two proficiencies before 1.0.12, four since (the release installed decides)
    got = c.cmd("1", /Type (2 )?numbers or names/, timeout: 15)
    c.cmd(got.include?("Type 2 numbers") ? "swordsmanship, mining" : "swordsmanship, mining, engineering, trading", /Your spread/, timeout: 15)
    c.cmd("strength 6 durability 6 reflexes 4 perception 4", /Choose 1-6/, timeout: 15)
    c.cmd("1", /Choose 1-6/, timeout: 15)
    c.cmd("1", /Type 'yes'.*to begin/, timeout: 15)
    c.cmd("yes", /how the desert treats you|Everything else: +handbook/, timeout: 30)
    c.drain(0.3)
    c
  end

  def back_in
    c = TestClient.new(@port)
    @clients << c
    c.expect("Account name:", timeout: 15)
    c.cmd("Alice", "Password", timeout: 15)
    c.cmd("secret123", "Choice:", timeout: 15)
    c.cmd("1", "> ", timeout: 30)
    c.drain(0.3)
    c
  end

  def data = File.join(@root, "shared", "data")
  def area(key) = JSON.parse(File.read(File.join(data, "world", "areas", "#{key}.json")))
  def area_keys = Dir[File.join(data, "world", "areas", "ad_*.json")].map { |f| File.basename(f, ".json") }.sort
  def seed_rooms = area_keys.sum { |k| area(k)["rooms"].count { |r| !r["id"].match?(/:s\d+_/) } }
  def quests = area_keys.sum { |k| Hash(area(k)["records"]).fetch("quest", {}).size }
  def ledger = (JSON.parse(File.read(File.join(data, YamiMUD::World::SeedExpansion::APPLIED_FILE))) rescue {}) # rubocop:disable Style/RescueModifier
  def character_doc = JSON.parse(File.read(File.join(data, YamiMUD::PlayerStore.path_for("Aria"))))
  def wallet(c) = c.cmd("wallet", /dram/i, timeout: 15)[/[\d,]+ drams?/i]

  def upgrade_from(release, rooms_before:, pending:)
    install_pack!(release)
    seed_with_old_engine!(release)
    start_supervisor(ad_config)
    baseline = until_true(60, "baseline") { layout.current_release_id }
    alice = create_owner
    # the world as that release made it, and some play in it
    assert_equal rooms_before, seed_rooms, "the #{release} world"
    before_quests = quests
    alice.cmd("look", /./)
    alice.cmd("save", /./)
    sleep 1
    me = character_doc
    money = wallet(alice)
    refute_nil money
    home = Dir[File.join(data, "construction", "**", "*.json")].map { |f| File.read(f) }.join
    assert_includes home, "c:#{me['id']}", "a homestead of their own"
    alice.cmd("update status", /expansions\s+none pending in this world/)

    # fetch and validate: the expansion previewed on a copy of this world
    stage_and_validate(alice, "v#{NEW}", build_release(File.join(@root, "src"), version: NEW))
    out = alice.cmd("update status", /staged release brings/) + alice.drain(0.5)
    pending.each { |p| assert_includes out, p }
    assert_equal rooms_before, seed_rooms, "validation changed nothing in production"
    ledger_before = ledger

    # refused: without approval, and as a hot reboot
    assert_match(/requires explicit approval \(--approve-expansion\)/, alice.cmd("update apply v#{NEW}", /approval|refused|ERR/) + alice.drain(0.4))
    assert_match(/can't be hot-booted/, alice.cmd("update hotboot v#{NEW} --approve-expansion", /hot-boot|refused|ERR/) + alice.drain(0.4))
    assert_equal ledger_before, ledger, "nothing applied by a refusal"

    # applied in maintenance
    alice.send_line("update apply v#{NEW} --approve-expansion")
    alice.expect("Maintenance deployment in progress", timeout: 60)
    until_true(300, "expanded and started") { sup_log.include?("starting v#{NEW}") }
    wait_for_port(180)
    mig = until_true(180, "completed") { YamiMUD::Deployment::Migration.current(layout).then { |m| m && m["state"] == "completed" && m } }
    states = mig["history"].map { |h| h["state"] }
    assert_includes states, "expanding"
    assert_operator states.index("backing_up"), :<, states.index("expanding"), "the verified backup comes first"
    assert_operator states.index("expanding"), :<, states.index("validating"), "the expanded world is validated before players return"
    assert mig.dig("backup", "verified"), "a verified backup"
    assert_includes Dir.children(File.join(@root, "shared", "backups")), mig.dig("backup", "name")
    assert_equal "v#{NEW}", layout.current_release_id
    until_true(120, "verified") { lkg && lkg["release_id"] == "v#{NEW}" }

    # the expanded world, and everything the player had
    pending.each { |p| assert_equal "applied", ledger.dig(p, "state"), "#{p}: #{ledger[p].inspect}" }
    assert_equal 205, seed_rooms, "all 200 rooms, and the Sealed Works (1.3.0)"
    assert_operator quests, :>, before_quests if pending.include?("ashen_dominion:1.0.10") # (the campaign)
    assert_operator quests, :>=, 125
    # (1.0.11) the storylines' opposing paths are branch groups
    oath = Hash(area("ad_kharn")["records"]).dig("quest", "kharn_oath_hammer")
    assert_equal "kharn_iron_oath", oath["branch"], "the 1.0.11 repair reached the world"
    # (1.0.12) the equipment collection reached the world
    assert Array(area("ad_catalog")["prototypes"]).any? { |p| p["id"] == "ad_catalog:leviathan_shell" }, "the set pieces"
    assert Hash(area("ad_kharn")["records"]).dig("shop", "iron_panoply"), "the panoply warden's stores"
    after = character_doc
    assert_equal me["id"], after["id"]
    assert_equal Array(me["contents"]).map { |i| i["proto_id"] }.sort, Array(after["contents"]).map { |i| i["proto_id"] }.sort, "their things"
    back = back_in
    assert_equal money, wallet(back), "their money"
    if release == "1.0.12"
      # (1.0.13) a 1.0.12 character keeps every statistic, skill and their
      # progress, their proficiencies, passives, heirloom and companion
      %w[base prog].each do |part|
        Hash(me.dig("stats", part)).each { |k, v| assert_equal v, after.dig("stats", part, k), "#{part} #{k}" }
      end
      %w[civ proficiencies passives heirloom companion].each do |k|
        assert_equal me.dig("props", "ad", k), after.dig("props", "ad", k), k unless me.dig("props", "ad", k).nil?
      end
      # and their companion has caught up: its first techniques, in words
      out = back.cmd("tactics", /techniques|no companions/i, timeout: 20) + back.drain(0.5)
      assert_match(/techniques/, out)
      assert_match(/ready/, out)
      refute_match(/ad_ct_|ad_cp_/, out, "never an id")
      sync = back.cmd("mastery synchronized", /Synchronized techniques/, timeout: 20) + back.drain(0.3)
      assert_match(/0 of \d+ learned/, sync, "none at first: they are earned")
    end
    back.cmd("update status", /expansions\s+none pending in this world/)

    until_true(120, "deployment verified") { history.find { |h| h["category"] == "expansion" || h.dig("target", "release_id") == "v#{NEW}" }&.dig("state") == "healthy" }
    # no way back past the expansion, except a deliberate offline restore
    out = back.cmd("update rollback #{baseline}", /refused|incompatible|ERR/) + back.drain(0.5)
    assert_match(/expanded by .*#{Regexp.escape(pending.last)}.*content packs that would be put back/m, out)
    assert_equal "v#{NEW}", layout.current_release_id, "still the expanded release"
    assert_equal 205, seed_rooms
  end

  def test_a_1_0_8_universe_upgrades_through_maintenance
    upgrade_from("1.0.8", rooms_before: 75, pending: %w[ashen_dominion:1.0.9 ashen_dominion:1.0.10 ashen_dominion:1.0.11 ashen_dominion:1.0.12 ashen_dominion:1.0.13])
  end

  def test_a_1_0_9_universe_upgrades_through_maintenance
    upgrade_from("1.0.9", rooms_before: 200, pending: %w[ashen_dominion:1.0.10 ashen_dominion:1.0.11 ashen_dominion:1.0.12 ashen_dominion:1.0.13])
  end

  # (1.0.11) a 1.0.10 universe takes the 1.0.11 expansion (the quest branches)
  def test_a_1_0_10_universe_upgrades_through_maintenance
    upgrade_from("1.0.10", rooms_before: 200, pending: %w[ashen_dominion:1.0.11 ashen_dominion:1.0.12 ashen_dominion:1.0.13])
  end

  # (1.0.12) a 1.0.11 universe takes the 1.0.12 expansion (the equipment
  # collection: set pieces, materials, gems, merchants and their quests)
  # (1.0.13) a 1.0.12 universe takes the 1.0.13 expansion (the progression framework)
  def test_a_1_0_12_universe_upgrades_through_maintenance
    upgrade_from("1.0.12", rooms_before: 200, pending: %w[ashen_dominion:1.0.13])
  end

  def test_a_1_0_11_universe_upgrades_through_maintenance
    upgrade_from("1.0.11", rooms_before: 200, pending: %w[ashen_dominion:1.0.12 ashen_dominion:1.0.13])
  end

  # (1.0.14) a 1.0.13 universe needs no expansion: a hot reboot brings the
  # staff tools, the who list's columns and the tidier creation, and keeps
  # the character exactly as it was
  def test_a_1_0_13_universe_hot_boots_to_this_release
    skip "1.0.13's own pack needs Ruby 3.3 (ObjectSpace::WeakKeyMap; 1.0.14 on doesn't)" unless defined?(ObjectSpace::WeakKeyMap)
    hot_boot_from("1.0.13")
  end

  # (1.0.15) and a 1.0.14 one, whose pack already had the staff tools
  def test_a_1_0_14_universe_hot_boots_to_this_release = hot_boot_from("1.0.14")

  # (1.0.16) and a 1.0.15 one: a character made before shortcuts and
  # automatic techniques gets them, with nothing of theirs changed
  def test_a_1_0_15_universe_hot_boots_to_this_release = hot_boot_from("1.0.15")

  def hot_boot_from(release)
    install_pack!(release)
    seed_with_old_engine!(release)
    start_supervisor(ad_config)
    until_true(60, "baseline") { layout.current_release_id }
    alice = create_owner
    alice.cmd("save", /./)
    sleep 1
    me = character_doc
    money = wallet(alice)
    assert_match(/Huh\?|Unknown command/, alice.cmd("max aria", /Huh|./) + alice.drain(0.3), "1.0.13 had no 'max'") if release == "1.0.13"
    alice.cmd("update status", /expansions\s+none pending in this world/)

    stage_and_validate(alice, "v#{NEW}", build_release(File.join(@root, "src"), version: NEW))
    alice.send_line("update hotboot v#{NEW}")
    alice.expect("Hot reboot complete.", timeout: 90)
    assert_equal "v#{NEW}", layout.current_release_id
    who = alice.cmd("who", /online[.,]/, timeout: 20)
    assert_match(/Aria\s+Iron Dominion\s+\S/, YamiMUD::ANSI.strip(who), "the new columns, for a character made before them")
    if release == "1.0.15"
      box = YamiMUD::ANSI.strip(alice.cmd("autotech", /AUTOMATIC TECHNIQUES/, timeout: 20) + alice.drain(0.5))
      assert_match(/Status: OFF/, box, "an older character starts with automation off")
      al = alice.cmd("alias", /Your shortcuts/, timeout: 20) + alice.drain(0.3)
      refute_match(/\bad_[a-z]/, al, "no ids")
    end
    out = alice.cmd("max aria", /set, ascended and worn/, timeout: 30) + alice.drain(0.5)
    assert_match(/proficiencies at Grandmaster/, out)
    refute_match(/\bad_[a-z]|c-[0-9a-f]/, out, "no ids")
    alice.cmd("save", /./)
    sleep 1
    after = character_doc
    assert_equal me["id"], after["id"]
    %w[civ proficiencies passives heirloom companion].each do |k|
      assert_equal me.dig("props", "ad", k), after.dig("props", "ad", k), k unless me.dig("props", "ad", k).nil?
    end
    assert_equal money, wallet(alice), "their money"
    if release == "1.0.15"
      # (waits for the reply itself: /./ matched what was already on the line)
      assert_match(/is now Blade Dance/, alice.cmd("alias zz blade dance", /is now|no technique|could be|isn't/, timeout: 20) + alice.drain(0.3))
      alice.cmd("save", /saved|Saved|./)
      sleep 1
      assert_equal "ad_blade_dance", character_doc.dig("props", "tech_aliases", "zz"), "kept by the technique, not its name"
    end
    alice.cmd("update status", /expansions\s+none pending in this world/)
    assert_equal "healthy", until_true(60, "healthy") { history.find { |h| h.dig("target", "release_id") == "v#{NEW}" }&.dig("state") }
  end
end
