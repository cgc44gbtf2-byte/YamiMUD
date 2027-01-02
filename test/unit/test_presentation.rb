# frozen_string_literal: true

require "test_helper"
require_relative "../combat_support"

# The presentation layer (1.0.0): formatting, themes, preferences, prompts,
# message templates, help, combat message modes and HTML previews.
class TestPresentation < Minitest::Test
  include YamiMUD
  include TestSupport
  include CombatSupport

  P = YamiMUD::Presentation

  def style(**o)
    P::Style.new(**{ theme: P::Theme::DEFAULT, width: 60, unicode: true, screen_reader: false, detail: "standard", page: 0 }.merge(o))
  end

  def fmt(**o) = P::Format.new(style(**o))
  def vis(s) = ANSI.visible_length(s)

  # -- formatting -------------------------------------------------------------------------------

  def test_headers_fill_the_width_in_every_character_set
    [true, false].each do |u|
      f = fmt(unicode: u)
      h = f.header("Inventory", "3 items")
      assert_equal 60, vis(h), "a header is exactly the viewer's width"
      assert_includes ANSI.strip(h), u ? "─" : "-"
      refute_includes ANSI.strip(h), "─" unless u
    end
    assert_equal "Inventory: 3 items", fmt(screen_reader: true).header("Inventory", "3 items"), "screen readers: words, no frame"
  end

  def test_tables_align_by_visible_width_and_wrap_the_last_column
    f = fmt
    t = f.table([["{bred}red{x}", "1"], ["plain", "22"]], headers: %w[Name N], align: %i[l r])
    lines = t.split("\n").map { |l| ANSI.strip(l) }
    assert_equal ["  Name    N", "  red     1", "  plain  22"], lines, "colour tags never shift a column"
    long = f.table([["entry", "word " * 30]])
    rows = long.split("\n")
    assert_operator rows.size, :>, 1, "a long last column wraps"
    rows.each { |r| assert_operator vis(r), :<=, 60 }
    assert(rows.drop(1).all? { |r| ANSI.strip(r).start_with?(" " * 9) }, "continuations sit under their column")
    sr = fmt(screen_reader: true).table([["lantern", "1"]], headers: %w[Item Weight])
    assert_equal "Item: lantern, Weight: 1", sr
    ruled = P::Format.plain.table([%w[a b]], headers: %w[x y], indent: 0, rule: true)
    assert_equal "x  y\n-  -\na  b", ANSI.strip(ruled)
  end

  def test_views_table_is_the_shared_table
    assert_equal "Name  N\n----  --\nab    12", Commands::Views.table([%w[ab 12]], %w[Name N]), "the table every older screen uses"
  end

  def test_bars_lines_wrapping_truncation_and_pages
    f = fmt
    assert_match(/█+░+ 42\/60/, ANSI.strip(f.bar(42, 60)))
    assert_match(/#+-+ 42\/60/, ANSI.strip(fmt(unicode: false).bar(42, 60)))
    assert_equal "Health 42 of 60 (70%)", fmt(screen_reader: true).bar(42, 60, label: "Health")
    assert_includes f.bar(5, 60), P::Theme::DEFAULT["bad"], "a low bar is in the bad colour"
    assert_equal "a\n\nb", f.lines(nil, "", "a", "", "", nil, "b", ""), "one blank line, none at the ends"
    w = f.wrap("{bold}#{'word ' * 40}{x}", 20)
    assert(w.split("\n").all? { |l| vis(l) <= 20 })
    assert_equal 10, vis(f.truncate("{red}abcdefghijklmnop{x}", 10))
    assert_equal 3, fmt(page: 10).pages((1..25).map(&:to_s).join("\n")).size
    assert_equal "Done: Saved.", fmt(screen_reader: true).success("Saved.")
  end

  # -- themes, preferences, prompts, messages -------------------------------------------------------

  def test_themes_are_checked_and_plain_has_no_colour
    assert(P::Theme::BUILTIN["plain"].slice(*P::Theme::ROLES.keys).values.all?(&:empty?), "no colour in any role")
    assert_equal P::Theme::ROLES.keys.sort, P::Theme::DEFAULT.keys.sort, "the default theme colours every role"
    assert_raises(ValidationError) { P::Theme.check!({ "nope" => "{red}" }) }
    assert_raises(ValidationError) { P::Theme.check!({ "heading" => "{send:quit}" }) }
    assert_raises(ValidationError) { P::Theme.check!({ "heading" => "red" }) }
    assert_equal({ "heading" => "{#ff8800}{bold}" }, P::Theme.check!({ heading: "{#ff8800}{bold}" }))
  end

  def test_preferences_persist_validate_and_reset
    boot
    a = char
    assert_equal "standard", P::Prefs.get(@engine, a, "combat")
    P::Prefs.set(@engine, a, "combat", "COMPACT")
    P::Prefs.set(@engine, a, "width", "100")
    assert_equal({ "combat" => "compact", "width" => "100" }, a.setting("prefs"))
    %w[width:20 width:abc combat:loud theme:nosuch page:5 brief:maybe].each do |pv|
      k, v = pv.split(":")
      assert_raises(ValidationError, pv) { P::Prefs.set(@engine, a, k, v) }
    end
    P::Prefs.set(@engine, a, "combat", "standard")
    assert_equal({ "width" => "100" }, a.setting("prefs"), "a default is not stored")
    copy = Character.from_h(JSON.parse(JSON.generate(a.to_h)))
    assert_equal "100", P::Prefs.get(@engine, copy, "width"), "saved with the character"
    st = @engine.presentation.style_for(a)
    assert_equal 100, st.width
  end

  def test_server_defaults_come_from_the_configuration
    boot(PACKS, { "presentation" => { "theme" => "muted", "combat" => "detailed" } })
    a = char
    assert_equal "detailed", P::Prefs.get(@engine, a, "combat")
    assert_equal P::Theme::BUILTIN["muted"]["heading"], @engine.presentation.style_for(a).theme["heading"]
  end

  def test_prompts_use_the_games_resources_and_skip_what_is_off
    boot
    a = char
    sess = Struct.new(:character).new(a)
    P::Prefs.set(@engine, a, "prompt", "classic")
    assert_equal "#{@rpg.prompt_for(a)}{x}> ", @engine.presentation.prompt(sess), "classic: the prompt before 1.0"
    P::Prefs.set(@engine, a, "prompt", "standard")
    plain = ANSI.strip(@engine.presentation.prompt(sess))
    first = @rpg.defs.resources.values.first
    assert_includes plain, first.abbrev.to_s, "the game's own resources"
    refute_includes plain, "[", "no combat section out of combat"
    P::Prefs.set(@engine, a, "prompt_custom", "%{res:#{first.id}}/%{max:#{first.id}} %{?combat}FIGHT%{/}%{?mount}M%{/}%{env}>")
    P::Prefs.set(@engine, a, "prompt", "custom")
    v = @rpg.resource_value(a, first.id).round
    assert_match(/\A#{v}\/\d+ > \z/, ANSI.strip(@engine.presentation.prompt(sess)))
    s = npc("arena:wolf")
    @c.engage(a, s)
    assert_includes ANSI.strip(@engine.presentation.prompt(sess)), "FIGHT"
    assert_raises(ValidationError) { P::Prompt.check!("%{mana}>") }
    assert_raises(ValidationError) { P::Prompt.check!("%{?combat}x>") }
    assert_raises(ValidationError) { P::Prompt.check!("x" * 301) }
  end

  def test_message_templates_follow_pack_then_studio_precedence
    pack("words", "message_template 'combat.critical', '*CRIT*'\nmessage_template 'prefs.set', '%{name}=%{value}'\n")
    boot(PACKS + %w[words])
    m = @engine.presentation.messages
    assert_equal ["*CRIT*", "pack words"], m.template("combat.critical")
    assert_equal "combat=compact", m.render("prefs.set", { name: "combat", value: "compact" })
    @world.geography.records["message_template"] = { "combat_critical" => { "text" => "!!" } } # (record ids: dots become underscores)
    @world.geography.records["presentation_theme"] = { "studio" => { "base" => "plain", "roles" => { "heading" => "{bmagenta}" } } }
    @engine.world_definitions_changed
    assert_equal ["!!", "studio"], m.template("combat.critical"), "the Studio's record wins"
    th = @engine.presentation.theme("studio")
    assert_equal ["{bmagenta}", ""], [th["heading"], th["good"]], "a record's theme: its roles over its base"
    assert_raises(ValidationError) { P::Messages.check!("{@nope}") }
    assert_raises(ValidationError) { P::Messages.check!("{send:quit}x{/send}") }
  end

  # -- help ---------------------------------------------------------------------------------------

  def test_help_index_categories_search_and_permissions
    boot
    h = @engine.presentation.help
    f = fmt(width: 80)
    index = ANSI.strip(h.page(f, "", "player"))
    assert_match(/^  .*\bCombat\b/, index, "(1.0.17) categories by name, in columns")
    refute_match(/administration/i, index, "players see no staff category")
    assert_match(/\bAdministration\b/, ANSI.strip(h.page(f, "", "admin")))
    assert_includes ANSI.strip(h.page(f, "newplayer", "player")), "── Getting started", "(1.0.19) the title as written"
    assert_includes ANSI.strip(h.page(f, "basics", "player")), "── Getting started", "aliases find topics"
    combat = ANSI.strip(h.page(f, "combat", "player"))
    assert_match(/Combat.*entries/, combat, "a category's page")
    assert_includes combat, "help command combat", "and the command of its name, pointed to"
    assert_match(/Usage\n\s+combat \[/, ANSI.strip(h.page(f, "command combat", "player")), "(1.0.19) headed Usage")
    assert_match(/── look.*Usage.*Examples.*Related/m, ANSI.strip(h.page(f, "l", "player")), "commands' pages from their metadata")
    search = ANSI.strip(h.page(f, "search map", "player"))
    assert_match(/Search: map/, search)
    assert_match(/\bmap\b/, search)
    refute_match(/^\s+shutdown\s/, ANSI.strip(h.page(f, "search shutdown", "player")), "search hides what a role may not use")
    assert_match(/^\s+shutdown\s/, ANSI.strip(h.page(f, "search shutdown", "owner")))
    assert_includes ANSI.strip(h.page(f, "qwxz", "player")), "No help found on 'qwxz'"
    compact = ANSI.strip(h.page(fmt(width: 80, detail: "compact"), "look", "player"))
    refute_includes compact, "Examples", "compact: no examples"
    sr = h.page(fmt(width: 80, screen_reader: true), "look", "player")
    refute_match(/[─━]/, sr)
  end

  # (1.0.35) Text broken in its source fits the reader's screen; lines
  # that ended early, or are indented, keep their own.
  def test_help_paragraphs_fit_the_screen
    boot
    f = fmt(width: 50)
    text = "A fight goes in rounds of two seconds. Everyone acts at once, and you\ndo one thing at a time.\n\n" \
           "First line.\nSecond line.\n\n- one thing that is long enough to reach the end of its line\n- another"
    out = ANSI.strip(@engine.presentation.help.body(f, text)).split("\n\n")
    assert_equal ["A fight goes in rounds of two seconds. Everyone", "acts at once, and you do one thing at a time."], out[0].split("\n")
    assert_equal "First line.\nSecond line.", out[1]
    assert_equal 1, out[2].lines.count { |l| l.start_with?("- another") }
  end

  # (1.0.17) Laid out like the handbook: short pages, links that say what
  # to type, never a link cut by wrapping.
  def test_help_pages_are_short_and_linked
    boot
    h = @engine.presentation.help
    f = fmt(width: 80)
    raw = h.page(f, "", "player")
    index = ANSI.strip(raw)
    assert_operator index.lines.size, :<=, 20, "the index fits a screen"
    assert_includes raw, "{send:help category combat}", "categories are links"
    assert_includes raw, "{send:help newplayer}"
    cats = h.categories.count { |id, _| h.in_category(id, "player").any? }
    assert_operator index.lines.count { |l| l.start_with?("  ") }, :<, cats, "in columns, not a line each"

    combat = h.page(f, "combat", "player")
    assert_includes combat, "{send:help command attack}", "commands are links"
    cmd_lines = ANSI.strip(combat)[/Commands\n(.*?)\n'help/m, 1].lines
    assert_operator cmd_lines.size, :<, h.in_category("combat", "player").count(&:command?), "commands in columns"
    assert_match(/Back: help\s+·\s+help topics\z/, ANSI.strip(combat))

    topics = ANSI.strip(h.page(f, "topics", "player"))
    all = h.visible("player").reject(&:command?)
    refute(all.any? { |e| topics.include?(e.summary.to_s) && !e.summary.to_s.empty? }, "the topics page lists categories, not every topic")
    assert_includes topics, "help topics all"
    every = ANSI.strip(h.page(f, "topics all", "player"))
    all.each { |e| assert_match(/\b#{Regexp.escape(h.label_of(e, "player"))}\b/, every, e.id) }
    one = ANSI.strip(h.page(f, "topics getting started", "player"))
    assert_match(/Getting Started topics/, one)
    assert_includes one, h.find("newplayer", "player").summary.to_s.split.first(4).join(" "), "with its summary"

    # every label is what to type: it finds the very topic it links to
    all.each { |e| assert_same e, h.find(h.label_of(e, "player"), "player"), "#{e.id}: '#{h.label_of(e, "player")}'" }
    low = all.find { |e| e.title.to_s.empty? || e.title.to_s == e.title.to_s.downcase }
    assert_match(/\A[A-Z]/, h.label_of(low, "player"), "a lowercase title, capitalized") if low

    # a page ends with the way back
    assert_match(/More: help \S.*·\s+help\z/, ANSI.strip(h.page(f, "look", "player")))

    # links survive wrapping and narrow screens; MXP gets whole tags
    [40, 60, 120].each do |w|
      %w[combat topics look].each do |q|
        out = h.page(fmt(width: w), q, "player")
        out.lines.each { |l| assert_equal l.scan("{send:").size, l.scan("{/send}").size, "#{w}/#{q}: #{l}" }
        mxp = ANSI.render(out, mode: :ansi, mxp: true)
        refute_includes ANSI.strip(mxp), "{send", "#{w}/#{q}"
        long = ANSI.strip(out).lines.map(&:chomp).max_by { |l| ANSI.visible_length(l) }
        assert_operator ANSI.visible_length(long), :<=, w, "#{w}/#{q}: #{long}"
      end
    end
    f2 = fmt(width: 30)
    assert_equal ["{send:help combat}Combat basics{/send}"], f2.words("{send:help combat}Combat basics{/send}"), "a link is one word"
    assert_equal %w[a b], f2.words("a b")

    sr = h.page(fmt(width: 80, screen_reader: true), "combat", "player")
    refute_match(/[─━·]/, sr)
    assert_match(/affects, aim, alias/, ANSI.strip(sr), "a screen reader hears one list")
  end

  # (1.0.36) A pack's `default: true` theme is what a player who chose none
  # sees; "classic" stays the engine's, and what a player chose stays.
  def test_a_pack_names_the_games_default_theme
    pack("ember", <<~RUBY)
      presentation_theme :cinder, base: :default, roles: { "heading" => "{#ff0000}" }
      presentation_theme :ember, base: :default, default: true, roles: { "heading" => "{#ffb060}{bold}" }
      presentation_theme :late, base: :default, roles: { "bad" => "{#010203}" }
    RUBY
    boot(PACKS + %w[ember])
    pres = @engine.presentation
    classic = P::Theme::BUILTIN["classic"]
    assert_equal pres.theme("ember"), pres.theme("default")
    assert_equal pres.theme("ember"), pres.theme_of(nil), "at the login screen too"
    assert_equal classic["heading"], pres.theme("classic")["heading"]
    assert_equal classic["heading"], pres.theme("late")["heading"], "a base of default is the engine's"
    c = char
    assert_equal pres.theme("ember"), pres.theme_of(c)
    P::Prefs.set(@engine, c, "theme", "classic")
    assert_equal classic["heading"], pres.theme_of(c)["heading"], "their own choice stays"
  end

  def test_packs_and_records_add_and_override_help
    pack("guide", <<~RUBY)
      help_category :lore, title: "Lore", order: 5, description: "The world's history."
      help_topic :founding, "The city was founded on a river.", category: :lore, summary: "How it began.",
        aliases: ["history"], related: ["look", "shutdown"], keywords: ["river"], examples: ["look"]
      help_topic :staffnotes, "Secret.", category: :administration, permission: :admin
      presentation_theme :ember, base: :muted, roles: { "heading" => "{#ffb060}{bold}" }
    RUBY
    boot(PACKS + %w[guide])
    h = @engine.presentation.help
    f = fmt(width: 80)
    page = ANSI.strip(h.page(f, "history", "player"))
    assert_includes page, "── Founding"
    assert_match(/Related:\s+look\n/, page, "related entries the reader can't see are left out")
    refute_match(/shutdown/, page)
    assert_match(/Categories\n  Lore\s/, ANSI.strip(h.page(f, "", "player")), "a pack's category, first by order")
    assert_includes ANSI.strip(h.page(f, "search river", "player")), "Founding", "(1.0.17: by its title)"
    assert_includes ANSI.strip(h.page(f, "staffnotes", "player")), "No help found", "hidden from players"
    assert_includes ANSI.strip(h.page(f, "staffnotes", "admin")), "Secret."
    ember = @engine.presentation.theme("ember")
    assert_equal ["{#ffb060}{bold}", P::Theme::BUILTIN["muted"]["good"]], [ember["heading"], ember["good"]], "a pack's theme over its base"
    assert_includes @engine.presentation.theme_names, "ember"
    assert_raises(ValidationError) { P.check_record("help_topic", { "title" => "x" }) }
    assert_raises(ValidationError) { P.check_record("help_topic", { "text" => "x", "permission" => "god" }) }
  end

  # -- combat messages ------------------------------------------------------------------------------

  def raw_listener(c)
    raw = []
    c.define_singleton_method(:send_text) { |t| raw << t.to_s }
    raw
  end

  def strikes(modes)
    fixed(", pvp: true")
    a = char("Aria")
    b = char("Bo")
    w = char("Wen")
    modes.each { |who, m| P::Prefs.set(@engine, { a: a, b: b, w: w }[who], "combat", m) }
    logs = [a, b, w].map { |c| raw_listener(c) }
    wield(a, "armory:steel_sword")
    %i[strength speed reflexes].each { |x| set_stat(a, x, 40) }
    @c.engage(a, b)
    run_for(4)
    logs
  end

  def test_combat_lines_by_viewpoint_mode_and_role
    mine, theirs, others = strikes(a: "standard", b: "standard", w: "standard")
    t = P::Theme::DEFAULT
    hit = mine.find { |l| l.include?("Your ") }
    refute_nil hit, mine.inspect
    assert hit.start_with?(t["you_hit"]), "your attacks in your colour"
    # (1.0.12: the amount on a result line of its own, "  ↳ 5 slashing damage")
    assert_match(/↳ \d+ \w+ damage/, ANSI.strip(hit), "the amount, to the attacker")
    inc = theirs.find { |l| ANSI.strip(l).match?(/Aria's .* you/) }
    assert inc&.start_with?(t["hit_you"]), "incoming in its colour: #{theirs.inspect}"
    seen = others.find { |l| ANSI.strip(l).match?(/Aria's .* Bo/) }
    assert seen&.start_with?(t["others"]), "others' fights in theirs: #{others.inspect}"
    refute_match(/\(\d+\)|↳|\d+ \w+ damage/, ANSI.strip(seen), "onlookers learn no numbers")
  end

  def test_compact_and_detailed_combat_modes
    mine, theirs, others = strikes(a: "compact", b: "detailed", w: "compact")
    assert(mine.any? { |l| ANSI.strip(l).match?(/\A> Bo (-\d+|hit|miss|dodged|blocked|parried)/) }, mine.inspect)
    assert(others.any? { |l| ANSI.strip(l).match?(/\AAria > Bo: /) }, others.inspect)
    # (1.0.12: the detailed note on the result line, under the sentence)
    assert(theirs.any? { |l| ANSI.strip(l).match?(/Aria's .* your?\b.*\[defence \d+%/m) }, "detailed: the defender's chance: #{theirs.inspect}")
  end

  def test_players_themes_colour_their_own_combat_lines
    fixed(", pvp: true")
    a = char("Aria")
    b = char("Bo")
    P::Prefs.set(@engine, a, "theme", "plain")
    raw = raw_listener(a)
    wield(a, "armory:steel_sword")
    @c.engage(a, b)
    run_for(4)
    hit = raw.find { |l| l.include?("Your ") }
    assert_equal ANSI.strip(hit), hit.gsub(/\{x\}/, ""), "the plain theme adds no colour"
  end

  # Mounted, with a pet: the rider hears the mount's fight by its name, in
  # their companion and incoming colours, with the amounts; watching their
  # pet fight, the same; onlookers learn no numbers, even in compact form;
  # the prompt follows the fight the mount is in.
  def test_companions_and_mounts_in_combat_by_side
    boot(%w[example worldkit rpg resources equipment combat appearance vehicles economy companions], { "combat" => {} })
    r = char("Rowan")
    w = char("Wen")
    P::Prefs.set(@engine, w, "combat", "compact")
    cs = @engine.companions
    horse = cs.grant!(r, "warhorse", room: room)
    cs.change_bond(horse, 20, :test, quiet: true)
    cs.refresh(horse)
    @engine.vehicles.prepare(horse)
    lucky = Object.new
    lucky.define_singleton_method(:rand) { |*| 0.0 }
    @engine.vehicles.rng = lucky # (the mount lets its rider up: this test is about the messages, not the roll)
    @engine.vehicles.board(r, horse, silent: true)
    resolved = lambda do |c|
      out = []
      app = @engine.appearance
      c.define_singleton_method(:send_text) { |t| out << app.resolve(t.to_s, self) } # (names as each reader knows them)
      out
    end
    rl = resolved.(r)
    wl = resolved.(w)
    wolf = npc("arena:wolf")
    @c.engage(horse, wolf)
    sess = Struct.new(:character).new(r)
    P::Prefs.set(@engine, r, "prompt", "detailed")
    assert_includes ANSI.strip(@engine.presentation.prompt(sess)), "[fighting a grey wolf", "the prompt follows the mount's fight"
    run_for(10)
    t = @engine.presentation.theme("default") # (the game's theme)
    plain = rl.map { |l| ANSI.strip(l) }
    ours = rl.select { |l| ANSI.strip(l).sub(/\A[◦o] /, "").start_with?("A black warhorse's") } # (1.0.12: marked as your companion's)
    refute_empty ours, plain.inspect
    assert(ours.all? { |l| l.start_with?(t["companion"]) }, "the mount's attacks in the companion colour")
    hurt = rl.select { |l| ANSI.strip(l).match?(/grey wolf's \w+ (?!misses).* black warhorse's/) }
    refute_empty hurt, plain.inspect
    assert(hurt.all? { |l| l.start_with?(t["hit_you"]) && ANSI.strip(l).match?(/↳ \d+/) }, "attacks on the mount: incoming colour, with the amount")
    refute(plain.any? { |l| l.match?(/\byou\b|\byour\b/i) }, "never 'you' for what happens to the horse: #{plain.inspect}")
    rl.clear
    pet = cs.grant!(r, "wolf_pup", room: room)
    cs.change_bond(pet, 40, :test, quiet: true)
    cs.rng = Object.new.tap { |d| d.define_singleton_method(:rand) { |*| 0.1 } } # (obedience holds: this test is about the words)
    cs.set_mode!(r, pet, "aggressive")
    @c.engage(pet, wolf)
    run_for(10)
    cub = rl.select { |l| ANSI.strip(l).sub(/\A\n?\s*[◦o] /, "").start_with?("A wolf cub's") && ANSI.strip(l).match?(/↳ \d+/) }
    refute_empty cub, rl.map { |l| ANSI.strip(l) }.inspect
    assert(cub.all? { |l| l.sub(/\A\n?\s*/, "").start_with?(t["companion"]) && ANSI.strip(l).match?(/↳ \d+/) }, "the pet's attacks, watched by its owner: companion colour, amounts")
    compact = wl.map { |l| ANSI.strip(l) }.grep(/ > /)
    refute_empty compact
    refute(compact.any? { |l| l.match?(/-\d/) }, "onlookers learn no numbers: #{compact.inspect}")
  end

  # A living mount that is not a companion (a tamed griffin) is told of by
  # name too, injuries and bleeding included; detailed notes don't repeat
  # the body part the sentence names.
  def test_a_griffin_rider_hears_the_griffin_by_name
    boot(%w[example worldkit rpg resources equipment combat appearance vehicles economy companions], { "combat" => {} })
    r = char("Isa")
    P::Prefs.set(@engine, r, "combat", "detailed")
    vs = @engine.vehicles
    grif = @world.spawn("motorpool:griffin", into: room)
    vs.set_owner(grif, r, force: true)
    vs.prepare(grif)
    vs.send(:adjust_mount, grif, "trust", 100)
    20.times { break if vs.vehicle_of(r); begin; vs.board(r, grif, silent: true); rescue ValidationError; end }
    assert_equal grif, vs.vehicle_of(r)
    out = []
    app = @engine.appearance
    r.define_singleton_method(:send_text) { |t| out << ANSI.strip(app.resolve(t.to_s, self)) }
    golem = npc("companions:iron_golem")
    %i[strength speed reflexes].each { |x| set_stat(golem, x, 60) }
    @c.engage(grif, golem)
    run_for(20)
    lines = out.reject { |l| l.start_with?("You are thrown") }
    assert(lines.any? { |l| l.sub(/\A[◦o] /, "").start_with?("A griffin's") && l.match?(/↳ \d+/) }, lines.inspect) # (1.0.12: ◦, your companion's)
    refute(lines.any? { |l| l.match?(/\byou\b|\byour\b/i) }, "the griffin is named, never 'you': #{lines.inspect}")
    out.clear
    bleeding = @c.defs.all(:injury).values.find { |i| i["bleed"] } || @c.defs.injury("cut")
    @c.apply_injury(grif, bleeding, part: @c.parts_of(grif).keys.first)
    run_for(30)
    assert(out.any? { |l| l.match?(/\AA griffin suffers an? .+ to its /) }, "its injury, by name: #{out.inspect}")
    assert(out.include?("A griffin bleeds."), "its bleeding, by name") if bleeding["bleed"]
    refute(out.any? { |l| l.match?(/\AYou (suffer|bleed)/) }, "the rider is not wounded")
    notes = lines.grep(/\[hit \d+%/)
    refute_empty notes
    refute(notes.any? { |l| l[/\[(.*)\]/, 1].to_s.match?(/head|torso|legs|arms|body|back|hands|feet|neck/) }, "no repeated body part")
  end

  # prefs detail detailed: a person laid out (description, one coloured line
  # per perceived effect, equipment by slot in its effect's colour), from
  # the same perception as the prose; standard keeps the prose.
  def test_a_detailed_look_lays_out_effects_and_equipment
    boot(%w[example worldkit rpg resources equipment advancement combat appearance effects vehicles economy], { "combat" => {} })
    me = char("Ann")
    kn = char("Kel")
    g = @engine.gear
    sword = @world.spawn("armory:steel_sword", into: kn)
    g.equip(kn, sword, force: true)
    g.attach(kn, sword, @world.spawn("armory:ruby", into: kn))
    g.change_item(sword) { |d| d["enh"] = { "refinement" => 15, "ascension" => 1 } }
    app = @engine.appearance
    prose = ANSI.strip(app.describe(kn, me))
    refute_includes prose, "Equipment"
    P::Prefs.set(@engine, me, "detail", "detailed")
    raw = app.describe(kn, me)
    text = ANSI.strip(raw)
    assert_match(/\A── Kel ─+\n/, text)
    fx = app.visible_effects(kn, me).map { |a, _| a }
    refute_empty fx
    flame = fx.find { |a| a.id == "ascendant_flame" }
    assert flame, fx.map(&:id).inspect
    line = raw.lines.find { |l| ANSI.strip(l).match?(/flames run along/i) }
    assert line&.start_with?("{#{app.colors_of(flame).last.first}}"), "each effect on its own line, in its colour: #{line.inspect}"
    assert_match(/Equipment\n\s+Primary hand\s+Steel sword/, text)
    assert_includes raw.lines.last, "{#{app.colors_of(flame).last.first}}", "the item in its strongest effect's colour"
    P::Prefs.set(@engine, me, "detail", "standard")
    assert_equal prose, ANSI.strip(app.describe(kn, me)), "back to prose: the cache knows the layout"
  end

  # -- previews -------------------------------------------------------------------------------------

  def test_html_previews_escape_text_and_keep_colour
    html = P::HTML.from_tags("{bred}<b>&{x} {#00ff00}ok{x} {c45}x{x}")
    assert_includes html, "&lt;b&gt;&amp;", "text is escaped"
    assert_includes html, "color:#ff0000"
    assert_includes html, "color:#00ff00"
    assert_includes html, "color:#00d7ff"
    refute_includes html, "\e"
  end

  StudioCtx = Struct.new(:role) do
    def can?(cap) = YamiMUD::Permissions.allowed?(role, cap)
    def require!(cap) = (raise YamiMUD::PermissionDenied, cap unless can?(cap))
  end

  def test_studio_previews_render_every_kind_as_a_client_would
    boot(PACKS, { "studio" => { "enabled" => true, "port" => 0 } })
    api = @engine.studio.api
    b = StudioCtx.new("builder")
    d = api.presentation_defs(b, {})
    refute d["can_edit"], "builders read; admins edit"
    assert(d["help"].any? { |e| e["id"] == "look" && e["kind"] == "command" && e["source"] == "command" })
    assert_equal P::Messages::DEFAULTS["combat.critical"], d["messages"]["combat.critical"]["text"]
    opts = { "width" => 60, "charset" => "ascii", "theme" => "high_contrast" }
    r = api.presentation_preview(b, opts.merge("kind" => "help", "query" => "combat"))
    assert_match(/\A-- Combat -+ \d+ entries\n/, r["plain"])
    assert_includes r["html"], "<span style=", "rendered colour"
    r = api.presentation_preview(b, opts.merge("kind" => "entry", "record" => { "id" => "fishing", "text" => "Cast <b>.", "summary" => "Fish.", "examples" => ["fish"] }))
    assert_includes r["html"], "Cast &lt;b&gt;.", "escaped"
    assert_includes r["plain"], "-- Fishing"
    r = api.presentation_preview(b, opts.merge("kind" => "prompt", "template" => "%{resources} %{?combat}[%{target}]%{/}>"))
    assert_match(/\d+\/\d+.*wounded/, r["plain"])
    r = api.presentation_preview(b, opts.merge("kind" => "message", "id" => "combat.hit.you"))
    assert_equal "Your slash wounds Rook.", r["plain"]
    r = api.presentation_preview(b, opts.merge("kind" => "theme", "roles" => { "you_hit" => "{#123456}" }))
    assert_includes r["html"], "color:#123456", "unsaved roles preview"
    r = api.presentation_preview(b, opts.merge("kind" => "command", "command" => "commands combat", "screenreader" => true))
    assert_match(/\ACommands: \d+ available/, r["plain"])
    # (1.0.0) monochrome previews as players get it: no colour, even from
    # roles or text that name colours; weight still shows. So does a theme
    # given colour none while it is being edited.
    [{ "theme" => "monochrome" }, { "theme" => "classic", "style" => { "colour" => "none" } }].each do |t|
      %w[character item combat hud].each do |screen|
        r = api.presentation_preview(b, opts.merge(t).merge("kind" => "sample", "screen" => screen))
        refute_match(/color:|background:/, r["html"], "#{t.inspect} #{screen}: no colour in the preview")
        assert(r["segments"].none? { |_, css| css.to_s.match?(/color|background/) })
      end
      r = api.presentation_preview(b, opts.merge(t).merge("kind" => "text", "text" => "{red}HP{x} {#ff0000}rgb{x} {bold}strong{x}"))
      refute_match(/color:/, r["html"])
      assert_includes r["html"], "font-weight:bold"
    end
    r = api.presentation_preview(b, opts.merge("theme" => "classic", "kind" => "text", "text" => "{red}HP{x}"))
    assert_match(/color:/, r["html"], "other themes keep their colour")
    assert_raises(YamiMUD::Studio::BadRequest) { api.presentation_preview(b, opts.merge("kind" => "command", "command" => "quit")) }
    assert_raises(ValidationError) { api.presentation_preview(b, opts.merge("kind" => "theme", "roles" => { "you_hit" => "{send:x}" })) }
    assert_raises(YamiMUD::PermissionDenied) { api.presentation_defs(StudioCtx.new("player"), {}) }
  end

  def test_sample_screens_show_every_role
    f = fmt(width: 80)
    screen = P::Sample.screen(f)
    %w[you_hit hit_you companion critical heal defeat].each { |r| assert_includes screen, P::Theme::DEFAULT[r], r }
    boot
    assert_match(/\d+\/\d+.*>/, ANSI.strip(P::Sample.prompt(@engine, P::Prompt::PRESETS["standard"], f)))
  end
end
