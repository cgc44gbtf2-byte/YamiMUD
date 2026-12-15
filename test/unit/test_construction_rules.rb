# frozen_string_literal: true

require_relative "../test_helper"

# Construction definitions (1.0.0): what a blueprint, a zone, a worker and
# the policy may say, how packs and records combine, and what is refused.
class TestConstructionRules < Minitest::Test
  C = YamiMUD::Construction
  R = C::Registry

  def build(ops = [], records = {}, hooks: {}) = R.build(ops.map { |op| ["pack", op] }, records, hooks: hooks)
  def bp(id, **attrs) = [:blueprint, :define, id.to_s, YamiMUD::Gear.json_value(attrs, "blueprint")]
  def room(key = "room", **kw) = { "key" => key, "name" => key.capitalize }.merge(kw.transform_keys(&:to_s))

  def test_nothing_declared_is_dormant
    r = R.empty
    assert r.empty?
    assert_empty r.problems
    assert_equal C::DEFAULT_POLICY, r.policy
    refute build([[:category, :define, "homes", { "name" => "Homes" }]]).empty?
    refute build([], { "construction_policy" => { "default" => { "tick" => 5 } } }).empty?
  end

  def test_a_blueprint_gets_defaults_and_one_stage_from_its_own_cost
    r = build([bp(:hut, name: "Hut", materials: { "a:wood" => 3 }, work: 2, seconds: 10, cost: { amount: 4 }, rooms: [room])])
    assert_empty r.problems
    b = r.blueprint("hut")
    assert_equal ["building", 100, 1], [b["kind"], b["durability"], b["size"]]
    st = R.stages_of(b)
    assert_equal [1, "construction", { "a:wood" => 3 }, 2.0, 10.0, { "amount" => 4 }], [st.size, st[0]["id"], st[0]["materials"], st[0]["work"], st[0]["seconds"], st[0]["cost"]]
    r = build([bp(:hut, name: "Hut", rooms: [room],
                        stages: [{ name: "Dig It" }, { id: :frame, work: 3 }], upgrade_stages: [{ id: :more, work: 1 }])])
    b = r.blueprint("hut")
    assert_equal %w[dig_it frame], R.stages_of(b).map { |s| s["id"] }
    assert_equal ["Dig It", "Frame"], R.stages_of(b).map { |s| s["name"] }
    assert_equal %w[more], R.stages_of(b, upgrade: true).map { |s| s["id"] }
    assert_equal %w[dig_it frame], R.stages_of(r.blueprint("hut"), upgrade: false).map { |s| s["id"] }
  end

  def test_what_a_blueprint_may_not_say
    bad = {
      "kind" => { kind: "castle", rooms: [room] },
      "needs rooms" => { kind: "building" },
      "makes no rooms" => { kind: "fixture", rooms: [room] },
      "prototype id" => { rooms: [room], materials: { "wood" => 1 } },
      "at least 1" => { rooms: [room], materials: { "a:wood" => 0 } },
      "tools" => { rooms: [room], tools: ["hammer"] },
      "twice" => { rooms: [room], stages: [{ id: :a }, { id: :a }] },
      "at most 12 stages" => { rooms: [room], stages: (1..13).map { |i| { id: "s#{i}" } } },
      "key of its own" => { rooms: [room("a"), room("a")] },
      "at most 24 rooms" => { rooms: (1..25).map { |i| room("r#{i}") } },
      "no room nowhere" => { rooms: [room("a", exits: { north: "nowhere" })] },
      "not a direction with a way back" => { rooms: [room("a", exits: { portal: "b" }), room("b")] },
      "entrance" => { rooms: [room("a")], entrance: "b" },
      "restricted" => { rooms: [room("a", restricted: "king")] },
      "needs a name" => { rooms: [{ "key" => "a" }] },
      "directions" => { rooms: [room], directions: ["sideways"] },
      "ownership.owners" => { rooms: [room], ownership: { owners: ["npc"] } },
      "ownership.on" => { rooms: [room], ownership: { on: ["moon"] } },
      "unknown key" => { rooms: [room], site: { altitude: 3 } },
      "resistances" => { rooms: [room], resistances: { fire: 500 } },
      "functions.storage" => { rooms: [room], functions: { storage: { capacity: 0 } } },
      "functions.production.item" => { rooms: [room], functions: { production: { item: "grain", every: 60 } } },
      "functions.production.every" => { rooms: [room], functions: { production: { item: "a:grain", every: 0 } } },
      "functions.housing.proto" => { rooms: [room], functions: { housing: { proto: "guard" } } },
      "functions.flags" => { rooms: [room], functions: { flags: "workshop" } },
      "warfare.kind" => { rooms: [room], warfare: { kind: "moat" } },
      "warfare.capture" => { rooms: [room], warfare: { capture: "plunder" } },
      "access.roles" => { rooms: [room], access: { roles: { king: ["enter"] } } },
      "unknown permissions" => { rooms: [room], access: { roles: { guest: ["fly"] } } },
      "maintenance.every" => { rooms: [room], maintenance: { amount: 1, every: 0 } },
      "at most" => { rooms: [room], durability: 10**12 },
      "fixtures" => { rooms: [room], fixtures: ["bench"] }
    }
    bad.each do |why, attrs|
      r = build([bp(:x, name: "X", **attrs)])
      assert_nil r.blueprint("x"), "#{why}: left out"
      assert_equal 1, r.problems.size, why
      assert_match(/construction_blueprint x: /, r.problems.first, why)
    end
    r = build([[:blueprint, :define, "x", { "name" => "X", "rooms" => [room], "colour" => "red" }]])
    assert_match(/unknown field colour/, r.problems.first)
  end

  def test_references_between_definitions_are_checked
    ops = [[:category, :define, "homes", { "name" => "Homes" }], [:utility, :define, "power", { "name" => "Power" }],
           bp(:a, name: "A", category: :homes, rooms: [room], upgrades: %w[b], utilities: { consumes: { power: 1 } }),
           bp(:b, name: "B", category: :homes, rooms: [room])]
    assert_empty build(ops).problems
    r = build([bp(:a, name: "A", category: :castles, rooms: [room], upgrades: %w[b zed], expands: %w[nope], workers: %w[elves],
                      utilities: { produces: { steam: 1 } }, functions: { teleport: true }),
               bp(:b, name: "B", kind: :fixture),
               [:zone, :define, "z", { "categories" => ["castles"] }]])
    text = r.problems.join("\n")
    ["unknown category castles", "upgrade zed is not a blueprint", "upgrade b is a fixture, not a building", "expands nope", "unknown worker elves",
     "unknown utility steam", "function teleport has no construction_function hook", "construction_zone z: unknown category castles"].each do |x|
      assert_includes text, x
    end
    hooked = build([bp(:a, name: "A", rooms: [room], functions: { teleport: true })], hooks: { functions: { "teleport" => proc {} } })
    assert_empty hooked.problems, "a pack's own function"
  end

  def test_an_upgrade_path_never_leads_back
    r = build([bp(:a, name: "A", rooms: [room], upgrades: %w[b]), bp(:b, name: "B", rooms: [room], upgrades: %w[c]),
               bp(:c, name: "C", rooms: [room], upgrades: %w[a])])
    assert_equal 3, r.problems.count { |p| p.include?("lead back to itself") }
  end

  def test_packs_configure_and_remove_and_records_override
    ops = [bp(:a, name: "A", rooms: [room], durability: 50),
           [:blueprint, :configure, "a", { "durability" => 80 }], [:blueprint, :configure, "nope", { "durability" => 1 }],
           bp(:b, name: "B", rooms: [room]), [:blueprint, :remove, "b", {}],
           [:policy, :configure, nil, { "tick" => 5, "war" => { "transfer" => ["military"] } }]]
    r = build(ops)
    assert_equal 80, r.blueprint("a")["durability"]
    assert_nil r.blueprint("b")
    assert_equal ["pack: configure_construction_blueprint nope: nothing to configure"], r.problems
    assert_equal [5.0, { "transfer" => ["military"], "destroy" => [] }], [r.policy["tick"], r.policy["war"]]
    r = build(ops, { "construction_blueprint" => { "a" => { "durability" => 99, "notes" => "stronger" }, "c" => { "name" => "C", "kind" => "fixture" } },
                     "construction_policy" => { "default" => { "max_rooms_total" => 7, "colour" => "red" } } })
    assert_equal [99, "fixture", 7], [r.blueprint("a")["durability"], r.blueprint("c")["kind"], r.policy["max_rooms_total"]]
    assert r.overridden["construction_blueprint:a"]
    assert_includes r.problems, "construction_policy: unknown setting colour"
    r = build(ops, { "construction_blueprint" => { "a" => { "enabled" => false } } })
    assert_nil r.blueprint("a"), "a record switches a pack's definition off"
    r = build([[:policy, :configure, nil, { "tick" => 0, "descriptions" => "maybe" }]])
    assert_equal 2, r.problems.size
    assert_equal C::DEFAULT_POLICY["tick"], r.policy["tick"], "a bad setting keeps the default"
  end

  def test_names_and_descriptions_players_write
    assert_equal "Alice's Rest", C.name!("  Alice's   Rest ")
    ["x", "A" * 61, "{red}Fort", "Bad\e[0m", "semi;colon", "-dash first"].each do |n|
      assert_raises(YamiMUD::ValidationError, n) { C.name!(n) }
    end
    assert_equal "A long room with a table.", C.description!("A long   room with a table.")
    ["short", "x" * 2001, "{red}A room that shouts at everyone.", "A room with a bell \a in it.", "Escapes \e[31m in a description."].each do |d|
      assert_raises(YamiMUD::ValidationError) { C.description!(d) }
    end
  end

  def test_record_forms_use_the_same_rules
    assert C.check_record("construction_blueprint", { "name" => "Hut", "rooms" => [room], "notes" => "ok", "enabled" => true })
    assert_raises(YamiMUD::ValidationError) { C.check_record("construction_blueprint", { "name" => "Hut", "kind" => "castle" }) }
    assert_raises(YamiMUD::ValidationError) { C.check_record("construction_blueprint", { "colour" => "red" }) }
    assert_raises(YamiMUD::ValidationError) { C.check_record("construction_zone", { "owners" => ["npc"] }) }
    assert_raises(YamiMUD::ValidationError) { C.check_record("construction_worker", { "kind" => "equipment" }) }
    assert_raises(YamiMUD::ValidationError) { C.check_record("construction_policy", { "tick" => 0 }) }
    assert C.check_record("construction_policy", { "tick" => 20 })
    assert_equal %w[construction_blueprint construction_category construction_policy construction_utility construction_worker construction_zone],
                 C::RECORD_TYPES.keys.sort
    assert(C::RECORD_TYPES.values.all? { |f| f["enabled"] == :bool && f["notes"] == :text })
  end

  def test_roles_never_hold_more_than_the_owner
    all = C::PERMISSIONS
    assert_equal all, C::DEFAULT_ROLES["owner"]
    C::DEFAULT_ROLES.each { |role, perms| assert_empty perms - all, role }
    refute_includes C::DEFAULT_ROLES["co_owner"], "demolish"
    assert_empty C::DEFAULT_ROLES["public"]
    assert_equal C::PERMISSIONS.sort, C::PROPERTY_PERM.keys.sort, "every permission maps onto the property's"
  end
end
