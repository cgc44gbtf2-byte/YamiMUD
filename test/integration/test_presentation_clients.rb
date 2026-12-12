# frozen_string_literal: true

require_relative "support"

# The presentation layer over real connections (1.0.0): Telnet with and
# without NAWS, a client that refuses UTF-8 and one that announces a screen
# reader, WebSocket, GMCP left unchanged, preferences kept across logins,
# prompts, and help as each role may see it.
class TestPresentationClients < Minitest::Test
  include IntegrationHelpers

  # A Mudlet-like client that announces a screen reader (MTTS bit 64) and
  # refuses UTF-8.
  class AccessibleClient < TestClient
    def subneg(data)
      opt = data.getbyte(0)
      body = data.byteslice(1..) || "".b
      if opt == T::TTYPE && body.getbyte(0) == 1
        @ttype_round += 1
        return subneg_out(T::TTYPE, "\x00#{['MUDLET', 'ANSI-TRUECOLOR', 'MTTS 2413'][[@ttype_round, 3].min - 1]}") && false
      end
      if opt == T::CHARSET && body.getbyte(0) == 1
        subneg_out(T::CHARSET, "\x03")
        return false
      end
      if opt == T::NEW_ENVIRON && body.getbyte(0) == 1
        subneg_out(T::NEW_ENVIRON, "\x00\x00CLIENT_NAME\x01MUDLET\x00MTTS\x012413")
        return false
      end
      super
    end
  end

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def boot(extra = {})
    start_engine(@root, YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example rpg resources equipment combat], "start_room" => "sanctum:hall" } }, extra))
  end

  # (the prompt may sit before the first line of a reply)
  def header_width(text) = text.lines.map(&:chomp).filter_map { |l| l[/(?:── |-- ).*\z/] }.first&.length

  def test_width_follows_naws_and_the_preference
    boot
    plain = new_player("Alice", "Aria")
    plain.drain(0.3)
    plain.send_line("help")
    assert_equal 80, header_width(plain.drain(0.5)), "no NAWS: 80 columns"
    plain.cmd("prefs width 64", "width is now 64")
    plain.send_line("help topics")
    assert_equal 64, header_width(plain.drain(0.5))

    m = client(mudlet: true)
    m.expect("Account name:")
    m.cmd("Mud", "(y/n)")
    m.cmd("y", "Choose a password:")
    m.cmd("secret123", "Repeat the password:")
    m.cmd("secret123", "Choice:")
    m.cmd("new", "Character name:")
    m.cmd("Mira", "> ")
    m.drain(0.3)
    m.send_line("help")
    out = m.drain(0.5)
    assert_equal 120, header_width(out), "Mudlet's window: 120 columns"
    assert_includes out, "─", "a UTF-8 client gets Unicode lines"
  end

  def test_ascii_and_screen_reader_clients
    boot
    c = AccessibleClient.new(@engine.server.port("telnet"), mudlet: true)
    (@clients ||= []) << c
    c.expect("Account name:")
    c.cmd("Sri", "(y/n)")
    c.cmd("y", "Choose a password:")
    c.cmd("secret123", "Repeat the password:")
    c.cmd("secret123", "Choice:")
    c.cmd("new", "Character name:")
    c.cmd("Sira", "> ")
    c.drain(0.3)
    c.send_line("prefs")
    out = c.drain(0.5)
    assert_match(/^Preferences: \d+ columns, ASCII, screen reader$/, out, "detected: no UTF-8, a screen reader")
    refute_match(/[─•█]/, out)
    assert_match(/^Preference: theme, Setting: default, About: colour theme$/, out, "tables read as header: value")
    c.send_line("help look")
    sr = c.drain(0.5)
    assert_match(/^LOOK: Getting Started$/, sr)
    assert_match(/^Syntax:$/, sr)
    c.cmd("prefs screenreader off", "screenreader is now off")
    c.send_line("help look")
    assert_match(/-- LOOK -+ Getting Started $/, c.drain(0.5), "ASCII frames once the screen reader is off")
  end

  def test_preferences_and_prompts_persist_across_logins
    boot
    a = new_player("Alice", "Aria")
    a.cmd("prefs combat compact", "combat is now compact")
    a.cmd("theme high_contrast", "Theme: high_contrast")
    a.cmd("prompt custom %{room} > ", "Preview")
    a.send_line("look")
    assert_includes a.drain(0.5), "Hall of Arrival >", "the custom prompt, live"
    a.cmd("quit", /./)
    a.closed_by_server?
    b = login("Alice", "Aria")
    b.drain(0.3)
    b.send_line("prefs")
    out = b.drain(0.5)
    assert_match(/combat\s+compact/, out)
    assert_match(/theme\s+high_contrast/, out)
    assert_match(/prompt\s+custom/, out)
    assert_includes out, "Hall of Arrival >"
    b.cmd("prompt off", "Prompt: off")
    b.cmd("prefs brief on", "brief is now on")
    dest = @engine.world.room(@engine.world.room("sanctum:hall").get_exit("east").to)
    refute_empty dest.description
    b.send_line("east")
    moved = b.drain(0.6)
    assert_includes moved, YamiMUD::ANSI.strip(dest.name), "brief: the room's name"
    refute_includes moved, dest.description.split(/[.\n]/).first.strip, "brief: not its description"
    b.send_line("look")
    assert_includes b.drain(0.5), dest.description.split(/[.\n]/).first.strip, "look still shows everything"
    b.cmd("prompt nonsense", "prompt: one of")
    b.cmd("prompt custom %{mana}>", "unknown prompt tokens: mana")
  end

  def test_help_by_role_and_paging
    boot
    a = new_player("Alice", "Aria") # the first account is the owner
    p = new_player("Pat", "Pip")
    p.drain(0.3)
    p.send_line("help")
    pl = p.drain(0.5)
    refute_match(/administration/i, pl, "players see no staff category")
    a.drain(0.3)
    a.send_line("help")
    assert_match(/administration\s+Administration/, a.drain(0.5))
    p.cmd("help shutdown", "No help found on 'shutdown'")
    p.cmd("prefs page 10", "page is now 10")
    p.send_line("commands")
    first = p.drain(0.5)
    assert_match(/page 1 of \d+: 'more' for the next/, first)
    assert_operator first.lines.size, :<=, 13
    p.cmd("more", /page 2 of|\S/)
    p.cmd("more stop", "Paging stopped")
    p.cmd("more", "There is nothing more to show")
  end

  def test_websocket_and_gmcp_are_unchanged
    boot("websocket" => { "enabled" => true, "port" => 0 })
    w = WSClient.new(@engine.server.port("websocket"), protocols: ["gmcp.mudstandards.org"])
    w.expect("Account name:")
    w.send_gmcp("Core.Hello", { "client" => "Test", "version" => "1" })
    w.cmd("Webby", "(y/n)")
    w.send_line("y")
    w.cmd("secret123", "Repeat")
    w.cmd("secret123", "Choice:")
    w.cmd("new", "Character name:")
    w.cmd("Weber", "Hall of Arrival")
    assert_equal "Hall of Arrival", w.gmcp_message("Room.Info")[1]["name"], "GMCP carries data, as before"
    w.cmd("help newplayer", "GETTING STARTED")
    w.cmd("prefs width 70", "width is now 70")
    w.cmd("theme muted", "Theme: muted")
  end
end
