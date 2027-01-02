# frozen_string_literal: true

module YamiMUD
  module Studio
    # The studio's HTTP listener, served from the game loop like the metrics
    # endpoint: non-blocking sockets, bounded requests, no threads. Every
    # request is handled on the loop thread, so the API works on the live
    # world directly, through the same services as the building commands.
    #
    # Security (see docs/STUDIO.md):
    # - static files come from a fixed list (no paths from the request ever
    #   reach the filesystem);
    # - the API needs a session cookie (HttpOnly, SameSite=Strict) from
    #   POST /api/login, which checks the account password like the game
    #   (same hashing workers and rate limits);
    # - every POST needs the session's CSRF token in X-CSRF-Token, a JSON
    #   body, and (when the browser sends one) a same-origin Origin header;
    # - requests are limited in size and time; responses carry
    #   Content-Security-Policy, X-Frame-Options and nosniff headers.
    class HTTP
      Request = Struct.new(:method, :path, :query, :headers, :body, :host, :cookies, keyword_init: true) do
        def header(name) = headers[name.downcase]
        def param(name) = query[name.to_s]
      end

      Pending = Struct.new(:io, :buf, :deadline, :host, :out, :busy, :closed) do
        def closed? = closed
      end

      MAX_HEADER = 16 * 1024
      READ_DEADLINE = 10
      WRITE_DEADLINE = 30
      STATUS = { 200 => "OK", 202 => "Accepted", 204 => "No Content", 400 => "Bad Request", 401 => "Unauthorized",
                 403 => "Forbidden", 404 => "Not Found", 405 => "Method Not Allowed", 408 => "Request Timeout",
                 409 => "Conflict", 413 => "Payload Too Large", 415 => "Unsupported Media Type",
                 422 => "Unprocessable Entity", 429 => "Too Many Requests", 431 => "Request Header Fields Too Large",
                 500 => "Internal Server Error", 503 => "Service Unavailable" }.freeze
      STATIC_DIR = File.expand_path("../../../public/studio", __dir__)
      STATIC = {
        "/" => ["index.html", "text/html; charset=utf-8"],
        "/studio" => ["index.html", "text/html; charset=utf-8"],
        "/studio.js" => ["studio.js", "text/javascript; charset=utf-8"],
        "/studio-ui.js" => ["studio-ui.js", "text/javascript; charset=utf-8"], # (1.0.0: shared components)
        "/studio.css" => ["studio.css", "text/css; charset=utf-8"],
        # the web client's own letters (public/client/fonts)
        "/fonts/InstrumentSans-Regular.woff" => ["../client/fonts/InstrumentSans-Regular.woff", "font/woff"],
        "/fonts/InstrumentSans-Bold.woff" => ["../client/fonts/InstrumentSans-Bold.woff", "font/woff"],
        "/fonts/JetBrainsMono-Regular.woff" => ["../client/fonts/JetBrainsMono-Regular.woff", "font/woff"],
        "/fonts/JetBrainsMono-Bold.woff" => ["../client/fonts/JetBrainsMono-Bold.woff", "font/woff"],
        "/fonts/Tektur-Medium.woff" => ["../client/fonts/Tektur-Medium.woff", "font/woff"]
      }.freeze
      MAX_CONNECTIONS = 64
      SECURITY_HEADERS = "Content-Security-Policy: default-src 'self'; img-src 'self' data:; style-src 'self'; " \
                         "script-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'\r\n" \
                         "X-Frame-Options: DENY\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\n" \
                         "Cache-Control: no-store\r\n"
      # (letters hold nothing private and don't change: kept for a day)
      FONT_HEADERS = SECURITY_HEADERS.sub("no-store", "private, max-age=86400").freeze

      attr_reader :api, :sessions

      def initialize(engine, host:, port:, max_body: 512 * 1024)
        @engine = engine
        @server = TCPServer.new(host, port)
        @server.close_on_exec = true
        @max_body = max_body
        @pending = {}
        @sessions = Sessions.new(engine)
        @api = API.new(engine, @sessions)
        @static = {}
      end

      def port = @server.addr[1]
      def readers = [@server, *@pending.each_value.reject { |p| p.out || p.busy }.map(&:io)]
      def writers = @pending.each_value.select(&:out).map(&:io)

      def close
        @api.shutdown
        @pending.each_key { |io| io.close rescue nil } # rubocop:disable Style/RescueModifier
        @server.close
      rescue IOError
        nil
      end

      def poll
        accept
        @pending.values.each do |p|
          if p.out then write(p)
          elsif !p.busy then read(p)
          end
        end
        now = Time.now
        @pending.values.each do |p|
          next unless now > p.deadline

          p.out ? close_pending(p) : finish(p, 408, json_error("request timeout"))
        end
        @sessions.expire!
      end

      private

      def accept
        16.times do
          io = @server.accept_nonblock(exception: false)
          break if io == :wait_readable

          host = begin
            io.remote_address.ip_address
          rescue StandardError
            "unknown"
          end
          if @pending.size >= MAX_CONNECTIONS # idle or slow clients cannot exhaust descriptors
            io.close
            next
          end
          @pending[io] = Pending.new(io, "".b, Time.now + READ_DEADLINE, host, nil, false, false)
        end
      rescue SystemCallError, IOError
        nil
      end

      def read(p)
        chunk = p.io.read_nonblock(64 * 1024, exception: false)
        return close_pending(p) if chunk.nil?
        return if chunk == :wait_readable

        p.buf << chunk
        head_end = p.buf.index("\r\n\r\n")
        return finish(p, 431, json_error("headers too large")) if head_end.nil? && p.buf.bytesize > MAX_HEADER
        return unless head_end

        req = parse_head(p, head_end) or return
        length = req.header("content-length").to_i
        return finish(p, 413, json_error("body too large")) if length > @max_body
        return if p.buf.bytesize < head_end + 4 + length

        req.body = p.buf.byteslice(head_end + 4, length).force_encoding("UTF-8")
        dispatch(p, req)
      rescue SystemCallError, IOError
        close_pending(p)
      end

      def parse_head(p, head_end)
        line, *lines = p.buf.byteslice(0, head_end).force_encoding("UTF-8").split("\r\n")
        method, target, version = line.to_s.split(" ", 3)
        unless %w[GET POST].include?(method) && target&.start_with?("/") && version.to_s.start_with?("HTTP/1.")
          finish(p, 400, json_error("bad request"))
          return nil
        end
        headers = {}
        lines.each do |l|
          k, v = l.split(":", 2)
          headers[k.to_s.strip.downcase] = v.to_s.strip if k && v
        end
        path, qs = target.split("?", 2)
        query = {}
        qs.to_s.split("&").first(64).each do |pair|
          k, v = pair.split("=", 2)
          query[decode(k)] = decode(v.to_s)[0, 2000]
        end
        cookies = headers["cookie"].to_s.split(";").to_h { |c| c.strip.split("=", 2).then { |a, b| [a.to_s, b.to_s] } }
        Request.new(method: method, path: decode(path), query: query, headers: headers, body: nil, host: p.host,
                    cookies: cookies)
      rescue ArgumentError, EncodingError
        finish(p, 400, json_error("bad request"))
        nil
      end

      def decode(s) = URI.decode_www_form_component(s.to_s)

      def dispatch(p, req)
        if req.method == "GET" && (file = STATIC[req.path])
          body = (@static[file[0]] ||= File.binread(File.join(STATIC_DIR, file[0])))
          return finish(p, 200, body, file[1])
        end
        return finish(p, 404, json_error("not found")) unless req.path.start_with?("/api/")

        p.busy = true
        responder = lambda do |status, payload, extra_headers = ""|
          p.busy = false
          finish(p, status, JSON.generate(payload), "application/json; charset=utf-8", extra_headers)
        end
        @api.handle(req, p, responder)
      rescue StandardError => e
        Log.exception(e, "studio #{req&.method} #{req&.path}")
        finish(p, 500, json_error("internal error"))
      end

      def json_error(msg) = JSON.generate({ "error" => msg })

      def finish(p, status, body, type = "application/json; charset=utf-8", extra = "")
        p.out = "HTTP/1.1 #{status} #{STATUS[status] || 'Status'}\r\nContent-Type: #{type}\r\n" \
                "Content-Length: #{body.bytesize}\r\n#{type == "font/woff" ? FONT_HEADERS : SECURITY_HEADERS}#{extra}Connection: close\r\n\r\n".b + body.b
        p.deadline = Time.now + WRITE_DEADLINE
        p.busy = false
        @pending[p.io] = p
        write(p)
      end

      def write(p)
        until p.out.empty?
          n = p.io.write_nonblock(p.out, exception: false)
          return if n == :wait_writable

          p.out = p.out.byteslice(n..)
        end
        close_pending(p)
      rescue SystemCallError, IOError
        close_pending(p)
      end

      def close_pending(p)
        p.closed = true
        @pending.delete(p.io)
        p.io.close
      rescue IOError
        nil
      end
    end
  end
end
