# frozen_string_literal: true

require "test_helper"
require_relative "test_economy_savepoints"

# Randomized nested units (0.22.1): payments, guarded records checked against
# a model of what should have survived, partial-stack trades accepted,
# refused or abandoned inside units that fail at random depths, and
# appearance changes. After every step: the ledger and coins agree, every
# apple is accounted for, open trades hold exactly their reserved goods, no
# reservation or hold outlives its trade, and every record matches the model.
# FUZZ_SEED picks the seed; FUZZ_STEPS the length.
class TestEconomySavepointFuzz < TestEconomySavepoints
  public_instance_methods(true).grep(/\Atest_/).each { |m| undef_method(m) }

  Fail = Class.new(StandardError)

  def test_random_nested_units_keep_every_invariant
    seed = (ENV["FUZZ_SEED"] || 4242).to_i
    steps = (ENV["FUZZ_STEPS"] || 250).to_i
    rng = Random.new(seed)
    full_boot
    people = setup_people("Aria", "Bram", "Cy", "Dee", room: "market:shopfront")
    app = @engine.appearance
    records = Array.new(3) { |i| { "id" => "r#{i}", "v" => 0, "log" => [] } }
    model = records.map { |r| Economy::Ledger.dcopy(r) }
    made = 0
    people.each { |p| made += add_apples(p, 6) }
    log = []
    stats = Hash.new(0)
    steps.times do |n|
      op = rng.rand(10)
      a, b = people.sample(2, random: rng)
      log << "#{n}: op #{op} #{a.name}/#{b.name}"
      begin
        case op
        when 0..2 # nested units, failing at random depths, changing records and paying
          plan = Array.new(rng.rand(1..4)) { rng.rand < 0.35 }
          expected = nested(plan, 0, records, model.map { |r| Economy::Ledger.dcopy(r) }, a, b, rng, stats)
          model = expected
        when 3, 4 # a partial-stack trade, accepted, refused (goods pulled) or cancelled, maybe inside a failing unit
          trade_round(a, b, rng, stats)
        when 5 # a trade left open across steps
          tr = @eco.trades
          if tr.of(a).nil? && tr.of(b).nil? && a.room.equal?(b.room)
            tr.invite(a, b)
            tr.invite(b, a)
            st = a.items.find { |i| i.proto_id == "ectest:apple" && !Gear::ItemData.reserved(i) }
            tr.offer_item(a, st, [1, Gear::ItemData.qty(st) - 1].max) if st && Gear::ItemData.qty(st) > 1
            stats[:left_open] += 1
          end
        when 6 # cancel whatever is open
          (t = @eco.trades.of(a)) && @eco.trades.cancel(t, "fuzz")
        when 7 # appearance inside a unit that may fail
          before = app.data_of(a)["d"]
          fail_it = rng.rand < 0.5
          begin
            @eco.atomic do
              app.change(a) { |d| d["d"] = "step #{n}" }
              raise Fail if fail_it
            end
          rescue Fail
            nil
          end
          want = fail_it ? before : "step #{n}"
          # (before may be nil: no description yet)
          want.nil? ? assert_nil(app.data_of(a)["d"], "appearance at step #{n}") : assert_equal(want, app.data_of(a)["d"], "appearance at step #{n}")
        when 8 # someone walks away mid-unit (cancels their trade) and the unit fails or not
          begin
            @eco.atomic do
              @world.move_actor(a, @world.room(rng.rand < 0.5 ? "market:square" : "market:shopfront"))
              raise Fail if rng.rand < 0.5
            end
          rescue Fail
            nil
          end
          @world.move_actor(a, @world.room("market:shopfront"))
        when 9 # more apples
          made += add_apples(a, rng.rand(1..3))
        end
      rescue ValidationError
        stats[:refused_ops] += 1
      end
      check!(n, records, model, made, log)
    end
    @eco.trades.instance_variable_get(:@trades).values.each { |t| @eco.trades.cancel(t, "end") }
    check!(steps, records, model, made, log)
    puts "SAVEPOINT FUZZ seed #{seed}: #{stats.sort.to_h}" if ENV["FUZZ_STATS"]
  end

  def add_apples(p, n)
    before = units
    apples(p, n)
    units - before
  end

  def units
    n = 0
    @world.each_entity { |e| n += Gear::ItemData.qty(e) if e.is_a?(Item) && e.proto_id == "ectest:apple" }
    n
  end

  # Runs one level of a plan (true: this level fails), returning the records
  # as they should be afterwards.
  def nested(plan, depth, records, model, a, b, rng, stats)
    return model if depth >= plan.size

    fails = plan[depth]
    mine = model.map { |r| Economy::Ledger.dcopy(r) }
    begin
      @eco.atomic do
        i = rng.rand(records.size)
        @eco.guard(records[i])
        records[i]["v"] += depth + 1
        records[i]["log"] << "d#{depth}"
        mine[i]["v"] += depth + 1
        mine[i]["log"] << "d#{depth}"
        @eco.pay(from: a, to: b, cur: "crowns", amount: rng.rand(1..20)) if rng.rand < 0.5
        mine = nested(plan, depth + 1, records, mine, a, b, rng, stats)
        raise Fail if fails
      end
    rescue Fail
      stats[:"failed_at_#{depth}"] += 1
      return model
    end
    stats[:"kept_at_#{depth}"] += 1
    mine
  end

  def trade_round(a, b, rng, stats)
    tr = @eco.trades
    return unless tr.of(a).nil? && tr.of(b).nil? && a.room.equal?(b.room)

    st = a.items.find { |i| i.proto_id == "ectest:apple" && !Gear::ItemData.reserved(i) && Gear::ItemData.qty(i) > 1 } or return
    tr.invite(a, b)
    tr.invite(b, a)
    tr.offer_item(a, st, rng.rand(1..Gear::ItemData.qty(st) - 1)) # (part of a stack)
    tr.offer_money(b, "crowns", rng.rand(1..50)) if rng.rand < 0.6
    outer_fails = rng.rand < 0.4
    begin
      @eco.atomic do
        tr.accept(a)
        r = tr.accept(b)
        stats[:"accept_#{r}"] += 1
        raise Fail if outer_fails
      end
    rescue Fail
      stats[:trade_in_failed_unit] += 1
    end
    (t = tr.of(a)) && tr.cancel(t, "round over")
  end

  def check!(n, records, model, made, log)
    where = "step #{n} (#{log.last(6).join(' | ')})"
    records.each_with_index { |r, i| assert_equal model[i], r, "record #{r['id']} at #{where}" }
    assert_equal made, units, "apples conserved at #{where}"
    tr = @eco.trades
    live = tr.instance_variable_get(:@trades)
    live.each_value do |t|
      t.members.each do |c|
        t.sides[c]["items"].each do |i|
          assert i.world, "an open trade's item exists at #{where}"
          assert i.location.equal?(c), "and is with its giver at #{where}"
          assert_equal t.rsv, Gear::ItemData.reserved(i), "and is reserved for it at #{where}"
        end
      end
    end
    @world.each_entity do |e|
      next unless e.is_a?(Item) && (r = Gear::ItemData.reserved(e)).to_s.start_with?("tr-")

      assert(live.values.any? { |t| t.rsv == r }, "no reservation outlives its trade at #{where}: #{e.id}")
    end
    @eco.flush_coins
    assert_empty @l.audit, "ledger audit at #{where}"
    assert_empty @eco.coin_audit, "coin audit at #{where}"
    assert_empty @eco.orphaned_holds, "orphaned holds at #{where}"
  end
end
