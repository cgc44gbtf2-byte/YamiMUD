# frozen_string_literal: true

require_relative "../triggers_support"
require "socket"

# sysdiag and netdiag (docs/DIAGNOSTICS.md): a real server with real sockets.
class TestDiagnostics < Minitest::Test
  include TriggersSupport

  IAC = "\xFF".b
  WILL = "\xFB".b
  WONT = "\xFC".b
  DO = "\xFD".b
  SB = "\xFA".b
  SE = "\xF0".b
  NAWS = "\x1F".b
  TTYPE = "\x18".b
  GMCP = "\xC9".b

  def setup
    super
    boot
    @d = @engine.diagnostics
    @loop = Thread.new { @engine.run }
    @loop.report_on_exception = false
    @sockets = []
  end

  def teardown
    @sockets.each { |s| s.close unless s.closed? }
    @engine.request_shutdown("test") if @loop&.alive? && @engine.respond_to?(:request_shutdown)
    @loop&.join(10) || @loop&.kill
    @loop = nil
    super
  end

  def dial
    s = TCPSocket.new("127.0.0.1", @engine.server.port)
    @sockets << s
    wait_until { @d.connections.size >= @sockets.count { |x| !x.closed? } }
    s
  end

  def wait_until(seconds = 8)
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    until (r = yield)
      raise "waited in vain" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > t

      sleep 0.02
    end
    r
  end

  def report = @d.connection_report(@d.connections.max_by(&:id))

  def admin = player("Ada", @a, role: "admin")

  def test_what_a_client_says_of_itself
    s = dial
    # byte by byte, as a bad line would bring it
    (IAC + WILL + NAWS + IAC + SB + NAWS + [120, 40].pack("nn") + IAC + SE + IAC + WILL + TTYPE + IAC + SB + TTYPE + "\x00MUDLET 4.17".b + IAC + SE +
     IAC + DO + GMCP + IAC + SB + GMCP + "Core.Supports.Set [\"Char 1\", \"Room 1\"]".b + IAC + SE).each_char { |c| s.write(c) && s.flush }
    r = wait_until { (x = report)["gmcp_packages"] == 2 && x }
    assert_equal "120x40", r["size"]
    assert_match(/Mudlet/i, r["client"])
    assert_includes r["options"]["local"], "GMCP"
    assert_includes r["options"]["remote"], "NAWS"
    assert_equal "open", r["state"]
    assert_operator r["traffic"]["received"], :>, 60
    text = type(admin, "netdiag #{r['id']}")
    ["120x40", "server: ", "GMCP (2 packages declared)", "bytes in"].each { |w| assert_includes text, w }
  end

  def test_what_goes_wrong_is_counted_and_harms_nobody
    s = dial
    bad = [IAC + SB + GMCP + "Core.Hello {broken".b + IAC + SE, IAC + SB + GMCP + "}}}}".b + IAC + SE, IAC + SB + GMCP + ("x".b * 40_000) + IAC + SE,
           IAC + WILL + "\x63".b, IAC + WILL + "\x63".b, IAC + DO + "\x64".b, IAC + SB + GMCP + "Char".b + IAC + WILL]
    s.write(IAC + DO + GMCP)
    bad.each { |b| s.write(b) }
    r = wait_until { (x = report)["trouble"].key?("message broken off") && x } # (the last of them)
    t = r["trouble"]
    assert_equal 1, t["GMCP message that is not valid JSON"]
    assert_operator t["GMCP message without a package name"], :>=, 1
    assert_equal 1, t["message too long, cut"]
    assert_equal 1, t["message broken off"]
    assert(t.any? { |k, n| k.include?("99 not accepted") && n == 2 }, t.inspect)
    assert(t.any? { |k, n| k.include?("100 not offered") && n == 1 }, t.inspect)
    assert_equal "open", r["state"], "the connection is still there"
    assert_includes type(admin, "netdiag trouble"), r["id"].to_s
    s.write("nobody\r\n")
    wait_until { @d.connections.any? }
  end

  def test_offers_repeated_without_end_are_answered_once_each_at_most
    s = dial
    sleep 0.1
    500.times { s.write(IAC + DO + GMCP) }
    500.times { s.write(IAC + WILL + NAWS) }
    wait_until { report["traffic"]["received"] >= 3000 }
    r = report
    assert_includes r["options"]["local"], "GMCP"
    assert_operator r["traffic"]["sent"], :<, 20_000, "no flood in answer"
  end

  def test_a_client_that_reads_nothing_is_called_slow
    s = dial
    s.setsockopt(Socket::SOL_SOCKET, Socket::SO_RCVBUF, 4096)
    sess = @d.connections.max_by(&:id)
    chunk = "word " * 2000
    # what the system's own buffers take, and then some, short of the limit
    flood = lambda do
      1000.times { break if sess.connection.traffic["waiting"] > 150_000 && sess.connection.write(chunk).nil?; sess.connection.write(chunk) if sess.connection.traffic["waiting"] < 200_000 }
      sess.connection.flush
      @engine.scheduler.after(0.05, &flood) if sess.connection.traffic["waiting"] < 100_000
    end
    @engine.scheduler.after(0, &flood)
    wait_until { @d.slow?(sess) && sess.connection.traffic["most_waiting"] >= 65_536 }
    refute sess.closed?
    assert_equal "slow", @d.connection_report(sess)["state"]
    assert_includes type(admin, "netdiag slow"), "slow"
    # others are served meanwhile
    assert dial.readpartial(50)
    # and it is heard again once it reads
    Thread.new { loop { s.readpartial(65_536) } rescue nil } # rubocop:disable Style/RescueModifier
    wait_until { !@d.slow?(sess) }
  end

  def test_nothing_anyone_typed_is_told
    s = dial
    s.write(IAC + DO + GMCP + "secretname\r\n".b)
    s.write(IAC + SB + GMCP + "Char.Login.Credentials {\"account\":\"ann\",\"password\":\"hunter2hunter2\"}".b + IAC + SE)
    s.write("hunter2hunter2")
    wait_until { report["traffic"]["received"] > 90 }
    all = [type(admin, "netdiag"), type(admin, "netdiag #{report['id']}"), type(admin, "sysdiag"), type(admin, "sysdiag network"), JSON.generate(report), JSON.generate(@d.overview)].join("\n")
    refute_includes all, "hunter2"
    refute_includes all, "secretname"
    refute_includes type(admin, "netdiag #{report['id']}"), "127.0.0.1"
  end

  def test_coming_and_going_leaves_nothing_behind
    a = admin
    type(a, "sysdiag snapshot before")
    25.times do
      s = TCPSocket.new("127.0.0.1", @engine.server.port)
      s.write("x\r\n")
      s.close
    end
    # (one more, and greeted: then all before it have been let in, too)
    last = TCPSocket.new("127.0.0.1", @engine.server.port)
    last.readpartial(20)
    last.close
    wait_until { @engine.sessions.values.none? { |x| x.connection.respond_to?(:traffic) } }
    rows = @d.compare("before")["rows"].to_h { |k, x, y, _| [k, [x, y]] }
    refute rows.key?("network.connections"), rows.inspect
    refute rows.key?("listeners.count"), rows.inspect
  end
end
