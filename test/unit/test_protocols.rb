# frozen_string_literal: true

require_relative "../test_helper"

class TestMSDPCodec < Minitest::Test
  M = YamiMUD::Protocols::MSDP

  def test_roundtrip_nested_values
    pairs = [["ROOM", { "NAME" => "Hall", "EXITS" => { "n" => "12" } }], ["LIST", %w[a b]], ["HP", "10"]]
    assert_equal pairs, M.decode(M.encode(pairs))
  end

  def test_repeated_vals_become_array_and_control_bytes_are_stripped
    data = "\x01REPORT\x02HEALTH\x02MANA".b
    assert_equal [["REPORT", %w[HEALTH MANA]]], M.decode(data)
    refute_includes M.encode([["X", "a\x01b\xFF"]]).bytes[3..], 1
  end

  def test_garbage_does_not_raise
    assert_kind_of Array, M.decode(("\x03\x05\x01\x02" * 50).b)
  end
end

class TestMSSP < Minitest::Test
  S = YamiMUD::Protocols::MSSP

  def test_telnet_payload_and_text
    vars = { "NAME" => "Yami", "PORT" => [23, 4000], "EMPTY" => [] }
    assert_equal "\x01NAME\x02Yami\x01PORT\x0223\x024000".b, S.telnet_payload(vars)
    assert_equal "\nMSSP-REPLY-START\nNAME\tYami\nPORT\t23\t4000\nMSSP-REPLY-END\n", S.text_reply(vars)
  end
end

class TestClientProtocols < Minitest::Test
  T = YamiMUD::Telnet

  class FakeProvider
    attr_reader :gmcp, :ready

    def initialize
      @gmcp = []
      @ready = []
    end

    def mssp_variables = { "NAME" => "Test", "PLAYERS" => 0 }
    def gmcp_received(_c, pkg, data) = @gmcp << [pkg, data]
    def msdp_variable_names = %w[HP]
    def msdp_value(_c, _n) = "5"
    def protocol_ready(_c, name) = @ready << name
  end

  def setup
    @a, @b = UNIXSocket.pair
    @conn = YamiMUD::Connection.new(@a, id: 1)
    @provider = FakeProvider.new
    @p = YamiMUD::Protocols::Client.new(@conn, @provider)
    @conn.protocols = @p
    @p.start!
    read
  end

  def teardown
    super
    [@a, @b].each { |s| s.close unless s.closed? }
  end

  def read = @b.read_nonblock(100_000, exception: false).then { |d| d == :wait_readable ? "".b : d.b }

  def feed(*bytes) = @conn.ingest(bytes.flatten.map { |x| x.is_a?(String) ? x.bytes : x }.flatten.pack("C*"))

  def sb(opt, payload) = [255, 250, opt, payload, 255, 240]

  def test_start_offers_everything
    a, b = UNIXSocket.pair
    conn = YamiMUD::Connection.new(a, id: 2)
    YamiMUD::Protocols::Client.new(conn, @provider).start!
    sent = b.read_nonblock(1000).bytes.each_slice(3).to_a
    [T::GMCP, T::MSDP, T::MSSP, T::MCCP2, T::EOR, T::CHARSET, T::MXP].each { |o| assert_includes sent, [255, 251, o] }
    [T::NAWS, T::TTYPE, T::NEW_ENVIRON].each { |o| assert_includes sent, [255, 253, o] }
  ensure
    a&.close
    b&.close
  end

  def test_mtts_cycle
    feed(255, 251, T::TTYPE)
    assert_includes read, [255, 250, T::TTYPE, 1, 255, 240].pack("C*")
    feed(sb(T::TTYPE, "\x00MUDLET"))
    feed(sb(T::TTYPE, "\x00ANSI-256COLOR"))
    feed(sb(T::TTYPE, "\x00MTTS 2349"))
    assert_equal "Mudlet", @p.client_name
    assert_equal 2349, @p.mtts
    assert @p.mtts?(:truecolor)
    assert @p.mtts?(:tls)
    refute @p.screen_reader?
    assert_equal :truecolor, @p.color_depth
  end

  def test_256_colour_from_terminal_type
    feed(255, 251, T::TTYPE)
    feed(sb(T::TTYPE, "\x00TINTIN++"))
    feed(sb(T::TTYPE, "\x00XTERM-256COLOR"))
    feed(sb(T::TTYPE, "\x00XTERM-256COLOR"))
    assert_equal :xterm256, @p.color_depth
  end

  def test_new_environ_mnes
    feed(255, 251, T::NEW_ENVIRON)
    feed(sb(T::NEW_ENVIRON, "\x00\x00CLIENT_NAME\x01MUDLET\x00CLIENT_VERSION\x014.19\x00MTTS\x01137\x03X\x02\x01Y\x01Z"))
    assert_equal "MUDLET", @p.client_name
    assert_equal "4.19", @p.client_version
    assert_equal 137, @p.mtts
    assert_equal "Z", @p.environ["X\x01Y"]
  end

  def test_charset_rejection_switches_to_ascii
    feed(255, 253, T::CHARSET)
    assert_includes read, "\x01;UTF-8".b
    feed(sb(T::CHARSET, "\x03"))
    refute @p.utf8?
    @conn.write("café ☃\n")
    assert_equal "caf? ?\r\n", read
  end

  def test_mccp2_compresses_and_ends_cleanly
    feed(255, 253, T::MCCP2)
    out = read
    assert out.start_with?([255, 250, T::MCCP2, 255, 240].pack("C*"))
    @conn.write("hello compressed world\n")
    inflate = Zlib::Inflate.new
    text = inflate.inflate(out.byteslice(5..) + read)
    assert_includes text, "hello compressed world"
    @conn.stop_compression!
    text << inflate.inflate(read)
    assert inflate.finished?
    @conn.write("plain again\n")
    assert_equal "plain again\r\n", read
  end

  def test_gmcp_core_handling
    feed(255, 253, T::GMCP)
    assert_equal [:gmcp], @provider.ready
    feed(sb(T::GMCP, 'Core.Hello {"client":"Mudlet","version":"4.19"}'))
    feed(sb(T::GMCP, 'Core.Supports.Set ["Char 1","Room 1"]'))
    feed(sb(T::GMCP, 'Core.Supports.Add ["Comm.Channel 1"]'))
    feed(sb(T::GMCP, "Core.Ping"))
    assert_equal({ "char" => 1, "room" => 1, "comm.channel" => 1 }, @p.gmcp_supports)
    assert_equal "Mudlet", @p.client_name
    assert_includes read, "Core.Ping".b
    assert_equal 4, @provider.gmcp.size
  end

  def test_gmcp_strict_supports
    p = YamiMUD::Protocols::Client.new(@conn, @provider, strict_supports: true)
    p.telnet_subneg(T::GMCP, 'Core.Supports.Set ["Char 1"]'.b)
    assert p.gmcp_supports?("Char.Vitals")
    assert p.gmcp_supports?("Client.GUI")
    assert p.gmcp_supports?("Char.Login.Result")
    refute p.gmcp_supports?("Room.Info")
  end

  def test_mssp_sent_when_crawler_accepts
    feed(255, 253, T::MSSP)
    assert_includes read, "\x01NAME\x02Test\x01PLAYERS\x020".b
  end

  def test_prompt_markers
    @p.prompt_end
    assert_equal [255, T::GA].pack("C*"), read
    feed(255, 253, T::EOR)
    @p.prompt_end
    assert_equal [255, T::EOR_CMD].pack("C*"), read
  end

  def test_state_roundtrip_for_copyover
    feed(255, 253, T::GMCP)
    feed(255, 253, T::MCCP2)
    feed(sb(T::GMCP, 'Core.Hello {"client":"Mudlet","version":"4.19"}'))
    state = JSON.parse(JSON.generate(@p.to_h))
    a, b = UNIXSocket.pair
    conn = YamiMUD::Connection.new(a, id: 9)
    restored = YamiMUD::Protocols::Client.new(conn, @provider)
    restored.restore(state)
    assert restored.gmcp?
    assert_equal "Mudlet", restored.client_name
    refute conn.compressing?
    assert_includes b.read_nonblock(100).bytes.each_slice(3).to_a, [255, 251, T::MCCP2], "MCCP re-offered"
  ensure
    a&.close
    b&.close
  end
end

class TestTLSContext < Minitest::Test
  def test_self_signed_generation_is_reused
    dir = tmpdir
    cert, key = YamiMUD::TLS.self_signed!(dir, hostname: "mud.example")
    mtime = File.mtime(cert)
    # reused for the same names ((1.0.25) other names make a new one: below)
    assert_equal [cert, key], YamiMUD::TLS.self_signed!(dir, hostname: "mud.example")
    assert_equal mtime, File.mtime(cert)
    assert_equal 0o600, File.stat(key).mode & 0o777
    ctx = YamiMUD::TLS.context(cert_file: cert, key_file: key)
    assert ctx.frozen?
    assert_raises(YamiMUD::ConfigError) { YamiMUD::TLS.context(cert_file: "/nope", key_file: key) }
  end

  # (1.0.25) an IP address is recorded as one, so clients connecting by
  # address can match it; several names may be given; a certificate made
  # for other names is made again, one for the same names kept
  def test_self_signed_names_ip_addresses_as_addresses
    dir = tmpdir
    cert, = YamiMUD::TLS.self_signed!(dir, hostname: "203.0.113.25")
    x = OpenSSL::X509::Certificate.new(File.read(cert))
    assert_equal ["IP:203.0.113.25"], YamiMUD::TLS.names_in(cert)
    assert_equal "/CN=203.0.113.25", x.subject.to_s
    assert OpenSSL::SSL.verify_certificate_identity(x, "203.0.113.25")
    refute OpenSSL::SSL.verify_certificate_identity(x, "203.0.113.26")

    YamiMUD::TLS.self_signed!(dir, hostname: "mud.example, 2001:db8::1")
    x = OpenSSL::X509::Certificate.new(File.read(cert))
    assert OpenSSL::SSL.verify_certificate_identity(x, "mud.example")
    assert OpenSSL::SSL.verify_certificate_identity(x, "2001:db8::1")
    refute OpenSSL::SSL.verify_certificate_identity(x, "203.0.113.25"), "the old name is gone"
    pem = File.read(cert)
    YamiMUD::TLS.self_signed!(dir, hostname: "2001:DB8:0::1 mud.example")
    assert_equal pem, File.read(cert), "the same names however written: kept"

    # one made before 1.0.25 for an address (as a DNS name) is replaced
    old = YamiMUD::TLS.names_in(cert)
    refute_includes old, "DNS:203.0.113.25"
    key = OpenSSL::PKey::RSA.new(2048)
    c = OpenSSL::X509::Certificate.new
    c.version = 2
    c.serial = 1
    c.subject = c.issuer = OpenSSL::X509::Name.parse("/CN=203.0.113.25")
    c.public_key = key.public_key
    c.not_before = Time.now - 60
    c.not_after = Time.now + 3600
    ef = OpenSSL::X509::ExtensionFactory.new(c, c)
    c.add_extension(ef.create_extension("subjectAltName", "DNS:203.0.113.25"))
    c.sign(key, OpenSSL::Digest.new("SHA256"))
    File.write(cert, c.to_pem)
    YamiMUD::TLS.self_signed!(dir, hostname: "203.0.113.25")
    assert_equal ["IP:203.0.113.25"], YamiMUD::TLS.names_in(cert)
    assert_equal 0o600, File.stat(File.join(dir, "self_signed.key")).mode & 0o777
    # unreadable: made again
    File.write(cert, "not a certificate")
    YamiMUD::TLS.self_signed!(dir, hostname: "localhost")
    assert_equal ["DNS:localhost"], YamiMUD::TLS.names_in(cert)
  end
end
