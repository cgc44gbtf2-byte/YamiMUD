# frozen_string_literal: true

require "rbconfig"

module YamiMUD
  module Deployment
    # Runs a deployment subprocess (a background worker, a candidate's
    # tests, its boot check, its content check, its offline migration):
    #
    #   - in its own process group, so a timeout or a cancellation kills it
    #     and everything it started (TERM, then KILL);
    #   - with a scrubbed environment: only PATH, LANG, LC_*, TZ and what the
    #     caller adds; never a token, a webhook secret or the server's own
    #     variables;
    #   - optionally inside a Landlock jail of its own (jail: {path =>
    #     :read|:write|:exec}) when the kernel supports it, so candidate code
    #     can read only its scratch copy and write only there.
    module Sandbox
      ENV_ALLOW = %w[PATH LANG LANGUAGE TZ].freeze
      Result = Struct.new(:status, :stdout, :stderr, :timed_out, :cancelled, :jailed, keyword_init: true) do
        def ok? = status&.success? && !timed_out && !cancelled
        def output = "#{stdout}\n#{stderr}".strip
      end

      CHILDREN = Set.new # process groups started here and still running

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

      # argv: [program, *args]. Returns a Result. cancel: a callable polled
      # while waiting (truthy => kill). input: written to stdin.
      def run(argv, chdir:, timeout:, env: {}, jail: nil, cancel: nil, input: nil, max_output: 1_000_000)
        argv = jail_argv(jail, argv) if jail && Security::Landlock.available?
        out_r, out_w = IO.pipe
        err_r, err_w = IO.pipe
        in_r, in_w = IO.pipe
        pid = Security::Guard.privileged do
          Process.spawn(clean_env(env), *argv, chdir: chdir, pgroup: true, unsetenv_others: true,
                                                in: in_r, out: out_w, err: err_w, close_others: true)
        end
        CHILDREN << pid
        [out_w, err_w, in_r].each(&:close)
        begin
          in_w.write(input.to_s) if input
        rescue Errno::EPIPE
          nil
        end
        in_w.close
        out = +""
        err = +""
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout.to_f
        status = nil
        timed_out = cancelled = false
        readers = [out_r, err_r]
        until readers.empty? && status
          ready, = IO.select(readers, nil, nil, 0.1)
          Array(ready).each do |io|
            chunk = io.read_nonblock(65_536, exception: false)
            if chunk.nil?
              readers.delete(io)
            elsif chunk != :wait_readable
              buf = io.equal?(out_r) ? out : err
              buf << chunk if buf.bytesize < max_output
            end
          end
          status ||= Process.wait2(pid, Process::WNOHANG)&.last
          next if status

          if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            timed_out = true
          elsif cancel&.call
            cancelled = true
          else
            next
          end
          status = kill_group(pid) || :killed
          readers.each(&:close)
          readers = []
        end
        Result.new(status: status.is_a?(Process::Status) ? status : nil, stdout: out, stderr: err, timed_out: timed_out, cancelled: cancelled,
                   jailed: jail && Security::Landlock.available? ? true : false)
      ensure
        CHILDREN.delete(pid) if pid
        [out_r, err_r, in_w].each { |io| io&.close unless io&.closed? }
        kill_group(pid) if pid && status.nil? # (only when the loop above was interrupted)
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
          begin
            Process.kill(0, -pid)
          rescue Errno::ESRCH
            return status
          end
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
      def jail_argv(jail, argv)
        rules = base_rules.merge(jail.to_h { |p, k| [File.expand_path(p), k.to_sym] })
        prog = <<~RUBY
          require "json"
          $LOAD_PATH.unshift(#{File.join(YamiMUD::ROOT, 'lib').inspect})
          require "yamimud/version"
          module YamiMUD; class Error < StandardError; end; end
          require "fiddle"
          require "yamimud/security/landlock"
          rules = JSON.parse(#{JSON.generate(rules).inspect}).transform_values(&:to_sym)
          YamiMUD::Security::Landlock.restrict!(rules)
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
