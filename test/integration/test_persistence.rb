# frozen_string_literal: true

require_relative "support"

class TestPersistence < Minitest::Test
  include IntegrationHelpers

  def setup
    @root = tmpdir
  end

  def data(*parts) = File.join(@root, "data", *parts)

  def test_online_building_survives_restart
    start_engine
    a = new_player("Alice", "Aria")
    a.cmd("dig east hall Great Hall", "Dug east to limbo:hall (and west back)")
    a.cmd("e", "Great Hall")
    a.cmd("rset desc", "Editing")
    a.send_line("Tall pillars line the walls.")
    a.send_line("Banners hang from them.")
    a.cmd(".", "Saved.")
    a.cmd("rset prop lighting \"dim\"", "Updated.")
    a.cmd("eset west door wooden gate", "flags=door")
    a.cmd("eset west closed", "flags=closed,door")
    a.cmd("pcreate item sword a steel sword", "Prototype limbo:sword (item) created.")
    a.cmd("pset sword keywords sword steel", "updated")
    a.cmd("pset sword prop damage [1,6]", "updated")
    a.cmd("pset sword prop material forged steel", "updated") # plain string literal
    a.cmd("pset sword prop bad", "A value is required.")
    a.cmd("pcreate npc guard a stern guard", "created")
    a.cmd("pset guard behavior add nonexistent", "No behaviour named")
    a.cmd("reset add sword 2", "Reset added")
    a.cmd("reset run", "reset")
    a.cmd("look", /a steel sword \(x2\)/)
    a.cmd("get sword", "You get a steel sword.")
    a.cmd("spawn guard", "You create a stern guard.")
    a.cmd("stat sword", /"proto_id": "limbo:sword"/)
    a.cmd("asave", "World saved")
    a.cmd("quit", "Goodbye")
    stop_engine

    start_engine
    room = @engine.world.room("limbo:hall")
    assert_equal "Tall pillars line the walls.\nBanners hang from them.", room.description
    assert_equal "dim", room[:lighting]
    assert room.get_exit("west").closed?
    assert_equal [1, 6], @engine.world.prototype("limbo:sword")["props"]["damage"]
    assert_equal "forged steel", @engine.world.prototype("limbo:sword")["props"]["material"]
    assert_equal 2, room.items.count { |i| i.proto_id == "limbo:sword" }, "one on floor + one respawned by reset"
    a = login("Alice", "Aria")
    a.cmd("i", "a steel sword")
    a.cmd("look", /Great Hall/)
  end

  def test_graceful_shutdown_saves_and_disconnects
    start_engine
    a = new_player("Alice", "Aria")
    b = new_player("Bobby", "Brom")
    b.cmd("shutdown", "Huh?")
    a.cmd("shutdown 3", "shut down in 3 seconds")
    b.expect("shut down in 3 seconds")
    a.cmd("shutdown cancel", "Shutdown cancelled.")
    a.send_line("shutdown now")
    b.expect("server is shutting down")
    assert b.closed_by_server?(timeout: 5)
    @thread.join(5)
    assert_equal :stopped, @engine.state
    refute File.exist?(data(".running")), "clean shutdown removes the crash marker"
    assert File.exist?(data("players", "brom.json"))
    assert_operator @engine.backups.list.size, :>=, 1
    File.open(data("yamimud.lock")) { |f| assert f.flock(File::LOCK_EX | File::LOCK_NB), "lock released" }
  end

  def test_crash_recovery_replays_journal_and_snapshots
    cfg = build_config(@root)
    e1 = YamiMUD::Engine.new(cfg).boot!
    area = e1.world.areas["limbo"]
    e1.world.create_room(area, "vault", "Vault")
    # Simulate a crash mid-save: the transaction is journalled and committed
    # but the process dies before the files are written.
    e1.store.journal.append([
                              { "op" => "begin", "tx" => "crash" },
                              { "op" => "write", "tx" => "crash", "path" => "world/areas/limbo.json",
                                "data" => "#{JSON.generate(area.to_h)}\n" },
                              { "op" => "commit", "tx" => "crash" }
                            ])
    e1.server.stop
    e1.send(:release_lock) # the process "died": lock released, marker left behind
    assert File.exist?(data(".running"))

    e2 = YamiMUD::Engine.new(build_config(@root)).boot!
    assert e2.world.room("limbo:vault"), "journal replay restored the committed write"
    assert(e2.backups.list.any? { |n| n.end_with?("pre-recovery") })
    e2.shutdown!
  end

  def test_second_server_on_same_data_dir_is_refused
    start_engine
    assert_raises(YamiMUD::Error) { YamiMUD::Engine.new(build_config(@root, "network" => { "port" => 0 })).boot! }
  end

  def test_inventory_and_settings_persist_across_quit
    start_engine(@root, "game" => { "content_packs" => [] })
    a = new_player("Alice", "Aria")
    a.cmd("pcreate item gem a ruby gem", "created")
    a.cmd("spawn gem", "You create a ruby gem.")
    a.cmd("color off", "Colour disabled.")
    a.cmd("quit", "Goodbye")
    a2 = login("Alice", "Aria")
    a2.cmd("inventory", "a ruby gem")
    saved = JSON.parse(File.read(data("players", "aria.json")))
    assert_equal "off", saved["settings"]["color"]
    assert_equal "limbo:void", saved["room_id"]
  end

  def test_linkdead_character_is_saved_and_removed_after_timeout
    start_engine(@root, "network" => { "linkdead_timeout" => 0.3 })
    a = new_player("Alice", "Aria")
    a.raw.close
    wait_until { @engine.world.players.empty? }
    assert File.exist?(data("players", "aria.json"))
  end

  def test_kick_and_ban
    start_engine
    admin = new_player("Alice", "Aria")
    victim = new_player("Bobby", "Brom")
    admin.cmd("kick brom", "Brom kicked.")
    victim.expect("disconnected by an administrator")
    assert victim.closed_by_server?
    admin.cmd("ban Bobby", "Bobby banned.")
    c = client
    c.expect("Account name:")
    c.cmd("Bobby", "Password:")
    c.cmd("secret123", "banned")
    admin.cmd("unban Bobby", "Bobby unbanned.")
  end

  def test_password_change
    start_engine
    a = new_player("Alice", "Aria")
    a.cmd("password", "Current password:")
    a.cmd("secret123", "New password:")
    a.cmd("newsecret9", "Repeat new password:")
    a.cmd("newsecret9", "Password changed.")
    a.cmd("quit", "Goodbye")
    c = login("Alice", "Aria", password: "newsecret9")
    c.cmd("say ok", "You say")
  end
end
