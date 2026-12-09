# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "minitest/autorun"
require "tmpdir"
require "yamimud"

YamiMUD::Log.null! unless ENV["YAMIMUD_TEST_LOG"]

# Every test starts with a fresh best-effort log budget, so an error in it
# is logged (and seen by the checks that look) whatever ran before.
Minitest::Test.prepend(Module.new do
  def before_setup
    YamiMUD.reset_best_effort!
    super
  end
end)

# YAMIMUD_SWALLOWED=path: record every exception the engine logged and
# carried on from (all contexts), with the test it happened in.
if (path = ENV["YAMIMUD_SWALLOWED"])
  YamiMUD::Log.singleton_class.prepend(Module.new do
    define_method(:exception) do |err, context = nil|
      t = Thread.current[:yamimud_test]
      File.open(path, "a") { |f| f.puts("#{t} | #{context} | #{err.class}: #{err.message[0, 160]} | #{Array(err.backtrace).first(2).join(' < ')}") }
      super(err, context)
    end
  end)
  Minitest::Test.prepend(Module.new do
    def before_setup
      Thread.current[:yamimud_test] = "#{self.class}##{name}"
      super
    end
  end)
end

module TestSupport
  # A fake clock for deterministic scheduler tests.
  class FakeClock
    attr_accessor :now

    def initialize = @now = 1000.0
    def advance(seconds) = @now += seconds
    def to_proc = -> { @now }
  end

  def tmpdir
    @tmpdirs ||= []
    dir = Dir.mktmpdir("yamimud-test")
    @tmpdirs << dir
    dir
  end

  def teardown
    super
    (@tmpdirs || []).each { |d| FileUtils.rm_rf(d) }
  end

  def build_config(root, overrides = {})
    base = {
      "network" => { "host" => "127.0.0.1", "port" => 0, "linkdead_timeout" => 30,
                     # YAMIMUD_TEST_SELECTOR=select runs the suite on the IO.select fallback.
                     "selector" => ENV.fetch("YAMIMUD_TEST_SELECTOR", "auto") },
      "storage" => { "fsync" => false, "autosave_interval" => 3600, "backup_interval" => 3600 },
      "security" => { "pbkdf2_iterations" => 1000, "scrypt_n" => 1024, "hash_workers" => 1,
                      "min_password_length" => 6, "dev_first_account_owner" => true, "landlock" => "off",
                      "connections_per_minute" => 1000 },
      "logging" => { "enabled" => false },
      "server" => { "pulse" => 0.02 }
    }
    YamiMUD::Config.load(nil, root: root, overrides: YamiMUD::Config.deep_merge(base, overrides))
  end
end

class Minitest::Test
  include TestSupport
end
