# frozen_string_literal: true

require_relative "notes_support"

# Shared helpers for the extraction tests: an engine with the extraction
# pack (and what it works with), the clocks on the test's time, players
# with sessions that record lines and GMCP, commands run as typed, and
# exceptions in extraction code failing the test.
module ExtractionSupport
  include NotesSupport

  PACKS = %w[example worldkit rpg resources equipment extraction].freeze

  XERRORS = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      if context.to_s.match?(/\Aextraction|\Acommand '(deposits|resources|mine|chop|quarry|fish|gather|salvage|replant|survey|prospect|extract|extraction|stop|machine|depositadmin|inspect)'/)
        XERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(5).join("\n  ")}"
      end
      super
    end
  end)

  def setup
    XERRORS.clear
    super
  end

  def teardown
    errs = XERRORS.dup
    XERRORS.clear
    super
    assert_empty errs, "exceptions in extraction code"
  end

  # (as NotesSupport#nboot, with the extraction clock and dice set before
  # the boot loads and works anything out)
  def xboot(packs = PACKS, extra = {}, hot: false, seed: 7)
    cfg = YamiMUD::Config.deep_merge({ "game" => { "content_packs" => packs, "start_room" => "sanctum:hall", "strict_content" => true } }, extra)
    @engine = YamiMUD::Engine.new(build_config(@root, cfg))
    @engine.define_singleton_method(:resuming_copyover?) { true } if hot
    @engine.scheduler.instance_variable_set(:@clock, -> { @t })
    @engine.notes.clock = -> { 1_800_000_000.0 + @t }
    @ex = @engine.extraction
    @ex.clock = -> { 1_800_000_000.0 + @t }
    @ex.rng = Random.new(seed)
    @engine.boot!
    @ns = @engine.notes
    @world = @engine.world
    @engine
  end

  def xrestart(packs = PACKS, extra = {}, hot: false, seed: 7)
    @engine.save_all!
    @engine.shutdown!
    xboot(packs, extra, hot: hot, seed: seed)
  end

  # A command as typed: what the session got and what the character heard.
  def act(c, line)
    c.heard.clear
    out = super
    [out, *c.heard].join("\n")
  end

  # Players log in (their statistics and resources start).
  def player(name, room_id = "sanctum:hall", online: true, role: nil, login: true)
    c = super(name, room_id, online: online, role: role)
    @engine.events.publish(:character_login, character: c, session: c.session) if online && login
    c
  end

  # The character as saved (with the items they had), back in the world,
  # as a hot reboot restores them.
  def reload_player(name, room_id)
    c = @engine.players.load(name) or raise "no saved #{name}"
    @world.place_character(c, room(room_id))
    heard = []
    c.define_singleton_method(:send_text) { |t| heard << YamiMUD::ANSI.strip(t.to_s) }
    c.define_singleton_method(:heard) { heard }
    c.session = NotesSupport::Sess.new([], c, [], nil, [])
    c
  end

  def dep(id) = @ex.deposit_by_id(id)
  def qty(id) = @ex.quantity(id)

  def give(c, proto, n = 1)
    items = Array.new(n) { @world.spawn(proto, into: c) }
    @engine.gear.inventory_changed(c) if @engine.gear.enabled?
    items.last
  end

  def count_of(c, proto) = c.items.select { |i| i.proto_id == proto }.sum { |i| YamiMUD::Gear::ItemData.qty(i) }
  def floor_count(room_id, proto) = room(room_id).contents.select { |i| i.is_a?(YamiMUD::Item) && i.proto_id == proto }.sum { |i| YamiMUD::Gear::ItemData.qty(i) }

  def miner(name = "Alice", room_id = "wilds:quarry", **kw)
    c = player(name, room_id, **kw)
    give(c, "wilds:pickaxe")
    c
  end

  # Runs every due cycle (each cycle's seconds, a few at a time).
  def work(seconds = 120, step: 1)
    (seconds / step).to_i.times { advance(step) }
  end

  def heard(c) = (c.heard + c.session.lines).join("\n")

  # Every unit there is: in the deposit, carried, on the floor.
  def ore_total(c, room_id = "wilds:quarry")
    count_of(c, "wilds:iron_ore") + count_of(c, "wilds:copper_ore") + floor_count(room_id, "wilds:iron_ore") +
      floor_count(room_id, "wilds:copper_ore")
  end
end
