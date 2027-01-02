# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../mapping_support"

# (1.1.4) Finding the way: the four kinds of route, what is left out and why,
# many shapes of map, and the search's limits.
class TestMappingRoutes < Minitest::Test
  include MappingSupport

  PACK = <<~RUBY
    terrain(:mire) { name "Mire"; symbol "%"; color "green"; travel_time 4; movement_cost 5; hazards %w[leeches] }
    terrain(:lake) { name "Lake"; symbol "~"; color "blue"; requires %w[swimmer] }
    toll :bridge, name: "The bridge toll", exits: %w[vale:s2:east], amount: 3, currency: :crowns
  RUBY

  # s1 - s2 - s3 - s4 on a street; a way around s2-s3 over n1 n2 n3 n4 (longer).
  def town(config = {})
    pack("ways", PACK)
    boot(["ways"], config)
    street(4)
    street(4, y: 1, prefix: "n")
    join("vale:s1", "north", "vale:n1")
    join("vale:s4", "north", "vale:n4")
    a = know(walker("Aria", "vale:s1"), "vale:*")
    @eco.issue(to: a, cur: "crowns", amount: 50, source: "test", op: "town")
    a
  end

  def test_short_goes_around_a_toll_unless_it_may_pay
    a = town
    assert_equal %w[n1 n2 n3 n4 s4], path(a, "vale:s4")
    assert_equal %w[s2 s3 s4], path(a, "vale:s4", pay: true)
    r = route(a, "vale:s4", pay: true)
    assert_equal({ "crowns" => 3 }, r.tolls)
    assert_equal ["The bridge toll"], r.toll_names
    assert_equal %w[n1 n2 n3 n4 s4], path(a, "vale:s4", mode: "economical", pay: true), "cheap goes round even so"
    @world.unlink(rm("vale:n4"), "south")
    @world.unlink(rm("vale:s4"), "north")
    assert_match(/costs a toll.*Add 'pay'/, no_route(a, "vale:s4"))
  end

  def test_fast_and_safe
    a = town
    # the street through a mire: fewer rooms, but slow and full of leeches
    rm("vale:s3").set_attr("terrain", "mire")
    @world.geo_changed!
    assert_equal %w[s2 s3 s4], path(a, "vale:s4", pay: true)
    assert_equal %w[n1 n2 n3 n4 s4], path(a, "vale:s4", mode: "fast", pay: true)
    assert_equal %w[n1 n2 n3 n4 s4], path(a, "vale:s4", mode: "safe", pay: true)
    r = route(a, "vale:s4", pay: true)
    assert_operator r.seconds, :>, route(a, "vale:s4", mode: "fast").seconds
    assert_equal [["leeches"]], r.dangers.map(&:last)
    assert_empty route(a, "vale:s4", mode: "safe").dangers
    # with danger on both ways, the lesser one; never refused
    %w[n2 n3].each { |k| rm("vale:#{k}").set_attr("terrain", "mire") }
    @world.geo_changed!
    assert_equal %w[s2 s3 s4], path(a, "vale:s4", mode: "safe", pay: true)
  end

  def test_what_to_avoid
    a = town
    rm("vale:n2").set_attr("terrain", "mire")
    rm("vale:s3").set_attr("terrain", "mire")
    @world.geo_changed!
    assert_match(/want to avoid is in the way/, no_route(a, "vale:s4", avoid: %w[mire], pay: true))
    assert_match(/avoid/, no_route(a, "vale:s4", avoid: %w[leeches], pay: true))
    rm("vale:s3").set_attr("terrain", nil)
    @world.geo_changed!
    assert_equal %w[s2 s3 s4], path(a, "vale:s4", avoid: %w[mire], pay: true)
  end

  def test_doors_keys_conditions_and_terrain
    a = town
    make("vale:vault", [2, -1, 0])
    @world.create_prototype(area("vale"), "key", "item", { "name" => "a brass key", "keywords" => %w[key] })
    @world.link(rm("vale:s2"), "south", rm("vale:vault"), flags: %w[door closed locked], key: "vale:key")
    @world.link(rm("vale:vault"), "north", rm("vale:s2"), flags: %w[door closed locked], key: "vale:key")
    know(a, "vale:vault")
    assert_match(/locked door/, no_route(a, "vale:vault"))
    @world.spawn("vale:key", into: a)
    assert_equal %w[east south], dirs(a, "vale:vault"), "with the key in hand"
    # a condition of the exit
    @world.unlink(rm("vale:s2"), "south")
    @world.link(rm("vale:s2"), "south", rm("vale:vault")).requires = ["flag:member"]
    @world.geo_changed!
    assert_match(/cannot be used now/, no_route(a, "vale:vault"))
    a.set_flag("member")
    assert_equal %w[east south], dirs(a, "vale:vault")
    # water one cannot swim
    rm("vale:vault").set_attr("terrain", "lake")
    @world.geo_changed!
    pump(6, step: 1.0) # (what cannot be crossed is asked again after a few seconds)
    assert_match(/may not enter/, no_route(a, "vale:vault"))
    assert_equal "closed", @m.state(a, rm("vale:vault"))
    a.set_flag("swimmer")
    pump(6, step: 1.0)
    assert_equal %w[east south], dirs(a, "vale:vault")
  end

  def test_one_way_vertical_named_and_across_areas_and_spaces
    a = town
    make("vale:roof", [1, 0, 1])
    join("vale:s1", "up", "vale:roof")
    make("deep:cave", [7, 7, 0], attrs: { "map_space" => "underworld" })
    make("deep:river", [7, 8, 0], attrs: { "map_space" => "underworld" })
    @world.link(rm("vale:roof"), "chimney", rm("deep:cave"), flags: %w[one_way])
    join("deep:cave", "north", "deep:river")
    @world.link(rm("deep:river"), "portal", rm("vale:s4"))
    know(a, "deep:*", "vale:roof")
    assert_equal %w[up chimney north], dirs(a, "deep:river"), "up, by a named one-way, into another area and space"
    b = know(walker("Bram", "deep:river"), "vale:*", "deep:*")
    assert_equal %w[portal], dirs(b, "vale:s4")
    assert_equal %w[portal west west west up], dirs(b, "vale:roof"), "not back up the chimney"
    @world.unlink(rm("deep:river"), "portal")
    assert_match(/know no way/, no_route(b, "vale:s1"))
  end

  def test_only_over_what_is_known
    a = town
    a.explored.delete("vale:n2")
    assert_match(/no way|toll/, no_route(a, "vale:s4"))
    make("moor:x")
    @world.link(rm("vale:s1"), "west", rm("moor:x"))
    assert_match(/do not know that place/, no_route(a, "moor:x"))
  end

  def test_ways_that_come_and_go
    a = town
    make("vale:cellar", [1, -1, 0])
    know(a, "vale:cellar")
    @world.link_temporary(rm("vale:s1"), "south", rm("vale:cellar"), seconds: 30)
    assert_equal %w[south], dirs(a, "vale:cellar")
    pump(40, step: 1.0)
    assert_match(/no way/, no_route(a, "vale:cellar"))
  end

  # (1.1.5) A route never goes by a service that would not take them: its
  # conditions count as they do on boarding.
  def test_services_that_do_not_take_them
    pack("ways", PACK + <<~RUBY)
      transport_service :barge, name: "The Pilgrims' Barge", kind: :boat, exit: "barge", stops: %w[vale:s1 vale:s4], requires: ["item:vale:pass", "flag:pilgrim"]
      transport_service :night_cart, name: "The Night Cart", kind: :carriage, exit: "cart", stops: %w[vale:s1 vale:n4], requires: ["time:!day"]
    RUBY
    boot(["ways"])
    street(4)
    make("vale:n4", [4, 1, 0])
    join("vale:s1", "barge", "vale:s4", back: "barge")
    join("vale:s1", "cart", "vale:n4", back: "cart")
    @world.create_prototype(area("vale"), "pass", "item", { "name" => "a pilgrim's pass", "keywords" => %w[pass] })
    @m.definitions_changed!
    a = know(walker("Aria", "vale:s1"), "vale:*")
    # there is no other way that costs nothing: the barge is not offered
    why = no_route(a, "vale:s4")
    assert_match(/The Pilgrims' Barge does not take you: you need a pilgrim's pass\./, why)
    refute_match(/item:|flag:|vale:/, why, "in words, not in the builders' names")
    out = gmcp(a, "Yami.Map.Route", "to" => num("vale:s4"), "id" => 1).assoc("Route").last
    assert_nil out["steps"]
    assert_match(/Barge does not take you/, out["error"])
    assert_match(/you need a pilgrim's pass/, type(a, "go barge"), "boarding says the same")
    @world.spawn("vale:pass", into: a)
    assert_match(/you do not meet its conditions/, no_route(a, "vale:s4"))
    a.set_flag("pilgrim")
    assert_equal %w[barge], dirs(a, "vale:s4")
    type(a, "go barge")
    assert_equal "vale:s4", a.room.id
    # with another way there, that one is given
    b = know(walker("Bram", "vale:s1"), "vale:*")
    @eco.issue(to: b, cur: "crowns", amount: 5, source: "test", op: "b")
    assert_equal %w[s2 s3 s4], path(b, "vale:s4", pay: true)
    # hours of the day
    hour = ->(h) { @engine.environment.define_singleton_method(:clock_for) { |r| super(r).tap { |c| c.define_singleton_method(:hour) { h } } } }
    day = @world.unmet_requirement(["time:!day"], b, rm("vale:s1"))
    assert_equal day.nil?, (dirs(b, "vale:n4") rescue nil) == %w[cart]
    assert hour
  end

  # (1.1.5) Nor by a toll or fare they cannot pay.
  def test_no_more_than_they_carry
    a = town
    assert_equal %w[s2 s3 s4], path(a, "vale:s4", pay: true)
    b = know(walker("Bram", "vale:s1"), "vale:*")
    assert_equal %w[n1 n2 n3 n4 s4], path(b, "vale:s4", pay: true), "round about, with an empty purse"
    @world.unlink(rm("vale:n4"), "south")
    assert_match(/You do not carry enough money: The bridge toll costs 3/, no_route(b, "vale:s4", pay: true))
    assert_match(/Add 'pay'/, no_route(b, "vale:s4"))
    # two tolls, money for one: together they are too much, unless there is a cheaper way
    @eco.issue(to: b, cur: "crowns", amount: 4, source: "test", op: "b")
    extra = Struct.new(:name, :id) { def [](k) = { "amount" => 3, "currency" => "crowns" }[k.to_s] }.new("The second gate", "g2")
    @eco.tolls.register_toll_source(:test) { |_a, from, to, _h| from.id == "vale:s3" && to&.id == "vale:s4" ? [extra] : [] }
    assert_match(/not carry enough money/, no_route(b, "vale:s4", pay: true))
    make("vale:x1", [3, -1, 0])
    make("vale:x2", [4, -1, 0])
    join("vale:s3", "south", "vale:x1")
    join("vale:x1", "east", "vale:x2")
    join("vale:x2", "north", "vale:s4")
    know(b, "vale:x1", "vale:x2")
    assert_equal %w[s2 s3 x1 x2 s4], path(b, "vale:s4", pay: true)
    assert_equal %w[s2 s3 s4], path(a, "vale:s4", pay: true), "who has the money takes the short way"
  end

  def test_the_nearest_of_several
    a = town
    rm("vale:n4").set_flag("bank")
    rm("vale:n1").set_flag("bank")
    @m.reset_caches!
    out = type(a, "route bank")
    assert_match(/north/, out)
    assert_match(/Rooms:\s+1\b/, out)
  end

  def test_the_same_as_an_exhaustive_search
    boot
    rng = Random.new(3)
    n = 120
    n.times { |i| make("maze:r#{i}", [rng.rand(14), rng.rand(14), rng.rand(2)]) }
    all = Hash.new { |h, k| h[k] = [] }
    260.times do
      i, j = rng.rand(n), rng.rand(n)
      dir = YamiMUD::Mapping::DELTA.keys.sample(random: rng)
      next if i == j || rm("maze:r#{i}").exits.key?(dir)

      @world.link(rm("maze:r#{i}"), dir, rm("maze:r#{j}"))
      all["maze:r#{i}"] << "maze:r#{j}"
    end
    a = know(walker("Aria", "maze:r0"), "maze:*")
    dist = { "maze:r0" => 0 }
    q = ["maze:r0"]
    while (x = q.shift)
      all[x].each { |y| dist[y] ||= q.push(y) && (dist[x] + 1) }
    end
    n.times do |i|
      id = "maze:r#{i}"
      if dist[id]
        assert_equal dist[id], route(a, id).size, id
      else
        no_route(a, id)
      end
    end
  end

  def test_limits
    a = town("mapping" => { "route_rooms" => 100, "max_searches" => 1 })
    street(120, "road", y: 5)
    b = know(walker("Bram", "road:s1"), "road:*")
    assert_match(/too far to work out/, no_route(b, "road:s120"))
    assert_equal 90, route(b, "road:s91").size
    # only so many at once, and none is forgotten
    said = []
    ask = ->(c, to) { @m.request_route(c, rm(to), @m.route_options) { |r, e| said << [c.name, r&.size || e.message] } }
    ask.(b, "road:s80")
    ask.(a, "vale:n1")
    pump(0.3)
    assert_includes said, ["Bram", 79]
    assert(said.include?(["Aria", 1]) || said.any? { |n, m| n == "Aria" && m.to_s.include?("Too many") }, said.inspect)
    # of two questions the newer one is answered
    said.clear
    ask.(b, "road:s80")
    ask.(b, "road:s40")
    pump(0.3)
    assert_equal ["Bram", 39], said.last
    assert_empty @m.instance_variable_get(:@searches)
  end

  def test_asking_again_and_again_does_not_pile_up
    town
    street(150, "road", y: 5)
    b = know(walker("Bram", "road:s1"), "road:*")
    answers = 0
    40.times { |i| @m.request_route(b, rm("road:s#{150 - i}"), @m.route_options) { |_, _| answers += 1 } }
    looked = 0
    @m.singleton_class.prepend(Module.new { define_method(:ways) { |c, r| looked += 1; super(c, r) } })
    pump(0.5)
    assert_equal 1, answers, "the last one is answered"
    assert_operator looked, :<, 1100, "the other thirty-nine stopped soon (each would have looked at 110 to 149 rooms)"
    refute @engine.jobs.pending?
  end

  def test_the_command
    a = town
    out = type(a, "route S4 pay")
    assert_match(/Route to S4/, out)
    assert_match(/Rooms:\s+3/, out)
    assert_match(/3 east/, out)
    assert_match(/Tolls:.*3/, out)
    assert_equal "vale:s1", a.room.id, "nobody moved"
    assert_match(/You are there already|already/i, type(a, "route S1"))
    assert_match(/A route can be/, begin; @m.route_options(mode: "scenic"); rescue YamiMUD::ValidationError => e; e.message; end)
    assert_match(/Avoid what/, type(a, "route S4 avoid"))
    assert_match(/do not know a place called/, type(a, "route scenic"))
    assert_match(/Usage|route/, type(a, "route"))
  end

  # -- vehicles -----------------------------------------------------------------------------------------

  def test_a_jeep_goes_where_a_jeep_can
    boot
    a = know(walker("Aria", "motorpool:yard"), "motorpool:*")
    vs = @engine.vehicles
    jeep = @world.spawn("motorpool:jeep", into: rm("motorpool:yard"))
    vs.set_owner(jeep, a)
    type(a, "board jeep")
    type(a, "pilot", wait: 0.5)
    assert_equal jeep, vs.operated_by(a, "steer")
    assert_match(/cannot move: powered down/, no_route(a, "motorpool:road2"))
    vs.power_on(jeep)
    pump(5, step: 0.5)
    r = route(a, "motorpool:road2")
    assert_equal jeep, r.vehicle
    assert_operator r.size, :>, 1
    assert_match(/vehicle cannot take the way/, no_route(a, "motorpool:sky"))
    assert_match(/vehicle cannot take the way/, no_route(a, "motorpool:stable"))
    # on foot one goes elsewhere, and out of the jeep one is on foot
    type(a, "dismount")
    assert_nil route(a, "motorpool:stable").vehicle
    # driven to the end by the autopilot, through "travel"
    type(a, "board jeep")
    type(a, "pilot", wait: 0.5)
    vs.power_on(jeep) unless vs.powered?(jeep)
    pump(5, step: 0.5)
    type(a, "travel ##{num('motorpool:road2')}")
    assert_equal :driving, @m.journey(a)&.state, a.session.text
    pump(120, step: 0.5)
    assert_equal "motorpool:road2", jeep.room.id
    assert_nil @m.journey(a)
    assert_match(/arrived/, a.heard.join("\n"))
  end
end
