# frozen_string_literal: true

module YamiMUD
  class Engine
    # Engine-side hooks for copyover (engine/copyover.rb does the work):
    # restoring inherited sessions and characters, and the exec hand-off.
    module CopyoverSupport
      def perform_copyover(by:, command: nil, deployment: nil) = @copyover.perform!(by: by, command: command, deployment: deployment)

      # (deployments) Refuse new connections while a maintenance deployment
      # stops the server; nil lets them in again.
      def maintenance!(reason)
        @maintenance_reason = reason
      end

      def maintenance? = !@maintenance_reason.nil?

      # True while booting from a copyover, until its sessions are restored:
      # systems can keep what belongs to sessions that carry on.
      def resuming_copyover? = !@copyover_state.nil?

      def attach_restored_connection(conn, protocol_state)
        session = Session.new(self, conn)
        @sessions[conn.id] = session
        @server.activity.input!(conn) if conn.lines_pending? # lines that arrived first
        conn.protocols = Protocols::Client.new(conn, self, enabled: enabled_protocols,
                                                           strict_supports: config["protocols.gmcp_strict_supports"])
        conn.protocols.restore(protocol_state) if protocol_state
        session
      end

      def restore_character(session, name)
        char = @players.load(name) or raise Error, "character #{name} missing after copyover"
        room = @world.room(char.room_id) || @world.room(config["game.start_room"])
        @world.place_character(char, room)
        attach(session, char)
        session.replace_handler(Session::Handlers::Playing.new(restored: true))
        @events.publish(:character_restored, character: char, session: session)
        char
      end

      # Called right before exec(): the new process re-creates both.
      def prepare_for_exec
        # The hash workers are this image's children: stopped and waited
        # for here. Left to exec they would exit unreaped (a zombie each,
        # every copyover), or never exit at all if another child (the TLS
        # front process) holds a copy of their pipes.
        @hash_pool&.stop
        dump_metrics_now
        @store.write_json(RATE_LIMITS, rate_limit_doc)
        FileUtils.rm_f(marker_path)
        release_lock
      end

      def after_failed_exec
        @hash_pool = Security::HashPool.new(size: config["security.hash_workers"], completions: @completions,
                                            metrics: @metrics, backend: config["security.hash_backend"]).start
        acquire_lock!
        File.write(marker_path, "#{Process.pid} #{Time.now.utc.iso8601}\n")
      end

      private

      # Boot failed after a copyover: tell the inherited clients and let go.
      def abandon_copyover_sockets
        Array(@copyover_state["sessions"]).each do |h|
          io = IO.for_fd(h["fd"].to_i, autoclose: true)
          io.write("\r\nThe server failed to restart. Please reconnect shortly.\r\n")
          io.close
        rescue StandardError
          nil
        end
      end
    end
  end
end
