# frozen_string_literal: true

module YamiMUD
  module Security
    # Runs password hashing off the game loop.
    #
    # OpenSSL's KDFs hold Ruby's global VM lock, so a thread pool would still
    # freeze every player during a login. Instead a few worker *processes*
    # are forked at boot (before listeners or data files are opened); one
    # feeder thread per worker sends a JSON request down a pipe and waits for
    # the answer (pipe I/O releases the lock), then posts the result back to
    # the game loop via Completions.
    #
    # A crashed worker is replaced and the request retried once.
    #
    # Backends (`security.hash_backend`):
    #   fork   - worker processes (Linux, macOS, BSD)
    #   ractor - one Ractor per request; Ractors run in parallel without the
    #            global lock (used automatically where fork is unavailable,
    #            e.g. Windows)
    #   inline - on the game loop (only for tests or size 0)
    #   auto   - fork if available, else ractor
    class HashPool
      Worker = Struct.new(:pid, :to_child, :from_child)

      STOP_WAIT = 5    # seconds a worker's thread is waited for at a stop
      KILL_AFTER = 50  # looks (a second) before a worker that ignores TERM is killed

      attr_reader :size

      # Live worker processes (for diagnostics and tests).
      def workers = @lock.synchronize { @workers.dup }

      attr_reader :backend

      def initialize(size:, completions:, metrics: Metrics.new, backend: :auto)
        @size = size.to_i
        @backend = resolve_backend(backend.to_sym)
        @size = 0 if @backend == :inline
        @completions = completions
        @metrics = metrics
        @jobs = Queue.new
        @threads = []
        @stopping = false
        @depth = 0
        @lock = Mutex.new
        @workers = []
      end

      def start
        @size.times do |i|
          worker = @backend == :fork ? spawn_worker : nil
          t = Thread.new { @backend == :fork ? feed(worker) : feed_ractor }
          t.name = "yamimud-hash-#{i}"
          t.report_on_exception = false
          @threads << t
        end
        self
      end

      def queue_depth = @lock.synchronize { @depth }

      def hash(password, policy, &callback)
        submit({ "op" => "hash", "password" => password.to_s, "policy" => policy.to_h }, callback)
      end

      def verify(password, stored, &callback)
        submit({ "op" => "verify", "password" => password.to_s, "stored" => stored.to_s }, callback)
      end

      def stop
        @stopping = true
        @size.times { @jobs << :stop }
        @threads.each { |t| t.join(STOP_WAIT) }
      end

      # The work itself (also used by workers and the inline path).
      def self.perform(req)
        case req["op"]
        when "hash"
          pol = Password::Policy.new(**req["policy"].transform_keys(&:to_sym))
          Password.create_with(pol, req["password"])
        when "verify" then Password.verify(req["password"], req["stored"])
        end
      end

      private

      def resolve_backend(choice)
        fork_ok = Process.respond_to?(:fork) && RUBY_PLATFORM !~ /mswin|mingw|java/
        case choice
        when :fork then fork_ok ? :fork : :ractor
        when :ractor, :inline then choice
        else fork_ok ? :fork : :ractor
        end
      end

      def feed_ractor
        Warning[:experimental] = false
        loop do
          job = @jobs.pop
          break if job == :stop

          req, callback, queued = job
          result = begin
            Ractor.new(req) { |r| HashPool.perform(r) }.take
          rescue StandardError, Ractor::RemoteError => e
            Log.warn("ractor hash failed (#{e.class}); hashing inline")
            HashPool.perform(req)
          end
          @metrics.observe("auth.hash_ms", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - queued) * 1000.0)
          @lock.synchronize { @depth -= 1 }
          @completions.push(callback, result)
        end
      end

      def submit(req, callback)
        if @size.zero?
          result = @metrics.time("auth.hash_ms") { HashPool.perform(req) }
          callback&.call(result)
          return
        end
        @lock.synchronize { @depth += 1 }
        @jobs << [req, callback, Process.clock_gettime(Process::CLOCK_MONOTONIC)]
      end

      def feed(worker)
        loop do
          job = @jobs.pop
          break if job == :stop

          req, callback, queued = job
          result = nil
          2.times do
            result = ask(worker, req)
            break unless result == :dead

            worker = respawn(worker)
          end
          result = HashPool.perform(req) if result == :dead # last resort: inline
          @metrics.observe("auth.hash_ms", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - queued) * 1000.0)
          @lock.synchronize { @depth -= 1 }
          @completions.push(callback, result)
        end
        shutdown_worker(worker)
      end

      def ask(worker, req)
        Faults.check!(:hash_worker, op: req["op"])
        worker.to_child.puts(JSON.generate(req))
        line = worker.from_child.gets
        return :dead unless line

        JSON.parse(line)["result"]
      rescue SystemCallError, IOError, JSON::ParserError
        :dead
      end

      # (1.0.34) In a worker: closes every socket it was forked with. After a
      # copyover the players' connections and the listening ports are open
      # from the start, and a worker's copy would keep them so. A worker
      # talks through pipes only. (Beyond FD_SCAN open files the end of the
      # connection still comes from Connection#close.)
      FD_SCAN = 4096
      def drop_sockets!
        # by number: the sandbox (Landlock) keeps /proc/self/fd from a worker
        (3...FD_SCAN).each do |n|
          io = IO.for_fd(n, autoclose: false)
          next unless io.stat.socket?

          io.autoclose = true # (else close leaves the descriptor open)
          io.close
        rescue SystemCallError, ArgumentError, IOError
          next # (not open any more, or Ruby's own)
        end
      end

      def spawn_worker
        req_r, req_w = IO.pipe
        res_r, res_w = IO.pipe
        pid = fork do
          begin
            req_w.close
            res_r.close
            drop_sockets!
            Signal.trap("INT", "IGNORE")
            Signal.trap("TERM", "DEFAULT")
            $0 = "yamimud-hash-worker"
            while (line = req_r.gets)
              result = begin
                HashPool.perform(JSON.parse(line))
              rescue StandardError
                nil
              end
              res_w.puts(JSON.generate({ "result" => result }))
              res_w.flush
            end
          ensure
            exit!(0) # never run the parent's at_exit handlers
          end
        end
        req_r.close
        res_w.close
        worker = Worker.new(pid, req_w, res_r)
        @lock.synchronize { @workers << worker }
        worker
      end

      def respawn(worker)
        Log.warn("password hash worker #{worker.pid} died; restarting")
        @metrics.increment("auth.worker_restarts")
        shutdown_worker(worker)
        spawn_worker
      end

      def shutdown_worker(worker)
        @lock.synchronize { @workers.delete(worker) }
        [worker.to_child, worker.from_child].each do |io|
          io.close
        rescue IOError
          nil
        end
        Process.kill("TERM", worker.pid)
        # (1.0.32) one that was only just started, on a busy machine, may not
        # act on it in time: a copyover must not leave it behind
        until Process.wait(worker.pid, Process::WNOHANG)
          Process.kill("KILL", worker.pid) if (waited = waited.to_i + 1) == KILL_AFTER
          sleep 0.02
        end
      rescue SystemCallError
        nil
      end
    end
  end
end
