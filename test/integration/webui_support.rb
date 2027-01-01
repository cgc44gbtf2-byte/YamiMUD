# frozen_string_literal: true

require "timeout"
require_relative "support"

# A WebSocket client that speaks as the web client does (GMCP subprotocol:
# text frames are structured messages, binary frames are the game's text),
# keeping everything in the order it came.
class WebTestClient
  SUPPORTS = ["Char 1", "Char.Login 1", "Room 1", "Comm 1", "Party 1", "Companion 1", "Achievements 1", "Notes 1", "Yami 1", "Yami.UI 1"].freeze
  attr_reader :events, :text

  # hello: false speaks GMCP without ever asking for the web client's messages
  def initialize(port, hello: {}, supports: SUPPORTS, path: "/")
    # (a server that has just answered on its first port may open this one a
    # moment later, on a busy machine)
    till = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
    begin
      @sock = TCPSocket.new("127.0.0.1", port)
    rescue Errno::ECONNREFUSED
      raise if Process.clock_gettime(Process::CLOCK_MONOTONIC) > till

      sleep 0.1
      retry
    end
    @sock.write("GET #{path} HTTP/1.1\r\nHost: localhost:#{port}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n" \
                "Sec-WebSocket-Key: #{['0123456789abcdef'].pack('m0')}\r\nSec-WebSocket-Protocol: gmcp.mudstandards.org\r\n\r\n")
    @buf = "".b
    @events = []
    @text = +""
    @open = false
    wait("the handshake") { @open }
    gmcp("Core.Hello", { "client" => "Test Web", "version" => "1" })
    gmcp("Core.Supports.Set", supports)
    gmcp("Yami.UI.Hello", { "v" => 1 }.merge(hello)) if hello
  end

  def gmcp(name, data = nil) = frame(1, data.nil? ? name : "#{name} #{JSON.generate(data)}")
  def line(text) = frame(2, "#{text}\n")

  def frame(op, payload)
    p = payload.b
    head = [0x80 | op].pack("C")
    head << (p.bytesize < 126 ? [0x80 | p.bytesize].pack("C") : [0x80 | 126, p.bytesize].pack("Cn"))
    @sock.write("#{head}\x01\x02\x03\x04".b + p.bytes.each_with_index.map { |b, i| b ^ ((i % 4) + 1) }.pack("C*"))
  end

  # Everything of one package, and the last of it.
  def all(name) = @events.filter_map { |k, n, d| d if k == :gmcp && n == name }
  def last(name) = all(name).last

  # Waits for a message (a new one, unless `since` says from where).
  def message(name, since: 0, timeout: 5, &test)
    wait(name, timeout) { @events.drop(since).find { |k, n, d| k == :gmcp && n == name && (test.nil? || test.call(d)) }&.last }
  end

  # Sends a line and waits for text; the text since then.
  def cmd(text, expect, timeout: 5)
    from = @text.length
    line(text)
    wait("#{expect.inspect} after #{text.inspect}: #{@text[from..][-300..]}", timeout) { @text[from..].match?(expect.is_a?(String) ? Regexp.new(Regexp.escape(expect)) : expect) }
    @text[from..]
  end

  def mark = @events.size

  # [tag, text] for each line of text, as it was announced.
  def tagged(since = 0)
    out = []
    tag = nil
    @events.drop(since).each do |k, a, b|
      if k == :gmcp then tag = b if a == "Yami.UI.Line"
      else
        out << [tag, a]
        tag = nil
      end
    end
    out
  end

  def create(account, char, password: "secret123")
    [[account, "(y/n)"], ["y", "Choose a password"], [password, "Repeat"], [password, "Choice"], ["new", "Character name"], [char, "Exits"]].each { |t, e| cmd(t, e) }
    message("Yami.UI.Room")
    self
  end

  def wait(what, timeout = 5)
    limit = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    loop do
      r = yield and return r
      left = limit - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raise Minitest::Assertion, "timed out waiting for #{what}" if left <= 0
      raise Minitest::Assertion, "closed while waiting for #{what}" if pump([left, 0.2].min) == :closed && !yield
    end
  end

  def settle(seconds = 0.6)
    limit = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    while (left = limit - Process.clock_gettime(Process::CLOCK_MONOTONIC)).positive?
      return self if pump(left) == :closed
    end
    self
  end

  def closed?(timeout = 3)
    limit = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    while Process.clock_gettime(Process::CLOCK_MONOTONIC) < limit
      return true if pump(0.2) == :closed
    end
    false
  end

  # Gone without a word, as a phone in a tunnel.
  def drop! = @sock.close
  def close = @sock.closed? || @sock.close

  private

  def pump(seconds)
    return :closed if @sock.closed?
    return nil unless @sock.wait_readable(seconds)

    chunk = @sock.read_nonblock(65_536, exception: false)
    return :closed if chunk.nil?
    return nil if chunk == :wait_readable

    @buf << chunk
    unless @open
      i = @buf.index("\r\n\r\n") or return nil
      raise Minitest::Assertion, "refused: #{@buf[0, 60]}" unless @buf.start_with?("HTTP/1.1 101")

      @buf = @buf.byteslice((i + 4)..) || "".b
      @open = true
    end
    nil while take
    nil
  rescue Errno::ECONNRESET, IOError
    :closed
  end

  def take
    return false if @buf.bytesize < 2

    b0, b1 = @buf.unpack("CC")
    len = b1 & 127
    at = 2
    if len == 126
      return false if @buf.bytesize < 4

      len = @buf.byteslice(2, 2).unpack1("n")
      at = 4
    elsif len == 127
      return false if @buf.bytesize < 10

      len = @buf.byteslice(2, 8).unpack1("Q>")
      at = 10
    end
    return false if @buf.bytesize < at + len

    body = @buf.byteslice(at, len)
    @buf = @buf.byteslice((at + len)..) || "".b
    case b0 & 15
    when 1
      n, j = body.force_encoding(Encoding::UTF_8).split(" ", 2)
      @events << [:gmcp, n, j && JSON.parse(j)]
    when 2
      t = body.force_encoding(Encoding::UTF_8).gsub(/\e\[[\d;]*m/, "").delete("\r")
      @text << t
      @events << [:text, t]
    when 9 then frame(10, body)
    end
    true
  end
end

module WebUIHelpers
  include IntegrationHelpers

  PACKS = %w[example rpg resources skills equipment combat appearance companions parties vehicles showcase].freeze

  def boot(extra = {}, packs: PACKS, &)
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    base = { "game" => { "content_packs" => packs, "start_room" => "sanctum:hall" }, "websocket" => { "enabled" => true, "port" => 0 },
             "security" => { "dev_first_account_owner" => true }, "network" => { "commands_per_second" => 200, "command_burst" => 200 }, "webclient" => { "refresh" => 0.25 } }
    start_engine(@root, YamiMUD::Config.deep_merge(base, extra), &)
  end

  def web(**opts)
    c = WebTestClient.new(@engine.server.port("websocket"), **opts)
    (@clients ||= []) << c
    c
  end

  # Runs in the engine's own thread, as everything that touches the world must.
  def world(&block)
    q = Queue.new
    @engine.completions.push(lambda { q << begin; [true, block.call(@engine)]; rescue StandardError, ScriptError => e; [false, e]; end })
    # (Queue#pop has a timeout of its own only from Ruby 3.2 on)
    ok, v = Timeout.timeout(5, Minitest::Assertion, "the engine did not answer") { q.pop }
    ok ? v : raise(v)
  end

  def char(name) = @engine.world.character(name)
end
