# frozen_string_literal: true

require "rbconfig"

module YamiMUD
  module Deployment
    # Runs a deployment subprocess (a background worker, a candidate's
    # tests, its boot check, its content check, its offline migration):
    #
    #   - in its own process group, so a timeout or a cancellation kills it
    #     and everything it started (TERM, then KILL), and every process is
    #     reaped;
    #   - with a deadline that holds until the process AND its output pipes
    #     are done: a descendant that keeps stdout or stderr open after the
    #     leader exited is found, killed with its group, and the run is not
    #     a success (leftovers); processes of the group still alive at the
    #     end are killed the same way;
    #   - with bounded output (max_output bytes kept per stream; the rest is
    #     read and dropped, never buffered);
    #   - with a scrubbed environment: only PATH, LANG, LC_*, TZ and what the
    #     caller adds; never a token, a webhook secret or the server's own
    #     variables;
    #   - with resource limits (address space, CPU time, file size, open
    #     files, no core dumps) when asked;
    #   - inside a Landlock jail of its own (jail: {path => :read|:write|
    #     :exec}) according to an isolation policy (see .isolation):
    #       required   no jail possible => the command is refused, not run
    #       automatic  jailed when the kernel can; otherwise run, and the
    #                  result says it was NOT isolated
    #       disabled   never jailed (and reported so)
    #     The jail can also refuse every TCP bind/connect (deny_network,
    #     kernels with Landlock ABI 4+).
    module Sandbox
      ENV_ALLOW = %w[PATH LANG LANGUAGE TZ].freeze
      POLICIES = %w[required automatic disabled].freeze
      DEFAULT_LIMITS = { "memory_mb" => 4096, "cpu_seconds" => 900, "file_mb" => 2048, "open_files" => 1024 }.freeze

      class IsolationUnavailable < Error; end

      Result = Struct.new(:status, :stdout, :stderr, :timed_out, :cancelled, :jailed, :network_denied, :leftovers,
                          :truncated, :isolation, keyword_init: true) do
        def ok? = status&.success? && !timed_out && !cancelled && !leftovers ? true : false
        def output = "#{stdout}\n#{stderr}".strip
      end

      CHILDREN = Set.new # process groups started here and still running

      class << self
        # Called with each new process group's id (a worker records them so
        # whoever kills the worker can kill them too).
        attr_accessor :on_spawn, :on_reap
      end

      module_function

      # A worker being stopped stops what it started.
      def kill_children!
        CHILDREN.to_a.each do |pid|
          Process.kill("KILL", -pid)
        rescue Errno::ESRCH, Errno::EPERM
          nil
        end
      end

      def clean_env(extra = {})
        env = ENV.to_h.select { |k, _| ENV_ALLOW.include?(k) || k.start_with?("LC_") }
        env.merge(extra.transform_keys(&:to_s).transform_values { |v| v&.to_s })
      end

      # What this host can do to contain a candidate, whatever the policy.
      def capabilities
        abi = Security::Landlock.abi
        { "landlock_abi" => abi, "filesystem" => abi.positive?, "network" => abi >= 4, "signals_scoped" => abi >= 6,
          "execution" => abi.positive?, "resource_limits" => Process.respond_to?(:setrlimit),
          "environment_scrubbed" => true, "process_group" => true }
      end

      # The effective isolation for a policy: what will actually be applied,
      # and what is missing. "ok" is false only when the policy is required
      # and the configured isolation can't be established: the filesystem
      # jail, and (1.0.3) the network restriction when it is configured
      # (deployment.validation.network: deny). The candidate must then not
      # run at all; "required" never quietly means "less than configured".
      def isolation(policy = "automatic", deny_network: true)
        policy = policy.to_s
        policy = "automatic" unless POLICIES.include?(policy)
        cap = capabilities
        lim = []
        if policy == "disabled"
          return { "policy" => policy, "level" => "none", "ok" => true, "jail" => false, "network_denied" => false,
                   "capabilities" => cap,
                   "limitations" => ["isolation disabled by configuration (deployment.validation.isolation: disabled): " \
                                     "candidate code runs with this user's full filesystem and network access"] }
        end
        jail = cap["filesystem"]
        lim << "no Landlock on this kernel: candidate code is NOT filesystem-isolated" unless jail
        net = jail && deny_network && cap["network"]
        lim << "network not restricted (Landlock ABI #{cap['landlock_abi']} < 4)" if jail && deny_network && !cap["network"]
        lim << "network allowed by configuration (deployment.validation.network: allow)" unless deny_network
        lim << "signals to other processes not scoped (Landlock ABI < 6)" if jail && !cap["signals_scoped"]
        level = if !jail then "none"
                elsif lim.empty? then "isolated"
                else "partial"
                end
        missing = []
        missing << "filesystem jail" unless jail
        missing << "network restriction" if jail && deny_network && !net
        ok = policy != "required" || missing.empty?
        lim << "required isolation can't be established (missing: #{missing.join(', ')}): candidate code is not run" unless ok
        { "policy" => policy, "level" => level, "ok" => ok, "jail" => jail, "network_denied" => net ? true : false,
          "required_missing" => ok ? [] : missing, "capabilities" => cap, "limitations" => lim }
      end

      def rlimits(limits)
        return {} unless limits

        l = DEFAULT_LIMITS.merge(limits.transform_keys(&:to_s))
        mb = 1_048_576
        out = { rlimit_core: 0 }
        out[:rlimit_as] = l["memory_mb"].to_i * mb if l["memory_mb"].to_i.positive?
        out[:rlimit_cpu] = l["cpu_seconds"].to_i if l["cpu_seconds"].to_i.positive?
        out[:rlimit_fsize] = l["file_mb"].to_i * mb if l["file_mb"].to_i.positive?
        out[:rlimit_nofile] = l["open_files"].to_i if l["open_files"].to_i.positive?
        out
      end

      # argv: [program, *args]. Returns a Result. cancel: a callable polled
      # while waiting (truthy => kill). input: written to stdin.
      # isolation: a hash from .isolation (default: automatic). limits: a
      # resource-limit hash (DEFAULT_LIMITS keys), or nil for none.
      def run(argv, chdir:, timeout:, env: {}, jail: nil, isolation: nil, cancel: nil, input: nil, max_output: 1_000_000,
              limits: nil, pipe_grace: 2.0)
        iso = isolation || (jail ? self.isolation("automatic", deny_network: false) : nil)
        jailed = false
        if jail && iso
          raise IsolationUnavailable, "candidate isolation is required but unavailable: #{iso['limitations'].join('; ')}" unless iso["ok"]

          if iso["jail"]
            argv = jail_argv(jail, argv, deny_network: iso["network_denied"])
            jailed = true
          end
        end
        out_r, out_w = IO.pipe
        err_r, err_w = IO.pipe
        in_r, in_w = IO.pipe
        opts = { chdir: chdir, pgroup: true, unsetenv_others: true, in: in_r, out: out_w, err: err_w, close_others: true }
        opts.merge!(rlimits(limits))
        pid = Security::Guard.privileged { Process.spawn(clean_env(env), *argv, **opts) }
        CHILDREN << pid
        on_spawn&.call(pid)
        [out_w, err_w, in_r].each(&:close)
        begin
          in_w.write(input.to_s) if input
        rescue Errno::EPIPE
          nil
        end
        in_w.close
        out = +""
        err = +""
        truncated = false
        now = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
        deadline = now.() + timeout.to_f
        status = nil
        leader_exited_at = nil
        timed_out = cancelled = leftovers = false
        readers = [out_r, err_r]
        loop do
          ready, = IO.select(readers, nil, nil, 0.1) unless readers.empty?
          Array(ready).each do |io|
            chunk = io.read_nonblock(65_536, exception: false)
            if chunk.nil?
              readers.delete(io)
            elsif chunk != :wait_readable
              buf = io.equal?(out_r) ? out : err
              room = max_output - buf.bytesize
              buf << chunk.byteslice(0, room) if room.positive?
              truncated = true if chunk.bytesize > room
            end
          end
          sleep 0.05 if readers.empty? && status.nil?
          unless status
            status = reap(pid, block: false)
            leader_exited_at = now.() if status
          end
          break if status && readers.empty?

          why = if now.() > deadline then :timeout
                elsif cancel&.call then :cancel
                elsif status && now.() - leader_exited_at > pipe_grace then :pipes
                end
          next unless why

          timed_out = why == :timeout
          cancelled = why == :cancel
          leftovers = true if why == :pipes # descendants kept the output open
          status = kill_group(pid) || status
          readers.each(&:close)
          readers = []
          break
        end
        # Whatever of the group is still alive (a descendant that closed
        # its output and stayed): never reported as finished work.
        if group_alive?(pid)
          leftovers = true
          kill_group(pid)
        end
        Result.new(status: status.is_a?(Process::Status) ? status : nil, stdout: out, stderr: err, timed_out: timed_out,
                   cancelled: cancelled, jailed: jailed, network_denied: jailed && iso && iso["network_denied"] ? true : false,
                   leftovers: leftovers, truncated: truncated, isolation: iso && iso.except("capabilities"))
      ensure
        if pid
          if status.nil? # (only when the loop above was interrupted)
            kill_group(pid)
          end
          CHILDREN.delete(pid)
          on_reap&.call(pid)
        end
        [out_r, err_r, in_w].each { |io| io&.close unless io&.closed? }
      end

      def group_alive?(pgid)
        Process.kill(0, -pgid)
        true
      rescue Errno::ESRCH
        false
      rescue Errno::EPERM
        true
      end

      # TERM the whole group, then KILL whatever is left of it. Returns the
      # leader's status when it was reaped here (it is our child).
      def kill_group(pid, grace: 3)
        status = nil
        begin
          Process.kill("TERM", -pid)
        rescue Errno::ESRCH, Errno::EPERM
          return reap(pid)
        end
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + grace
        while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
          status ||= reap(pid, block: false)
          return status unless group_alive?(pid)

          sleep 0.05
        end
        begin
          Process.kill("KILL", -pid)
        rescue Errno::ESRCH, Errno::EPERM
          nil
        end
        status || reap(pid)
      end

      def reap(pid, block: true)
        Process.wait2(pid, block ? 0 : Process::WNOHANG)&.last
      rescue Errno::ECHILD
        nil
      end

      # Wraps argv in a small Ruby program that applies the jail, then
      # execs the real command (the restriction survives exec).
      def jail_argv(jail, argv, deny_network: false)
        rules = base_rules.merge(jail.to_h { |p, k| [File.expand_path(p), k.to_sym] })
        prog = <<~RUBY
          require "json"
          $LOAD_PATH.unshift(#{File.join(YamiMUD::ROOT, 'lib').inspect})
          require "yamimud/version"
          module YamiMUD; class Error < StandardError; end; end
          require "fiddle"
          require "yamimud/security/landlock"
          rules = JSON.parse(#{JSON.generate(rules).inspect}).transform_values(&:to_sym)
          YamiMUD::Security::Landlock.restrict!(rules, deny_network: #{deny_network ? 'true' : 'false'})
          exec(*JSON.parse(#{JSON.generate(argv).inspect}))
        RUBY
        [RbConfig.ruby, "--disable-gems", "-e", prog]
      end

      def base_rules
        r = {}
        [RbConfig::CONFIG["prefix"], RbConfig::CONFIG["rubylibdir"], *Gem.path, Gem.dir].compact.each { |p| r[File.expand_path(p)] = :read }
        %w[/lib /lib64 /usr/lib /usr/lib64 /usr/local/lib /usr/share/zoneinfo /etc/ssl /etc/localtime /etc/nsswitch.conf
           /etc/hosts /etc/resolv.conf /etc/passwd /etc/group].each { |p| r[p] = :read if File.exist?(p) }
        r[File.join(YamiMUD::ROOT, "lib")] = :read
        r[RbConfig.ruby] = :exec
        r[File.realpath(RbConfig.ruby)] = :exec
        Security::Landlock.send(:loaders).each { |l| r[l] = :exec }
        r["/dev/null"] = :rw_file
        %w[/dev/urandom /dev/random].each { |d| r[d] = :read }
        r["/proc/self"] = :read
        r
      end
    end
  end
end
