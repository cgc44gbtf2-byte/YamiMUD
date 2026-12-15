# frozen_string_literal: true

require_relative "territory_support"

# Shared helpers for the warfare tests: an engine with the warfare pack
# (the territory system under it, the economy for costs and rewards), every
# clock on the test's time, players who log in, commands run as typed, and
# exceptions in warfare code failing the test.
module WarfareSupport
  include TerritorySupport

  WPACKS = %w[example worldkit rpg resources equipment economy warfare].freeze

  WERRORS = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      if context.to_s.match?(/\Awar|\Acommand '(faction|factions|diplomacy|war|wars|waradmin)'/)
        WERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(8).join("\n  ")}"
      end
      super
    end
  end)

  def setup
    WERRORS.clear
    super
  end

  def teardown
    errs = WERRORS.dup
    WERRORS.clear
    super
    assert_empty errs, "exceptions in warfare code"
  end

  def wboot(packs = WPACKS, extra = {}, hot: false)
    @t ||= 0.0
    orig = method(:xboot)
    cfg = YamiMUD::Config.deep_merge({ "game" => { "content_packs" => packs, "start_room" => "sanctum:hall", "strict_content" => true } }, extra)
    @engine = YamiMUD::Engine.new(build_config(@root, cfg))
    @engine.define_singleton_method(:resuming_copyover?) { true } if hot
    @engine.scheduler.instance_variable_set(:@clock, -> { @t })
    @engine.extraction.clock = -> { 1_800_000_000.0 + @t }
    @engine.territories.clock = -> { 1_800_000_000.0 + @t }
    @engine.properties.clock = -> { 1_800_000_000.0 + @t }
    @engine.warfare.clock = -> { 1_800_000_000.0 + @t }
    @engine.boot!
    @world = @engine.world
    @ts = @engine.territories
    @ws = @engine.warfare
    _ = orig
    @engine
  end

  def wrestart(packs = WPACKS, extra = {}, hot: false)
    @engine.save_all!
    @engine.shutdown!
    wboot(packs, extra, hot: hot)
  end

  def f(id) = @ws.faction(id)

  # Time passes and the warfare tick runs (as the scheduler would).
  def advance(seconds, step: nil)
    step ||= @ws.policy("tick").to_f
    left = seconds.to_f
    while left.positive?
      dt = [step, left].min
      @t += dt
      left -= dt
      @ws.tick!
    end
  end

  def staff!(c, role = "admin") = c.session.role = role

  def offline!(c) = c.session = nil
  def online!(c) = c.session = NotesSupport::Sess.new([], c, [], nil, [])

  # Two sides ready: Alice leads a player company allied with no one;
  # Bob enlists in the Vale Compact; the League declares on the Compact.
  def league_vs_compact!(alice: "Alice", bob: "Bob")
    a = player(alice, "front:camp_north")
    b = player(bob, "front:camp_south")
    @ws.apply!(a, f("ashford"))
    @ws.apply!(b, f("valecompact"))
    # (the content factions' players start at the lowest rank: staff give Alice the say)
    m = f("ashford")["members"][a.id]
    m["rank"] = @ws.leader_rank(f("ashford"))["id"]
    [a, b]
  end
end
