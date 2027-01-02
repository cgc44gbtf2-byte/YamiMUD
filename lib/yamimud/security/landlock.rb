# frozen_string_literal: true

require "fiddle"
require "rbconfig"

module YamiMUD
  module Security
    # Kernel-enforced filesystem sandbox (Linux Landlock, kernel 5.13+),
    # called through Fiddle with no extension to compile.
    #
    # Ruby cannot isolate code that runs inside the interpreter: a trusted
    # content pack can always reach the engine's own objects. Landlock
    # limits what the whole process can do to the rest of the machine, so a
    # mistaken or compromised pack cannot read files outside the allowed set
    # (keys, other users' homes, other services' data), write anywhere except
    # the server's own data, log and backup directories, or execute anything
    # except the Ruby interpreter (needed for copyover).
    #
    # The restriction is irreversible, applies to the calling thread and
    # everything it later creates (threads, forked workers, the TLS front,
    # copyover exec), and is applied once on the loop thread before any
    # helper exists. Threads that existed before (Ruby's internal timer
    # thread) are not restricted but never run game code.
    module Landlock
      SYS_CREATE_RULESET = 444 # same number on every architecture
      SYS_ADD_RULE = 445
      SYS_RESTRICT_SELF = 446
      PR_SET_NO_NEW_PRIVS = 38
      CREATE_RULESET_VERSION = 1
      RULE_PATH_BENEATH = 1
      RULE_NET_PORT = 2

      EXECUTE = 1 << 0
      WRITE_FILE = 1 << 1
      READ_FILE = 1 << 2
      READ_DIR = 1 << 3
      REMOVE_DIR = 1 << 4
      REMOVE_FILE = 1 << 5
      MAKE_CHAR = 1 << 6
      MAKE_DIR = 1 << 7
      MAKE_REG = 1 << 8
      MAKE_SOCK = 1 << 9
      MAKE_FIFO = 1 << 10
      MAKE_BLOCK = 1 << 11
      MAKE_SYM = 1 << 12
      REFER = 1 << 13     # ABI 2
      TRUNCATE = 1 << 14  # ABI 3
      IOCTL_DEV = 1 << 15 # ABI 5
      SCOPE_ABSTRACT_UNIX = 1 << 0 # ABI 6
      SCOPE_SIGNAL = 1 << 1        # ABI 6
      NET_BIND_TCP = 1 << 0        # ABI 4
      NET_CONNECT_TCP = 1 << 1     # ABI 4

      READ = READ_FILE | READ_DIR
      WRITE = READ | WRITE_FILE | REMOVE_DIR | REMOVE_FILE | MAKE_DIR | MAKE_REG | REFER | TRUNCATE
      FILE_ONLY = EXECUTE | WRITE_FILE | READ_FILE | TRUNCATE | IOCTL_DEV

      class Unavailable < Error; end

      class << self
        # Landlock ABI version supported by the running kernel (0 = none).
        def abi
          return 0 unless RUBY_PLATFORM.include?("linux")

          @abi ||= begin
            v = syscall_fn.call(SYS_CREATE_RULESET, 0, 0, CREATE_RULESET_VERSION, 0)
            v.negative? ? 0 : v
          end
        rescue Fiddle::DLError, StandardError
          0
        end

        def available? = abi.positive?
        def active? = @active == true || ENV[ENV_FLAG] == "1"

        ENV_FLAG = "YAMIMUD_LANDLOCKED"

        # rules: { path => :read | :write | :exec }. Missing paths are
        # skipped. Returns a summary hash. Raises Unavailable if the kernel
        # refuses.
        # deny_network: refuse every TCP bind and connect (ABI 4+; ignored,
        # and reported as such, on older kernels).
        def restrict!(rules, deny_network: false)
          version = abi
          raise Unavailable, "Landlock is not supported by this kernel" unless version.positive?

          handled = handled_fs(version)
          scoped = version >= 6 ? (SCOPE_ABSTRACT_UNIX | SCOPE_SIGNAL) : 0
          net = deny_network && version >= 4 ? (NET_BIND_TCP | NET_CONNECT_TCP) : 0
          attr = [handled]
          attr << net if version >= 4 # handled_access_net (no net rules: every handled access is refused)
          attr << scoped if version >= 6
          attr_buf = Fiddle::Pointer.to_ptr(attr.pack("Q*"))
          ruleset = syscall_fn.call(SYS_CREATE_RULESET, attr_buf.to_i, attr.size * 8, 0, 0)
          raise Unavailable, "landlock_create_ruleset failed (errno #{Fiddle.last_error})" if ruleset.negative?

          applied = []
          rules.each do |path, kind|
            next unless File.exist?(path)

            access = { read: READ, write: WRITE, exec: READ | EXECUTE, rw_file: READ_FILE | WRITE_FILE | TRUNCATE }.fetch(kind)
            access &= handled
            access &= FILE_ONLY unless File.directory?(path)
            fd = IO.sysopen(path, File::RDONLY | 0o10000000) # O_PATH
            begin
              beneath = Fiddle::Pointer.to_ptr([access, fd].pack("Ql<")) # packed: u64 + s32
              rc = syscall_fn.call(SYS_ADD_RULE, ruleset, RULE_PATH_BENEATH, beneath.to_i, 0)
              raise Unavailable, "landlock_add_rule(#{path}) failed (errno #{Fiddle.last_error})" if rc.negative?

              applied << [path, kind]
            ensure
              IO.for_fd(fd).close rescue nil # rubocop:disable Style/RescueModifier
            end
          end
          if net.positive?
            # binding an ephemeral port (port 0: a server listening for its
            # own boot check) stays possible; connecting anywhere does not
            port = Fiddle::Pointer.to_ptr([NET_BIND_TCP, 0].pack("QQ"))
            rc = syscall_fn.call(SYS_ADD_RULE, ruleset, RULE_NET_PORT, port.to_i, 0)
            raise Unavailable, "landlock_add_rule(net port 0) failed (errno #{Fiddle.last_error})" if rc.negative?
          end
          if prctl_fn.call(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0).negative?
            raise Unavailable, "prctl(NO_NEW_PRIVS) failed (errno #{Fiddle.last_error})"
          end

          rc = syscall_fn.call(SYS_RESTRICT_SELF, ruleset, 0, 0, 0)
          raise Unavailable, "landlock_restrict_self failed (errno #{Fiddle.last_error})" if rc.negative?

          IO.for_fd(ruleset).close
          @active = true
          ENV[ENV_FLAG] = "1" # a copyover exec inherits the domain; don't stack layers
          { abi: version, rules: applied.size, scoped: scoped.positive?, network_denied: net.positive? }
        end

        # Rule set for an engine configuration.
        def rules_for(config, extra_read: [])
          rules = {}
          read = ->(p) { rules[File.expand_path(p)] ||= :read if p }
          write = ->(p) { rules[File.expand_path(p)] = :write if p }
          # Ruby, its libraries and gems; system libraries; the application.
          [RbConfig::CONFIG["prefix"], RbConfig::CONFIG["rubylibdir"], *Gem.path, Gem.dir].each(&read)
          %w[/lib /lib64 /usr/lib /usr/lib64 /usr/local/lib /usr/share/zoneinfo /etc].each(&read)
          # Only this process's own /proc entry (RSS metrics); not other
          # processes' environments. The pid survives copyover's exec.
          read.("/proc/#{Process.pid}")
          read.(YamiMUD::ROOT)
          read.(config.root)
          read.(config.path_for("game.content_dir")) if config["game.content_dir"]
          read.(config.path && File.dirname(File.expand_path(config.path)))
          # Certificate directories (not files: rotation replaces the file).
          %w[tls.cert_file tls.key_file].each do |key|
            p = config.path_for(key)
            read.(File.dirname(p)) if p
          rescue StandardError
            nil
          end
          # What name lookups and TLS read, wherever it really is:
          # /etc/resolv.conf is often a link into /run (systemd-resolved) and
          # the certificate store links into /usr/share/ca-certificates.
          # Landlock checks the target, so /etc alone isn't enough (a
          # deployment fetch failed with EACCES on /etc/resolv.conf). Each is
          # allowed by name (opened through the link: only that file), and
          # the certificate links' real directory, read-only.
          network_files.each(&read)
          cert_link_dirs.each(&read)
          extra_read.each(&read)
          # where earlier versions journalled: read at boot to find
          # unowned pending transactions (adoption is an offline tool)
          config.paths_for("storage.legacy_fallback_dirs").each { |p| read.(p) if File.directory?(p) }
          # Writable: data, logs, backups, fallback journal.
          %w[storage.data_dir storage.backup_dir storage.fallback_dir].each do |key|
            p = config.path_for(key)
            next unless p

            FileUtils.mkdir_p(p, mode: 0o700)
            write.(p)
          end
          # The maintenance lock is a file beside the data directory (outside
          # the part a restore swaps): only that file, not its directory.
          if (data = config.path_for("storage.data_dir"))
            lock = MaintenanceLock.path(data)
            File.open(lock, File::WRONLY | File::CREAT, 0o600, &:close) unless File.exist?(lock)
            rules[lock] = :rw_file
          end
          %w[logging.file logging.audit_file metrics.file].each do |key|
            p = config.path_for(key)
            next unless p

            FileUtils.mkdir_p(File.dirname(p))
            write.(File.dirname(p))
          end
          if config["deployment.enabled"] || ENV["YAMIMUD_SUPERVISOR_PID"].to_i.positive? # (a supervised server beats there)
            # Deployments (1.0.1): the server writes only its own deployment
            # state (deployment/engine/). Releases, the `current` link and
            # the supervisor's records are read-only to it: activation is a
            # request the (unsandboxed) supervisor carries out, after
            # checking the tree against the validated digest.
            layout = Deployment::Layout.new(config)
            layout.ensure_directories!
            read.(layout.releases_dir)
            read.(layout.deployment_dir)
            read.(layout.shared_dir)
            read.(layout.current_release_path) if layout.current_release_path
            layout.local_source_dirs.each { |d| read.(d) if File.directory?(d) } # (1.1.0: update import)
            write.(layout.engine_dir)
          end
          # Executable: only the interpreter (copyover) and its loader.
          rules[RbConfig.ruby] = :exec
          loaders.each { |l| rules[l] = :exec }
          rules["/dev/null"] = :rw_file
          %w[/dev/urandom /dev/random].each { |d| rules[d] = :read }
          rules
        end

        NETWORK_FILES = %w[/etc/resolv.conf /etc/hosts /etc/nsswitch.conf /etc/host.conf /etc/gai.conf
                           /etc/services /etc/protocols /etc/ssl/certs/ca-certificates.crt /etc/ssl/cert.pem].freeze

        # The resolver's and TLS's files that exist here, and OpenSSL's own
        # certificate file and directory (and SSL_CERT_FILE/DIR when set).
        def network_files
          cert = defined?(OpenSSL::X509) ? [OpenSSL::X509::DEFAULT_CERT_FILE, OpenSSL::X509::DEFAULT_CERT_DIR] : []
          (NETWORK_FILES + cert + [ENV["SSL_CERT_FILE"], ENV["SSL_CERT_DIR"]].compact).select { |p| File.exist?(p) }.uniq
        end

        # Where certificate directories' links point (Debian and Ubuntu:
        # /usr/share/ca-certificates/...), read-only.
        def cert_link_dirs
          dirs = ["/etc/ssl/certs", defined?(OpenSSL::X509) ? OpenSSL::X509::DEFAULT_CERT_DIR : nil, ENV["SSL_CERT_DIR"]].compact.uniq
          dirs.flat_map do |d|
            next [] unless File.directory?(d)

            Dir.children(d).first(400).filter_map do |name|
              path = File.join(d, name)
              next unless File.symlink?(path)

              File.dirname(File.realpath(path))
            rescue SystemCallError
              nil
            end
          end.uniq.reject { |d| d.start_with?("/etc") }
        rescue SystemCallError
          []
        end

        private

        def handled_fs(version)
          all = (1 << 13) - 1
          all |= REFER if version >= 2
          all |= TRUNCATE if version >= 3
          all |= IOCTL_DEV if version >= 5
          all
        end

        def loaders
          Dir.glob(%w[/lib64/ld-linux*.so* /lib/ld-linux*.so* /lib/*/ld-linux*.so* /usr/lib/*/ld-linux*.so*
                      /lib/ld-musl-*.so*]).filter_map do |p|
            File.realpath(p)
          rescue SystemCallError
            nil
          end.uniq
        end

        def libc = @libc ||= Fiddle.dlopen(nil)

        def syscall_fn
          @syscall_fn ||= Fiddle::Function.new(libc["syscall"], [Fiddle::TYPE_LONG] * 5, Fiddle::TYPE_LONG)
        end

        def prctl_fn
          @prctl_fn ||= Fiddle::Function.new(libc["prctl"], [Fiddle::TYPE_INT, Fiddle::TYPE_LONG, Fiddle::TYPE_LONG,
                                                             Fiddle::TYPE_LONG, Fiddle::TYPE_LONG], Fiddle::TYPE_INT)
        end
      end
    end
  end
end
