# frozen_string_literal: true

require_relative "combat_support"

# Shared helpers for mount and vehicle tests: the engine booted with the
# default packs plus "vehicles", one virtual clock driving the scheduler
# (vehicle movement, power, autonomy) and the combat timeline.
module VehicleSupport
  include CombatSupport

  # Exceptions inside vehicle tasks and events are logged (the game goes
  # on); in tests they are failures, like combat's.
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      if context.to_s.match?(/vehicle|:vehicles/)
        CombatSupport::ERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(4).join("\n  ")}"
      end
      super
    end
  end)

  VPACKS = %w[example worldkit rpg resources equipment combat vehicles].freeze

  # Deterministic: no combat randomness, mounts always cooperate.
  FIXED = <<~RUBY
    combat_policy random: 0, crit: { enabled: false }
    vehicle_formula(:cooperation) { |_chance, _mount, _rider, _api| 1.0 }
  RUBY

  # Always 0.0: every chance roll succeeds (taming).
  class Lucky
    def rand(*) = 0.0
  end

  def vboot(extra_packs = [], extra_config = {}, fixed: true)
    pack("vfixed", FIXED) if fixed
    packs = VPACKS + (fixed ? %w[vfixed] : []) + extra_packs
    cfg = Config.deep_merge({ "game" => { "content_packs" => packs, "start_room" => "sanctum:hall", "strict_content" => true } },
                            extra_config)
    @engine = Engine.new(build_config(@root, cfg))
    @engine.scheduler.instance_variable_set(:@clock, -> { @t })
    yield @engine if block_given? # (before boot: stubs)
    @engine.boot!
    @c = @engine.combat
    @rpg = @engine.rpg
    @g = @engine.gear
    @v = @engine.vehicles
    @world = @engine.world
    @c.use_clock!(-> { @t })
    @rpg.clock = -> { 1_800_000_000.0 + @t }
    @c.seed_source = ->(_id) { 4242 }
    @v.rng = Lucky.new
    @engine
  end

  # Advances virtual time, running scheduler tasks and combat as they fall due.
  def tick(seconds, step: 0.25)
    stop = @t + seconds
    while @t < stop - 1e-9
      @t = [@t + step, stop].min
      @engine.scheduler.run_due
      @c.run_timeline(@t) if @c.enabled?
    end
  end

  def mp(key) = @world.room("motorpool:#{key}")

  def vchar(name = "Aria", key = "yard", stats: nil) = char(name, room_id: "motorpool:#{key}", stats: stats)

  def vspawn(proto, key = "yard", owner: nil)
    v = @world.spawn("motorpool:#{proto}", into: mp(key))
    @v.prepare(v) if @v.controllable?(v)
    @v.set_owner(v, owner) if owner
    v
  end

  # Drives one step and waits for the arrival.
  def go(v, dir, by: nil)
    plan = @v.drive(v, dir, by: by)
    tick(plan.seconds + 0.3)
    plan
  end

  def val(e, stat) = @rpg.value(e, stat).to_f
  def res(e, r) = @rpg.resource_value(e, r).to_f

  # Runs a command line as `actor`; returns what it printed (or the error).
  def cmd(actor, line)
    out = []
    sess = Struct.new(:lines) do
      def send_line(l) = lines << YamiMUD::ANSI.strip(l.to_s)
      def account = nil
      def character = nil
    end.new(out)
    verb, args = line.split(" ", 2)
    command = @engine.commands.lookup(verb, "owner") or return "no command #{verb}"
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: command, verb: verb, args: args.to_s)
    begin
      command.handler.call(ctx)
    rescue CommandError => e
      out << "ERR #{e.message}"
    end
    out.join("\n")
  end
end
