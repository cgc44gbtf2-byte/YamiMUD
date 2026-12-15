# frozen_string_literal: true

require_relative "extraction_support"

# Shared helpers for the territory tests: an engine with the territory
# pack (and the economy, for costs and fees), the clocks on the test's
# time, players who log in, commands run as typed, and exceptions in
# territory code failing the test.
module TerritorySupport
  include ExtractionSupport

  PACKS = %w[example worldkit rpg resources equipment economy territory].freeze
  WITH_EXTRACTION = %w[example worldkit rpg resources equipment economy extraction territory].freeze

  TERRORS = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      if context.to_s.match?(/\Aterritor|\Acommand '(territory|territories|territoryadmin)'/)
        TERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(6).join("\n  ")}"
      end
      super
    end
  end)

  def setup
    TERRORS.clear
    super
  end

  def teardown
    errs = TERRORS.dup
    TERRORS.clear
    super
    assert_empty errs, "exceptions in territory code"
  end

  def tboot(packs = PACKS, extra = {}, hot: false)
    xboot(packs, extra, hot: hot)
    @ts = @engine.territories
    @engine
  end

  def trestart(packs = PACKS, extra = {}, hot: false)
    @engine.save_all!
    @engine.shutdown!
    tboot(packs, extra, hot: hot)
  end

  # (xboot with the territory clock set before the boot works anything out)
  def xboot(packs = ExtractionSupport::PACKS, extra = {}, hot: false, seed: 7)
    cfg = YamiMUD::Config.deep_merge({ "game" => { "content_packs" => packs, "start_room" => "sanctum:hall", "strict_content" => true } }, extra)
    @engine = YamiMUD::Engine.new(build_config(@root, cfg))
    @engine.define_singleton_method(:resuming_copyover?) { true } if hot
    @engine.scheduler.instance_variable_set(:@clock, -> { @t })
    @engine.notes.clock = -> { 1_800_000_000.0 + @t }
    @ex = @engine.extraction
    @ex.clock = -> { 1_800_000_000.0 + @t }
    @ex.rng = Random.new(seed)
    @engine.territories.clock = -> { 1_800_000_000.0 + @t }
    @engine.properties.clock = -> { 1_800_000_000.0 + @t }
    @engine.boot!
    @ns = @engine.notes
    @world = @engine.world
    @engine
  end

  def t(id) = @ts.holding(id)

  # The Wardens as a faction record, with ranks (Captain is an officer
  # rank in the territory pack's policy).
  def wardens_faction!
    @world.geography.records["faction"] = { "wardens" => { "name" => "The Wardens", "ranks" => ["Recruit:0", "Captain:250"],
                                                          "allies" => [], "rivals" => [] } }
    @engine.world_definitions_changed
  end

  def crowns(c) = @engine.economy.carried(c, "crowns")

  def give_money(c, n, cur = "crowns")
    @engine.economy.issue(to: c, cur: cur, amount: n, source: "test", force: true)
  end

  def treasury(h, cur = "crowns") = @ts.treasury_balance(h, cur)

  def warden(name = "Wendy", room_id = "marches:crossroads", rank: 300)
    c = player(name, room_id)
    c["faction"] = "wardens"
    c.adjust_reputation("wardens", rank)
    c
  end

  def hours(n) = advance(n * 3600.0)

  # Moves through an exit as typed.
  def go(c, dir) = act(c, dir)
end
