# frozen_string_literal: true

# Shared helpers for the party system's tests (1.0.0): an engine with the
# parties pack and the systems it works with, every clock on the test's
# time, players with sessions (online, idle as the test says, GMCP
# recorded), commands run as typed, and event recording.
module PartySupport
  include YamiMUD
  include TestSupport

  PACKS = %w[example worldkit rpg resources equipment combat appearance vehicles economy companions parties].freeze

  Sess = Struct.new(:lines, :character, :gmcps, :idle, :role) do
    def send_line(l) = lines << YamiMUD::ANSI.strip(l.to_s)
    def account = Struct.new(:role, :name).new(role || "player", character&.name.to_s.downcase)
    def gmcp(pkg, data) = gmcps << [pkg, data]
    def idle_seconds = idle || 0
  end

  ERRORS = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      ERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(4).join("\n  ")}" if context.to_s.match?(/\Aparty|\Aparties|\Acombat/)
      super
    end
  end)

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0.0
  end

  def teardown
    @engine.shutdown! if @engine && @engine.state != :stopped
    errs = ERRORS.dup
    ERRORS.clear
    assert_empty errs, "exceptions in party code"
    super
  end

  def pack(name, source)
    dir = File.join(@root, "content", name)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "pack.rb"), source)
  end

  def pboot(packs = PACKS, extra = {}, hot: false)
    cfg = Config.deep_merge({ "game" => { "content_packs" => packs, "start_room" => "sanctum:hall", "strict_content" => true } }, extra)
    @engine = Engine.new(build_config(@root, cfg))
    @engine.define_singleton_method(:resuming_copyover?) { true } if hot
    @engine.scheduler.instance_variable_set(:@clock, -> { @t })
    @engine.rpg.clock = -> { 1_800_000_000.0 + @t }
    @engine.parties.clock = -> { 1_800_000_000.0 + @t }
    @engine.boot!
    @ps = @engine.parties
    @c = @engine.combat
    @c.use_clock!(-> { @t }) if @c.respond_to?(:use_clock!)
    @c.seed_source = ->(_id) { 4242 } if @c.respond_to?(:seed_source=)
    @rpg = @engine.rpg
    @g = @engine.gear
    @world = @engine.world
    @eco = @engine.economy
    @engine
  end

  def restart(packs = PACKS, extra = {}, hot: false)
    @ps.save(force: true)
    @engine.shutdown!
    pboot(packs, extra, hot: hot)
  end

  def advance(dt)
    @t += dt
    @engine.scheduler.run_due
  end

  # Combat's own timeline (actions take time), then everything else.
  def combat_for(seconds)
    stop = @t + seconds
    while (n = @c.timeline.next_at) && n <= stop
      @t = n
      @c.run_timeline(@t)
    end
    @t = stop
    @engine.scheduler.run_due
  end

  def room(id = "arena:yard") = @world.room(id)

  def player(name, room_id = "arena:yard", online: true)
    c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    @world.place_character(c, room(room_id))
    @rpg.ensure_stats(c, nil)
    heard = []
    c.define_singleton_method(:send_text) { |t| heard << ANSI.strip(t.to_s) }
    c.define_singleton_method(:heard) { heard }
    c.session = Sess.new([], c, [], 0) if online
    c
  end

  def npc(proto = "arena:dummy", room_id = "arena:yard") = @world.spawn(proto, into: room(room_id))

  def act(c, line)
    s = c.session
    s.lines.clear
    verb, args = line.split(" ", 2)
    cmd = @engine.commands.lookup(verb, s.account.role) or return "Huh?"
    ctx = Commands::Context.new(engine: @engine, session: s, actor: c, command: cmd, verb: verb, args: args.to_s)
    @engine.dispatcher.execute(ctx)
    s.lines.join("\n")
  end

  def watch(*names)
    seen = Hash.new { |h, k| h[k] = [] }
    names.each { |ev| @engine.events.subscribe(ev, owner: :test) { |e| seen[ev] << e } }
    seen
  end

  def raises(pattern, &blk)
    e = assert_raises(ValidationError, &blk)
    assert_match pattern, e.message
    e
  end

  # A party of the given players, the first leading.
  def party_of(*chars)
    lead, *rest = chars
    rest.each do |c|
      @ps.invite(lead, c)
      @ps.accept(c)
    end
    @ps.party_of(lead) || @ps.create(lead)
  end

  def go_offline(c)
    s = c.session
    c.session = nil
    @engine.events.publish(:character_logout, character: c)
    s
  end

  def come_back(c, s = nil)
    c.session = s || Sess.new([], c, [], 0)
    @engine.events.publish(:character_login, character: c, session: c.session)
  end
end
