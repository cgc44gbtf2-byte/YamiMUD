# frozen_string_literal: true

require_relative "effects_support"

# Shared helpers for companion tests (0.26.0): the engine with every pack
# companions use (statistics, resources, equipment, combat, appearance,
# vehicles, economy) and the companions pack, the scheduler, the game clock
# and combat on the test's time, seeded chances, owners with money and
# energy, commands run as a player would, event recording, and checks
# that every companion is indexed once and owned by one owner.
module CompanionSupport
  include EffectsSupport

  CPACKS = %w[example worldkit rpg resources equipment combat appearance vehicles economy companions].freeze

  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      if context.to_s.match?(/companion/)
        CombatSupport::ERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(4).join("\n  ")}"
      end
      super
    end
  end)

  def cboot(extra_packs = [], config: {})
    cfg = Config.deep_merge({ "game" => { "content_packs" => CPACKS + extra_packs, "start_room" => "sanctum:hall", "strict_content" => true } },
                            config)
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
    @cs = @engine.companions
    @c.use_clock!(-> { @t })
    @c.seed_source = ->(_id) { 4242 }
    @a.rng = Dice.new(0.99)
    @cs.rng = Dice.new(0.1) # (chances succeed, obedience holds)
    @vs.rng = Dice.new(0.0) # (mounts cooperate: the vehicle system's own roll)
    @engine
  end

  def crestart(extra_packs = [])
    @engine.save_world! if @engine.respond_to?(:save_world!)
    @engine.shutdown!
    cboot(extra_packs)
  end

  def croom(key = "stable") = @world.room("companions:#{key}")

  # The cub "tame cub" finds first (the den's reset keeps two there).
  def den_cub = Targeting.find(croom("den").contents.select { |c| c.is_a?(Mobile) }, "cub")

  # An owner with money and energy, a session-less character whose heard
  # text is kept.
  def owner(name = "Aria", where = "stable", money: 1000)
    c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    @world.place_character(c, croom(where))
    @rpg.ensure_stats(c, nil)
    heard = []
    app = @a
    c.define_singleton_method(:send_text) { |t| heard << ANSI.strip(app.resolve(t.to_s, self)) }
    c.define_singleton_method(:heard) { heard }
    @eco.atomic { @eco.issue(to: c, cur: "crowns", amount: money, source: "test") } if money.positive?
    c
  end

  def crowns(c) = @eco.carried(c, "crowns").to_f
  def give(c, proto, n = 1) = Array.new(n) { @world.spawn(proto, into: c) }
  def at(proto, where = croom) = @world.spawn(proto, into: where)
  def cd(c) = c.companion_data

  # A companion of a template, granted (as a quest would).
  def pet(o, template = "wolf_pup")
    @cs.grant!(o, template, source: "test")
  end

  def ccmd(actor, line)
    out = []
    sess = Struct.new(:lines) do
      def send_line(l) = lines << YamiMUD::ANSI.strip(l.to_s)
      def account = nil
      def character = nil
      def gmcp(*) = nil
    end.new(out)
    verb, args = line.split(" ", 2)
    command = @engine.commands.lookup(verb, "admin") or return "no command #{verb}"
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: command, verb: verb, args: args.to_s)
    begin
      command.handler.call(ctx)
    rescue CommandError => e
      out << "ERR #{e.message}"
    end
    out.join("\n")
  end

  # Every companion is in the index once, under its owner, and nobody
  # else's; no two companions share an entity.
  def assert_index_consistent
    idx = @cs.instance_variable_get(:@by_owner)
    seen = {}
    idx.each do |owner_id, ids|
      ids.each_key do |id|
        e = @world.find(id)
        assert e, "indexed companion #{id} is not in the world"
        assert_equal owner_id, cd(e)["o"], "#{id} indexed under the wrong owner"
        refute seen[id], "#{id} indexed twice"
        seen[id] = true
      end
    end
    @cs.each_companion do |c|
      next unless cd(c)["o"]

      assert seen[c.id], "#{c.id} (#{c.name}) owned by #{cd(c)['o']} but not indexed"
    end
  end
end
