# frozen_string_literal: true

module YamiMUD
  # Wires every subsystem together and runs the event-driven main loop:
  #
  #   loop:
  #     wait in IO.select until network activity, a background completion
  #       (disk write / password hash) or the next timer is due
  #     read/write sockets, accept clients
  #     run completion callbacks
  #     run at most one queued command per session (rate limited)
  #     run due scheduler tasks (snapshots, backups, resets, behaviours, ...)
  #     send prompts
  #
  # Threads: the game loop is the only thread that touches the world. A
  # writer thread performs journalled disk writes and backups; forked worker
  # processes hash passwords; a watchdog thread interrupts runaway scripts.
  #
  # Lifecycle: boot! -> run -> shutdown!. A lock file prevents two servers
  # sharing a data directory; a ".running" marker detects unclean exits so
  # the next boot snapshots the data and replays the journal.
  class Engine
    MARKER = ".running"
    LOCK = "yamimud.lock"
    CRASH_WINDOW = 10
    CRASH_LIMIT = 50
    RATE_LIMITS = "ratelimits.json" # rate-limit state, relative to the data directory

    # Each concern lives in its own module under engine/:
    include Lifecycle          # boot!, run, shutdown!, signals, maintenance
    include GameLoop           # loop_once and its phases
    include SessionManagement  # connections, sessions, entering/leaving the game
    include Persistence        # snapshots, durable acknowledgement, saves
    include Auth               # passwords, accounts, bootstrap
    include RateLimitState     # login rate limits across restarts
    include Networking         # listeners
    include TLSFrontSupport    # the TLS front process
    include CopyoverSupport    # hot reboot hooks (engine/copyover.rb does the work)
    include ProtocolSupport    # GMCP/MSDP/MSSP data
    include Instrumentation    # metrics
    include WorldSystems       # geography data, environment, world events, NPC routines

    attr_reader :localization, :config, :store, :world, :events, :scheduler, :commands, :dispatcher, :content, :loader,
                :accounts, :players, :channels, :sessions, :server, :behavior_runner, :api, :backups,
                :started_at, :state, :restart_command, :data_dir, :boot_time, :copyover, :metrics, :copyover_report,
                :writer, :hash_pool, :rate_limiter, :bootstrap, :completions, :password_policy, :watchdog,
                :metrics_http, :prompt_queue, :jobs, :studio, :exit_status

    # restart_command: argv used to re-exec the server for a copyover
    #   (bin/yamimud supplies it; without it copyover is unavailable).
    # copyover_state: path to the state file left by a previous process.
    def initialize(config, install_signals: false, restart_command: nil, copyover_state: nil)
      @config = config
      @install_signals = install_signals
      @restart_command = restart_command
      @copyover_state_path = copyover_state
      @log_errors_at_start = Log.error_count # (deployment health: errors since this engine started)
      @copyover_report = nil
      @msdp_variables = {}
      @gmcp_packages = Protocols::GmcpPackages.new(config)
      @metrics = Metrics.new
      @localization = Localization.new(config["localization.locale"])
      @events = EventBus.new
      @events.metrics = @metrics
      @scheduler = Scheduler.new
      @jobs = Jobs.new(slice_ms: config["world.slice_ms"] || 4, metrics: @metrics)
      @commands = Commands::Registry.new
      @channels = Commands::Channels.new(self)
      @content = Content::Registry.new
      @dispatcher = Commands::Dispatcher.new(self)
      @completions = Completions.new
      @sessions = {}
      @pending_names = Set.new
      @signal_queue = []
      @error_times = []
      @state = :new
      @shutdown_task = nil
      @stop_requested = nil
      @password_policy = Password::Policy.from_config(config)
      @epoch = 0
      @commit_in_flight = nil
      @commit_pending = false
      @commit_failures = 0
      @commit_retry_at = nil
      @held_connections = {}
      @prompt_queue = {}.compare_by_identity
      @profile_alloc = ENV["YAMIMUD_PROFILE_ALLOC"] ? true : false
      @force_release = false
      @rate_limiter = Security::RateLimiter.from_config(config)
    end
  end
end
