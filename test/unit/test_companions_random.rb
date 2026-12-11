# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../companion_support"

# Randomized companion operations (0.26.0): owners acquire, care for,
# command, train, evolve, store, summon, synchronize, fuse, breed, trade,
# release, fight, log out and in, and the world restarts, in random order
# with random time between. After every step the invariants hold:
#
#   - every owned companion is indexed once, under its owner, and nothing
#     else is indexed
#   - capacity limits hold for what is active
#   - stored companions are in their storage, stowed and recovering ones
#     where they wait, summons are ephemeral and end on time
#   - modifiers from the companion system are exactly what it says they
#     should be (nothing left behind, nothing doubled)
#   - timers: at most one of a kind per companion, none for what is gone
#   - nobody's money goes negative; no entity is in the world twice
#
# COMPANION_SEEDS=1-40 COMPANION_STEPS=300 runs more (the default is
# small enough for every run of the suite).
class CompanionsRandomTest < Minitest::Test
  include CompanionSupport

  OPS = %i[grant tame feed train xp bond mode follow store retrieve summon dismiss sync unsync defeat restore evolve devolve
           fuse breed hatch give release leave arrive wait wait_long restart buy equip
           lend borrow fuse_self sync_then_lose hit].freeze
  # (how often each is tried: enough companions around for the rest to act on)
  WEIGHTS = Hash.new(3).merge(grant: 8, release: 1, restart: 1, leave: 2, arrive: 3, wait_long: 2, buy: 1, defeat: 2).freeze
  BAG = OPS.flat_map { |op| [op] * WEIGHTS[op] }.freeze

  OK = Hash.new(0)
  REFUSED = Hash.new(0)
  SKIPPED = Hash.new(0)
  REASONS = Hash.new { |h, k| h[k] = Hash.new(0) }
  Minitest.after_run do
    next unless ENV["COMPANION_REPORT"]

    puts "\ncompanion operations (done / refused by the rules / nothing to do):"
    OPS.each { |op| puts format("  %-10s %6d / %6d / %6d", op, OK[op], REFUSED[op], SKIPPED[op]) }
    next unless ENV["COMPANION_REPORT"] == "reasons"

    REASONS.each { |op, h| puts "  #{op}: #{h.sort_by { |_, n| -n }.first(4).map { |m, n| "#{n}× #{m}" }.join(' | ')}" }
  end

  def seeds
    spec = ENV.fetch("COMPANION_SEEDS", "1-4")
    a, b = spec.split("-").map(&:to_i)
    (a..(b || a)).to_a
  end

  def steps = ENV.fetch("COMPANION_STEPS", "100").to_i

  def test_random_operations_keep_the_invariants
    seeds.each { |seed| run_seed(seed) }
  end

  def run_seed(seed)
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0.0
    cboot
    # Wolves die (and can be brought back at the stables): resurrection in the mix.
    @world.geography.records["companion_recovery"] = { "fallen" => { "name" => "Fallen", "outcome" => "death", "npcs" => %w[companions:stablemaster],
                                                                     "costs" => { "money" => { "crowns" => 10 } }, "health" => 50 } }
    @world.geography.records["companion_template"] = { "wolf_pup" => { "recovery" => "fallen" } }
    @cs.rebuild!
    @rand = Random.new(seed)
    @cs.rng = Random.new(seed * 7 + 1)
    @owners = %w[Aria Bran Cora].map { |n| owner(n, %w[stable den workshop barracks].sample(random: @rand), money: 5000) }
    @away = {}
    @log = []
    steps.times do |i|
      op = BAG.sample(random: @rand)
      @log << op
      begin
        r = send(:"op_#{op}")
        (r == :skip ? SKIPPED : OK)[op] += 1
      rescue ValidationError, CommandError, RPG::InsufficientResource => e
        REFUSED[op] += 1
        REASONS[op][e.message.gsub(/\d+/, "N")[0, 70]] += 1
      end
      check!(seed, i)
    end
    @engine.shutdown!
    @engine = nil
  end

  def o = @owners.reject { |x| @away[x.id] }.sample(random: @rand) || @owners.first
  def mine(x = o) = @cs.companions_of(x)
  def any_c(x = o) = mine(x).sample(random: @rand)

  def op_grant = @cs.grant!(o, %w[wolf_pup wolf_pup clay_golem scout_drone drakeling owl_familiar warhorse].sample(random: @rand), source: "random")

  def op_tame
    x = o
    x.move_to(croom("den"))
    cub = croom("den").npcs.find { |n| n.proto_id == "companions:wolf_cub" && !@cs.companion?(n) } || at("companions:wolf_cub", croom("den"))
    give(x, "companions:raw_meat")
    @cs.tame!(x, cub)
  end

  def op_feed
    x = o
    c = any_c(x) or return :skip
    food = @cs.care_defs(c).flat_map { |d| Array(d["foods"]) }.sample(random: @rand) || "companions:raw_meat"
    give(x, food)
    item = x.items.find { |i| i.proto_id == food } # (it may have joined a stack)
    x.move_to(c.room) if c.room && @cs.status(c) == "active"
    @cs.feed!(x, c, item)
  end

  def op_train
    x = o
    c = any_c(x) or return :skip
    @cs.train!(x, c, %w[strength speed perception durability].sample(random: @rand))
  end

  def op_xp = (c = any_c) ? @cs.add_xp!(c, @rand.rand(1..3000)) : :skip
  def op_bond = (c = any_c) ? @cs.change_bond(c, @rand.rand(-20..40), :random) : :skip

  def op_mode
    x = o
    c = any_c(x) or return :skip
    @cs.set_mode!(x, c, @cs.modes_for(c).sample(random: @rand))
  end

  def op_follow
    x = o
    c = any_c(x) or return :skip
    @cs.follow!(x, c, @rand.rand < 0.7)
  end

  def op_store
    x = o
    c = mine(x).select { |y| @cs.status(y) == "active" && !@cs.temporary?(y) }.sample(random: @rand) or return :skip
    x.move_to(croom(%w[stable workshop].sample(random: @rand)))
    c.room && @cs.status(c) == "active" && !c.room.equal?(x.room) && @cs.place_with(c, x)
    @cs.store!(x, c)
  end

  def op_retrieve
    c = @owners.reject { |y| @away[y.id] }.flat_map { |y| mine(y) }.find { |y| @cs.status(y) == "stored" } or return :skip
    x = @owners.find { |y| y.id == @cs.owner_id(c) }
    x.move_to(croom(@cs.cd(c)["store"]["id"] == "workshop" ? "workshop" : "stable"))
    @cs.retrieve!(x, c)
  end

  def op_summon
    x = o
    @rpg.set_resource(x, :energy, 100)
    @cs.summon!(x, %w[fire_sprite raise_skeleton].sample(random: @rand))
  end

  def op_dismiss
    x = o
    c = mine(x).find { |y| @cs.temporary?(y) || @cs.telepathic?(y) } or return :skip
    @cs.dismiss!(x, c)
  end

  def op_sync
    x = o
    c = any_c(x) or return :skip
    @rpg.set_resource(x, :energy, 100)
    x.move_to(c.room) if c.room && @cs.status(c) == "active"
    @cs.change_bond(c, 55 - @cs.bond(c), :random) if @rand.rand < 0.5 && @cs.bond(c) < 55
    @cs.synchronize!(x, c)
  end

  def op_unsync = (c = mine.find { |y| @cs.synced?(y) }) ? @cs.end_sync!(c) : :skip

  def op_defeat
    c = mine.find { |y| @cs.status(y) == "active" } or return :skip
    @c.defeat!(c, by: nil)
  end

  def op_restore
    x = o
    c = @owners.flat_map { |y| mine(y) }.find { |y| %w[recovering dead].include?(@cs.status(y)) } or return :skip
    x = @owners.find { |y| y.id == @cs.owner_id(c) }
    return :skip if @away[x.id]

    npcs = Array(@cs.recovery_def(c)&.[]("npcs"))
    where = %w[stable workshop barracks den].find { |r| croom(r).contents.any? { |e| e.is_a?(Mobile) && npcs.include?(e.proto_id.to_s) } } || "stable"
    x.move_to(croom(where))
    @cs.restore!(x, c)
  end

  def op_evolve
    x = o
    c = any_c(x) or return :skip
    x.move_to(c.room) if c.room && @cs.status(c) == "active"
    @cs.cd(c)["lvl"] = [@cs.level(c), 10].max if @rand.rand < 0.5
    @cs.change_bond(c, 45 - @cs.bond(c), :random) if @rand.rand < 0.4 && @cs.bond(c) < 45
    give(x, "companions:shadow_essence") if @rand.rand < 0.5
    @cs.evolve!(x, c)
  end

  def op_devolve
    x = o
    c = mine(x).find { |y| Array(@cs.cd(y)["ev"]).any? } || any_c(x) or return :skip
    x.move_to(c.room) if c.room
    @cs.devolve!(x, c)
  end

  def op_fuse
    x = o
    2.times { @cs.grant!(x, "clay_golem", source: "random") } if @rand.rand < 0.5 && mine(x).count { |y| @cs.cd(y)["t"] == "clay_golem" } < 2
    gs = mine(x).select { |y| @cs.cd(y)["t"] == "clay_golem" && @cs.status(y) == "active" }.first(2)
    return :skip if gs.size < 2

    x.move_to(gs[0].room)
    @cs.place_with(gs[1], x)
    @cs.fuse!(x, gs)
  end

  def op_breed
    x = o
    @cs.grant!(x, "wolf_pup", source: "random") if @rand.rand < 0.5
    pair = mine(x).select { |y| @cs.status(y) == "active" && %w[wolf_pup drakeling].include?(@cs.cd(y)["t"]) }.group_by { |y| @cs.cd(y)["t"] }.values.find { |l| l.size >= 2 }
    return :skip unless pair

    x.move_to(pair[0].room)
    @cs.place_with(pair[1], x)
    @cs.breed!(x, pair[0], pair[1])
  end

  def op_hatch
    x = o
    egg = x.items.find { |i| @cs.egg?(i) } || give(x, "companions:drake_egg").first
    @cs.hatch!(x, egg)
  end

  def op_give
    a = o
    b = (@owners - [a]).reject { |x| @away[x.id] }.sample(random: @rand) or return :skip
    c = any_c(a) or return :skip
    b.move_to(a.room)
    @cs.offer!(a, c, b, price: @rand.rand(0..50), currency: "crowns")
    @cs.accept_offer!(b)
  end

  def op_release
    x = o
    c = any_c(x) or return :skip
    @cs.release!(x, c)
  end

  def op_leave
    x = o
    return :skip if @away[x.id]

    @engine.events.publish(:character_leaving, character: x)
    @away[x.id] = true
  end

  def op_arrive
    x = @owners.find { |y| @away[y.id] } or return :skip
    @away.delete(x.id)
    @engine.events.publish(:character_login, character: x)
  end

  def op_wait = advance(@rand.rand(1..90))
  def op_wait_long = advance(@rand.rand(100..4000))

  def op_restart
    @owners.each { |x| @engine.events.publish(:character_leaving, character: x) unless @away[x.id] }
    names = @owners.map(&:name)
    crestart
    @owners = names.map { |n| owner(n, "stable", money: 0) }
    @owners.each { |x| @eco.atomic { @eco.issue(to: x, cur: "crowns", amount: 2000, source: "test") } if crowns(x) < 500 }
    @away = {}
    @owners.each { |x| @engine.events.publish(:character_login, character: x) }
  end

  def op_buy
    x = o
    x.move_to(croom("stable"))
    @cs.buy!(x, "warhorse")
  end

  def op_equip
    x = o
    c = mine(x).find { |y| @cs.status(y) == "active" && y.room } or return :skip
    x.move_to(c.room)
    item = give(x, "companions:leather_collar").first
    @world.transfer(item, c, actor: x)
    @g.equip(c, item)
  end

  # Someone lends a companion; the borrower tries something permanent.
  def op_lend
    a = o
    b = (@owners - [a]).reject { |x| @away[x.id] }.sample(random: @rand) or return :skip
    c = mine(a).find { |y| @cs.status(y) == "active" } or return :skip
    @cs.control!(c, b, @rand.rand(5..300))
  end

  def op_borrow
    b = o
    c = @cs.controlled_by(b).sample(random: @rand) or return :skip
    owner_before = @cs.owner_id(c)
    snap = [@cs.cd(c)["t"], @cs.cd(c)["rb"], Array(@cs.cd(c)["ab"]).dup, @cs.synced?(c)]
    begin
      case @rand.rand(5)
      when 0 then @cs.evolve!(b, c)
      when 1 then @cs.rebirth!(b, c)
      when 2 then @cs.synchronize!(b, c)
      when 3 then @cs.release!(b, c)
      else @cs.train!(b, c, "strength")
      end
      flunk "a borrower changed #{c.name} permanently"
    rescue ValidationError => e
      assert_match(/isn't yours/, e.message)
    end
    assert_equal owner_before, @cs.owner_id(c)
    assert_equal snap, [@cs.cd(c)["t"], @cs.cd(c)["rb"], Array(@cs.cd(c)["ab"]), @cs.synced?(c)]
    @cs.set_mode!(b, c, @cs.modes_for(c).sample(random: @rand)) # (commanding is allowed)
  end

  def op_fuse_self
    x = o
    g = mine(x).find { |y| @cs.status(y) == "active" } or return :skip
    @cs.fuse!(x, [g, g])
    flunk "#{g.name} was fused with itself"
  end

  # Synchronized, then the companion changes hands, is released, stored
  # or destroyed: nothing of it may stay on the character.
  def op_sync_then_lose
    x = o
    c = mine(x).find { |y| @cs.status(y) == "active" && !@cs.temporary?(y) } or return :skip
    x.move_to(c.room)
    @rpg.set_resource(x, :energy, 100)
    @cs.change_bond(c, 55 - @cs.bond(c), :random) if @cs.bond(c) < 55
    @cs.synchronize!(x, c)
    case @rand.rand(4)
    when 0 then @cs.release!(x, c)
    when 1
      y = (@owners - [x]).reject { |z| @away[z.id] }.sample(random: @rand) or return :skip
      y.move_to(x.room)
      @cs.offer!(x, c, y)
      @cs.accept_offer!(y)
    when 2 then @world.destroy(c)
    else
      @eco.atomic do
        @cs.release!(x, c)
        raise ValidationError, "changed my mind" # (a failed unit: everything stays)
      end
    end
  end

  # A blow on a character: synchronized companions take part of it, and
  # damage is split, never created or healed.
  def op_hit
    x = o
    return :skip unless x.room && (v = @c.vital_id(x))

    @rpg.set_resource(x, v, @rpg.resource_max(x, v)) if @rand.rand < 0.5
    foe = at("companions:wolf_cub", x.room)
    before = @rpg.resource_value(x, v).to_f
    c = (id = x.instance_variable_get(:@companion_sync)) && @world.find(id)
    cv = c && @c.vital_id(c)
    cbefore = cv ? @rpg.resource_value(c, cv).to_f : 0.0
    n = @rand.rand(1..300)
    act = Struct.new(:id, :actor, :engagement, :defn, :rng).new("h#{@rand.rand(10**9)}", foe, nil, { "stagger" => 0 }, nil)
    out = Struct.new(:defender, :contact, :raw, :final, :prevented, :components, :projectile, :injury, :crit).new(x, "hit")
    @c.engage(foe, x)
    def @c.wear!(*) = nil
    @c.send(:apply!, act, out, [{ "raw" => n, "final" => n }], 1)
    lost = before - @rpg.resource_value(x, v).to_f
    clost = cv ? cbefore - @rpg.resource_value(c, cv).to_f : 0.0
    assert_operator lost, :>=, -0.001, "a blow healed its target"
    assert_operator clost, :>=, -0.001, "a blow healed a companion"
    assert_operator lost + clost, :<=, n + 0.01, "more health lost than the blow did"
    @c.leave(foe, reason: :left) if @c.engaged?(foe)
    @world.destroy(foe) if foe.world
  end

  # -- invariants --------------------------------------------------------------------------------------

  def check!(seed, step)
    where = "seed #{seed}, step #{step} (#{@log.last(6).join(' ')})"
    assert_index_consistent
    ids = {}
    @world.each_entity do |e|
      refute ids[e.id], "#{where}: #{e.id} twice"
      ids[e.id] = true
    end
    limbo = @world.room("companions:limbo")
    @cs.each_companion do |c|
      d = c.companion_data
      assert_includes Companions::Core::STATUS, @cs.status(c), where
      case @cs.status(c)
      when "stored"
        sd = @cs.defs.storage(d["store"]["id"])
        assert_equal @world.room(sd["hold"]) || limbo, c.room, "#{where}: stored where it is kept"
      when "stowed"
        assert_equal limbo, c.room, "#{where}: stowed in limbo"
      end
      if d["tmp"]
        assert c.flag?("ephemeral"), "#{where}: summons are never saved" unless @cs.defs.summon(d["tmp"]["id"])&.[]("persistent")
        assert_operator d["tmp"]["until"].to_f, :>=, @cs.wall_now - 1, "#{where}: an expired summon lingers" if d["tmp"]["until"]
      end
      b = @rpg.block(c)
      have = b.modifiers.select { |m| m.source.to_s.start_with?("companion:") }.map(&:id).sort
      want = @cs.desired_mods(c).keys.sort
      assert_equal want, have, "#{where}: modifiers of #{c.name}"
    end
    # Nothing that isn't a companion (any more) keeps companion modifiers.
    @world.npcs.each do |n|
      next if @cs.companion?(n) || !(b = @rpg.block(n))

      left = b.modifiers.select { |m| m.source.to_s.start_with?("companion:", "companion_sync") }
      assert_empty left.map(&:id), "#{where}: #{n.name} (no companion) keeps companion modifiers"
    end
    (@cs.instance_variable_get(:@timers) || {}).each_key do |cid|
      e = @world.find(cid)
      assert e && @cs.companion?(e), "#{where}: a timer for #{cid}, which is gone"
    end
    # Synchronization effects only on the character it joined, only while
    # it lasts, only with a companion that is still theirs.
    @owners.each do |x|
      sid = x.instance_variable_get(:@companion_sync)
      mods = @rpg.block(x).modifiers.select { |m| m.source == Companions::Synchronization::SYNC_SOURCE }
      if sid
        c = @world.find(sid)
        assert c && @cs.synced?(c) && @cs.cd(c)["sync"]["o"] == x.id && @cs.owner_id(c) == x.id, "#{where}: #{x.name} still joined to #{sid}"
      end
      mods.each do |m|
        cid = m.id.split(":")[1]
        c = @world.find(cid)
        assert c && @cs.synced?(c) && @cs.cd(c)["sync"]["o"] == x.id, "#{where}: #{x.name} keeps a synchronization modifier (#{m.id})"
      end
      # Dead companions keep their place: nobody holds more than the limit.
      held = @cs.companions_of(x).reject { |c| @cs.temporary?(c) }
      assert_operator held.size, :<=, @cs.policy("max_owned").to_i, "#{where}: #{x.name} holds #{held.size} companions"
      next if @away[x.id]

      act = @cs.active_companions(x).reject { |c| @cs.temporary?(c) }
      act.group_by { |c| @cs.capacity_group(c) }.each do |g, l|
        assert_operator l.size, :<=, @cs.max_active(g), "#{where}: #{x.name} has too many #{g} companions active"
      end
      assert_operator @eco.carried(x, "crowns"), :>=, 0, where
    end
  end
end
