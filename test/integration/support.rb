# frozen_string_literal: true

require_relative "../test_helper"

# A scripted telnet client for integration tests.
#
# It parses Telnet properly (across chunk boundaries), strips ANSI escapes so
# assertions match plain text, and in `mudlet: true` mode answers option
# negotiation the way Mudlet does: TTYPE/MTTS cycling, NAWS, NEW-ENVIRON,
# CHARSET, GMCP (Core.Hello + Core.Supports.Set), MSDP, MSSP, EOR, MXP and
# MCCP2 (decompressing the stream). It can also connect over TLS.
class TestClient
  T = YamiMUD::Telnet
  attr_reader :sock
  attr_reader :log, :gmcp, :msdp, :mssp, :prompt_marks, :compressed_bytes, :options_seen

  def initialize(port, mudlet: false, tls: false, supports: ["Char 1", "Char.Login 1", "Room 1", "Comm.Channel 1"])
    tcp = TCPSocket.new("127.0.0.1", port)
    if tls
      ctx = OpenSSL::SSL::SSLContext.new
      ctx.verify_mode = OpenSSL::SSL::VERIFY_NONE
      @sock = OpenSSL::SSL::SSLSocket.new(tcp, ctx)
      @sock.sync_close = true
      @sock.connect
    else
      @sock = tcp
    end
    @tcp = tcp
    @mudlet = mudlet
    @supports = supports
    @buf = +""
    @log = +""
    @gmcp = []
    @msdp = []
    @mssp = {}
    @prompt_marks = 0
    @compressed_bytes = 0
    @options_seen = []
    @state = :data
    @sb = "".b
    @text = "".b
    @inflate = nil
    @ttype_round = 0
  end

  def send_line(text)
    @sock.write("#{text}\r\n")
    self
  end

  def send_raw(bytes)
    @sock.write(bytes.b)
    self
  end

  def send_gmcp(package, data = nil)
    payload = data.nil? ? package : "#{package} #{JSON.generate(data)}"
    send_raw([255, 250, 201].pack("C*") + payload.b + [255, 240].pack("C*"))
  end

  def send_msdp(pairs) = send_raw([255, 250, 69].pack("C*") + YamiMUD::Protocols::MSDP.encode(pairs) + [255, 240].pack("C*"))

  def expect(pattern, timeout: 5)
    pattern = Regexp.new(Regexp.escape(pattern)) if pattern.is_a?(String)
    wait_for(timeout, -> { "waiting for #{pattern.inspect}; buffer: #{@buf[-600..] || @buf}" }) do
      if (m = pattern.match(@buf))
        out = @buf[0...m.end(0)]
        @buf = @buf[m.end(0)..]
        out
      end
    end
  end

  # Waits until the block (run after each read) returns truthy.
  def wait_for(timeout = 5, message = -> { "condition" })
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      result = yield
      return result if result

      remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raise Minitest::Assertion, "timed out #{message.call}" if remaining <= 0

      read_some(remaining) or raise Minitest::Assertion, "connection closed #{message.call}"
    end
  end

  def cmd(text, pattern, **opts)
    send_line(text)
    expect(pattern, **opts)
  end

  def gmcp_message(package, timeout: 5)
    wait_for(timeout, -> { "for GMCP #{package}; got #{@gmcp.map(&:first)}" }) { @gmcp.reverse.find { |p, _| p == package } }
  end

  def drain(wait = 0.1)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + wait
    while (remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)).positive?
      break unless read_some(remaining)
    end
    out = @buf
    @buf = +""
    out
  end

  def closed_by_server?(timeout: 3)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      return true unless read_some(0.1)
    end
    false
  rescue Errno::ECONNRESET, IOError
    true
  end

  def close
    @sock.close unless @sock.closed?
  rescue IOError
    nil
  end

  def raw = @tcp

  private

  # Reads once; returns false on EOF.
  def read_some(timeout)
    if @sock.is_a?(OpenSSL::SSL::SSLSocket) && @sock.pending.positive?
      ready = true
    else
      ready = @tcp.wait_readable(timeout)
    end
    return true unless ready

    chunk = @sock.read_nonblock(65_536, exception: false)
    return false if chunk.nil?
    return true if chunk == :wait_readable || chunk == :wait_writable

    process(chunk.b)
    true
  rescue Errno::ECONNRESET, IOError, OpenSSL::SSL::SSLError
    false
  end

  def process(bytes)
    if @inflate
      @compressed_bytes += bytes.bytesize
      before = @inflate.total_in
      plain = @inflate.inflate(bytes)
      if @inflate.finished?
        used = @inflate.total_in - before
        @inflate.close
        @inflate = nil
        parse(plain)
        return process(bytes.byteslice(used..) || "".b)
      end
      return parse(plain)
    end
    parse(bytes)
  end

  def parse(bytes)
    i = 0
    while i < bytes.bytesize
      b = bytes.getbyte(i)
      i += 1
      case @state
      when :data
        b == 255 ? @state = :iac : @text << b
      when :iac
        @state = :data
        case b
        when 255 then @text << 255
        when 251, 252, 253, 254
          @verb = b
          @state = :opt
        when 250
          @sb = "".b
          @state = :sb
        when 249, 239 then @prompt_marks += 1
        end
      when :opt
        @state = :data
        negotiate(@verb, b)
      when :sb
        b == 255 ? @state = :sb_iac : @sb << b
      when :sb_iac
        if b == 240
          @state = :data
          if subneg(@sb)
            flush_text
            rest = bytes.byteslice(i..) || "".b
            @inflate = Zlib::Inflate.new
            return process(rest)
          end
        else
          @sb << 255 if b == 255
          @state = b == 255 ? :sb : :data
        end
      end
    end
    flush_text
  end

  def flush_text
    return if @text.empty?

    text = @text.dup.force_encoding(Encoding::UTF_8).scrub("?").gsub(/\e\[[0-9;]*[mz]/, "").delete("\r")
    @text = "".b
    @buf << text
    @log << text
  end

  def reply(*bytes) = @sock.write(bytes.pack("C*"))
  def subneg_out(opt, payload) = @sock.write([255, 250, opt].pack("C*") + payload.b + [255, 240].pack("C*"))

  def negotiate(verb, opt)
    @options_seen << [verb, opt]
    return unless @mudlet

    case verb
    when 251 # WILL
      if [T::GMCP, T::MSDP, T::MSSP, T::MCCP2, T::EOR, T::CHARSET, T::MXP].include?(opt)
        reply(255, 253, opt)
        if opt == T::GMCP
          send_gmcp("Core.Hello", { "client" => "Mudlet", "version" => "4.19.1" })
          send_gmcp("Core.Supports.Set", @supports)
        end
      elsif opt == T::ECHO
        reply(255, 253, opt)
      else
        reply(255, 254, opt)
      end
    when 252 # WONT: acknowledged, as RFC 854 asks of a real client
      reply(255, 254, opt)
    when 253 # DO
      if [T::TTYPE, T::NAWS, T::NEW_ENVIRON].include?(opt)
        reply(255, 251, opt)
        subneg_out(T::NAWS, [120, 40].pack("nn")) if opt == T::NAWS
      else
        reply(255, 252, opt)
      end
    end
  end

  # Returns true if MCCP2 compression starts after this subnegotiation.
  def subneg(data)
    opt = data.getbyte(0)
    body = data.byteslice(1..) || "".b
    case opt
    when T::MCCP2 then return @mudlet
    when T::TTYPE
      if body.getbyte(0) == 1
        @ttype_round += 1
        value = ["MUDLET", "ANSI-TRUECOLOR", "MTTS 2349"][[@ttype_round, 3].min - 1]
        subneg_out(T::TTYPE, "\x00#{value}")
      end
    when T::NEW_ENVIRON
      if body.getbyte(0) == 1
        subneg_out(T::NEW_ENVIRON, "\x00\x00CLIENT_NAME\x01MUDLET\x00CLIENT_VERSION\x014.19.1\x00MTTS\x012349")
      end
    when T::CHARSET
      subneg_out(T::CHARSET, "\x02UTF-8") if body.getbyte(0) == 1
    when T::GMCP
      pkg, json = body.force_encoding(Encoding::UTF_8).split(" ", 2)
      @gmcp << [pkg, json ? JSON.parse(json) : nil]
    when T::MSDP
      @msdp.concat(YamiMUD::Protocols::MSDP.decode(body))
    when T::MSSP
      key = nil
      body.split(/(?=[\x01\x02])/n).each do |part|
        if part.getbyte(0) == 1
          key = part.byteslice(1..).force_encoding("UTF-8")
          @mssp[key] = nil
        elsif part.getbyte(0) == 2 && key
          v = part.byteslice(1..).force_encoding("UTF-8")
          @mssp[key] = @mssp[key].nil? ? v : [*@mssp[key], v]
        end
      end
    end
    false
  end
end

module IntegrationHelpers
  include SwallowedErrors::Checks

  def start_engine(root = @root, overrides = {})
    @root = root
    cfg = build_config(root, overrides)
    engine = YamiMUD::Engine.new(cfg)
    engine.boot!
    yield engine if block_given?
    @thread = Thread.new { engine.run }
    @thread.report_on_exception = true
    @engine = engine
  end

  def stop_engine(engine = @engine)
    return unless engine && engine.state != :stopped

    engine.request_shutdown("test", delay: 0)
    @thread&.join(10)
  end

  def client(tls: false, **opts)
    c = TestClient.new(tls ? @engine.server.port("tls") : @engine.server.port("telnet"), tls: tls, **opts)
    (@clients ||= []) << c
    c
  end

  def teardown
    (@clients || []).each(&:close)
    stop_engine
    super
  end

  # Creates an account and a character; returns a client in the game.
  def new_player(account, char, password: "secret123")
    c = client
    c.expect("Account name:")
    c.cmd(account, "(y/n)")
    c.cmd("y", "Choose a password:")
    c.cmd(password, "Repeat the password:")
    c.cmd(password, "Choice:")
    c.cmd("new", "Character name:")
    c.cmd(char, "> ")
    c
  end

  def login(account, char, password: "secret123")
    c = client
    c.expect("Account name:")
    c.cmd(account, "Password:")
    c.cmd(password, "Choice:")
    c.cmd(char, "> ")
    c
  end

  def wait_until(timeout = 3)
    deadline = Time.now + timeout
    until yield
      raise Minitest::Assertion, "condition not met in #{timeout}s" if Time.now > deadline

      sleep 0.02
    end
  end
end

# Minimal RFC 6455 client for tests (masks every frame, as browsers must).
class WSClient
  attr_reader :status, :headers, :gmcp, :frames, :log

  def initialize(port, protocols: [], tls: false, origin: nil, path: "/", upgrade: true)
    @tcp = TCPSocket.new("127.0.0.1", port)
    if tls
      ctx = OpenSSL::SSL::SSLContext.new
      ctx.verify_mode = OpenSSL::SSL::VERIFY_NONE
      @sock = OpenSSL::SSL::SSLSocket.new(@tcp, ctx)
      @sock.sync_close = true
      @sock.connect
    else
      @sock = @tcp
    end
    @key = [SecureRandom.random_bytes(16)].pack("m0")
    req = +"GET #{path} HTTP/1.1\r\nHost: localhost\r\n"
    req << "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: #{@key}\r\nSec-WebSocket-Version: 13\r\n" if upgrade
    req << "Sec-WebSocket-Protocol: #{protocols.join(', ')}\r\n" unless protocols.empty?
    req << "Origin: #{origin}\r\n" if origin
    req << "\r\n"
    @sock.write(req)
    @raw = "".b
    @buf = +""
    @log = +""
    @gmcp = []
    @frames = []
    read_http_head
  end

  def body = @raw

  def accepted? = @status == 101

  def send_frame(opcode, payload, fin: true, mask: true, rsv: 0)
    payload = payload.b
    head = [(fin ? 0x80 : 0) | rsv | opcode].pack("C")
    len = payload.bytesize
    m = mask ? 0x80 : 0
    head << (len < 126 ? [m | len].pack("C") : len < 65_536 ? [m | 126, len].pack("Cn") : [m | 127, len].pack("CQ>"))
    if mask
      key = SecureRandom.random_bytes(4).bytes
      head << key.pack("C*")
      payload = payload.bytes.each_with_index.map { |b, i| b ^ key[i % 4] }.pack("C*")
    end
    @sock.write(head + payload)
    self
  end

  def send_line(text, opcode: 2) = send_frame(opcode, "#{text}\n")
  def send_gmcp(package, data = nil) = send_frame(1, data.nil? ? package : "#{package} #{JSON.generate(data)}")

  def cmd(text, pattern, opcode: 2, **opts)
    send_line(text, opcode: opcode)
    expect(pattern, **opts)
  end

  def expect(pattern, timeout: 5)
    pattern = Regexp.new(Regexp.escape(pattern)) if pattern.is_a?(String)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      if (m = pattern.match(@buf))
        out = @buf[0...m.end(0)]
        @buf = @buf[m.end(0)..]
        return out
      end
      remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raise Minitest::Assertion, "timed out waiting for #{pattern.inspect}; buffer: #{@buf[-500..] || @buf}" if remaining <= 0

      frame = read_frame(remaining) or raise Minitest::Assertion, "websocket closed waiting for #{pattern.inspect}: #{@buf}"
    end
  end

  def gmcp_message(package, timeout: 5)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      found = @gmcp.reverse.find { |p, _| p == package }
      return found if found
      raise Minitest::Assertion, "no GMCP #{package}; got #{@gmcp.map(&:first)}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      read_frame(0.2)
    end
  end

  # Returns [opcode, payload], nil on close/EOF, :timeout if nothing arrived.
  def read_frame(timeout = 2)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      if @raw.bytesize >= 2
        b0, b1 = @raw.unpack("CC")
        len = b1 & 0x7f
        off = 2
        if len == 126
          len = @raw.byteslice(2, 2)&.unpack1("n")
          off = 4
        elsif len == 127
          len = @raw.byteslice(2, 8)&.unpack1("Q>")
          off = 10
        end
        if len && @raw.bytesize >= off + len
          payload = @raw.byteslice(off, len)
          @raw = @raw.byteslice((off + len)..) || "".b
          opcode = b0 & 0x0f
          @frames << [opcode, payload]
          record(opcode, payload)
          return opcode == 8 ? nil : [opcode, payload]
        end
      end
      remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return :timeout if remaining <= 0
      return :timeout unless (@sock.is_a?(OpenSSL::SSL::SSLSocket) && @sock.pending.positive?) || @tcp.wait_readable(remaining)

      chunk = @sock.read_nonblock(65_536, exception: false)
      return nil if chunk.nil?

      @raw << chunk.b unless chunk == :wait_readable
    end
  rescue Errno::ECONNRESET, IOError, OpenSSL::SSL::SSLError
    nil
  end

  def close_code
    f = @frames.find { |o, _| o == 8 }
    f && f[1].unpack1("n")
  end

  def closed?(timeout: 3)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      r = read_frame(0.1)
      return true if r.nil?
    end
    false
  end

  def close
    @sock.close unless @sock.closed?
  rescue IOError
    nil
  end

  private

  def record(opcode, payload)
    case opcode
    when 1
      text = payload.force_encoding(Encoding::UTF_8)
      if @gmcp_mode
        pkg, json = text.split(" ", 2)
        @gmcp << [pkg, json ? JSON.parse(json) : nil]
      else
        append(text)
      end
    when 2 then append(payload.b.gsub(/\xFF[\xFB-\xFE]./n, "").gsub(/\xFF\xFA.*?\xFF\xF0/mn, "").gsub(/\xFF[\xEF\xF9]/n, "").force_encoding(Encoding::UTF_8).scrub("?"))
    end
  end

  def append(text)
    t = text.gsub(/\e\[[0-9;]*[mz]/, "").delete("\r")
    @buf << t
    @log << t
  end

  def read_http_head
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    until (i = @raw.index("\r\n\r\n"))
      raise "no HTTP response" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      @tcp.wait_readable(0.2) unless @sock.is_a?(OpenSSL::SSL::SSLSocket) && @sock.pending.positive?
      chunk = @sock.read_nonblock(65_536, exception: false)
      break if chunk.nil?

      @raw << chunk.b unless chunk == :wait_readable
    end
    i ||= @raw.bytesize
    head = @raw.byteslice(0, i).to_s
    @raw = @raw.byteslice((i + 4)..) || "".b
    line, *rest = head.split("\r\n")
    @status = line.to_s.split[1].to_i
    @headers = rest.to_h { |l| k, v = l.split(":", 2); [k.downcase, v.to_s.strip] }
    @gmcp_mode = @headers["sec-websocket-protocol"] == "gmcp.mudstandards.org"
    read_http_body
  end

  # (1.0.12) A page (not an upgrade) is read to its Content-Length: over
  # TLS a body larger than one record (16 KB, as the web client now is)
  # arrives in several reads.
  def read_http_body
    want = @headers["content-length"]&.to_i
    return unless want && @status != 101

    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    while @raw.bytesize < want && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      @tcp.wait_readable(0.2) unless @sock.is_a?(OpenSSL::SSL::SSLSocket) && @sock.pending.positive?
      chunk = @sock.read_nonblock(65_536, exception: false)
      break if chunk.nil?

      @raw << chunk.b unless chunk == :wait_readable
    end
  rescue OpenSSL::SSL::SSLError, EOFError, IOError, Errno::ECONNRESET
    nil # (the server closes after the page: what arrived is the body; the test checks it)
  end
end
