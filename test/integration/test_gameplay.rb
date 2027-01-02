# frozen_string_literal: true

require_relative "support"

class TestGameplay < Minitest::Test
  include IntegrationHelpers

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @overrides = { "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall", "strict_content" => true } }
    start_engine(@root, @overrides)
  end

  def test_account_creation_login_and_room_view
    alice = new_player("Alice", "Aria")
    alice.cmd("look", /Hall of Arrival.*Exits: \[north\] east.*the keeper is here/m)
    alice.cmd("who", /Aria \[owner\].*1 player online/m)
    alice.cmd("help ponder", "Show the others that you are thinking")
    alice.cmd("ponder", "You ponder")
    alice.cmd("help yamimud", "modular MUD engine")
  end

  def test_two_players_communicate_and_see_each_other
    a = new_player("Alice", "Aria")
    b = new_player("Bobby", "Brom")
    a.expect("Brom has entered the world.")
    a.expect(/the keeper says, 'Welcome, Brom.'/)
    b.cmd("say hello all", "You say, 'hello all'")
    a.expect("Brom says, 'hello all'")
    a.expect("the keeper nods thoughtfully.")
    a.cmd(": waves", "Aria waves")
    b.expect("Aria waves")
    a.cmd("tell brom psst", "You tell Brom, 'psst'")
    b.expect("Aria tells you, 'psst'")
    b.cmd("reply hi back", "You tell Aria")
    a.expect("Brom tells you, 'hi back'")
    a.cmd("chat global hello", "[Chat] Aria: global hello")
    b.expect("[Chat] Aria: global hello")
    b.cmd("channels chat off", "muted")
    a.cmd("chat second", "[Chat] Aria: second")
    refute_includes b.drain(0.2), "second"
  end

  def test_movement_doors_containers_and_items
    a = new_player("Alice", "Aria")
    a.cmd("north", "The oak door is closed.")
    a.cmd("open north", "You open the oak door.")
    a.cmd("n", /Silent Library/)
    a.cmd("look south", "The oak door is open.")
    a.cmd("s", "Hall of Arrival")
    a.cmd("close door", "You close the oak door.")
    assert @engine.world.room("sanctum:library").get_exit("south").closed?, "door mirrored on far side"

    a.cmd("east", "Walled Garden")
    a.cmd("get chest", "You can't take a stone chest.")
    a.cmd("get lantern", "You get a brass lantern.")
    a.cmd("put lantern in chest", "It is closed.")
    a.cmd("open chest", "You open a stone chest.")
    a.cmd("put lantern in chest", "You put a brass lantern in a stone chest.")
    a.cmd("look in chest", /It contains:\s+a brass lantern/)
    a.cmd("get all from chest", "You get a brass lantern from a stone chest.")
    a.cmd("i", /You are carrying:\s+a brass lantern/)
    a.cmd("drop lantern", "You drop a brass lantern.")
    a.cmd("get all.lantern", "You get a brass lantern")
    a.cmd("xyzzy", "Huh?")
  end

  def test_failing_command_is_isolated
    expect_swallowed(/command 'explode'.*ZeroDivisionError: kaboom/, /command 'bail'.*SystemExit/, /command 'recurse'.*SystemStackError/)
    @engine.commands.register("explode", owner: :test) { |_ctx| raise ZeroDivisionError, "kaboom" }
    @engine.commands.register("bail", owner: :test) { |_ctx| exit 1 }
    @engine.commands.register("recurse", owner: :test) do |_ctx|
      f = ->(n) { f.(n + 1) }
      f.(0)
    end
    a = new_player("Alice", "Aria")
    b = new_player("Bobby", "Brom")
    a.cmd("explode", /Something went wrong.*incident [0-9a-f]{8}/)
    a.cmd("bail", "Something went wrong")
    a.cmd("recurse", "Something went wrong", timeout: 10)
    a.cmd("say still here", "You say, 'still here'")
    b.expect("Aria says, 'still here'")
    assert_equal :running, @engine.state
  end

  def test_abrupt_disconnect_linkdead_and_reconnect
    a = new_player("Alice", "Aria")
    b = new_player("Bobby", "Brom")
    a.expect("Brom has entered")
    b.raw.close
    a.expect("Brom has lost their link.")
    a.cmd("look", /Brom is here\. \(link-dead\)/)
    a.cmd("say anyone?", "You say") # unaffected

    b2 = login("Bobby", "Brom")
    a.expect("Brom has reconnected.")
    b2.cmd("say back", "You say, 'back'")
    a.expect("Brom says, 'back'")
  end

  def test_takeover_by_second_login
    a1 = new_player("Alice", "Aria")
    a2 = login("Alice", "Aria")
    a1.expect("taken over")
    assert a1.closed_by_server?
    a2.cmd("say one session", "You say, 'one session'")
    assert_equal 1, @engine.world.players.size
  end

  def test_garbage_and_flood_input_do_not_disturb_others
    a = new_player("Alice", "Aria")
    evil = client
    evil.expect("Account name:")
    evil.raw.write("\xFF\xFA\x18".b + ("A" * 5000) + "\xFF\xF0\x00\xFF\xFF\xC3\x28\e[31m\r\n".b)
    evil.raw.write(("spam\n" * 500))
    evil.raw.write("x" * 50_000)
    a.cmd("say ok", "You say, 'ok'")
    assert_equal :running, @engine.state
  end

  def test_wrong_password_and_lockout
    new_player("Alice", "Aria").cmd("quit", "Goodbye")
    c = client
    c.expect("Account name:")
    c.cmd("Alice", "Password:")
    c.cmd("bad1", "Incorrect password.")
    c.cmd("bad2", "Incorrect password.")
    c.send_line("bad3")
    c.expect("Too many failed attempts.")
    assert c.closed_by_server?
  end

  def test_permissions_enforced
    owner = new_player("Alice", "Aria")
    player = new_player("Bobby", "Brom")
    player.cmd("dig north x", "Huh?")
    player.cmd("shutdown", "Huh?")
    player.cmd("setrole Bobby owner", "Huh?")
    owner.cmd("setrole Bobby builder", "Bobby is now builder.")
    player.expect("Your role is now builder.")
    player.cmd("dig north x", "You are not a builder of area 'sanctum'.")
    owner.cmd("aset builder add Bobby", "Area sanctum updated.")
    player.cmd("dig up attic The Attic", "Dug up to sanctum:attic")
    player.cmd("setrole Alice player", "Huh?")
  end
end
