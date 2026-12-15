# frozen_string_literal: true

require_relative "../test_helper"

class TestTelnet < Minitest::Test
  T = YamiMUD::Telnet

  def setup
    @sent = []
    @t = T.new { |b| @sent << b.bytes }
  end

  def test_plain_data_passes_through_and_iac_iac_unescapes
    assert_equal "hi\xFFx".b, @t.feed("hi\xFF\xFFx".b)
  end

  def test_refuses_unknown_options
    assert_equal "", @t.feed([T::IAC, T::WILL, 99, T::IAC, T::DO, 98].pack("C*"))
    assert_equal [[255, T::DONT, 99], [255, T::WONT, 98]], @sent
  end

  def test_accepts_naws_and_dispatches_subnegotiation
    seen = []
    delegate = Object.new
    delegate.define_singleton_method(:telnet_option) { |side, opt, on| seen << [:opt, side, opt, on] }
    delegate.define_singleton_method(:telnet_subneg) { |opt, data| seen << [:sb, opt, data.bytes] }
    @t.delegate = delegate
    data = [T::IAC, T::WILL, T::NAWS, T::IAC, T::SB, T::NAWS, 0, 120, 0, 40, T::IAC, T::SE].pack("C*") + "ok"
    assert_equal "ok", @t.feed(data)
    assert_equal [[255, T::DO, T::NAWS]], @sent
    assert_equal [[:opt, :remote, T::NAWS, true], [:sb, T::NAWS, [0, 120, 0, 40]]], seen
  end

  def test_offer_waits_for_acknowledgement
    @t.offer(T::GMCP)
    refute @t.local_enabled?(T::GMCP)
    @t.feed([T::IAC, T::DO, T::GMCP].pack("C*"))
    assert @t.local_enabled?(T::GMCP)
    @t.offer(T::GMCP)
    assert_equal [[255, T::WILL, T::GMCP]], @sent
  end

  def test_subnegotiation_escaping
    @t.send_subneg(T::GMCP, "a\xFFb".b)
    assert_equal [255, 250, 201, 97, 255, 255, 98, 255, 240], @sent.last
  end

  def test_echo_negotiation_does_not_loop
    @t.echo_off!
    @t.feed([T::IAC, T::DO, T::ECHO].pack("C*"))
    @t.feed([T::IAC, T::DO, T::ECHO].pack("C*"))
    assert_equal [[255, T::WILL, T::ECHO]], @sent
    assert @t.local_enabled?(T::ECHO)
    @t.echo_on!
    assert_equal [255, T::WONT, T::ECHO], @sent.last
  end

  # (1.0.0) A retried password: echo is handed back (WONT) and taken again
  # (WILL) before the client has answered the WONT. The second offer must not
  # be lost, or the retry is echoed in plain sight.
  def test_echo_taken_again_before_the_client_answers_is_not_lost
    @t.echo_off!
    @t.feed([T::IAC, T::DO, T::ECHO].pack("C*"))
    @t.echo_on!   # (wrong password: echo back on...)
    @t.echo_off!  # (...and off again for the next attempt, at once)
    assert_equal [[255, T::WILL, T::ECHO], [255, T::WONT, T::ECHO]], @sent, "nothing more until the client answers"
    @t.feed([T::IAC, T::DONT, T::ECHO].pack("C*"))
    assert_equal [255, T::WILL, T::ECHO], @sent.last, "then echo is taken again"
    @t.feed([T::IAC, T::DO, T::ECHO].pack("C*"))
    assert @t.local_enabled?(T::ECHO)
    assert_equal 3, @sent.size, "and the negotiation settles"
  end

  def test_echo_handed_back_twice_before_the_client_answers_stays_handed_back
    @t.echo_off!
    @t.feed([T::IAC, T::DO, T::ECHO].pack("C*"))
    @t.echo_on!
    @t.echo_off!
    @t.echo_on!   # (a queued offer withdrawn again: none is sent)
    @t.feed([T::IAC, T::DONT, T::ECHO].pack("C*"))
    assert_equal [[255, T::WILL, T::ECHO], [255, T::WONT, T::ECHO]], @sent
    refute @t.local_enabled?(T::ECHO)
  end

  def test_unsolicited_do_echo_is_refused
    @t.feed([T::IAC, T::DO, T::ECHO].pack("C*"))
    assert_equal [[255, T::WONT, T::ECHO]], @sent
  end

  def test_split_sequences_across_feeds
    assert_equal "a", @t.feed("a\xFF".b)
    assert_equal "b", @t.feed("\xFB\x63b".b)
    assert_equal [[255, T::DONT, 0x63]], @sent
  end

  def test_oversized_subnegotiation_is_bounded
    got = nil
    d = Object.new
    d.define_singleton_method(:telnet_option) { |*| nil }
    d.define_singleton_method(:telnet_subneg) { |_o, data| got = data }
    @t.delegate = d
    @t.feed(([T::IAC, T::SB, T::GMCP] + [65] * 50_000 + [T::IAC, T::SE]).pack("C*"))
    assert_operator got.bytesize, :<=, T::MAX_SUBNEG
  end
end

class TestConnection < Minitest::Test
  def setup
    @a, @b = UNIXSocket.pair
    @conn = YamiMUD::Connection.new(@a, id: 1, max_line: 16, max_output: 64, max_queue: 3)
  end

  def teardown
    super
    [@a, @b].each { |s| s.close unless s.closed? }
  end

  def read_lines
    @b.write_nonblock("") # no-op
    @conn.read_available
    out = []
    while (l = @conn.next_line)
      out << l
    end
    out
  end

  def test_line_assembly_variants
    @conn = YamiMUD::Connection.new(@a, id: 1, max_line: 16, max_output: 64, max_queue: 10)
    @b.write("one\r\ntwo\nthree\r\0four\rfi\bve\n")
    assert_equal %w[one two three four fve], read_lines
  end

  def test_partial_lines_wait_for_newline
    @b.write("hel")
    assert_empty read_lines
    @b.write("lo\n")
    assert_equal ["hello"], read_lines
  end

  def test_overlong_line_truncated
    @b.write("#{'x' * 40}\n")
    assert_equal ["x" * 16], read_lines
  end

  def test_flood_drops_excess_lines
    @b.write("a\nb\nc\nd\ne\n")
    assert_equal %w[a b c], read_lines
    assert_equal 2, @conn.dropped_lines
  end

  def test_output_converts_newlines_and_escapes_iac
    @conn.write("x\ny\xFF".b.force_encoding("UTF-8").scrub("?") + "ÿ")
    data = @b.read_nonblock(100)
    assert_includes data, "x\r\ny"
  end

  def test_output_overflow_disconnects
    @conn.write("z" * 100)
    assert @conn.closed?
    assert_equal "output buffer overflow", @conn.close_reason
  end

  def test_remote_close_detected
    @b.close
    @conn.read_available
    assert @conn.closed?
  end
end

class TestServer < Minitest::Test
  def test_accepts_multiple_clients_and_isolates_failures
    connected = []
    disconnected = []
    server = YamiMUD::Server.new(
      host: "127.0.0.1", port: 0, max_per_host: 3,
      on_connect: lambda { |c|
        connected << c
        raise "boom" if connected.size == 2
        c.write("welcome #{c.id}\n")
      },
      on_disconnect: ->(c) { disconnected << c.id }
    ).start
    clients = Array.new(4) { TCPSocket.new("127.0.0.1", server.port) }
    10.times { server.poll(0.02) }
    assert_equal 3, connected.size, "fourth client exceeds per-host limit"
    assert_includes disconnected, 2, "the failing on_connect only closes its own connection"
    assert_includes clients[0].read_nonblock(100), "welcome 1"
    assert_includes clients[3].read_nonblock(200), "Too many connections"

    clients[0].close
    10.times { server.poll(0.02) }
    assert_includes disconnected, 1
    assert_equal [3], server.connections.values.map(&:id)
  ensure
    clients&.each { |c| c.close unless c.closed? }
    server&.stop
  end
end
