# frozen_string_literal: true

module YamiMUD
  # Minimal HTTP endpoint for monitoring, served from the game loop:
  #
  #   GET /metrics       Prometheus text format
  #   GET /metrics.json  the full metrics snapshot
  #   GET /health        200 when running (503 when storage is degraded)
  #
  # Bound to loopback by default, restricted to `metrics.http.allowed`
  # addresses, optional bearer token. Requests must arrive within 2 seconds
  # and 4 KB; everything else is rejected. Read-only: it cannot change state.
  class MetricsHTTP
    Pending = Struct.new(:io, :buf, :deadline, :host, :out)
    MAX_REQUEST = 4096
    WRITE_DEADLINE = 10 # seconds to deliver a response to a slow reader

    def initialize(host:, port:, engine:, allowed: [], token: nil, write_deadline: WRITE_DEADLINE)
      @server = TCPServer.new(host, port)
      @server.close_on_exec = true
      @engine = engine
      @allowed = allowed
      @token = token
      @write_deadline = write_deadline
      @pending = {}
    end

    def port = @server.addr[1]
    def readers = [@server, *@pending.each_value.reject(&:out).map(&:io)]
    def writers = @pending.each_value.select(&:out).map(&:io)

    def close
      @pending.each_key(&:close)
      @server.close
    rescue IOError
      nil
    end

    # Called every loop iteration (cheap when idle).
    def poll
      accept
      @pending.values.each { |p| p.out ? write(p) : read(p) }
      now = Time.now
      @pending.values.each do |p|
        next unless now > p.deadline

        p.out ? close_pending(p) : finish(p, 408, "timeout\n")
      end
    end

    def self.prometheus(snapshot)
      lines = []
      metric = ->(name) { "yamimud_#{name.to_s.gsub(/[^a-zA-Z0-9_]/, '_')}" }
      snapshot["counters"].each do |k, v|
        lines << "# TYPE #{metric.(k)}_total counter" << "#{metric.(k)}_total #{v}"
      end
      flatten = lambda do |name, value, labels|
        case value
        when Numeric then lines << "#{metric.(name)}#{labels} #{value}"
        when true, false then lines << "#{metric.(name)}#{labels} #{value ? 1 : 0}"
        when Hash
          value.each do |k, v|
            label = labels.empty? ? %({key="#{k}"}) : labels.sub("}", %(,key="#{k}"}))
            flatten.(name, v, label) if v.is_a?(Numeric) || v == true || v == false
          end
        end
      end
      snapshot["gauges"].each do |k, v|
        lines << "# TYPE #{metric.(k)} gauge"
        flatten.(k, v, "")
      end
      snapshot["latency_ms"].each do |k, h|
        next unless h["count"].to_i.positive?

        lines << "# TYPE #{metric.(k)} summary"
        { "0.5" => "p50", "0.95" => "p95", "0.99" => "p99" }.each do |q, key|
          lines << %(#{metric.(k)}{quantile="#{q}"} #{h[key]})
        end
        lines << "#{metric.(k)}_count #{h['count']}" << "#{metric.(k)}_max #{h['max']}"
      end
      lines << "yamimud_uptime_seconds #{snapshot['uptime_s']}"
      "#{lines.join("\n")}\n"
    end

    private

    def accept
      8.times do
        io = @server.accept_nonblock(exception: false)
        break if io == :wait_readable

        host = begin
          io.remote_address.ip_address
        rescue StandardError
          "unknown"
        end
        p = Pending.new(io, "".b, Time.now + 2, host)
        if @allowed.any? && !@allowed.include?(host)
          finish(p, 403, "forbidden\n")
        else
          @pending[io] = p
        end
      end
    rescue SystemCallError, IOError
      nil
    end

    def read(p)
      chunk = p.io.read_nonblock(MAX_REQUEST, exception: false)
      return finish(p, 400, "bad request\n") if chunk.nil?
      return if chunk == :wait_readable

      p.buf << chunk
      return finish(p, 431, "too large\n") if p.buf.bytesize > MAX_REQUEST
      return unless p.buf.include?("\r\n\r\n")

      respond(p)
    rescue SystemCallError, IOError
      finish(p, 400, "bad request\n")
    end

    def respond(p)
      line, *headers = p.buf.split("\r\n")
      method, target = line.to_s.split
      path, query = target.to_s.split("?", 2)
      return finish(p, 405, "method not allowed\n") unless method == "GET"

      if @token
        auth = headers.find { |h| h.downcase.start_with?("authorization:") }.to_s.split(" ", 3)[2]
        given = auth || query.to_s[/(?:^|&)token=([^&]+)/, 1]
        unless given && given.bytesize == @token.bytesize && OpenSSL.fixed_length_secure_compare(given, @token)
          return finish(p, 401, "unauthorized\n")
        end
      end
      window = query.to_s[/(?:^|&)window=(\d+)/, 1]&.to_i&.clamp(1, 3600)
      snapshot = window ? @engine.metrics_snapshot(window: window) : @engine.metrics_snapshot
      case path
      when "/metrics" then finish(p, 200, MetricsHTTP.prometheus(snapshot), "text/plain; version=0.0.4")
      when "/metrics.json" then finish(p, 200, JSON.generate(snapshot), "application/json")
      when "/health"
        g = snapshot["gauges"]
        problems = []
        problems << "storage" if g["storage_degraded"] == true
        problems << "storage_fallback" if g["storage_fallback_active"] == true
        problems << "tls_front" if g["tls_front"].is_a?(Hash) && g["tls_front"]["alive"] == false
        body = { "status" => problems.empty? ? "ok" : "degraded", "problems" => problems,
                 "uptime_s" => snapshot["uptime_s"], "held_output_bytes" => g["held_output_bytes"],
                 "sandbox" => g["sandbox_active"], "tls_front" => g["tls_front"] }
        finish(p, problems.empty? ? 200 : 503, JSON.generate(body), "application/json")
      else finish(p, 404, "not found\n")
      end
    end

    # Queues the response; it is written as the socket accepts it (partial
    # non-blocking writes are continued on writability) and the connection
    # closes only when everything is sent or the write deadline passes.
    def finish(p, status, body, type = "text/plain")
      text = { 200 => "OK", 400 => "Bad Request", 401 => "Unauthorized", 403 => "Forbidden", 404 => "Not Found",
               405 => "Method Not Allowed", 408 => "Request Timeout", 431 => "Request Header Fields Too Large",
               503 => "Service Unavailable" }[status]
      p.out = "HTTP/1.1 #{status} #{text}\r\nContent-Type: #{type}\r\nContent-Length: #{body.bytesize}\r\n" \
              "Cache-Control: no-store\r\nConnection: close\r\n\r\n".b + body.b
      p.deadline = Time.now + @write_deadline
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
      @pending.delete(p.io)
      p.io.close
    rescue IOError
      nil
    end
  end
end
