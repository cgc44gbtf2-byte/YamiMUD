# frozen_string_literal: true

# Shared helpers for the notes system's tests: an engine with the notes
# pack, the clocks on the test's time, players with sessions that record
# lines, GMCP and pushed handlers (the editor), commands run as typed.
module NotesSupport
  include YamiMUD
  include TestSupport

  PACKS = %w[example worldkit notes].freeze

  Sess = Struct.new(:lines, :character, :gmcps, :role, :handlers) do
    def send_line(l) = lines << YamiMUD::ANSI.strip(l.to_s)
    def send_text(t) = lines << YamiMUD::ANSI.strip(t.to_s)
    def account = Struct.new(:role, :name).new(role || "player", character&.name.to_s.downcase)
    def gmcp(pkg, data) = gmcps << [pkg, data]
    def gmcp?(_pkg) = true
    def idle_seconds = 0
    def handler = handlers.last
    def needs_prompt! = nil

    def push_handler(h)
      handlers << h
      h.enter(self) if h.respond_to?(:enter)
    end

    def pop_handler
      h = handlers.pop
      h.leave(self) if h.respond_to?(:leave)
      h
    end

    # A line typed while a handler (the editor) is open.
    def type(line) = handler.handle(self, line)
  end

  ERRORS = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      ERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(4).join("\n  ")}" if context.to_s.match?(/\Anotes|\Acommand '(boards?|note|journal|read|write|sign|seal|unseal|copy|notemod|boardadmin)'/)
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
    assert_empty errs, "exceptions in notes code"
    super
  end

  def pack(name, source)
    dir = File.join(@root, "content", name)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "pack.rb"), source)
  end

  def nboot(packs = PACKS, extra = {}, hot: false)
    cfg = Config.deep_merge({ "game" => { "content_packs" => packs, "start_room" => "sanctum:hall", "strict_content" => true } }, extra)
    @engine = Engine.new(build_config(@root, cfg))
    @engine.define_singleton_method(:resuming_copyover?) { true } if hot
    @engine.scheduler.instance_variable_set(:@clock, -> { @t })
    @engine.notes.clock = -> { 1_800_000_000.0 + @t }
    @engine.boot!
    @ns = @engine.notes
    @world = @engine.world
    @engine
  end

  def restart(packs = PACKS, extra = {}, hot: false)
    @ns.flush(force: true) unless hot && @skip_flush
    @engine.shutdown!
    nboot(packs, extra, hot: hot)
  end

  # Time passes; background writes finish and their callbacks run (as the
  # game loop would run them).
  def advance(dt)
    @t += dt
    @engine.scheduler.run_due
    @engine.store.writer&.flush
    @engine.completions.drain
  end

  def room(id = "sanctum:hall") = @world.room(id)

  def player(name, room_id = "sanctum:hall", online: true, role: nil)
    c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    @world.place_character(c, room(room_id))
    heard = []
    c.define_singleton_method(:send_text) { |t| heard << ANSI.strip(t.to_s) }
    c.define_singleton_method(:heard) { heard }
    c.session = Sess.new([], c, [], role, []) if online
    @engine.players.save(c) if @engine.players.respond_to?(:save)
    c
  end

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

  def board(id) = @ns.defs.board(id.to_s)
end
