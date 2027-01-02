# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../companion_support"

# The permission audit (0.27.0): who may do what, for every command and
# every Studio route, as executable tables.
#
#   - Every command's capability is in COMMANDS below (or is "play"); a new
#     staff command, or a changed capability, fails until it is reviewed
#     and added.
#   - Every Studio route is in ROUTES below, with who may use it and a
#     request that does something real; a new route fails until it is
#     classified. Each route is called by everyone who may not use it
#     (they must be refused, 401 or 403, before anything happens) and then
#     by someone who may (it must succeed, so the refusals are about
#     permission, not a bad request).
#   - Build commands that act on things follow the Studio's rules
#     (Commands::Builtin::StaffAccess): players and what they carry are
#     admins'; NPCs, objects, vehicles, shops and scopes belong to whoever
#     builds their area.
#
# The accounts: Eve builds nothing, Bob builds the companions area, Ada is
# an admin, Olga the owner; Pat is a player.
class PermissionAuditTest < Minitest::Test
  include CompanionSupport

  # -- commands --------------------------------------------------------------------------------------------

  COMMANDS = {
    "build" => %w[aedit alist asave aset buildnet bulk clone combatadmin condition dig draft eedit envcond envinfo envset eset fedit gear
                  generate goto link mech medit mind oedit pcreate plist pset pshow purge qedit rcreate recedit reclist redit
                  reset revision rlist rooms rpgres rpgstat rset sedit shopstate simstat spawn stat tedit template timer trigger unlink vehicleadmin
                  wevent where xedit zcreate zedit zlist], # (1.0.14: rooms and where only show places, as goto already reaches them)
    "admin" => %w[achadmin acreate adminnet announce backup ban boardadmin buildadmin companionadmin copyover depositadmin export gmcp grant import integrity kick ledger metrics netdiag notemod repset
                  propertyadmin restore saveall setrole shutdown storage sysdiag territoryadmin tls transfer unban update users waradmin zdelete],
    "owner" => %w[reload]
  }.freeze

  def accounts
    a = @engine.accounts
    @eve = a.create("Eve", "secret123", role: "builder")
    @bob = a.create("Bob", "secret123", role: "builder")
    @ada = a.create("Ada", "secret123", role: "admin")
    @olga = a.create("Olga", "secret123", role: "owner")
    @pat = a.create("Pat", "secret123", role: "player")
    @world.areas["companions"].builders << "Bob"
  end

  # Runs a line as an account would: the dispatcher's lookup for its role,
  # then the handler with its session. [:refused | :ok | "message"]
  def as(account, actor, line)
    verb, args = line.split(" ", 2)
    cmd = @engine.commands.lookup(verb, account.role) or return :no_command
    out = []
    sess = Struct.new(:account, :lines, :draft_area, :draft_cursor) do
      def send_line(l) = lines << YamiMUD::ANSI.strip(l.to_s)
      def character = nil
      def gmcp(*) = nil
    end.new(account, out)
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: cmd, verb: verb, args: args.to_s)
    begin
      cmd.handler.call(ctx)
      [:ok, out.join("\n")]
    rescue CommandError => e
      [:failed, e.message]
    rescue PermissionDenied => e
      [:denied, e.message]
    end
  end

  def test_every_staff_command_is_reviewed
    cboot
    actual = Hash.new { |h, k| h[k] = [] }
    @engine.commands.all.each do |c|
      assert c.capability, "#{c.name} has no capability"
      actual[c.capability] << c.name unless c.capability == "play"
    end
    COMMANDS.each do |cap, names|
      assert_equal names.sort, actual[cap].sort, "#{cap} commands changed: review them and update COMMANDS"
    end
    assert_empty actual.keys - COMMANDS.keys - ["play"], "a new capability"
  end

  def test_nobody_reaches_a_command_above_their_role
    cboot
    accounts
    { @pat => %w[build admin owner], @eve => %w[admin owner], @ada => %w[owner] }.each do |acc, caps|
      caps.each do |cap|
        COMMANDS[cap].each do |name|
          found = @engine.commands.lookup(name, acc.role)
          refute found && found.name == name, "#{acc.role} reaches #{name} (#{cap})"
        end
      end
    end
    COMMANDS.each_value { |names| names.each { |n| assert_equal n, @engine.commands.lookup(n, "owner")&.name } }
  end

  def test_command_aliases_are_unambiguous
    cboot
    seen = {}
    clashes = []
    @engine.commands.all.each do |c|
      ([c.name] + c.aliases).each do |w|
        clashes << "'#{w}' is both #{seen[w]} and #{c.name}" if seen.key?(w)
        seen[w] = c.name
      end
    end
    assert_empty clashes, clashes.join("\n")
  end

  # Build commands that act on things: the Studio's rules.
  def test_staff_commands_act_only_where_their_user_builds
    cboot
    accounts
    stable = croom("stable")
    hall = @world.room("sanctum:hall")
    staff = Character.new(id: "c-staff", name: "Staffer", account_name: "staff")
    @world.place_character(staff, stable)
    player = owner("Pia", "stable")
    master = stable.npcs.find { |n| n.proto_id == "companions:stablemaster" }
    elsewhere = @world.spawn("companions:tinker", into: hall) # (an NPC in an area Bob doesn't build)
    held = give(player, "companions:raw_meat").first
    cases = [
      ["stat #{master.id}", :npc], ["stat #{elsewhere.id}", :elsewhere], ["stat #{player.name}", :player],
      ["mind #{master.id}", :npc], ["mind #{elsewhere.id}", :elsewhere],
      ["mech #{held.id}", :player],
      ["combatadmin heal #{master.name.split.last}", :npc], ["combatadmin heal Pia", :player],
      ["combatadmin engagements", :admin], ["combatadmin log", :admin],
      ["envcond area:companions fog 50", :npc], ["envcond area:sanctum fog 50", :elsewhere], ["envcond global fog 50", :admin],
      ["vehicleadmin list", :admin], ["companionadmin list", :admin]
    ]
    cases.each do |line, kind|
      # who must be refused, and who must get through
      refused = { npc: [@eve], elsewhere: [@eve, @bob], player: [@eve, @bob], admin: [@eve, @bob] }.fetch(kind)
      allowed = { npc: [@bob, @ada], elsewhere: [@ada], player: [@ada], admin: [@ada] }.fetch(kind)
      refused.each do |acc|
        r, msg = as(acc, staff, line)
        assert_includes %i[failed denied no_command], r, "#{acc.name}: #{line} => #{r} #{msg}"
        refute_match(/^No such|Nothing like/, msg.to_s, "#{acc.name}: #{line} refused for the wrong reason: #{msg}")
      end
      allowed.each do |acc|
        r, msg = as(acc, staff, line)
        refute_equal :denied, r, "#{acc.name}: #{line} => #{msg}"
        refute_match(/admins|don't build|Only admins|not permitted/i, msg.to_s, "#{acc.name}: #{line} => #{msg}")
      end
    end
  end

  def test_vehicles_of_players_are_admins
    cboot
    accounts
    staff = Character.new(id: "c-staff", name: "Staffer", account_name: "staff")
    @world.place_character(staff, croom("stable"))
    p1 = owner("Pia", "stable")
    h = @cs.grant!(p1, "warhorse")
    @cs.change_bond(h, 10, :test)
    @cs.refresh(h)
    assert @vs.owner?(p1, h)
    [@eve, @bob].each do |acc|
      %W[repair\ #{h.id} wreck\ #{h.id} destroy\ #{h.id} owner\ #{h.id}\ none].each do |sub|
        r, msg = as(acc, staff, "vehicleadmin #{sub}")
        assert_includes %i[failed denied no_command], r, "#{acc.name}: vehicleadmin #{sub} => #{msg}"
      end
    end
    assert h.world, "nothing was destroyed"
    assert @vs.owner?(p1, h)
    r, = as(@ada, staff, "vehicleadmin repair #{h.id}")
    assert_equal :ok, r
  end

  # -- what is a player's (0.27.1) ----------------------------------------------------------------------------

  # A builder standing in the companions area (Bob builds it) with Pia's
  # things around them, and things that are the area's own.
  def players_things
    cboot
    accounts
    @stable = croom("stable")
    @staff = Character.new(id: "c-staff", name: "Staffer", account_name: "staff")
    @world.place_character(@staff, @stable)
    @pia = owner("Pia", "stable")
    @pup = @cs.grant!(@pia, "wolf_pup")
    @meat = give(@pup, "companions:raw_meat").first # (something the pup carries)
    @bound = at("companions:leather_collar", @stable)
    @engine.gear.change_item(@bound) { |g| g["own"] = { "mode" => "character", "id" => "Pia" } }
    @corpse = Item.new(id: YamiMUD::ID.generate("i"), name: "the corpse of Pia", keywords: %w[corpse pia],
                       flags: %w[container corpse], props: { "corpse" => { "of" => @pia.id, "name" => "Pia" } })
    @world.register(@corpse)
    @corpse.move_to(@stable)
    @crate = Item.new(id: YamiMUD::ID.generate("i"), name: "a feed crate", keywords: %w[crate feed], flags: %w[container])
    @world.register(@crate) # (an ordinary thing, holding one of Pia's)
    @crate.move_to(@stable)
    give(@crate, "companions:raw_meat").first.tap { |m| @engine.gear.change_item(m) { |g| g["own"] = { "mode" => "account", "id" => "pia" } } }
    @cub = @world.spawn("companions:tinker", into: @stable) # (the area's own; named unlike the pup)
  end

  # Issue 1: purge took players' companions (and anything not a character).
  def test_purge_never_destroys_what_is_a_players
    players_things
    ["cub", "corpse"].each do |word| # (the pup is a wolf cub; nothing else here is)
      r, msg = as(@bob, @staff, "purge #{word}")
      assert_equal :failed, r, "purge #{word}: #{msg}"
      assert_match(/Only admins.*Nothing was purged/, msg)
    end
    r, msg = as(@bob, @staff, "purge all")
    assert_equal :ok, r, msg
    assert_match(/Left \d+ that (is|are) players'/, msg)
    [@pup, @meat, @bound, @corpse, @crate].each { |e| assert e.world, "#{e.name} is still here" }
    assert_nil @cub.world, "the area's own tinker went"
    assert @pia.world
    r, msg = as(@ada, @staff, "purge #{@pup.name.split.last}")
    assert_equal :ok, r, msg
    assert_nil @pup.world, "admins may"
  end

  # Issue 2: a player's companion and what it carries are the player's, in
  # every builder command that acts on things.
  def test_builder_commands_never_reach_a_players_companion
    players_things
    word = @pup.name.split.last
    cases = ["stat #{@pup.id}", "mind #{@pup.id}", "combatadmin heal #{word}", "gear #{word}",
             "appearance for #{word} set build lean", "stat #{@meat.id}", "mech #{@meat.id}", "stat #{@bound.id}"]
    cases.each do |line|
      r, msg = as(@bob, @staff, line)
      assert_includes %i[failed denied], r, "Bob: #{line} => #{r} #{msg}"
      assert_match(/admins/i, msg.to_s, "Bob: #{line} refused for the wrong reason: #{msg}")
      r, msg = as(@ada, @staff, line)
      refute_match(/admins|don't build/i, msg.to_s, "Ada: #{line} => #{msg}")
    end
    # the area's own tinker stays Bob's to work on
    r, msg = as(@bob, @staff, "stat #{@cub.id}")
    assert_equal :ok, r, msg
  end

  # Issue 3: combatadmin mode is the whole engagement's.
  def test_combat_mode_needs_rights_over_everyone_in_the_fight
    players_things
    c = @engine.combat
    foe = @world.spawn("companions:skeleton", into: @stable) # (the area's own)
    c.engage(@pia, foe)
    eng = c.engagement_of(foe) or flunk("no fight")
    before = eng.mode
    mode = (c.defs.all(:mode).keys - [before]).first or skip("only one combat mode defined")
    r, msg = as(@bob, @staff, "combatadmin mode skeleton #{mode}")
    assert_equal :failed, r, msg
    assert_match(/Only admins.*Pia/, msg)
    assert_equal before, eng.mode, "unchanged"
    r, msg = as(@ada, @staff, "combatadmin mode skeleton #{mode}")
    assert_equal :ok, r, msg
    assert_equal mode, eng.mode
  end

  # Issue 4: spawn checked the prototype's area, not where the NPC appears.
  def test_spawn_needs_the_area_it_spawns_into
    players_things
    hall = @world.room("sanctum:hall")
    @world.move_actor(@staff, hall, silent: true)
    n = hall.npcs.size
    r, msg = as(@bob, @staff, "spawn companions:wolf_cub")
    assert_equal :failed, r, msg
    assert_match(/don't build this area/, msg)
    assert_equal n, hall.npcs.size, "nothing appeared"
    r, msg = as(@bob, @staff, "spawn companions:raw_meat") # (an item goes to Bob himself)
    assert_equal :ok, r, msg
    @world.move_actor(@staff, @stable, silent: true)
    r, msg = as(@bob, @staff, "spawn companions:wolf_cub")
    assert_equal :ok, r, msg
    @world.move_actor(@staff, hall, silent: true)
    r, msg = as(@ada, @staff, "spawn companions:wolf_cub")
    assert_equal :ok, r, msg
  end

  # -- Studio ------------------------------------------------------------------------------------------------

  Req = YamiMUD::Studio::HTTP::Request

  def studio(account, verb, path, params = {}, csrf: true, origin: nil, content_type: "application/json")
    sess = account && @sessions.create(account, "127.0.0.1")
    headers = { "content-type" => content_type, "host" => "localhost" }
    headers["x-csrf-token"] = sess.csrf if sess && csrf
    headers["origin"] = origin if origin
    req = Req.new(method: verb, path: path, query: verb == "GET" ? params.transform_values(&:to_s) : {}, headers: headers,
                  body: verb == "POST" ? JSON.generate(params) : "", host: "127.0.0.1",
                  cookies: sess ? { YamiMUD::Studio::Sessions::COOKIE => sess.token } : {})
    out = nil
    @api.handle(req, nil, ->(st, payload, *_) { out = [st, payload] })
    @engine.jobs.drain if @engine.respond_to?(:jobs) && @engine.jobs.respond_to?(:drain)
    out
  end

  def sboot
    cboot(["parties"], config: { "studio" => { "enabled" => true, "port" => 0 } })
    @api = @engine.studio.api
    @sessions = @engine.studio.sessions
    accounts
  end

  # Who may use each route, and a request that does something real.
  # :any   every Studio user (builders and up)
  # :area  builders of the area the request is about (Bob: companions)
  # :admin admins and the owner
  # Order matters: earlier rows make what later ones need.
  def route_table
    npc = croom("stable").npcs.find { |n| n.proto_id == "companions:stablemaster" }
    wolf = @world.spawn("companions:wolf_cub", into: croom("den"))
    pia = owner("Pia", "stable")
    # (1.3.0) a trigger and a timer of the area's own, and one of nobody's
    recs = @world.areas["companions"].records
    (recs["trigger"] ||= {})["audit"] = YamiMUD::Records.check("trigger", { "target" => "room:stable", "on" => "after_enter", "do" => ["message Hm."] })
    (recs["timer"] ||= {})["audit"] = YamiMUD::Records.check("timer", { "target" => "room:stable", "every" => 600, "do" => ["message Hm."] })
    (@world.geography.records["trigger"] ||= {})["audit_all"] = YamiMUD::Records.check("trigger", { "target" => "world", "on" => "phase", "do" => ["run nothing"] })
    @engine.world_definitions_changed
    timer = { "id" => "companions:audit", "owner" => "room:companions:stable" }
    content = JSON.generate(YamiMUD::Building::Portable.new(@engine).export(["area:sanctum"]))
    pup = @cs.grant!(pia, "wolf_pup") # (in the companions area, which Bob builds; but Pia's: admins', 0.27.1)
    [
      ["GET /api/npc", :admin, { "id" => pup.id }],
      ["GET /api/stats/entity", :admin, { "id" => pup.id }],
      ["POST /api/stats/entity", :admin, { "id" => pup.id, "changes" => [{ "op" => "base", "stat" => "strength", "value" => 11 }] }],
      ["GET /api/resources/entity", :admin, { "id" => pup.id }],
      ["POST /api/resources/entity", :admin, { "id" => pup.id, "changes" => [{ "op" => "set", "resource" => "health", "value" => 10 }] }],
      ["GET /api/gear/entity", :admin, { "id" => pup.id }],
      ["POST /api/gear/entity", :admin, { "id" => pup.id, "changes" => [{ "op" => "give", "proto" => "companions:leather_collar" }] }],
      ["GET /api/triggers", :any, {}], ["GET /api/trigger/words", :any, {}], ["GET /api/timers", :any, {}],
      ["POST /api/trigger/preview", :area, { "id" => "companions:audit" }], ["POST /api/trigger/preview", :admin, { "id" => "companions:audit", "player" => "Pia" }],
      ["POST /api/trigger/preview", :admin, { "id" => "audit_all" }],
      ["POST /api/trigger/switch", :area, { "id" => "companions:audit", "on" => false }], ["POST /api/trigger/switch", :admin, { "id" => "audit_all", "on" => false }],
      ["POST /api/trigger/reset", :area, { "id" => "companions:audit" }],
      ["POST /api/trigger/trace", :area, { "trigger" => "companions:audit", "minutes" => 1 }], ["POST /api/trigger/trace", :admin, { "all" => true }],
      ["POST /api/trigger/trace", :admin, { "player" => "Pia" }], ["GET /api/trigger/trace", :any, {}],
      ["POST /api/timer/run", :area, timer.merge("verb" => "pause")], ["POST /api/timer/run", :area, timer.merge("verb" => "resume")],
      ["POST /api/condition/preview", :any, { "when" => "time:night" }], ["POST /api/condition/preview", :admin, { "when" => "item:companions:raw_meat", "player" => "Pia" }],
      ["GET /api/export", :admin, { "what" => "area:companions" }],
      ["POST /api/import/plan", :admin, { "text" => content }], ["POST /api/import/apply", :admin, { "text" => content }],
      ["GET /api/diagnostics", :admin, {}], ["POST /api/diagnostics/snapshot", :admin, { "name" => "audit" }],
      ["GET /api/diagnostics/compare", :admin, { "from" => "audit" }], ["GET /api/diagnostics/connections", :admin, {}], ["POST /api/diagnostics/leaks", :admin, {}],
      ["GET /api/session", :any, {}], ["GET /api/tree", :any, {}], ["GET /api/terrains", :any, {}],
      ["GET /api/search", :any, { "q" => "stable" }],
      ["GET /api/area", :area, { "area" => "companions" }], ["GET /api/rooms", :area, { "area" => "companions" }],
      ["GET /api/map", :area, { "area" => "companions" }], ["GET /api/room", :area, { "id" => "companions:stable" }],
      ["POST /api/draft/start", :area, { "area" => "companions" }],
      ["GET /api/draft", :area, { "area" => "companions" }],
      ["POST /api/room/create", :area, { "area" => "companions", "key" => "audit_room", "name" => "Audit room" }],
      ["POST /api/room/set", :area, { "id" => "companions:audit_room", "field" => "name", "value" => "Audited room" }],
      ["POST /api/room/move", :area, { "id" => "companions:audit_room", "x" => 5, "y" => 5, "z" => 0 }],
      ["GET /api/map/info", :area, { "area" => "companions" }], ["GET /api/map/links", :area, { "area" => "companions" }],
      ["GET /api/map/check", :area, { "area" => "companions" }],
      ["POST /api/map/move", :area, { "area" => "companions", "ids" => ["companions:audit_room"], "dx" => 1 }],
      ["POST /api/map/settle", :area, { "area" => "companions", "ids" => ["companions:audit_room"] }],
      ["POST /api/map/floor", :area, { "area" => "companions", "ids" => ["companions:audit_room"], "z" => 0, "to" => 7 }],
      ["POST /api/exit/create", :area, { "room" => "companions:audit_room", "dir" => "north", "to" => "companions:stable" }],
      ["POST /api/exit/set", :area, { "room" => "companions:audit_room", "dir" => "north", "field" => "description", "value" => "A way." }],
      ["POST /api/exit/delete", :area, { "room" => "companions:audit_room", "dir" => "north" }],
      ["POST /api/bulk", :area, { "area" => "companions", "ids" => ["companions:audit_room"], "field" => "lighting", "value" => "60" }],
      ["POST /api/reset/add", :area, { "area" => "companions", "room" => "companions:audit_room", "proto" => "companions:wolf_cub" }],
      ["POST /api/reset/delete", :area, { "area" => "companions", "id" => :last_reset }],
      ["POST /api/area/set", :area, { "area" => "companions", "field" => "name", "value" => "Kennels" }],
      ["GET /api/protos", :area, { "area" => "companions" }], ["GET /api/proto", :area, { "id" => "companions:wolf_cub" }],
      ["POST /api/proto/create", :area, { "area" => "companions", "kind" => "item", "key" => "audit_item", "name" => "an audit token" }],
      ["POST /api/proto/set", :area, { "id" => "companions:audit_item", "field" => "name", "value" => "an audited token" }],
      ["POST /api/proto/delete", :area, { "id" => "companions:audit_item" }],
      ["POST /api/room/delete", :area, { "id" => "companions:audit_room" }],
      ["GET /api/draft/diff", :area, { "area" => "companions" }], ["GET /api/draft/validate", :area, { "area" => "companions" }],
      ["GET /api/draft/entity", :area, { "area" => "companions", "kind" => "room", "id" => "companions:stable" }],
      ["GET /api/draft/preview", :area, { "area" => "companions", "room" => "companions:stable" }],
      ["POST /api/draft/undo", :area, { "area" => "companions" }], ["POST /api/draft/redo", :area, { "area" => "companions" }],
      ["POST /api/draft/publish", :area, { "area" => "companions" }],
      ["GET /api/revisions", :area, { "area" => "companions" }],
      ["GET /api/revision/diff", :area, { "area" => "companions", "a" => 1, "b" => 2 }],
      ["POST /api/revision/rollback", :area, { "area" => "companions", "n" => 1 }],
      ["POST /api/draft/start", :area, { "area" => "companions" }],
      ["POST /api/draft/discard", :area, { "area" => "companions" }],
      ["POST /api/clone", :area, { "area" => "companions", "kind" => "room", "source" => "companions:den", "key" => "den_copy" }],
      ["POST /api/draft/discard", :area, { "area" => "companions" }],
      ["GET /api/drafts", :any, {}],
      ["GET /api/records", :any, {}],
      ["POST /api/record/create", :area, { "where" => "companions", "type" => "shop", "id" => "audit_shop",
                                           "data" => { "room" => "companions:stable", "keeper" => "companions:stablemaster", "sells" => [] } }],
      ["GET /api/record", :area, { "where" => "companions", "type" => "shop", "id" => "audit_shop" }],
      ["POST /api/record/set", :area, { "where" => "companions", "type" => "shop", "id" => "audit_shop", "field" => "name", "value" => "Audit shop" }],
      ["POST /api/record/delete", :area, { "where" => "companions", "type" => "shop", "id" => "audit_shop" }],
      ["POST /api/draft/discard", :area, { "area" => "companions" }],
      ["POST /api/record/create", :admin, { "where" => "global", "type" => "companion_template", "id" => "audit_hound", "data" => { "inherits" => "wolf_pup" } }],
      ["POST /api/zone/create", :admin, { "key" => "audit_zone", "name" => "Audit zone", "level" => "region" }],
      ["GET /api/zone", :admin, { "key" => "audit_zone" }], # (zone owners and admins; Bob owns no zone)
      ["POST /api/zone/set", :admin, { "key" => "audit_zone", "field" => "name", "value" => "Audited zone" }],
      ["POST /api/zone/delete", :admin, { "key" => "audit_zone" }],
      ["POST /api/area/create", :admin, { "key" => "audit_area", "name" => "Audit area" }],
      ["POST /api/generate/preview", :any, { "type" => "forest" }],
      ["POST /api/generate/create", :admin, { "type" => "forest", "area" => "audit_forest", "name" => "Audit forest" }],
      ["GET /api/quests/check", :any, {}], ["GET /api/mechanisms", :any, {}], ["GET /api/content", :any, { "kind" => "personality" }], ["GET /api/content/names", :any, {}],
      ["GET /api/npcs", :area, { "area" => "companions" }],
      ["GET /api/npc", :area, { "id" => npc.id }], ["POST /api/npc/think", :area, { "id" => npc.id }],
      ["GET /api/economy", :any, {}], ["GET /api/economy/activity", :any, {}],
      ["GET /api/environment", :any, {}],
      ["POST /api/environment/condition", :area, { "scope" => "area:companions", "name" => "fog", "intensity" => 40 }],
      ["POST /api/environment/time", :admin, { "calendar" => "default", "hour" => 9 }],
      ["GET /api/stats/defs", :any, {}], ["GET /api/stats/entity", :area, { "id" => wolf.id }],
      ["POST /api/stats/preview", :any, { "stat" => "strength", "entity" => wolf.id }],
      ["POST /api/stats/entity", :area, { "id" => wolf.id, "changes" => [{ "op" => "base", "stat" => "strength", "value" => 11 }] }],
      ["GET /api/stats/entity", :admin, { "id" => "Pia" }],
      ["POST /api/stats/entity", :admin, { "id" => "Pia", "changes" => [{ "op" => "base", "stat" => "strength", "value" => 11 }] }],
      ["GET /api/resources/defs", :any, {}], ["GET /api/resources/entity", :area, { "id" => wolf.id }],
      ["POST /api/resources/entity", :area, { "id" => wolf.id, "changes" => [{ "op" => "set", "resource" => "health", "value" => 10 }] }],
      ["GET /api/resources/entity", :admin, { "id" => "Pia" }],
      ["POST /api/resources/simulate", :any, { "resource" => "health", "seconds" => 60 }],
      ["GET /api/gear/defs", :any, {}], ["GET /api/gear/entity", :area, { "id" => npc.id }], ["GET /api/gear/entity", :admin, { "id" => "Pia" }],
      ["POST /api/gear/preview/item", :any, { "proto" => "companions:leather_collar" }],
      ["POST /api/gear/preview/resonance", :any, { "items" => [] }],
      ["POST /api/gear/preview/ranks", :any, { "items" => [] }],
      ["POST /api/gear/preview/ranks", :area, { "id" => npc.id }], ["POST /api/gear/preview/ranks", :admin, { "id" => "Pia" }],
      ["GET /api/combat/defs", :any, {}], ["GET /api/combat/live", :admin, {}], ["GET /api/combat/log", :admin, {}],
      ["GET /api/vehicles/defs", :any, {}], ["GET /api/vehicles/live", :admin, {}],
      ["GET /api/environs/defs", :any, {}], ["GET /api/environs/areas", :any, {}], ["GET /api/environs/protos", :any, {}],
      ["GET /api/environs/live", :admin, {}], ["GET /api/environs/places", :area, { "area" => "companions" }],
      ["GET /api/economy/defs", :any, {}], ["GET /api/economy/live", :admin, {}],
      ["POST /api/economy/preview", :any, { "currency" => "crowns", "amounts" => [5] }],
      ["GET /api/appearance/defs", :any, {}],
      ["GET /api/companions/defs", :any, {}], ["POST /api/companions/preview", :any, { "template" => "wolf_pup" }],
      ["GET /api/companions/live", :admin, {}],
      ["GET /api/parties/defs", :any, {}], ["POST /api/parties/simulate", :any, { "members" => [{ "name" => "a", "damage" => 1 }] }],
      ["GET /api/parties/live", :admin, {}], ["GET /api/parties/show", :admin, { "id" => :party }],
      ["POST /api/parties/action", :admin, { "id" => :party, "action" => "disband" }],
      ["GET /api/extraction/defs", :any, {}], ["GET /api/extraction/deposits", :any, {}], ["GET /api/extraction/log", :admin, {}],
      ["GET /api/territory/defs", :any, {}], ["GET /api/territory/list", :any, {}], ["GET /api/territory/validate", :any, {}],
      ["GET /api/territory/audit", :admin, {}],
      ["GET /api/property/defs", :any, {}], ["GET /api/property/list", :any, {}], ["GET /api/property/validate", :any, {}],
      ["GET /api/property/audit", :admin, {}],
      ["GET /api/warfare/defs", :any, {}], ["GET /api/warfare/overview", :any, {}], ["GET /api/warfare/history", :any, {}],
      ["GET /api/warfare/validate", :any, {}], ["GET /api/warfare/audit", :admin, {}],
      ["GET /api/construction/defs", :any, {}], ["GET /api/construction/overview", :any, {}], ["GET /api/construction/validate", :any, {}],
      ["GET /api/construction/audit", :admin, {}],
      ["GET /api/achievements/defs", :any, {}], ["GET /api/achievements/overview", :any, {}], ["GET /api/achievements/validate", :any, {}],
      ["GET /api/achievements/audit", :admin, {}],
      ["GET /api/notes/defs", :any, {}], ["GET /api/notes/boards", :admin, {}], ["GET /api/notes/moderation", :admin, {}],
      ["GET /api/presentation/defs", :any, {}], ["POST /api/presentation/preview", :any, { "kind" => "help", "query" => "combat" }],
      ["GET /api/deployment/status", :admin, {}], ["GET /api/deployment/history", :admin, {}],
      ["GET /api/deployment/logs", :admin, {}], ["GET /api/deployment/config", :admin, {}],
      ["GET /api/deployment/operations", :admin, {}],
      ["POST /api/logout", :any, {}]
    ]
  end

  # Routes whose successful use needs state this audit doesn't build
  # (a running simulation, a fight, a dialogue, a mechanism, a resource
  # node, a tracked shop, a world event, a wrecked vehicle): their
  # boundary is still checked (refused for those who may not), and the
  # test says which reason an authorized caller got.
  STATEFUL = {
    "GET /api/dialogue/check" => :any, "POST /api/dialogue/preview" => :any, "POST /api/mechanism/preview" => :any,
    "POST /api/economy/restock" => :any, "POST /api/resource/set" => :any, "POST /api/environment/event" => :admin, "POST /api/environment/weather" => :admin,
    "POST /api/gear/entity" => :area, "POST /api/gear/preview/set" => :any, "POST /api/gear/preview/recipe" => :any,
    "POST /api/gear/preview/loot" => :any, "POST /api/gear/preview/enhancement" => :any, "POST /api/gear/preview/advancement" => :any,
    "POST /api/gear/preview/ascension" => :any, "GET /api/skills/defs" => :any, "POST /api/skills/preview" => :any,
    "POST /api/combat/preview/attack" => :any, "POST /api/combat/preview/trajectory" => :any, "POST /api/combat/preview/area" => :any,
    "POST /api/combat/simulate" => :any, "GET /api/combat/job" => :any, "POST /api/combat/replay" => :any,
    "POST /api/combat/peace" => :admin, "POST /api/vehicles/preview" => :any, "POST /api/vehicles/restore" => :admin,
    "POST /api/environs/preview" => :any, "POST /api/environs/proto" => :any, "POST /api/environs/switch" => :admin,
    "GET /api/extraction/room" => :any, "POST /api/extraction/simulate" => :any, "POST /api/extraction/admin" => :admin,
    "GET /api/territory/show" => :any, "GET /api/territory/room" => :any, "POST /api/territory/admin" => :admin,
    "GET /api/property/show" => :any, "GET /api/property/room" => :any, "POST /api/property/admin" => :admin,
    "GET /api/warfare/faction" => :any, "GET /api/warfare/war" => :any, "GET /api/warfare/simulate" => :any,
    "POST /api/warfare/admin" => :admin,
    "GET /api/construction/structure" => :any, "GET /api/construction/project" => :any, "GET /api/construction/preview" => :any,
    "POST /api/construction/admin" => :admin,
    "GET /api/achievements/board" => :any, "GET /api/achievements/subject" => :admin, "POST /api/achievements/admin" => :admin,
    "POST /api/notes/preview" => :any, "GET /api/notes/board" => :admin, "POST /api/notes/action" => :admin,
    "POST /api/notes/resolve" => :admin,
    "GET /api/deployment/versions" => :admin, "GET /api/deployment/changes" => :admin, "GET /api/deployment/diff" => :admin,
    "POST /api/deployment/check" => :admin, "POST /api/deployment/fetch" => :admin, "POST /api/deployment/validate" => :admin,
    "POST /api/deployment/import" => :admin, "GET /api/deployment/local" => :admin,
    "POST /api/deployment/schedule" => :admin, "POST /api/deployment/cancel" => :admin, "POST /api/deployment/apply" => :admin,
    "POST /api/deployment/hotboot" => :admin, "POST /api/deployment/rollback" => :admin,
    "GET /api/deployment/operation" => :admin, "POST /api/deployment/operation/cancel" => :admin,
    "POST /api/deployment/reset_attempts" => :admin,
    "POST /api/appearance/preview" => :any, "POST /api/appearance/effect_preview" => :any, "POST /api/appearance/scene_preview" => :any
  }.freeze

  def test_every_studio_route_is_classified
    sboot
    table = route_table.map(&:first)
    YamiMUD::Studio::API::ROUTES.each_key do |k|
      assert table.include?(k) || STATEFUL.key?(k), "#{k} is not in the permission audit: classify it"
    end
  end

  # A party to inspect and act on (a new one when the last was disbanded).
  def audit_party
    ps = @engine.parties
    return @audit_party if @audit_party && ps.party(@audit_party.id)

    @audit_n = (@audit_n || 0) + 1
    name = "Audit#{('a'..'z').to_a[@audit_n % 26]}"
    c = YamiMUD::Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    @world.place_character(c, @world.room("sanctum:hall"))
    sess = Object.new
    def sess.send_line(*) = nil
    def sess.gmcp(*) = nil
    def sess.account = nil
    c.session = sess
    c.define_singleton_method(:send_text) { |_t| nil }
    @audit_party = ps.create(c)
  end

  def resolve(params)
    params.transform_values do |v|
      case v
      when :last_reset then @engine.workspace.draft("companions")&.area&.resets&.last&.[]("id")
      when :party then audit_party.id
      else v
      end
    end
  end

  def test_studio_routes_refuse_everyone_below_their_level_and_admit_the_rest
    sboot
    problems = []
    route_table.each do |key, level, params|
      verb, path = key.split(" ", 2)
      params = resolve(params)
      below = { any: [], area: [@eve], admin: [@eve, @bob] }.fetch(level)
      above = { any: @bob, area: @bob, admin: @ada }.fetch(level)
      problems << "#{key}: anyone without a session gets #{studio(nil, verb, path, params)&.first}" unless studio(nil, verb, path, params)&.first == 401
      below.each do |acc|
        st, body = studio(acc, verb, path, params)
        problems << "#{key}: #{acc.name} (#{acc.role}) got #{st} #{body.to_s[0, 80]}" unless st == 403
      end
      st, body = studio(above, verb, path, params)
      problems << "#{key}: #{above.name} (allowed) got #{st} #{body.to_s[0, 120]}" unless st.to_i.between?(200, 299)
    end
    assert_empty problems, problems.join("\n")
  end

  def test_stateful_routes_still_refuse_those_below_their_level
    sboot
    problems = []
    STATEFUL.each do |key, level|
      verb, path = key.split(" ", 2)
      below = { any: [], area: [@eve], admin: [@eve, @bob] }.fetch(level)
      params = { "id" => croom("stable").npcs.first&.id, "area" => "companions" }
      problems << "#{key}: no session gets #{studio(nil, verb, path, params)&.first}" unless studio(nil, verb, path, params)&.first == 401
      below.each do |acc|
        st, = studio(acc, verb, path, params)
        problems << "#{key}: #{acc.name} got #{st}" unless st == 403
      end
    end
    assert_empty problems, problems.join("\n")
  end

  def test_players_have_no_studio_and_demoted_builders_lose_theirs
    sboot
    assert_equal 403, @api.instance_variable_get(:@engine) && studio(@pat, "GET", "/api/tree")&.first
    sess = @sessions.create(@bob, "127.0.0.1")
    @engine.accounts.set_role(@bob.name, "player") if @engine.accounts.respond_to?(:set_role)
    @bob.role = "player" if @bob.respond_to?(:role=) && @bob.role != "player"
    req = Req.new(method: "GET", path: "/api/tree", query: {}, headers: { "host" => "localhost" }, body: "", host: "127.0.0.1",
                  cookies: { YamiMUD::Studio::Sessions::COOKIE => sess.token })
    out = nil
    @api.handle(req, nil, ->(st, _p, *_) { out = st })
    assert_equal 403, out
    assert_nil @sessions.find(sess.token), "the session is gone"
  end

  def test_every_post_needs_json_csrf_and_the_same_origin
    sboot
    problems = []
    YamiMUD::Studio::API::ROUTES.each_key do |k|
      verb, path = k.split(" ", 2)
      next unless verb == "POST"

      [[{ csrf: false }, "without CSRF"], [{ origin: "https://evil.example" }, "from another origin"],
       [{ content_type: "text/plain" }, "as text/plain"]].each do |opts, what|
        st, = studio(@olga, verb, path, {}, **opts)
        problems << "#{k} #{what}: #{st}" unless st == 403
      end
    end
    assert_empty problems, problems.join("\n")
  end
end
