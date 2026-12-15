# frozen_string_literal: true

require_relative "warfare_support"

# Shared helpers for the construction tests: an engine with the
# construction pack (property, territory and warfare under it, the economy
# for materials in escrow and money), every clock on the test's time,
# players who log in, commands run as typed, and exceptions in
# construction code failing the test.
module ConstructionSupport
  include WarfareSupport

  CPACKS = %w[example worldkit rpg resources equipment economy property warfare construction].freeze
  TIMBER = "reach:timber"
  STONE = "reach:stone"
  FITTINGS = "reach:fittings"

  CERRORS = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      if context.to_s.match?(/\Aconstruction|\Acommand '(build|structures|structure|buildadmin)'/)
        CERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(8).join("\n  ")}"
      end
      super
    end
  end)

  def setup
    CERRORS.clear
    super
  end

  def teardown
    errs = CERRORS.dup
    CERRORS.clear
    super
    assert_empty errs, "exceptions in construction code"
  end

  def cboot(packs = CPACKS, extra = {}, hot: false)
    wboot(packs, extra, hot: hot)
    @cs = @engine.construction
    @cs.clock = -> { 1_800_000_000.0 + @t }
    @cs.instance_variable_set(:@last_tick, @cs.now)
    @ps = @engine.properties
    @engine
  end

  def crestart(packs = CPACKS, extra = {}, hot: false)
    @engine.save_all!
    @engine.shutdown!
    cboot(packs, extra, hot: hot)
  end

  # Time passes and the construction tick runs (as the scheduler would).
  def elapse(seconds, step: nil)
    step ||= @cs.policy("tick").to_f
    left = seconds.to_f
    while left.positive?
      dt = [step, left].min
      @t += dt
      left -= dt
      @cs.tick!
    end
  end

  # Money in the world's default currency.
  def cur = @engine.economy.default_currency(nil)
  def coins(c) = @engine.economy.carried(c, cur)
  def give_coins(c, n) = @engine.economy.issue(to: c, cur: cur, amount: n, source: "test", force: true)

  # A character who leaves the game (saved, out of the world) and comes back.
  def leave!(c)
    @engine.save_all!
    @world.extract_character(c)
    c
  end

  def back!(name, room_id)
    c = reload_player(name, room_id)
    @engine.events.publish(:character_login, character: c, session: c.session)
    c
  end

  def bp(id) = @cs.defs.blueprint(id)
  def st(id) = @cs.structure(id)
  def pj(id) = @cs.project(id)
  def builder(name = "Alice", room_id = "reach:north_lot", **mats)
    c = player(name, room_id)
    give(c, "reach:hammer")
    mats.each { |k, n| give(c, "reach:#{k}", n) }
    c
  end

  # Works a project until its current stage needs no more work (the
  # breather between spells of work passes each time).
  def labour(c, p, max: 200)
    max.times do
      s = @cs.current_stage(p)
      break if p["status"] != "active" || s.nil? || @cs.stage_worked?(s) || !@cs.stage_supplied?(s)

      @t += @cs.policy("work_seconds").to_f + 0.01
      @cs.work!(c, p)
    end
  end

  # Plans, starts, supplies and works a blueprint through to the end.
  def raise!(c, blueprint, dir = nil, **opts)
    p = @cs.plan!(c, bp(blueprint), c.room, dir: dir, **opts)
    finish!(c, p)
  end

  def finish!(c, p)
    @cs.start!(c, p) if p["status"] == "planned"
    50.times do
      break unless p["status"] == "active"

      s = @cs.current_stage(p)
      @cs.contribute!(c, p) unless @cs.stage_supplied?(s)
      labour(c, p)
      if p["status"] == "active" && (s = @cs.current_stage(p)) && s["ready_at"]
        @t = [@t, s["ready_at"].to_f - 1_800_000_000.0].max + 0.01
        @cs.tick!
      end
    end
    p["result"] ? st(p["result"]) : p
  end

  def wstate = @cs.instance_variable_get(:@state)
end
