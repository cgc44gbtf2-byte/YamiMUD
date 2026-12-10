# frozen_string_literal: true

require_relative "combat_support"

# Shared helpers for appearance tests: the engine with equipment, combat
# and appearance, characters whose heard text is resolved as their client
# would see it, and the wardrobe seed area.
module AppearanceSupport
  include CombatSupport

  APACKS = %w[example worldkit rpg resources equipment combat appearance].freeze

  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      if context.to_s.match?(/appearance/)
        CombatSupport::ERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(4).join("\n  ")}"
      end
      super
    end
  end)

  # A seeded random source: chances are exact in tests.
  class Dice
    def initialize(*values) = @values = values
    def rand(*) = @values.empty? ? 0.5 : (@values.size == 1 ? @values.first : @values.shift)
  end

  def aboot(packs = APACKS, extra = {}, policy: nil)
    pack("apolicy", "appearance_policy #{policy}\n") if policy
    list = packs + (policy ? %w[apolicy] : [])
    boot(list, Config.deep_merge({ "game" => { "strict_content" => true } }, extra))
    @a = @engine.appearance
    @g = @engine.gear
    @a.rng = Dice.new(0.99) # (by default: no check succeeds)
    @engine
  end

  # A character whose heard text is what their client would show.
  def person(name, room_id = "wardrobe:dressing", attrs: nil)
    c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    @world.place_character(c, @world.room(room_id))
    @rpg.ensure_stats(c, nil)
    heard = []
    app = @a
    c.define_singleton_method(:send_text) { |t| heard << ANSI.strip(app.resolve(t.to_s, self)) }
    c.define_singleton_method(:heard) { heard }
    @a.set_attributes(c, c, attrs, role: "admin") if attrs
    c
  end

  def wear(actor, proto)
    item = @world.spawn(proto, into: actor)
    @g.equip(actor, item, force: true)
    item
  end

  def plain(text) = ANSI.strip(text.to_s)
  def see(e, observer, detail: :look) = plain(@a.describe(e, observer, detail: detail))
  def name_of(e, observer) = @a.display_name(e, observer)

  FakeAccount = Struct.new(:role, :name) do
    def allowed?(cap) = YamiMUD::Permissions.allowed?(role, cap)
  end

  # A session as the client sees it: person references resolved for its
  # character, GMCP recorded (resolved the same way).
  class FakeSession
    attr_reader :lines, :gmcps, :account, :character

    def initialize(actor, role, app)
      @character = actor
      @account = FakeAccount.new(role, actor.name.downcase)
      @app = app
      @lines = []
      @gmcps = []
    end

    def send_line(l) = @lines << YamiMUD::ANSI.strip(@app.resolve(l.to_s, @character))
    def gmcp(pkg, data = nil) = @gmcps << [pkg, @app.resolve_data(data, @character)]
  end

  # Runs a command as `actor` (through the dispatcher's execute, as a
  # player's input would), returning what they were told.
  def act(actor, line, role: "player")
    sess = FakeSession.new(actor, role, @a)
    verb, args = line.split(" ", 2)
    command = @engine.commands.lookup(verb, role) or return "Huh?"
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: command, verb: verb, args: args.to_s)
    @engine.instance_variable_get(:@dispatcher).execute(ctx)
    @last_session = sess
    sess.lines.join("\n")
  end
end
