# frozen_string_literal: true

require_relative "webui_support"

# The server's side of the web client over real WebSockets: who gets its
# messages, what they contain compared with the world itself, what they
# never contain, and coming back after a lost connection.
class TestWebUI < Minitest::Test
  include WebUIHelpers

  def test_only_a_client_that_asks_is_sent_the_web_messages
    boot
    other = web(hello: false, supports: ["Char 1", "Room 1", "Comm 1", "Yami 1"])
    [["Olda", "(y/n)"], ["y", "Choose"], ["secret123", "Repeat"], ["secret123", "Choice"], ["new", "Character name"], ["Olda", "Exits"]].each { |t, e| other.cmd(t, e) }
    other.cmd("say hello", "You say")
    other.settle
    names = other.events.filter_map { |k, n, _| n if k == :gmcp }.uniq
    assert_includes names, "Char.Name"
    assert_empty names.grep(/\AYami\.UI\./), "a client that never said hello to the web interface"

    me = web.create("Mira", "Mira")
    %w[Welcome Commands Controls Areas Resume Character Map Here Room Quests Techniques Line].each { |n| assert me.last("Yami.UI.#{n}"), "Yami.UI.#{n}" }
    order = me.events.filter_map { |k, n, _| n if k == :gmcp }
    first = %w[Char.Stats Char.Resources Char.Inventory Char.Vitals].filter_map { |n| order.index(n) }.min
    assert_operator order.index("Yami.UI.Character"), :<, first, "the new character is announced before anything about it"
    # a Telnet player sees no difference
    t = new_player("Tess", "Tess")
    refute_match(/Yami|\{"c"/, t.cmd("say hi", "You say, 'hi'"))
  end

  def test_the_room_and_its_things_match_the_world_and_commands_act_on_exactly_one
    boot
    me = web.create("Mira", "Mira")
    3.times { me.cmd("spawn armory:steel_sword", /sword/) }
    room = me.last("Yami.UI.Room")
    keeper = room["things"].find { |t| t["name"].include?("keeper") }
    assert_equal "npc", keeper["kind"]
    assert_match(/\A@[0-9a-f]{12,16}\z/, keeper["ref"])
    ids = world { |e| e.world.character("Mira").room.contents.map(&:id) }
    ids.each { |id| refute_includes JSON.generate(room), id, "internal ids stay inside" }

    # swords told apart by reference: the second is dropped, the others stay
    me.settle
    swords = items_of(me).select { |i| i["name"].include?("steel sword") }
    assert_equal 3, swords.size
    assert_equal 3, swords.map { |i| i["ref"] }.uniq.size
    drop = swords[1]["acts"].assoc("Drop")[1]
    from = me.mark
    me.cmd(drop, /You drop/)
    gone = me.message("Yami.UI.Items", since: from) { |d| !d["del"].empty? }["del"]
    assert_equal [swords[1]["id"]], gone
    left = world { |e| e.world.character("Mira").items.map(&:id) }
    assert_includes left, swords[0]["id"]
    refute_includes left, swords[1]["id"]
    # the same button pressed again: nothing else is dropped, and no code is read out
    out = me.cmd(drop, /aren't carrying|don't have/)
    refute_match(/@\h{6}/, out)
    assert_equal left.sort, world { |e| e.world.character("Mira").items.map(&:id) }.sort
  end

  def items_of(client) = client.all("Yami.UI.Items").each_with_object({}) { |d, h| d["del"].each { |i| h.delete(i) }; d["set"].each { |i| h[i["id"]] = i } }.values

  def test_item_details_are_the_servers_own
    boot
    me = web.create("Mira", "Mira")
    me.cmd("spawn armory:steel_sword", /sword/)
    me.cmd("wear sword", /You wield/)
    me.settle
    sent = items_of(me).find { |i| i["name"].include?("sword") }
    want = world do |e|
      i = e.world.character("Mira").items.find { |x| x.name.include?("sword") }
      v = e.gear.view(i)
      [v.weight, [v.durability.round(1), v.max_durability.round(1)], v.condition&.name, v.quality&.name, e.gear.worn_items(e.world.character("Mira"))[i].map { |s| e.gear.slot_name(s) }]
    end
    assert_equal want, [sent["weight"], sent["durability"], sent["condition"], sent["quality"], sent["worn"]]
    assert sent["acts"].assoc("Unequip")
    refute sent["acts"].assoc("Drop"), "what is worn is taken off first"
    # wear on it is sent as it happens, and nothing else is sent again
    from = me.mark
    world { |e| i = e.world.character("Mira").items.find { |x| x.name.include?("sword") }; e.gear.change_item(i) { |g| g["dur"] = 5.0 } }
    d = me.message("Yami.UI.Items", since: from)
    assert_equal ["sword"], d["set"].map { |i| i["name"].split.last }
    assert_equal 5.0, d["set"].first["durability"].first
    assert d["set"].first["acts"].assoc("Repair")
  end

  def test_the_map_has_only_what_was_explored_and_may_be_known
    boot
    world do |e|
      hall = e.world.room("sanctum:hall")
      garden = e.world.room("sanctum:garden")
      # a hidden and a secret way out of the hall, to rooms the player will know
      hall.add_exit(YamiMUD::Exit.new(direction: "up", to: garden.id, flags: %w[hidden]))
      hall.add_exit(YamiMUD::Exit.new(direction: "down", to: garden.id, flags: %w[secret]))
    end
    me = web.create("Mira", "Mira")
    row = ->(c, name) { c.last("Yami.UI.Here")["rooms"].find { |r| r["m"] == name } }
    hall = row.(me, "Hall of Arrival")
    assert_equal %w[east north south west], hall["e"].keys.sort, "neither the hidden nor the secret way"
    assert_equal [0], hall["e"].values.uniq, "ways not yet taken lead to nowhere known"
    everything = JSON.generate(me.events)
    refute_includes everything, "Walled Garden", "an unexplored room's name is never sent"
    refute_match(/"Yami\.UI\.(Map|Here)".*#{num('sanctum:garden')}/, JSON.generate(me.all("Yami.UI.Map") + me.all("Yami.UI.Here")))

    me.cmd("east", "Walled Garden")
    me.message("Yami.UI.Here") { |d| d["room"] == "Walled Garden" }
    assert_equal num("sanctum:garden"), row.(me, "Hall of Arrival")["e"]["east"], "known from both sides once walked"
    # asking for what is not known gets nothing
    me.gmcp("Yami.UI.Find", { "q" => "garden" })
    assert_equal ["Walled Garden"], me.message("Yami.UI.Found")["rooms"].map { |r| r["m"] }
    from = me.mark
    me.gmcp("Yami.UI.Find", { "q" => "lounge" })
    assert_empty me.message("Yami.UI.Found", since: from)["rooms"], "not been there"
    from = me.mark
    me.gmcp("Yami.UI.Route", { "to" => num("showcase:lounge"), "id" => 7 })
    r = me.message("Yami.UI.Route", since: from)
    assert_equal [7, "You know no way there."], [r["id"], r["error"]]
    from = me.mark
    me.gmcp("Yami.UI.Map", { "area" => "showcase" })
    me.settle(0.4)
    assert_empty me.events.drop(from).select { |_, n, _| n == "Yami.UI.Map" }, "an area never visited"
    # a route over known rooms, never through the ways the player can't see
    me.gmcp("Yami.UI.Route", { "to" => num("sanctum:hall") })
    r = me.message("Yami.UI.Route") { |d| d["steps"] }
    assert_equal [["west", num("sanctum:hall")]], r["steps"]
    # a secret way once found
    from = me.mark
    world { |e| e.world.character("Mira").discover!("sanctum:hall", "down") }
    me.cmd("west", "Hall of Arrival")
    assert_equal num("sanctum:garden"), me.message("Yami.UI.Here", since: from) { |d| d["room"] == "Hall of Arrival" }["rooms"].first["e"]["down"]
    refute me.last("Yami.UI.Here")["rooms"].first["e"].key?("up")
    # a place marked no_map leaves it
    world { |e| e.world.room("sanctum:garden").set_flag("no_map") }
    from = me.mark
    me.gmcp("Yami.UI.Find", { "q" => "garden" })
    assert_empty me.message("Yami.UI.Found", since: from)["rooms"]
  end

  def num(id) = world { |e| e.room_num(e.world.room(id)) }

  def test_people_not_seen_or_not_known_are_not_given_away
    boot
    me = web.create("Mira", "Mira")
    you = web.create("Bram", "Bram")
    me.message("Yami.UI.Room") { |d| d["things"].any? { |t| t["kind"] == "player" } }
    bram = me.last("Yami.UI.Room")["things"].find { |t| t["kind"] == "player" }
    refute_includes JSON.generate(bram), world { |e| e.world.character("Bram").id }
    # in the dark there is nothing to list, as in the text
    from = me.mark
    world { |e| e.world.room("sanctum:hall").set_flag("dark"); e.world.character("Mira").session.account.role = "player" }
    you.cmd("say shh", "You say")
    d = me.message("Yami.UI.Room", since: from, timeout: 8) { |x| x["dark"] }
    assert_empty d["things"]
    you.close
  end

  def test_a_reference_works_only_for_the_one_it_was_given_to
    boot
    me = web.create("Mira", "Mira")
    you = web.create("Bram", "Bram")
    me.settle
    ref = me.last("Yami.UI.Room")["things"].find { |t| t["name"].include?("keeper") }["ref"]
    me.cmd("look #{ref}", /keeper/i)
    you.cmd("look #{ref}", /don't see that/)
  end

  def test_each_line_is_announced_with_what_it_is
    boot
    me = web.create("Mira", "Mira")
    you = web.create("Bram", "Bram")
    from = me.mark
    you.cmd("say well met", "You say")
    you.cmd("tell Mira psst", "You tell")
    you.cmd("emote bows.", "Bram bows")
    you.cmd("chat hello all", "hello all")
    me.settle
    lines = me.tagged(from).to_h { |tag, text| [text.strip, tag] }
    assert_equal({ "c" => "chat", "ch" => "say" }, lines.find { |t, _| t.include?("well met") }[1])
    assert_equal "tell", lines.find { |t, _| t.include?("psst") }[1]["ch"]
    assert_equal "emote", lines.find { |t, _| t.include?("bows") }[1]["ch"]
    assert_equal "chat", lines.find { |t, _| t.include?("hello all") }[1]["ch"]
    said = me.all("Comm.Channel.Text").map { |d| [d["channel"], d["talker"]] }
    assert_equal [%w[say Bram], %w[tell Bram], %w[emote Bram], %w[chat Bram]], said.last(4)
    # prompts are told apart, and what staff commands say is marked
    me.cmd("say so", "You say")
    me.settle(0.4)
    assert(me.tagged(from).any? { |tag, _| tag == { "c" => "prompt" } })
    from = me.mark
    me.cmd("announce Closing at ten", /Closing at ten/)
    me.cmd("integrity", /./)
    me.settle(0.3)
    assert_equal %w[staff system], me.tagged(from).filter_map { |tag, _| tag && tag["c"] }.uniq.reject { |c| c == "prompt" }.sort
    # a client that didn't ask has no "emote" channel
    plain = client(mudlet: true)
    plain.expect("Account name:")
    [["Tess", "(y/n)"], ["y", "Choose"], ["secret123", "Repeat"], ["secret123", "Choice"], ["new", "Character name"], ["Tess", "> "]].each { |t, e| plain.cmd(t, e) }
    you.cmd("emote waves.", "Bram waves")
    plain.expect("Bram waves")
    refute(plain.gmcp.any? { |n, d| n == "Comm.Channel.Text" && d["channel"] == "emote" })
  end

  # (1.1.7) The web client hides the prompt, for its panels show the same. With
  # it went every question: of a new account, of a new password, of an editor.
  def test_what_is_asked_is_not_announced_as_the_prompt
    boot
    me = web
    asked = ->(from, text) { me.tagged(from).select { |_, t| t.include?(text) }.map { |tag, _| tag && tag["c"] }.uniq }
    [["Anna", "(y/n)", "Create a new account"], ["y", "Choose a password", "Choose a password"], ["secret123", "Repeat", "Repeat"], ["secret123", "Choice", "Choice:"],
     ["new", "Character name", "Character name"]].each do |line, expect, question|
      from = me.mark
      me.cmd(line, expect)
      assert_equal ["ask"], asked.(from, question), question
    end
    from = me.mark
    me.cmd("Anna", "Exits")
    me.settle(0.5)
    assert_equal ["prompt"], me.tagged(from).last(1).map { |tag, _| tag["c"] }, "the prompt of the game is one"
    from = me.mark
    me.cmd("password", /assword/)
    me.settle(0.4)
    assert_includes me.tagged(from).filter_map { |tag, _| tag && tag["c"] }, "ask", "changing a password asks too"
  end

  def test_a_fight_in_rounds_is_told_line_by_line_and_shown_without_numbers_not_known
    boot({ "game" => { "content_packs" => PACKS } })
    me = web.create("Mira", "Mira")
    me.cmd("goto arena:yard", "Exits")
    me.cmd("spawn arena:sparrer", /spar/)
    from = me.mark
    foe = me.message("Yami.UI.Room") { |d| d["things"].any? { |t| t["name"].include?("sparring partner") } }["things"].find { |t| t["name"].include?("sparring partner") }
    me.line(foe["acts"].assoc("Attack")[1])
    c = me.message("Char.Combat", since: from, timeout: 10) { |d| d["engaged"] && d["target"] }
    refute c["target"].key?("health"), "an ordinary foe has a word for its condition, never a number"
    me.wait("blows", 12) { me.tagged(from).count { |tag, _| tag && tag["c"] == "combat" } >= 4 }
    kinds = me.tagged(from).filter_map { |tag, _| tag && tag["c"] == "combat" ? tag["k"] : nil }.uniq
    assert_operator (kinds & %w[you_hit hit_you miss dodge parry block]).size, :>=, 1, kinds.inspect
    hp = world { |e| e.rpg.resource_value(e.world.character("Mira").room.actors.find { |a| a.name.include?("sparring") }, :health) }
    enemy = me.last("Yami.UI.Room")["things"].find { |t| t["name"].include?("sparring") }
    refute_includes enemy.values.map(&:to_s), hp.to_s
    assert_equal "enemy", me.message("Yami.UI.Room") { |d| d["things"].any? { |t| t["kind"] == "enemy" } }["things"].find { |t| t["name"].include?("sparring") }["kind"]
  end

  def test_techniques_carry_their_cost_and_why_not
    boot
    me = web.create("Mira", "Mira")
    d = me.last("Yami.UI.Techniques")["techniques"]
    listed = me.last("Char.Techniques")["techniques"].map { |t| t["name"] }
    assert_equal listed.sort, d.keys.sort
    want = world { |e| e.combat.defs.action("heavy")["costs"] }
    assert_equal want.transform_values(&:to_f), d["Heavy attack"]["costs"]
  end

  def test_commands_offered_are_those_the_account_may_use
    boot
    owner = web.create("Mira", "Mira")
    player = web.create("Bram", "Bram")
    names = ->(c) { c.last("Yami.UI.Commands")["commands"].map(&:first) }
    assert_includes names.(owner), "copyover"
    refute_includes names.(player), "copyover"
    refute_includes names.(player), "goto"
    acts = player.last("Yami.UI.Room")["things"].flat_map { |t| t["acts"].map(&:last) }
    acts += %w[combat party companion vehicle mount].flat_map { |k| player.last("Yami.UI.Controls")[k].map { |a| a[1] } }
    acts.each { |a| assert(@engine.commands.lookup_exact(a[/\A\S+/], "player"), a) }
  end

  # Another's house leaves the map of a guest who may no longer come in,
  # and never offers its name; its owner keeps it.
  def test_private_property_is_not_on_the_map_of_those_kept_out
    boot(packs: PACKS + %w[economy property])
    owner = web.create("Mira", "Mira")
    guest = web.create("Bram", "Bram")
    owner.cmd("propertyadmin assign rose_cottage Mira", /./)
    owner.settle(0.3)
    world { |e| %w[Mira Bram].each { |n| %w[estates:lane estates:cottage estates:cottage_loft].each { |r| e.world.character(n).explore!(r) if e.world.room(r) } } }
    found = lambda do |c|
      from = c.mark
      c.gmcp("Yami.UI.Find", { "q" => "cottage" })
      c.message("Yami.UI.Found", since: from)["rooms"].map { |r| r["m"] }
    end
    assert_equal world { |e| e.properties.permit?(e.world.character("Bram"), "enter", e.world.room("estates:cottage")) }, found.(guest).include?("Rose Cottage")
    refute_includes found.(guest), "Rose Cottage"
    assert_includes found.(owner), "Rose Cottage"
    from = guest.mark
    guest.gmcp("Yami.UI.Route", { "to" => num("estates:cottage") })
    assert guest.message("Yami.UI.Route", since: from)["error"]
    guest.gmcp("Yami.UI.Map", { "area" => "estates" })
    guest.settle(0.4)
    refute_includes JSON.generate(guest.all("Yami.UI.Map")), "Rose Cottage"
  end

  def test_quests_are_shown_as_the_server_counts_them
    boot
    me = web.create("Mira", "Mira")
    q = world do |e|
      e.world.geography.global_records.dig("quest") if e.world.geography.respond_to?(:global_records)
      e.gameplay.index.all("quest").first
    end
    skip "the bundled packs here have no quest" unless q
    world { |e| c = e.world.character("Mira"); c.quest_log["active"][q.key] = { "done" => [], "since" => Time.now.utc.iso8601 }; c.quests_changed! }
    me.cmd("quest", /./)
    d = me.message("Yami.UI.Quests", timeout: 8) { |x| !x["active"].empty? }["active"].first
    want = world { |e| c = e.world.character("Mira"); e.gameplay.quests.status(c, q).map { |s| [YamiMUD::ANSI.strip(e.gameplay.quests.describe(s.objective)), s.done] } }
    assert_equal q.name, d["name"]
    assert_equal want, d["objectives"].map { |o| [o["text"], o["done"]] }
  end

  # (1.2.0) Pages are laid out for the client's own text area: a telephone
  # has about 40 characters. Prose it wraps itself.
  def test_pages_are_as_wide_as_the_clients_text
    boot
    me = web(hello: { "cols" => 44 })
    me.create("Mira", "Mira")
    me.settle
    width = -> { world { |e| (c = e.world.character("Mira")) && e.presentation.style_for(c).width } }
    assert_equal 44, width.call
    me.gmcp("Yami.UI.Size", { "cols" => 97 })
    me.settle(0.5)
    assert_equal 97, width.call
    me.gmcp("Yami.UI.Size", { "cols" => 31 })
    me.settle(0.5)
    assert_equal 40, width.call, "nothing is laid out for less"
    [{ "cols" => "zz" }, { "cols" => -5 }, { "cols" => 1e9 }, {}, [1]].each { |x| me.gmcp("Yami.UI.Size", x) }
    me.settle(0.5)
    assert_equal 40, width.call
    refute world { |e| e.presentation.width_known?(e.world.character("Mira")) }, "its lines are wrapped there, not here"
  end

  def test_requests_are_limited_and_malformed_ones_ignored
    boot
    me = web.create("Mira", "Mira")
    me.settle
    from = me.mark
    100.times { me.gmcp("Yami.UI.Find", { "q" => "hall" }) }
    me.settle(0.8)
    n = me.events.drop(from).count { |_, name, _| name == "Yami.UI.Found" }
    assert_operator n, :<=, 30, "a flood is cut off"
    assert_operator n, :>=, 5
    me.settle(1.5)
    [["Yami.UI.Route", { "to" => "'; drop" }], ["Yami.UI.Route", { "to" => { "a" => [1] } }], ["Yami.UI.Map", { "area" => "../../etc" }], ["Yami.UI.Find", { "q" => ["x"] * 50 }],
     ["Yami.UI.Nothing", 5], ["Yami.UI.", nil], ["Yami.UI.Hello", "zzz"], ["Yami.UI.Map", [1, 2]]].each { |p, d| me.gmcp(p, d) }
    me.cmd("say still here", "You say, 'still here'")
  end

  # -- losing the connection and coming back ---------------------------------------------------

  def test_coming_back_with_the_one_time_key
    boot
    me = web.create("Mira", "Mira")
    me.cmd("east", "Walled Garden")
    key = me.last("Yami.UI.Resume")["key"]
    assert_operator key.length, :>=, 40
    refute_includes world { |e| e.webui.instance_variable_get(:@resumes).map { |k, r| [k, r.account, r.secret] }.flatten }, key, "the server keeps only its digest"
    me.drop!
    wait_until { char("Mira").session.nil? }
    back = web(hello: { "resume" => key })
    assert_equal true, back.message("Yami.UI.Resumed")["ok"]
    here = back.message("Yami.UI.Here")
    assert_equal "Walled Garden", here["room"], "the same character where it was"
    %w[Char.Stats Char.Resources Char.Inventory Char.Equipment Char.Techniques Yami.UI.Room].each { |n| assert back.message(n), "#{n} sent again" }
    assert_equal 1, back.all("Yami.UI.Character").size
    fresh = back.last("Yami.UI.Resume")["key"]
    refute_equal key, fresh
    # used once: the old key opens nothing
    thief = web(hello: { "resume" => key })
    assert_equal false, thief.message("Yami.UI.Resumed")["ok"]
    thief.settle(0.3)
    assert_nil thief.last("Yami.UI.Character")
    # the server's own copy follows the character, not two of them
    assert_equal(1, world { |e| e.world.players.count { |p| p.name == "Mira" } })
  end

  # Whatever a client is told on entering the game it is told again on coming
  # back, or a panel would stay empty until its next change.
  def test_coming_back_brings_everything_that_entering_does
    boot(packs: YAML.load_file(File.join(YamiMUD::ROOT, "config", "showcase.yml"))["game"]["content_packs"])
    me = web.create("Mira", "Mira")
    me.cmd("companionadmin grant Mira wolf_pup", /wolf/i)
    me.cmd("party create", /party/)
    me.settle(1.5)
    names = ->(c) { c.events.drop(c.events.index { |_, n, _| n == "Yami.UI.Character" }).filter_map { |k, n, _| n if k == :gmcp && n.match?(/\A(Char|Room|Party|Companion|Achievements\.(Summary|Titles)|Notes\.Unread|Yami\.UI)/) }.uniq.sort }
    key = me.last("Yami.UI.Resume")["key"]
    before = names.(me) - %w[Char.Appearance Char.Vehicle]
    me.drop!
    wait_until { char("Mira").session.nil? }
    back = web(hello: { "resume" => key })
    back.message("Yami.UI.Room")
    back.settle(1.5)
    assert_empty before - names.(back)
    %w[Char.Wallet Char.Skills Char.Techniques Companion.List Party.Members].each { |n| assert_equal me.last(n), back.last(n), n unless n == "Party.Members" }
    # asked for by a client that lost its place
    from = back.mark
    back.gmcp("Yami.UI.Sync")
    back.settle(1.0)
    again = back.events.drop(from).filter_map { |k, n, _| n if k == :gmcp }.uniq
    %w[Char.Stats Char.Inventory Yami.UI.Room Yami.UI.Map].each { |n| assert_includes again, n }
    assert_equal 0, again.count("Yami.UI.Character")
  end

  def wait_until(timeout = 5)
    limit = Time.now + timeout
    sleep 0.02 until yield || Time.now > limit
    assert yield
  end

  def test_a_key_dies_with_quitting_a_new_password_a_ban_and_time
    boot({ "webclient" => { "resume_minutes" => 10 } })
    try = lambda do |key|
      c = web(hello: { "resume" => key })
      c.message("Yami.UI.Resumed")["ok"].tap { c.close }
    end
    me = web.create("Mira", "Mira")
    key = me.last("Yami.UI.Resume")["key"]
    me.line("quit")
    assert_match(/Goodbye|saved/i, me.message("Yami.UI.Closed", timeout: 10)["reason"])
    refute try.(key), "after quitting"

    you = web.create("Bram", "Bram")
    key = you.last("Yami.UI.Resume")["key"]
    you.drop!
    wait_until { char("Bram").session.nil? }
    world { |e| a = e.accounts.find("Bram"); a.password_hash = "changed" }
    refute try.(key), "after a change of password"

    c = web.create("Cole", "Cole")
    key = c.last("Yami.UI.Resume")["key"]
    c.drop!
    wait_until { char("Cole").session.nil? }
    world { |e| e.webui.instance_variable_get(:@resumes).each_value { |r| r.until = e.scheduler.now - 1 if r.until } }
    refute try.(key), "after its time"

    d = web.create("Dara", "Dara")
    key = d.last("Yami.UI.Resume")["key"]
    d.drop!
    wait_until { char("Dara").session.nil? }
    world { |e| e.accounts.find("Dara").banned = true }
    refute try.(key), "after a ban"
    refute try.("x" * 5000)
    refute try.("")
  end

  def test_another_connection_takes_over_and_the_first_is_told
    boot
    me = web.create("Mira", "Mira")
    two = web
    two.gmcp("Char.Login.Credentials", { "account" => "Mira", "password" => "secret123" })
    assert_equal({ "account" => "Mira", "names" => ["Mira"] }, two.message("Yami.UI.Characters"))
    two.cmd("Mira", "Exits")
    assert_match(/taken over/, me.message("Yami.UI.Closed")["reason"])
    assert me.closed?
    key = me.last("Yami.UI.Resume")["key"]
    assert_equal false, web(hello: { "resume" => key }).message("Yami.UI.Resumed")["ok"], "the one put out can't push back in"
  end

  def test_signing_in_by_message_keeps_the_rules_of_signing_in
    boot({ "security" => { "allow_plaintext_login" => false } })
    c = web
    c.gmcp("Char.Login.Credentials", { "account" => "Mira", "password" => "secret123" })
    r = c.message("Char.Login.Result")
    assert_equal false, r["success"]
  end

  def test_staff_watching_messages_never_see_a_key
    assert_equal "(hidden)", YamiMUD::GmcpWatch.shown("Yami.UI.Resume", { "key" => "abc" })
    assert_equal "(hidden)", YamiMUD::GmcpWatch.shown("Yami.UI.Hello", { "resume" => "abc" })
    refute_equal "(hidden)", YamiMUD::GmcpWatch.shown("Yami.UI.Here", { "a" => 1 })
  end

  # -- companions and vehicles keep their own numbers ---------------------------------------------

  def test_a_vehicles_and_a_companions_statistics_are_their_own
    boot
    me = web.create("Mira", "Mira")
    me.cmd("companionadmin grant Mira wolf_pup", /wolf/i)
    st = me.message("Companion.Stats") { |d| !d["companions"].empty? }["companions"].first["stats"]
    mine = me.last("Char.Stats")["stats"].to_h { |s| [s["id"], s["effective"]] }
    refute_equal mine.slice(*st.keys).transform_values(&:to_f), st
    proto = world { |e| e.world.areas.values.flat_map { |a| a.prototypes.values }.find { |p| p.kind == "vehicle" && p.name.include?("jeep") }&.id }
    skip "no jeep in the bundled packs" unless proto
    me.cmd("goto motorpool:lot", "Exits") if @engine.world.room("motorpool:lot")
    me.cmd("spawn #{proto}", /jeep/)
    from = me.mark
    me.cmd("pilot jeep", /jeep/)
    v = me.message("Yami.UI.Vehicle", since: from, timeout: 8) { |d| d["id"] }
    assert_equal false, v["mount"]
    refute_empty v["resources"]
    assert_equal mine, me.last("Char.Stats")["stats"].to_h { |s| [s["id"], s["effective"]] }, "the driver's own have not changed"
    from = me.mark
    me.cmd("dismount", /./)
    assert_nil me.message("Yami.UI.Vehicle", since: from, timeout: 8)["id"]
  end
end
