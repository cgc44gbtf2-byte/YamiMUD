# frozen_string_literal: true

module YamiMUD
  # TLS termination in a separate, long-lived process.
  #
  # OpenSSL session state lives inside a process, so an encrypted connection
  # cannot survive the exec() of a copyover. The front process owns the TLS
  # listeners and every TLS client. For each client that completes the
  # handshake it creates a Unix socket pair, passes one end to the engine
  # over a control socket (SCM_RIGHTS) with the listener name and client
  # address, and relays plaintext between the client and its end.
  #
  # The engine treats the relayed socket like a plain connection marked
  # secure. Because the front is not replaced by a copyover and the engine's
  # ends are ordinary descriptors, encrypted players stay connected through
  # a hot reboot. The front exits when the control socket closes (engine
  # shutdown or crash); the engine re-forks it if it ever dies.
  #
  # Control protocol (SEQPACKET, one JSON object per message):
  #   front -> engine  {"listener","host"} + an SCM_RIGHTS fd: new client
  #   engine -> front  {"cmd":"status","id":N}
  #                    {"cmd":"reload_tls","id":N,"cert":..,"key":..,"min_version":..}
  #   front -> engine  {"reply":CMD,"id":N,"ok":bool,...}: answer, no fd
  # Certificate rotation applies to new handshakes; established sessions
  # keep the certificate they negotiated.
  class TLSFront
    Client = Struct.new(:tcp, :ssl, :local, :listener, :host, :state, :to_local, :to_remote, :deadline,
                        :hs_write, :drain_until, keyword_init: true)
    # (1.0.12) How long a client is given to receive what the engine sent
    # before it closed (a page larger than one TLS record).
    DRAIN_SECONDS = 10

    MAX_BUFFER = 1_048_576
    HANDSHAKE_TIMEOUT = 15
    MAX_HANDSHAKES_PER_HOST = 8

    # Socket type with message boundaries and EOF on peer close.
    def self.control_pair
      Socket.pair(:UNIX, :SEQPACKET)
    rescue SystemCallError
      Socket.pair(:UNIX, :DGRAM)
    end

    # Forks the front. `listeners` maps listener name => [TCPServer, SSLContext].
    # Returns [pid, engine_side_control_socket].
    def self.spawn(listeners)
      engine_end, front_end = control_pair
      pid = fork do
        begin
          engine_end.close
          Signal.trap("INT", "IGNORE")
          Signal.trap("TERM", "DEFAULT")
          Signal.trap("HUP", "IGNORE")
          $0 = "yamimud-tls-front"
          new(listeners: listeners, control: front_end).run
        rescue StandardError => e
          Log.exception(e, "TLS front")
        ensure
          exit!(0) # never run the parent's at_exit handlers
        end
      end
      front_end.close
      [pid, engine_end]
    end

    def initialize(listeners:, control:)
      @listeners = listeners.to_h { |name, (server, ctx)| [server, [name, ctx]] }
      @control = control
      @clients = {}   # io (tcp or local) => Client
      @running = true
      @started_at = Time.now
      @reloads = 0
      @handed_over = 0
    end

    def run
      Log.info("TLS front #{Process.pid} serving #{@listeners.values.map(&:first).join(', ')}")
      while @running
        readers = [@control, *@listeners.keys]
        writers = []
        each_client do |c|
          readers << c.tcp
          readers << c.local if c.local
          writers << c.tcp if (c.state == :handshake && c.hs_write) || !c.to_remote.empty?
          writers << c.local if c.local && !c.to_local.empty?
        end
        ready = IO.select(readers, writers.uniq, nil, 0.5)
        if ready
          ready[0].each { |io| readable(io) }
          ready[1].each { |io| writable(io) }
        end
        each_client { |c| close_client(c, "handshake timeout") if c.state == :handshake && Time.now > c.deadline }
        each_client { |c| close_client(c, "drain timeout") if c.drain_until && Time.now > c.drain_until }
      end
    ensure
      each_client { |c| close_client(c, "front shutting down") }
    end

    private

    def each_client(&) = @clients.values.uniq.each(&)

    def readable(io)
      if io.equal?(@control)
        data = begin
          @control.recv_nonblock(65_536, exception: false)
        rescue SystemCallError, IOError
          nil
        end
        if data.nil? || data == ""
          @running = false
        elsif data != :wait_readable
          control_command(data)
        end
      elsif (entry = @listeners[io])
        accept(io, *entry)
      elsif (c = @clients[io])
        io.equal?(c.tcp) ? from_client(c) : from_engine(c)
      end
    rescue StandardError => e
      Log.warn("TLS front: #{e.class}: #{e.message}")
      close_client(@clients[io], "error") if @clients[io]
    end

    def writable(io)
      c = @clients[io] or return
      if io.equal?(c.tcp)
        c.state == :handshake ? handshake(c) : send_remote(c)
      else
        send_local(c)
      end
    rescue StandardError => e
      close_client(c, "write error #{e.class}") if c
    end

    def accept(server, name, ctx)
      16.times do
        tcp = server.accept_nonblock(exception: false)
        break if tcp == :wait_readable

        host = begin
          tcp.remote_address.ip_address
        rescue StandardError
          "unknown"
        end
        if @clients.values.uniq.count { |c| c.host == host && c.state == :handshake } >= MAX_HANDSHAKES_PER_HOST
          tcp.close
          next
        end
        ssl = OpenSSL::SSL::SSLSocket.new(tcp, ctx)
        ssl.sync_close = true
        c = Client.new(tcp: tcp, ssl: ssl, listener: name, host: host, state: :handshake,
                       to_local: "".b, to_remote: "".b, deadline: Time.now + HANDSHAKE_TIMEOUT)
        @clients[tcp] = c
        handshake(c)
      end
    end

    def handshake(c)
      case c.ssl.accept_nonblock(exception: false)
      when :wait_readable then c.hs_write = false
      when :wait_writable then c.hs_write = true
      else
        local, remote = Socket.pair(:UNIX, :STREAM)
        meta = JSON.generate({ "listener" => c.listener, "host" => c.host })
        @control.sendmsg(meta, 0, nil, Socket::AncillaryData.unix_rights(remote))
        remote.close
        c.local = local
        c.state = :open
        @handed_over += 1
        @clients[local] = c
        from_client(c) # data may already be buffered inside OpenSSL
      end
    rescue OpenSSL::SSL::SSLError, SystemCallError, IOError
      close_client(c, "handshake failed")
    end

    def control_command(data)
      req = JSON.parse(data)
      reply = { "reply" => req["cmd"], "id" => req["id"], "ok" => true }
      case req["cmd"]
      when "status" then reply.merge!(status)
      when "reload_tls"
        ctx = TLS.context(cert_file: req["cert"], key_file: req["key"], min_version: req["min_version"] || "TLS1_2")
        @listeners.each_value { |entry| entry[1] = ctx }
        @reloads += 1
        reply.merge!(cert_info(ctx))
        Log.info("TLS front #{Process.pid}: certificate reloaded (#{reply['subject']}, expires #{reply['not_after']})")
      else
        reply.merge!("ok" => false, "error" => "unknown command")
      end
      @control.sendmsg(JSON.generate(reply))
    rescue ConfigError, JSON::ParserError => e
      @control.sendmsg(JSON.generate({ "reply" => req&.dig("cmd"), "id" => req&.dig("id"), "ok" => false,
                                       "error" => e.message[0, 300] }))
    end

    def status
      clients = @clients.values.uniq
      { "pid" => Process.pid, "uptime_s" => (Time.now - @started_at).round,
        "clients" => clients.count { |c| c.state == :open },
        "handshaking" => clients.count { |c| c.state == :handshake },
        "handed_over" => @handed_over, "reloads" => @reloads,
        "listeners" => @listeners.values.map(&:first) }.merge(cert_info(@listeners.values.first&.last))
    end

    def cert_info(ctx)
      cert = ctx&.cert
      return {} unless cert

      { "subject" => cert.subject.to_s, "not_after" => cert.not_after.utc.iso8601,
        "days_left" => ((cert.not_after - Time.now) / 86_400).floor }
    end

    def from_client(c)
      return handshake(c) if c.state == :handshake

      loop do
        data = c.ssl.read_nonblock(16_384, exception: false)
        case data
        when :wait_readable, :wait_writable then break
        when nil then return close_client(c, "client closed")
        else
          c.to_local << data
          return close_client(c, "engine not reading") if c.to_local.bytesize > MAX_BUFFER
        end
      end
      send_local(c)
    rescue OpenSSL::SSL::SSLError, SystemCallError, IOError
      close_client(c, "client read error")
    end

    def from_engine(c)
      loop do
        data = c.local.read_nonblock(65_536, exception: false)
        case data
        when :wait_readable then break
        when nil then return engine_closed(c)
        else
          c.to_remote << data
          return close_client(c, "client not reading") if c.to_remote.bytesize > MAX_BUFFER
        end
      end
      send_remote(c)
    rescue SystemCallError, IOError
      close_client(c, "engine read error")
    end

    # (1.0.12) The engine closed: what it sent still goes to the client,
    # then the connection closes. Closing at once cut short anything larger
    # than one write (one TLS record, 16 KB): the web client page.
    def engine_closed(c)
      return close_client(c, "engine closed") if c.to_remote.empty?

      @clients.delete(c.local)
      begin
        c.local.close
      rescue StandardError
        nil
      end
      c.local = nil
      c.drain_until = Time.now + DRAIN_SECONDS
      send_remote(c)
    end

    def send_local(c)
      return if c.to_local.empty? || c.local.nil?

      n = c.local.write_nonblock(c.to_local, exception: false)
      c.to_local = c.to_local.byteslice(n..) || "".b unless n == :wait_writable
    end

    def send_remote(c)
      return if c.to_remote.empty?

      n = c.ssl.write_nonblock(c.to_remote, exception: false)
      c.to_remote = c.to_remote.byteslice(n..) || "".b unless n == :wait_writable || n == :wait_readable
      close_client(c, "drained") if c.drain_until && c.to_remote.empty?
    end

    def close_client(c, _reason)
      return unless c

      @clients.delete(c.tcp)
      @clients.delete(c.local) if c.local
      begin
        c.ssl.write_nonblock(c.to_remote, exception: false) unless c.to_remote.empty? || c.state == :handshake
      rescue StandardError
        nil
      end
      [c.local, c.tcp].each do |io|
        io&.close
      rescue StandardError
        nil
      end
    end
  end
end
