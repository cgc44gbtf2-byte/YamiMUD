# frozen_string_literal: true

require_relative "../triggers_support"
require_relative "../leak_support"

# What stays of somebody who leaves (found in a long run with real
# connections, 1.3.0): a bed they logged out in stayed taken, and they and
# all they carried stayed in memory until the server's next start.
class TestLeaving < Minitest::Test
  include TriggersSupport
  include LeakSupport

  def leave(c)
    c.session.define_singleton_method(:closed?) { true }
    c.session = nil
    @engine.remove_character(c, "leaves.")
    300.times { c.world ? (sleep 0.01) && @engine.completions.drain && later(0.05) : break }
    assert_nil c.world
  end

  def settle
    later(900)
    [@engine.combat, @engine.gear, @engine.rpg].each(&:flush_protocols) # (as the game loop does after every turn)
    @engine.save_all!
    @engine.completions.drain
  end

  def cot = item("cot", flags: ["no_take"], mechanism: { "furniture" => { "capacity" => 1, "positions" => %w[sit rest sleep] } })

  def test_a_bed_is_free_when_its_sleeper_logs_out
    boot
    bed = cot
    ann = player
    bob = player("Bob")
    type(ann, "sleep on cot")
    assert_match(/no room/i, type(bob, "sleep on cot"))
    leave(ann)
    assert_empty @engine.interactions.users_of(bed)
    refute_match(/no room/i, type(bob, "sleep on cot"))
    assert_equal [bob], @engine.interactions.users_of(bed)
  end

  def test_nothing_is_kept_of_who_rested_fought_and_left
    boot
    cot
    rats = Array.new(3) { npc("rat", into: @b, resources: { "health" => { "max" => 100_000 } }) }
    users = @engine.interactions.instance_variable_get(:@users)
    check_leaks("leaving") do |i|
      c = player("P#{i.to_s.tr('0-9', 'a-j')}")
      item("coin", into: c)
      type(c, %w[rest sit sleep].at(i % 3))
      type(c, "stand")
      type(c, "east")
      rat = rats[i % 3]
      @engine.combat.engage(c, rat)
      later(3)
      @engine.combat.leave(c, reason: :left)
      type(c, "west")
      type(c, i.even? ? "sleep on cot" : "rest")
      assert users.key?(c)
      carried = c.items
      leave(c)
      [c, *carried]
    end
    assert_empty users
    rats.each { |r| assert_empty r.fighter.recent_defenses if r.fighter }
  end
end

# The same in the whole game: somebody does a little of everything and logs
# out, and no part of the engine knows them any more.
class TestLeavingAshenDominion < Minitest::Test
  require_relative "../ashen_dominion_support"
  include AshenDominionSupport
  include LeakSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    @t = 0
    ad_boot
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def type(c, line)
    s = FakeSession.new(c, "player")
    @engine.dispatcher.dispatch(s, line)
    advance(0.5)
  end

  # (fights run on the test's clock, too)
  def advance(dt)
    super
    @c.run_timeline(@t)
    @c.feed_tick
  end

  A_LITTLE_OF_EVERYTHING = ["look", "score", "map", "map area", "map find water", "guide", "guide route bank", "recommend", "help combat", "quests", "achievements", "techniques", "skills",
                            "companion", "companion status", "party create", "say hello", "newbie hi", "emote waves.", "north", "travel bank", "travel stop", "list", "buy water cell",
                            "inventory", "equipment", "wear all", "reload", "drink", "eat ration", "rest", "sleep", "stand", "sit", "exits", "search", "time", "weather", "who", "reputation", "survival"].freeze

  def test_who_logs_out_is_known_to_nobody
    stays = ad_char("Stays")
    stays.session.define_singleton_method(:closed?) { false }
    c = ad_char("Leaver", profs: %w[rifle_mastery hacking])
    A_LITTLE_OF_EVERYTHING.each { |l| type(c, l) }
    # at home: in and out of their own rooms
    st = @engine.construction.structure(c["ad"]["settlement"])
    yard = @world.room(st["room_keys"]["yard"])
    @world.place_character(c, yard)
    %w[down up down up down].each { |d| type(c, d) }
    type(c, "sleep on cot")
    type(c, "up")
    # into a fight, and out of it with something still burning
    go = @world.room("ad_wastes:jackal_warrens") || @world.room("ad_fields:abandoned_rigworks")
    @world.place_character(c, go)
    foe = @world.spawn("ad_catalog:derelict_drone", into: go)
    @c.engage(c, foe)
    ["attack drone", "flee"].each { |l| type(c, l) }
    10.times { advance(1) }
    @c.leave(c, reason: :left) if @c.engaged?(c)
    @world.place_character(c, @world.room("ad_works:checkpoint"))
    ["use terminal", "north", "south"].each { |l| type(c, l) }
    @world.place_character(c, yard)
    type(c, "rest")
    things = c.items
    c.session.define_singleton_method(:closed?) { true }
    c.session = nil
    @engine.remove_character(c, "leaves.")
    400.times { c.world ? (sleep 0.01) && @engine.completions.drain && advance(0.05) : break }
    assert_nil c.world
    120.times { advance(5) }
    @engine.save_all!
    @engine.completions.drain
    [@c, @g, @rpg, @engine.vehicles].each { |s| s.flush_protocols if s.respond_to?(:flush_protocols) }
    stays.session = nil
    @rpg.flush_vitals
    held = who_holds(@engine, c, *things).reject { |p| p.include?("@world.@entities[#{stays.id}") }
    assert_empty held, held.first(20).join("\n")
  end

  # Six of them type whatever there is, with whatever comes to hand, in
  # fights and out of them. No command may fail with an error of the
  # engine's, and when they have gone nobody knows them, nor what they
  # fought. LEAVE_SEED tries another game, LEAVE_TURNS a longer one.
  WORDS = %w[me all Pax Pbx Pcx Pdx Pex Pfx north south east west drone jackal raider trap cell hatch cot water carbine saber sword lantern 1 2 5 10 on off list info create accept
             start stop attack bank gate market here hello home company].freeze
  PLACES = %w[ad_wastes:jackal_warrens ad_fields:abandoned_rigworks ad_contested:redline_outpost ad_ruins:archive_spindle ad_kharn:gate ad_works:checkpoint ad_frontier:watch_house].freeze
  # (these ask for a real connection)
  NEED_A_CLIENT = %w[quit delete password client bootstrap color].freeze

  def test_whatever_six_players_type
    rng = Random.new((ENV["LEAVE_SEED"] || 1).to_i)
    bye = false
    cs = Array.new(6) do |i|
      c = ad_char("P#{'abcdef'[i]}x", civ: %w[iron_dominion veiled_covenant meridian_collective][i % 3], profs: %w[rifle_mastery unarmed_combat swordsmanship engineering hacking stealth].sample(3, random: rng))
      c["ad_newcomer_until"] = nil
      c.session.define_singleton_method(:closed?) { bye }
      c
    end
    commands = @engine.commands.all.select { |k| k.capability == "play" }.map(&:name) - NEED_A_CLIENT
    foes = []
    # four of them together, two alone
    party = @engine.parties.create(cs.first, name: "Sixes")
    cs[1, 3].each { |c| @engine.parties.join!(party, c, via: "invite") }
    won = 0
    @engine.events.subscribe(:party_rewards_distributed, owner: :this_test) { |_| won += 1 }
    (ENV["LEAVE_TURNS"] || 900).to_i.times do
      c = cs.sample(random: rng)
      case rng.rand(40)
      when 0 then @world.place_character(c, @world.room(PLACES.sample(random: rng)))
      when 1 then cs.each { |x| @world.place_character(x, c.room) }
      when 2
        foes << (f = @world.spawn(%w[ad_catalog:derelict_drone ad_catalog:sand_jackal ad_catalog:brood_drone].sample(random: rng), into: c.room))
        begin
          @rpg.set_resource(f, :health, 1) if rng.rand < 0.5 # (so that some are won)
          @c.engage(c, f)
        rescue ValidationError
          nil
        end
      when 3 then @world.place_character(c, @world.room(@engine.construction.structure(c["ad"]["settlement"])["room_keys"]["yard"]))
      else
        line = "#{commands.sample(random: rng)} #{Array.new(rng.rand(0..3)) { WORDS.sample(random: rng) }.join(' ')}"
        s = FakeSession.new(c, "player")
        @engine.dispatcher.dispatch(s, line)
        refute_match(/incident [0-9a-f]{6}/, s.lines.join(" "), line)
      end
      advance(rng.rand < 0.1 ? 5 : 0.3)
    end
    things = cs.flat_map(&:items)
    bye = true
    @engine.events.unsubscribe_owner(:this_test)
    assert_operator won, :>, 0, "the party won something"
    cs.each do |c|
      c.session = nil
      @engine.remove_character(c, "leaves.")
      600.times { c.world ? (sleep 0.01) && @engine.completions.drain && advance(0.05) : break }
      assert_nil c.world, c.name
    end
    foes.each { |f| @world.destroy(f) if f.world }
    200.times { advance(5) }
    @engine.save_all!
    @engine.completions.drain
    [@c, @g, @rpg, @engine.vehicles].each(&:flush_protocols)
    @rpg.flush_vitals
    held = who_holds(@engine, *cs, *foes, *things.reject(&:world))
    assert_empty held, held.first(20).join("\n")
  end
end
