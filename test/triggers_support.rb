# frozen_string_literal: true

require_relative "test_helper"

# A small world for conditions, triggers and timers (docs/TRIGGERS.md): a
# booted engine without its loop, players without a network, and a clock the
# test moves.
module TriggersSupport
  include YamiMUD

  FakeAccount = Struct.new(:role, :name) do
    def allowed?(cap) = YamiMUD::Permissions.allowed?(role, cap)
  end

  class FakeSession
    attr_reader :lines, :account, :character
    attr_accessor :draft_area, :draft_cursor, :draft_geo

    def initialize(actor, role)
      @character = actor
      @account = FakeAccount.new(role, actor.name.downcase)
      @lines = []
    end

    def id = 1
    def closed? = false
    def web_ui = nil
    def tagged(_tag) = yield
    def send_line(l = "") = @lines << YamiMUD::ANSI.strip(l.to_s)
    def gmcp(*) = nil
    def gmcp?(*) = false
    def text = @lines.join("\n")
  end

  PACKS = %w[rpg resources equipment combat skills worldkit].freeze

  def boot(extra = {}, packs: PACKS, root: nil)
    @root ||= root || tmpdir.tap { |r| FileUtils.cp_r(File.join(ROOT, "content"), r) }
    base = { "game" => { "content_packs" => packs, "start_room" => "t:a" }, "ai" => { "enabled" => false } }
    @engine = Engine.new(build_config(@root, Config.deep_merge(base, extra))).boot!
    @world = @engine.world
    @t = @engine.triggers
    @timers = @engine.timers
    @cond = @engine.conditions
    @area = @world.areas["t"]
    return @engine if @world.room("t:b")

    @a = @world.room("t:a")
    @b = @world.create_room(@area, "b", "Room B")
    @c = @world.create_room(@area, "c", "Room C")
    @world.link(@a, "east", @b)
    @world.link(@b, "west", @a)
    @world.link(@b, "east", @c)
    @world.link(@c, "west", @b)
    @world.geo_changed!
    @engine
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def proto(key, data = {}, kind: "item")
    @world.prototype("t:#{key}") || @world.create_prototype(@area, key, kind, { "name" => "a #{key.tr('_', ' ')}", "keywords" => key.split("_") }.merge(data))
  end

  def item(key, into: @a, **data)
    proto(key, data.transform_keys(&:to_s))
    @world.spawn("t:#{key}", into: into)
  end

  def npc(key, into: @a, **data)
    proto(key, data.transform_keys(&:to_s), kind: "npc")
    @world.spawn("t:#{key}", into: into)
  end

  def player(name = "Ann", room = @a, role: "player")
    c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    @world.place_character(c, room)
    @engine.rpg.ensure_stats(c) if @engine.rpg.enabled?
    c.session = FakeSession.new(c, role)
    c
  end

  # Types a line as `actor`; answers what they were told by it.
  def type(actor, line)
    sess = actor.session
    n = sess.lines.size
    role = sess.account.role
    verb, args = line.split(" ", 2)
    command = @engine.commands.lookup(verb, role) or return "Huh?"
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: command, verb: verb, args: args.to_s)
    @engine.instance_variable_get(:@dispatcher).execute(ctx)
    sess.lines.drop(n).join("\n")
  end

  # A record in the area (where: :global for a global one), and the game
  # told about it.
  def record(type, id, data = nil, where: @area, **rest)
    data ||= rest
    recs = where == :global ? @world.geography.records : where.records
    (recs[type] ||= {})[id] = Records.check(type, data.transform_keys(&:to_s))
    @engine.world_definitions_changed
  end

  def trigger(id, data = nil, where: @area, **rest)
    record("trigger", id, data || rest, where: where)
    t = @t.find(where == :global ? id : "#{@area.key}:#{id}")
    assert_nil t.error, "trigger #{id}"
    t
  end

  def timer(id, data = nil, where: @area, **rest)
    record("timer", id, data || rest, where: where)
    t = @timers.definition(where == :global ? id : "#{@area.key}:#{id}")
    assert_nil t.error, "timer #{id}"
    t
  end

  # The wall clock of triggers and timers, which tests may move.
  module MovedClock
    class << self
      attr_accessor :ahead
    end
    def now = super + MovedClock.ahead.to_f
  end
  YamiMUD::Triggers::System.prepend(MovedClock)
  YamiMUD::Timers::System.prepend(MovedClock)

  def setup
    super
    MovedClock.ahead = 0
  end

  # Time passes while the game runs.
  def later(seconds)
    MovedClock.ahead += seconds
    sch = @engine.scheduler
    unless sch.instance_variable_defined?(:@test_ahead)
      mono = sch.instance_variable_get(:@clock)
      sch.instance_variable_set(:@test_ahead, 0)
      sch.instance_variable_set(:@clock, -> { mono.call + sch.instance_variable_get(:@test_ahead) })
    end
    sch.instance_variable_set(:@test_ahead, sch.instance_variable_get(:@test_ahead) + seconds)
    sch.run_due
  end

  def save! = @engine.save_all!
end
