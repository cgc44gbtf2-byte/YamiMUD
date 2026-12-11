# frozen_string_literal: true

require_relative "support"

# The whole engine, at random (0.27.0): players connected over real
# telnet connections type random commands from every system (moving,
# taking and giving, wearing, shopping, fighting, taming, commanding
# companions, riding and boarding, talking), while a director puts them
# where things happen and hands them things to use; between bursts the
# server is restarted and everyone logs back in.
#
# After every burst, on the engine's own thread:
#
#   - the world's integrity report is empty (every entity placed once, in
#     the container that lists it, under a unique, registered id)
#   - the economy's ledger audit is empty (every currency sums to zero,
#     holds match, no unbalanced transaction)
#   - companions: every owned one indexed once, under its owner
#   - fights: every combatant in an engagement is in the world
#   - resources: every value within 0 and its maximum
#   - every player online stands in a room
#
# Across each restart, for every player: the same money, the same things
# carried (by prototype), the same companions (by id), the same room.
#
# Anything the engine catches and carries on from fails the test (as in
# every integration test). WHOLE_SEEDS (e.g. 1-5) and WHOLE_STEPS set the
# size; the default runs in the normal suite.
class TestWholeEngineRandom < Minitest::Test
  include IntegrationHelpers

  PACKS = %w[example worldkit rpg resources equipment combat appearance vehicles economy companions].freeze

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => PACKS, "start_room" => "sanctum:hall" } }, {})
  end

  def seeds
    a, b = ENV.fetch("WHOLE_SEEDS", "1").split("-").map(&:to_i)
    (a..(b || a)).to_a
  end

  def steps = ENV.fetch("WHOLE_STEPS", "120").to_i

  NAMES = %w[Aria Bran Cora].freeze
  ROOMS = %w[companions:stable companions:den companions:workshop companions:barracks sanctum:hall].freeze
  WORDS = %w[meat cub wolf horse collar net sword lantern coin egg oats flask clay stablemaster tinker sellsword villager
             all 1 2 aria bran cora].freeze

  # What a player might type: every system, with words that sometimes
  # name something here.
  def command(rng)
    w = -> { WORDS.sample(random: rng) }
    [
      -> { %w[n s e w u d north south east west].sample(random: rng) }, -> { "look" }, -> { "inventory" }, -> { "score" },
      -> { "get #{w.()}" }, -> { "get all" }, -> { "drop #{w.()}" }, -> { "give #{w.()} #{NAMES.sample(random: rng)}" },
      -> { "wear #{w.()}" }, -> { "remove #{w.()}" }, -> { "kill #{w.()}" }, -> { "flee" },
      -> { "tame cub" }, -> { "capture cub" }, -> { "feed #{w.()} meat" }, -> { "hatch egg" }, -> { "companions" },
      -> { "companion #{%w[follow stay status store retrieve bond abilities].sample(random: rng)} #{rng.rand(1..3)}" },
      -> { "companion behavior #{rng.rand(1..3)} #{%w[aggressive defensive passive protective].sample(random: rng)}" },
      -> { "companion buy warhorse" }, -> { "companion recruit sellsword" }, -> { "companion offers" },
      -> { "companion give #{rng.rand(1..3)} #{NAMES.sample(random: rng)}" }, -> { "companion accept" },
      -> { "mount horse" }, -> { "dismount" }, -> { "board #{w.()}" }, -> { "list" }, -> { "buy #{w.()}" }, -> { "sell #{w.()}" },
      -> { "say #{%w[hello hi ok].sample(random: rng)}" }, -> { "emote waves" }, -> { "eat #{w.()}" }
    ].sample(random: rng).call
  end

  # A command that makes sense where the player is: a real exit, a thing
  # here or carried, someone here, one of their companions. (A third of
  # commands stay blind, from `command`, so failures are exercised too.)
  def smart_command(rng, name)
    return command(rng) if rng.rand < 0.33

    view = on_loop do
      c = char(name)
      next nil unless c&.room

      kw = ->(e) { Array(e.keywords).first.to_s }
      { exits: c.room.exits.keys.map(&:to_s), items: c.room.contents.select { |e| e.is_a?(YamiMUD::Item) }.map(&kw),
        mobs: c.room.contents.select { |e| e.is_a?(YamiMUD::Mobile) }.map(&kw),
        carried: c.items.map(&kw), others: c.room.contents.select { |e| e.is_a?(YamiMUD::Character) && !e.equal?(c) }.map(&:name),
        pets: @engine.companions.companions_of(c).size }
    end
    return command(rng) unless view

    pick = ->(list) { list.reject(&:empty?).sample(random: rng) }
    options = []
    options << -> { pick.(view[:exits]) } << -> { pick.(view[:exits]) } unless view[:exits].empty?
    options << -> { "get #{pick.(view[:items])}" } unless view[:items].empty?
    unless view[:carried].empty?
      options << -> { "drop #{pick.(view[:carried])}" } << -> { "wear #{pick.(view[:carried])}" } << -> { "sell #{pick.(view[:carried])}" }
      options << -> { "hatch #{pick.(view[:carried])}" }
      options << -> { "give #{pick.(view[:carried])} #{pick.(view[:others])}" } unless view[:others].empty?
    end
    unless view[:mobs].empty?
      options << -> { "kill #{pick.(view[:mobs])}" } << -> { "tame #{pick.(view[:mobs])}" } << -> { "look #{pick.(view[:mobs])}" }
      options << -> { "capture #{pick.(view[:mobs])}" } << -> { "companion recruit #{pick.(view[:mobs])}" }
      options << -> { "feed #{pick.(view[:mobs])} meat" }
    end
    if view[:pets].positive?
      n = rng.rand(1..view[:pets])
      options << -> { "companion #{%w[follow stay status store retrieve bond abilities statistics].sample(random: rng)} #{n}" }
      options << -> { "companion behavior #{n} #{%w[aggressive defensive passive protective].sample(random: rng)}" }
      options << -> { "companion feed #{n} meat" } << -> { "companion train #{n} strength" }
      options << -> { "companion give #{n} #{pick.(view[:others])}" } unless view[:others].empty?
    end
    options << -> { "companion accept" } << -> { "list" } << -> { "flee" } << -> { "inventory" }
    options.sample(random: rng).call.to_s
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError, Minitest::Assertion => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError) || r.is_a?(Minitest::Assertion)

    r
  end

  def char(name) = @engine.world.players.find { |c| c.name == name }

  # Puts players where things happen and hands them things to use.
  def direct(rng)
    on_loop do
      w = @engine.world
      NAMES.each do |n|
        c = char(n) or next
        if rng.rand < 0.3
          dest = w.room(ROOMS.sample(random: rng))
          w.move_actor(c, dest, silent: true) if dest && !c.room.equal?(dest)
        end
        if rng.rand < 0.3
          proto = %w[companions:raw_meat companions:snare_net companions:drake_egg companions:leather_collar companions:oats].sample(random: rng)
          w.spawn(proto, into: c)
        end
        if rng.rand < 0.1
          @engine.economy.atomic { @engine.economy.issue(to: c, cur: "crowns", amount: rng.rand(50..400), source: "director") }
        end
      end
    end
  end

  def check(where)
    on_loop do
      w = @engine.world
      probs = w.integrity_report
      assert_empty probs, "#{where}: world integrity: #{probs.first(5).join('; ')}"
      audit = @engine.economy.ledger.audit
      assert_empty audit, "#{where}: ledger: #{audit.first(5).join('; ')}"
      cs = @engine.companions
      idx = cs.instance_variable_get(:@by_owner)
      seen = {}
      idx.each do |owner_id, ids|
        ids.each_key do |id|
          e = w.find(id)
          assert e && cs.companion?(e) && e.companion_data["o"] == owner_id, "#{where}: companion index: #{id} under #{owner_id}"
          refute seen[id], "#{where}: #{id} indexed twice"
          seen[id] = true
        end
      end
      cs.each_companion { |c| assert seen[c.id], "#{where}: #{c.id} owned but not indexed" if c.companion_data["o"] }
      @engine.combat.engagements.each do |eng|
        eng.actors.each { |a| assert a.world, "#{where}: #{a.name} fights in engagement #{eng.id} but is not in the world" }
      end
      rpg = @engine.rpg
      w.each_entity do |e|
        next unless (b = rpg.block(e))

        b.resource_ids.each do |r|
          v = b.current(r).to_f
          m = b.max(r).to_f
          assert_operator v, :>=, -0.001, "#{where}: #{e.name} #{r} #{v}"
          assert_operator v, :<=, m + 0.001, "#{where}: #{e.name} #{r} #{v} over #{m}" if m.positive?
        end
      end
      w.players.each { |c| assert c.room, "#{where}: #{c.name} is nowhere" }
    end
  end

  # What must survive a restart, per player.
  def state_of(name)
    on_loop do
      c = char(name) or next nil
      items = []
      walk = ->(holder) { holder.items.each { |i| items << i.proto_id.to_s; walk.(i) if i.respond_to?(:items) } }
      walk.(c)
      { "money" => @engine.economy.carried(c, "crowns").to_f, "items" => items.sort, "room" => c.room&.id,
        "companions" => @engine.companions.companions_of(c).map(&:id).sort }
    end
  end

  # Every command each client sent has been handled: a client's commands
  # run in order, so once its marker is echoed, all before it are done.
  def settle(clients)
    @marker = (@marker || 0) + 1
    clients.each { |c| c.cmd("say marker#{@marker}", /You say[^\n]*marker#{@marker}\b/, timeout: 30) } # (its own echo, not a neighbour's)
  end

  def wait_quiet = sleep(0.3)

  # Events counted across every restart: what the run actually did.
  COUNTED = %i[after_move combat_hostility combat_character_defeated combat_action_completed item_taken item_dropped item_given
               companion_acquired companion_tamed companion_hatched companion_fed companion_transferred companion_defeated
               companion_recovered character_login character_logout].freeze

  def start
    start_engine(@root, config) { |e| e.accounts.create("Root", "secret123", role: "owner") unless e.accounts.find("Root") }
    @counts ||= Hash.new(0)
    COUNTED.each { |ev| @engine.events.subscribe(ev, owner: :whole_test) { @counts[ev] += 1 } }
  end

  def test_the_whole_engine_at_random
    seeds.each do |seed|
      @root = tmpdir
      FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
      rng = Random.new(seed)
      start
      clients = NAMES.map { |n| new_player(n.downcase, n) }
      bursts = [steps / 40, 1].max
      bursts.times do |b|
        direct(rng)
        40.times do
          i = rng.rand(clients.size)
          clients[i].send_line(smart_command(rng, NAMES[i]))
          sleep 0.005
        end
        settle(clients)
        check("seed #{seed}, burst #{b}")
        next unless b.odd? # (every other burst, a restart)

        # (quitting mid-fight is refused, rightly: the director makes peace first, as staff would)
        on_loop { @engine.world.players.each { |c| @engine.combat.leave(c, reason: :peace) if @engine.combat.engaged?(c) } }
        settle(clients)
        before = NAMES.to_h { |n| [n, state_of(n)] }
        clients.each { |c| c.send_line("quit") }
        begin
          wait_until(15) { on_loop { @engine.world.players.empty? } }
        rescue Minitest::Assertion
          left = on_loop { @engine.world.players.map { |c| "#{c.name} in #{c.room&.id}, fighting: #{@engine.combat.engaged?(c)}" } }
          flunk "seed #{seed}: still in the game after quitting: #{left.join('; ')}"
        end
        stop_engine
        start
        clients = NAMES.map { |n| login(n.downcase, n) }
        settle(clients)
        NAMES.each do |n|
          after = state_of(n)
          assert after, "seed #{seed}: #{n} did not come back"
          assert_equal before[n], after, "seed #{seed}, restart #{b}: #{n} came back changed"
        end
        check("seed #{seed}, after restart #{b}")
      end
      report(seed) if ENV["WHOLE_REPORT"]
      clients.each { |c| c.send_line("quit") }
      stop_engine
    end
  end

  # What happened, so a run that did nothing is visible.
  def report(seed)
    owned = on_loop do
      n = 0
      @engine.companions.each_companion { |c| n += 1 if c.companion_data["o"] }
      n
    end
    puts "\nseed #{seed}: companions owned at the end #{owned}; events #{@counts.sort.map { |k, v| "#{k} #{v}" }.join(', ')}"
    @counts = Hash.new(0)
  end
end
