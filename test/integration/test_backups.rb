# frozen_string_literal: true

require_relative "support"
require "open3"
require "yaml"

# Backups and restores through the real launcher (0.29.0), the way the
# operations runbook (docs/OPERATIONS.md#backups-and-restores) tells an
# operator to do them, starting from a real 0.27.0 save.
class TestBackups < Minitest::Test
  include IntegrationHelpers

  PACKS = %w[example worldkit rpg resources equipment advancement combat appearance effects vehicles economy companions].freeze
  LAUNCHER = File.join(YamiMUD::ROOT, "bin", "yamimud")

  def config = { "game" => { "content_packs" => PACKS, "start_room" => "sanctum:hall" } }

  def launcher(*args)
    out, st = Open3.capture2e(RbConfig.ruby, LAUNCHER, "--config", @cfg, "--root", @root, *args)
    [out, st.exitstatus]
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(Exception)

    r
  end

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    FileUtils.cp_r(File.join(__dir__, "..", "fixtures", "saves", "0.27.0", "data"), File.join(@root, "data"))
    # (the launcher reads the same settings as the in-process engine)
    @cfg = File.join(@root, "yamimud.yml")
    settings = YamiMUD::Config.deep_merge(build_config(@root, config).instance_variable_get(:@data).slice("game", "storage", "security"),
                                          { "network" => { "host" => "127.0.0.1", "port" => 0 },
                                            "tls" => { "enabled" => false }, "websocket" => { "enabled" => false },
                                            "logging" => { "file" => "server.log", "stdout" => false } })
    File.write(@cfg, YAML.dump(settings))
  end

  def test_a_backup_is_listed_checked_and_restored_by_the_launcher
    # Running the new engine on the old save: a backup before migrating,
    # and another at shutdown.
    start_engine(@root, config)
    pia = login("Pia", "Pia")
    pia.cmd("say before the backup", "You say")
    pia.send_line("quit")
    wait_until(10) { on_loop { @engine.world.players.none? { |c| c.name == "Pia" } } }
    stop_engine

    out, code = launcher("--list-backups")
    assert_equal 0, code, out
    pre = out[/^(\S+-pre-migration-v9)\s/, 1] or flunk("no pre-migration backup listed:\n#{out}")
    shut = out[/^(\S+-shutdown)\s/, 1] or flunk("no shutdown backup listed:\n#{out}")
    assert_match(/#{shut}\s+#{YamiMUD::Migrator::CURRENT}\s+2\s+2\s/, out, "the shutdown backup: schema, 2 players, 2 accounts")
    assert_match(/#{pre}\s+9\s/, out, "the pre-migration backup is the old schema")

    out, code = launcher("--check-backup", shut)
    assert_equal 0, code, "the backup checks out:\n#{out}"

    # Something goes wrong: a player's file is lost.
    File.delete(File.join(@root, "data", "players", "pia.json"))

    # Not while a server runs.
    server = Process.spawn(RbConfig.ruby, LAUNCHER, "--config", @cfg, "--root", @root, out: File::NULL, err: File::NULL)
    begin
      wait_until(30) { File.read(File.join(@root, "server.log")).include?("boot complete") rescue false } # rubocop:disable Style/RescueModifier
      out, code = launcher("--restore", shut)
      assert_equal 1, code, out
      assert_match(/server is running/, out)
    ensure
      Process.kill("TERM", server)
      Process.wait(server)
    end

    out, code = launcher("--restore", shut)
    assert_equal 0, code, out
    aside = out[/Previous data moved to (\S+)\./, 1] or flunk("no aside directory reported:\n#{out}")
    assert File.directory?(aside), "the replaced data is kept"
    assert File.exist?(File.join(@root, "data", "players", "pia.json")), "Pia's file is back"

    start_engine(@root, config)
    login("Pia", "Pia").cmd("say after the restore", "You say")
    on_loop do
      p = @engine.world.players.find { |c| c.name == "Pia" }
      assert_equal 750, @engine.economy.carried(p, "crowns").to_i
      assert_equal ["wolf_pup"], @engine.companions.companions_of(p).map { |c| c.companion_data["t"] }
    end
  end

  def test_a_backup_from_a_newer_engine_is_refused_before_anything_changes
    backups = File.join(@root, "backups")
    name = "20990101-000000-000-future"
    FileUtils.mkdir_p(backups)
    FileUtils.cp_r(File.join(@root, "data"), File.join(backups, name))
    File.write(File.join(backups, name, "meta.json"), JSON.generate({ "schema" => YamiMUD::Migrator::CURRENT + 1, "snapshot_seq" => 1 }))
    before = Dir.glob(File.join(@root, "data", "**", "*")).sort

    out, code = launcher("--list-backups")
    assert_match(/#{name}.*newer than this engine/, out)
    out, code = launcher("--restore", name)
    assert_equal 1, code, out
    assert_match(/newer than this engine.*Nothing was changed/, out)
    assert_equal before, Dir.glob(File.join(@root, "data", "**", "*")).sort, "the data directory is untouched"
    assert_empty Dir.glob("#{File.join(@root, 'data')}.pre-restore-*"), "nothing was moved aside"
  end

  # (1.0.0) The offline tools hold the maintenance lock: refused while a
  # restore (or a server's start) holds it, and they finish or undo an
  # interrupted restore before touching the data.
  def test_offline_tools_take_the_maintenance_lock
    data = File.join(@root, "data")
    lock = YamiMUD::MaintenanceLock.path(data)
    release = "#{lock}.release-test"
    ready_r, ready_w = IO.pipe
    pid = fork do
      ready_r.close
      f = File.open(lock, File::RDWR | File::CREAT, 0o600)
      f.flock(File::LOCK_EX)
      f.write("restore of a test backup by process #{Process.pid}")
      f.flush
      ready_w.write("x")
      ready_w.close
      sleep 0.02 until File.exist?(release)
    end
    ready_w.close
    ready_r.read(1)
    begin
      [["--fsck"], ["--fsck", "--repair"], ["--set-role", "pia=admin"]].each do |args|
        out, code = launcher(*args)
        assert_equal 1, code, "#{args.join(' ')}: #{out}"
        assert_match(/busy \(restore of a test backup.*refused/m, out, args.join(" "))
      end
      out, code = Open3.capture2e(RbConfig.ruby, LAUNCHER, "--config", @cfg, "--root", @root, "--create-owner", "Root", stdin_data: "secret123\nsecret123\n")
      assert_equal 1, code.exitstatus, out
      assert_match(/busy/, out)
    ensure
      File.write(release, "")
      Process.wait(pid)
      FileUtils.rm_f(release)
    end
    out, code = launcher("--set-role", "pia=builder")
    assert_equal 0, code, "free once the restore is done: #{out}"

    # an interrupted restore is put right before the tool reads anything
    aside = "#{data}.pre-restore-test"
    File.rename(data, aside)
    FileUtils.mkdir_p(YamiMUD::BackupManager.staging_path(data))
    File.write(YamiMUD::BackupManager.journal_path(data), JSON.generate({ "state" => "swapping", "aside" => aside }))
    out, code = launcher("--fsck")
    assert_equal 0, code, out
    assert File.directory?(File.join(data, "players")), "the previous data is back before the check, not an empty directory"
    refute File.exist?(YamiMUD::BackupManager.journal_path(data))
    refute File.directory?(aside)
  end
end
