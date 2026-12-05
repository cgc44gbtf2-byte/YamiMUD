# frozen_string_literal: true

require_relative "../test_helper"

class TestWebSocketCodec < Minitest::Test
  WS = YamiMUD::WebSocket

  def options(**over)
    WS::Options.new(path: "/", allowed_origins: [], max_frame: 1024, max_message: 4096,
                    client_html: "<html>hi</html>", trusted_proxies: [], **over)
  end

  def request(protocols: nil, origin: nil, version: "13", key: "dGhlIHNhbXBsZSBub25jZQ==", path: "/")
    r = +"GET #{path} HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: keep-alive, Upgrade\r\n"
    r << "Sec-WebSocket-Key: #{key}\r\nSec-WebSocket-Version: #{version}\r\n"
    r << "Sec-WebSocket-Protocol: #{protocols}\r\n" if protocols
    r << "Origin: #{origin}\r\n" if origin
    "#{r}\r\n"
  end

  def masked(opcode, payload, fin: true, rsv: 0)
    key = [1, 2, 3, 4]
    p = payload.b.bytes.each_with_index.map { |b, i| b ^ key[i % 4] }.pack("C*")
    len = payload.bytesize
    head = [(fin ? 0x80 : 0) | rsv | opcode].pack("C")
    head << (len < 126 ? [0x80 | len].pack("C") : [0x80 | 126, len].pack("Cn"))
    head + key.pack("C*") + p
  end

  def open_codec(**kw)
    c = WS::Codec.new(options)
    events = c.feed(request(**kw))
    [c, events]
  end

  def test_rfc_accept_key
    assert_equal "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", WS.accept_key("dGhlIHNhbXBsZSBub25jZQ==")
  end

  def test_handshake_and_subprotocol_preference
    c, events = open_codec(protocols: "terminal.mudstandards.org, telnet.mudstandards.org")
    response = events.assoc(:write)[1]
    assert_includes response, "101 Switching Protocols"
    assert_includes response, "Sec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
    assert_includes response, "Sec-WebSocket-Protocol: telnet.mudstandards.org"
    assert_equal :telnet, c.mode
    assert events.assoc(:open)
    assert_equal :plain, open_codec.first.mode
  end

  def test_unsupported_subprotocol_and_bad_requests_rejected
    [{ protocols: "chat.example" }, { version: "8" }, { key: "short" }, { path: "/other" }].each do |kw|
      c, events = open_codec(**kw)
      refute c.open?, kw.inspect
      assert events.assoc(:close)
      assert_match(/\AHTTP\/1.1 4\d\d/, events.assoc(:write)[1])
    end
  end

  def test_origin_allowlist
    c = WS::Codec.new(options(allowed_origins: ["https://play.example"]))
    assert_includes c.feed(request(origin: "https://evil.example")).assoc(:write)[1], "403"
    c = WS::Codec.new(options(allowed_origins: ["https://play.example"]))
    c.feed(request(origin: "https://play.example"))
    assert c.open?
  end

  def test_plain_get_serves_client_and_oversized_header_rejected
    c = WS::Codec.new(options)
    events = c.feed("GET / HTTP/1.1\r\nHost: x\r\n\r\n")
    assert_includes events.assoc(:write)[1], "<html>hi</html>"
    assert_includes events.assoc(:write)[1], "Content-Security-Policy"
    c = WS::Codec.new(options)
    assert_includes c.feed("GET / HTTP/1.1\r\n#{'X: y' * 3000}").assoc(:write)[1], "431"
  end

  def test_messages_ping_and_close
    c, = open_codec
    events = c.feed(masked(2, "look\n") + masked(9, "hb") + masked(1, "héllo"))
    assert_equal [:message, 2, "look\n".b], events[0]
    assert_equal WS.frame(10, "hb"), events[1][1]
    assert_equal "héllo", events[2][2].force_encoding("UTF-8")
    events = c.feed(masked(8, [1000].pack("n")))
    assert_equal WS.close_frame(1000), events.assoc(:write)[1]
    assert events.assoc(:close)
  end

  def test_fragmentation
    c, = open_codec
    assert_empty c.feed(masked(1, "hel", fin: false))
    assert_empty c.feed(masked(9, "", fin: true)).select { |e| e[0] == :message }
    events = c.feed(masked(0, "lo", fin: true))
    assert_equal [:message, 1, "hello".b], events.last
  end

  def test_protocol_violations_close_with_codes
    {
      [2, "x", { rsv: 0x40 }] => 1002,
      [3, "x", {}] => 1002,
      [9, "x", { fin: false }] => 1002,
      [0, "x", {}] => 1002,
      [2, "x" * 2000, {}] => 1009
    }.each do |(op, payload, kw), code|
      c, = open_codec
      events = c.feed(masked(op, payload, **kw))
      assert_equal code, events.assoc(:write)[1].byteslice(2, 2).unpack1("n"), [op, kw].inspect
    end
    c, = open_codec
    unmasked = [0x82, 1].pack("CC") + "x"
    assert_equal 1002, c.feed(unmasked).assoc(:write)[1].byteslice(2, 2).unpack1("n")
    c, = open_codec
    assert_equal 1007, c.feed(masked(1, "\xFF\xFE".b)).assoc(:write)[1].byteslice(2, 2).unpack1("n")
  end

  def test_message_size_limit_across_fragments
    c, = open_codec
    events = c.feed(masked(2, "x" * 1000, fin: false))
    5.times { events.concat(c.feed(masked(0, "x" * 1000, fin: false))) }
    assert(events.any? { |e| e[0] == :write && e[1].byteslice(2, 2).unpack1("n") == 1009 })
  end

  def test_server_frames_lengths
    assert_equal [0x81, 3], WS.frame(1, "abc").bytes.first(2)
    assert_equal [0x82, 126, 1, 0], WS.frame(2, "x" * 256).bytes.first(4)
    assert_equal 127, WS.frame(2, "x" * 70_000).bytes[1]
  end
end
