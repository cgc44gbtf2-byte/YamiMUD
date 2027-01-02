# frozen_string_literal: true

module YamiMUD
  # YAML configuration with defaults, dotted-key access and validation.
  #
  # Only plain YAML scalars, lists and maps are accepted (YAML.safe_load with
  # no permitted classes and no aliases), so a config file can never
  # instantiate Ruby objects.
  class Config
    DEFAULTS = {
      "server" => {
        "name" => "YamiMUD",
        "pulse" => 0.1,
        "banner_file" => nil,
        "banner_art" => true,            # the logo in text at sign-in, while the name is the engine's
        "motd_file" => nil,
        "policy_file" => nil,            # the policies and terms of service; nil: docs/POLICIES.md while the name is the engine's
        "policy_contact" => nil,         # what stands behind "Privacy contact:" there
        "policy_retention" => nil        # and behind "Data retention:"
      },
      "localization" => {
        "locale" => "en"                 # the game's language (docs/LOCALIZATION.md)
      },
      "network" => {
        "host" => "0.0.0.0",
        "port" => 4000,
        "selector" => "auto",            # auto (epoll on Linux) | epoll | select
        "max_connections" => 256,
        "max_per_host" => 16,
        "max_input_line" => 1024,
        "max_output_buffer" => 524_288,
        "max_queued_lines" => 64,
        "commands_per_second" => 8,
        "command_burst" => 16,
        "login_timeout" => 120,
        "idle_timeout" => 3600,
        "linkdead_timeout" => 300
      },
      "storage" => {
        "data_dir" => "data",
        "backup_dir" => "backups",
        "fsync" => true,
        "autosave_interval" => 300,
        # Cached item/NPC JSON re-checked per second (0 = off); see World#audit_fragments.
        "fragment_audit_per_second" => 250,
        "backup_interval" => 3600,
        "backup_retention" => 24,
        "backup_on_shutdown" => true,
        "durable_ack" => true,            # hold output until the change it reports is on disk
        "failure_policy" => "hold",       # hold | release: what to do with held output if saving fails
        "fallback_dir" => "data-fallback", # second journal location (ideally another disk); null disables
        # where earlier versions of this universe may have journalled;
        # pending transactions there with no recorded owner block the boot
        "legacy_fallback_dirs" => [],
        "snapshot_delay" => 0.25,         # group-commit delay after transfers (durable_ack off)
        "pretty_json" => false
      },
      "security" => {
        "password_algorithm" => "scrypt", # scrypt (default) or pbkdf2
        "scrypt_n" => 32_768,
        "scrypt_r" => 8,
        "scrypt_p" => 1,
        "pbkdf2_iterations" => 600_000,
        "hash_workers" => 2,              # parallel hashers; 0 = hash inline on the game loop
        "hash_backend" => "auto",         # auto | fork | ractor | inline
        "min_password_length" => 8,
        "max_login_attempts" => 3,        # per connection
        "account_failure_limit" => 5,     # consecutive failures before a temporary lock
        "ip_failure_limit" => 10,         # failures per IP per 10 minutes before a block
        "connections_per_minute" => 30,   # new connections per IP
        "allow_new_accounts" => true,
        "allow_plaintext_login" => true,  # false: Telnet/ws users must reconnect via TLS/wss
        "dev_first_account_owner" => false, # loopback-only development shortcut
        "first_account_owner" => false,   # deprecated alias of dev_first_account_owner
        "landlock" => "auto",           # auto | on | off: kernel filesystem sandbox (Linux 5.13+)
        "restrict_permissions" => true,   # umask 077 and owner-only data files
        "max_characters_per_account" => 5
      },
      "scripts" => {
        "watchdog_seconds" => 10,         # interrupt content code running longer than this
        "stall_warning" => 1.0,           # log game-loop stalls longer than this
        "max_allocations" => 50_000_000,  # objects one script section may allocate
        "max_memory_mb" => 512,           # RSS growth allowed during one script section
        "restrict_os" => true             # block shell/process control from content code
      },
      "metrics" => {
        "interval" => 60,                 # seconds between metric dumps
        "file" => "log/metrics.json",
        "http" => {
          "enabled" => false,             # GET /metrics (Prometheus), /metrics.json, /health
          "host" => "127.0.0.1",
          "port" => 4090,
          "allowed" => ["127.0.0.1", "::1"], # client addresses; empty = any
          "token" => nil                  # optional bearer token
        }
      },
      "game" => {
        "start_room" => "limbo:void",
        "content_dir" => "content",
        "content_packs" => [],
        "strict_content" => false,
        "content_pinning" => "auto",    # auto | required | off (see Content::Pinning)
        "suggestions" => true           # near spellings for a mistyped command or name
      },
      "studio" => {
        "enabled" => false,             # browser world-building studio (docs/STUDIO.md)
        "host" => "127.0.0.1",
        "port" => 4100,
        "allow_remote" => false,        # non-loopback host only with this (use a TLS reverse proxy)
        "secure_cookie" => false,       # set when served over HTTPS
        "allowed_origins" => [],        # extra Origin values accepted (the Host header's own origin always is)
        "session_idle" => 1800,         # seconds
        "session_max" => 43_200,
        "max_body_kb" => 512
      },
      "ai" => {
        "enabled" => true,              # run NPCs whose prototype has a "mind"
        "tick" => 0.25,                 # seconds between decision batches
        "decisions_per_tick" => 200,    # most NPC decisions per batch
        "tick_budget_ms" => 8,          # most loop time per batch (8 ms every 0.25 s: at most 3% of the loop)
        "catchup_budget_ms" => 20,       # per tick while decisions are over 2 s late (bursts)
        "detail" => "auto",             # auto: low detail in areas without players; full | low
        "low_detail_factor" => 4,       # low detail: decide this many times less often, travel without walking
        "min_busy_seconds" => 5,        # real-time bounds of one activity
        "max_busy_seconds" => 900,
        "danger_conditions" => {}       # condition name => danger weight (also condition_type "danger")
      },
      "appearance" => {                  # appearance, descriptions and identity (docs/APPEARANCE.md)
        "enabled" => true,               # master switch (dormant unless a pack declares definitions)
        "occupants_interval" => 0.5      # Room.Occupants: at most two lists per player per this many seconds (x occupants/20 past 20)
      },
      "vehicles" => {                    # mounts, vehicles and mechanical entities (docs/VEHICLES.md)
        "enabled" => true,               # master switch (dormant unless a pack declares definitions)
        "gmcp" => true                   # Char.Vehicle to those aboard
      },
      "parties" => {                     # parties (docs/PARTIES.md)
        "enabled" => true,               # master switch (dormant unless a pack declares definitions)
        "command" => "party", "aliases" => ["group"],         # the party command's name and aliases
        "chat_command" => "pchat", "chat_aliases" => %w[gt ptell] # party chat's
      },
      "extraction" => {                  # resource extraction and regeneration (docs/EXTRACTION.md)
        "enabled" => true,               # master switch (dormant unless a pack declares definitions)
        "commands" => {},                # renames: {"resources" => "deposits", ...}
        "aliases" => {}                  # extra aliases: {"resources" => ["res"], ...}
      },
      "territory" => {                   # territorial claims and sovereignty (docs/TERRITORY.md)
        "enabled" => true,               # master switch (dormant unless a pack declares definitions)
        "commands" => {},                # renames: {"territory" => "land", ...}
        "aliases" => {}                  # extra aliases: {"territory" => ["realm"], ...}
      },
      "property" => {                    # property ownership and real estate (docs/PROPERTY.md)
        "enabled" => true,               # master switch (dormant unless a pack declares definitions)
        "commands" => {},                # renames: {"property" => "home", ...}
        "aliases" => {}                  # extra aliases: {"property" => ["estate"], ...}
      },
      "achievements" => {                # achievements, titles, records, leaderboards (docs/ACHIEVEMENTS.md)
        "enabled" => true,               # master switch (dormant unless a pack declares definitions)
        "commands" => {},                # renames: {"achievements" => "feats", "leaderboards" => "rankings", ...}
        "aliases" => {}                  # extra aliases: {"leaderboards" => ["top"], ...}
      },
      "construction" => {                # player construction and base building (docs/CONSTRUCTION.md)
        "enabled" => true,               # master switch (dormant unless a pack declares definitions)
        "commands" => {},                # renames: {"build" => "construct", "structures" => "buildings", ...}
        "aliases" => {}                  # extra aliases: {"build" => ["construct"], ...}
      },
      "warfare" => {                     # faction warfare: factions, diplomacy, wars, objectives (docs/WARFARE.md)
        "enabled" => true,               # master switch (dormant unless a pack declares definitions)
        "commands" => {},                # renames: {"war" => "conflict", "faction" => "guild", ...}
        "aliases" => {}                  # extra aliases: {"war" => ["wars"], ...}
      },
      "notes" => {                       # notes, boards, journals, letters, written items (docs/NOTES.md)
        "enabled" => true,               # master switch (dormant unless a pack declares definitions)
        "commands" => {},                # renames: {"note" => "post", "board" => "bb", ...}
        "aliases" => {}                  # extra aliases: {"note" => ["notes"], ...}
      },
      "gear" => {                        # equipment, crafting and item sets (docs/EQUIPMENT.md)
        "enabled" => true,               # master switch (dormant unless a pack declares definitions)
        "protocol_interval" => 0.5,      # seconds between change-only GMCP updates
        "gmcp" => true,
        "msdp" => true,
        # equipment advancement's players' commands (docs/ADVANCEMENT.md):
        # their names and aliases ("enhance" itself is the 0.13 command)
        "advancement_commands" => {
          "resonance" => "resonance", "resonance_aliases" => ["attunement"],
          "advancement" => "advancement", "advancement_aliases" => ["upgrades"],
          "ranks" => "ranks", "ranks_aliases" => ["equipranks"] # (1.0.0: equipment ranks)
        },
        # equipment ascension's players' commands (docs/ASCENSION.md)
        "ascension_commands" => {
          "ascension" => "ascension", "ascension_aliases" => [], "ascend" => "ascend", "ascend_aliases" => [],
          "specializations" => "specializations", "specializations_aliases" => ["specs"],
          "specialize" => "specialize", "specialize_aliases" => [], "revert" => "revert", "revert_aliases" => ["unascend"]
        }
      },
      # How the game is shown (1.0.0, docs/PRESENTATION.md): the defaults
      # of players' preferences ('prefs'), which each player may change.
      "presentation" => {
        "theme" => "default", "width" => "auto", "detail" => "standard", "prompt" => "classic",
        "combat" => "standard", "charset" => "auto", "page" => "0", "screenreader" => "auto",
        "autolook" => "on", "brief" => "off",
        # display
        "hud" => "off", "map" => "off", "bars" => "theme", "slots" => "filled", "notices" => "theme", "room" => "classic", "gap" => "on",
        "fallback_width" => 80          # columns when the client doesn't say (no NAWS) and the player chose auto
      },
      "rpg" => {
        "enabled" => true,              # master switch; the library also needs statistics from a content pack
        "command" => "stats",           # the players' command (and its aliases)
        "aliases" => ["statistics"],
        "show_sources" => true,         # players see where their modifiers come from
        "show_progression" => true,     # players see permanent progression separately
        "format" => "table",            # stats command: table | compact
        "gmcp" => true,                 # Char.Stats to the player's own client
        "msdp" => true,                 # MSDP variable STATS
        "expiry_tick" => 0.25,          # seconds between expiry checks (only due modifiers are looked at)
        "expiry_budget_ms" => 5,        # most loop time per check; the rest waits for the next one
        "protocol_interval" => 0.5,     # seconds between Char.Stats updates (only changed players)
        "max_modifiers" => 256,         # per entity
        "resource_command" => "resources", # players' resources command (docs/RESOURCES.md)
        "resource_aliases" => %w[vitals res],
        "vitals" => %w[health stamina energy], # Char.Vitals ids
        "vitals_all" => true,           # Char.Vitals also carries every other resource
        "vitals_interval" => 1.0,       # seconds between refreshes of players whose values are moving
        "prompt" => "numbers",          # off | numbers | bars
        "prompt_resources" => %w[health stamina energy],
        "bar_width" => 10,
        "unrestricted_commands" => %w[look quit help resources stats score who save stand rest sleep sit],
        # skills' players' commands (docs/SKILLS.md): their names and aliases
        "skill_commands" => {
          "skills" => "skills", "skills_aliases" => [], "skill" => "skill", "skill_aliases" => [],
          "abilities" => "abilities", "abilities_aliases" => [], "techniques" => "techniques", "techniques_aliases" => ["techs"],
          "spells" => "spells", "spells_aliases" => [], "train" => "train", "train_aliases" => [],
          "learn" => "learn", "learn_aliases" => [], "practice" => "practice", "practice_aliases" => ["practise"],
          "masteries" => "masteries", "masteries_aliases" => [], "teach" => "teach", "teach_aliases" => []
        }
      },
      "env" => {
        "dynamics_tick" => 2,           # seconds between environmental simulation batches
        "max_updates_per_tick" => 500,  # most condition updates per batch
        "max_active" => 5000            # spreading stops beyond this many simulated conditions
      },
      "world" => {
        # zone levels above areas, outermost first; all optional
        "hierarchy" => %w[universe galaxy star_system world planet continent region zone],
        "defaults" => { "lighting" => nil },                 # environment attributes before any zone sets them
        "time_scale" => 12,             # default calendar: game seconds per real second
        "weather" => true,              # simulate weather where a climate is set
        "routines" => true,             # run NPC schedules and routes
        "max_draft_rooms" => 5000,      # largest draft (and generated area)
        "revisions_kept" => 50,         # revision history per area/geography
        "require_review" => false,      # true: builders draft, only admins (or zone owners) publish
        "background_rooms" => 1000,     # drafts/publishes of areas this large run as sliced background jobs
        "slice_ms" => 4,                # loop time per iteration given to background jobs
        "npc_step_seconds" => 3,        # default NPC walking pace (prototype "speed" overrides)
        "currency" => "coins",          # name of the money unit used by shops and quest rewards
        "gameplay" => true              # run shops, factions and quests from records (false: data only)
      },
      "tls" => {
        "enabled" => false,
        "host" => nil,                 # defaults to network.host
        "port" => 4443,
        "cert_file" => nil,            # PEM certificate (chain may follow)
        "key_file" => nil,             # PEM private key
        "self_signed" => true,         # generate one in data/tls if no files are set
        "hostname" => "localhost",
        "min_version" => "TLS1_2",
        "front" => true                # terminate TLS in a helper process (survives copyover)
      },
      "websocket" => {
        "enabled" => false,
        "host" => nil,                 # defaults to network.host
        "port" => 4080,
        "path" => "/",
        "tls" => false,                # wss:// using the tls.* certificate
        "allowed_origins" => [],       # e.g. ["https://play.example.org"]; empty = any
        "max_frame" => 65_536,
        "max_message" => 262_144,
        "serve_client" => true,        # plain GET on `path` serves the web client
        "client_file" => nil,
        "trusted_proxies" => [],       # honour X-Forwarded-For from these addresses
        "public_url" => nil            # advertised via MSSP WEBSOCKET, e.g. wss://mud.example.org:4080/
      },
      # The web client (docs/WEB_CLIENT.md). title, tagline, theme and terms
      # override what the content packs say (web_client, web_theme).
      "webclient" => {
        "title" => nil,                # shown at the top; defaults to server.name
        "tagline" => nil,
        "theme" => nil,                # the theme for players who chose none
        "terms" => {},                 # e.g. {"inventory": "Pack"}
        "refresh" => 1.0,              # seconds between looks at what changed around a player
        "requests_per_second" => 5,    # maps, routes and searches a client may ask for
        "resume_minutes" => 15         # reconnecting without the password after a lost connection; 0 = never
      },
      # Maps, routes and automatic travel (docs/MAPPING.md)
      "mapping" => {
        "travel_pace" => 0.5,          # seconds between the steps of automatic travel, at least
        "travel" => true,              # may players travel automatically?
        "route_rooms" => 20_000,       # a search for a route looks at no more rooms than this
        "max_searches" => 32,          # routes being looked for at one time
        "requests_per_second" => 5,    # Yami.Map.* requests a client may make
        "gmcp" => true,                # Yami.Map for clients other than the web client
        "max_marks" => 100, "max_notes" => 100, "max_bookmarks" => 100, "max_routes" => 30 # per character
      },
      # Environments (docs/ENVIRONMENTS.md); they need a pack with definitions
      "environments" => {
        "enabled" => true,
        "aquatic" => true, "aviation" => true, "space" => true,                          # whole mechanics
        "oxygen" => true, "atmosphere" => true, "gravity" => true, "radiation" => true, "pressure" => true, "temperature" => true,
        "buoyancy" => true, "flooding" => true, "vehicle_damage" => true, "life_support" => true, "combat" => true,
        "severity" => "death",         # how far places may harm: warn, penalty, damage, death
        "sinking" => "wreck",          # what sinking means where a hull does not say: event, strand, wreck, destroy
        "npcs" => "companions",        # who besides players: companions, all, none
        "offline" => false,            # does exposure go on while the connection is lost?
        "interval" => 2.0,             # seconds between looks at someone who is exposed
        "vehicle_interval" => 4.0,     # and at a vessel that needs it
        "gmcp" => true                 # Char.Environment
      },
      "protocols" => {
        "gmcp" => true, "msdp" => true, "mssp" => true, "mccp" => true, "mxp" => true,
        "charset" => true, "eor" => true, "mtts" => true, "naws" => true, "new_environ" => true,
        "gmcp_advertise_supports" => true, # EXPERIMENTAL: tell the client which GMCP packages the server supports
        "gmcp_strict_supports" => false # only send GMCP modules the client declared in Core.Supports
      },
      # Extra/override MSSP variables, e.g. GENRE, STATUS, WEBSITE, DISCORD,
      # CONTACT, CREATED, LANGUAGE, LOCATION, HOSTNAME, ICON, MINIMUM AGE.
      "mssp" => {},
      "mudlet" => {
        "gmcp_login" => true,          # GMCP Char.Login (Mudlet stored credentials)
        "gui_url" => nil,              # Client.GUI package auto-install
        "gui_version" => "1",
        "map_url" => nil,              # Client.Map download
        "media_url" => nil,            # Client.Media.Default base URL
        "discord_invite" => nil,       # External.Discord.Info
        "discord_application_id" => nil,
        "discord_status" => false      # External.Discord.Status on login
      },
      "logging" => {
        "enabled" => true,
        "level" => "info",
        "file" => "log/yamimud.log",
        "audit_file" => "log/audit.log",
        "stdout" => true
      },
      "deployment" => {
        "enabled" => false,               # live update and deployment system (docs/DEPLOYMENT.md)
        "local_sources" => [],            # directories besides deployment/engine/inbox that "update import" may read
        "repository" => nil,              # optional: GitHub owner/repo slug, e.g. "org/YamiMUD"
        "branch" => "main",
        "channel" => "stable",            # stable | development
        "auto_check" => false,            # periodically check GitHub for updates
        "check_interval" => 3600,         # seconds between automatic update checks
        "automatic_deploy" => false,      # disabled by default; requires explicit opt-in
        "require_tests" => true,          # run staged automated tests before activation
        "require_backup" => true,         # create & verify production backup before activation
        "live_reload_content" => true,    # live-reload content-only pack updates when safe
        "countdown_seconds" => 60,        # default player countdown for scheduled/auto updates
        "maintenance_window" => nil,      # optional UTC window "HH:MM-HH:MM" for automatic deploys
        "release_retention" => 5,         # number of previous releases kept in releases/
        "backup_retention" => 24,         # retention guidance for pre-deployment backups
        "health_check_timeout" => 15,     # the verification window: seconds a new release must stay healthy (from its activation)
        "health_max_loop_lag" => 2.0,     # worst game-loop delay (s) tolerated during verification
        "heartbeat_timeout" => 30,        # supervisor: no heartbeat for this long = hung server (killed, then handled as a crash)
        "boot_timeout" => 120,            # supervisor: a new release must report within this many seconds of activation
        "register_baseline" => true,      # copy the running tree into releases/ as the first rollback target
        "operation_timeout" => 600,       # background check/fetch operations (seconds; killed with their processes)
        "maintenance_countdown" => 10,    # seconds of warning before a migration's maintenance stop
        "maintenance_timeout" => 1800,    # supervisor: an offline migration's time limit
        "archive" => {                    # bounded streaming download and extraction
          "max_download_bytes" => 268_435_456, "max_bytes" => 536_870_912, "max_file_bytes" => 67_108_864,
          "max_files" => 20_000, "max_entries" => 40_000, "max_depth" => 24, "max_path" => 512,
          "timeout" => 300,               # extraction
          "download_timeout" => 600       # the whole download
        },
        "http" => {                       # every GitHub API exchange
          "max_json_bytes" => 8_388_608,  # a JSON response (counted while it streams in)
          "max_redirects" => 5,
          "request_timeout" => 60         # one request, redirects included
        },
        "validation" => {                 # the candidate run in isolation (docs/DEPLOYMENT.md#validation)
          "timeout" => 180, "keep_scratch" => false,
          "isolation" => "automatic",     # required | automatic | disabled (docs/DEPLOYMENT.md#candidate-isolation)
          "network" => "deny",            # deny | allow (TCP, Landlock ABI 4+)
          "snapshot" => true,             # the candidate gets a verified copy of a consistent snapshot of the data
          "limits" => { "memory_mb" => 4096, "cpu_seconds" => 900, "file_mb" => 2048, "open_files" => 1024 }
        },
        "watchdog" => {                   # supervisor, every launch (docs/DEPLOYMENT.md#the-supervisor-watchdog)
          "first_heartbeat_timeout" => 60, "max_loop_lag" => 10, "lag_grace" => 30, "verification_stall" => 30,
          "stable_after" => 300, "restart_window" => 600, "max_restarts" => 10
        },
        "shutdown_timeout" => 60,         # supervisor: TERM, then KILL after this many seconds
        "request_timeout" => 30,          # how long the server waits for the supervisor to answer a request
        "allow_startup_migration" => false, # true: an ordinary start may migrate the data (1.0.0 behaviour)
        "ci" => {                         # GitHub Actions gate (docs/DEPLOYMENT.md#continuous-integration)
          "check" => true,                # record the commit's CI state when fetching
          "required_checks" => [],        # names that must have succeeded (empty: every check that ran)
          "require_for_automatic" => true, # automatic deployments only for commits whose CI passed
          "require_for_manual" => false   # also refuse manual applies of commits whose CI didn't pass
        },
        "rollback_policy" => "auto_on_crash", # auto_on_crash | manual
        "max_attempts" => 3,              # failed deployment circuit breaker
        "base_dir" => ".",                # base directory for current/, releases/, shared/, deployment/
        "releases_dir" => "releases",
        "shared_dir" => "shared",
        "state_dir" => "deployment",
        "current_link" => "current",
        "token_env" => "YAMIMUD_GITHUB_TOKEN", # env var holding GitHub token (never put tokens in YAML)
        "token_file" => nil,              # optional 0600 file under shared/secrets/
        "allowed_hosts" => [],            # extra approved HTTPS hosts beyond GitHub defaults
        "min_ruby_version" => "3.1.0",
        "min_disk_mb" => 50,
        "http_timeout" => 20,
        "test_timeout" => 120,
        "test_files" => [],               # empty = the release's test/deployment_tests.txt (without one, its unit suite)
        "notify_url" => nil,              # optional HTTPS webhook for deployment notifications
        "notify_secret_env" => "YAMIMUD_DEPLOY_WEBHOOK_SECRET",
        "messages" => {}                  # optional custom player announcement templates
      }
    }.freeze

    LOOPBACK = %w[127.0.0.1 ::1 localhost].freeze

    attr_reader :root, :path, :data

    def self.load(path = nil, root: nil, overrides: {})
      raw = {}
      if path
        raise ConfigError, "config file not found: #{path}" unless File.file?(path)

        begin
          raw = YAML.safe_load(File.read(path), permitted_classes: [], permitted_symbols: [], aliases: false) || {}
        rescue Psych::Exception => e
          raise ConfigError, "invalid YAML in #{path}: #{e.message}"
        end
        raise ConfigError, "top level of #{path} must be a mapping" unless raw.is_a?(Hash)
      end
      merged = deep_merge(deep_merge(DEFAULTS, raw), stringify(overrides))
      new(merged, root: root || Dir.pwd, path: path)
    end

    def self.stringify(obj)
      case obj
      when Hash then obj.each_with_object({}) { |(k, v), h| h[k.to_s] = stringify(v) }
      when Array then obj.map { |v| stringify(v) }
      else obj
      end
    end

    def self.deep_merge(base, other)
      result = stringify(base)
      stringify(other).each do |k, v|
        result[k] = result[k].is_a?(Hash) && v.is_a?(Hash) ? deep_merge(result[k], v) : v
      end
      result
    end

    def initialize(data, root:, path: nil)
      @data = data
      @root = File.expand_path(root)
      @path = path
      validate!
    end

    # keys are split once: some are read thousands of times a
    # second. Only the path is remembered, never a value, so changes to the
    # configuration are seen at once. Bounded: keys come from code.
    PATHS = {} # rubocop:disable Style/MutableConstant
    PATHS_MAX = 10_000

    def [](dotted)
      path = PATHS[dotted]
      unless path
        path = dotted.to_s.split(".").map(&:freeze).freeze
        PATHS.clear if PATHS.size >= PATHS_MAX
        PATHS[dotted.frozen? ? dotted : dotted.dup.freeze] = path
      end
      node = @data
      path.each do |key|
        return nil unless node.is_a?(Hash)

        node = node[key]
      end
      node
    end

    def fetch(dotted, default = nil)
      v = self[dotted]
      v.nil? ? default : v
    end

    # Where the current release's content is, when a deployment
    # supervisor manages this installation: set by it, and passed on to the
    # servers and offline steps it starts.
    MANAGED_CONTENT_ENV = "YAMIMUD_MANAGED_CONTENT"
    attr_writer :managed_content

    # Resolves a configured path relative to the configuration root.
    # game.content_dir "auto" is the current release's content under a
    # supervisor, and content/ otherwise.
    def path_for(dotted)
      value = self[dotted]
      if dotted == "game.content_dir" && value == "auto"
        managed = @managed_content || ENV.fetch(MANAGED_CONTENT_ENV, nil)
        inside = managed && File.expand_path(managed).start_with?("#{File.expand_path(@root)}/")
        return File.expand_path(managed) if inside && File.directory?(managed)

        value = "content"
      end
      value && File.expand_path(value.to_s, @root)
    end

    # A list of paths, resolved like path_for.
    def paths_for(dotted) = Array(self[dotted]).map { |v| File.expand_path(v.to_s, @root) }

    private

    # Settings kept for compatibility, and what replaces them
    # (docs/STABILITY.md): still read, with a warning when set.
    DEPRECATED = { "security.first_account_owner" => "security.dev_first_account_owner" }.freeze

    def deprecated_in_use = DEPRECATED.select { |old, _| self[old] }
    public :deprecated_in_use

    def validate!
      deprecated_in_use.each { |old, new| Log.warn("setting #{old} is deprecated; use #{new} (it still works in 1.x)") }
      integer("network.port", 0, 65_535)
      integer("network.max_connections", 1, 100_000)
      integer("network.max_per_host", 1, 100_000)
      integer("network.max_input_line", 64, 65_536)
      integer("network.max_output_buffer", 4096, 64 * 1024 * 1024)
      integer("network.max_queued_lines", 1, 10_000)
      number("network.commands_per_second", 0.1)
      number("appearance.occupants_interval", 0)
      number("network.command_burst", 1)
      number("network.login_timeout", 0)
      number("network.idle_timeout", 0)
      number("network.linkdead_timeout", 0)
      number("server.pulse", 0.001)
      number("storage.autosave_interval", 1)
      number("storage.fragment_audit_per_second", 0)
      number("storage.backup_interval", 1)
      integer("storage.backup_retention", 1, 10_000)
      integer("security.pbkdf2_iterations", 1, 10_000_000)
      integer("tls.port", 0, 65_535)
      integer("websocket.port", 0, 65_535)
      integer("websocket.max_frame", 125, 16 * 1024 * 1024)
      integer("websocket.max_message", 125, 64 * 1024 * 1024)
      number("webclient.refresh", 0.25)
      number("webclient.requests_per_second", 1)
      number("webclient.resume_minutes", 0)
      number("mapping.travel_pace", 0.1)
      number("mapping.requests_per_second", 1)
      integer("mapping.route_rooms", 100, 1_000_000)
      integer("mapping.max_searches", 1, 1000)
      %w[marks notes bookmarks routes].each { |k| integer("mapping.max_#{k}", 0, 1000) }
      number("environments.interval", 0.25)
      number("environments.vehicle_interval", 0.5)
      { "severity" => Environs::Schema::SEVERITIES, "sinking" => Environs::Schema::SINKING, "npcs" => %w[companions all none] }.each do |k, list|
        raise ConfigError, "environments.#{k} must be one of #{list.join(', ')}" unless list.include?(self["environments.#{k}"].to_s)
      end
      raise ConfigError, "webclient.terms must be a mapping" unless self["webclient.terms"].is_a?(Hash)
      unless %w[TLS1 TLS1_1 TLS1_2 TLS1_3].include?(self["tls.min_version"].to_s)
        raise ConfigError, "tls.min_version must be TLS1_2 or TLS1_3"
      end
      raise ConfigError, "mssp must be a mapping" unless self["mssp"].is_a?(Hash)
      unless %w[scrypt pbkdf2].include?(self["security.password_algorithm"].to_s)
        raise ConfigError, "security.password_algorithm must be scrypt or pbkdf2"
      end
      n = self["security.scrypt_n"]
      raise ConfigError, "security.scrypt_n must be a power of two >= 1024" unless n.is_a?(Integer) && n >= 1024 && (n & (n - 1)).zero?

      integer("security.hash_workers", 0, 64)
      raise ConfigError, "security.hash_backend must be auto, fork, ractor or inline" unless %w[auto fork ractor inline].include?(self["security.hash_backend"].to_s)
      number("storage.snapshot_delay", 0)
      raise ConfigError, "security.landlock must be auto, on or off" unless %w[auto on off].include?(self["security.landlock"].to_s)
      raise ConfigError, "storage.failure_policy must be hold or release" unless %w[hold release].include?(self["storage.failure_policy"].to_s)
      number("scripts.watchdog_seconds", 0.1)
      number("rpg.expiry_tick", 0.1)
      number("rpg.protocol_interval", 0.1)
      integer("rpg.max_modifiers", 1, 100_000)
      raise ConfigError, "rpg.command must be a command name" unless self["rpg.command"].to_s.match?(/\A[a-z][a-z0-9_-]{0,23}\z/)
      raise ConfigError, "rpg.format must be table or compact" unless %w[table compact].include?(self["rpg.format"].to_s)
      number("rpg.vitals_interval", 0.2)
      raise ConfigError, "rpg.prompt must be off, numbers or bars" unless %w[off numbers bars].include?(self["rpg.prompt"].to_s)
      raise ConfigError, "rpg.resource_command must be a command name" unless self["rpg.resource_command"].to_s.match?(/\A[a-z][a-z0-9_-]{0,23}\z/)
      if self["security.dev_first_account_owner"] || self["security.first_account_owner"]
        hosts = [self["network.host"], self["tls.host"], self["websocket.host"]].compact
        unless hosts.all? { |h| LOOPBACK.include?(h.to_s) }
          raise ConfigError, "security.dev_first_account_owner is a development shortcut and is only allowed when " \
                             "every listener binds to a loopback address; use the bootstrap token instead"
        end
      end
      integer("security.min_password_length", 1, 128)
      integer("security.max_login_attempts", 1, 100)
      integer("security.max_characters_per_account", 1, 1000)
      raise ConfigError, "game.content_packs must be a list" unless self["game.content_packs"].is_a?(Array)
      raise ConfigError, "game.start_room must look like 'area:room'" unless ID.ref?(self["game.start_room"])
      raise ConfigError, "storage.data_dir is required" if self["storage.data_dir"].to_s.empty?
      raise ConfigError, "storage.legacy_fallback_dirs must be a list of paths" unless self["storage.legacy_fallback_dirs"].nil? || self["storage.legacy_fallback_dirs"].is_a?(Array)
      sources = self["deployment.local_sources"]
      unless sources.nil? || (sources.is_a?(Array) && sources.all? { |d| d.is_a?(String) && !d.strip.empty? && File.expand_path(d, @root || "/") != "/" })
        raise ConfigError, "deployment.local_sources must be a list of directories (not /)"
      end
      unless %w[stable development].include?(self["deployment.channel"].to_s)
        raise ConfigError, "deployment.channel must be stable or development"
      end
      unless %w[auto_on_crash manual].include?(self["deployment.rollback_policy"].to_s)
        raise ConfigError, "deployment.rollback_policy must be auto_on_crash or manual"
      end
      integer("deployment.check_interval", 60, 86_400)
      integer("deployment.countdown_seconds", 0, 86_400)
      integer("deployment.release_retention", 1, 100)
      integer("deployment.backup_retention", 1, 10_000)
      integer("deployment.health_check_timeout", 2, 300)
      integer("deployment.max_attempts", 1, 20)
      integer("deployment.min_disk_mb", 0, 1_000_000)
      integer("deployment.http_timeout", 2, 120)
      integer("deployment.test_timeout", 5, 3600)
      integer("deployment.heartbeat_timeout", 3, 3600)
      integer("deployment.boot_timeout", 5, 3600)
      integer("deployment.operation_timeout", 10, 86_400)
      integer("deployment.maintenance_countdown", 0, 3600)
      integer("deployment.maintenance_timeout", 60, 86_400)
      integer("deployment.validation.timeout", 10, 3600)
      unless %w[required automatic disabled].include?(self["deployment.validation.isolation"].to_s)
        raise ConfigError, "deployment.validation.isolation must be required, automatic or disabled"
      end
      unless %w[deny allow].include?(self["deployment.validation.network"].to_s)
        raise ConfigError, "deployment.validation.network must be deny or allow"
      end
      integer("deployment.shutdown_timeout", 2, 3600)
      integer("deployment.request_timeout", 5, 600)
      integer("deployment.http.max_json_bytes", 1024, 268_435_456)
      integer("deployment.http.max_redirects", 0, 10)
      integer("deployment.http.request_timeout", 2, 3600)
      %w[first_heartbeat_timeout max_loop_lag lag_grace verification_stall stable_after restart_window max_restarts].each do |k|
        v = self["deployment.watchdog.#{k}"]
        raise ConfigError, "deployment.watchdog.#{k} must be a positive number" unless v.is_a?(Numeric) && v.positive?
      end
      %w[max_download_bytes max_bytes max_file_bytes max_files max_entries max_depth max_path timeout download_timeout].each do |k|
        integer("deployment.archive.#{k}", 1, 10_000_000_000)
      end
    end

    def integer(key, min, max)
      v = self[key]
      return if v.is_a?(Integer) && v.between?(min, max)

      raise ConfigError, "#{key} must be an integer between #{min} and #{max} (got #{v.inspect})"
    end

    def number(key, min)
      v = self[key]
      return if v.is_a?(Numeric) && v >= min

      raise ConfigError, "#{key} must be a number >= #{min} (got #{v.inspect})"
    end
  end
end
