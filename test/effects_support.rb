# frozen_string_literal: true

require_relative "appearance_support"

# Shared helpers for appearance effects tests (0.25.0): the engine with
# appearance, vehicles, economy, advancement and the effects pack, the
# scheduler and game clock on the test's time, people who remember what
# they were told, and event recording.
module EffectsSupport
  include AppearanceSupport

  FX_PACKS = %w[example worldkit rpg resources equipment combat appearance vehicles economy advancement effects].freeze

  def fxboot(extra = [])
    cfg = Config.deep_merge({ "game" => { "content_packs" => FX_PACKS + extra, "start_room" => "sanctum:hall", "strict_content" => true } }, {})
    @engine = Engine.new(build_config(@root, cfg))
    @engine.scheduler.instance_variable_set(:@clock, -> { @t })
    @engine.rpg.clock = -> { 1_800_000_000.0 + @t }
    @engine.boot!
    @c = @engine.combat
    @rpg = @engine.rpg
    @g = @engine.gear
    @world = @engine.world
    @eco = @engine.economy
    @a = @engine.appearance
    @vs = @engine.vehicles
    @c.use_clock!(-> { @t })
    @a.rng = Dice.new(0.99)
    @engine
  end

  def restart(extra = [])
    @engine.shutdown!
    fxboot(extra)
  end

  def advance(dt)
    @t += dt
    @engine.scheduler.run_due
  end

  def room = @world.room("wardrobe:dressing")
  def hero(name = "Aria", pres = "woman") = person(name, attrs: { "presentation" => pres }).tap { |c| @rpg.set_base(c, :strength, 40) }
  def ids(list) = list.map(&:id)
  def own_ids(e) = @a.wearer_effects(e).reject(&:item).map(&:id)
  def seen_ids(e, o) = @a.visible_effects(e, o).map { |x, _| x.id }
  def spawn(proto, where = room) = @world.spawn(proto, into: where)

  def watch(*names)
    seen = Hash.new { |h, k| h[k] = [] }
    names.each { |ev| @engine.events.subscribe(ev, owner: :test) { |e| seen[ev] << e } }
    seen
  end
end
