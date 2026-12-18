# frozen_string_literal: true

require_relative "support"
require "rbconfig"
require "timeout"
require "rubygems/package"
require "zlib"
require "stringio"

require_relative "../deployment_support"

class TestDeploymentWorkflow < Minitest::Test
  include SwallowedErrors::Checks
  include DeploymentSupport

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def test_admin_commands_permissions_schedule_and_studio_endpoints
    cfg = YamiMUD::Config.load(nil, root: @root, overrides: {
                                 "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall" },
                                 "network" => { "host" => "127.0.0.1", "port" => 0 },
                                 "logging" => { "enabled" => false },
                                 "security" => { "landlock" => "off", "hash_workers" => 0 },
                                 "storage" => { "fsync" => false },
                                 "studio" => { "enabled" => true, "port" => 0 },
                                 "deployment" => {
                                   "enabled" => true,
                                   "repository" => "acme/YamiMUD",
                                   "branch" => "main",
                                   "require_tests" => true,
                                   "test_files" => ["test/unit/test_deploy_smoke.rb"],
                                   "min_disk_mb" => 1,
                                   "base_dir" => @root
                                 }
                               })
    engine = YamiMUD::Engine.new(cfg).boot!
    begin
      pat = engine.accounts.create("Pat", "secret123", role: "player")
      bob = engine.accounts.create("Bob", "secret123", role: "builder")
      ada = engine.accounts.create("Ada", "secret123", role: "admin")

      # Players and builders cannot access `update`
      assert_nil engine.commands.lookup("update", pat.role)
      assert_nil engine.commands.lookup("update", bob.role)
      assert_equal "update", engine.commands.lookup("update", ada.role)&.name

      # GitHub double on engine.deployment (operations then run in a thread:
      # a worker process can't see the double)
      src = build_release(File.join(@root, "src"), version: "1.0.99")
      tar = tar_dir(src, wrapper: "acme-YamiMUD-abc1234")
      transport = github_transport(tarball: tar, tag: "v1.0.99", commit: "abc1234#{'0' * 33}")
      engine.deployment.instance_variable_set(:@client, YamiMUD::Deployment::GitHubClient.new(cfg, layout: engine.deployment.layout, transport: transport))

      run_cmd = lambda do |line|
        verb, args = line.split(" ", 2)
        cmd = engine.commands.lookup(verb, ada.role)
        out = []
        sess = Struct.new(:account, :lines) do
          def send_line(l) = lines << YamiMUD::ANSI.strip(l.to_s)
          def character = nil
          def gmcp(*) = nil
        end.new(ada, out)
        actor = YamiMUD::Character.new(id: "c-ada", name: "Ada", account_name: "ada")
        ctx = YamiMUD::Commands::Context.new(engine: engine, session: sess, actor: actor, command: cmd, verb: verb, args: args.to_s)
        cmd.handler.call(ctx)
        out.join("\n")
      end
      op_result = lambda do |out|
        id = out[/operation (op-[0-9a-f]+)/, 1] or flunk("no operation started: #{out}")
        wait_ops(engine)
        engine.deployment.operation(id)
      end

      assert op_result.(run_cmd.call("update check")).dig("result", "update_available")
      assert_match(/Deployment Status/, run_cmd.call("update status"))
      assert_equal "v1.0.99", op_result.(run_cmd.call("update versions")).dig("result", "versions", 0, "tag")
      assert_match(/Release v1\.0\.99 notes/, op_result.(run_cmd.call("update changes")).dig("result", "notes"))
      fetched = op_result.(run_cmd.call("update fetch"))
      assert_equal "done", fetched["state"], fetched.inspect
      assert_equal "v1.0.99", fetched.dig("result", "release_id")
      assert_match(/fetch\s+done/, run_cmd.call("update ops"))
      v = op_result.(run_cmd.call("update validate --skip-tests --exception tests ran in CI build 77"))
      assert v.dig("result", "ok"), v.inspect
      assert_match(/fetch.*done/m, run_cmd.call("update ops #{fetched['id']}"))
      assert_match(/OK.*automated_tests.*exception/m, run_cmd.call("update ops #{v['id']}"), "the validation's checks")
      err = assert_raises(YamiMUD::CommandError) { run_cmd.call("update schedule 120 --approve #{'0' * 64}") }
      assert_match(/approval was given for 000000000000/, err.message, "a schedule is bound to the approved tree too")
      assert_match(/Diff for v1\.0\.99/, run_cmd.call("update diff"))
      assert_match(/Scheduled deployment/, run_cmd.call("update schedule 120"))
      assert_match(/cancelled/i, run_cmd.call("update cancel"))
      assert_match(/Deployment dep-.*v1\.0\.99 is being prepared in the background/, run_cmd.call("update apply"))
      err = assert_raises(YamiMUD::CommandError) { run_cmd.call("update apply") }
      assert_match(/is still (preparing|backing_up)|operation is running/, err.message, "one deployment at a time")
      settle(engine)
      assert engine.deployment.journal.current["restart_pending"], detail_of(outcome(engine))
      err = assert_raises(YamiMUD::CommandError) { run_cmd.call("update apply") }
      assert_match(/still activated/, err.message, "one deployment at a time")
      st = run_cmd.call("update status")
      assert_match(/backup .* verified/, st)
      assert_match(/isolation/, st)
      assert_match(/v1\.0\.99/, run_cmd.call("update history"))
      assert_match(/Deployment|Staged/, run_cmd.call("update logs"))
      assert_match(/token_configured/, run_cmd.call("update config"))

      # Studio endpoints: builder refused (403), admin succeeds (200)
      api = engine.studio.api
      sessions = engine.studio.sessions
      call_studio = lambda do |acct, verb, path, params = {}|
        s = sessions.create(acct, "127.0.0.1")
        req = YamiMUD::Studio::HTTP::Request.new(
          method: verb, path: path, query: verb == "GET" ? params : {},
          headers: { "content-type" => "application/json", "host" => "localhost", "x-csrf-token" => s.csrf },
          body: verb == "POST" ? JSON.generate(params) : "", host: "127.0.0.1",
          cookies: { YamiMUD::Studio::Sessions::COOKIE => s.token }
        )
        res = nil
        api.handle(req, nil, ->(st, payload, *_) { res = [st, payload] })
        res
      end

      assert_equal 403, call_studio.call(bob, "GET", "/api/deployment/status").first
      st, body = call_studio.call(ada, "GET", "/api/deployment/status")
      assert_equal 200, st
      assert_equal "v1.0.99", body["current_release"]
      st, ops = call_studio.call(ada, "GET", "/api/deployment/operations")
      assert_equal 200, st
      refute_empty ops["operations"]
      assert_equal 403, call_studio.call(bob, "GET", "/api/deployment/operations").first
      assert_equal 403, call_studio.call(bob, "POST", "/api/deployment/reset_attempts").first
      st, = call_studio.call(ada, "GET", "/api/deployment/operation", { "id" => ops["operations"].first["id"] })
      assert_equal 200, st
      st2, cfg_body = call_studio.call(ada, "GET", "/api/deployment/config")
      assert_equal 200, st2
      assert cfg_body["config"].key?("token_configured")
    ensure
      engine.shutdown!
    end
  end

  # Real multi-process test, without a supervisor (in-process activation):
  # copyover from release v1.0.0 into a staged, validated v1.0.99, keeping
  # the player connected and their state, then verified as healthy.
  def test_copyover_into_newly_staged_release_preserves_connection_and_state
    rel_v1 = File.join(@root, "releases", "v1.0.0")
    copy_engine_tree(rel_v1)
    current_link = File.join(@root, "current")
    File.symlink(rel_v1, current_link)
    port = free_port
    log_path = File.join(@root, "server.log")
    cfg = deployment_config(@root, {
                              "network" => { "host" => "127.0.0.1", "port" => port, "linkdead_timeout" => 60 },
                              "security" => { "pbkdf2_iterations" => 1000, "scrypt_n" => 1024, "min_password_length" => 6,
                                              "dev_first_account_owner" => true, "connections_per_minute" => 1000 },
                              "logging" => { "enabled" => true, "file" => log_path, "stdout" => false, "level" => "info" },
                              "server" => { "pulse" => 0.02 }
                            })
    config_file = File.join(@root, "yamimud.yml")
    File.write(config_file, YAML.dump(cfg))
    pid = Process.spawn(RbConfig.ruby, File.join(rel_v1, "bin", "yamimud"), "--config", config_file, "--root", @root,
                        out: File.join(@root, "stdout.log"), err: File.join(@root, "stdout.log"))
    clients = []
    begin
      wait_for_port(port)
      alice = TestClient.new(port)
      clients << alice
      alice.expect("Account name:")
      alice.cmd("Alice", "(y/n)")
      alice.cmd("y", "Choose")
      alice.cmd("secret123", "Repeat")
      alice.cmd("secret123", "Choice:")
      alice.cmd("new", "Character name:")
      alice.cmd("Aria", "> ")
      alice.cmd("e", "Walled Garden")
      alice.cmd("get lantern", "You get a brass lantern.")

      src = build_release(File.join(@root, "src"), version: "1.0.99")
      inbox = File.join(@root, "deployment", "engine", "inbox")
      File.binwrite(File.join(inbox, "v1.0.99.tar.gz"), tar_dir(src))
      alice.cmd("update fetch v1.0.99 --local v1.0.99.tar.gz", "started in the background")
      alice.expect("[update] Staged release v1.0.99", timeout: 60)
      alice.cmd("update validate v1.0.99", "started in the background")
      alice.expect("[update] Validation of v1.0.99: PASSED", timeout: 180)
      alice.send_line("update hotboot v1.0.99")
      alice.expect("Hot reboot complete.", timeout: 30)
      alice.expect("Welcome to YamiMUD v1.0.99", timeout: 30)

      assert_nil Process.waitpid(pid, Process::WNOHANG)
      assert_equal File.realpath(File.join(@root, "releases", "v1.0.99")), File.realpath(current_link)
      alice.cmd("i", "a brass lantern")
      alice.cmd("look", "Walled Garden")
      alice.cmd("update status", "1.0.99")
      lkg = JSON.parse(File.read(File.join(@root, "deployment", "supervisor", "last_known_good.json")))
      assert_equal "v1.0.99", lkg["release_id"]
    ensure
      clients.each(&:close)
      if pid
        begin
          Process.kill("TERM", pid)
          Timeout.timeout(10) { Process.wait(pid) }
        rescue Errno::ESRCH, Errno::ECHILD
          nil
        rescue Timeout::Error
          Process.kill("KILL", pid)
          Process.wait(pid)
        end
      end
      collect_server_incidents(log_path) if File.exist?(log_path)
    end
  end

  private

  def copy_engine_tree(dest)
    FileUtils.mkdir_p(dest)
    %w[bin lib content].each { |d| FileUtils.cp_r(File.join(YamiMUD::ROOT, d), dest) }
    File.chmod(0o755, File.join(dest, "bin", "yamimud"))
  end

  def free_port
    s = TCPServer.new("127.0.0.1", 0)
    port = s.addr[1]
    s.close
    port
  end

  def wait_for_port(port, timeout = 15)
    deadline = Time.now + timeout
    begin
      TCPSocket.new("127.0.0.1", port).close
    rescue Errno::ECONNREFUSED
      raise "server did not start: #{File.read(File.join(@root, 'stdout.log')) rescue ''}" if Time.now > deadline

      sleep 0.1
      retry
    end
  end
end
