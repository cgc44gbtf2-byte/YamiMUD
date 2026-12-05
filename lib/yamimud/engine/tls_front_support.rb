# frozen_string_literal: true

module YamiMUD
  class Engine
    # Engine side of the TLS front process (see TLSFront): spawning it,
    # receiving the decrypted connections it hands over, carrying it across
    # copyovers, restarting it if it dies and stopping it at shutdown.
    module TLSFrontSupport
      def tls_front? = config["tls.front"] && Process.respond_to?(:fork)
      def front_pid = @front_pid

      # Listeners that need TLS: "tls", and "websocket" when wss is enabled.
      def secure_listener_specs
        specs = {}
        specs["tls"] = [config["tls.host"] || config["network.host"], config["tls.port"]] if config["tls.enabled"]
        if config["websocket.enabled"] && config["websocket.tls"]
          specs["websocket"] = [config["websocket.host"] || config["network.host"], config["websocket.port"]]
        end
        specs
      end

      # Binds the TLS listeners and forks the front (first boot only; after a
      # copyover the existing front and listeners are adopted instead).
      def start_tls_front
        specs = secure_listener_specs
        return if specs.empty?

        if @copyover_state && (front = @copyover_state["tls_front"])
          @front_listeners = front["listeners"].to_h { |name, fd| [name, TCPServer.for_fd(fd)] }
          @front_listeners.each_value { |s| s.close_on_exec = true }
          @front_control = Socket.for_fd(front["control_fd"])
          @front_control.close_on_exec = true
          @front_pid = front["pid"]
          Log.info("adopted TLS front #{@front_pid}")
          return
        end
        @front_listeners = specs.to_h { |name, (host, port)| [name, TCPServer.new(host, port)] }
        fork_front
      end

      def fork_front
        ctx = tls_context
        listeners = @front_listeners.to_h { |name, srv| [name, [srv, ctx]] }
        @front_pid, @front_control = TLSFront.spawn(listeners)
        @front_control.close_on_exec = true
        @front_listeners.each_value { |s| s.close_on_exec = true }
        Log.info("TLS front #{@front_pid} started for #{@front_listeners.keys.join(', ')}")
      end

      def register_front_listeners
        return unless @front_listeners

        @front_listeners.each do |name, srv|
          ws = name == "websocket" ? WebSocket::Options.from_config(config, self) : nil
          @server.add_passive(name, srv, websocket: ws)
          Log.info("TLS front serves #{name} on #{srv.addr[3]}:#{srv.addr[1]}")
        end
      end

      def front_readers = @front_control ? [@front_control] : []

      # Adopts every connection the front has handed over.
      def drain_front
        return unless @front_control

        loop do
          result = @front_control.recvmsg_nonblock(4096, 0, nil, scm_rights: true, exception: false)
          break if result == :wait_readable

          msg, _addr, _flags, *controls = result
          if msg.to_s.empty? && controls.empty?
            front_lost("control socket closed")
            break
          end
          io = controls.first&.unix_rights&.first
          unless io
            front_reply(JSON.parse(msg)) unless msg.to_s.empty?
            next
          end

          meta = JSON.parse(msg)
          io.close_on_exec = true
          @server.accept_relay(io, listener: meta["listener"], host: meta["host"])
        end
      rescue SystemCallError, IOError, JSON::ParserError => e
        Log.warn("TLS front control: #{e.message}")
      end

      # Sends a command to the front; the block receives its reply (or
      # {"ok"=>false,"error"=>"timeout"} after 5 seconds).
      def front_request(cmd, **args, &callback)
        unless @front_control
          callback&.call({ "ok" => false, "error" => "no TLS front is running" })
          return
        end
        id = (@front_req_seq = (@front_req_seq || 0) + 1)
        (@front_callbacks ||= {})[id] = [callback, clock + 5]
        @front_control.sendmsg(JSON.generate({ "cmd" => cmd, "id" => id }.merge(args.transform_keys(&:to_s))))
      rescue SystemCallError, IOError => e
        @front_callbacks&.delete(id)
        callback&.call({ "ok" => false, "error" => e.message })
      end

      def front_reply(reply)
        cb, = @front_callbacks&.delete(reply["id"])
        @front_status = reply.merge("at" => clock) if reply["reply"] == "status" && reply["ok"]
        cb&.call(reply)
      end

      def expire_front_requests
        now = clock
        @front_callbacks&.delete_if do |_, (cb, deadline)|
          next false if now < deadline

          cb&.call({ "ok" => false, "error" => "timeout" })
          true
        end
      end

      # Current certificate files (configured, or the generated self-signed pair).
      def tls_cert_paths
        cert = config.path_for("tls.cert_file")
        key = config.path_for("tls.key_file")
        return [cert, key] if cert && key

        TLS.self_signed!(File.join(@data_dir, "tls"), hostname: config["tls.hostname"] || "localhost")
      end

      # Certificate rotation without a restart: validates the new files,
      # switches in-process listeners and tells the front. Existing sessions
      # are untouched. Block receives a result hash.
      def reload_tls!(&done)
        cert, key = tls_cert_paths
        ctx = TLS.context(cert_file: cert, key_file: key, min_version: config["tls.min_version"])
        @tls_context = ctx
        updated = @server ? @server.update_ssl_context(ctx) : 0
        Log.audit("TLS certificate reloaded from #{cert}")
        result = { "ok" => true, "in_process_listeners" => updated, "subject" => ctx.cert.subject.to_s,
                   "not_after" => ctx.cert.not_after.utc.iso8601 }
        return done&.call(result) unless @front_control

        front_request("reload_tls", cert: cert, key: key, min_version: config["tls.min_version"]) do |r|
          done&.call(result.merge("front" => r))
        end
      rescue ConfigError => e
        Log.error("TLS reload failed: #{e.message}; keeping the current certificate")
        done&.call({ "ok" => false, "error" => e.message })
      end

      def tls_front_health
        return nil unless @front_listeners

        st = @front_status
        { "alive" => !@front_control.nil? && !@front_pid.nil?, "pid" => @front_pid,
          "restarts" => @metrics.count("tls_front.restarts"),
          "clients" => st&.dig("clients"), "handshaking" => st&.dig("handshaking"),
          "cert_days_left" => st&.dig("days_left"),
          "status_age_s" => st ? (clock - st["at"]).round(1) : nil }
      end

      def check_front
        expire_front_requests
        return unless @front_pid

        front_request("status") # refreshes @front_status for metrics/health

        pid = begin
          Process.waitpid(@front_pid, Process::WNOHANG)
        rescue Errno::ECHILD
          @front_pid
        end
        front_lost("process #{@front_pid} exited") if pid
      end

      def front_lost(reason)
        return if stopping?

        Log.error("TLS front lost (#{reason}); restarting it. Encrypted clients must reconnect.")
        @metrics.increment("tls_front.restarts")
        begin
          @front_control&.close
        rescue IOError
          nil
        end
        @front_control = nil
        fork_front
      end

      def stop_tls_front
        return unless @front_control || @front_pid

        begin
          @front_control&.close
        rescue IOError
          nil
        end
        @front_control = nil
        if @front_pid
          deadline = clock + 3
          until begin
            Process.waitpid(@front_pid, Process::WNOHANG)
          rescue Errno::ECHILD
            true
          end
            if clock > deadline
              Process.kill("KILL", @front_pid)
              break
            end
            sleep 0.02
          end
        end
        @front_listeners&.each_value do |s|
          s.close
        rescue IOError
          nil
        end
        @front_pid = nil
      rescue SystemCallError
        nil
      end

      def front_cloexec!(value)
        @front_control&.close_on_exec = value
        @front_listeners&.each_value { |s| s.close_on_exec = value }
      end

      # State passed through a copyover exec.
      def front_copyover_state
        return nil unless @front_control

        front_cloexec!(false)
        { "pid" => @front_pid, "control_fd" => @front_control.fileno,
          "listeners" => @front_listeners.transform_values(&:fileno) }
      end
    end
  end
end
