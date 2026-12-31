# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../deployment_support"

# Background deployment work and the sandbox (docs/DEPLOYMENT.md): fetch and
# validation run in worker processes while the game loop keeps its pace;
# cancellation and timeouts stop the whole process tree; the Landlock rules
# keep a sandboxed server out of releases/, `current` and the supervisor's
# records while it can still write its own deployment state.
class TestDeploymentAsync < Minitest::Test
  include DeploymentSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def boot(extra = {})
    @cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root, extra))
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
  end

  def teardown
    @engine&.shutdown!
    super
  end

  # Runs the loop's own machinery (scheduler, completions) until block is
  # true, returning the worst gap between two 50 ms ticks. (1.0.38: without
  # the garbage collector's time: in a process that has run the whole suite
  # it sweeps what a thousand other tests left, for seconds on a slow
  # machine, and it is the workers' doing that is measured here.)
  def loop_until(timeout: 240)
    gaps = []
    last = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    swept = GC.stat(:time)
    task = @engine.scheduler.every(0.05, name: "probe") do
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      gaps << now - last - ((GC.stat(:time) - swept) / 1000.0)
      swept = GC.stat(:time)
      last = now
    end
    deadline = Time.now + timeout
    until yield
      flunk "timed out" if Time.now > deadline
      @engine.completions.drain
      @engine.scheduler.run_due
      sleep 0.01
    end
    task.cancel!
    gaps.max || 0
  end

  def candidate_procs(marker)
    Dir.glob("/proc/[0-9]*/cmdline").filter_map do |f|
      File.read(f).include?(marker) ? f[%r{/proc/(\d+)/}, 1].to_i : nil
    rescue SystemCallError
      nil
    end - [Process.pid]
  end

  def test_fetch_and_validation_run_in_workers_while_the_loop_keeps_pace
    boot
    src = build_release(File.join(@root, "src"), edit: { "content/example/big.bin" => Random.bytes(24 * 1024 * 1024) })
    tar = File.join(@dep.layout.inbox_dir, "v1.0.1.tar.gz")
    File.binwrite(tar, tar_dir(src))
    told = []
    @engine.define_singleton_method(:alert_staff) { |m| told << m }
    op = @dep.fetch_async(local_source: "v1.0.1.tar.gz", ref: "v1.0.1", by: "auto-test")
    assert_equal "fetch", op["kind"]
    worst = loop_until { @dep.operation(op["id"])["state"] == "done" && !@dep.operations.busy? }
    assert_operator worst, :<, 0.5, "the loop kept ticking while the worker downloaded, extracted and hashed (worst gap #{worst.round(3)}s)"
    done = @dep.operation(op["id"])
    assert_equal "v1.0.1", done.dig("result", "release_id")
    assert(done["progress"].any? { |p| p["message"].include?("hashing") }, "progress is reported")
    v = @dep.validate_async(release_id: "v1.0.1", by: "auto-test")
    worst = loop_until { !@dep.operations.busy? }
    assert_operator worst, :<, 0.5, "and while it validated (worst gap #{worst.round(3)}s)"
    assert @dep.operation(v["id"]).dig("result", "ok"), @dep.operation(v["id"]).inspect
    assert @dep.pipeline.validation_for("v1.0.1")["ok"], "the worker's result is what apply reads"
    err = assert_raises(YamiMUD::ValidationError) { @dep.fetch_async(local_source: "/etc/passwd", by: "x") }
    assert_match(/must be placed in/, err.message)
  end

  def test_cancellation_and_timeouts_stop_the_whole_process_tree
    boot("deployment" => { "test_timeout" => 5 })
    marker = "sleepy-#{SecureRandom.hex(4)}"
    sleepy = "require 'minitest/autorun'\nrequire 'rbconfig'\nclass TestSleepy < Minitest::Test\n  " \
             "def test_sleep = system(RbConfig.ruby, '-e', 'sleep 60', '#{marker}')\nend\n"
    id = @dep.fetch(local_source: build_release(File.join(@root, "s"), tests: { "test/unit/test_deploy_smoke.rb" => sleepy }), ref: "s", by: "a")["release_id"]
    op = @dep.validate_async(release_id: id, by: "a")
    loop_until(timeout: 120) { candidate_procs(marker).any? } # (the snapshot is taken by the writer first)
    refute_empty candidate_procs(marker), "the candidate's test is running"
    @dep.cancel_operation(op["id"], by: "a")
    loop_until(timeout: 30) { !@dep.operations.busy? }
    assert_equal "failed", @dep.operation(op["id"])["state"]
    assert_match(/cancelled/, @dep.operation(op["id"])["error"])
    sleep 0.5
    assert_empty candidate_procs(marker), "cancelling stopped the worker and everything it started"
    # a test that runs past deployment.test_timeout is killed with its group
    res = @dep.validate(release_id: id, by: "a")
    refute res["ok"]
    assert_match(/timed out after 5s \(killed with their process group\)/, res["checks"].find { |c| c["name"] == "automated_tests" }["detail"])
    assert_empty candidate_procs(marker)
  end

  # (1.0.20) A worker that dies says why: the error line, not only the end
  # of its backtrace.
  def test_a_dead_worker_reports_its_error
    boot
    ops = @dep.instance_variable_get(:@operations)
    FileUtils.mkdir_p(ops.layout.ops_dir)
    File.write(File.join(ops.layout.ops_dir, "op-x.err"), <<~ERR)
      /r/lib/ruby/3.3.0/resolv.rb:970:in `initialize': Permission denied @ rb_sysopen - /etc/resolv.conf (Errno::EACCES)
              from /r/lib/ruby/3.3.0/resolv.rb:970:in `open'
              from /r/lib/ruby/3.3.0/net/http.rb:25:in `<top (required)>'
              from /root/YamiMUD/bin/yamimud-deploy-worker:10:in `<main>'
    ERR
    tail = ops.send(:err_tail, "op-x")
    assert_match(%r{Permission denied @ rb_sysopen - /etc/resolv.conf \(Errno::EACCES\)}, tail)
    refute_match(/yamimud-deploy-worker:10/, tail, "not the backtrace's end")
  end

  # (1.0.20) Under the sandbox a worker can start and look names up: the
  # resolver's and TLS's files are allowed where they really are (a link
  # into /run or /usr/share: only that file, nothing beside it).
  def test_landlock_lets_a_worker_resolve_names_and_load
    skip "Landlock is not available on this kernel" unless YamiMUD::Security::Landlock.available?

    cfg_file = File.join(@root, "config.yml")
    File.write(cfg_file, YAML.dump(deployment_config(@root, "security" => { "landlock" => "on" })))
    outside = Dir.mktmpdir("ll-outside")
    File.write(File.join(outside, "stub-resolv.conf"), "nameserver 127.0.0.53\n")
    File.write(File.join(outside, "secret"), "no")
    link = File.join(@root, "resolv.conf")
    File.symlink(File.join(outside, "stub-resolv.conf"), link)
    probe = <<~RUBY
      $LOAD_PATH.unshift(#{File.join(YamiMUD::ROOT, 'lib').inspect})
      require "yamimud"
      cfg = YamiMUD::Config.load(#{cfg_file.inspect}, root: #{@root.inspect})
      L = YamiMUD::Security::Landlock
      L.restrict!(L.rules_for(cfg, extra_read: [#{link.inspect}]))
      try = lambda do |&b|
        r = b.call
        r.is_a?(String) ? r : "ok"
      rescue Exception => e # rubocop:disable Lint/RescueException
        e.class.name
      end
      out = {
        "through_link" => try.() { File.read(#{link.inspect}).strip },
        "beside_target" => try.() { File.read(#{File.join(outside, 'secret').inspect}) },
        "resolver" => try.() { require "resolv"; Resolv::DNS::Config.default_config_hash; "ok" },
        "net_http" => try.() { require "net/http"; "ok" },
        "certs" => try.() { OpenSSL::X509::Store.new.tap(&:set_default_paths); "ok" },
        # what the deployment worker does first, in a process that inherits the sandbox
        "worker_start" => try.() do
          o, e, st = Open3.capture3({ "PATH" => ENV["PATH"].to_s }, RbConfig.ruby, "-I", #{File.join(YamiMUD::ROOT, 'lib').inspect},
                                    "-e", 'require "yamimud"; print "ok"', unsetenv_others: true)
          st.success? ? o : e.lines.first.to_s.strip
        end
      }
      puts JSON.generate(out)
    RUBY
    out, err, st = Open3.capture3(RbConfig.ruby, "-ropen3", "-e", probe)
    assert st.success?, err
    res = JSON.parse(out.lines.last)
    assert_equal "nameserver 127.0.0.53", res["through_link"], "a named file is read through its link"
    assert_equal "Errno::EACCES", res["beside_target"], "and nothing else beside its target"
    assert_equal "ok", res["resolver"]
    assert_equal "ok", res["net_http"]
    assert_equal "ok", res["certs"]
    assert_equal "ok", res["worker_start"], "a worker starts under the inherited sandbox"
    assert_includes YamiMUD::Security::Landlock.network_files, "/etc/resolv.conf" if File.exist?("/etc/resolv.conf")
  ensure
    FileUtils.rm_rf(outside) if outside
  end

  def test_landlock_keeps_a_sandboxed_server_out_of_releases_and_current
    skip "Landlock is not available on this kernel" unless YamiMUD::Security::Landlock.available?

    cfg_file = File.join(@root, "config.yml")
    File.write(cfg_file, YAML.dump(deployment_config(@root, "security" => { "landlock" => "on" })))
    cfg = YamiMUD::Config.load(cfg_file, root: @root)
    layout = YamiMUD::Deployment::Layout.new(cfg)
    layout.ensure_directories!
    FileUtils.mkdir_p(File.join(layout.releases_dir, "r1"))
    File.symlink(File.join(layout.releases_dir, "r1"), layout.current_link)
    probe = <<~RUBY
      $LOAD_PATH.unshift(#{File.join(YamiMUD::ROOT, 'lib').inspect})
      require "yamimud"
      cfg = YamiMUD::Config.load(#{cfg_file.inspect}, root: #{@root.inspect})
      YamiMUD::Security::Landlock.restrict!(YamiMUD::Security::Landlock.rules_for(cfg))
      layout = YamiMUD::Deployment::Layout.new(cfg)
      try = lambda do |&b|
        b.call
        "ok"
      rescue StandardError => e
        e.class.name
      end
      out = {
        "write_release" => try.() { File.write(File.join(layout.releases_dir, "r1", "x"), "x") },
        "new_release" => try.() { Dir.mkdir(File.join(layout.releases_dir, "r2")) },
        "move_current" => try.() { File.symlink(layout.releases_dir, File.join(File.dirname(layout.current_link), ".current.tmp")) },
        "supervisor_state" => try.() { File.write(layout.last_known_good_path, "{}") },
        "engine_state" => try.() { File.write(File.join(layout.engine_dir, "probe"), "x") },
        "request" => try.() { YamiMUD::Deployment::Activator.write_request!(layout, kind: "activate", deployment: "d", release_id: "r1", digest: "x") },
        "read_release" => try.() { Dir.children(layout.releases_dir) },
        "data" => try.() { File.write(File.join(cfg.path_for("storage.data_dir"), "probe"), "x") }
      }
      puts JSON.generate(out)
    RUBY
    out, err, st = Open3.capture3(RbConfig.ruby, "-e", probe)
    assert st.success?, err
    res = JSON.parse(out.lines.last)
    assert_equal "Errno::EACCES", res["write_release"], "a release tree can't be changed by the server"
    assert_equal "Errno::EACCES", res["new_release"]
    assert_equal "Errno::EACCES", res["move_current"], "the server can't move `current`"
    assert_equal "Errno::EACCES", res["supervisor_state"], "nor forge the last known good release"
    assert_equal "ok", res["engine_state"]
    assert_equal "ok", res["request"], "it can ask the supervisor to activate"
    assert_equal "ok", res["read_release"]
    assert_equal "ok", res["data"]
    refute(File.exist?(File.join(layout.releases_dir, "r1", "x")))
  end
end
