# frozen_string_literal: true

require_relative "support"

# Hostile input (0.27.0): what a stranger on the network, or a builder's
# browser, can send. Nothing they send may crash the engine, raise out of a
# handler or stop it serving others.
#
#   - the telnet parser, fed random bytes (in process, many rounds)
#   - real connections over TCP sending garbage: random bytes, broken
#     negotiations and subnegotiations, malformed GMCP and MSDP, invalid
#     UTF-8, control characters, enormous lines, at the login prompt and
#     in the game; afterwards a clean client must log in and play
#   - every Studio route given random and malformed payloads by its most
#     privileged user, who gets furthest into each handler: no exception
#     may escape a route (a 500), only answers
#
# Any exception the engine logs while this runs (Log.exception) fails the
# test. HOSTILE_ROUNDS raises the number of rounds.
class TestHostileInput < Minitest::Test
  include IntegrationHelpers

  LOGGED = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      LOGGED << "#{context}: #{err.class}: #{err.message} @ #{Array(err.backtrace).first(3).join(' | ')}" if TestHostileInput.watching?
      super
    end
  end)

  def self.watching? = @watching
  def self.watch! = (@watching = true)
  def self.unwatch! = (@watching = false)

  PACKS = %w[example worldkit rpg resources equipment combat appearance vehicles economy companions].freeze

  # Every system loaded, so every route has something to work on.
  def example(extra = {})
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => PACKS, "start_room" => "sanctum:hall" } }, extra)
  end

  def rounds = ENV.fetch("HOSTILE_ROUNDS", "1").to_i.clamp(1, 1000)

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    LOGGED.clear
    self.class.watch!
  end

  def teardown
    self.class.unwatch!
    super
  end

  IAC = 255
  OPTS = [0, 1, 3, 24, 31, 34, 42, 69, 70, 86, 91, 200, 201, 255].freeze

  # A burst of hostile bytes: random data mixed with real telnet
  # structure, broken in every way.
  def garbage(rng)
    out = +"".b
    rng.rand(4..40).times do
      case rng.rand(12)
      when 0 then out << Random.bytes(rng.rand(1..200))
      when 1 then out << [IAC, [251, 252, 253, 254].sample(random: rng), OPTS.sample(random: rng)].pack("C*")
      when 2 then out << [IAC, 250, OPTS.sample(random: rng)].pack("C*") << Random.bytes(rng.rand(0..300)) << [IAC, 240].pack("C*")
      when 3 then out << [IAC, 250, 201].pack("C*") << gmcp_junk(rng) << [IAC, 240].pack("C*")
      when 4 then out << [IAC, 250, 69, 1].pack("C*") << Random.bytes(rng.rand(0..64)) << [2].pack("C") << Random.bytes(8) << [IAC, 240].pack("C*")
      when 5 then out << [IAC, 250].pack("C*") << Random.bytes(rng.rand(0..5000)) # (never closed)
      when 6 then out << [IAC].pack("C") # (a dangling IAC)
      when 7 then out << ("A" * rng.rand(1..20_000)) << "\r\n"
      when 8 then out << "\xC3\x28\xA0\xA1\xF0\x28\x8C\xBC\xE2\x82".b << "\n"
      when 9 then out << "\e[31m\e]0;title\a\x00\x07\x08\x7F".b << "\r\n"
      when 10 then out << "\n" * rng.rand(1..50)
      else out << ["look", "say \xFF\xFE", "north", "quit\x00", "who", "help " + ("x" * 500), "%s%s%n", "../../etc/passwd",
                   "{red}{x}{bold}", "\u202Ereversed"].sample(random: rng).b << "\r\n"
      end
    end
    out
  end

  def gmcp_junk(rng)
    [
      "Core.Hello #{Random.bytes(20)}", "Core.Supports.Set [#{'"a 1",' * 300}]", "Char.Login {\"name\": #{'['*40}",
      "Core.Hello {\"client\": \"#{'x' * 5000}\"}", "#{'A.' * 200}B {}", "Char.Items.Inv null", "Comm.Channel.Text [1,2,{}]",
      "External.Discord.Hello {\"user\": {\"$ne\": 1}}", "Core.Ping #{'9' * 400}", " ", "\xFF\xFF".b, "Char.Vitals \"\\u0000\""
    ].sample(random: rng).b
  end

  def test_the_telnet_parser_survives_random_bytes
    rng = Random.new(2027)
    sent = 0
    (40 * rounds).times do
      t = YamiMUD::Telnet.new { |_bytes| sent += 1 }
      30.times { t.feed(garbage(rng)) }
    end
    assert_empty LOGGED
    assert_operator sent, :>=, 0
  end

  def test_hostile_connections_do_not_crash_or_starve_the_server
    start_engine(@root, example)
    rng = Random.new(77)
    clients = []
    (6 * rounds).times do |i|
      c = TCPSocket.new("127.0.0.1", @engine.server.port("telnet"))
      clients << c
      begin
        # at the login prompt, then (some of them) after making a character
        c.write(garbage(rng))
        if i.even?
          c.write("Fuzz#{i}\r\nsecret123\r\nsecret123\r\n")
          c.write(garbage(rng))
        end
      rescue Errno::EPIPE, Errno::ECONNRESET, IOError
        nil # (the server may hang up on a flood: that is allowed)
      end
    end
    sleep 0.5
    clients.each { |c| (c.close rescue nil) } # rubocop:disable Style/RescueModifier
    # The server still serves others.
    a = new_player("Clean", "Claire")
    a.cmd("look", /./)
    a.cmd("say still here", "You say")
    assert_empty LOGGED, LOGGED.first(5).join("\n")
  end

  # -- the Studio ------------------------------------------------------------------------------------------------

  Req = YamiMUD::Studio::HTTP::Request

  def studio_call(api, sessions, account, verb, path, body)
    sess = sessions.create(account, "127.0.0.1")
    headers = { "content-type" => "application/json", "host" => "localhost", "x-csrf-token" => sess.csrf }
    req = Req.new(method: verb, path: path, query: verb == "GET" && body.is_a?(Hash) ? body.transform_values(&:to_s) : {},
                  headers: headers, body: verb == "POST" ? (body.is_a?(String) ? body : JSON.generate(body)) : "",
                  host: "127.0.0.1", cookies: { YamiMUD::Studio::Sessions::COOKIE => sess.token })
    out = nil
    api.handle(req, nil, ->(st, payload, *_) { out = [st, payload] })
    out
  end

  KEYS = %w[area id room key name field value type where data kind template level entity changes ids all dir to back proto
            from x y z scope intensity seconds stat region state calendar hour n a b force etag q limit offset draft source
            items protos recipe table samples seed effect entities observer battles scenario index engagement shop quantity
            currency amounts text prototype qty modifiers resource definition policy].freeze

  def junk_value(rng, depth = 0)
    case rng.rand(depth > 2 ? 9 : 12)
    when 0 then nil
    when 1 then rng.rand(-10**12..10**12)
    when 2 then rng.rand * 10**rng.rand(-5..300) * (rng.rand < 0.5 ? -1 : 1)
    when 3 then [true, false].sample(random: rng)
    when 4 then "x" * rng.rand(0..70_000)
    when 5 then ["companions:stable", "sanctum:hall", "companions", "wolf_pup", "global", "zone:x", "../..", "", " ",
                 "a" * 300, "NaN", "Infinity", "-1", "1e309", "\u0000", "<script>", "${{7*7}}", "%x%n"].sample(random: rng)
    when 6 then Random.bytes(rng.rand(1..40)).force_encoding("UTF-8").scrub("?")
    when 7 then rng.rand(0..3).zero? ? Float::INFINITY.to_s : rng.rand(0..50)
    when 8 then "companions:#{%w[stable den wolf_cub stablemaster nothing].sample(random: rng)}"
    when 9 then Array.new(rng.rand(0..6)) { junk_value(rng, depth + 1) }
    when 10 then Array.new(rng.rand(0..6)) { [KEYS.sample(random: rng), junk_value(rng, depth + 1)] }.to_h
    else Array.new(rng.rand(0..3000)) { 1 }
    end
  end

  def junk_body(rng)
    case rng.rand(10)
    when 0 then ["", "{", "[]", "null", "\"str\"", "{\"a\":" + ("[" * 100), "{\"a\": 1e999}", Random.bytes(50).b].sample(random: rng)
    else Array.new(rng.rand(0..8)) { [KEYS.sample(random: rng), junk_value(rng)] }.to_h
    end
  end

  # Found by the fuzz below (0.28.0): a builder's long simulation made
  # shutdown wait for it. Its worker kept the engine's signal handlers,
  # which only queue a signal for the game loop it doesn't run, so TERM
  # was never acted on, and shutdown waited with no limit.
  def test_shutdown_does_not_wait_for_a_long_simulation
    # The launcher's handlers (the engine started by bin/yamimud queues
    # TERM for its loop); a test engine has none, so they are put in place
    # here for the worker to inherit, as in production.
    queued = []
    previous = Signal.trap("TERM") { queued << :term }
    start_engine(@root, example({ "studio" => { "enabled" => true, "port" => 0 } })) do |e|
      e.accounts.create("Olga", "secret123", role: "owner")
    end
    q = Queue.new
    @engine.completions.push(lambda do
      olga = @engine.accounts.find("Olga")
      q << studio_call(@engine.studio.api, @engine.studio.sessions, olga, "POST", "/api/combat/simulate",
                       { "scenario" => "equal_duel", "battles" => 100_000 })
    end)
    status, body = q.pop
    assert_equal 202, status, body.inspect # (accepted: a background job)
    assert body["job"], "a background job: #{body.inspect}"
    job = body["job"]
    sleep 1 # (the worker is busy with it)
    @engine.completions.push(lambda do
      olga = @engine.accounts.find("Olga")
      q << studio_call(@engine.studio.api, @engine.studio.sessions, olga, "GET", "/api/combat/job", { "id" => job })
    end)
    _, state = q.pop
    assert_equal "running", state["state"], "the simulation is still running when shutdown begins: #{state.inspect[0, 300]}"
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    @engine.request_shutdown("test", delay: 0)
    @thread.join(15)
    took = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0
    refute @thread.alive?, "the engine is still shutting down after 15 s"
    assert_operator took, :<, 5, "shutdown took #{took.round(1)} s"
  ensure
    Signal.trap("TERM", previous || "DEFAULT")
    # (should this fail, a worker left running would keep the suite's
    # output open: none of this process's children outlive the test)
    Dir["/proc/[0-9]*/stat"].each do |f|
      pid, ppid = File.read(f).then { |t| [t.to_i, t.sub(/.*\) \S /, "").to_i] }
      Process.kill("KILL", pid) if ppid == Process.pid
    rescue StandardError
      nil
    end
  end

  def test_no_studio_route_crashes_on_hostile_payloads
    start_engine(@root, example({ "studio" => { "enabled" => true, "port" => 0 } })) do |e|
      e.accounts.create("Olga", "secret123", role: "owner")
    end
    q = Queue.new
    crashes = []
    statuses = Hash.new(0)
    @engine.completions.push(lambda do
      api = @engine.studio.api
      sessions = @engine.studio.sessions
      olga = @engine.accounts.find("Olga")
      rng = Random.new(ENV.fetch("HOSTILE_SEED", "31337").to_i)
      routes = YamiMUD::Studio::API::ROUTES.keys - ["POST /api/logout"]
      (30 * rounds).times do
        routes.each do |k|
          verb, path = k.split(" ", 2)
          body = junk_body(rng)
          begin
            st, = studio_call(api, sessions, olga, verb, path, body)
            statuses[st] += 1
            crashes << "#{k}: status #{st}" if st && (st < 200 || st >= 500)
          rescue StandardError => e
            crashes << "#{k} #{body.inspect[0, 120]}: #{e.class}: #{e.message[0, 120]} @ #{e.backtrace.first(2).map { |l| l.split('/').last(2).join('/') }.join(' < ')}"
          end
        end
      end
      q << :done
    rescue StandardError => e
      q << e
    end)
    r = q.pop
    raise r if r.is_a?(StandardError)

    uniq = crashes.group_by { |c| c.sub(/ \{.*?\}:| \[.*?\]:| ".*?":/, ":").split(" @ ").last }.map { |_, l| l.first }
    assert_empty uniq, "#{crashes.size} crashes, #{uniq.size} distinct:\n#{uniq.first(40).join("\n")}"
    assert_operator statuses.values.sum, :>, 100
    a = new_player("Clean", "Claire")
    a.cmd("say still here", "You say")
  end
end
