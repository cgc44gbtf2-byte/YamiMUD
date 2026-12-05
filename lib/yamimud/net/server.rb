# frozen_string_literal: true

module YamiMUD
  # Single-threaded TCP reactor built on IO.select, serving one or more
  # listeners (e.g. plain Telnet and TLS).
  #
  # `poll(timeout)` accepts new clients, reads/writes ready sockets and reaps
  # closed connections. Every per-connection step runs inside an isolation
  # boundary; an exception closes only the offending connection.
  class Server
    # A listening socket. `fd` adopts an inherited socket (copyover).
    Bind = Struct.new(:name, :host, :port, :ssl_context, :fd, :websocket, keyword_init: true)

    attr_reader :connections

    def initialize(on_connect:, on_disconnect:, binds: nil, host: nil, port: nil, max_connections: 256,
                   max_per_host: 16, connection_options: {}, allow: nil, selector: "auto")
      @allow = allow
      @selector_mode = selector
      @selector = nil
      @binds = binds || [Bind.new(name: "telnet", host: host, port: port)]
      @on_connect = on_connect
      @on_disconnect = on_disconnect
      @max_connections = max_connections
      @max_per_host = max_per_host
      @connection_options = connection_options
      @connections = {}
      @keys = {}.compare_by_identity    # connection => key in @connections
      @special = {}.compare_by_identity # TLS-in-process / handshaking / WebSocket connections
      @activity = Activity.new
      # Deregister a socket from the selector before it is closed.
      @activity.on_closing = ->(conn) { @selector&.remove(conn.io) }
      @readers = nil                    # cached select() reader list
      @listeners = {}
      @passive = {} # name => listening socket owned by the TLS front
      @next_id = 0
    end

    # Records a listener whose connections arrive through the TLS front.
    def add_passive(name, server, websocket: nil)
      @passive[name.to_s] = [server, websocket]
    end

    # New certificate for in-process TLS listeners (existing sessions keep
    # theirs). Returns how many listeners were updated.
    def update_ssl_context(ctx)
      @binds.count { |b| b.ssl_context && (b.ssl_context = ctx) }
    end

    def passive_fds = @passive.to_h { |name, (srv, _)| [name, srv.fileno] }
    def passive_listeners = @passive.transform_values(&:first)

    # A connection handed over by the TLS front (already decrypted).
    def accept_relay(io, listener:, host:)
      _, websocket = @passive[listener.to_s]
      conn = Connection.new(io, id: @next_id += 1, listener: listener.to_s, websocket: websocket, secure: true,
                                remote_host: host.to_s[0, 64], **@connection_options)
      conn.deferred_flush = true
      admit(io, conn, listener.to_s)
    end

    # "epoll" or "select": which readiness mechanism the reactor uses.
    def selector_name = @selector ? @selector.name : "select"

    def start
      @selector ||= Selector.create(@selector_mode)
      Log.info("reactor: #{selector_name}")
      @binds.each do |b|
        sock = b.fd ? TCPServer.for_fd(b.fd) : TCPServer.new(b.host, b.port)
        sock.close_on_exec = true
        @listeners[sock] = b
        @selector&.add(sock)
        @readers = nil
        Log.info("#{b.fd ? "adopted" : "listening on"} #{b.name} #{sock.addr[3]}:#{sock.addr[1]}#{b.ssl_context ? ' (TLS)' : ''}")
      end
      self
    end

    # Port of the named listener (default: the first).
    def port(name = nil)
      if name && (passive = @passive[name.to_s])
        return passive.first.addr[1]
      end

      entry = name ? @listeners.find { |_, b| b.name == name.to_s } : @listeners.first
      entry && entry[0].addr[1]
    end

    def listener_fds = @listeners.to_h { |io, b| [b.name, io.fileno] }
    def listeners = @listeners
    def running? = @listeners.any? { |io, _| !io.closed? }

    # Adds an already-connected socket (restored after a copyover).
    def adopt(sock, id:, listener: "telnet", ws_state: nil, secure: false, host: nil)
      @next_id = [@next_id, id].max
      bind = @listeners.values.find { |b| b.name == listener }
      ws_options = bind&.websocket || @passive.dig(listener, 1)
      conn = Connection.new(sock, id: id, listener: listener, websocket: ws_state && ws_options,
                                  ws_state: ws_state, secure: secure, remote_host: host, **@connection_options)
      conn.deferred_flush = true
      track(sock, conn)
      conn
    end

    attr_reader :activity

    # Only connections with in-process TLS (decrypted bytes may be buffered
    # inside OpenSSL) or a pending handshake need checking every iteration.
    def pending_work? = @special.each_key.any?(&:buffered_input?)

    # Sends everything written during this loop iteration (one write per
    # connection instead of one per message). Only connections with queued
    # or newly released output are visited.
    def flush_all
      @activity.take_output.each do |c|
        next if c.closed?

        if c.handshaking?
          @activity.output!(c)
          next
        end
        isolate(c) { c.flush }
        @activity.output!(c) if !c.closed? && c.wants_write? # partial write: retry when writable
      end
    end

    def poll(timeout, extra_readers: [], extra_writers: [])
      reap_closed
      timeout = 0 if pending_work?
      writers = @activity.output_connections.select(&:wants_write?).map!(&:io)
      writers.concat(extra_writers) unless extra_writers.empty?
      ready = if @selector
                @selector.select(extra_readers, writers, timeout)
              else
                IO.select(reader_ios(extra_readers), writers, nil, timeout)
              end
      readable = ready ? ready[0] : []
      (ready ? ready[1] : []).each { |io| (c = @connections[io]) && isolate(c) { c.flush } }
      readable.each do |io|
        if (bind = @listeners[io])
          accept_pending(io, bind)
        elsif (c = @connections[io])
          isolate(c) { c.read_available }
        end
      end
      @special.each_key do |c|
        if c.buffered_input? && !readable.include?(c.io)
          isolate(c) { c.read_available }
        elsif c.handshake_expired?
          c.close("TLS handshake timeout")
        end
      end
      reap_closed
    rescue IOError, Errno::EBADF => e
      Log.warn("select interrupted: #{e.message}")
      reap_closed
    end

    def stop(close_listeners: true)
      @connections.each_value { |c| c.close("server shutdown") }
      reap_closed
      return unless close_listeners

      @listeners.each_key do |l|
        @selector&.remove(l)
        l.close
      end
    rescue IOError
      nil
    end

    private

    def accept_pending(listener, bind)
      32.times do
        sock = listener.accept_nonblock(exception: false)
        break if sock == :wait_readable

        setup(sock, bind)
      end
    rescue IOError, SystemCallError => e
      Log.warn("accept failed: #{e.message}")
    end

    def setup(sock, bind)
      begin
        sock.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
      rescue StandardError
        nil
      end
      conn = Connection.new(sock, id: @next_id += 1, ssl_context: bind.ssl_context, listener: bind.name,
                                  websocket: bind.websocket, **@connection_options)
      conn.deferred_flush = true
      admit(sock, conn, bind.name)
    end

    def admit(key, conn, listener_name)
      if @allow && !@allow.call(conn.remote_host)
        refuse(conn, "Too many connections; please wait a minute.")
      elsif @connections.size >= @max_connections
        refuse(conn, "The server is full. Please try again later.")
      elsif @connections.each_value.count { |c| c.remote_host == conn.remote_host } >= @max_per_host
        refuse(conn, "Too many connections from your address.")
      else
        track(key, conn)
        Log.info("connection ##{conn.id} from #{conn.remote_host} (#{listener_name})")
        if conn.ready?
          isolate(conn) { @on_connect.call(conn) }
        else
          conn.on_ready = ->(c) { isolate(c) { @on_connect.call(c) } }
        end
      end
    end

    def refuse(conn, message)
      Log.warn("refusing connection from #{conn.remote_host}: #{message}")
      conn.write("#{message}\n")
      conn.close("refused")
    end

    # Registers a connection with the reactor and the activity index.
    def track(key, conn)
      @connections[key] = conn
      @keys[conn] = key
      @readers = nil
      conn.activity = @activity
      @selector&.add(conn.io)
      @special[conn] = true if conn.in_process_tls? || conn.handshaking? || conn.websocket?
      @activity.output!(conn) if conn.wants_write?
      @activity.input!(conn) if conn.lines_pending?
    end

    # Listener and connection sockets, rebuilt only when membership changes.
    def reader_ios(extra)
      @readers ||= [*@listeners.keys, *@connections.keys]
      return @readers if extra.empty?

      @readers + extra
    end

    def reap_closed
      @activity.take_closed.each do |c|
        key = @keys.delete(c) or next
        @connections.delete(key)
        @special.delete(c)
        @activity.forget(c)
        @selector&.remove(c.io)
        @readers = nil
        Log.info("connection ##{c.id} closed (#{c.close_reason})")
        isolate(nil) { @on_disconnect.call(c) }
      end
    end

    def isolate(conn)
      yield
    rescue StandardError, ScriptError, SystemStackError => e
      Log.exception(e, "connection ##{conn&.id}")
      conn&.close("internal error")
    end
  end
end
