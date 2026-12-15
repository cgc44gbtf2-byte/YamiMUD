# frozen_string_literal: true

module YamiMUD
  class Engine
    # Hot reboot ("copyover"): replace the running process with a fresh copy
    # of the server (new code, new config, reloaded content) without dropping
    # player connections.
    #
    # 1. Preflight: re-read config and evaluate every content pack, so a
    #    broken change aborts the copyover instead of killing the server.
    # 2. Save everything; end MCCP streams; flush output.
    # 3. Write data/copyover.json describing every listener and plain-text
    #    session (fd, account, character, negotiated protocol state).
    # 4. exec() the same command line plus --copyover, inheriting those fds.
    # 5. The new process adopts the sockets, restores sessions and puts
    #    characters back where they were.
    #
    # TLS connections cannot be handed over (their encryption state lives in
    # OpenSSL inside the old process). Those players are told to reconnect;
    # their characters stay in the world as link-dead and resume on login.
    class Copyover
      STATE_FILE = "copyover.json"
      FORMAT = 1

      def initialize(engine)
        @engine = engine
      end

      def available? = !@engine.restart_command.nil?
      def state_path = File.join(@engine.data_dir, STATE_FILE)

      def preflight!
        Config.load(@engine.config.path, root: @engine.config.root) if @engine.config.path
        @engine.loader.loaded.each_key { |name| @engine.loader.check(name) }
        true
      end

      def perform!(by: "system")
        raise Error, "copyover is only available when started with bin/yamimud" unless available?

        preflight!
        Log.info("COPYOVER started by #{by}")
        @engine.announce("{byellow}Hot reboot in progress. Please wait a moment...{x}")
        begin
          @engine.save_all!
        rescue StandardError => e
          # nothing unsaved is ever carried into an exec: the reboot stops here
          Log.exception(e, "copyover save")
          @engine.announce("{byellow}Hot reboot cancelled: the game could not be saved. Play on.{x}")
          raise Error, "copyover aborted, the save failed: #{e.message}"
        end
        state = build_state
        AtomicFile.write(state_path, JSON.generate(state))
        fds = state["listeners"].values + state["sessions"].map { |s| s["fd"] }
        if (front = state["tls_front"])
          fds += [front["control_fd"], *front["listeners"].values]
        end
        @engine.prepare_for_exec
        Log.info("COPYOVER exec with #{state['sessions'].size} session(s)")
        Security::Guard.privileged { exec(*@engine.restart_command, "--copyover", state_path, fds.to_h { |fd| [fd, fd] }) }
      rescue SystemCallError => e
        rollback(e)
        raise Error, "copyover failed: #{e.message}"
      end

      # -- in the new process ------------------------------------------------

      def self.load_state(path)
        state = JSON.parse(File.read(path))
        File.delete(path)
        raise Error, "unsupported copyover state format" unless state["format"] == FORMAT

        state
      end

      def restore!(state)
        @engine.rpg.adopt_lineage(state["rpg_lineage"]) # before characters come back
        restored = 0
        Array(state["sessions"]).each do |h|
          restore_session(h)
          restored += 1
        rescue StandardError => e
          Log.exception(e, "restoring copyover session #{h['id']}")
          begin
            IO.for_fd(h["fd"].to_i, autoclose: true).close
          rescue StandardError
            nil
          end
        end
        Array(state["linkdead"]).each { |name| restore_linkdead(name) }
        Log.info("COPYOVER complete: #{restored} session(s) restored, #{Array(state['linkdead']).size} link-dead")
      end

      private

      def build_state
        sessions = []
        linkdead = @engine.world.players.reject(&:online?).map(&:name)
        @engine.sessions.values.each do |s|
          conn = s.connection
          next if conn.closed?

          if conn.in_process_tls? || conn.handshaking?
            s.send_line("{byellow}The server is restarting. Secure connections cannot be carried across a hot " \
                        "reboot; please reconnect in a few seconds. Your character is safe.{x}")
            if (char = s.character)
              linkdead << char.name
              char.session = nil
              s.character = nil
            end
            conn.drain!(1)
            conn.close("copyover (TLS)")
            next
          end
          conn.stop_compression!
          conn.drain!
          sessions << {
            "fd" => conn.detach_for_exec!, "id" => conn.id, "listener" => conn.listener,
            "account" => s.account&.name, "character" => s.character&.name, "ws" => conn.ws_state,
            "relay" => conn.relayed?, "host" => conn.remote_host,
            "color" => s.color_setting, "protocols" => conn.protocols&.to_h
          }
        end
        @engine.server.listeners.each_key { |io| io.close_on_exec = false }
        {
          "format" => FORMAT, "pid" => Process.pid, "at" => Time.now.utc.iso8601,
          "boot_time" => @engine.boot_time.to_f,
          "listeners" => @engine.server.listener_fds, "sessions" => sessions, "linkdead" => linkdead.uniq,
          "tls_front" => @engine.front_copyover_state, "rpg_lineage" => @engine.rpg.lineage
        }
      end

      def rollback(error)
        Log.exception(error, "copyover exec")
        @engine.after_failed_exec
        @engine.server.listeners.each_key { |io| io.close_on_exec = true }
        @engine.front_cloexec!(true)
        @engine.sessions.each_value do |s|
          c = s.connection
          next if c.closed?

          c.io.close_on_exec = true
          if c.protocols&.enabled?(:mccp)
            c.telnet.reset_local(Telnet::MCCP2)
            c.telnet.offer(Telnet::MCCP2)
          end
        end
        FileUtils.rm_f(state_path)
        @engine.announce("{bred}Hot reboot failed; the server keeps running.{x}")
      end

      def restore_session(h)
        sock = h["relay"] ? UNIXSocket.for_fd(h.fetch("fd").to_i) : TCPSocket.for_fd(h.fetch("fd").to_i)
        sock.close_on_exec = true
        conn = @engine.server.adopt(sock, id: h.fetch("id").to_i, listener: h["listener"] || "telnet", ws_state: h["ws"],
                                          secure: h["relay"], host: h["host"])
        session = @engine.attach_restored_connection(conn, h["protocols"])
        session.color_setting = h["color"]
        account = h["account"] && @engine.accounts.find(h["account"])
        if account && !account.banned
          session.account = account
          if h["character"] && account.owns_character?(h["character"])
            @engine.restore_character(session, h["character"])
          else
            session.replace_handler(Session::Handlers::CharacterMenu.new)
          end
        else
          session.push_handler(Session::Handlers::Login.new)
        end
      end

      def restore_linkdead(name)
        return if @engine.world.character(name)

        char = @engine.players.load(name) or return
        room = @engine.world.room(char.room_id) || @engine.world.room(@engine.config["game.start_room"])
        @engine.world.place_character(char, room)
        @engine.schedule_linkdead(char)
        @engine.events.publish(:character_restored, character: char, session: nil)
      rescue StandardError => e
        Log.exception(e, "restoring link-dead #{name}")
      end
    end
  end
end
