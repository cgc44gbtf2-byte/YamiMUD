# frozen_string_literal: true

# Shared helpers for combat tests: the engine booted with the default
# packs, time driven by a virtual clock (the same Timeline the live game
# drives from the scheduler), deterministic packs, characters, NPCs and a
# non-actor combatant (a machine).
module CombatSupport
  include YamiMUD
  include TestSupport

  # Exceptions inside combat events are logged, not raised (the game goes
  # on); in tests every one of them is a failure.
  ERRORS = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      ERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(4).join("\n  ")}" if context.to_s.match?(/\A(combat|vehicles|condition|crafting|gear)\b/)
      super
    end
  end)

  PACKS = %w[example rpg resources equipment combat].freeze

  # A combatant that is neither a character nor an NPC (a machine): the
  # combat system asks for capabilities, never for classes.
  class Machine < YamiMUD::Entity
    include YamiMUD::ContainerBehavior

    def self.kind = "machine"
    def combatant? = true
    def send_text(text) = (@heard ||= []) << text
    def heard = @heard || []
  end

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0.0
  end

  def teardown
    @engine.shutdown! if @engine && @engine.state != :stopped
    errs = ERRORS.dup
    ERRORS.clear
    assert_empty errs, "exceptions in combat events"
    super
  end

  def pack(name, source)
    dir = File.join(@root, "content", name)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "pack.rb"), source)
  end

  def boot(packs = PACKS, extra = {})
    cfg = Config.deep_merge({ "game" => { "content_packs" => packs, "start_room" => "sanctum:hall" } }, extra)
    @engine = Engine.new(build_config(@root, cfg)).boot!
    @c = @engine.combat
    @rpg = @engine.rpg
    @g = @engine.gear
    @world = @engine.world
    @c.use_clock!(-> { @t })
    @rpg.clock = -> { 1_800_000_000.0 + @t }
    @c.seed_source = ->(_id) { 4242 }
    @engine
  end

  # Deterministic combat (no randomness) for exact checks.
  def fixed(extra = "")
    pack("fixed", "combat_policy random: 0, crit: { enabled: false }#{extra}\n")
    boot(PACKS + %w[fixed])
  end

  def run_until(t)
    while (n = @c.timeline.next_at) && n <= t
      @t = n
      @c.run_timeline(@t)
    end
    @t = t
  end

  def run_for(seconds) = run_until(@t + seconds)

  def room(id = "arena:yard") = @world.room(id)

  def char(name = "Aria", room_id: "arena:yard", stats: nil)
    c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    @world.place_character(c, room(room_id))
    @rpg.ensure_stats(c, stats)
    heard = []
    c.define_singleton_method(:send_text) { |t| heard << ANSI.strip(t.to_s) }
    c.define_singleton_method(:heard) { heard }
    c
  end

  def npc(proto = "arena:sparrer", room_id: "arena:yard")
    @world.spawn(proto, into: room(room_id))
  end

  def machine(name = "a war machine", room_id: "arena:yard", stats: nil)
    m = Machine.new(id: "m-#{name.split.last}", name: name, keywords: name.split)
    @world.register(m)
    m.move_to(room(room_id))
    @rpg.ensure_stats(m, stats)
    m
  end

  def hp(e) = @rpg.resource_value(e, :health).to_f
  def sta(e) = @rpg.resource_value(e, :stamina).to_f
  def set_stat(e, s, v) = @rpg.set_base(e, s, v)
  def wield(e, proto) = @g.equip(e, @world.spawn(proto, into: e), force: true)

end
