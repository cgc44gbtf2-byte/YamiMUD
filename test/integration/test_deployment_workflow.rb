# frozen_string_literal: true

require_relative "support"
require "rbconfig"
require "timeout"
require "rubygems/package"
require "zlib"
require "stringio"

class TestDeploymentWorkflow < Minitest::Test
  include SwallowedErrors::Checks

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
                                   "require_tests" => false,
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

      # Mock client on engine.deployment
      tar = build_tar_gz(YamiMUD::ROOT, version: "1.0.1")
      transport = lambda do |_m, url, _h, _b|
        if url.end_with?("/releases/latest")
          [200, {}, JSON.generate({ "tag_name" => "v1.0.1", "target_commitish" => "abc123456789", "name" => "v1.0.1",
                                    "body" => "Release 1.0.1 notes", "published_at" => "2026-12-16T00:00:00Z",
                                    "tarball_url" => "https://api.github.com/repos/acme/YamiMUD/tarball/v1.0.1" })]
        elsif url.include?("/releases?")
          [200, {}, JSON.generate([{ "tag_name" => "v1.0.1", "target_commitish" => "abc123456789", "name" => "v1.0.1", "body" => "Notes", "published_at" => "2026-12-16T00:00:00Z" }])]
        elsif url.include?("/tarball/")
          [200, {}, tar]
        else
          [404, {}, "{}"]
        end
      end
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

      assert_match(/Update available/, run_cmd.call("update check"))
      assert_match(/Deployment Status/, run_cmd.call("update status"))
      assert_match(/v1\.0\.1/, run_cmd.call("update versions"))
      assert_match(/Release 1\.0\.1 notes/, run_cmd.call("update changes"))
      assert_match(/Staged release v1\.0\.1/, run_cmd.call("update fetch"))
      assert_match(/PASSED/, run_cmd.call("update validate --skip-tests"))
      assert_match(/Diff for v1\.0\.1/, run_cmd.call("update diff"))
      assert_match(/Scheduled deployment/, run_cmd.call("update schedule 120"))
      assert_match(/cancelled/i, run_cmd.call("update cancel"))
      assert_match(/Deployment applied/, run_cmd.call("update apply --approve-migration"))
      assert_match(/v1\.0\.1/, run_cmd.call("update history"))
      assert_match(/Deployment/, run_cmd.call("update logs"))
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
      assert_equal "v1.0.1", body["current_release"]
      st2, cfg_body = call_studio.call(ada, "GET", "/api/deployment/config")
      assert_equal 200, st2
      assert cfg_body["config"].key?("token_configured")
    ensure
      engine.shutdown!
    end
  end

  # Real multi-process test: copyover from release v1.0.0 into a newly staged
  # release v1.0.1, keeping the player connected and preserving player state.
  def test_copyover_into_newly_staged_release_preserves_connection_and_state
    rel_v1 = File.join(@root, "releases", "v1.0.0")
    rel_v2 = File.join(@root, "deployment", "staging", "v1.0.1")
    FileUtils.mkdir_p(File.dirname(rel_v1))
    FileUtils.mkdir_p(File.dirname(rel_v2))

    # Build two isolated release trees (symlinking unchanged lib/ to keep test fast,
    # with an independent version.rb + bin/yamimud in v1.0.1).
    copy_engine_tree(rel_v1)
    copy_engine_tree(rel_v2)
    ver_file = File.join(rel_v2, "lib", "yamimud", "version.rb")
    File.write(ver_file, "# frozen_string_literal: true\nmodule YamiMUD\n  VERSION = \"1.0.1\"\nend\n")
    File.open(File.join(rel_v2, "content", "example", "pack.rb"), "a") do |f|
      f.puts 'command("relcheck") { |ctx| ctx.reply("running release #{YamiMUD::VERSION}") }'
    end

    current_link = File.join(@root, "current")
    File.symlink(rel_v1, current_link)

    port = free_port
    log_path = File.join(@root, "server.log")
    cfg = {
      "network" => { "host" => "127.0.0.1", "port" => port, "linkdead_timeout" => 60 },
      "tls" => { "enabled" => false },
      "storage" => { "fsync" => false },
      "security" => { "pbkdf2_iterations" => 1000, "scrypt_n" => 1024, "min_password_length" => 6,
                      "dev_first_account_owner" => true, "connections_per_minute" => 1000, "landlock" => "off" },
      "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall" },
      "logging" => { "file" => "server.log", "stdout" => false, "level" => "info" },
      "server" => { "pulse" => 0.02 },
      "deployment" => {
        "enabled" => true,
        "repository" => "acme/YamiMUD",
        "require_tests" => false,
        "require_backup" => true,
        "base_dir" => @root
      }
    }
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

      # Move & pick up an item to verify persistent player data preservation
      alice.cmd("e", "Walled Garden")
      alice.cmd("get lantern", "You get a brass lantern.")

      # Validate and hotboot into the newly staged v1.0.1 release!
      alice.cmd("update validate v1.0.1 --skip-tests", "PASSED")
      alice.send_line("update hotboot v1.0.1")
      alice.expect("Hot reboot complete.", timeout: 20)
      alice.expect("Welcome to YamiMUD v1.0.1", timeout: 20)

      # Verify same process exec'd into v1.0.1, player kept location + item!
      assert_nil Process.waitpid(pid, Process::WNOHANG)
      assert_equal File.realpath(File.join(@root, "releases", "v1.0.1")), File.realpath(current_link)
      alice.cmd("i", "a brass lantern")
      alice.cmd("look", "Walled Garden")
      alice.cmd("update status", "1.0.1")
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

  def build_tar_gz(_root, version:)
    io = StringIO.new
    Zlib::GzipWriter.wrap(io) do |gz|
      Gem::Package::TarWriter.new(gz) do |tar|
        files = {
          "bin/yamimud" => { content: "#!/usr/bin/env ruby\n", mode: 0o755 },
          "lib/yamimud.rb" => "# frozen_string_literal: true\n",
          "lib/yamimud/version.rb" => "# frozen_string_literal: true\nmodule YamiMUD\n  VERSION = \"#{version}\"\nend\n",
          "lib/yamimud/storage/migrator.rb" => "# frozen_string_literal: true\nmodule YamiMUD\n  class Migrator\n    CURRENT = #{YamiMUD::Migrator::CURRENT}\n  end\nend\n",
          "lib/yamimud/engine/copyover.rb" => "# frozen_string_literal: true\nmodule YamiMUD\n  class Engine\n    class Copyover\n      FORMAT = #{YamiMUD::Engine::Copyover::FORMAT}\n    end\n  end\nend\n",
          "content/example/pack.rb" => File.read(File.join(YamiMUD::ROOT, "content/example/pack.rb"))
        }
        files.each do |rel, spec|
          content = spec.is_a?(Hash) ? spec[:content] : spec
          mode = spec.is_a?(Hash) && spec[:mode] ? spec[:mode] : 0o644
          tar.add_file_simple("acme-YamiMUD-abc1234/#{rel}", mode, content.bytesize) { |t| t.write(content) }
        end
      end
    end
    io.string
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
