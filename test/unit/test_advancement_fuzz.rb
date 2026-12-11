# frozen_string_literal: true

require "test_helper"
require_relative "../advancement_support"

# Randomized equipment advancement: advancing (immediate, in failing outer
# units, in nested savepoints), resource deposits, withdrawals, transfers
# and absorption, advancement transfers, trades of advanced items,
# equipping and breaking. After every step, from committed events alone:
#
# - resources: every holder's total = the start + what was stored − what
#   was consumed (events are published only for what committed, so a
#   rolled-back step must leave no trace either way);
# - materials: iron ingots = the start − what committed advancements used;
# - levels within each track's range, money in the ledger and coins
#   consistent, no goods left set aside, no stray reservations;
# - resonance: a fresh refresh changes nothing (no stacked bonus).
#
# FUZZ_SEED picks the run (default 7); FUZZ_STEPS the length (default 300).
class TestAdvancementFuzz < Minitest::Test
  include AdvancementSupport

  RES = %w[essence ember].freeze

  def test_randomized_advancement_keeps_everything_consistent
    pack("fuzzadv", <<~RUBY)
      enhancement :temper, name: "Tempering", applies: %w[weapon armor shield], max_level: 6, uses_capacity: false,
                           chance: 0.6, on_failure: :level_down, resources: { essence: { type: :linear, base: 2, per: 3 } },
                           money: { crowns: { type: :linear, base: 1, per: 2 } }, materials: [{ item: "armory:iron_ingot", qty: 1 }],
                           attributes: [{ path: "armor.protection.*", op: :percent, value: 5 }, { path: "weapon.damage", op: :percent, value: 5 }],
                           transfer: { allowed: true, compatible: :any, level_loss: 1, resources: true, resource_loss: 0.25 }
      advancement_service :fuzz_master, tracks: %w[refinement temper], performer: { stat: :strength, min: 1 }
    RUBY
    adv_boot(%w[fuzzadv])
    seed = (ENV["FUZZ_SEED"] || 7).to_i
    steps = (ENV["FUZZ_STEPS"] || 300).to_i
    rng = Random.new(seed)
    @people = [hero("Ana", stats: { strength: 40 }), hero("Bram", stats: { strength: 40 })]
    @items = []
    @people.each do |p|
      money(p, 5000)
      @g.deposit_resource(p, "essence", 300)
      @g.deposit_resource(p, "ember", 50)
      give(p, "armory:iron_ingot", 60)
      give(p, "armory:steel_ingot", 20)
      give(p, "forgehall:essence_shard", 10)
      @items.concat([give(p, "armory:steel_sword"), give(p, "armory:mail_hauberk"), give(p, "armory:iron_dagger"),
                     give(p, "forgehall:soul_jar")])
    end
    @flow = Hash.new(0.0) # resource => stored − consumed (committed)
    @iron_used = 0
    @engine.events.subscribe(:advancement_resource_stored, owner: :fuzz) { |e| @flow[e[:resource]] += e[:amount] }
    @engine.events.subscribe(:advancement_resource_consumed, owner: :fuzz) { |e| @flow[e[:resource]] -= e[:amount] }
    used = lambda do |e|
      q = e[:quote] or next
      next if e[:outcome] && q["on_failure"] == "none"

      q["materials"].each { |m| @iron_used += m["qty"] if m["item"] == "armory:iron_ingot" }
    end
    @engine.events.subscribe(:equipment_advanced, owner: :fuzz, &used)
    @engine.events.subscribe(:advancement_failed, owner: :fuzz, &used)
    @start = RES.to_h { |r| [r, total(r)] }
    @flow.clear
    @iron0 = iron_total
    @shards0 = shard_total
    @absorbed = 0
    @engine.events.subscribe(:advancement_resource_stored, owner: :fuzz) { |e| @absorbed += 1 if e[:source] == "item:forgehall:essence_shard" }
    counts = Hash.new(0)
    done = Hash.new(0)
    committed = Hash.new(0)
    %i[equipment_advanced advancement_failed advancement_transferred resonance_changed].each do |ev|
      @engine.events.subscribe(ev, owner: :fuzz) { committed[ev] += 1 }
    end
    steps.times do |i|
      op = %i[advance advance advance failing nested deposit withdraw store absorb transfer_adv trade equip degrade].sample(random: rng)
      counts[op] += 1
      begin
        send(:"op_#{op}", rng)
        done[op] += 1
      rescue ValidationError
        nil # (refused or rolled back: nothing may have changed — the invariants check)
      end
      check!("step #{i} (#{op}, seed #{seed})")
    end
    puts "\nfuzz seed #{seed}: tried #{counts.sort.to_h}, done #{done.sort.to_h}, committed #{committed.sort.to_h}" if ENV["FUZZ_VERBOSE"]
    if steps >= 300 # (the work really happened, not only refusals)
      assert_operator committed[:equipment_advanced], :>=, 20
      assert_operator committed[:advancement_failed], :>=, 1
      assert_operator committed[:advancement_transferred], :>=, 1
      assert_operator committed[:resonance_changed], :>=, 1
      %i[deposit store absorb trade equip].each { |op| assert_operator done[op], :>=, 1, "#{op} succeeded at least once" }
    end
  end

  def total(res) = (@people + @items.select(&:world)).sum { |h| @g.resource_balance(h, res) } +
                   @world.room("forgehall:workshop").contents.grep(Item).sum { |i| @g.resource_balance(i, res) }
  def iron_total = @people.sum { |p| count(p, "armory:iron_ingot") }
  def shard_total = @people.sum { |p| count(p, "forgehall:essence_shard") }
  def live_items = @items.select { |i| i.world && Gear.holder?(@g.carrier_of(i)) }
  def track(rng) = %w[refinement temper ascension].sample(random: rng)

  def op_advance(rng)
    i = live_items.sample(random: rng) or return
    @g.advance(@g.carrier_of(i), i, track(rng), seed: rng.rand(1_000_000))
  end

  def op_failing(rng)
    @eco.atomic do
      rng.rand(1..3).times { (op_advance(rng) rescue ValidationError) } # rubocop:disable Style/RescueModifier
      raise ValidationError, "the outer unit fails"
    end
  end

  def op_nested(rng)
    @eco.atomic do
      op_advance(rng)
      begin
        @eco.atomic do
          op_advance(rng)
          op_deposit(rng)
          raise ValidationError, "inner" if rng.rand < 0.6
        end
      rescue ValidationError
        nil
      end
      raise ValidationError, "outer" if rng.rand < 0.3
    end
  end

  def op_deposit(rng)
    p = @people.sample(random: rng)
    @g.deposit_resource(p, RES.sample(random: rng), rng.rand(1..40), source: "quest")
  end

  def op_withdraw(rng)
    p = @people.sample(random: rng)
    r = RES.sample(random: rng)
    have = @g.resource_balance(p, r)
    @g.withdraw_resource(p, r, [rng.rand(1..30), have].min.then { |x| x.positive? ? x : 1 })
  end

  def op_store(rng)
    jar = live_items.select { |i| i.proto_id == "forgehall:soul_jar" }.sample(random: rng) or return
    owner = @g.carrier_of(jar)
    amt = rng.rand(1..60)
    rng.rand < 0.5 ? @g.transfer_resource(owner, owner, jar, "essence", amt) : @g.transfer_resource(owner, jar, owner, "essence", amt)
  end

  def op_absorb(rng)
    p = @people.sample(random: rng)
    shard = p.items.find { |i| i.proto_id == "forgehall:essence_shard" } or return
    @g.absorb(p, shard)
  end

  def op_transfer_adv(rng)
    p = @people.sample(random: rng)
    mine = live_items.select { |i| @g.carrier_of(i).equal?(p) && i.proto_id != "forgehall:soul_jar" }
    return if mine.size < 2

    a, b = mine.sample(2, random: rng)
    @g.transfer_advancement(p, a, b, %w[temper refinement].sample(random: rng))
  end

  def op_trade(rng)
    a, b = @people.shuffle(random: rng)
    i = live_items.select { |x| @g.carrier_of(x).equal?(a) && !Gear::ItemData.worn?(x) }.sample(random: rng) or return
    tr = @eco.trades
    tr.invite(a, b)
    tr.invite(b, a)
    tr.offer_item(a, i)
    if rng.rand < 0.7
      tr.accept(a)
      tr.accept(b)
    else
      tr.cancel(tr.of(a), "changed my mind")
    end
  ensure
    (t = @eco.trades.of(a)) && @eco.trades.cancel(t, "cleanup") if a
  end

  def op_equip(rng)
    i = live_items.reject { |x| x.proto_id == "forgehall:soul_jar" }.sample(random: rng) or return
    p = @g.carrier_of(i)
    Gear::ItemData.worn?(i) ? @g.unequip(p, i) : @g.equip(p, i)
  end

  def op_degrade(rng)
    i = live_items.reject { |x| x.proto_id == "forgehall:soul_jar" }.sample(random: rng) or return
    rng.rand < 0.2 ? @g.degrade(i, 100_000) : @g.change_item(i) { |g| g.delete("dur") }
  end

  def check!(where)
    RES.each do |r|
      assert_in_delta @start[r] + @flow[r], total(r), 1e-6, "#{r} accounted for at #{where}"
    end
    assert_equal @iron0 - @iron_used, iron_total, "iron ingots at #{where}"
    assert_equal @shards0 - @absorbed, shard_total, "shards at #{where}"
    @items.select(&:world).each do |i|
      (Gear::ItemData.get(i)["enh"] || {}).each do |t, l|
        d = @g.defs.enhancement(t)
        assert l.between?(1, @g.track_max(d)), "#{i.id} #{t} #{l} at #{where}"
      end
    end
    @world.each_entity do |e|
      next unless e.is_a?(Item)

      refute e.instance_variable_get(:@value_moved), "#{e.id} left set aside at #{where}"
      refute e.instance_variable_get(:@merge_later), "#{e.id} left unmergeable at #{where}"
      rsv = Gear::ItemData.reserved(e)
      assert(rsv.nil? || rsv.to_s.start_with?("tr-") && @eco.trades.live?(rsv.to_s), "stray reservation #{rsv} on #{e.id} at #{where}") if rsv
    end
    assert_empty @eco.ledger.audit, "ledger at #{where}"
    assert_empty @eco.coin_audit, "coins at #{where}"
    @people.each do |p|
      before = @rpg.block(p).modifiers.select { |m| m.source.start_with?("resonance:") }.map { |m| [m.id, m.value] }.sort
      @g.refresh(p)
      after = @rpg.block(p).modifiers.select { |m| m.source.start_with?("resonance:") }.map { |m| [m.id, m.value] }.sort
      assert_equal before, after, "resonance stable on refresh at #{where}"
    end
  end
end
