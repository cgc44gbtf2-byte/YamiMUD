# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require_relative "coverage_setup" if ENV["COVERAGE"] # (1.0.30, before the engine is loaded: rake test:coverage)
require "minitest/autorun"
require "tmpdir"
require "yamimud"

# Minitest 6 behaviour now (1.0.0): assert_equal with nil expected fails
# there (Minitest 5 only warns, and only when the path runs). Failing here
# finds every such assertion the suite reaches; use assert_nil.
module Minitest6Equality
  def assert_equal(exp, act, msg = nil)
    flunk("assert_equal(nil, ...) fails in Minitest 6: use assert_nil#{" (#{msg.respond_to?(:call) ? msg.call : msg})" if msg}") if exp.nil?
    super
  end
end
Minitest::Assertions.prepend(Minitest6Equality)

YamiMUD::Log.null! unless ENV["YAMIMUD_TEST_LOG"]

# No test reaches the internet (1.0.30): Net::HTTP, which is all the engine
# uses, may connect to this machine only. Pretend answers are given with
# WebMock (test/unit/test_external_http.rb) or a client's own transport.
module LocalHTTPOnly
  class Blocked < SocketError; end
  LOCAL = /\A(localhost|127(\.\d+){3}|\[?::1\]?|0\.0\.0\.0)\z/i

  private

  def connect
    host = respond_to?(:proxy_address) && proxy? ? proxy_address : address
    raise Blocked, "a test tried to reach #{address}:#{port}: tests may not use the internet" unless LOCAL.match?(host.to_s) && LOCAL.match?(address.to_s)

    super
  end
end
require "net/http"
Net::HTTP.prepend(LocalHTTPOnly)

# Errors the engine caught, logged and carried on from ("swallowed"):
# recorded for every test, in this process. Integration tests fail on any
# they didn't declare with `expect_swallowed`, and also scan the logs of
# the servers they ran as child processes.
module SwallowedErrors
  @list = []
  class << self
    attr_reader :list

    def reset! = @list.clear
  end

  # Lines of a server log written by Log.exception: "<time> ERROR [incident id] <context>: <Class>: <message>".
  def self.in_log(path)
    return [] unless path && File.exist?(path)

    File.foreach(path).filter_map { |l| l[/ERROR\s+\[incident \h+\] (.*)/, 1] }
  end

  # Mixed into integration tests.
  module Checks
    # This test causes such errors on purpose (each pattern must match at
    # least one, so an expectation can't go stale silently).
    def expect_swallowed(*patterns)
      (@expected_swallowed ||= []).concat(patterns)
    end

    # Harnesses running a server in a child process call this once it has
    # stopped (before its directory is removed).
    def collect_server_incidents(log_path)
      (@server_incidents ||= []).concat(SwallowedErrors.in_log(log_path).map { |l| "server: #{l}" })
    end

    # After teardown (cleanup has run either way).
    def after_teardown
      super
      assert_no_swallowed_errors unless @skip_swallowed_check
    rescue Minitest::Assertion => e
      failures << e
    end

    def assert_no_swallowed_errors
      found = SwallowedErrors.list.dup + (@server_incidents || [])
      expected = @expected_swallowed || []
      unexpected = found.reject { |f| expected.any? { |re| f.match?(re) } }
      unused = expected.reject { |re| found.any? { |f| f.match?(re) } }
      assert_empty unexpected, "errors the server caught and carried on from"
      assert_empty unused, "expect_swallowed patterns that matched nothing"
    end
  end
end

YamiMUD::Log.singleton_class.prepend(Module.new do
  def exception(err, context = nil)
    SwallowedErrors.list << "#{context}: #{err.class}: #{err.message[0, 300]}"
    super
  end
end)

# Every test starts with a fresh best-effort log budget, so an error in it
# is logged (and seen by the checks that look) whatever ran before.
Minitest::Test.prepend(Module.new do
  def before_setup
    YamiMUD.reset_best_effort!
    SwallowedErrors.reset!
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
