# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../achievements_support"

# Titles (1.0.0): how they are shown, who may wear what, effects only
# where a definition says so, offices that come and go, temporary,
# exclusive and transferable titles, staff's own, and revocation.
class TestAchievementsTitles < Minitest::Test
  include AchievementsSupport

  def refused(pattern, &blk) = assert_match(pattern, assert_raises(YamiMUD::ValidationError, &blk).message)

  def test_titles_are_shown_with_the_name
    xboot_extra
    k = player("Kael")
    %w[sir shadow_king conqueror odd].each { |t| @as.grant_title!(k, t, by: "test") }
    assert_equal "Kael", @as.decorated_name(k)
    seen = watch(:title_equipped, :title_unequipped)
    assert_match(/You are now known as Sir Kael\./, act(k, "title equip sir"))
    assert_equal "Sir Kael", @as.decorated_name(k, color: false)
    act(k, "title equip shadow king")
    assert_equal "Kael the Shadow King", @as.decorated_name(k, color: false)
    assert_equal "Kael {yellow}the Shadow King{x}", @as.decorated_name(k), "a rarity has its colour"
    act(k, "title equip conqueror")
    assert_equal "Kael, Conqueror of the North", @as.decorated_name(k, color: false)
    act(k, "title equip odd")
    assert_equal "the Odd: Kael", @as.decorated_name(k, color: false), "a format of its own"
    assert_equal %w[sir shadow_king conqueror odd], seen[:title_equipped].map { |e| e[:title] }
    assert_equal "conqueror", seen[:title_equipped].last[:was]
    act(k, "title equip conq")
    assert_match(/Kael, Conqueror of the North/, act(player("Bob"), "who"), "others see it")
    out = act(k, "titles")
    assert_match(/Conqueror of the North\s+standalone\s+honorary\s+epic\s+worn/, out)
    assert_match(/Sir\s+prefix\s+honorary/, out)
    g = k.session.gmcps.reverse.find { |pkg, _| pkg == "Achievements.Titles" }.last
    assert_equal ["conqueror", "Kael, Conqueror of the North", 4], [g["equipped"], g["name"], g["titles"].size]
    assert_match(/You wear no title\./, act(k, "title unequip"))
    assert_equal "Kael", @as.decorated_name(k)
    assert_match(/You wear no title/, act(k, "title unequip"))
    assert_equal ["conqueror"], seen[:title_unequipped].map { |e| e[:title] }
    # the catalogue: what there is to earn (never what is hidden)
    assert_match(/the Proven\s+feat\s+common/, act(k, "titles all"))
    # switched off for 'who'
    pack("plainwho", "achievement_policy who_titles: false")
    arestart(APACKS + %w[achtest plainwho])
    k = reload_player("Kael", "sanctum:hall")
    act(k, "title equip sir")
    refute_match(/Sir Kael/, act(k, "who"))
  end

  def test_titles_show_when_looking_only_to_those_who_know_the_name
    v = YamiMUD::Commands::Views
    here = ->(viewer) { v.room_contents(viewer.room, viewer, false)[:actors].select { |x| x[0].is_a?(YamiMUD::Character) }.map { |x| YamiMUD::ANSI.strip(x[1]) } }
    xboot_extra
    k = player("Kael")
    b = player("Bob")
    @as.grant_title!(k, "conqueror")
    assert_equal ["Kael is here."], here.call(b)
    act(k, "title equip conqueror")
    assert_equal ["Kael, Conqueror of the North is here."], here.call(b), "in the room"
    assert_match(/\AKael, Conqueror of the North\n/, YamiMUD::ANSI.strip(v.entity(k, b)), "looked at")
    assert_match(/\AKael, Conqueror of the North\n/, YamiMUD::ANSI.strip(v.entity(k, k)), "and by themselves")
    assert_match(/\ABob\n/, YamiMUD::ANSI.strip(v.entity(b, k)), "who wears none is as before")
    # the commands themselves, in the pack's own area
    walk!(k, "laurels:hall")
    walk!(b, "laurels:hall")
    out = act(b, "look")
    assert_match(/The Hall of Laurels/, out)
    assert_match(/Kael, Conqueror of the North is here\./, out)
    assert_match(/\AKael, Conqueror of the North$/, act(b, "look kael"))
    assert_match(/The Gallery/, act(b, "up"))
    # with looks and introductions: a stranger's title would give their name away
    pack("strangers", "appearance_policy recognition: :introductions")
    arestart(APACKS + %w[achtest combat appearance strangers])
    k = reload_player("Kael", "sanctum:hall")
    b = reload_player("Bob", "sanctum:hall")
    app = @engine.appearance
    assert app.active?
    refute_match(/Kael|Conqueror/, here.call(b).join, "someone not yet introduced")
    refute_match(/Kael|Conqueror/, YamiMUD::ANSI.strip(v.entity(k, b)))
    assert_match(/Kael, Conqueror of the North/, YamiMUD::ANSI.strip(v.entity(k, k)).lines.first, "they know who they are")
    app.introduce(k, b)
    assert_match(/\AKael, Conqueror of the North is here/, here.call(b).first, "once the name is known, so is the title")
    assert_match(/Kael, Conqueror of the North/, YamiMUD::ANSI.strip(v.entity(k, b)).lines.first)
    # a world may keep titles out of rooms
    pack("notitles", "achievement_policy look_titles: false")
    arestart(APACKS + %w[achtest notitles])
    k = reload_player("Kael", "sanctum:hall")
    b = reload_player("Bob", "sanctum:hall")
    assert_equal ["Kael is here."], here.call(b)
    assert_match(/\AKael\n/, YamiMUD::ANSI.strip(v.entity(k, b)))
  end

  def test_nobody_wears_what_they_do_not_hold
    xboot_extra
    a = player("Alice")
    assert_match(/You hold no title called sir/, act(a, "title equip sir"))
    assert_match(/You hold no title called shadow king/, act(a, "title equip shadow king"))
    assert_nil adoc(a)["title"]
    refused(/You hold no title/) { @as.equip_title!(a, @as.defs.title("sir")) }
    # a title that is staff's to give comes from staff, or from what staff decided
    refused(/Sir is given by staff/) { @as.grant_title!(a, "sir") }
    refused(/Sir is given by staff/) { @as.grant_title!(a, "sir", from: "achievement:angler") }
    refused(/That is for staff/) { @as.grant_title!(a, "sir", by: a) }
    refute_includes titles(a), "sir"
    refused(/There is no title nonsense/) { @as.grant_title!(a, "nonsense", by: "test") }
    # a saved document edited to wear what isn't held is not believed
    adoc(a)["title"] = "sir"
    assert_equal "Alice", @as.decorated_name(a)
    @as.check!(a)
    assert_nil adoc(a)["title"], "and is put right"
    # a title that asks something of its wearer is worn only by who meets it (held or not)
    b = player("Bob")
    @as.grant_title!(a, "veteran")
    assert_match(/You no longer meet what Veteran asks/, act(a, "title equip veteran"))
    assert_nil adoc(a)["title"]
    assert_match(/not wearable now/, act(a, "titles"))
    assert_match(/Bob doesn't meet what Veteran asks/, act(a, "title give bob veteran"), "nor passed to someone who doesn't")
    fish!(a, 2)
    assert_match(/Alice the Veteran/, act(a, "title equip veteran"))
    fish!(b, 2)
    assert_match(/You pass the title the Veteran to Bob/, act(a, "title give bob veteran"))
    assert_equal ["Alice", ["veteran"]], [@as.decorated_name(a), titles(b)]
    @as.grant_title!(a, "angler", by: "test")
    @as.revoke_title!("test", a, "angler")
    # held twice is held once
    assert @as.grant_title!(a, "angler")
    assert_nil @as.grant_title!(a, "angler")
    assert_equal ["angler"], titles(a)
  end

  def test_a_title_has_no_effect_unless_its_definition_says_so
    xboot_extra
    a = player("Alice")
    @engine.rpg.ensure_stats(a, nil)
    @engine.rpg.set_base(a, :strength, 40)
    %w[shadow_king conqueror mighty].each { |t| @as.grant_title!(a, t) }
    eff = -> { @engine.rpg.value(a, :strength, :effective).round }
    act(a, "title equip shadow king")
    assert_equal 40, eff.call, "a legendary title is a name, no more"
    assert_empty @engine.rpg.block(a).modifiers.select { |m| m.source == "title" }
    assert_match(/This title has effects while worn/, act(a, "title equip mighty"))
    assert_equal [40, 45], [@engine.rpg.value(a, :strength, :natural).round, eff.call], "explicit, effective only, while worn"
    assert_match(/has effects/, act(a, "titles"))
    act(a, "title equip conqueror")
    assert_equal 40, eff.call
    act(a, "title equip mighty")
    act(a, "title unequip")
    assert_equal 40, eff.call
    act(a, "title equip mighty")
    # at login they are what the worn title says, once
    @engine.events.publish(:character_login, character: a, session: a.session)
    @engine.events.publish(:character_login, character: a, session: a.session)
    assert_equal 45, eff.call
    @as.revoke_title!("test", a, "mighty")
    assert_equal 40, eff.call, "gone with the title"
    # a world may switch every title's effects off
    pack("noeffects", "achievement_policy title_effects: false")
    arestart(APACKS + %w[achtest noeffects])
    a = reload_player("Alice", "sanctum:hall")
    @as.grant_title!(a, "mighty")
    act(a, "title equip mighty")
    assert_equal 40, @engine.rpg.value(a, :strength, :effective).round
  end

  def test_offices_and_strength_come_and_go_with_what_they_rest_on
    xboot_extra
    a = player("Alice")
    @engine.rpg.ensure_stats(a, nil)
    @engine.rpg.set_base(a, :strength, 40)
    @as.check!(a)
    assert_empty titles(a)
    # natural strength: a modifier is not strength
    @engine.rpg.apply_modifier(a, stat: :strength, op: "add", value: 30, id: "potion", source: "test")
    @as.check!(a)
    refute_includes titles(a), "strong"
    @engine.rpg.set_base(a, :strength, 55)
    @as.check!(a)
    assert_includes titles(a), "strong"
    act(a, "title equip strong")
    @engine.rpg.set_base(a, :strength, 30)
    later(30)
    refute_includes titles(a), "strong", "it lapses when it no longer holds"
    assert_nil adoc(a)["title"]
    assert_match(/You no longer hold the title the Strong \(you no longer qualify\)/, a.heard.join("\n"))
    # an office: held while the rank is
    @ws.apply!(a, f("ashford"))
    f("ashford")["members"][a.id]["rank"] = "officer"
    @engine.events.publish(:war_rank_changed, faction: "ashford", character_id: a.id, from: "recruit", to: "officer", by: nil)
    assert_includes titles(a), "officer"
    act(a, "title equip officer")
    assert_equal "Officer Alice", @as.decorated_name(a, color: false)
    assert_match(/Officer\s+prefix\s+rank/, act(a, "titles"), "an office is told apart from an honour")
    f("ashford")["members"][a.id]["rank"] = "recruit"
    @engine.events.publish(:war_rank_changed, faction: "ashford", character_id: a.id, from: "officer", to: "recruit", by: nil)
    refute_includes titles(a), "officer"
    assert_equal "Alice", @as.decorated_name(a)
  end

  def test_temporary_exclusive_and_transferable_titles
    xboot_extra
    a = player("Alice")
    b = player("Bob")
    c = player("Cara", "laurels:hall")
    seen = watch(:title_granted, :title_revoked, :title_transferred)
    # temporary
    @as.grant_title!(a, "fleeting")
    assert_equal 600, adoc(a)["titles"]["fleeting"]["until"] - @as.now.round
    act(a, "title equip fleeting")
    later(599)
    assert_includes titles(a), "fleeting"
    later(2)
    refute_includes titles(a), "fleeting"
    assert_equal "Alice", @as.decorated_name(a)
    assert_match(/it has run out/, a.heard.join("\n"))
    # exclusive: one holder; a new one takes it from the old
    @as.grant_title!(a, "crown")
    act(a, "title equip crown")
    @as.grant_title!(b, "crown")
    assert_equal [[], ["crown"]], [titles(a), titles(b)]
    assert_equal "Alice", @as.decorated_name(a)
    assert_match(/You no longer hold the title Crown-bearer \(passed to Bob\)/, a.heard.join("\n"))
    crowns = hall("unique").select { |h| h["ref"] == "title:crown" }
    assert_equal [["Bob", false], ["Alice", true]], crowns.map { |h| [h["name"], !h["until"].nil?] }, "the hall remembers who held it before"
    # transferable: the holder passes it on, to someone who is there
    assert_match(/Cara isn't here|They must be here/, act(b, "title give cara crown"))
    @world.move_actor(c, room("sanctum:hall"))
    assert_match(/You pass the title Crown-bearer to Cara/, act(b, "title give cara crown"))
    assert_equal [[], ["crown"]], [titles(b), titles(c)]
    assert_equal "c:#{c.id}", @as.instance_variable_get(:@state)["holders"]["crown"]
    assert_equal [c, b, "crown"], seen[:title_transferred].last.values_at(:character, :from, :title)
    assert_match(/Bob passes the title Crown-bearer to you/, c.heard.join("\n"))
    assert_equal "title_transferred", @as.audit_log(5).first["event"]
    # what can't be passed on isn't, and nobody gives what they lack
    @as.grant_title!(b, "angler")
    assert_match(/Angler can't be passed on/, act(b, "title give cara angler"))
    assert_match(/You hold no title called crown/, act(b, "title give cara crown"))
    assert_match(/It is yours already/, act(c, "title give cara crown"))
    @as.grant_title!(b, "heirloom")
    @as.grant_title!(c, "heirloom")
    assert_match(/Cara holds Heirloom already/, act(b, "title give cara heirloom"))
    assert_equal [%w[angler heirloom], %w[crown heirloom]], [titles(b).sort, titles(c).sort]
  end

  def test_staff_give_and_take_titles
    xboot_extra
    a = player("Alice")
    admin = player("Zed", role: "admin")
    assert_match(/Alice now holds Sir/, act(admin, "achadmin title grant alice sir"))
    assert_match(/Alice holds Sir already/, act(admin, "achadmin title grant alice sir"))
    act(a, "title equip sir")
    assert_match(/Sir is permanent: it is only taken back with force/, act(admin, "achadmin title revoke alice sir"))
    assert_includes titles(a), "sir"
    assert_match(/Sir is taken from Alice/, act(admin, "achadmin title force alice sir"))
    assert_equal [[], "Alice", nil], [titles(a), @as.decorated_name(a), adoc(a)["title"]]
    assert_match(/doesn't hold Sir/, act(admin, "achadmin title revoke alice sir"))
    ev = @as.audit_log(10).map { |e| [e["event"], e["by"], e["title"]] }
    assert_includes ev, ["title_granted", "c:#{admin.id}", "sir"]
    assert_includes ev, ["title_revoked", "c:#{admin.id}", "sir"]
    # someone who is away
    leave!(a)
    assert_match(/Alice now holds Shadow King/, act(admin, "achadmin title grant alice shadow king"))
    a = back!("Alice", "sanctum:hall")
    assert_includes titles(a), "shadow_king"
    assert_match(/Nothing is on record for anyone called nobody/, act(admin, "achadmin title grant nobody sir"))
    refused(/That is for staff/) { @as.revoke_title!(a, a, "shadow_king") }
  end
end
