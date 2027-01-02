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
        # every pack is checked as before; between packs a sliced
        # job (the copyover command's) hands the loop back to players
        @engine.loader.loaded.each_key do |name|
          @engine.loader.check(name)
          Jobs.checkpoint
        end
        pending = pending_expansions
        unless pending.empty?
          raise Error, "the world expansion#{pending.size == 1 ? '' : 's'} #{pending.join(', ')} is not applied: it needs maintenance " \
                       "(stop the server and run bin/yamimud --expand-seeds --apply, or deploy with update apply --approve-expansion); " \
                       "a hot reboot can't apply it"
        end
        true
      end

      # Expansions the packs on disk bring that this world hasn't applied.
      def pending_expansions
        packs = Array(@engine.config["game.content_packs"]).filter_map do |n|
          dir = @engine.loader.pack_dir(n.to_s)
          [n.to_s, dir] if File.directory?(dir)
        rescue ContentError, SystemCallError
          nil
        end.to_h
        World::SeedExpansion.new(store: @engine.store, packs: packs).pending
      rescue ContentError, JSON::ParserError => e
        raise Error, "the content packs' world expansion manifests can't be read: #{e.message}"
      end

      # extra_fds: other descriptors the new process inherits (a deployment's
      # lock, held until the new release is verified).
      def perform!(by: "system", command: nil, deployment: nil, extra_fds: [])
        exec_cmd = command || @engine.restart_command
        raise Error, "copyover is only available when started with bin/yamimud" unless exec_cmd && !exec_cmd.empty?

        preflight! if command.nil?
        Log.info("COPYOVER started by #{by} (target: #{exec_cmd[1] || exec_cmd[0]})")
        @engine.announce("{byellow}Hot reboot in progress. Please wait a moment...{x}")
        @engine.timers.closing!("hotboot")
        begin
          @engine.save_all!
        rescue StandardError => e
          @engine.timers.staying!
          # nothing unsaved is ever carried into an exec: the reboot stops here
          Log.exception(e, "copyover save")
          @engine.announce("{byellow}Hot reboot cancelled: the game could not be saved. Play on.{x}")
          raise Error, "copyover aborted, the save failed: #{e.message}"
        end
        state = build_state
        state["deployment"] = deployment if deployment
        AtomicFile.write(state_path, JSON.generate(state))
        fds = state["listeners"].values + state["sessions"].map { |s| s["fd"] } + Array(extra_fds)
        if (front = state["tls_front"])
          fds += [front["control_fd"], *front["listeners"].values]
        end
        @engine.prepare_for_exec
        Log.info("COPYOVER exec with #{state['sessions'].size} session(s) -> #{exec_cmd[1] || exec_cmd[0]}")
        Security::Guard.privileged { exec(*exec_cmd, "--copyover", state_path, fds.to_h { |fd| [fd, fd] }) }
      rescue SystemCallError => e
        @engine.timers.staying!
        rollback(e)
        raise Error, "copyover failed: #{e.message}"
      end

      # Explicit audit of which runtime systems survive copyover and which do
      # not (never silently discard state or overclaim zero-downtime).
      def self.audit_capabilities(engine = nil)
        tls_front = engine && engine.respond_to?(:tls_front?) ? engine.tls_front? : true
        {
          "preserved" => [
            "Plain Telnet & WebSocket (ws://) socket descriptors and player sessions",
            "TLS/WSS sessions when tls.front is enabled (currently #{tls_front ? 'active' : 'inactive'})",
            "Negotiated protocol state (GMCP, MSDP, NAWS, MTTS, MXP, EOR; MCCP renegotiated)",
            "Account login, character menu, and link-dead character state",
            "Character locations, inventories, equipment, stats, resources, skills, and cooldowns",
            "Persistent world, economy, companions, mounts/vehicles, parties, notes, extraction, territory, property, warfare, construction, and achievements",
            "RPG stat modifier lineage"
          ],
          "not_preserved" => [
            "In-process TLS connections when tls.front is disabled (players are notified to reconnect; characters stay link-dead safely)",
            "Transient in-memory combat engagement loops (persistent injuries, states, and cooldowns are saved)",
            "Ephemeral unpersisted scheduler timers and pending party invites",
            "In-memory Studio HTTP login sessions (admins re-authenticate after restart)"
          ]
        }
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
        failed = []
        Array(state["sessions"]).each do |h|
          restore_session(h)
          restored += 1
        rescue StandardError => e
          Log.exception(e, "restoring copyover session #{h['id']}")
          failed << h["id"]
          begin
            IO.for_fd(h["fd"].to_i, autoclose: true).close
          rescue StandardError
            nil
          end
        end
        Array(state["linkdead"]).each { |name| restore_linkdead(name) }
        # (deployment health: every session handed over must come back)
        @engine.instance_variable_set(:@copyover_report, { "expected" => Array(state["sessions"]).size, "restored" => restored,
                                                           "failed" => failed.size, "failed_ids" => failed,
                                                           "linkdead" => Array(state["linkdead"]).size,
                                                           "deployment" => state["deployment"] })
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
