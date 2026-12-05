# frozen_string_literal: true

require_relative "support"

# Client protocol behaviour as seen by Mudlet-style clients, plain telnet
# clients, MUD crawlers (MudVault & co.) and TLS clients.
class TestProtocols < Minitest::Test
  include IntegrationHelpers

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    FileUtils.mkdir_p(File.join(@root, "content", "proto"))
    File.write(File.join(@root, "content", "proto", "pack.rb"), <<~RUBY)
      msdp_variable "GREETING" do |session| "hello #{'#'}{session.character&.name}" end
      command "vitals" do |ctx|
        ctx.api.gmcp(ctx.actor, "Char.Vitals", { "hp" => 10, "maxhp" => 12 })
        ctx.reply("sent")
      end
    RUBY
    start_engine(@root, "game" => { "content_packs" => %w[example proto], "start_room" => "sanctum:hall",
                                    "strict_content" => true },
                        "tls" => { "enabled" => true, "port" => 0 },
                        "mssp" => { "GENRE" => "Fantasy", "STATUS" => "Alpha", "WEBSITE" => "https://example.org" },
                        "mudlet" => { "gui_url" => "https://example.org/ui.mpackage", "discord_invite" => "https://discord.gg/x" })
  end

  def mudlet_login(account, char, tls: false)
    c = client(mudlet: true, tls: tls)
    c.expect("Account name:")
    c.cmd(account, "(y/n)")
    c.cmd("y", "Choose a password:")
    c.cmd("secret123", "Repeat the password:")
    c.cmd("secret123", "Choice:")
    c.cmd("new", "Character name:")
    c.cmd(char, "> ")
    c
  end

  def test_mudlet_negotiation_and_capabilities
    c = mudlet_login("Alice", "Aria")
    info = c.cmd("client", /  server .*\n.*\n/)
    assert_match(/client\s+mudlet 4\.19\.1/i, info)
    assert_match(/color\s+truecolor/, info)
    assert_match(/mtts\s+2349/, info)
    assert_match(/size\s+120x40/, info)
    assert_match(/charset\s+UTF-8/, info)
    %w[gmcp msdp mccp mxp eor].each { |p| assert_match(/#{p}\s+true/, info) }
    assert_operator c.compressed_bytes, :>, 0, "MCCP2 stream active"
    assert_operator c.prompt_marks, :>, 0, "prompts terminated with EOR"
    assert_includes c.log, '<send href="east" hint="east">east</send>', "MXP clickable exits"
  end

  def test_gmcp_messages
    c = mudlet_login("Alice", "Aria")
    assert_equal({ "type" => ["password-credentials"] }, c.gmcp_message("Char.Login.Default")[1])
    room = c.gmcp_message("Room.Info")[1]
    assert_equal "sanctum:hall", room["id"]
    assert_equal "Hall of Arrival", room["name"]
    assert_equal "The Quiet Sanctum", room["area"]
    assert_kind_of Integer, room["num"]
    assert_equal %w[e n], room["exits"].keys.sort
    assert_equal({ "name" => "Aria", "fullname" => "Aria" }, c.gmcp_message("Char.Name")[1])
    assert(c.gmcp_message("Comm.Channel.List")[1].any? { |ch| ch["name"] == "chat" })
    assert_equal "https://example.org/ui.mpackage", c.gmcp_message("Client.GUI")[1]["url"]
    assert_equal "https://discord.gg/x", c.gmcp_message("External.Discord.Info")[1]["inviteurl"]

    c.cmd("e", "Walled Garden")
    assert_equal "Walled Garden", c.gmcp_message("Room.Info")[1]["name"]
    c.cmd("say hi", "You say")
    assert_equal({ "channel" => "say", "talker" => "Aria", "text" => "You say, 'hi'" }, c.gmcp_message("Comm.Channel.Text")[1])
    c.send_gmcp("Core.Ping")
    c.gmcp_message("Core.Ping")
    c.cmd("vitals", "sent")
    assert_equal({ "hp" => 10, "maxhp" => 12 }, c.gmcp_message("Char.Vitals")[1])
  end

  def test_gmcp_events_reach_content_and_bad_payloads_are_harmless
    received = []
    @engine.events.subscribe(:gmcp, owner: :test) { |e| received << [e[:package], e[:data]] }
    c = mudlet_login("Alice", "Aria")
    c.send_gmcp("Char.Skills.Get", { "group" => "x" })
    c.send_raw([255, 250, 201].pack("C*") + "Bad.Json {not json".b + [255, 240].pack("C*"))
    c.send_raw([255, 250, 201].pack("C*") + "\xFF\xFF\x00!!".b + [255, 240].pack("C*"))
    c.send_raw([255, 250, 69].pack("C*") + ("\x01\x02\x03\x05" * 1000).b + [255, 240].pack("C*"))
    c.cmd("say still fine", "You say")
    assert_includes received, ["Char.Skills.Get", { "group" => "x" }]
    assert_includes received, ["Bad.Json", "{not json"]
  end

  def test_gmcp_login_with_stored_credentials
    first = mudlet_login("Alice", "Aria")
    first.cmd("quit", "Goodbye")
    c = client(mudlet: true)
    c.gmcp_message("Char.Login.Default")
    c.send_gmcp("Char.Login.Credentials", { "character" => "Aria", "password" => "secret123" })
    assert_equal({ "success" => true }, c.gmcp_message("Char.Login.Result")[1])
    c.expect("Hall of Arrival")
    c.cmd("say auto", "You say, 'auto'")

    bad = client(mudlet: true)
    bad.gmcp_message("Char.Login.Default")
    bad.send_gmcp("Char.Login.Credentials", { "account" => "Alice", "password" => "nope" })
    assert_equal false, bad.gmcp_message("Char.Login.Result")[1]["success"]
  end

  def test_msdp_report_send_and_list
    c = mudlet_login("Alice", "Aria")
    c.send_msdp([["LIST", "COMMANDS"]])
    c.wait_for { c.msdp.assoc("COMMANDS") }
    assert_includes c.msdp.assoc("COMMANDS")[1], "REPORT"
    c.send_msdp([["REPORT", %w[ROOM_NAME GREETING]]])
    c.wait_for { c.msdp.assoc("GREETING") }
    assert_equal "hello Aria", c.msdp.assoc("GREETING")[1]
    assert_equal "Hall of Arrival", c.msdp.assoc("ROOM_NAME")[1]
    c.cmd("east", "Walled Garden")
    c.wait_for { c.msdp.select { |k, _| k == "ROOM_NAME" }.last[1] == "Walled Garden" }
    c.send_msdp([["SEND", "ROOM"]])
    c.wait_for { c.msdp.assoc("ROOM") }
    assert_equal "sanctum:garden", c.msdp.assoc("ROOM")[1]["ID"]
  end

  def test_mssp_for_crawlers_telnet_and_plain_text
    mudlet_login("Alice", "Aria")
    crawler = client(mudlet: true)
    crawler.wait_for { crawler.mssp["NAME"] }
    m = crawler.mssp
    assert_equal "YamiMUD", m["NAME"]
    assert_equal "1", m["PLAYERS"]
    assert_equal @engine.boot_time.to_i.to_s, m["UPTIME"]
    assert_equal @engine.server.port("tls").to_s, m["TLS"]
    assert_equal m["TLS"], m["SSL"]
    assert_equal @engine.server.port("telnet").to_s, m["PORT"]
    assert_equal "Fantasy", m["GENRE"]
    assert_equal "https://example.org", m["WEBSITE"]
    assert_equal "1", m["GMCP"]
    assert_match(/YamiMUD/, m["CODEBASE"])

    plain = client
    plain.expect("Account name:")
    reply = plain.cmd("MSSP-REQUEST", "MSSP-REPLY-END")
    assert_includes reply, "MSSP-REPLY-START"
    assert_includes reply, "NAME\tYamiMUD"
    assert_includes reply, "PLAYERS\t1"
  end

  def test_plain_telnet_client_gets_no_protocol_noise
    c = client
    c.expect("Account name:")
    c.cmd("Bobby", "(y/n)")
    c.cmd("y", "Choose")
    c.cmd("secret123", "Repeat")
    c.cmd("secret123", "Choice:")
    c.cmd("new", "Character name:")
    c.cmd("Brom", "> ")
    out = c.cmd("look", "> ")
    assert_includes out, "Exits: [north] east"
    refute_includes c.log, "<send"
    assert_empty c.gmcp
    assert_equal 0, c.compressed_bytes
    assert_operator c.prompt_marks, :>, 0, "IAC GA after prompts"
    assert_match(/color\s+ansi/, c.cmd("client", /  server .*\n.*\n/))
  end

  def test_tls_connection
    c = mudlet_login("Alice", "Aria", tls: true)
    assert_match(/tls\s+true/, c.cmd("client", /tls.*\n/))
    plain = new_player("Bobby", "Brom")
    plain.cmd("say over plain", "You say")
    c.expect("Brom says, 'over plain'")
    c.cmd("say over tls", "You say")
    plain.expect("Aria says, 'over tls'")
  end

  def test_tls_garbage_handshake_is_isolated
    bad = TCPSocket.new("127.0.0.1", @engine.server.port("tls"))
    bad.write("this is not TLS\r\n" * 10)
    a = new_player("Alice", "Aria")
    a.cmd("say fine", "You say")
    bad.close
  end

  def test_color_modes
    c = mudlet_login("Alice", "Aria")
    c.cmd("color 16", "using ansi")
    c.cmd("color 256", "using xterm256")
    c.cmd("color auto", "using truecolor")
    c.cmd("color off", "Colour disabled.")
  end
end
