# frozen_string_literal: true

module YamiMUD
  class Engine
    # Boot, run and shutdown: the lock file and crash marker, logging, the
    # sandbox, core registrations, maintenance tasks and signal handling.
    module Lifecycle
      def boot!
        raise Error, "engine already booted" unless @state == :new

        setup_logging
        # Signals are queued from the start: a TERM while booting (or while
        # a copyover restores) shuts down cleanly once the loop runs,
        # instead of killing the process half-booted.
        install_signal_handlers if @install_signals
        Log.info("YamiMUD #{VERSION} booting (Ruby #{RUBY_VERSION}, root #{config.root})")
        File.umask(0o077) if config["security.restrict_permissions"]
        # a supervised server says it is booting before anything slow
        @boot_beat_id = Deployment::Health.boot_beat!(config) if ENV["YAMIMUD_SUPERVISOR_PID"].to_i.positive?
        apply_sandbox
        # Fork hash workers first, before any listener or data file is open.
        @hash_pool = Security::HashPool.new(size: config["security.hash_workers"], completions: @completions,
                                            metrics: @metrics, backend: config["security.hash_backend"]).start
        @boot_time = Time.now
        if @copyover_state_path
          @copyover_state = Copyover.load_state(@copyover_state_path)
          @boot_time = Time.at(@copyover_state["boot_time"].to_f)
          Log.info("resuming after copyover from pid #{@copyover_state['pid']}")
        end
        @data_dir = config.path_for("storage.data_dir")
        # The maintenance lock, from before the data directory is
        # opened (or created) until the server holds its own data lock: no
        # restore can swap the directory meanwhile, and a restore in
        # progress stops the start (MaintenanceLock). A restore cut off
        # part-way is finished or undone first.
        MaintenanceLock.hold(@data_dir, what: "server start") do
          if (done = BackupManager.recover_interrupted!(@data_dir))
            Log.warn("storage: an interrupted restore was #{done}")
          end
          FileUtils.mkdir_p(@data_dir, mode: 0o700)
          secure_data_dir
          # The TLS front is forked before the data lock is taken, so it never
          # holds the lock's file description.
          start_tls_front if tls_front?
          acquire_lock!
        end
        @store = Store.new(@data_dir, fsync: config["storage.fsync"], pretty: config["storage.pretty_json"],
                                      metrics: @metrics, fallback_dir: config.path_for("storage.fallback_dir"),
                                      legacy_fallback_dirs: config.paths_for("storage.legacy_fallback_dirs"))
        @backups = BackupManager.new(data_dir: @data_dir, backup_dir: config.path_for("storage.backup_dir"),
                                     retention: config["storage.backup_retention"])
        crash_recovery if File.exist?(marker_path) && !@copyover_state
        replayed = @store.recover!
        Log.info("journal: replayed #{replayed} committed transaction(s)") if replayed.positive?
        # unfinished migrations and content transactions, before
        # any migration or pack load (Deployment::Recovery)
        Deployment::Recovery.pre_boot!(self)
        Faults.delay_point!("boot:recovered")
        Migrator.new(@store, backups: @backups).migrate!
        File.write(marker_path, "#{Process.pid} #{Time.now.utc.iso8601}\n")

        @accounts = AccountManager.new(store: @store, config: config)
        @players = PlayerStore.new(store: @store)
        @world = World.new(store: @store, events: @events, scheduler: @scheduler)
        @world.hierarchy = Array(config["world.hierarchy"])
        @world.env_defaults = Attributes.check_hash(config["world.defaults"] || {})
        @world.content = @content
        @world.on_transfer = ->(_entity) { schedule_snapshot }
        @api = Content::ScriptAPI.new(self)
        @behavior_runner = Content::BehaviorRunner.new(self)
        @world.behavior_runner = @behavior_runner

        register_core
        register_core_msdp
        register_core_gmcp
        install_protocol_hooks
        @loader = Content::Loader.new(self)
        @loader.load_all(config["game.content_packs"], strict: config["game.strict_content"])
        # (the packs' levels are among them: Mapping::Spaces.levels)
        @world.hierarchy = Mapping::Spaces.levels(config["world.hierarchy"], @content)
        @loader.seed_worlds!
        @world.load!
        @world.ensure_bootstrap!(config["game.start_room"])
        gear.install_guards # before the first resets: world-unique items
        first = gear.spawned_during { @world.reset_all! }
        @world.schedule_resets!
        start_world_systems
        gear.outfit_spawned!(first)
        setup_bootstrap unless @accounts.dev_owner_bootstrap?
        load_rate_limits
        # From here on, disk writes happen on the background writer.
        @writer = Writer.new(completions: @completions, metrics: @metrics).start
        @store.writer = @writer
        schedule_maintenance
        register_metrics

        @server = Server.new(
          binds: build_binds,
          max_connections: config["network.max_connections"], max_per_host: config["network.max_per_host"],
          connection_options: { max_line: config["network.max_input_line"],
                                max_output: config["network.max_output_buffer"],
                                max_queue: config["network.max_queued_lines"] },
          on_connect: method(:on_connect), on_disconnect: method(:on_disconnect),
          selector: config["network.selector"],
          allow: ->(host) { @rate_limiter.allow_connection?(host) }
        ).start
        register_front_listeners
        if config["metrics.http.enabled"]
          @metrics_http = MetricsHTTP.new(host: config["metrics.http.host"], port: config["metrics.http.port"], engine: self,
                                          allowed: Array(config["metrics.http.allowed"]), token: config["metrics.http.token"])
          Log.info("metrics endpoint on #{config['metrics.http.host']}:#{@metrics_http.port}")
        end
        start_studio if config["studio.enabled"]
        @copyover = Copyover.new(self)
        @copyover.restore!(@copyover_state) if @copyover_state
        @copyover_state = nil
        @started_at = Time.now
        @state = :running
        deployment.on_boot!
        @events.publish(:boot, engine: self)
        Log.info("boot complete: #{@world.areas.size} areas, #{@world.entity_count} entities, " \
                 "#{@content.count} content definitions, port #{@server.port}")
        self
      rescue StandardError
        abandon_copyover_sockets if @copyover_state
        stop_tls_front
        @writer&.stop(5)
        @hash_pool&.stop
        release_lock
        raise
      end

      def run
        boot! if @state == :new
        @watchdog = Security::Watchdog.new(target: Thread.current, limit: config["scripts.watchdog_seconds"],
                                           stall_warning: config["scripts.stall_warning"], metrics: @metrics,
                                           max_allocations: config["scripts.max_allocations"],
                                           max_memory_mb: config["scripts.max_memory_mb"]).start
        Security::Guard.install(@watchdog)
        Security::Guard.restrict_os = config["scripts.restrict_os"]
        # Interrupts are deferred everywhere except inside guarded content sections.
        Thread.handle_interrupt(ScriptTimeout => :never) do
          loop_once while @state == :running
          shutdown!
        end
      ensure
        Security::Guard.uninstall if Security::Guard.watchdog.equal?(@watchdog)
        @watchdog&.stop
      end

      # Kernel filesystem sandbox, before any helper thread or process exists
      # so that all of them inherit it.
      def apply_sandbox
        mode = config["security.landlock"].to_s
        return @sandbox = { "mode" => "off" } if mode == "off"

        if Security::Landlock.active?
          return @sandbox = { "mode" => mode, "active" => true, "inherited" => true }
        end
        unless Security::Landlock.available?
          raise ConfigError, "security.landlock is 'on' but the kernel does not support Landlock" if mode == "on"

          Log.warn("Landlock unavailable on this kernel: running without the filesystem sandbox")
          return @sandbox = { "mode" => mode, "active" => false }
        end
        info = Security::Landlock.restrict!(Security::Landlock.rules_for(config))
        Log.info("Landlock sandbox active (ABI #{info[:abi]}, #{info[:rules]} rules)")
        @sandbox = { "mode" => mode, "active" => true, "abi" => info[:abi], "rules" => info[:rules] }
      rescue Security::Landlock::Unavailable => e
        raise ConfigError, e.message if mode == "on"

        Log.warn("Landlock failed (#{e.message}): running without the filesystem sandbox")
        @sandbox = { "mode" => mode, "active" => false, "error" => e.message }
      end

      attr_reader :sandbox

      # exit_status: what bin/yamimud exits with afterwards (a deployment
      # asks for EXIT_RESTART when it needs a clean restart).
      def request_shutdown(reason = "shutdown", delay: 0, exit_status: nil)
        @exit_status = exit_status if exit_status
        cancel_shutdown
        if delay.to_f <= 0
          @stop_requested = reason
          return
        end
        announce("{bred}The server will shut down in #{delay} seconds (#{reason}).{x}")
        remaining = delay.to_i
        @shutdown_task = @scheduler.every(1, name: "shutdown countdown") do
          remaining -= 1
          announce("{bred}Shutdown in #{remaining} seconds.{x}") if [30, 10, 5, 3, 2, 1].include?(remaining)
          @stop_requested = reason if remaining <= 0
        end
      end

      def cancel_shutdown
        return false unless @shutdown_task && !@shutdown_task.cancelled?

        @shutdown_task.cancel!
        @shutdown_task = nil
        announce("{green}Shutdown cancelled.{x}")
        true
      end

      def stopping? = @state != :running

      def shutdown!
        return if @state == :stopped

        @state = :stopping
        reason = @stop_requested || "shutdown"
        Log.info("shutting down: #{reason}")
        Log.audit("SHUTDOWN (#{reason})")
        @events.publish(:shutdown, reason: reason)
        safely("timers") { timers.closing!("shutdown") }
        saved = safely("final save") { save_all! }
        @sessions.each_value do |s|
          s.send_line(saved ? "{bred}*** The server is shutting down. Your character has been saved. ***{x}" :
                              "{bred}*** The server is shutting down. Saving FAILED; staff will restore from the journal. ***{x}")
          s.gmcp("Core.Goodbye", "The server is shutting down.")
        end
        if saved && config["storage.backup_on_shutdown"]
          safely("shutdown backup") { @backups.snapshot!("shutdown") }
        end
        safely("closing network") { @server&.stop }
        safely("stopping TLS front") { stop_tls_front }
        @metrics_http&.close
        @studio&.close
        @deployment&.stop!
        safely("stopping writer") { @writer&.stop }
        safely("stopping hash workers") { @hash_pool&.stop }
        @completions.drain
        safely("saving rate limits") { @store.write_json(RATE_LIMITS, rate_limit_doc) }
        dump_metrics_now
        FileUtils.rm_f(marker_path) if saved
        release_lock
        @state = :stopped
        Log.info(saved ? "shutdown complete" : "shutdown complete WITHOUT a successful save; journal recovery will run on next boot")
      end

      # Best-effort save used when the process is dying unexpectedly.
      def emergency_save!
        return unless @store && @world

        safely("timers") { timers.closing!("shutdown") }
        safely("emergency save") { save_all! }
      end

      private

      # The browser studio (docs/STUDIO.md). Off by default; loopback unless
      # studio.allow_remote (then put it behind TLS and set secure_cookie).
      def start_studio
        host = config["studio.host"] || "127.0.0.1"
        loopback = ["127.0.0.1", "::1", "localhost"].include?(host)
        unless loopback || config["studio.allow_remote"]
          raise ConfigError, "studio.host #{host} is not loopback: set studio.allow_remote (behind a TLS proxy) to allow it"
        end

        @studio = Studio::HTTP.new(self, host: host, port: config["studio.port"] || 4100,
                                         max_body: (config["studio.max_body_kb"] || 512).to_i * 1024)
        Log.info("world building studio on http://#{host}:#{@studio.port}/")
      end

      def register_core
        [Commands::Builtin::General, Commands::Builtin::Interface, Commands::Builtin::Movement, Commands::Builtin::Objects,
         Commands::Builtin::Communication, Commands::Builtin::Building, Commands::Builtin::StaffTools, Commands::Builtin::Admin, Commands::Builtin::DiagnosticsCommands,
         Commands::Builtin::DeploymentCommands,
         Commands::Builtin::WorldBuilding, Commands::Builtin::TriggerCommands, Commands::Builtin::PortableCommands, Commands::Builtin::Mapping].each do |mod|
          mod.register(@commands)
        end
        Commands::Builtin::GameplayCommands.register(@commands) unless config["world.gameplay"] == false
        Commands::Builtin::Interaction.register(@commands)
        Commands::Builtin::Statistics.register(@commands, name: config["rpg.command"].to_s,
                                                          aliases: Array(config["rpg.aliases"]).map(&:to_s))
        Commands::Builtin::SkillCommands.register(@commands, config["rpg.skill_commands"] || {})
        Commands::Builtin::Resources.register(@commands, name: config["rpg.resource_command"].to_s,
                                                         aliases: Array(config["rpg.resource_aliases"]).map(&:to_s))
        Commands::Builtin::Equipment.register(@commands)
        Commands::Builtin::AdvancementCommands.register(@commands, config["gear.advancement_commands"] || {})
        Commands::Builtin::AdvancementCommands.register_ranks(@commands, config["gear.advancement_commands"] || {})
        Commands::Builtin::AscensionCommands.register(@commands, config["gear.ascension_commands"] || {})
        Commands::Builtin::Combat.register(@commands, config["combat.commands"] || {})
        Commands::Builtin::Shortcuts.register(@commands) # (1.0.16)
        Commands::Builtin::ScoreSheet.register(@commands) # (1.0.19)
        Commands::Builtin::AutoTechCommands.register(@commands) # (1.0.16)
        Commands::Builtin::Vehicles.register(@commands)
        Commands::Builtin::EconomyCommands.register(@commands)
        Commands::Builtin::EconomyServiceCommands.register(@commands)
        Commands::Builtin::EconomyLogisticsCommands.register(@commands)
        Commands::Builtin::AppearanceCommands.register(@commands)
        Commands::Builtin::EffectCommands.register(@commands)
        Commands::Builtin::CompanionCommands.register(@commands)
        Commands::Builtin::PartyCommands.register(@commands, config["parties"] || {})
        Commands::Builtin::NoteCommands.register(@commands, config["notes"] || {})
        Commands::Builtin::ExtractionCommands.register(@commands, config["extraction"] || {})
        Commands::Builtin::TerritoryCommands.register(@commands, config["territory"] || {})
        Commands::Builtin::PropertyCommands.register(@commands, config["property"] || {})
        Commands::Builtin::WarfareCommands.register(@commands, config["warfare"] || {})
        Commands::Builtin::ConstructionCommands.register(@commands, config["construction"] || {})
        Commands::Builtin::AchievementCommands.register(@commands, config["achievements"] || {})
        @channels.register("chat", description: "Global out-of-character chat.")
        @channels.register("buildnet", capability: "build", color: "green", description: "Builders' channel.")
        @channels.register("adminnet", capability: "admin", color: "red", description: "Administrators' channel.")
      end

      def schedule_maintenance
        # Autosaves reuse the serialisation caches (only what was marked
        # dirty is serialised again). The safety net for changes that were
        # not marked runs beside them, a slice at a time (World#audit_fragments):
        # it costs a few milliseconds a second instead of one long autosave.
        # Backups and shutdown still re-serialise everything.
        @scheduler.every(config["storage.autosave_interval"], name: "autosave") do
          snapshot(reason: "autosave", full: true, refresh: false)
        end
        audit = config["storage.fragment_audit_per_second"].to_i
        @scheduler.every(1.0, name: "fragment audit") { @world.audit_fragments(audit) } if audit.positive?
        @scheduler.every(config["storage.backup_interval"], name: "backup") do
          snapshot_everything(reason: "pre-backup") do |error|
            next if error

            @writer.enqueue(label: "backup",
                            callback: ->(e) { e ? alert_staff("{bred}Backup failed: #{ANSI.escape(e.message)}{x}") : nil }) do
              @metrics.time("backup_ms") { @backups.snapshot!("auto") }
            end
          end
        end
        @scheduler.every(5, name: "timeouts") { check_timeouts }
        @scheduler.every(2, name: "fallback journal drain") do
          @store.drain_fallback! { |ok| Log.info("fallback journal drained into primary storage") if ok } if @store.fallback_active?
        end
        @scheduler.every(60, name: "rate limiter prune") do
          @rate_limiter.prune!
          save_rate_limits_async
        end
        @scheduler.every(2, name: "TLS front monitor") { check_front }
        @scheduler.every(config["metrics.interval"], name: "metrics dump") { dump_metrics }
      end

      def check_timeouts
        login_timeout = config["network.login_timeout"].to_f
        idle_timeout = config["network.idle_timeout"].to_f
        @sessions.values.each do |s|
          idle = s.idle_seconds
          if s.character.nil? && login_timeout.positive? && idle > login_timeout
            s.close("Login timed out.")
          elsif s.character && idle_timeout.positive? && idle > idle_timeout && !s.account&.allowed?("admin") &&
                !s.character.leaving
            char = s.character
            char.send_text("You have been idle too long. Goodbye.")
            force_quit(char)
          end
        end
      end

      def setup_logging
        return unless config["logging.enabled"]

        Log.setup(level: config["logging.level"], file: config.path_for("logging.file"),
                  stdout: config["logging.stdout"])
        audit = config.path_for("logging.audit_file")
        Log.setup_audit(audit) if audit
      end

      def secure_data_dir
        return unless config["security.restrict_permissions"]

        File.chmod(0o700, @data_dir)
        loose = Dir.glob(File.join(@data_dir, "**", "*"), File::FNM_DOTMATCH).select do |f|
          File.file?(f) && (File.stat(f).mode & 0o077).positive?
        end
        return if loose.empty?

        loose.each { |f| File.chmod(0o600, f) }
        Log.warn("tightened permissions on #{loose.size} data file(s) readable by other users")
      end

      def marker_path = File.join(@data_dir, MARKER)

      def crash_recovery
        Log.warn("unclean shutdown detected (#{File.read(marker_path).strip}); starting crash recovery")
        begin
          path = @backups.snapshot!("pre-recovery")
          Log.warn("pre-recovery snapshot written to #{path}")
        rescue StandardError => e
          Log.exception(e, "pre-recovery snapshot")
        end
      end

      def acquire_lock!
        @lock = File.open(File.join(@data_dir, LOCK), File::RDWR | File::CREAT, 0o600)
        unless @lock.flock(File::LOCK_EX | File::LOCK_NB)
          @lock.close
          @lock = nil
          raise Error, "data directory #{@data_dir} is locked by another running server"
        end
        @lock.truncate(0)
        @lock.write("#{Process.pid}\n")
        @lock.flush
      end

      def release_lock
        return unless @lock

        @lock.flock(File::LOCK_UN)
        @lock.close
        @lock = nil
      rescue IOError
        nil
      end

      def install_signal_handlers
        %w[INT TERM].each { |sig| Signal.trap(sig) { @signal_queue << sig } }
        Signal.trap("HUP") { @signal_queue << "HUP" }
      end

      def drain_signals
        while (sig = @signal_queue.shift)
          if sig == "HUP"
            Log.info("SIGHUP: saving world and reloading the TLS certificate")
            snapshot(reason: "SIGHUP", full: true)
            reload_tls! { |r| Log.info("TLS reload: #{r.inspect}") } if config["tls.enabled"] || config["websocket.tls"]
          else
            Log.info("received SIG#{sig}")
            @stop_requested = "signal #{sig}"
          end
        end
      end
    end
  end
end
