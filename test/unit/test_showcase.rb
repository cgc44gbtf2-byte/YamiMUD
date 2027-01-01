# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../bundled_support"

# The optional showcase pack (docs/SHOWCASE.md): the demonstration areas joined
# into one world, its rooms, its free food, eating and drinking in and out of a
# fight, the viewing gallery, and the newcomer's purse.
class TestShowcase < Minitest::Test
  include BundledSupport

  STORAGE = %w[companions:limbo companions:pens].freeze # where the companion system keeps what is away
  MODES = %w[hybrid automatic manual turn_based realtime rounds].freeze

  def setup
    super
    full_setup
    own_pack!
  end

  def show(config = {}, packs: %w[bundledtest showcase]) = full_boot(packs, config)

  def guest(name = "Yami", room = "showcase:cafeteria")
    c = full_char(name, room)
    prepare!(c)
    c
  end

  def move(c, room) = @world.place_character(c, @world.room(room))
  def health(c) = @rpg.resource_value(c, :health).to_f
  def wound(c, to = 50) = @rpg.set_resource(c, :health, to)
  def food(c) = c.items.select { |i| i.flag?("food") || i.flag?("drink") }
  def ways = @world.areas.values.flat_map { |a| a.rooms.values }.to_h { |r| [r.id, r.exits.values.map(&:to)] }

  def reach(from, ways)
    seen = { from => true }
    todo = [from]
    until todo.empty?
      ways[todo.pop].to_a.each { |to| seen[to] ||= todo.push(to) && true }
    end
    seen.keys
  end

  # -- the world -----------------------------------------------------------------------------

  def test_everywhere_can_be_walked_to_and_back
    show
    there = ways
    assert_equal STORAGE, (there.keys - reach("sanctum:hall", there)).sort
    back = Hash.new { |h, k| h[k] = [] }
    there.each { |id, tos| tos.each { |to| back[to] << id } }
    assert_equal STORAGE, (there.keys - reach("sanctum:hall", back)).sort
  end

  def test_the_ways_are_made_once_and_never_over_someone_elses
    show
    hall = @world.room("sanctum:hall")
    assert_equal 1, hall.description.scan("Crossways").size
    @world.link(hall, "south", "sanctum:garden")
    hall.remove_exit("west")
    @engine.events.publish(:boot, engine: @engine)
    assert_equal %w[sanctum:garden showcase:crossways], [hall.exits["south"].to, hall.exits["west"].to]
    assert_equal 1, hall.description.scan("Crossways").size
  end

  def test_a_world_that_already_exists_is_joined_and_stays_joined
    full_boot(%w[bundledtest])
    assert_nil @world.room("sanctum:hall").exits["west"], "the engine's own areas know nothing of it"
    @engine.save_all!
    @engine.shutdown!
    show
    assert_equal "showcase:crossways", @world.room("sanctum:hall").exits["west"].to
    2.times { full_restart(hot: _1 == 1) }
    assert_equal STORAGE, (ways.keys - reach("sanctum:hall", ways)).sort
  end

  def test_without_the_other_packs_only_its_own_rooms
    cfg = { "game" => { "content_packs" => %w[example showcase], "start_room" => "sanctum:hall", "strict_content" => true } }
    @engine = Engine.new(build_config(@root, cfg))
    @engine.boot!
    @world = @engine.world
    refute @engine.combat.enabled?, "nor does it turn combat on"
    there = ways
    assert_empty there.values.flatten - there.keys, "no way into a room that isn't there"
    assert_equal there.keys.sort, reach("sanctum:hall", there).sort
    me = Character.new(id: "c-yami", name: "Yami", account_name: "yami")
    move(me, "showcase:cafeteria")
    listen!(me)
    assert_match(/hands you/, type(me, "menu stew"))
    type(me, "eat stew")
    assert_match(/You eat a bowl/, me.heard.join("\n"))
    move(me, "showcase:gallery")
    assert_match(/glass is dark/, type(me, "watch"))
  end

  def test_the_keep_is_open_here_until_someone_decides_otherwise
    show
    ts = @engine.territories
    keep = ts.holding("wardens_keep")
    assert_equal "allow", ts.rule_for(keep, "entry")["default"]
    keep.st["policies"].delete("entry") # (staff put it back to the definition's own)
    full_restart
    ts = @engine.territories
    assert_equal "deny", ts.rule_for(ts.holding("wardens_keep"), "entry")["default"], "and it stays so"
  end

  def test_the_keep_stays_closed_if_the_server_says_so
    show({ "showcase" => { "open_keep" => false } })
    ts = @engine.territories
    assert_equal "deny", ts.rule_for(ts.holding("wardens_keep"), "entry")["default"]
  end

  def test_the_rooms
    show
    me = guest
    assert_match(/a bowl of hearty stew/, type(me, "menu"))
    assert_match(/isn't on the menu/, type(me, "menu pizza"))
    assert_match(/You sit on/, type(me, "sit on bench"))
    type(me, "stand")
    move(me, "showcase:gallery")
    assert_match(/Nobody serves food here/, type(me, "menu"))
    move(me, "showcase:lounge")
    assert_match(/nothing to watch from here/, type(me, "watch"))
  end

  # -- the cafeteria --------------------------------------------------------------------------

  def test_servings_are_counted_wherever_they_are
    show
    me = guest
    chest = @world.spawn("sanctum:chest", into: me.room)
    chest.clear_flag("closed")
    type(me, "menu stew")
    type(me, "drop stew")
    type(me, "menu pie")
    type(me, "put pie in chest")
    3.times { assert_match(/hands you/, type(me, "menu tea")) }
    assert_match(/still have 5 servings about/, type(me, "menu tea"))
    all = me.items + me.room.items + chest.items
    assert_equal 5, all.count { |i| i[:served_to] }, "no more than five exist"
    type(me, "drink tea")
    assert_match(/hands you/, type(me, "menu tea"), "one finished, one more")
  end

  def test_servings_are_their_guests_alone
    show
    me = guest
    you = guest("Bree")
    type(me, "menu stew")
    stew = food(me).first
    type(me, "give stew to bree")
    assert_equal me, stew.location, "not given away"
    type(me, "drop stew")
    type(you, "get stew")
    refute_equal you, stew.location, "nor picked up by another"
    stew.move_to(you)
    wound(you)
    assert_match(/isn't yours to eat/, type(you, "eat stew"))
    assert_in_delta 50, health(you), 0.5
    assert_equal you, stew.location
  end

  def test_servings_are_worth_nothing
    show
    me = guest
    type(me, "menu stew")
    before = @eco.ledger.balance(@eco.ledger.wallet(me), "crowns") if @eco.ledger.respond_to?(:wallet)
    move(me, "market:pawnshop")
    type(me, "sell stew")
    assert_equal 1, food(me).size, "no shop takes it"
    assert_equal before, @eco.ledger.balance(@eco.ledger.wallet(me), "crowns") if before
  end

  def test_so_many_an_hour
    show({ "showcase" => { "cafeteria" => { "per_hour" => 3, "held" => 2 } } })
    me = guest
    3.times do
      assert_match(/hands you/, type(me, "menu stew"))
      type(me, "eat stew")
    end
    assert_match(/Come back later/, type(me, "menu stew"))
    me[:served] = me[:served].map { |t| t - 3601 }
    2.times { assert_match(/hands you/, type(me, "menu stew")) }
    assert_match(/still have 2 servings/, type(me, "menu stew"))
  end

  def test_servings_spoil
    show
    me = guest
    type(me, "menu stew")
    type(me, "menu pie")
    type(me, "drop pie")
    me[:servings] = me[:servings].map { |id, at| [id, at - 1801] }
    61.times { advance(1) }
    assert_empty food(me) + me.room.items.select { |i| i[:served_to] }
    assert_match(/stew has gone off/, me.heard.join("\n"))
  end

  def test_limits_survive_a_restart
    show
    me = guest
    5.times { type(me, "menu stew") }
    full_restart
    me = full_load("Yami")
    assert_equal 5, food(me).size
    assert_match(/still have 5 servings/, type(me, "menu stew"))
  end

  # -- eating and drinking -----------------------------------------------------------------------

  def test_out_of_a_fight_it_is_done_at_once
    show
    me = guest
    wound(me)
    2.times { type(me, "menu stew") }
    2.times { type(me, "eat stew") }
    assert_in_delta 60, health(me), 0.5
    assert_empty food(me)
    @rpg.set_resource(me, :stamina, 10)
    type(me, "menu tea")
    assert_match(/can't eat/, type(me, "eat tea"))
    type(me, "drink tea")
    assert_in_delta 15, @rpg.resource_value(me, :stamina).to_f, 0.5
  end

  # In a fight with a creature that stands still, so only eating counts.
  def fighting(mode, dishes: 4)
    show({ "combat" => { "mode" => mode } })
    me = guest
    dishes.times { type(me, "menu stew") }
    move(me, "arena:yard")
    foe = @world.spawn("bundledtest:grimjaw", into: me.room)
    @c.engage(me, foe)
    [me, foe].each { |x| @c.hold(x) }
    @c.define_singleton_method(:ai_action) { |*| nil } if @c.respond_to?(:ai_action)
    @ate = []
    @engine.events.subscribe(:combat_action_performed) { |e| @ate << @t if e[:act].defn.id == "consume_provision" }
    [me, foe]
  end

  def fight_on(seconds)
    (seconds / 0.1).round.times do
      advance(0.1)
      @c.run_timeline
    end
  end

  def test_in_a_fight_it_is_an_action_in_every_mode
    MODES.each do |mode|
      me, = fighting(mode)
      assert_equal mode, @c.engagement_of(me).mode.to_s, "the fight is in the mode under test"
      wound(me)
      typed = 10.times.map { type(me, "eat stew") }
      assert_equal 4, food(me).size, "#{mode}: nothing is eaten the moment it is typed"
      assert_operator health(me), :<, 52, mode
      fight_on(45)
      assert_operator @ate.size, :>=, 1, "#{mode}: #{typed.uniq.inspect} #{me.heard.last(6)}"
      gaps = @ate.each_cons(2).map { |a, b| b - a }
      assert(gaps.all? { |g| g >= 11.9 }, "#{mode}: a cooldown apart, not #{gaps}")
      assert_equal 4 - @ate.size, food(me).size, "#{mode}: one gone for each eaten"
      @engine.shutdown!
      full_setup
      own_pack!
    end
  end

  def test_a_preparation_broken_off_costs_nothing
    me, = fighting("rounds")
    wound(me)
    type(me, "eat stew")
    fight_on(0.5)
    act = me.fighter.current
    assert_equal "consume_provision", act.defn.id
    @c.cancel(act, reason: :interrupted)
    fight_on(6)
    assert_empty @ate
    assert_equal 4, food(me).size
  end

  def test_what_is_gone_by_then_gives_nothing
    me, = fighting("rounds", dishes: 1)
    wound(me, 30)
    type(me, "eat stew")
    @world.destroy(food(me).first)
    was = health(me)
    fight_on(5)
    assert_equal 1, @ate.size
    assert_operator health(me) - was, :<, 4
    assert_match(/no longer have it/, me.heard.join("\n"))
  end

  def test_what_could_not_be_given_is_not_taken
    show
    me = guest
    type(me, "menu stew")
    @rpg.define_singleton_method(:restore) { |*| raise YamiMUD::ValidationError, "Nothing can heal you." }
    assert_match(/Nothing can heal you/, type(me, "eat stew"))
    assert_equal 1, food(me).size
  end

  def test_the_action_by_itself_does_nothing
    me, foe = fighting("hybrid")
    e = assert_raises(YamiMUD::ValidationError) { @c.act(me, "consume_provision", target: foe) }
    assert_match(/Eat or drink what/, e.message)
    e = assert_raises(YamiMUD::ValidationError) { @c.act(me, "consume_provision") }
    assert_match(/Eat or drink what/, e.message)
  end

  # -- the viewing gallery ---------------------------------------------------------------------------

  def test_the_gallery_shows_the_arena
    show
    me = guest("Yami", "showcase:gallery")
    a = guest("Aria", "arena:yard")
    foe = @world.spawn("bundledtest:grimjaw", into: a.room)
    @c.engage(a, foe)
    out = type(me, "watch")
    assert_match(/Training Yard:.*grimjaw \(fighting\)/i, out)
    assert_equal 2, out.scan("(fighting)").size, "both of them"
    assert_match(/Duelling Ring: nobody you can see/, out)
  end

  def test_the_gallery_tells_no_more_than_eyes_would
    show
    me = guest("Yami", "showcase:gallery")
    yard = @world.room("arena:yard")
    foe = @world.spawn("bundledtest:grimjaw", into: yard)
    seen = -> { type(me, "watch")[/Training Yard: (.*)/, 1] }
    assert_match(/grimjaw/i, seen.())
    %w[invisible hidden].each do |flag|
      foe.set_flag(flag)
      assert_equal "nobody you can see", seen.(), "#{flag} creature"
      foe.clear_flag(flag)
    end
    @world.destroy(foe)
    a = guest("Aria", "arena:yard")
    shown = seen.()
    assert_equal @engine.appearance.display_name(a, me), shown
    refute_match(/Aria/, shown, "a stranger is described, not named") unless @engine.appearance.recognized?(me, a)
    %w[invisible hidden].each do |flag|
      a.set_flag(flag)
      assert_equal "nobody you can see", seen.(), "#{flag} character"
      a.clear_flag(flag)
    end
    me.set_flag("blind")
    assert_equal "nobody you can see", seen.()
    me.clear_flag("blind")
    yard.set_flag("dark")
    assert_equal "nobody you can see", seen.(), "in the dark"
  end

  # -- the purse ---------------------------------------------------------------------------------------

  def newcomer(name)
    c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    sess = NotesSupport::Sess.new([], c, [], nil, [])
    eng = @engine
    sess.define_singleton_method(:engine) { eng }
    @engine.events.publish(:character_created, character: c, session: sess, account: nil)
    @world.place_character(c, @world.room("sanctum:hall"))
    @rpg.ensure_stats(c, nil)
    listen!(c)
    [c, sess]
  end

  def coins(c) = c.items.sum { |i| { "market:gold_crown" => 100, "market:silver_penny" => 10, "market:copper_bit" => 1 }.fetch(i.proto_id, 0) * YamiMUD::Gear::ItemData.qty(i) }

  def test_the_purse_is_given_once_to_each_new_character
    show
    a, sess = newcomer("Aria")
    3.times { @engine.events.publish(:character_login, character: a, session: sess) }
    assert_equal 5000, coins(a)
    b, other = newcomer("Bree")
    @engine.events.publish(:character_login, character: b, session: other)
    assert_equal 5000, coins(b), "each character their own"
    a[:newcomer_purse] = "due" # (as if a crash had lost the mark but not the money)
    @engine.events.publish(:character_login, character: a, session: sess)
    assert_equal 5000, coins(a), "the ledger remembers"
    full_restart
    c = @engine.players.load("Aria")
    @world.place_character(c, @world.room("sanctum:hall"))
    listen!(c)
    eng = @engine
    sess.define_singleton_method(:engine) { eng }
    @engine.events.publish(:character_login, character: c, session: sess)
    assert_equal 5000, coins(c)
  end

  def test_no_purse_for_who_was_there_before_or_when_turned_off
    show({ "showcase" => { "purse" => 0 } })
    a, sess = newcomer("Aria")
    @engine.events.publish(:character_login, character: a, session: sess)
    assert_equal 0, coins(a)
    old = full_char("Olda")
    @engine.events.publish(:character_login, character: old, session: sess)
    assert_equal 0, coins(old)
  end
end
