# frozen_string_literal: true

require_relative "../test_helper"
require "open3"

# (1.0.29) bin/yamimud started by hand where the game is installed as
# releases (docs/DEPLOYMENT.md#starting-the-right-copy).
class TestLaunchGuard < Minitest::Test
  include YamiMUD

  def setup
    super
    @home = File.realpath(tmpdir)
    FileUtils.mkdir_p(File.join(@home, "releases", "v2"))
    File.write(File.join(@home, "releases", "v2", "VERSION"), "2.0.0\n")
    FileUtils.ln_s(File.join(@home, "releases", "v2"), File.join(@home, "current"))
  end

  def config(root = @home, enabled: true) = Config.load(nil, root: root, overrides: { "deployment" => { "enabled" => enabled } })

  def refusal(version, code: @home, cfg: config, explicit: true)
    Deployment::LaunchGuard.refusal(cfg, explicit: explicit, code_root: code, version: version)
  end

  def test_an_older_copy_beside_a_newer_release_is_refused
    why = refusal("1.0.25")
    assert_match(/this copy is YamiMUD 1\.0\.25, and v2 is installed here/, why)
    assert_match(%r{ruby #{@home}/current/bin/yamimud-supervisor --config \S+yamimud\.yml --root #{@home}}, why)
    assert refusal("2.0.0"), "the same version from the other folder"
    assert_nil refusal("2.0.1"), "a newer one unpacked by hand"
  end

  def test_what_may_start
    rel = File.join(@home, "releases", "v2")
    assert_nil refusal("2.0.0", code: rel), "the installed release itself"
    assert_nil refusal("2.0.0", code: File.join(@home, "current")), "through the link"
    assert_nil refusal("1.0.25", cfg: config(enabled: false))
    ENV["YAMIMUD_SUPERVISOR_PID"] = "123"
    assert_nil refusal("1.0.25"), "the supervisor decides what it starts"
    ENV.delete("YAMIMUD_SUPERVISOR_PID")
    FileUtils.rm(File.join(@home, "current"))
    assert_nil refusal("1.0.25"), "nothing installed yet"
  ensure
    ENV.delete("YAMIMUD_SUPERVISOR_PID")
  end

  def test_a_release_started_without_saying_which_data_is_refused
    rel = File.join(@home, "releases", "v2")
    why = refusal("2.0.0", code: rel, cfg: config(rel), explicit: false)
    assert_match(/would open a new, empty world inside the release/, why)
    assert_includes why, "--root #{@home}"
    assert_nil refusal("2.0.0", code: rel, cfg: config(rel), explicit: true)
    plain = File.realpath(tmpdir)
    assert_nil refusal("2.0.0", code: plain, cfg: config(plain), explicit: false), "an ordinary folder"
  end

  def test_the_launcher_refuses_and_offline_commands_still_work
    %w[bin lib content VERSION].each { |d| FileUtils.cp_r(File.join(ROOT, d), @home) }
    File.write(File.join(@home, "releases", "v2", "VERSION"), "99.0.0\n")
    FileUtils.mkdir_p(File.join(@home, "config"))
    File.write(File.join(@home, "config", "yamimud.yml"),
               YAML.dump("deployment" => { "enabled" => true }, "network" => { "host" => "127.0.0.1", "port" => 0 }, "game" => { "content_packs" => ["example"] }))
    out, st = Open3.capture2e({ "YAMIMUD_SUPERVISOR_PID" => nil }, RbConfig.ruby, "bin/yamimud", chdir: @home)
    assert_equal 2, st.exitstatus, out
    assert_match(/Refusing to start: this copy is YamiMUD #{Regexp.escape(VERSION)}, and v2 is installed/, out)
    refute Dir.exist?(File.join(@home, "data")), "nothing was opened"
    out, st = Open3.capture2e(RbConfig.ruby, "bin/yamimud", "--check-config", chdir: @home)
    assert st.success?, out
  end
end
