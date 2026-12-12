# frozen_string_literal: true

require "test_helper"
require_relative "../effects_support"

# Final hardening before the public 1.0.0 release, each with regression tests:
#
#   1. the maintenance lock: restores, recovery and server starts exclude
#      one another; no server opens the data while a restore changes it
#   2. backups and restore journals are validated: no null or non-object
#      documents where objects belong; a malformed journal recovers nothing
#   3. help records through the Studio's general record routes follow the
#      effective help permissions
class TestReleaseHardening < Minitest::Test
  include YamiMUD
  include TestSupport
  include EffectsSupport

  def data_with(dir, marker)
    FileUtils.mkdir_p(File.join(dir, "players"))
    File.write(File.join(dir, "meta.json"), JSON.generate({ "schema" => Migrator::CURRENT, "snapshot_seq" => 1 }))
    File.write(File.join(dir, "players", "#{marker}.json"), JSON.generate({ "id" => "c-#{marker}", "name" => marker.capitalize, "snapshot" => 1 }))
  end

  def manager
    @data = File.join(@root, "data")
    @bk = File.join(@root, "backups")
    data_with(@data, "older")
    b = BackupManager.new(data_dir: @data, backup_dir: @bk)
    name = File.basename(b.snapshot!("test"))
    FileUtils.rm_rf(@data)
    data_with(@data, "current")
    [b, name]
  end

  def files(dir) = Dir.glob(File.join(dir, "**", "*")).map { |f| f.delete_prefix(dir) }.reject { |f| f.end_with?(".maintenance.lock") }.sort

  # Another process holding a lock file until told to let go.
  def held_by_another_process(path)
    r, w = IO.pipe
    ready_r, ready_w = IO.pipe
    pid = fork do
      r.close
      ready_r.close
      f = File.open(path, File::RDWR | File::CREAT, 0o600)
      f.flock(File::LOCK_EX)
      f.write("held by test process #{Process.pid}")
      f.flush
      ready_w.write("x")
      ready_w.close
      sleep 0.02 until File.exist?("#{path}.release-test")
    end
    w.close
    ready_w.close
    ready_r.read(1)
    yield
  ensure
    File.write("#{path}.release-test", "") if path
    Process.kill("TERM", pid) rescue nil
    Process.wait(pid) rescue nil
    FileUtils.rm_f("#{path}.release-test")
  end

  # -- 1. the maintenance lock ----------------------------------------------------------------------

  def test_a_restore_is_refused_while_another_restore_or_start_holds_the_lock
    b, name = manager
    before = files(@data)
    lock = MaintenanceLock.path(@data)
    refute lock.start_with?("#{@data}/"), "the lock lives beside the data directory, not in it"
    held_by_another_process(lock) do
      err = assert_raises(StorageError) { b.restore!(name) }
      assert_match(/busy.*restore of #{name} refused/m, err.message)
      assert_equal before, files(@data)
      refute File.exist?(BackupManager.staging_path(@data)), "no staging copy was made"
      assert_raises(StorageError) { BackupManager.recover_interrupted!(@data) }
    end
    assert b.restore!(name), "free again once the other process lets go"
  end

  def test_a_restore_is_refused_while_a_server_holds_the_data
    b, name = manager
    before = files(@data)
    held_by_another_process(File.join(@data, Engine::LOCK)) do
      err = assert_raises(StorageError) { b.restore!(name) }
      assert_match(/server is running.*Nothing was changed/m, err.message)
    end
    assert_equal before.reject { |f| f.end_with?(".lock") }, files(@data).reject { |f| f.end_with?(".lock") }
  end

  def test_a_server_does_not_open_the_data_while_a_restore_holds_the_lock
    fxboot
    data = @engine.config.path_for("storage.data_dir")
    @engine.shutdown!
    FileUtils.rm_rf(data) # (as between the two renames of a restore: no data directory)
    held_by_another_process(MaintenanceLock.path(data)) do
      err = assert_raises(StorageError) { fxboot }
      assert_match(/busy.*server start refused/m, err.message)
      refute File.directory?(data), "the server neither created nor opened the data directory"
    end
  end

  # (offline tools) acquire! holds the lock until the process ends, even
  # through re-entrant holds inside it.
  def test_an_offline_tool_holds_the_lock_until_it_exits
    data = File.join(@root, "data")
    r, w = IO.pipe
    go_r, go_w = IO.pipe
    pid = fork do
      r.close
      go_w.close
      MaintenanceLock.acquire!(data, what: "fsck")
      MaintenanceLock.hold(data, what: "restore recovery") { nil } # (a nested hold, released)
      w.write("x")
      w.close
      go_r.read(1) # (the tool's work, until told to exit)
      exit!(0)
    end
    w.close
    go_r.close
    r.read(1)
    err = assert_raises(StorageError) { MaintenanceLock.hold(data, what: "restore") { flunk "ran beside an offline tool" } }
    assert_match(/busy \(fsck by process #{pid}\)/, err.message)
    go_w.write("x")
    go_w.close
    Process.wait(pid)
    assert_equal :ok, MaintenanceLock.hold(data, what: "restore") { :ok }, "released when it exits"
  end

  def test_the_lock_is_held_through_recovery_and_released
    b, name = manager
    seen = []
    b.swap_hook = -> { seen << MaintenanceLock.held?(@data) }
    b.restore!(name)
    assert_equal [true], seen, "held during the swap"
    refute MaintenanceLock.held?(@data), "released after"
    held = nil
    File.write(BackupManager.journal_path(@data), JSON.generate({ "state" => "swapping" }))
    BackupManager.singleton_class.alias_method(:real_rollback!, :rollback!)
    BackupManager.define_singleton_method(:rollback!) { |*a| held = MaintenanceLock.held?(a[2]); real_rollback!(*a) }
    begin
      FileUtils.mkdir_p(BackupManager.staging_path(@data)) # (so recovery rolls back)
      BackupManager.recover_interrupted!(@data)
    ensure
      BackupManager.singleton_class.alias_method(:rollback!, :real_rollback!)
    end
    assert held, "recovery works under the lock"
    refute MaintenanceLock.held?(@data)
  end

  # -- 2. validation --------------------------------------------------------------------------------

  def test_backups_with_null_or_non_object_documents_are_refused
    { "players/older.json" => "null", "players/older.json " => "[1, 2]", "meta.json" => "null", "meta.json " => '"schema"',
      "accounts/older.json" => "null", "world/areas/x.json" => "null", "world/areas/y.json" => '{"rooms": [null]}',
      "world/areas/z.json" => '{"rooms": 7}', "world/state/r.json" => "42" }.each do |rel, body|
      b, name = manager
      path = File.join(@bk, name, rel.strip)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, body)
      before = files(@data)
      fsck = b.check(name)
      assert_operator fsck.errors, :>=, 1, "#{rel.strip} as #{body}: #{fsck.report}"
      assert_match(/not a JSON object|not a list|a room that is not/, fsck.report)
      assert_match(/failed its check/, assert_raises(StorageError) { b.restore!(name) }.message, "#{rel.strip} as #{body}")
      assert_equal before, files(@data), "nothing changed (#{rel.strip} as #{body})"
      FileUtils.rm_rf(@root)
      @root = tmpdir
    end
  end

  def test_valid_data_still_passes
    b, name = manager
    assert_equal 0, b.check(name).errors
    meta = File.join(@bk, name, "meta.json")
    File.delete(meta)
    assert_equal 0, b.check(name).errors, "a missing meta.json is still allowed (older data)"
  end

  def test_a_malformed_restore_journal_recovers_nothing
    outside = File.join(@root, "elsewhere")
    { "unreadable" => "{ not json", "null" => "null", "a list" => "[]",
      "another state" => JSON.generate({ "state" => "done" }),
      "staging elsewhere" => JSON.generate({ "state" => "swapping", "staging" => outside }),
      "aside elsewhere" => JSON.generate({ "state" => "swapping", "aside" => outside }),
      "aside not a sibling" => JSON.generate({ "state" => "swapping", "aside" => "#{@root}/x/data.pre-restore-1" }),
      "aside not a string" => JSON.generate({ "state" => "swapping", "aside" => { "x" => 1 } }) }.each do |why, body|
      _, = manager
      FileUtils.mkdir_p(outside)
      File.write(File.join(outside, "precious"), "keep")
      FileUtils.mkdir_p(BackupManager.staging_path(@data))
      journal = BackupManager.journal_path(@data)
      File.write(journal, body)
      before = files(@root)
      err = assert_raises(StorageError, why) { BackupManager.recover_interrupted!(@data) }
      assert_match(/not a restore journal this engine wrote.*nothing was done/m, err.message, why)
      assert_equal before, files(@root), "#{why}: nothing renamed or removed"
      assert File.exist?(journal), "#{why}: the journal is left for an operator"
      FileUtils.rm_rf(@root)
      @root = tmpdir
      outside = File.join(@root, "elsewhere")
    end
  end

  def test_a_server_will_not_start_on_a_malformed_journal
    fxboot
    data = @engine.config.path_for("storage.data_dir")
    @engine.shutdown!
    File.write(BackupManager.journal_path(data), "null")
    assert_raises(StorageError) { fxboot }
    assert File.directory?(data), "the data is untouched"
  end

  # -- 3. help records through the general record routes ----------------------------------------------

  Req = Studio::HTTP::Request

  def studio(account, verb, path, params = {})
    sess = @sessions.create(account, "127.0.0.1")
    headers = { "content-type" => "application/json", "host" => "localhost", "x-csrf-token" => sess.csrf }
    req = Req.new(method: verb, path: path, query: verb == "GET" ? params.transform_values(&:to_s) : {}, headers: headers,
                  body: verb == "POST" ? JSON.generate(params) : "", host: "127.0.0.1", cookies: { Studio::Sessions::COOKIE => sess.token })
    out = nil
    @engine.studio.api.handle(req, nil, ->(st, payload, *_) { out = [st, payload] })
    out
  end

  def test_builders_cannot_read_restricted_help_records_through_the_record_routes
    cfg = Config.deep_merge({ "game" => { "content_packs" => FX_PACKS, "start_room" => "sanctum:hall", "strict_content" => true },
                              "studio" => { "enabled" => true, "port" => 0 } }, {})
    @engine = Engine.new(build_config(@root, cfg)).boot!
    @world = @engine.world
    @sessions = @engine.studio.sessions
    bob = @engine.accounts.create("Bob", "secret123", role: "builder")
    ada = @engine.accounts.create("Ada", "secret123", role: "admin")
    @world.geography.records["help_topic"] = {
      "shutdown" => { "text" => "How to stop the server (staff notes).", "permission" => "play" }, # (a command's admin stands)
      "staffnotes" => { "text" => "Ban list policy.", "permission" => "admin" },
      "fishing" => { "text" => "Cast where there's water." }
    }
    @engine.world_definitions_changed
    st, list = studio(bob, "GET", "/api/records", { "type" => "help_topic" })
    assert_equal 200, st
    ids = list["items"].map { |r| r["id"] }
    assert_equal ["fishing"], ids, "only what a builder may read"
    %w[shutdown staffnotes].each do |id|
      st, body = studio(bob, "GET", "/api/record", { "type" => "help_topic", "id" => id, "where" => "global" })
      assert_equal 404, st, "#{id}: as if it weren't there"
      refute_includes body.to_s, "staff notes"
      refute_includes body.to_s, "Ban list"
    end
    st, body = studio(bob, "GET", "/api/record", { "type" => "help_topic", "id" => "fishing", "where" => "global" })
    assert_equal 200, st
    assert_includes body["data"]["text"], "water"
    st, = studio(bob, "POST", "/api/record/set", { "type" => "help_topic", "id" => "staffnotes", "where" => "global", "field" => "text", "value" => "x" })
    assert_equal 403, st
    st, list = studio(ada, "GET", "/api/records", { "type" => "help_topic" })
    assert_equal %w[fishing shutdown staffnotes], list["items"].map { |r| r["id"] }.sort, "admins read them all"
    st, body = studio(ada, "GET", "/api/record", { "type" => "help_topic", "id" => "staffnotes", "where" => "global" })
    assert_equal [200, "Ban list policy."], [st, body["data"]["text"]]
    # records of every other type are unchanged
    st, list = studio(bob, "GET", "/api/records", {})
    assert_equal 200, st
    refute(list["items"].any? { |r| r["type"] == "help_topic" && r["id"] != "fishing" })
  end

  # (in-game) recedit and reclist follow the same rule as the Studio
  def run_as(actor, line, role)
    sess = Struct.new(:lines, :account) do
      def send_line(t) = (lines << ANSI.strip(t.to_s))
      def write(t) = send_line(t)
      def role = account.role
      def respond_to_missing?(*) = true
      def method_missing(*) = nil # (whatever else a session is asked: nothing)
    end.new([], Struct.new(:name, :role).new(actor.name.downcase, role))
    verb, args = line.split(" ", 2)
    command = @engine.commands.lookup(verb, role) or return "Huh?"
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: command, verb: verb, args: args.to_s)
    @engine.instance_variable_get(:@dispatcher).execute(ctx)
    sess.lines.join("\n")
  end

  def test_recedit_and_reclist_follow_the_help_permissions
    fxboot
    bob = person("Bob")
    @world.areas["wardrobe"].builders << "bob" # (an area of his: global records are admins' anyway)
    recs = (@world.areas["wardrobe"].records["help_topic"] ||= {})
    recs.merge!("shutdown" => { "text" => "How to stop the server (staff notes).", "permission" => "play" },
                "staffnotes" => { "text" => "Ban list policy.", "permission" => "admin" },
                "fishing" => { "text" => "Cast where there's water." })
    @engine.world_definitions_changed
    list = run_as(bob, "reclist help_topic", "builder")
    assert_match(/fishing/, list)
    refute_match(/shutdown|staffnotes/, list, "a builder lists only what they may read")
    %w[shutdown staffnotes].each do |id|
      %W[show set\ text\ x delete].each do |verb|
        out = run_as(bob, "recedit help_topic #{id} in wardrobe #{verb}", "builder")
        assert_match(/No help_topic #{id} in/, out, "#{id} #{verb}: as if it weren't there")
        refute_match(/staff notes|Ban list/, out)
      end
    end
    assert_equal "How to stop the server (staff notes).", recs["shutdown"]["text"], "unchanged"
    assert recs.key?("staffnotes"), "not deleted"
    assert_match(/water/, run_as(bob, "recedit help_topic fishing in wardrobe show", "builder"), "what he may read, as before")
    recs.delete("shutdown")
    assert_match(/may not write help for shutdown/, run_as(bob, "recedit help_topic shutdown in wardrobe create", "builder"),
                 "nor create one for an admin command")
    refute recs.key?("shutdown")
    assert_match(/Ban list/, run_as(bob, "recedit help_topic staffnotes in wardrobe show", "admin"), "admins read it")
    assert_match(/staffnotes/, run_as(bob, "reclist help_topic", "admin"))
  end
end
