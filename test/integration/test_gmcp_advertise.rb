# frozen_string_literal: true

require_relative "support"

# (1.0.28) The server's own Core.Supports.Set, over real connections
# (docs/PROTOCOLS.md#what-the-server-supports). Copyover: test_copyover.rb.
class TestGmcpAdvertise < Minitest::Test
  include IntegrationHelpers

  WILL, WONT, DO, DONT, GMCP = 251, 252, 253, 254, 201
  AD = "Core.Supports.Set"

  def boot(overrides = {})
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    FileUtils.mkdir_p(File.join(@root, "content", "desert"))
    File.write(File.join(@root, "content", "desert", "pack.rb"), <<~RUBY)
      gmcp_package "Desert.Weather", version: 2
      gmcp_package "Desert.Secret", enabled: false
      command("storm") { |ctx| ctx.api.gmcp(ctx.actor, "Desert.Weather", { "storm" => true }); ctx.reply("a storm") }
    RUBY
    start_engine(@root, YamiMUD::Config.deep_merge(
      { "game" => { "content_packs" => %w[example desert], "start_room" => "sanctum:hall", "strict_content" => true },
        "tls" => { "enabled" => true, "port" => 0 }, "websocket" => { "enabled" => true, "port" => 0 } }, overrides
    ))
  end

  def ws(**opts) = WSClient.new(@engine.server.port("websocket"), **opts)
  def ads(c) = c.gmcp.select { |p, _| p == AD }
  def sent?(c, verb) = c.options_seen.include?([verb, GMCP])

  # A telnet client that negotiates nothing by itself.
  def by_hand
    c = client
    c.expect("Account name:")
    c.wait_for { sent?(c, WILL) }
    c
  end

  def enter(c, account, char)
    c.expect("Account name:")
    c.cmd(account, "(y/n)")
    c.cmd("y", "Choose a password:")
    c.cmd("secret123", "Repeat the password:")
    c.cmd("secret123", "Choice:")
    c.cmd("new", "Character name:")
    c.cmd(char, "> ")
    c
  end

  def test_it_follows_the_agreement_at_once_and_comes_first
    boot
    c = by_hand
    assert_empty c.gmcp, "nothing before the client agrees"
    c.send_raw([255, DO, GMCP].pack("C*")) # no Core.Hello, no list of the client's
    list = c.gmcp_message(AD)[1]
    c.gmcp_message("Char.Login.Default")
    assert_equal [AD, "Char.Login.Default"], c.gmcp.map(&:first)
    assert_equal @engine.gmcp_packages.supported(session_of(c).protocols), list
    assert(list.all? { |l| l.is_a?(String) && l.match?(/\A[A-Za-z][\w.-]* \d+\z/) }, list.inspect)
    ["Char.Login 1", "Room.Info 1", "Comm.Channel 1", "Desert.Weather 2"].each { |l| assert_includes list, l }
    refute_match(/Desert\.Secret|Yami\.Input|Char\.Vitals/, list.join(" "), "switched off, not for Telnet, a system without content")
    assert_empty session_of(c).protocols.gmcp_supports, "the client has declared nothing"
  end

  def test_the_bytes_are_one_subnegotiation_with_a_json_array
    boot
    s = TCPSocket.new("127.0.0.1", @engine.server.port)
    raw = "".b
    more = -> { raw << s.readpartial(65_536) }
    Timeout.timeout(5) { more.call until raw.include?([255, WILL, GMCP].pack("C*")) && raw.include?("Account name:".b) }
    raw.clear
    s.write([255, DO, GMCP].pack("C*"))
    Timeout.timeout(5) { more.call until raw.scan([255, 240].pack("C*").b).size >= 2 }
    assert raw.start_with?([255, 250, GMCP].pack("C*") + "Core.Supports.Set [\"".b), raw[0, 60].inspect
    body = raw[3...raw.index([255, 240].pack("C*").b)]
    assert_equal @engine.gmcp_packages.supported(session_like).sort, JSON.parse(body.split(" ", 2)[1]).sort
  ensure
    s&.close
  end

  def session_like = Struct.new(:ws_mode, :telnet?).new(:none, true)

  def session_of(_client) = @engine.sessions.values.last

  def test_once_for_each_agreement
    boot
    c = by_hand
    3.times { c.send_raw([255, DO, GMCP].pack("C*")) }
    c.gmcp_message(AD)
    c.send_gmcp("Core.Hello", { "client" => "T", "version" => "1" })
    c.send_gmcp("Core.Supports.Set", ["Char 1"])
    c.send_gmcp("Core.Supports.Add", ["Room 1"])
    c.send_gmcp("Core.Supports.Remove", ["Room 1"])
    c.send_gmcp("Core.Supports.Set", c.gmcp_message(AD)[1]) # (a client that sends it all back)
    c.send_gmcp("Core.Ping")
    c.gmcp_message("Core.Ping")
    assert_equal 1, ads(c).size

    # taken back and agreed again: a new negotiation
    c.send_raw([255, DONT, GMCP].pack("C*"))
    c.wait_for { sent?(c, WONT) }
    c.send_raw([255, DO, GMCP].pack("C*"))
    c.wait_for { ads(c).size == 2 }
    c.drain(0.3)
    assert_equal 2, ads(c).size
  end

  def test_the_two_lists_are_kept_apart_and_strict_filtering_does_not_hold_it_back
    boot("protocols" => { "gmcp_strict_supports" => true })
    server = @engine.gmcp_packages.supported
    c = client(mudlet: true, supports: ["Char 1", "Char.Login 1"])
    enter(c, "Alice", "Aria")
    p = @engine.world.character("Aria").session.protocols
    assert_equal({ "char" => 1, "char.login" => 1 }, p.gmcp_supports)
    assert_equal server, @engine.gmcp_packages.supported, "what a client declares changes nothing here"
    assert_equal 1, ads(c).size
    assert_equal AD, c.gmcp.first.first
    assert_includes ads(c)[0][1], "Room.Info 1", "listed, though this client doesn't take it"
    assert c.gmcp_message("Char.Name")
    c.cmd("storm", "a storm")
    refute_includes c.gmcp.map(&:first), "Room.Info", "and strict filtering still holds"
    refute_includes c.gmcp.map(&:first), "Desert.Weather"
    c.send_gmcp("Core.Supports.Add", ["Room 1", "Desert 1"])
    c.cmd("storm", "a storm")
    assert_equal({ "storm" => true }, c.gmcp_message("Desert.Weather")[1])
    c.cmd("east", "Walled Garden")
    assert_equal "Walled Garden", c.gmcp_message("Room.Info")[1]["name"]
  end

  def test_switched_off_it_is_as_before
    boot("protocols" => { "gmcp_advertise_supports" => false })
    c = by_hand
    c.send_raw([255, DO, GMCP].pack("C*"))
    c.gmcp_message("Char.Login.Default")
    c.drain(0.3)
    assert_equal ["Char.Login.Default"], c.gmcp.map(&:first)
    m = enter(client(mudlet: true), "Alice", "Aria")
    assert_empty ads(m)
    assert m.gmcp_message("Room.Info")
    w = ws(protocols: ["gmcp.mudstandards.org"])
    w.expect("Account name:")
    assert_empty ads(w)
  end

  def test_clients_without_gmcp_hear_nothing_of_it
    boot
    plain = client
    enter(plain, "Alice", "Aria")
    plain.cmd("look", "Hall of Arrival")
    refusing = by_hand
    refusing.send_raw([255, DONT, GMCP].pack("C*"))
    refusing.cmd("Bobby", "(y/n)")
    [plain, refusing].each do |c|
      assert_empty c.gmcp
      refute_match(/Core\.Supports/, c.log)
    end
    text = ws # a WebSocket with no subprotocol
    text.expect("Account name:")
    assert_empty text.gmcp
    refute_match(/Core\.Supports/, text.log)
    stop_engine
    boot("protocols" => { "gmcp" => false })
    c = client
    c.expect("Account name:")
    refute sent?(c, WILL)
    c.send_raw([255, DO, GMCP].pack("C*")) # asked for all the same
    c.drain(0.4)
    assert_empty ads(c)
  end

  def test_reconnecting_and_tls
    boot
    a = enter(client(mudlet: true), "Alice", "Aria")
    assert_equal 1, ads(a).size
    a.close
    b = client(mudlet: true, tls: true)
    assert_equal AD, b.wait_for { b.gmcp.first }.first, "over TLS, on a new connection"
    b.send_gmcp("Char.Login.Credentials", { "character" => "Aria", "password" => "secret123" })
    assert_equal({ "success" => true }, b.gmcp_message("Char.Login.Result")[1])
    b.cmd("say back", "You say, 'back'")
    assert_equal 1, ads(b).size
  end

  def test_websocket_transports
    boot
    w = ws(protocols: ["gmcp.mudstandards.org"])
    w.expect("Account name:")
    list = w.gmcp_message(AD)[1]
    assert_equal [AD, "Char.Login.Default"], w.gmcp.map(&:first).first(2)
    assert_includes list, "Yami.Input 1", "the web client's input mask"
    assert_includes list, "Desert.Weather 2"
    op, first = w.frames.find { |o, p| o == 1 && p.b.start_with?(AD.b) }
    assert_equal 1, op, "a TEXT frame"
    assert_equal list, JSON.parse(first.dup.force_encoding("UTF-8").split(" ", 2)[1])
    w.send_gmcp("Core.Hello", { "client" => "Test", "version" => "1" })
    w.cmd("Webby", "(y/n)")
    assert_equal 1, ads(w).size

    t = ws(protocols: ["telnet.mudstandards.org"]) # Telnet inside binary frames
    t.expect("Account name:")
    raw = -> { t.frames.map { |_, p| p }.join.b }
    refute_includes raw.call, AD.b
    t.send_frame(2, [255, DO, GMCP].pack("C*"))
    20.times { raw.call.include?("Char.Login.Default".b) ? break : t.read_frame(0.2) }
    assert_equal 1, raw.call.scan(AD.b).size
    assert_operator raw.call.index(AD.b), :<, raw.call.index("Char.Login.Default".b)
  end
end
