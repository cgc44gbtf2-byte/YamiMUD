# frozen_string_literal: true

require_relative "../test_helper"
require_relative "support"
require "fileutils"
require "rbconfig"
require "timeout"

# (1.0.9) Ashen Dominion with 2, 6 and 10 players connected at once over
# Telnet (docs/games/ASHEN_DOMINION.md#multiplayer-and-balance). Every
# player is made through the real character creation, and acts through
# real commands sent over real connections, many at the same moment; the
# server is checked afterwards for what must hold: nothing duplicated
# (items, drams, resources, rewards, ownership) and nothing lost.
class TestAshenDominionMultiplayer < Minitest::Test
  include IntegrationHelpers

  PACKS = %w[example worldkit rpg resources equipment combat vehicles economy advancement appearance effects ranks skills skill_combat
             ascension companions parties notes extraction territory property warfare construction achievements ashen_dominion].freeze
  CIVS = %w[iron_dominion veiled_covenant meridian_collective].freeze

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def overrides = { "game" => { "content_packs" => PACKS, "start_room" => "ad_meridian:hab_ring", "strict_content" => true },
                    "world" => { "currency" => "drams" }, "network" => { "commands_per_second" => 50, "command_burst" => 100 } }

  def w = @engine.world
  def ch(name) = w.character(name)
  def eco = @engine.economy

  # Makes players through character creation, all at once (one thread
  # each); civilization by turn. Returns {name => client}.
  def create_players(names, profs: {})
    clients = {}
    threads = names.each_with_index.map do |n, i|
      Thread.new do
        c = client
        c.expect("Account name:", timeout: 15)
        c.cmd(n.downcase, "(y/n)", timeout: 15)
        c.cmd("y", "Choose a password:", timeout: 15)
        c.cmd("secret123", "Repeat the password:", timeout: 15)
        c.cmd("secret123", "Choice:", timeout: 15)
        c.cmd("new", "Character name:", timeout: 15)
        c.cmd(n, /Choose 1-3/, timeout: 15)
        c.cmd((i % 3 + 1).to_s, %r{0/4}, timeout: 15)
        c.cmd(profs.fetch(n, "swordsmanship, mining, construction, trading"), /Your spread/, timeout: 15)
        c.cmd("strength 6 durability 6 reflexes 4 perception 4", /Choose 1-6/, timeout: 15)
        c.cmd("1", /Choose 1-6/, timeout: 15)
        c.cmd("1", /Type 'yes'.*to begin/, timeout: 15)
        c.cmd("yes", /how the desert treats you|Everything else: +handbook/, timeout: 30)
        c.drain(0.3)
        clients[n] = c
      end
    end
    threads.each(&:join)
    names.each { |n| wait_until(10) { ch(n)&.room } }
    clients
  end

  # Strangers know each other only by sight (the appearance system): in
  # one room, everyone introduces themselves.
  def introductions(cl, room)
    cl.each_key { |n| w.place_character(ch(n), room) }
    cl.each_value { |c| whole(c, "introduce self", 0.2) }
  end

  def drams_total = w.players.sum { |p| p.balance("drams") }

  # (1.0.10) An advanced character, as long play makes one (the encounter
  # sizes in docs/games/ASHEN_DOMINION.md#balance are for these): every
  # statistic 22, 150 health, an ashsteel longsword and Dominion plate,
  # wielded and worn by the player's own commands. Only players are
  # prepared: every creature is the game's own, at full strength.
  STATS8 = %w[strength speed durability reflexes perception energy_control ability_output intelligence].freeze

  def prepare!(cl, names)
    rpg = @engine.rpg
    names.each do |n|
      c = ch(n)
      STATS8.each { |st| rpg.set_base(c, st.to_sym, 22) }
      extra = 150 - rpg.resource_max(c, :health).to_f
      rpg.apply_modifier(c, target: "max", resource: :health, op: "add", value: extra, source: "test:advanced") if extra.positive?
      rpg.set_resource(c, :health, rpg.resource_max(c, :health))
      %w[ad_catalog:ashsteel_longsword ad_catalog:dominion_plate].each { |pr| w.spawn(pr, into: c) }
      @engine.gear.inventory_changed(c)
      c["ad_newcomer_until"] = nil
    end
    names.each do |n|
      whole(cl[n], "wield longsword", 0.2)
      whole(cl[n], "wear plate", 0.2)
    end
    names.each { |n| assert(ch(n).items.any? { |i| i.proto_id == "ad_catalog:dominion_plate" && YamiMUD::Gear::ItemData.worn?(i) }, "#{n} wears the plate") }
  end

  def full_health?(npc) = @engine.rpg.resource_value(npc, :health).to_f >= @engine.rpg.resource_max(npc, :health).to_f

  # Fighters keep attacking (as players do: a fighter knocked out of the
  # fight rejoins) until `done` or the time runs out.
  def keep_fighting(cl, names, word, timeout)
    deadline = Time.now + timeout
    until yield || Time.now > deadline
      names.each { |n| cl[n].send_line("attack #{word}") unless @engine.combat.engaged?(ch(n)) }
      sleep 1
    end
    yield
  end

  # Waits up to t seconds for the block; true or false, never raises.
  def eventually(t = 5)
    deadline = Time.now + t
    until (ok = yield)
      break if Time.now > deadline

      sleep 0.05
    end
    ok ? true : false
  end

  # A command whose whole answer is wanted (everything that arrives in `wait`).
  def whole(c, line, wait = 0.6)
    c.drain(0.05)
    c.send_line(line)
    c.drain(wait)
  end

  # How many of `fighters` have damaged `boss` in its current fight.
  def struck_by(boss, fighters)
    eng = @engine.combat.engagement_of(boss)
    dmg = (eng && eng.damage[boss]) || {}
    fighters.count { |c| dmg.keys.any? { |k| k.equal?(c) } }
  end

  # Shared by contribution, as the combat pack's reward policy says: only
  # the fighters share, and every fighter who did at least the minimum
  # share (10%) of the damage does.
  def assert_shared_by_contribution(reward, fighters)
    total = reward[:damage].values.sum
    assert_empty reward[:shares].keys - fighters.map(&:id), "only the fighters share"
    fighters.each do |c|
      next unless reward[:damage].fetch(c.id, 0) * 100.0 / total >= 10

      assert_includes reward[:shares].keys, c.id, "#{c.name} did a tenth of the damage: #{reward[:damage]}"
    end
  end

  def items_of(c, proto) = c.items.select { |i| i.proto_id == proto }.sum { |i| YamiMUD::Gear::ItemData.qty(i) }

  # Every item entity in the world is one object, in one place.
  def assert_no_duplicate_items
    ids = []
    w.each_item { |i| ids << i.id }
    assert_equal ids.size, ids.uniq.size, "an item is in two places"
  end

  # -- 2 players ------------------------------------------------------------------------------------------

  # Two players: creation, their own settlements and handbooks, a party
  # that moves together, a fight together (with their companions) and its
  # shared reward, a trade, PvP protection, and a restart.
  def test_two_players_cooperate_trade_and_persist
    start_engine(@root, overrides)
    cl = create_players(%w[Arden Bryn])
    a, b = ch("Arden"), ch("Bryn")
    # settlements and handbooks: one each, never shared
    homes = [a, b].map { |c| @engine.construction.owned_by("c:#{c.id}").select { |s| s["blueprint"] == "ad_homestead" } }
    assert_equal [1, 1], homes.map(&:size)
    refute_equal homes[0][0]["id"], homes[1][0]["id"]
    [a, b].each { |c| assert_equal 1, c.items.count { |i| i.props&.dig("ad_handbook") } }
    assert_match(/already have your handbook/, cl["Arden"].cmd("handbook replace", /handbook/))
    assert_equal 1, a.items.count { |i| i.props&.dig("ad_handbook") }
    # meet in Concord, form a party, move together
    introductions(cl, w.room("ad_frontier:concord_square"))
    cl["Arden"].cmd("party create", /form a party/)
    cl["Bryn"].drain(0.05)
    cl["Arden"].send_line("party invite Bryn")
    cl["Bryn"].expect(/Arden invites you/)
    cl["Bryn"].cmd("party accept", /./)
    wait_until { @engine.parties.party_of(b) && @engine.parties.party_of(a) == @engine.parties.party_of(b) }
    # Two connections are two queues: Arden may only walk once the server
    # has taken Bryn's follow, or Bryn is left behind (not a bug).
    cl["Bryn"].cmd("party follow Arden", /You follow Arden/)
    wait_until(5) { @engine.parties.party_of(b)&.member(b.id)&.follow == a.id }
    cl["Arden"].cmd("northeast", /Concord Gate/)
    moved = eventually(5) { b.room&.id == "ad_frontier:frontier_gate" }
    assert moved, "Bryn followed Arden to the gate (Bryn is in #{b.room&.id}): #{cl["Bryn"].drain(0.2)}"
    # PvP: never inside the Concord, and newcomers are protected in the reach
    out = whole(cl["Arden"], "attack Bryn")
    refute @engine.combat.engaged?(a), "no fight starts inside the Concord: #{out}"
    refute @engine.combat.engaged?(b)
    # a fight together, companions too
    room = w.room("ad_wastes:old_highway")
    [a, b].each { |c| w.place_character(c, room) }
    pets = [a, b].flat_map { |c| @engine.companions.companions_of(c) }
    pets.each { |p| w.transfer(p, room) } # (they travelled with their owners)
    # (obedience is a roll; here it is controlled: they obey)
    @engine.companions.rng = Object.new.tap { |r| r.define_singleton_method(:rand) { |*| 0.0 } }
    assert(pets.all? { |p| p.room == room })
    foe = w.spawn("ad_catalog:highway_bandit", into: room)
    @engine.rpg.ensure_stats(foe)
    assert full_health?(foe), "the bandit at its own strength"
    seen = []
    @engine.events.subscribe(:combat_reward_distributed) { |e| seen << e if e[:victim].equal?(foe) }
    acted = []
    @engine.events.subscribe(:combat_action_declared) { |e| acted << e[:actor] }
    cl["Arden"].send_line("attack bandit")
    cl["Bryn"].send_line("attack bandit")
    @dbg = [whole(cl["Arden"], "companion attack hound bandit", 0.3), whole(cl["Bryn"], "companion attack veilmoth bandit", 0.3)]
    fell = keep_fighting(cl, %w[Arden Bryn], "bandit", 120) { !seen.empty? }
    assert fell, "two new players and their companions bring down a highway bandit: " \
                 "#{[foe.room&.id, @engine.rpg.resource_value(foe, :health), a.room&.id, b.room&.id].inspect}"
    shares = seen.first[:shares]
    assert_equal [a.id, b.id].sort, (shares.keys & [a.id, b.id]).sort, "both took part and both were rewarded"
    assert_equal 1, seen.size, "one defeat, one reward"
    assert(acted.any? { |x| pets.any? { |p| p.equal?(x) } }, "the companions fought too: #{@dbg.inspect} #{acted.map(&:name).uniq}")
    # a trade: 40 drams for nothing but goodwill, and the sum is the same
    total = drams_total
    shelter = w.room("ad_wastes:highway_shelter")
    [a, b].each { |c| w.place_character(c, shelter) }
    # (a companion's or a technique's concealment from the fight wears off
    # first: nobody can trade with someone they can't see)
    wait_until(60) { [a, b].none? { |c| @engine.combat.states(c).key?("hidden") } }
    ab = [a.balance("drams"), b.balance("drams")]
    t = [whole(cl["Arden"], "trade Bryn"), whole(cl["Bryn"], "trade Arden"), whole(cl["Arden"], "trade offer 40"),
         whole(cl["Bryn"], "trade accept"), whole(cl["Arden"], "trade accept")]
    eventually(5) { b.balance("drams") == ab[1] + 40 }
    assert_equal [ab[0] - 40, ab[1] + 40], [a.balance("drams"), b.balance("drams")], t.inspect
    assert_equal total, drams_total, "a trade moves money, never makes it"
    assert_no_duplicate_items
    # a restart: both keep everything
    keep = { a: [a.balance("drams"), homes[0][0]["id"]], b: [b.balance("drams"), homes[1][0]["id"]] }
    cl.each_value { |c| c.cmd("quit", /./) }
    stop_engine
    start_engine(@root, overrides)
    la = login("arden", "Arden")
    login("bryn", "Bryn")
    wait_until { ch("Arden")&.room && ch("Bryn")&.room }
    a, b = ch("Arden"), ch("Bryn")
    assert_equal keep[:a][0], a.balance("drams")
    assert_equal keep[:b][0], b.balance("drams")
    assert_equal "c:#{a.id}", @engine.construction.structure(keep[:a][1])["owner"]
    assert_equal "c:#{b.id}", @engine.construction.structure(keep[:b][1])["owner"]
    [a, b].each { |c| assert_equal 1, c.items.count { |i| i.props&.dig("ad_handbook") } }
    assert_match(/Directions to Your Settlement/, la.cmd("handbook 15", /Settlement/))
  end

  # -- 6 players ------------------------------------------------------------------------------------------

  # Six players: six homesteads; six miners on one deposit at once; six
  # buyers and sellers at one shop at once; a regional boss brought down by
  # three; a house bought by one and closed to the others; building in the
  # palm lots; two claims on the same ground.
  def test_six_players_compete_and_share_fairly
    start_engine(@root, overrides)
    names = %w[Cato Dara Elio Fenn Gale Hale]
    cl = create_players(names, profs: { "Fenn" => "healing, swordsmanship, medicine, mining" })
    introductions(cl, w.room("ad_frontier:concord_square"))
    ps = names.map { |n| ch(n) }
    homes = ps.flat_map { |c| @engine.construction.owned_by("c:#{c.id}").select { |s| s["blueprint"] == "ad_homestead" } }
    assert_equal 6, homes.map { |s| s["id"] }.uniq.size, "six homesteads, none shared"
    # extraction competition: six miners, one seam, all at once
    seam = w.room("ad_fields:blighted_seams")
    ex = @engine.extraction
    dep = ex.defs.deposit("ad_blighted_seam")
    before = ex.quantity("ad_blighted_seam")
    ps.each do |c|
      w.place_character(c, seam)
      w.spawn("ad_catalog:prospector_pick", into: c) unless c.items.any? { |i| i.proto_id == "ad_catalog:prospector_pick" }
      @engine.gear.inventory_changed(c)
    end
    ores = %w[ad_catalog:iron_ore ad_catalog:copper_ore]
    held = ->(c) { ores.sum { |o| items_of(c, o) } }
    start = ps.to_h { |c| [c.id, held.call(c)] }
    names.each { |n| cl[n].send_line("mine x3") }
    wait_until(90) { ps.none? { |c| ex.busy?(c) } && ps.sum { |c| held.call(c) - start[c.id] }.positive? }
    sleep 1
    gained = ps.sum { |c| held.call(c) - start[c.id] }
    floor = seam.items.select { |i| ores.include?(i.proto_id) }.sum { |i| YamiMUD::Gear::ItemData.qty(i) }
    taken = before - ex.quantity("ad_blighted_seam")
    assert dep, "the seam"
    assert_operator gained, :>, 0
    assert_equal taken.round, gained + floor, "every unit taken from the seam is an item somewhere, and no more"
    # concurrent economy: everyone buys water and sells it back at once
    shop_room = w.room("ad_frontier:market_stalls")
    ps.each { |c| w.place_character(c, shop_room) }
    total = drams_total
    keeper = shop_room.npcs.find { |n| n.proto_id == "ad_frontier:frontier_trader" }
    had = ps.to_h { |c| [c.id, items_of(c, "ad_catalog:water_cell")] }
    names.each { |n| 3.times { cl[n].send_line("buy water") } }
    wait_until(20) { ps.all? { |c| items_of(c, "ad_catalog:water_cell") >= had[c.id] + 3 } }
    sleep 0.5
    spent = total - drams_total
    assert_operator spent, :>, 0
    bought = ps.sum { |c| items_of(c, "ad_catalog:water_cell") - had[c.id] }
    assert_equal 18, bought, "each paid purchase is exactly one cell"
    assert keeper
    assert_no_duplicate_items
    # and everyone sells ore to the same stall at the same moment
    ps.each do |c|
      3.times { w.spawn("ad_catalog:iron_ore", into: c) }
      @engine.gear.inventory_changed(c)
    end
    ore = ps.to_h { |c| [c.id, items_of(c, "ad_catalog:iron_ore")] }
    cash = ps.to_h { |c| [c.id, c.balance("drams")] }
    sup = eco.ledger.supply("drams")
    names.each { |n| 6.times { cl[n].send_line("sell ore") } } # (each command sells one stack; all sent at once)
    sold = eventually(20) { ps.all? { |c| items_of(c, "ad_catalog:iron_ore").zero? } }
    assert sold, "everyone's ore sold: #{ps.map { |c| [c.name, ore[c.id], items_of(c, 'ad_catalog:iron_ore')] }} #{whole(cl[names.first], 'sell ore')}"
    sleep 0.5
    gains = ps.map { |c| c.balance("drams") - cash[c.id] }
    ps.each { |c| assert_equal 0, items_of(c, "ad_catalog:iron_ore"), "#{c.name} sold their ore (a stack sells whole)" }
    floor = shop_room.items.count { |i| i.proto_id == "ad_catalog:iron_ore" }
    assert_equal 0, floor, "none dropped or left behind"
    assert(gains.all?(&:positive?), "every seller was paid: #{gains}")
    # what the sellers got came from the stall (or, for a stall with no
    # till, was issued by it), and nothing else moved: circulation minus
    # what is stored in accounts (tills, treasuries) grew by exactly that
    now = eco.ledger.supply("drams")
    assert_equal gains.sum, (now["circulating"] - sup["circulating"]) - (now["stored"] - sup["stored"]), "#{sup} -> #{now}"
    assert_empty eco.ledger.audit, "the ledger balances"
    assert_no_duplicate_items
    # a regional boss at its own strength: three prepared fighters and a
    # healer who never strikes it; rewards by contribution, support counted
    den = w.room("ad_caverns:lithovore_den")
    trio = ps.first(3)
    healer = ps[3]
    prepare!(cl, names.first(4))
    (trio + [healer]).each { |c| w.place_character(c, den) }
    party = @engine.parties.create(trio.first)
    (trio.drop(1) + [healer]).each { |c| @engine.parties.join!(party, c, via: "test") }
    boss = den.npcs.find { |n| n.proto_id == "ad_catalog:lithovore" } || w.spawn("ad_catalog:lithovore", into: den)
    @engine.rpg.ensure_stats(boss)
    assert full_health?(boss), "the Lithovore at full strength"
    rewarded = []
    @engine.events.subscribe(:combat_reward_distributed) { |e| rewarded << e if e[:victim].equal?(boss) }
    names.first(3).each { |n| cl[n].send_line("attack lithovore") }
    fell = keep_fighting(cl, names.first(3), "lithovore", 300) do
      # (1.0.13) as a healer would: when one of the fighters is short of what
      # Shared Breath gives, which is stamina (given to the rested it restores
      # nothing, and rightly counts for nothing). Tried again soon if it isn't
      # ready: a fight can be shorter than two of its cooldowns.
      rpg = @engine.rpg
      # (1.0.36) Basic blows and defending cost no stamina any more, so a
      # fighter is winded here by hand, as by a sprint. (1.2.0) All who fight,
      # not only the first: help counts up to the harm its receiver has taken,
      # and the boss may never strike that one.
      if (Time.now - (@last_breath ||= Time.at(0))) > 4
        trio.each { |c| rpg.set_resource(c, :stamina, rpg.resource_max(c, :stamina) / 2.0) if @engine.combat.engaged?(c) }
      end
      winded = trio.any? { |c| @engine.combat.engaged?(c) && rpg.resource_value(c, :stamina).to_f < rpg.resource_max(c, :stamina).to_f - 5 }
      if @engine.combat.engagement_of(boss) && winded && (Time.now - (@last_breath ||= Time.at(0))) > 4
        (@breath_out ||= []) << whole(cl["Fenn"], "perform ad_shared_breath", 0.2)
        @last_breath = Time.now
      end
      !rewarded.empty?
    end
    assert fell, "three prepared players bring down a regional boss: #{@engine.rpg.resource_value(boss, :health)}"
    assert_equal 1, rewarded.size, "one defeat, one reward"
    assert_shared_by_contribution(rewarded.first, trio + [healer])
    contribution = rewarded.first[:contribution]
    trio.each { |c| assert_operator contribution.dig(c.id, "damage").to_f, :>, 0, "#{c.name} fought" }
    assert_operator contribution.dig(healer.id, "support").to_f, :>, 0, "the healer's support is counted: #{contribution} #{@breath_out.inspect}"
    assert_equal 0, contribution.dig(healer.id, "damage").to_f
    assert_includes rewarded.first[:shares].keys, healer.id, "and rewarded"
    trio.each { |c| assert_operator rewarded.first[:shares][c.id].to_f, :>, 0 }
    # property: one buys the lodging house; the others can't get in
    lodging = w.room("ad_frontier:settlers_row")
    buyer = ps[3]
    eco.issue(to: buyer, cur: "drams", amount: 2000, source: "test", force: true)
    w.place_character(buyer, w.room("ad_frontier:lodging_house"))
    bought = whole(cl[buyer.name], "property buy")
    wait_until(5) { @engine.properties.owns?(buyer, "ad_lodging_house") }
    assert @engine.properties.owns?(buyer, "ad_lodging_house"), bought
    refute(ps.reject { |c| c.equal?(buyer) }.any? { |c| @engine.properties.owns?(c, "ad_lodging_house") }, "one owner")
    w.place_character(buyer, lodging)
    whole(cl[buyer.name], "property lock lodging", 0.3)
    # A stranger: not the owner, and not staff (the first account made is
    # the server's owner, and staff may go anywhere; with six accounts made
    # at once, which one that is varies)
    stranger = ps.reject { |c| c.equal?(buyer) }.find { |c| !@engine.properties.send(:staff?, c) }
    w.place_character(stranger, lodging)
    out = whole(cl[stranger.name], "west")
    refute_equal "ad_frontier:lodging_house", stranger.room.id, "a stranger can't walk into someone's home: #{out}"
    # construction: a shelter in the palm lots belongs to its builder; a
    # second player can't build inside it
    palms = w.room("ad_wastes:palm_terraces")
    builder = ps[5]
    w.place_character(builder, palms)
    { "alloy_scrap" => 10, "carbon_composite" => 6 }.each { |p, n| n.times { w.spawn("ad_catalog:#{p}", into: builder) } }
    w.spawn("ad_catalog:multitool", into: builder)
    @engine.gear.inventory_changed(builder)
    planned = whole(cl[builder.name], "build plan dune shelter north")
    project = @engine.construction.instance_variable_get(:@projects).values.find { |p| p["blueprint"] == "ad_dune_shelter" && p["status"] != "completed" }
    assert project, "a project was planned: #{planned}"
    @engine.construction.admin_complete!("test", project)
    shelter = @engine.construction.owned_by("c:#{builder.id}").find { |s| s["blueprint"] == "ad_dune_shelter" }
    assert shelter
    # territory: two players found a settlement on the same ground at the same moment; one wins
    claim = w.room("ad_wastes:wayhouse_ruins")
    rivals = [ps[0], ps[1]]
    rivals.each do |c|
      w.place_character(c, claim)
      eco.issue(to: c, cur: "drams", amount: 2000, source: "test", force: true)
    end
    rivals.each { |c| cl[c.name].send_line("territory found ad_settlement #{c.name}hold") }
    sleep 2
    holders = @engine.territories.at(claim).select { |h| h.type.id == "ad_settlement" }
    assert_equal 1, holders.size, "one settlement per ground, and one of them got it"
    assert_includes rivals.map { |c| "c:#{c.id}" }, holders.first.controller
    assert_no_duplicate_items
  end

  # -- 10 players -----------------------------------------------------------------------------------------

  # Ten players at once: a storm of trades, gifts and bank deposits sent
  # without waiting, the world boss fought by six, faction warfare in the
  # reach, and a restart: money and items are conserved throughout.
  def test_ten_players_at_once_conserve_everything
    start_engine(@root, overrides)
    names = %w[Ira Jun Kai Lio Mae Nia Oto Pia Quin Ras]
    cl = create_players(names)
    introductions(cl, w.room("ad_frontier:concord_square"))
    ps = names.map { |n| ch(n) }
    assert_equal 10, ps.map { |c| ad_settlement(c) }.compact.uniq.size, "ten homesteads"
    square = w.room("ad_frontier:concord_square")
    ps.each { |c| w.place_character(c, square) }
    total = drams_total
    # every second player pays the next 5 drams and hands them a water
    # cell, three times over: all sent at once, without waiting
    ps.each do |c|
      3.times { w.spawn("ad_catalog:water_cell", into: c) }
      @engine.gear.inventory_changed(c)
    end
    cells = ps.sum { |c| items_of(c, "ad_catalog:water_cell") }
    start = ps.to_h { |c| [c.id, [c.balance("drams"), items_of(c, "ad_catalog:water_cell")]] }
    3.times do
      names.each_with_index.select { |_, i| i.even? }.each do |n, i|
        cl[n].send_line("pay #{names[i + 1]} 5")
        cl[n].send_line("give 1 water to #{names[i + 1]}")
      end
    end
    eventually(10) { ps.each_with_index.all? { |c, i| c.balance("drams") == start[c.id][0] + (i.even? ? -15 : 15) } }
    sleep 0.5
    ps.each_with_index do |c, i|
      assert_equal start[c.id][0] + (i.even? ? -15 : 15), c.balance("drams"), "#{c.name}: exactly three payments"
      assert_equal start[c.id][1] + (i.even? ? -3 : 3), items_of(c, "ad_catalog:water_cell"), "#{c.name}: exactly three cells"
    end
    assert_equal total, drams_total, "paying in a storm creates no money"
    assert_equal cells, ps.sum { |c| items_of(c, "ad_catalog:water_cell") }, "giving in a storm creates no water"
    assert_no_duplicate_items
    # the bank: ten deposits at once
    bank = w.room("ad_frontier:concord_bank")
    ps.each { |c| w.place_character(c, bank) }
    opened = whole(cl[names.first], "bank open")
    names.drop(1).each { |n| cl[n].send_line("bank open") }
    sleep 1
    before = ps.to_h { |c| [c.id, c.balance("drams")] }
    names.each { |n| cl[n].send_line("deposit 50") }
    deposited = eventually(20) { ps.all? { |c| c.balance("drams") == before[c.id] - 50 } }
    assert deposited, "ten deposits went through: #{opened} / #{whole(cl[names.first], 'bank')}"
    in_bank = ps.sum { |c| eco.accounts_of(c).select { |acc| eco.bank_account?(acc) }.sum { |acc| eco.ledger.balance(acc["id"], "drams") } }
    assert_equal total, drams_total + in_bank, "deposited, never doubled"
    # ten withdrawals at once
    before = ps.to_h { |c| [c.id, c.balance("drams")] }
    names.each { |n| cl[n].send_line("withdraw 30") }
    withdrawn = eventually(20) { ps.all? { |c| c.balance("drams") == before[c.id] + 30 } }
    assert withdrawn, "ten withdrawals went through"
    sleep 0.5
    in_bank = ps.sum { |c| eco.accounts_of(c).select { |acc| eco.bank_account?(acc) }.sum { |acc| eco.ledger.balance(acc["id"], "drams") } }
    assert_equal total, drams_total + in_bank, "withdrawn once each, never doubled"
    ps.each { |c| assert_equal before[c.id] + 30, c.balance("drams"), "#{c.name}: one withdrawal" }
    # the world boss at its own strength, six prepared fighters
    sky = w.room("ad_wastes:fallen_skyship")
    six = ps.first(6)
    prepare!(cl, names.first(6))
    six.each { |c| w.place_character(c, sky) }
    boss = sky.npcs.find { |n| n.proto_id == "ad_catalog:starfall_dreadnought" } || w.spawn("ad_catalog:starfall_dreadnought", into: sky)
    @engine.rpg.ensure_stats(boss)
    assert full_health?(boss), "the Dreadnought at full strength"
    rewarded = []
    @engine.events.subscribe(:combat_reward_distributed) { |e| rewarded << e if e[:victim].equal?(boss) }
    # (1.0.12) four of them read the fight four ways, over Telnet
    { names[0] => "combat cinematic", names[1] => "combat compact", names[2] => "combat summary on", names[3] => "combat hud on" }
      .each { |n, line| whole(cl[n], line, 0.2) }
    fell = keep_fighting(cl, names.first(6), "dreadnought", 420) { !rewarded.empty? }
    assert fell, "six prepared players bring down a world boss: #{@engine.rpg.resource_value(boss, :health)}"
    told = names.first(4).to_h { |n| [n, YamiMUD::ANSI.strip(cl[n].drain(1.5))] }
    assert_match(/WORLD BOSS: STARFALL DREADNOUGHT/, told[names[0]], "announced")
    assert_match(/VICTORY .*Starfall Dreadnought is defeated!/, told[names[0]])
    assert_match(/(?:↳|->) \d+ \w+ damage/, told[names[0]], "the cinematic reader's own blows, with their amounts")
    refute_match(/^\s+(?:↳|->) \d+ \w+ damage/, told[names[1]], "compact: one line per event")
    assert_match(/COMBAT COMPLETE/, told[names[2]], "the summary")
    assert_match(/(?:⚔|>) .*Starfall Dreadnought.* \d+%/, told[names[3]], "the combat line above the prompt")
    assert_equal 1, rewarded.size, "one world boss, one reward"
    # Shared by contribution, as the combat pack's reward policy says: only
    # the fighters, and every fighter who did at least its minimum share
    # (10%) of the damage.
    assert_shared_by_contribution(rewarded.first, six)
    assert_operator rewarded.first[:shares].size, :>=, 2, "a world boss is a group's reward: #{rewarded.first[:damage]}"
    loot = sky.items.select { |i| i.proto_id == "ad_catalog:skyship_aegis" } + six.flat_map { |c| c.items.select { |i| i.proto_id == "ad_catalog:skyship_aegis" } }
    assert_operator loot.size, :<=, 1, "its guaranteed shield drops once"
    # faction warfare: the reach's objectives exist and PvP is on there for the enlisted
    wf = @engine.warfare
    %w[signal_mast relay_huts reach_depot_stores].each { |o| assert wf.defs.objective(o), o }
    reach = w.room("ad_contested:signal_hill")
    assert @engine.combat.pvp_allowed?(reach)
    refute @engine.combat.pvp_allowed?(square)
    # a restart with everyone: nothing lost, nothing doubled
    keep = ps.to_h { |c| [c.name, [c.balance("drams"), c.items.map(&:proto_id).sort, ad_settlement(c)]] }
    cl.each_value { |c| c.send_line("quit") }
    sleep 1
    stop_engine
    start_engine(@root, overrides)
    names.each { |n| login(n.downcase, n) }
    wait_until(20) { names.all? { |n| ch(n)&.room } }
    names.each do |n|
      c = ch(n)
      assert_equal keep[n][0], c.balance("drams"), n
      assert_equal keep[n][1], c.items.map(&:proto_id).sort, n
      assert_equal keep[n][2], ad_settlement(c), n
    end
    assert_no_duplicate_items
  end

  def ad_settlement(c) = @engine.construction.owned_by("c:#{c.id}").find { |s| s["blueprint"] == "ad_homestead" }&.[]("id")

  # -- 1 player ---------------------------------------------------------------------------------------------

  # Alone on the server: a new player can still progress. Quests that need
  # no one else, NPC shops that buy what they dig, enemies one can beat.
  def test_one_player_progresses_alone
    start_engine(@root, overrides)
    cl = create_players(%w[Solo])
    c = ch("Solo")
    w.place_character(c, w.room("ad_frontier:gathering_hall"))
    assert_match(/Quest accepted: Welcome to Concord/, cl["Solo"].cmd("quest accept welcome", /Quest accepted.*\./))
    # walk the Crossing: the notice wall, the recruitment hall, the bounty office, the menagerie
    { "south" => /Concord Square/, "west" => /Notice Wall/, "east" => /Concord Square/, "north" => /Gathering Hall/ }.each { |d, re| cl["Solo"].cmd(d, re) }
    cl["Solo"].cmd("north", /Recruitment Hall/)
    cl["Solo"].cmd("south", /Gathering Hall/)
    cl["Solo"].cmd("east", /Bounty Office/)
    cl["Solo"].cmd("west", /Gathering Hall/)
    cl["Solo"].cmd("south", /Concord Square/)
    cl["Solo"].cmd("south", /Water Tower/)
    cl["Solo"].cmd("south", /Settlers' Row/)
    cl["Solo"].cmd("east", /Menagerie/)
    w.place_character(c, w.room("ad_frontier:gathering_hall"))
    before = c.balance("drams")
    assert_match(/Quest complete: Welcome to Concord/, cl["Solo"].cmd("quest complete welcome", /Quest complete.*!/))
    wait_until(5) { c.balance("drams") > before }
    # NPC markets buy what a solo player digs, with nobody else online
    w.place_character(c, w.room("ad_frontier:market_stalls"))
    3.times { w.spawn("ad_catalog:iron_ore", into: c) }
    @engine.gear.inventory_changed(c)
    before = c.balance("drams")
    cl["Solo"].cmd("sell ore", /./)
    wait_until(5) { c.balance("drams") > before }
    # retreat, defeat and recovery: a new player alone against an elite
    # (the Reaver captain, at its own strength) can break off the fight,
    # and if beaten wakes at home with what they carried
    road = w.room("ad_wastes:old_highway")
    w.place_character(c, road)
    c["ad_newcomer_until"] = nil
    elite = w.spawn("ad_catalog:reaver_captain", into: road)
    @engine.rpg.ensure_stats(elite)
    assert full_health?(elite)
    # (1.0.13) defeats are watched from the first blow: waking at home also
    # takes a player off the road, and must never pass for a flight
    defeated = []
    @engine.events.subscribe(:combat_character_defeated) { |e| defeated << e if e[:entity].equal?(c) }
    fled = false
    # (1.0.39) The luck of it is measured in test_ad_balance (about two
    # tries in five get a new player away from this one, so now and then they were
    # beaten first, by the rules): here the first try fails and the next
    # works, whatever the pace of the host.
    tries_made = 0
    dice = Struct.new(:value) { def rand(n = nil) = n.is_a?(Integer) ? 0 : value }
    @engine.combat.define_singleton_method(:flee!) do |a|
      a.rng = dice.new((tries_made += 1) == 1 ? 0.999 : 0.0) if a.actor.equal?(c)
      super(a)
    end
    2.times do |attempt|
      cl["Solo"].send_line("attack captain")
      assert eventually(15) { @engine.combat.engaged?(c) }, "the fight starts"
      tries = 0
      20.times do
        out = whole(cl["Solo"], "flee", 1.0)
        tries += 1
        break unless defeated.empty?

        fled = c.room != road || !@engine.combat.engaged?(c)
        break if fled

        @flee_out = out
      end
      break if fled
      # Beaten before a single flee could be tried (a host stalled for
      # seconds; seen in full suite runs only): one fresh attempt after waking.
      # Beaten while fleeing, or a second time, is a failure.
      flunk "beaten while trying to flee (#{tries} tries): #{@flee_out}" if tries > 1 || attempt == 1
      assert eventually(40) { c.room&.id == c["home"] && @engine.combat.send(:alive?, c) }, "awake at home before trying again"
      @engine.rpg.set_resource(c, :health, @engine.rpg.resource_max(c, :health))
      defeated.clear
      w.place_character(c, road)
      wait_until(10) { @engine.combat.send(:alive?, elite) }
    end
    assert fled, "a player can break off a fight they are losing: #{@flee_out}"
    assert_empty defeated, "fled, not beaten"
    assert_operator tries_made, :>=, 2, "a try that fails leaves them in the fight, to try again"
    @engine.combat.singleton_class.remove_method(:flee!)
    # (1.0.12) a second 'flee' already typed may still be under way: it
    # would carry them off the road again once put back (seen 1 run in 8,
    # 1.0.11 too). Wait for it to finish first.
    f = @engine.combat.fighter(c)
    wait_until(10) { f.current.nil? && f.queue.empty? }
    sleep 0.5
    # (1.0.39) Their wounds are seen to first: some runs got away, bled to
    # defeat a moment later, and were put back on the road as they woke.
    @engine.combat.injuries(c).map { |i| i["id"] }.each { |id| @engine.combat.treat(c, id) }
    assert eventually(40) { @engine.combat.send(:alive?, c) }, "on their feet"
    @engine.rpg.set_resource(c, :health, @engine.rpg.resource_max(c, :health))
    # and the second time, they stay until they fall (what they carry is
    # counted now: fleeing may have passed a relic site, whose survey gives
    # a cipher)
    w.place_character(c, road)
    kit = c.items.map(&:proto_id).sort
    defeated.clear
    # (real time: a loaded host is slower)
    keep_fighting(cl, %w[Solo], "captain", 360) { !defeated.empty? || c.room != road }
    refute_empty defeated, "beaten (captain alive: #{@engine.combat.send(:alive?, elite)}, captain health #{@engine.rpg.resource_value(elite, :health).to_f.round}, " \
                           "player in #{c.room&.id}, health #{@engine.rpg.resource_value(c, :health).to_f.round})"
    assert eventually(30) { c.room&.id == c["home"] }, "beaten, they wake at home (#{c.room&.id}, home #{c['home']})"
    assert_operator @engine.rpg.resource_value(c, :health).to_f, :>, 0
    assert_equal kit, c.items.map(&:proto_id).sort, "with everything they carried"
    assert_match(/./, cl["Solo"].cmd("look", /./), "and can play on")
    # ordinary enemies are a single player's match (tiers 1-3)
    exp = YAML.safe_load_file(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "creatures.yml"))["creatures"]
    assert(exp.values.select { |x| x["rank"].nil? }.all? { |x| x["tier"] <= 3 })
  end
end

# (1.0.9) Two Ashen Dominion players through a copyover: the real launcher
# as a child process (copyover replaces the process), both connections
# kept, and each keeps their drams, kit, handbook and homestead.
class TestAshenDominionMultiplayerCopyover < Minitest::Test
  include SwallowedErrors::Checks
  BIN = File.join(YamiMUD::ROOT, "bin", "yamimud")

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @port = TCPServer.new("127.0.0.1", 0).then { |s| s.addr[1].tap { s.close } }
    @log = File.join(@root, "server.log")
    cfg = {
      "network" => { "host" => "127.0.0.1", "port" => @port, "linkdead_timeout" => 60, "commands_per_second" => 50, "command_burst" => 100 },
      "tls" => { "enabled" => false }, "websocket" => { "enabled" => false },
      "storage" => { "fsync" => false },
      "security" => { "pbkdf2_iterations" => 1000, "scrypt_n" => 1024, "min_password_length" => 6, "landlock" => "off",
                      "dev_first_account_owner" => true, "connections_per_minute" => 1000 },
      "game" => { "content_packs" => TestAshenDominionMultiplayer::PACKS, "start_room" => "ad_meridian:hab_ring", "strict_content" => true },
      "world" => { "currency" => "drams" },
      "logging" => { "file" => "server.log", "stdout" => false },
      "server" => { "pulse" => 0.02 }
    }
    @config = File.join(@root, "ad.yml")
    File.write(@config, YAML.dump(cfg))
    start_server
    @clients = []
  end

  def start_server
    @pid = Process.spawn(RbConfig.ruby, BIN, "--config", @config, "--root", @root, out: File.join(@root, "stdout.log"), err: File.join(@root, "stdout.log"))
    deadline = Time.now + 60
    begin
      TCPSocket.new("127.0.0.1", @port).close
    rescue Errno::ECONNREFUSED
      raise "server did not start: #{File.read(File.join(@root, 'stdout.log')) rescue ''}" if Time.now > deadline

      sleep 0.2
      retry
    end
  end

  def back_in(name)
    c = TestClient.new(@port)
    @clients << c
    c.expect("Account name:", timeout: 15)
    c.cmd(name.downcase, "Password", timeout: 15)
    c.cmd("secret123", "Choice:", timeout: 15)
    c.cmd("1", "> ", timeout: 30)
    c.drain(0.3)
    c
  end

  def drams_of(c) = c.cmd("wallet", /drams/)[/(\d+) drams/, 1].to_i
  def kit_of(c)
    c.drain(0.1)
    c.send_line("inventory")
    c.drain(0.8).lines.map(&:strip).reject { |l| l.empty? || l.start_with?("<HP") }.sort
  end

  def teardown
    @clients.each(&:close)
    begin
      Process.kill("TERM", @pid)
      Timeout.timeout(15) { Process.wait(@pid) }
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    rescue Timeout::Error
      Process.kill("KILL", @pid)
      Process.wait(@pid)
    end
    collect_server_incidents(@log)
    super
  end

  def make(name, civ)
    c = TestClient.new(@port)
    @clients << c
    c.expect("Account name:", timeout: 15)
    c.cmd(name.downcase, "(y/n)")
    c.cmd("y", "Choose a password:")
    c.cmd("secret123", "Repeat the password:")
    c.cmd("secret123", "Choice:")
    c.cmd("new", "Character name:")
    c.cmd(name, /Choose 1-3/)
    c.cmd(civ.to_s, %r{0/4})
    c.cmd("swordsmanship, mining, construction, trading", /Your spread/)
    c.cmd("strength 6 durability 6 reflexes 4 perception 4", /Choose 1-6/)
    c.cmd("1", /Choose 1-6/)
    c.cmd("1", /Type 'yes'.*to begin/)
    c.cmd("yes", /how the desert treats you|Everything else: +handbook/, timeout: 30)
    c.drain(0.3)
    c
  end

  # (1.0.10) A content reload, a backup, an unexpected shutdown (SIGKILL)
  # and a restore of that backup: after the crash each player has exactly
  # what the server had acknowledged, and the restore (done offline, by
  # hand: never automatic) brings back exactly the backup's world.
  def test_reload_crash_and_restore_keep_or_bring_back_exactly_what_was_saved
    owner = make("Ulla", 1)
    other = make("Vane", 3)
    start = [owner, other].map { |c| [drams_of(c), kit_of(c)] }
    assert_match(/Content pack ashen_dominion reloaded/, owner.cmd("reload ashen_dominion", /reloaded|failed/, timeout: 60))
    assert_equal start, [owner, other].map { |c| [drams_of(c), kit_of(c)] }, "a content reload changes no one's things"
    backup = owner.cmd("backup", /Backup written: \S+|failed/i, timeout: 60)[/Backup written: (\S+)/, 1]
    assert backup, "a backup"
    # after the backup: the owner drops their lantern (acknowledged by the server)
    owner.cmd("drop lantern", /You drop/)
    owner.cmd("save", /./)
    sleep 1
    dropped = [drams_of(owner), kit_of(owner)]
    refute_equal start[0][1], dropped[1]
    # an unexpected shutdown
    Process.kill("KILL", @pid)
    Process.wait(@pid)
    @clients.each(&:close)
    @clients = []
    start_server
    owner = back_in("Ulla")
    other = back_in("Vane")
    assert_equal dropped, [drams_of(owner), kit_of(owner)], "what was acknowledged before the crash is kept, once"
    assert_equal start[1], [drams_of(other), kit_of(other)]
    # restoring the backup is an administrator's deliberate, offline act
    @clients.each(&:close)
    @clients = []
    Process.kill("TERM", @pid)
    Process.wait(@pid)
    out = IO.popen([RbConfig.ruby, BIN, "--config", @config, "--root", @root, "--restore", backup], err: %i[child out], &:read)
    assert $?.success?, out
    start_server
    owner = back_in("Ulla")
    other = back_in("Vane")
    assert_equal start, [owner, other].map { |c| [drams_of(c), kit_of(c)] }, "the backup's world, exactly"
    errors = File.readlines(@log).grep(/ERROR|FATAL/)
    assert_empty errors, "no errors through reload, crash and restore"
  end

  def test_two_players_keep_everything_through_a_copyover
    owner = make("Ulla", 1)
    other = make("Vane", 3)
    before = [owner, other].map do |c|
      [c.cmd("wallet", /drams/), c.cmd("handbook 15", /walking directions in order: [a-z, ]+\)/)[/Settlement:\s+(.*)/, 1]]
    end
    owner.send_line("copyover")
    owner.expect("Hot reboot complete.", timeout: 60)
    other.expect("Hot reboot complete.", timeout: 60)
    after = [owner, other].map do |c|
      c.drain(0.3)
      [c.cmd("wallet", /drams/), c.cmd("handbook 15", /walking directions in order: [a-z, ]+\)/)[/Settlement:\s+(.*)/, 1]]
    end
    assert_equal before.map(&:last), after.map(&:last), "each keeps their homestead"
    assert_equal before.map { |w, _| w[/(\d+) drams/, 1] }, after.map { |w, _| w[/(\d+) drams/, 1] }, "and their drams"
    assert_match(/already have your handbook/, owner.cmd("handbook replace", /handbook\./))
    owner.cmd("say still here", "You say")
    errors = File.readlines(@log).grep(/ERROR|FATAL/)
    assert_empty errors, "no errors through the copyover"
  end
end
