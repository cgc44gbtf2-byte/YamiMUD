# frozen_string_literal: true

module YamiMUD
  # WebSocket (RFC 6455) transport for browser and web-native MUD clients,
  # following the mudstandards.org subprotocol proposal:
  #
  #   telnet.mudstandards.org / telnet  BINARY frames carry the full Telnet
  #                                     stream (all options: GMCP, MSDP, MCCP...)
  #   gmcp.mudstandards.org             BINARY = ANSI text in/out,
  #                                     TEXT = GMCP messages ("Package json")
  #   terminal.mudstandards.org         BINARY = ANSI text in/out
  #   (no subprotocol)                  TEXT frames of ANSI text (simple scripts)
  #
  # The codec is a pure state machine: `feed(bytes)` returns events for the
  # Connection to act on. Hardening: request size limit, mandatory client
  # masking, reserved bits, control-frame rules, frame and message size
  # limits, fragmentation rules, UTF-8 validation of text, Origin allowlist,
  # and a handshake deadline enforced by the Connection.
  module WebSocket
    GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
    SUBPROTOCOLS = {
      "telnet.mudstandards.org" => :telnet, "telnet" => :telnet, "gmcp.mudstandards.org" => :gmcp,
      "terminal.mudstandards.org" => :terminal
    }.freeze
    PREFERENCE = %w[telnet.mudstandards.org gmcp.mudstandards.org terminal.mudstandards.org telnet].freeze
    MAX_REQUEST = 8192

    CONT = 0
    TEXT = 1
    BINARY = 2
    CLOSE = 8
    PING = 9
    PONG = 10

    # Listener configuration.
    # client_html: a page of the game's own (websocket.client_file), served
    # instead of the engine's client; assets: the engine's (WebUI::Assets).
    Options = Struct.new(:path, :allowed_origins, :max_frame, :max_message, :client_html, :trusted_proxies, :assets, :on_page,
                         keyword_init: true) do
      def self.from_config(config, engine = nil)
        html = nil
        assets = nil
        path = config["websocket.path"] || "/"
        if config["websocket.serve_client"]
          if (file = config.path_for("websocket.client_file"))
            html = File.read(file) if File.file?(file)
          else
            assets = WebUI::Assets.new(path: path)
          end
        end
        new(path: path, allowed_origins: Array(config["websocket.allowed_origins"]),
            max_frame: config["websocket.max_frame"], max_message: config["websocket.max_message"],
            client_html: html, trusted_proxies: Array(config["websocket.trusted_proxies"]), assets: assets,
            on_page: assets && engine ? ->(host) { engine.rate_limiter&.page_served(host) } : nil)
      end
    end

    module_function

    def accept_key(key) = [OpenSSL::Digest::SHA1.digest("#{key}#{GUID}")].pack("m0")

    # Server-to-client frame (never masked).
    def frame(opcode, payload = "".b, fin: true)
      payload = payload.b
      head = [(fin ? 0x80 : 0) | opcode].pack("C")
      len = payload.bytesize
      head << if len < 126
                [len].pack("C")
              elsif len < 65_536
                [126, len].pack("Cn")
              else
                [127, len].pack("CQ>")
              end
      head + payload
    end

    def close_frame(code, reason = "") = frame(CLOSE, [code].pack("n") + reason.b[0, 120])

    # Per-connection protocol state machine.
    class Codec
      attr_reader :mode, :subprotocol, :origin, :forwarded_for, :state

      def initialize(options)
        @options = options
        @state = :handshake
        @buf = String.new(encoding: Encoding::BINARY)
        @fragments = nil
        @fragment_opcode = nil
      end

      def open? = @state == :open

      # Restores an established connection (after a copyover).
      def restore(mode:, subprotocol:)
        @mode = mode.to_sym
        @subprotocol = subprotocol
        @state = :open
      end

      def to_h = { "mode" => @mode.to_s, "subprotocol" => @subprotocol }

      # Events:
      #   [:write, bytes]   send raw bytes (handshake response, pong, close)
      #   [:open]           handshake complete
      #   [:message, opcode, payload]
      #   [:close]          close the TCP connection after writing
      def feed(bytes)
        return [] if @state == :closed

        @buf << bytes.b
        events = []
        if @state == :handshake
          handshake(events)
          return events if @state != :open
        end
        parse_frames(events) if @state == :open
        events
      end

      private

      def handshake(events)
        head_end = @buf.index("\r\n\r\n")
        unless head_end
          reject(events, 431, "Request Header Fields Too Large") if @buf.bytesize > MAX_REQUEST
          return
        end
        head = @buf.byteslice(0, head_end).force_encoding(Encoding::UTF_8).scrub("?")
        @buf = @buf.byteslice((head_end + 4)..) || String.new(encoding: Encoding::BINARY)
        request_line, *header_lines = head.split("\r\n")
        method, target, version = request_line.to_s.split(" ", 3)
        headers = {}
        header_lines.first(64).each do |l|
          k, v = l.split(":", 2)
          headers[k.to_s.strip.downcase] = v.to_s.strip if v
        end
        path = target.to_s.split("?", 2).first
        return reject(events, 405, "Method Not Allowed") unless method == "GET"
        return reject(events, 400, "Bad Request") unless version.to_s.start_with?("HTTP/1.1")

        @origin = headers["origin"]
        @forwarded_for = headers["x-forwarded-for"]&.split(",")&.first&.strip
        upgrade = headers["upgrade"].to_s.casecmp?("websocket") &&
                  headers["connection"].to_s.downcase.split(",").map(&:strip).include?("upgrade")
        unless upgrade
          return serve_client(events) if @options.client_html && path == @options.path
          if (asset = @options.assets&.fetch(path))
            return serve_asset(events, asset, headers["if-none-match"], headers["host"], lasting: asset.csp.nil? && target.include?("?v"))
          end

          return reject(events, 426, "Upgrade Required")
        end
        # (the classic client connects to the address it was served from)
        return reject(events, 404, "Not Found") unless path == @options.path || @options.assets&.fetch(path)&.csp == :inline
        return reject(events, 400, "Bad Request") unless headers["sec-websocket-version"] == "13"

        key = headers["sec-websocket-key"].to_s
        decoded = begin
          key.unpack1("m0")
        rescue ArgumentError
          ""
        end
        return reject(events, 400, "Bad Request") unless decoded.bytesize == 16
        if !@options.allowed_origins.empty? && @origin && !@options.allowed_origins.include?(@origin)
          return reject(events, 403, "Forbidden")
        end

        offered = headers["sec-websocket-protocol"].to_s.split(",").map(&:strip).reject(&:empty?)
        if offered.empty?
          @mode = :plain
        else
          @subprotocol = PREFERENCE.find { |p| offered.include?(p) }
          return reject(events, 400, "Unsupported Subprotocol") unless @subprotocol

          @mode = SUBPROTOCOLS.fetch(@subprotocol)
        end
        response = +"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
        response << "Sec-WebSocket-Accept: #{WebSocket.accept_key(key)}\r\n"
        response << "Sec-WebSocket-Protocol: #{@subprotocol}\r\n" if @subprotocol
        response << "\r\n"
        events << [:write, response.b] << [:open]
        @state = :open
      end

      def serve_client(events)
        body = @options.client_html.b
        headers = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: #{body.bytesize}\r\n" \
                  "Cache-Control: no-cache\r\nX-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\n" \
                  "Content-Security-Policy: default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; " \
                  "connect-src ws: wss:\r\nConnection: close\r\n\r\n"
        events << [:write, headers.b + body] << [:close]
        @state = :closed
      end

      # A file of the web client. An unchanged one (its ETag) is answered
      # with 304 and no body; one asked for by its version (as the page asks)
      # is kept by the browser, so that opening the client again takes one
      # connection for the page and one to play.
      def serve_asset(events, asset, known, host, lasting: false)
        fresh = known.to_s.split(",").any? { |t| t.strip.delete_prefix("W/") == asset.etag }
        head = +"HTTP/1.1 #{fresh ? '304 Not Modified' : '200 OK'}\r\nETag: #{asset.etag}\r\n" \
               "Cache-Control: #{lasting ? 'private, max-age=31536000, immutable' : 'no-cache'}\r\n"
        head << "Content-Type: #{asset.type}\r\nContent-Length: #{asset.body.bytesize}\r\n" unless fresh
        head << "X-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\n" \
                "Cross-Origin-Resource-Policy: same-origin\r\n"
        head << "Content-Security-Policy: #{WebUI::Assets.policy(asset.csp, host)}\r\n" if asset.csp
        head << "Connection: close\r\n\r\n"
        events << [:write, fresh ? head.b : head.b + asset.body] << [:page] << [:close]
        @state = :closed
      end

      def reject(events, status, text)
        events << [:write, "HTTP/1.1 #{status} #{text}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".b] << [:close]
        @state = :closed
      end

      def fail(events, code, reason)
        events << [:write, WebSocket.close_frame(code, reason)] << [:close]
        @state = :closed
      end

      def parse_frames(events)
        while @state == :open
          return if @buf.bytesize < 2

          b0, b1 = @buf.unpack("CC")
          fin = b0.anybits?(0x80)
          opcode = b0 & 0x0f
          return fail(events, 1002, "reserved bits set") if b0.anybits?(0x70)
          return fail(events, 1002, "client frames must be masked") unless b1.anybits?(0x80)

          len = b1 & 0x7f
          offset = 2
          if len == 126
            return if @buf.bytesize < 4

            len = @buf.byteslice(2, 2).unpack1("n")
            offset = 4
          elsif len == 127
            return if @buf.bytesize < 10

            len = @buf.byteslice(2, 8).unpack1("Q>")
            offset = 10
            return fail(events, 1009, "frame too large") if len >= 2**63
          end
          control = opcode >= 8
          return fail(events, 1002, "bad control frame") if control && (!fin || len > 125)
          return fail(events, 1002, "unknown opcode") unless [CONT, TEXT, BINARY, CLOSE, PING, PONG].include?(opcode)
          return fail(events, 1009, "frame too large") if len > @options.max_frame
          return if @buf.bytesize < offset + 4 + len

          mask = @buf.byteslice(offset, 4).bytes
          payload = unmask(@buf.byteslice(offset + 4, len), mask)
          @buf = @buf.byteslice((offset + 4 + len)..) || String.new(encoding: Encoding::BINARY)
          handle_frame(events, fin, opcode, payload)
        end
      end

      def handle_frame(events, fin, opcode, payload)
        case opcode
        when PING then events << [:write, WebSocket.frame(PONG, payload)]
        when PONG then nil
        when CLOSE
          code = payload.bytesize >= 2 ? payload.unpack1("n") : 1000
          events << [:write, WebSocket.close_frame(code == 1005 ? 1000 : code)] << [:close]
          @state = :closed
        when CONT
          return fail(events, 1002, "unexpected continuation") unless @fragments

          @fragments << payload
          return fail(events, 1009, "message too large") if @fragments.bytesize > @options.max_message

          deliver(events, @fragment_opcode, @fragments) if fin
        else
          return fail(events, 1002, "expected continuation") if @fragments

          if fin
            deliver(events, opcode, payload)
          else
            @fragments = payload.dup
            @fragment_opcode = opcode
          end
        end
      end

      def deliver(events, opcode, payload)
        @fragments = nil
        @fragment_opcode = nil
        if opcode == TEXT
          text = payload.dup.force_encoding(Encoding::UTF_8)
          return fail(events, 1007, "invalid UTF-8") unless text.valid_encoding?
        end
        events << [:message, opcode, payload]
      end

      def unmask(data, mask)
        bytes = data.bytes
        bytes.each_index { |i| bytes[i] ^= mask[i & 3] }
        bytes.pack("C*")
      end
    end
  end
end
