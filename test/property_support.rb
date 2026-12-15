# frozen_string_literal: true

require_relative "territory_support"

# Shared helpers for the property tests: an engine with the property pack
# (with the economy and territory), the clocks on the test's time, players
# who log in, commands run as typed, and exceptions in property code
# failing the test.
module PropertySupport
  include TerritorySupport

  PACKS = %w[example worldkit rpg resources equipment economy territory property].freeze

  PERRORS = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      if context.to_s.match?(/\Aproperty|\Acommand '(property|properties|propertyadmin|open|close|lock|unlock|get|drop|put)'/)
        PERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(6).join("\n  ")}"
      end
      super
    end
  end)

  def setup
    PERRORS.clear
    super
  end

  def teardown
    errs = PERRORS.dup
    PERRORS.clear
    super
    assert_empty errs, "exceptions in property code"
  end

  # The lane inside a territory (its taxes and construction policy).
  WARD = <<~RUBY
    territory :lane_ward, type: :region, name: "The Lane Ward", areas: %w[estates], controller: "faction:wardens", treasury: "ward",
                          policies: { construction: :public, machines: :public }
  RUBY

  def pboot(extra = nil, packs: PACKS, ward: true, hot: false, cfg: {})
    src = (ward ? WARD : "") + extra.to_s
    list = packs.dup
    unless src.empty?
      pack("ptest", src)
      list += %w[ptest]
    end
    @ppacks = list
    tboot(list, cfg, hot: hot)
    @ps = @engine.properties
  end

  def prestart(hot: false)
    @engine.save_all!
    @engine.shutdown!
    tboot(@ppacks, {}, hot: hot)
    @ps = @engine.properties
  end

  def pr(id) = @ps.estate(id)
  def rose = pr("rose_cottage")

  def owner(name = "Alice", prop = "rose_cottage", money: 2000)
    c = player(name, "estates:lane")
    give_money(c, money)
    @ps.grant!(nil, pr(prop), { "c:#{c.id}" => 100.0 })
    c
  end

  def to(c, room_id) = @world.move_actor(c, room(room_id))
  def acct(p, cur = "crowns") = @ps.balance(p, cur)
end
