# frozen_string_literal: true

require_relative "combat_support"

# Shared helpers for equipment advancement tests: the engine with
# equipment, economy, vehicles and the example advancement pack;
# characters who remember what they were told; a command runner.
module AdvancementSupport
  include CombatSupport

  APACKS = %w[example worldkit rpg resources equipment combat vehicles economy advancement].freeze

  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      if context.to_s.match?(/\A(advancement|resonance|ascension)\b/)
        CombatSupport::ERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(4).join("\n  ")}"
      end
      super
    end
  end)

  def adv_boot(extra = [], config = {})
    boot(APACKS + extra, config)
    @eco = @engine.economy
    @engine
  end

  def room = @world.room("forgehall:workshop")

  def hero(name, room_id = "forgehall:workshop", stats: {})
    c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    @world.place_character(c, @world.room(room_id))
    @rpg.ensure_stats(c, nil)
    stats.each { |s, v| @rpg.set_base(c, s, v) }
    heard = []
    c.define_singleton_method(:send_text) { |t| heard << ANSI.strip(t.to_s) }
    c.define_singleton_method(:heard) { heard }
    c
  end

  def give(holder, proto, n = 1)
    stack = @world.prototype(proto)&.dig("gear", "stackable")
    if stack
      i = @world.spawn(proto, into: holder)
      Gear::ItemData.change(i) { |g| g["n"] = n } if n > 1
      @g.item_changed(i)
      @g.merge_stack(holder, i) if Gear.holder?(holder)
      i
    else
      Array.new(n) { @world.spawn(proto, into: holder) }.then { |l| n == 1 ? l.first : l }
    end
  end

  def count(holder, proto) = holder.items.select { |i| i.proto_id == proto }.sum { |i| Gear::ItemData.qty(i) }
  def crowns(holder) = holder.balance("crowns")
  def money(holder, n) = @eco.issue(to: holder, cur: "crowns", amount: n, source: "test", force: true)
  def lvl(item, track) = @g.enhancement_level(item, track)
  def essence(holder) = @g.resource_balance(holder, "essence")
  def stat(actor, s) = @rpg.value(actor, s).to_f

  FakeAccount = Struct.new(:role, :name) do
    def allowed?(cap) = YamiMUD::Permissions.allowed?(role, cap)
  end

  class FakeSession
    attr_reader :lines, :gmcps, :account, :character

    def initialize(actor, role)
      @character = actor
      @account = FakeAccount.new(role, actor.name.downcase)
      @lines = []
      @gmcps = []
    end

    def send_line(l) = @lines << YamiMUD::ANSI.strip(l.to_s.gsub(/([^]*)/) { Regexp.last_match(1) })
    def gmcp(pkg, data = nil) = @gmcps << [pkg, data]
  end

  def act(actor, line, role: "player")
    sess = FakeSession.new(actor, role)
    verb, args = line.split(" ", 2)
    command = @engine.commands.lookup(verb, role) or return "Huh?"
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: command, verb: verb, args: args.to_s)
    @engine.instance_variable_get(:@dispatcher).execute(ctx)
    sess.lines.join("\n")
  end

  # Records events by name.
  def watch(*names)
    seen = Hash.new { |h, k| h[k] = [] }
    names.each { |ev| @engine.events.subscribe(ev, owner: :test) { |e| seen[ev] << e } }
    seen
  end
end
