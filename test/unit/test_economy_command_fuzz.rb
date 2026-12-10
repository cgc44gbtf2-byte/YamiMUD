# frozen_string_literal: true

require "test_helper"
require_relative "test_economy_logistics"

# Every economy command with odd input: empty, junk, numbers out of range,
# negative and huge amounts, unicode, other players' ids, half a command.
# A command may refuse (CommandError, ValidationError, PermissionDenied);
# nothing may raise anything else, and the books must balance afterwards.
class TestEconomyCommandFuzz < TestEconomyLogistics
  TestEconomyLogistics.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  VERBS = %w[wallet currencies pay give deposit withdraw bank exchange transactions list buy sell value buyback haggle trade
             offer accept cancel market bid buyout collect consign order business stock price payroll contract
             warehouse shipment freight facility shop ledger].freeze

  WORDS = ["", "x", "0", "-5", "1", "3g2s", "999999999999999999999", "1e9", "1.5", "₵12.50", "gold", "all", "Bram", "aria",
           "sh1", "l1", "ct1", "1 2 3", "for", "to", "from", "into", "with", "fee", "deposit", "hours -1", "hours 999999",
           "ünïcødé ☃", "'quoted'", "%s%n", "\\", "a" * 300, "99999999999999999999.sword", "2.gem", "1 999999999999999999999", "x 5",
           "e:lst:ls1", "e:bid:ls1:c-bram", "e:loan:ln1", "sys:issuer", "sys:sink", "t:crown", "w:c-aria", "c:market:square:c-bram",
           "2 gold from e:lst:ls1 to Aria", "1 gold from w:c-aria to Bram", "5 from t:crown to Bram"].freeze

  SUBS = %w[accounts open close share unshare transfer offer item money accept cancel show mine sell auction want buy bid fill
            post take deliver confirm found hire fire role stock price account statement share dividend vending auction facility
            add remove list store board load abandon routes supply tx history audit coins orphans issue freeze unfreeze correct
            treasury prices shortage stats escrow anomalies duplicates reconcile market facilities shipments forsale sell off close confirm lend loans forgive borrow repay interest deposit_fee limit currencies].freeze

  def run_line(actor, line, role)
    sess = Struct.new(:lines) do
      def send_line(l) = lines << l.to_s
      def account = nil
      def character = nil
      def gmcp(*) = nil
    end.new([])
    verb, args = line.split(" ", 2)
    command = @engine.commands.lookup(verb, role) or return
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: command, verb: verb, args: args.to_s)
    @eco.atomic { command.handler.call(ctx) } # (as the dispatcher would leave things after a refusal)
  rescue CommandError, ValidationError, PermissionDenied
    nil
  end

  def test_odd_input_never_breaks_an_economy_command
    eboot(%w[example worldkit rpg resources equipment combat vehicles economy ectest])
    a, b = setup_people("Aria", "Bram")
    rng = Random.new(Integer(ENV.fetch("FUZZ_SEED", "7")))
    rooms = %w[market:square market:bank market:stall market:pawnshop market:warehouse market:shopfront market:farm market:granary]
    errors = []
    n = 0
    VERBS.each do |verb|
      rooms.each do |room|
        @world.move_actor(a, @world.room(room))
        @world.move_actor(b, @world.room(room))
        thing(a)
        gem_for(a)
        lines = [verb] + WORDS.map { |w| "#{verb} #{w}" } +
                Array.new(40) { "#{verb} #{SUBS.sample(random: rng)} #{Array.new(rng.rand(0..4)) { WORDS.sample(random: rng) }.join(' ')}".strip }
        lines.each do |line|
          %w[player owner].each do |role|
            n += 1
            begin
              run_line(rng.rand < 0.5 ? a : b, line, role)
            rescue StandardError, ScriptError => e
              errors << "#{role} #{room} #{line.inspect}: #{e.class}: #{e.message} @ #{e.backtrace&.first(3)&.join(' < ')}"
            end
          end
        end
      end
    end
    assert_empty errors.uniq.first(30), "#{errors.uniq.size} of #{n} lines broke a command"
    # what players typed never moved money out of escrow, a till, a treasury or the system
    mk.listings.each_value do |l|
      next unless l["kind"] == "buy" && l["state"] == "open"

      assert_equal l["price"] * l["qty"], @l.balance("e:lst:#{l['id']}", l["cur"]), "buy order #{l['id']} still fully held"
    end
    clean!
    assert_empty @eco.orphaned_holds
  end
end
