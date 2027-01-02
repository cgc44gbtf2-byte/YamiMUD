# frozen_string_literal: true

require_relative "support"

# Upgrades (0.29.0): data written by earlier releases' own code
# (test/fixtures/saves/<release>/data, see its README) opened by this one.
# The schema migrates with a backup first, players log in with their old
# passwords, and what they had is there: money, equipment worn, companions,
# vehicles. The world, the ledger and the data directory all check out, and
# all of it survives this engine's own save and a restart.
class TestUpgrades < Minitest::Test
  include IntegrationHelpers

  PACKS = %w[example worldkit rpg resources equipment advancement combat appearance effects vehicles economy companions].freeze
  FIXTURES = File.join(__dir__, "..", "fixtures", "saves")

  def config = { "game" => { "content_packs" => PACKS, "start_room" => "sanctum:hall" } }

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError, Minitest::Assertion => e; e; end) })
    r = q.pop
    raise r if r.is_a?(Exception)

    r
  end

  def boot_copy_of(release)
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    FileUtils.cp_r(File.join(FIXTURES, release, "data"), File.join(@root, "data"))
    start_engine(@root, config)
  end

  # Everything Pia had in the 0.27.0 save, checked in the running engine.
  def assert_pia_whole(label)
    on_loop do
      pia = @engine.world.players.find { |c| c.name == "Pia" } or flunk("#{label}: Pia is not in the game")
      eco = @engine.economy
      assert_equal 750, eco.carried(pia, "crowns").to_i, "#{label}: Pia's money"
      sword = pia.items.find { |i| i.proto_id == "armory:steel_sword" } or flunk("#{label}: Pia's sword")
      assert YamiMUD::Gear::ItemData.worn?(sword), "#{label}: the sword is still wielded"
      pups = @engine.companions.companions_of(pia)
      assert_equal ["wolf_pup"], pups.map { |c| c.companion_data["t"] }, "#{label}: Pia's companion"
      assert_equal pia.id, pups.first.companion_data["o"], "#{label}: owned by her"
      jeep = @engine.vehicles.vehicles.find { |v| v.proto_id == "motorpool:jeep" } or flunk("#{label}: the jeep")
      assert @engine.vehicles.owner?(pia, jeep), "#{label}: the jeep is Pia's"
      report = @engine.world.integrity_report
      assert(report.is_a?(Hash) ? report.values.all? { |v| v.respond_to?(:empty?) ? v.empty? : !v } : Array(report).empty?, "#{label}: world integrity #{report.inspect}")
      audit = eco.ledger.audit
      assert(audit.respond_to?(:empty?) ? audit.empty? : (audit.is_a?(Hash) ? audit.fetch("ok", audit["problems"].to_a.empty?) : audit), "#{label}: ledger audit #{audit.inspect}")
      true
    end
  end

  def test_a_0_27_0_save_upgrades_with_nothing_lost
    boot_copy_of("0.27.0")
    meta = JSON.parse(File.read(File.join(@root, "data", "meta.json")))
    assert_equal YamiMUD::Migrator::CURRENT, meta["schema"], "migrated to the current schema"
    backups = @engine.backups.list
    assert(backups.any? { |b| b.include?("pre-migration-v9") }, "a backup before migrating: #{backups.inspect}")

    pia = login("Pia", "Pia")
    pia.cmd("say back again", "You say")
    assert_pia_whole("after the upgrade")
    pia.send_line("quit")
    wait_until(10) { on_loop { @engine.world.players.none? { |c| c.name == "Pia" } } }

    # Saved by this engine, then read back by it.
    stop_engine
    findings = YamiMUD::Fsck.new(YamiMUD::Store.new(File.join(@root, "data"), fsync: false)).run.findings
    assert_empty findings.select { |f| f.severity == :error }, "fsck: #{findings.map(&:to_a).inspect}"
    start_engine(@root, config)
    pia = login("Pia", "Pia")
    pia.cmd("say and again", "You say")
    assert_pia_whole("after a restart on the upgraded data")
  end

  # (1.1.0) A 1.0.0 save has this format already: nothing is migrated, no
  # backup is needed, and everything is there, also after this engine's own
  # save and a hot start on it.
  def test_a_1_0_0_save_opens_as_it_is
    before = JSON.parse(File.read(File.join(FIXTURES, "1.0.0", "data", "meta.json")))["schema"]
    assert_equal YamiMUD::Migrator::CURRENT, before, "the same data schema"
    boot_copy_of("1.0.0")
    refute(@engine.backups.list.any? { |b| b.include?("pre-migration") })
    pia = login("Pia", "Pia")
    pia.cmd("say back again", "You say")
    assert_pia_whole("opened by this engine")
    pia.cmd("score", /Character overview/)
    pia.send_line("quit")
    wait_until(10) { on_loop { @engine.world.players.none? { |c| c.name == "Pia" } } }
    stop_engine
    findings = YamiMUD::Fsck.new(YamiMUD::Store.new(File.join(@root, "data"), fsync: false)).run.findings
    assert_empty findings.select { |f| f.severity == :error }, "fsck: #{findings.map(&:to_a).inspect}"
    start_engine(@root, config)
    pia = login("Pia", "Pia")
    pia.cmd("say and again", "You say")
    assert_pia_whole("after a restart")
  end
end
