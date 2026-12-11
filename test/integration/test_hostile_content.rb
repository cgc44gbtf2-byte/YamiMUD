# frozen_string_literal: true

require_relative "support"

# Hostile content (0.27.0): content packs are trusted Ruby (HARDENING.md),
# with guard rails against accidents and obvious abuse. This drives every
# kind of misbehaviour through the ways content code is called (an event
# handler, a scheduled task, a pack's command) on a running server and
# checks the rails hold: the server keeps serving, the world stays whole,
# each failure is logged against the content that caused it, and broken
# handlers are switched off.
#
# Inherent, and so not tested: code that rescues Exception in a loop can
# swallow every interrupt the watchdog sends (Ruby cannot stop hostile
# code in-process; HARDENING.md).
class TestHostileContent < Minitest::Test
  include IntegrationHelpers

  LOGGED = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      LOGGED << [context.to_s, err.class.name, err.message.to_s[0, 120]] if TestHostileContent.watching?
      super
    end
  end)

  def self.watching? = @watching
  def self.watch! = (@watching = true)
  def self.unwatch! = (@watching = false)

  # What content code might do. Each raises out of, or is cut short in,
  # the section that runs it.
  HOSTILE = {
    "raises" => -> { raise "boom" },
    "raises Exception" => -> { raise Exception, "the base class" }, # rubocop:disable Lint/RaiseException
    "raises Interrupt" => -> { raise Interrupt },
    "raises SignalException" => -> { raise SignalException, "TERM" },
    "raises NoMemoryError" => -> { raise NoMemoryError, "pretend" },
    "raises SecurityError" => -> { raise SecurityError, "pretend" },
    "raises ScriptTimeout itself" => -> { raise YamiMUD::ScriptTimeout, "forged" },
    "exits" => -> { exit 1 },
    "exit!" => -> { exit!(1) },
    "aborts" => -> { abort("bye") },
    "throws" => -> { throw :nowhere },
    "recurses" => -> { f = ->(n) { f.(n + 1) }; f.(0) }, # rubocop:disable Style/Semicolon
    "loops" => -> { loop { begin; 1 + 1; rescue => e; e; end } }, # rubocop:disable Style/RescueStandardError
    "sleeps" => -> { sleep 30 },
    "allocates" => -> { a = []; loop { a << ("x" * 64) } }, # rubocop:disable Style/Semicolon
    "shells out" => -> { `id` },
    "system" => -> { system("true") },
    "spawns" => -> { spawn("true") },
    "forks" => -> { fork { exit! } },
    "starts a thread" => -> { Thread.new { sleep } },
    "kills" => -> { Process.kill("TERM", Process.pid) },
    "traps" => -> { Signal.trap("TERM") { nil } },
    "opens a pipe" => -> { open("|id") }, # rubocop:disable Security/Open
    "raises in its own thread" => -> { Thread.current.raise(Exception, "at itself") },
    "kills its thread" => -> { Thread.current.kill },
    "kills the other threads" => -> { Thread.list.each { |t| t.kill unless t.equal?(Thread.current) } },
    "raises in another thread" => -> { Thread.list.each { |t| t.raise(Exception, "elsewhere") unless t.equal?(Thread.current) } }
  }.freeze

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

  def config
    { "game" => { "content_packs" => %w[example worldkit], "start_room" => "sanctum:hall" },
      "scripts" => { "watchdog_seconds" => 0.4, "max_allocations" => 3_000_000, "restrict_os" => true } }
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def alive!(client, what)
    assert @engine.instance_variable_get(:@state) == :running || @engine_thread&.alive?, "the server stopped after #{what}"
    client.cmd("say alive after #{what}", /You say[^\n]*alive after/, timeout: 10)
  end

  def test_hostile_content_cannot_stop_the_server_or_break_the_world
    expect_swallowed(/hostile/) # (what it does on purpose; anything else still fails)
    start_engine(@root, config)
    @engine_thread = Thread.list.find { |t| t != Thread.current && t.backtrace&.any? { |l| l.include?("game_loop") } }
    a = new_player("Watcher", "Wanda")
    b = new_player("Speaker", "Sam")
    pid = Process.pid

    HOSTILE.each do |what, body|
      # an event handler (run when Sam speaks)
      on_loop { @engine.events.subscribe(:said, owner: :"hostile #{what}") { |_e| body.call } }
      b.cmd("say trigger #{what}", /You say/, timeout: 10)
      alive!(a, "an event handler that #{what}")
      on_loop { @engine.events.subscribers(:said).each { |s| @engine.events.unsubscribe(s) if s.owner.to_s.start_with?("hostile") } }

      # a scheduled task
      on_loop { @engine.scheduler.after(0, name: "hostile #{what}") { body.call } }
      alive!(a, "a task that #{what}")

      # a pack's command
      on_loop { @engine.commands.register("hostile", owner: :hostile, override: true) { |_ctx| body.call } }
      b.send_line("hostile")
      alive!(b, "a command that #{what}")
      on_loop { @engine.commands.unregister_owner(:hostile) }

      assert_equal pid, Process.pid
    end

    # Nothing reached the operating system.
    assert_empty Thread.list.select { |t| t.alive? && t.backtrace&.any? { |l| l.include?("test_hostile_content") && l.include?("sleep") } },
                 "no content thread was started"
    # The world is whole and every failure was put down to its content.
    report = on_loop { @engine.world.integrity_report }
    assert report.values.all? { |v| v.respond_to?(:empty?) ? v.empty? : !v }, report.inspect if report.is_a?(Hash)
    stray = LOGGED.reject { |ctx, _, _| ctx.match?(/hostile|session #\d+|event handler for said/) }
    assert_empty stray, "failures logged outside the content that caused them:\n#{stray.first(8).map(&:inspect).join("\n")}"
    assert_operator LOGGED.size, :>=, HOSTILE.size, "the failures were logged"
  end
end
