# frozen_string_literal: true

module YamiMUD
  class Engine
    # Listener construction: Telnet, TLS (in-process) and WebSocket binds.
    module Networking
      private

      def build_binds
        if @copyover_state
          fds = @copyover_state["listeners"] || {}
          binds = [Server::Bind.new(name: "telnet", host: config["network.host"], fd: fds["telnet"])]
          binds << Server::Bind.new(name: "tls", host: config["tls.host"], fd: fds["tls"], ssl_context: tls_context) if fds["tls"]
          binds << websocket_bind(fd: fds["websocket"]) if fds["websocket"]
          return binds
        end
        front = @front_listeners || {}
        binds = [Server::Bind.new(name: "telnet", host: config["network.host"], port: config["network.port"])]
        if config["tls.enabled"] && !front.key?("tls")
          binds << Server::Bind.new(name: "tls", host: config["tls.host"] || config["network.host"],
                                    port: config["tls.port"], ssl_context: tls_context)
        end
        binds << websocket_bind if config["websocket.enabled"] && !front.key?("websocket")
        binds
      end

      def websocket_bind(fd: nil)
        Server::Bind.new(name: "websocket", host: config["websocket.host"] || config["network.host"],
                         port: config["websocket.port"], fd: fd,
                         ssl_context: config["websocket.tls"] ? tls_context : nil,
                         websocket: WebSocket::Options.from_config(config, self))
      end

      def tls_context
        @tls_context ||= begin
          cert = config.path_for("tls.cert_file")
          key = config.path_for("tls.key_file")
          unless cert && key
            raise ConfigError, "tls.cert_file and tls.key_file are required (or set tls.self_signed)" unless config["tls.self_signed"]

            cert, key = TLS.self_signed!(File.join(@data_dir, "tls"), hostname: config["tls.hostname"] || "localhost")
          end
          TLS.context(cert_file: cert, key_file: key, min_version: config["tls.min_version"])
        end
      end
    end
  end
end
