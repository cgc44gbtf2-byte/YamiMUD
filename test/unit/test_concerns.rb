# frozen_string_literal: true

require_relative "../test_helper"

class TestConcernsUnit < Minitest::Test
  FakeEngine = Struct.new(:snapshot) do
    def metrics_snapshot = snapshot
  end

  # A response far larger than the socket buffer reaches a slow reader whole.
  def test_metrics_http_large_response_to_slow_reader
    big = "x" * 8_000_000
    engine = FakeEngine.new({ "counters" => {}, "gauges" => { "big" => big }, "latency_ms" => {}, "uptime_s" => 1 })
    # (1.0.30) time enough: a window this small takes some kernels 40 ms a
    # segment, 20 s in all; the server's own limit is 10
    http = YamiMUD::MetricsHTTP.new(host: "127.0.0.1", port: 0, engine: engine, write_deadline: 120)
    sock = TCPSocket.new("127.0.0.1", http.port)
    sock.setsockopt(Socket::SOL_SOCKET, Socket::SO_RCVBUF, 16_384) # small window
    sock.write("GET /metrics.json HTTP/1.1\r\nHost: x\r\n\r\n")
    stop = false
    poller = Thread.new do
      until stop
        IO.select(http.readers, http.writers, nil, 0.01)
        http.poll
      end
    end
    received = +""
    sleep 0.3 # reader is slow to start: the server's first write is partial
    assert_equal 1, http.writers.size, "response still being written"
    while (chunk = sock.read(65_536))
      received << chunk
    end
    stop = true
    poller.join
    head, body = received.split("\r\n\r\n", 2)
    assert_match(/200 OK/, head)
    assert_equal head[/Content-Length: (\d+)/, 1].to_i, body.bytesize
    assert_equal big, JSON.parse(body)["gauges"]["big"]
    assert_empty http.writers, "connection closed after the full response"
  ensure
    http&.close
  end

  # Held output stays uncompressed until release, so a notice can be placed
  # ahead of it even inside an MCCP stream, and the stream stays valid.
  def test_urgent_write_inside_mccp_stream
    a, b = UNIXSocket.pair
    conn = YamiMUD::Connection.new(a, id: 1, listener: "raw")
    conn.deferred_flush = true # as in the game loop
    conn.start_compression!
    conn.write("before\n")
    conn.flush
    conn.write("held result\n")
    conn.hold_output(1)
    conn.write("later\n")
    conn.flush
    assert conn.urgent_write("NOTICE\n")
    conn.release_barriers(1)
    conn.flush
    conn.stop_compression!
    sleep 0.05
    data = b.read_nonblock(100_000)
    text = Zlib::Inflate.new.inflate(data)
    assert_equal "before\r\nNOTICE\r\nheld result\r\nlater\r\n", text
  ensure
    a&.close
    b&.close
  end

  def test_output_marks_connection_touched_in_unit
    touched = []
    Thread.current[:yamimud_touched] = touched
    a, b = UNIXSocket.pair
    conn = YamiMUD::Connection.new(a, id: 7, listener: "raw")
    conn.write("x\n")
    assert_equal [conn], touched.uniq
  ensure
    Thread.current[:yamimud_touched] = nil
    a&.close
    b&.close
  end
end
