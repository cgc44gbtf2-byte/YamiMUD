# frozen_string_literal: true

require_relative "../test_helper"

class TestHardeningSecurity < Minitest::Test
  include YamiMUD

  def teardown
    Faults.clear!
    Security::Guard.uninstall
    super
  end

  # -- passwords ----------------------------------------------------------

  def test_scrypt_and_legacy_pbkdf2
    policy = Password::Policy.new(algorithm: "scrypt", scrypt_n: 1024, scrypt_r: 8, scrypt_p: 1, pbkdf2_iterations: 1000)
    h = Password.create_with(policy, "hunter22")
    assert h.start_with?("scrypt$1024$8$1$")
    assert Password.verify("hunter22", h)
    refute Password.verify("hunter23", h)
    legacy = Password.create("hunter22", iterations: 1000)
    assert Password.verify("hunter22", legacy)
    assert Password.needs_rehash?(legacy, policy), "pbkdf2 upgraded to scrypt"
    refute Password.needs_rehash?(h, policy)
    assert Password.needs_rehash?(h, policy.dup.tap { |p| p.scrypt_n = 2048 })
    refute Password.verify("x", "scrypt$#{2**24}$8$1$AAAA$AAAA"), "absurd stored cost refused"
    refute Password.verify("x" * 300, h), "over-long passwords rejected"
  end

  def test_hash_pool_runs_in_worker_processes_and_survives_worker_death
    completions = Completions.new
    pool = Security::HashPool.new(size: 1, completions: completions).start
    policy = Password::Policy.new(algorithm: "scrypt", scrypt_n: 1024, scrypt_r: 8, scrypt_p: 1, pbkdf2_iterations: 1000)
    digest = nil
    pool.hash("pw123456", policy) { |d| digest = d }
    wait_for(completions) { digest }
    assert Password.verify("pw123456", digest)

    old_pid = pool.workers.first.pid
    Process.kill("KILL", old_pid)
    ok = nil
    pool.verify("pw123456", digest) { |r| ok = r }
    wait_for(completions) { !ok.nil? }
    assert_equal true, ok
    refute_equal old_pid, pool.workers.first.pid, "worker replaced"
  ensure
    pool&.stop
  end

  # Copyover stops the hash workers before exec (left running they became
  # zombies or orphans each time); if the exec fails, a new pool takes over.
  def test_copyover_stops_hash_workers_and_a_failed_exec_restarts_them
    root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)
    engine = Engine.new(build_config(root, { "security" => { "hash_workers" => 2, "hash_backend" => "fork" } })).boot!
    old = engine.hash_pool.workers.map(&:pid)
    assert_equal 2, old.size
    engine.prepare_for_exec
    old.each do |pid|
      # Already waited for by the pool: not our child any more (no zombie).
      assert_raises(Errno::ECHILD, "worker #{pid} stopped and reaped") { Process.waitpid(pid, Process::WNOHANG) }
    end
    engine.after_failed_exec # exec failed: the server goes on
    fresh = engine.hash_pool.workers.map(&:pid)
    assert_equal 2, fresh.size
    assert_empty fresh & old
    policy = Password::Policy.new(algorithm: "scrypt", scrypt_n: 1024, scrypt_r: 8, scrypt_p: 1, pbkdf2_iterations: 1000)
    digest = nil
    engine.hash_pool.hash("pw123456", policy) { |d| digest = d }
    wait_for(engine.completions) { digest }
    assert Password.verify("pw123456", digest), "logins still work"
  ensure
    engine&.shutdown!
  end

  # (1.0.32) One that doesn't act on TERM (only just started, on a busy
  # machine) is killed and waited for, never left behind.
  def test_a_worker_that_ignores_term_is_still_reaped
    pool = Security::HashPool.new(size: 1, completions: Completions.new)
    ready_r, ready_w = IO.pipe
    pid = fork do
      Signal.trap("TERM", "IGNORE")
      ready_w.write("x")
      sleep 60
      exit!(0)
    end
    ready_r.read(1)
    ends = IO.pipe
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    pool.send(:shutdown_worker, Security::HashPool::Worker.new(pid, ends[1], ends[0]))
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - t, :<, 5
    assert_raises(Errno::ECHILD) { Process.waitpid(pid, Process::WNOHANG) }
  end

  def wait_for(completions, timeout = 10)
    deadline = Time.now + timeout
    until yield
      raise "timeout" if Time.now > deadline

      completions.io.wait_readable(0.1)
      completions.drain
    end
  end

  # -- rate limiting --------------------------------------------------------

  def test_rate_limiter
    now = 0.0
    rl = Security::RateLimiter.new(clock: -> { now }, connections_per_minute: 3, ip_failures: 4, account_failures: 2,
                                   account_lock_base: 10)
    3.times { assert rl.allow_connection?("1.1.1.1") }
    refute rl.allow_connection?("1.1.1.1")
    assert rl.allow_connection?("2.2.2.2")
    now += 61
    assert rl.allow_connection?("1.1.1.1")

    rl.login_failed(ip: "1.1.1.1", account: "Alice")
    assert_nil rl.login_blocked(ip: "1.1.1.1", account: "alice")
    rl.login_failed(ip: "3.3.3.3", account: "Alice")
    assert_equal 10, rl.login_blocked(ip: "9.9.9.9", account: "alice"), "account locked from any address"
    now += 11
    assert_nil rl.login_blocked(ip: "9.9.9.9", account: "alice")
    rl.login_failed(ip: "3.3.3.3", account: "Alice")
    assert_equal 20, rl.login_blocked(ip: "9.9.9.9", account: "alice"), "exponential back-off"
    rl.login_succeeded(ip: "9.9.9.9", account: "alice")
    assert_nil rl.login_blocked(ip: "9.9.9.9", account: "alice")

    4.times { |i| rl.login_failed(ip: "5.5.5.5", account: "user#{i}") }
    assert rl.login_blocked(ip: "5.5.5.5", account: "someone_else"), "IP blocked after spraying accounts"
  end

  # -- bootstrap -------------------------------------------------------------

  def test_bootstrap_token_lifecycle
    dir = tmpdir
    store = Store.new(dir, fsync: false)
    b = Security::Bootstrap.new(store: store, data_dir: dir)
    token = b.ensure_token!
    assert_equal 24, token.size
    assert_nil b.ensure_token!, "an active token is reused, not replaced"
    assert_equal 0o600, File.stat(b.token_path).mode & 0o777
    refute_includes File.read(File.join(dir, "bootstrap.json")), token, "only the hash is stored"
    refute b.valid?("wrong")
    assert b.valid?(" #{token} ")
    b.consume!
    refute b.valid?(token)
    refute File.exist?(b.token_path)
  end

  def test_dev_owner_shortcut_requires_loopback
    assert_raises(ConfigError) do
      Config.load(nil, overrides: { "security" => { "dev_first_account_owner" => true }, "network" => { "host" => "0.0.0.0" } })
    end
    assert Config.load(nil, overrides: { "security" => { "dev_first_account_owner" => true }, "network" => { "host" => "127.0.0.1" } })
    root = tmpdir
    mgr = AccountManager.new(store: Store.new(root), config: Config.load(nil, root: root, overrides: { "security" => { "scrypt_n" => 1024 } }))
    assert_equal "player", mgr.create("First", "secret123").role, "no automatic owner by default"
  end

  # -- script safeguards -----------------------------------------------------

  def test_watchdog_interrupts_runaway_code_that_rescues_everything
    w = Security::Watchdog.new(target: Thread.current, limit: 0.3, stall_warning: 100).start
    Security::Guard.install(w)
    t0 = Time.now
    assert_raises(ScriptTimeout) do
      Security::Guard.section("runaway") do
        loop do
          begin
            1 + 1
          rescue => e # rubocop:disable Style/RescueStandardError
            e # a script's own rescue cannot swallow the timeout
          end
        end
      end
    end
    assert_operator Time.now - t0, :<, 3
    Security::Guard.section("quick") { :fine } # still usable afterwards
  ensure
    w&.stop
  end

  def test_event_recursion_is_bounded
    bus = EventBus.new
    depth = 0
    bus.subscribe(:ping) do
      depth += 1
      bus.publish(:ping)
    end
    bus.publish(:ping)
    assert_equal EventBus::MAX_REENTRY, depth
    assert_operator bus.suppressed_count, :>=, 1
  end

  def test_failing_handler_is_disabled_and_exit_is_contained
    bus = EventBus.new
    calls = 0
    bus.subscribe(:tick) { exit 1 }
    bus.subscribe(:tick) { calls += 1 }
    (EventBus::BREAKER + 3).times { bus.publish(:tick) }
    assert_equal EventBus::BREAKER + 3, calls
    assert_equal 1, bus.subscribers(:tick).size, "the broken handler was unsubscribed"
  end

  def test_scheduler_contains_exit_and_timeout
    s = Scheduler.new
    s.after(0) { exit 1 }
    s.after(0) { raise ScriptTimeout, "slow" }
    ran = false
    s.after(0) { ran = true }
    s.run_due
    assert ran
  end

  def test_metrics
    m = Metrics.new(reservoir: 100)
    (1..100).each { |i| m.observe("lat", i) }
    m.increment("c", 2)
    m.gauge("g") { 7 }
    m.gauge("bad") { raise "x" }
    snap = m.snapshot
    assert_equal 50, snap["latency_ms"]["lat"]["p50"]
    assert_equal 99, snap["latency_ms"]["lat"]["p99"]
    assert_equal 2, snap["counters"]["c"]
    assert_equal 7, snap["gauges"]["g"]
    assert_match(/error/, snap["gauges"]["bad"])
    assert_kind_of Integer, Metrics.rss_kb
  end
end
