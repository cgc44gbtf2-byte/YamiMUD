# frozen_string_literal: true

require_relative "support"
require "rbconfig"
require "timeout"
require "net/http"
require_relative "../../bench/load_driver"

# Capacity regression test against the real launcher (production settings:
# fsync, durable acknowledgement, sandbox): 300 concurrent players, each
# sending a command every 2 seconds. See bench/load.rb for the full sweep
# and docs/CAPACITY.md for measured results.
class TestCapacity < Minitest::Test
  include SwallowedErrors::Checks
  PLAYERS = 300

  def setup
    @root = tmpdir
    FileUtils.mkdir_p(File.join(@root, "content"))
    start = YamiBench.write_grid_pack(File.join(@root, "content"))
    free = -> { TCPServer.new("127.0.0.1", 0).then { |s| s.addr[1].tap { s.close } } }
    @port = free.call
    @mport = free.call
    cfg = File.join(@root, "yamimud.yml")
    File.write(cfg, YAML.dump(
                      "network" => { "host" => "127.0.0.1", "port" => @port, "max_connections" => PLAYERS + 20,
                                     "max_per_host" => PLAYERS + 20 },
                      "security" => { "connections_per_minute" => 100_000, "ip_failure_limit" => 100_000, "scrypt_n" => 1024,
                                      "min_password_length" => 6, "dev_first_account_owner" => true, "hash_workers" => 1 },
                      "game" => { "content_packs" => ["grid"], "start_room" => start },
                      "metrics" => { "http" => { "enabled" => true, "port" => @mport } },
                      "logging" => { "file" => "server.log", "stdout" => false }
                    ))
    log = File.join(@root, "stdout.log")
    @pid = Process.spawn(RbConfig.ruby, File.join(YamiMUD::ROOT, "bin", "yamimud"), "--config", cfg, "--root", @root,
                         out: log, err: log)
    deadline = Time.now + 20
    begin
      TCPSocket.new("127.0.0.1", @port).close
    rescue Errno::ECONNREFUSED
      raise "server did not start: #{File.read(log)}" if Time.now > deadline

      sleep 0.1
      retry
    end
  end

  def teardown
    @driver&.close_all
    if @pid
      Process.kill("TERM", @pid)
      Timeout.timeout(20) { Process.wait(@pid) }
    end
  rescue Errno::ESRCH, Errno::ECHILD, Timeout::Error
    nil
  ensure
    collect_server_incidents(File.join(@root, "server.log"))
    super
  end

  def test_three_hundred_concurrent_players
    @driver = YamiBench::Driver.new(host: "127.0.0.1", port: @port, interval: 2.0)
    @driver.ramp_to(PLAYERS, per_second: 150, timeout: 120)
    rtts = @driver.run(10).sort
    stats = JSON.parse(Net::HTTP.get(URI("http://127.0.0.1:#{@mport}/metrics.json?window=10")))
    cpu = stats.dig("latency_ms", "loop.cpu_ms")

    assert_equal 0, @driver.lost_count, "connections lost: #{@driver.lost_reasons}"
    assert_equal PLAYERS, @driver.playing
    assert_operator rtts.size, :>=, PLAYERS * 3, "every player kept issuing commands"
    assert_equal 0, @driver.outstanding, "every command was answered"
    # Generous bounds (shared CI hosts); the measured p99 is ~5 ms here.
    p99 = YamiBench.percentile(rtts, 0.99)
    assert_operator p99, :<, 0.25, "command round trip p99 #{(p99 * 1000).round(1)} ms"
    assert_operator cpu["p99"], :<, 50, "game loop CPU per iteration p99 #{cpu['p99']} ms"
  end
end
