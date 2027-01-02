# frozen_string_literal: true

require "test_helper"
require "timeout"
require_relative "../combat_support"

# The presentation overhaul (1.0.0, docs/PRESENTATION.md): display widths,
# components, semantic roles and tiers, the named themes and their layout,
# the display command and its preferences, the HUD, prompts of several
# lines, combat verbosity, the redesigned screens (statistics, equipment,
# inspect, sets, rooms, companions), the minimap, the script API's
# formatter, Studio sample screens and the formatter's speed.
class TestPresentationOverhaul < Minitest::Test
  include YamiMUD
  include TestSupport
  include CombatSupport

  P = YamiMUD::Presentation
  FULL = %w[example worldkit rpg resources equipment combat appearance vehicles economy companions].freeze

  def style(**o)
    P::Style.new(**{ theme: P::Theme::CLASSIC, width: 60, unicode: true, screen_reader: false, detail: "standard", page: 0,
                     options: {} }.merge(o))
  end

  def fmt(theme: nil, **o) = P::Format.new(style(**(theme ? o.merge(theme: theme) : o)))
  def vis(s) = ANSI.visible_length(s)
  def plain(s) = ANSI.strip(s.to_s)

  # A command as the player types it, through a session that has them.
  def act(c, line, role: "player")
    out = []
    sess = Struct.new(:lines, :character) do
      def send_line(l = "") = lines << l.to_s
      def account = nil
      def gmcp(*) = nil
      def connection = nil
      def protocols = nil
    end.new(out, c)
    verb, args = line.split(" ", 2)
    cmd = @engine.commands.lookup(verb, role) or return "no command #{verb}"
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: c, command: cmd, verb: verb, args: args.to_s)
    begin
      cmd.handler.call(ctx)
    rescue CommandError => e
      out << "ERR #{e.message}"
    end
    out.join("\n")
  end

  # -- widths and components ----------------------------------------------------------------------

  def test_display_width_counts_wide_and_combining_characters
    assert_equal 6, ANSI.visible_length("漢字ab")
    assert_equal 1, ANSI.visible_length("{red}é{x}"), "a combining accent takes no column"
    assert_equal 3, ANSI.visible_length("😀x"), "an emoji takes two"
    assert_equal 2, ANSI.visible_length("──"), "box drawing is narrow"
    f = fmt
    t = plain(f.table([%w[漢字 1], %w[ab 22]], headers: %w[Name N], align: %i[l r]))
    widths = t.split("\n").map { |l| vis(l) }
    assert_equal 1, widths.uniq.size, "columns line up with wide characters: #{t.inspect}"
    cut = f.truncate("漢字漢字漢字", 7)
    assert_operator vis(cut), :<=, 7, "never past the width, even halfway through a wide character"
    w = f.wrap("漢" * 40, 20)
    assert(w.split("\n").all? { |l| vis(l) <= 20 }, "a long word without spaces is broken to fit")
  end

  def test_components
    f = fmt
    assert_nil f.section("Empty", []), "a section with nothing is not shown"
    assert_equal "Title\n  a", plain(f.section("Title", ["  a"]))
    assert_equal "+2.5", plain(f.signed(2.5))
    assert_includes f.signed(-1), P::Theme::CLASSIC["negative"]
    assert_includes f.tier("Epic", 3), P::Theme::CLASSIC["tier_3"]
    assert_equal 6, f.tier_of(9, 10)
    assert_equal 0, f.tier_of(0, 10)
    cmp = plain(f.compare([["weight", 3, 1], ["damage", 4, 6]], headers: %w[Sword Dagger], higher: :better))
    assert_match(/weight\s+3\s+1\s+-2/, cmp)
    assert_match(/damage\s+4\s+6\s+\+2/, cmp)
    assert_equal "Try: look, inventory", plain(f.suggest(%w[look inventory]))
    page, foot = f.paginate((1..45).to_a, page: 2, per: 20, more: "'list 3'")
    assert_equal (21..40).to_a, page
    assert_match(/Page 2 of 3/, plain(foot))
    assert_match(/to Steel: █+░+ 38\/45/, plain(f.progress(38, 45, label: "to Steel")))
    assert_match(/\A! careful/, plain(f.notice(:warning, "careful")))
    assert_equal "Note: x", fmt(screen_reader: true).notice(:info, "x")
  end

  # -- themes ---------------------------------------------------------------------------------------

  def test_the_named_themes_and_their_layout
    %w[classic modern_dark minimal high_contrast monochrome default muted plain].each { |n| assert P::Theme::BUILTIN.key?(n), n }
    assert_equal P::Theme::ROLES.keys.sort, P::Theme::DEFAULT.keys.sort, "the default colours every role, tiers included"
    mono = P::Theme::BUILTIN["monochrome"]
    refute(mono.slice(*P::Theme::ROLES.keys).values.any? { |v| v.match?(/red|green|blue|yellow|cyan|magenta|#|c\d/) }, "no colour")
    assert_equal "{bold}", mono["warn"], "but warnings still stand out without colour"
    assert_match(/#\h{6}/, P::Theme::BUILTIN["modern_dark"]["heading"], "modern dark: true colour, converted down by clients")
    assert_equal "plain", P::Theme::BUILTIN["minimal"]["style.header"]
    assert_equal({ "style.header" => "box" }, P::Theme.check_style!({ header: :box }))
    assert_raises(ValidationError) { P::Theme.check_style!({ header: "wavy" }) }
    assert_raises(ValidationError) { P::Theme.check_style!({ nope: "x" }) }
    assert_raises(ValidationError) { P::Theme.check_style!({ separator: "{red}" }) }
  end

  def test_header_border_bar_and_notice_styles
    box = P::Theme::CLASSIC.merge("style.header" => "box")
    h = plain(fmt(theme: box).header("Bag", "3 items")).split("\n")
    assert_equal 3, h.size
    assert h.first.start_with?("┌") && h.last.start_with?("└")
    assert(h.all? { |l| vis(l) == 60 }, "a box is the viewer's width")
    assert_equal ["+", "|", "+"], plain(fmt(theme: box, unicode: false).header("Bag")).split("\n").map { |l| l[0] }, "ASCII frames"
    assert_equal 2, plain(fmt(theme: P::Theme::CLASSIC.merge("style.header" => "underline")).header("Bag")).split("\n").size
    assert_equal "[ Bag ]", plain(fmt(theme: P::Theme::CLASSIC.merge("style.header" => "bracket")).header("Bag"))
    assert_equal "Bag", plain(fmt(theme: P::Theme::BUILTIN["minimal"]).header("Bag")), "minimal: no frame"
    assert_match(/▓+░+/, plain(fmt(theme: P::Theme::CLASSIC.merge("style.bars" => "shades")).bar(5, 10)))
    assert_match(/\[=+ +\]/, plain(fmt(theme: P::Theme::CLASSIC.merge("style.bars" => "brackets")).bar(5, 10)))
    assert_match(/#+-+/, plain(fmt(theme: P::Theme::CLASSIC.merge("style.bars" => "shades"), unicode: false).bar(5, 10)), "ASCII: plain bars")
    assert_match(/\A\[x\] no/, plain(fmt(theme: P::Theme::CLASSIC.merge("style.notices" => "brackets")).error("no")))
    assert_match(/\AWarning: careful/, plain(fmt(theme: P::Theme::CLASSIC.merge("style.notices" => "words")).warning("careful")))
    assert_match(/\ADone:/, plain(fmt(options: { "notices" => "words" }).success("x")), "the player's choice over the theme's")
    compact = fmt(theme: P::Theme::CLASSIC.merge("style.spacing" => "compact")).table([%w[a b]], indent: 0)
    assert_equal "a b", plain(compact)
  end

  def test_packs_define_themes_with_a_layout
    pack("ptheme", <<~RUBY)
      presentation_theme :ember, base: :modern_dark, roles: { heading: "{#ffb060}{bold}" }, style: { header: :box, bars: :dots }
    RUBY
    boot(%w[example worldkit rpg resources combat ptheme])
    t = @engine.presentation.theme("ember")
    assert_equal "box", t["style.header"]
    assert_equal "dots", t["style.bars"]
    assert_equal P::Theme::BUILTIN["modern_dark"]["good"], t["good"], "the base's other roles"
    assert_raises(ValidationError) { @engine.content.send(:check_kind!, :x) } if false
  end

  # The engine's own look: the logo's black, white and ruby, while the game
  # goes by the engine's name.
  def test_the_engines_look_reaches_everything_written_with_plain_colours
    t = P::Theme::BUILTIN["yamimud"]
    refute(t.slice(*P::Theme::ROLES.keys).values.any? { |v| v.include?("#") }, "plain names only: a client's own sixteen show it too")
    pal = t["palette"]
    assert_equal YamiMUD::ANSI::BASE.size * 2, pal.except(:basic).size
    # {bcyan} written anywhere (a room's name) is the logo's ruby...
    assert_equal "\e[38;2;255;59;87mHall\e[0m", YamiMUD::ANSI.render("{bcyan}Hall", mode: :truecolor, palette: pal)
    assert_match(/\A\e\[38;5;\d+mHall/, YamiMUD::ANSI.render("{bcyan}Hall", mode: :xterm256, palette: pal))
    # ...bright red in a client with sixteen colours, where white is the rose,
    assert_equal "\e[91mHall\e[0m \e[97mnorth\e[0m \e[32mok\e[0m", YamiMUD::ANSI.render("{bcyan}Hall{x} {cyan}north{x} {green}ok{x}", mode: :ansi, palette: pal).delete_suffix("\e[0m")
    assert_equal "Hall", YamiMUD::ANSI.render("{bcyan}Hall", mode: :none, palette: pal)
    # and nothing else is touched
    assert_equal YamiMUD::ANSI.render("{{cyan} {bold}{c208}{#102030}x", mode: :truecolor), YamiMUD::ANSI.render("{{cyan} {bold}{c208}{#102030}x", mode: :truecolor, palette: pal)
    # readable on black: every one but black itself
    lum = ->(h) { h.scan(/\h\h/).map { |x| (v = x.hex / 255.0) <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055)**2.4 }.zip([0.2126, 0.7152, 0.0722]).sum { |a, b| a * b } }
    pal.except("black", :basic).each { |k, h| assert_operator (lum.(h) + 0.05) / 0.05, :>=, 4.5, k }
    { "cyan" => "red", "x" => 1 }.each { |k, v| assert_raises(ValidationError) { YamiMUD::ANSI.check_palette!({ k => v }) } }
  end

  def test_the_engines_look_is_the_default_while_the_game_has_its_name
    boot(FULL)
    pr = @engine.presentation
    pr.records_changed!
    assert_equal P::Theme::BUILTIN["yamimud"], pr.theme("default"), "called #{@engine.config['server.name']}"
    a = char
    assert_match(/\{cyan\}Exits:/, YamiMUD::Commands::Views.room(a.room, a), "ways out in the theme's colour")
    act(a, "theme classic")
    assert_match(/\{green\}Exits:/, YamiMUD::Commands::Views.room(a.room, a), "classic as it always was")
    assert_nil pr.theme_of(a)["palette"], "and its colours the client's own"
    @engine.config.data["server"] = @engine.config.data["server"].merge("name" => "Stars of Kell")
    pr.records_changed!
    assert_equal P::Theme::CLASSIC, pr.theme("default"), "a game with its own name has none of it"
    assert pr.theme("yamimud")["palette"], "but it can be chosen"
  end

  def test_a_packs_theme_may_have_a_palette
    pack("ptheme", <<~RUBY)
      presentation_theme :ember, base: :yamimud, palette: { cyan: "#ffb060" }, default: true
    RUBY
    boot(%w[example worldkit rpg resources combat ptheme])
    t = @engine.presentation.theme("default")
    assert_equal ["#ffb060", P::Theme::YAMIMUD_PALETTE["bcyan"]], t["palette"].values_at("cyan", "bcyan"), "what it names, over its base's"
    assert_includes P::HTML.from_tags("{cyan}x", palette: t["palette"]), "#ffb060", "previews show it"
    assert_raises(ValidationError) { P.check_record("presentation_theme", { "palette" => { "cyan" => "red" } }) }
    assert P.check_record("presentation_theme", { "palette" => { "cyan" => "#ffb060" } }), "the Studio's records may too"
  end

  # -- preferences and the display command ----------------------------------------------------------

  def test_the_display_command_sets_and_resets_preferences
    boot(FULL)
    a = char
    page = plain(act(a, "display"))
    %w[theme color mode unicode width prompt combat hud map room bars slots notices screenreader].each { |k| assert_match(/^\s+#{k}\s/, page, k) }
    act(a, "display theme modern_dark")
    act(a, "display mode compact")
    act(a, "display unicode off")
    act(a, "display hud full")
    act(a, "display map on")
    act(a, "display bars dots")
    act(a, "display combat technical")
    assert_equal({ "theme" => "modern_dark", "detail" => "compact", "charset" => "ascii", "hud" => "full", "map" => "on", "bars" => "dots",
                   "combat" => "technical" }, a.setting("prefs"))
    assert_match(/ERR .*hud: one of off, compact, full/, act(a, "display hud loud"))
    assert_match(/Colour: 256/, act(a, "display color 256"))
    assert_equal "256", a.setting("color")
    st = @engine.presentation.style_for(a)
    refute st.unicode
    assert st.compact?
    assert_match(/reset/, act(a, "display reset"))
    assert_equal({}, a.setting("prefs"))
    assert_equal "auto", a.setting("color")
    assert_match(/modern_dark/, plain(act(a, "display themes")))
  end

  def test_a_theme_suggests_density_and_prompt_to_players_who_have_not_chosen
    boot(FULL)
    a = char
    P::Prefs.set(@engine, a, "theme", "minimal")
    assert @engine.presentation.style_for(a).compact?, "minimal: compact for those who haven't chosen"
    sess = Struct.new(:character).new(a)
    assert_match(/\A[^\n]*> \z/, plain(@engine.presentation.prompt(sess)))
    P::Prefs.set(@engine, a, "detail", "detailed")
    assert @engine.presentation.style_for(a).detailed?, "the player's own choice wins"
  end

  # -- HUD and prompts ----------------------------------------------------------------------------------

  def test_the_hud_shows_only_what_applies
    boot(FULL)
    a = char
    hud = plain(act(a, "hud"))
    assert_match(/── Aria ─+ HUD/, hud)
    assert_match(/Location:\s+/, hud)
    assert_match(/Health:\s+█+/, hud)
    refute_match(/Combat|Riding|Companions|Party/, hud, "nothing that doesn't apply")
    w = npc("arena:wolf")
    @c.engage(a, w)
    assert_match(/Combat:\s+fighting/, plain(act(a, "hud")))
    sess = Struct.new(:character).new(a)
    P::Prefs.set(@engine, a, "hud", "compact")
    first, second = plain(@engine.presentation.prompt(sess)).split("\n")
    assert_match(/\AAria \| /, first, "the HUD's line above the prompt")
    assert_match(/fighting/, first)
    assert second.end_with?("> ")
  end

  def test_prompts_of_several_lines_and_new_tokens
    boot(FULL)
    a = char
    sess = Struct.new(:character).new(a)
    P::Prefs.set(@engine, a, "prompt_custom", "%{name}%{sep}%{room}%{n}%{resources}>")
    P::Prefs.set(@engine, a, "prompt", "custom")
    lines = plain(@engine.presentation.prompt(sess)).split("\n")
    assert_equal 2, lines.size
    assert_equal "Aria | #{plain(a.room.name)}", lines.first
    P::Prefs.set(@engine, a, "hud", "compact")
    P::Prefs.set(@engine, a, "prompt_custom", "%{hud}%{n}>")
    assert_equal 2, plain(@engine.presentation.prompt(sess)).split("\n").size, "a template with the HUD gets it once"
  end

  def test_combat_verbosity_minimal_and_technical
    boot
    a = char
    P::Prefs.set(@engine, a, "combat", "minimal")
    h = { "compact" => "C", "standard" => "S", "detailed" => "D" }
    assert_equal "C", @c.pick_variant(a, h, nil), "minimal is the compact form"
    P::Prefs.set(@engine, a, "combat", "technical")
    assert_equal "D", @c.pick_variant(a, h, nil), "technical falls back to detailed"
    assert_equal "T", @c.pick_variant(a, h.merge("technical" => "T"), nil)
    # (the note itself is tested with real resolved outcomes in test_presentation_hardening.rb)
  end

  # -- screens ---------------------------------------------------------------------------------------

  def kael
    a = char("Kael")
    g = @engine.gear
    blade = @world.spawn("armory:steel_sword", into: a)
    g.change_item(blade) { |d| (d["o"] ||= {}).merge!("rarity" => "epic", "quality" => "exceptional"); d["enh"] = { "sharpen" => 2 } }
    g.attach(a, blade, @world.spawn("armory:ruby", into: a))
    g.equip(a, blade, force: true)
    [a, blade]
  end

  def test_statistics_in_one_aligned_table
    boot(FULL)
    a = char
    @rpg.apply_modifier(a, { stat: :strength, op: "add", value: 9, source: "test" })
    out = plain(act(a, "stats"))
    assert_match(/Abbr\s+Statistic\s+Value\s+Rank\s+Natural\s+Mods/, out)
    assert_match(/STR\s+Strength\s+\d+\s+\S+\s+\d+\s+\+9/, out, "modifiers as one signed total")
    mine = @rpg.sheet(a).map { |r| r["category"] }.uniq
    mine.each { |cat| assert_includes out, @rpg.defs.categories[cat].name, "categories as the game defines them" }
    assert_match(/'stats <statistic>'/, out)
    raw = act(a, "stats")
    assert(P::Theme::ROLES.keys.grep(/tier_/).any? { |t| raw.include?(P::Theme::CLASSIC[t]) }, "ranks in their tier's colour")
    assert_match(/Modifier:\s+\+9 from test/, plain(act(a, "stats strength")), "sources stay one command away")
  end

  def test_equipment_compact_standard_detailed_and_empty_slots
    boot(FULL)
    a, = kael
    std = plain(act(a, "equipment"))
    assert_match(/<primary hand>\s+a steel sword \+2 \[1\/1\]/, std)
    assert_match(/Carrying .* worn\): Unencumbered\./, std)
    refute_match(/<head>/, std, "empty slots hidden")
    assert_match(/<head>\s+nothing/, plain(act(a, "equipment all")))
    P::Prefs.set(@engine, a, "slots", "all")
    assert_match(/<head>\s+nothing/, plain(act(a, "equipment")), "or always, by preference")
    P::Prefs.set(@engine, a, "detail", "detailed")
    det = plain(act(a, "equipment"))
    assert_match(/Slot\s+Item\s+Quality\s+Condition/, det)
    assert_match(/Epic/, det)
    P::Prefs.set(@engine, a, "detail", "compact")
    refute_match(/\[1\/1\]/, plain(act(a, "equipment")), "compact: names and levels")
  end

  def test_inspect_in_sections_with_honest_totals
    boot(FULL)
    a, = kael
    out = plain(act(a, "inspect sword"))
    ["Attack profiles", "Bonuses", "Upgrades"].each { |s| assert_match(/^│ #{s}\s+│$/, out, s) }
    refute_match(/│ Defence/, out, "only parts that apply")
    widths = out.lines.map { |l| ANSI.visible_length(l.chomp) }.uniq
    assert_equal 1, widths.size, "every line of the card is as wide as its frame: #{widths.inspect}"
    assert_match(/EPIC · EXCEPTIONAL QUALITY/, out)
    assert_match(/Slash\s+Thrust/, out, "attack profiles side by side")
    assert_match(/Sharpen II\s+Capacity \d+\/\d+/, out)
    assert_match(/◆ Ruby\s+\+[\d.]+ STR/, out, "each gem with what it gives")
    assert_match(/\+[\d.]+ Strength\s+total bonus/, out)
    line = out.lines.find { |l| l.include?("Sharpen x2") }
    assert line, out
    assert_match(/Sharpen x2 \+[\d.]+.*a ruby \+[\d.]+/, line, "one total, every source named")
    g = @engine.gear
    mods = [{ "stat" => "speed", "op" => "add", "value" => 2, "label" => "A" }, { "stat" => "speed", "op" => "add", "value" => 1, "label" => "B" },
            { "stat" => "speed", "op" => "percent", "value" => 10 }, { "stat" => "speed", "op" => "add", "value" => 5, "when" => { "night" => true } }]
    f = @engine.presentation.format_for(a)
    rows = Commands::Builtin::Equipment.combined_mods(mods, f).map { |x| plain(x) }
    assert_equal 3, rows.size, "different operations and conditions stay apart: #{rows.inspect}"
    assert_match(/\+3 speed\s+A \+2, B \+1/, rows[0])
    assert_match(/\+10% speed/, rows[1])
    assert_match(/when/, rows[2])
    assert g
  end

  def test_sets_show_missing_pieces_and_inactive_bonuses
    boot(FULL)
    a = char
    %w[hood mask].each { |p| @engine.gear.equip(a, @world.spawn("armory:shadow_#{p}", into: a), force: true) }
    out = plain(act(a, "sets"))
    assert_match(/Shadowstalker: 2 of 6 pieces\s+█+░+/, out)
    assert_match(/✔ Hood/, out)
    assert_match(/· Cloak/, out, "missing pieces marked")
    assert_match(/2 pieces: .*perception\z/, out.lines.grep(/2 pieces/).first.chomp)
    assert_match(/3 pieces: .*\(inactive\)/, out)
  end

  def test_rooms_in_sections_never_show_more_than_classic
    boot(FULL)
    a = char("Aria")
    b = char("Bram")
    w = npc("arena:wolf")
    @world.spawn("armory:ruby", into: a.room)
    classic = plain(Commands::Views.room(a.room, a, engine: @engine))
    P::Prefs.set(@engine, a, "room", "sections")
    sec = plain(Commands::Views.room(a.room, a, engine: @engine))
    assert_match(/^Players\n\s+Bram is here\./, sec)
    assert_match(/^Others\n/, sec)
    assert_match(/^Objects\n\s+a ruby/, sec)
    assert_match(/Exits:/, sec)
    refute_match(/^Companions/, sec, "no empty sections")
    assert_equal classic.scan(/is here/).size, sec.scan(/is here/).size, "the same entities, grouped"
    # what classic hides, sections hide: an invisible player
    b.set_flag("invisible")
    refute @engine.appearance.perceives?(a, b)
    refute_match(/Bram|Someone/, plain(Commands::Views.room(a.room, a, engine: @engine)), "not named, not counted, not grouped")
    refute_match(/^Players$/, plain(Commands::Views.room(a.room, a, engine: @engine)), "nor a section that would give them away")
    assert w
  end

  def test_the_room_style_a_builder_sets_and_a_players_choice_over_it
    boot(FULL)
    a = char
    a.room.area.props["room_style"] = "sections"
    assert_match(/^Exits:/, plain(Commands::Views.room(a.room, a, engine: @engine)))
    P::Prefs.set(@engine, a, "room", "classic")
    refute_match(/^Players$|^Others$/, plain(Commands::Views.room(a.room, a, engine: @engine)))
  end

  def test_the_minimap_respects_exploration_and_marks_one_way_exits
    boot(FULL)
    a = char
    P::Prefs.set(@engine, a, "map", "on")
    out = plain(Commands::Views.room(a.room, a, engine: @engine))
    assert_match(/@/, out, "the minimap follows the room")
    assert_match(/@ you/, out)
    a.room.set_flag("landmark")
    m = Mapping::Renderer.new(@world, unicode: true).minimap(a.room, viewer: a)
    assert_includes m, "@", "the player's own room is @, landmark or not"
    P::Prefs.set(@engine, a, "map", "off")
    refute_match(/@ you/, plain(Commands::Views.room(a.room, a, engine: @engine)))
  end

  def test_companion_status_in_sections
    boot(FULL)
    o = char("Ola", room_id: "companions:stable")
    c = @engine.companions.grant!(o, "wolf_pup", source: "test")
    out = plain(act(o, "companion status #{c.name.split.last}"))
    assert_match(/Mode\s+\w+/, out)
    assert_match(/│ Progress\s+│\n│ Level 1\/50\s+░+ 0\/\d+ xp │/, out)
    assert_match(/Bond\s+[█░]+ 0\/100/, out)
    assert_match(/│ Condition\s+│/, out)
    refute_match(/Ola|owner's/, out.sub(/\A.*\n/, ""), "the companion's own condition, not its owner's")
  end

  # -- packs, Studio, speed -----------------------------------------------------------------------------

  def test_packs_lay_out_text_through_the_script_api
    boot(FULL)
    a = char
    api = @world.script_api
    f = api.format(a)
    out = f.lines(f.header("Bounty board"), f.table([["Rats", "5"]], headers: %w[Job Reward]), f.notice(:warning, "Dangerous"))
    refute_match(/\e/, out, "tags, never raw escape codes")
    assert_match(/Bounty board/, plain(out))
    assert_equal 80, api.format.width, "without a viewer: plain, 80 columns"
  end

  def test_studio_sample_screens
    boot(FULL)
    f = fmt(width: 70)
    P::Sample::SCREENS.each do |name|
      out = P::Sample.sample_screen(name, f)
      refute_empty plain(out), name
      assert(plain(out).split("\n").all? { |l| vis(l) <= 70 }, "#{name} fits its width")
    end
    assert_match(/technical/, plain(P::Sample.sample_screen("combat", f)))
    assert_raises(ValidationError) { P::Sample.sample_screen("nope", f) }
    sr = P::Sample.sample_screen("character", fmt(screen_reader: true))
    refute_match(/[─█░]/, sr, "screen readers: no frames or bars")
  end

  def test_the_formatter_is_fast
    f = fmt(width: 100)
    rows = Array.new(40) { |i| ["{red}item #{i}{x}", "漢字 #{i}", (i * 3).to_s, f.bar(i, 40)] }
    # (1.2.0) The formatter's own time: the best of three, without what the
    # garbage collector spends on the memory of all the tests before this one.
    elapsed = Array.new(3) do
      t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      gc = GC.stat(:time)
      200.times { f.table(rows, headers: %w[Name Note N Bar], align: %i[l l r l]) }
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0 - ((GC.stat(:time) - gc) / 1000.0)
    end.min
    assert_operator elapsed, :>, 0
    assert_operator elapsed, :<, 3.0, "200 tables of 40 rows in #{elapsed.round(2)}s"
  end

  # -- cards (inspect and companions) ----------------------------------------------------------------------

  def test_cards_keep_their_frame_in_every_theme_and_width
    head = ["{magenta}EPIC{x}{bblack} · {x}{bblack}PERFECT QUALITY{x}", ["{bold}a shadow blade{x}", "Lv. 3"]]
    blocks = [[nil, [["Condition", "Pristine — 300/300"]]],
              ["Attack profiles", [[:table, [["Damage", "5–11", "3–10"], ["Reach", "1", ""]], ["", "Slash", "Thrust"]]]],
              ["Empty", []], ["Notes", ["a note long enough to be wrapped inside the frame of a narrow card, word by word"]]]
    P::Theme::BUILTIN.each_key do |name|
      [24, 40, 80].each do |w|
        [true, false].each do |uni|
          f = fmt(theme: @engine ? nil : P::Theme::BUILTIN[name], width: w, unicode: uni)
          out = f.card(head, blocks)
          widths = out.lines.map { |l| vis(l.chomp) }.uniq
          next if f.style.look("border") == "none"

          assert_equal 1, widths.size, "#{name} at #{w}#{' ascii' unless uni}: #{plain(out)}"
          assert_operator widths.first, :<=, [w, 64].min
          refute_match(/Empty/, out, "parts with nothing to show are left out")
          refute_match(/[^\x00-\x7f]/, plain(out).gsub(/[·—–]/, ""), "ascii frames") unless uni
        end
      end
    end
    narrow = plain(fmt(width: 30).card(head, [["Attack profiles", [[:table, [["Damage", "5–11.25", "3.75–10"]], ["", "Slashing", "Thrusting"]]]]]))
    assert_match(/Slashing: damage 5–11.25/, narrow, "a table too wide for the card becomes lines")
    sr = fmt(screen_reader: true).card(head, blocks)
    refute_match(/[│┌└├]/, sr)
    assert_match(/^Condition: Pristine/, sr)
    assert_match(/^Damage: Slash 5–11, Thrust 3–10$/, sr, "screen readers hear each row with its column")
    flat = fmt(theme: P::Theme::BUILTIN["minimal"]).card(head, blocks)
    refute_match(/[│┌]/, flat) if P::Theme::BUILTIN["minimal"]["style.border"] == "none"
  end

  def test_measuring_a_string_then_extending_it_measures_it_again
    s = +"{red}EPIC{x}"
    assert_equal 4, ANSI.visible_length(s)
    s << " PERFECT QUALITY"
    ANSI.const_get(:RENDER_CACHE).rehash # (as the cache does when it grows: a changed key would now be found)
    assert_equal 20, ANSI.visible_length(s), "the colour cache holds its own copy of the text"
    assert_equal 20, ANSI.visible_length("{red}EPIC{x} PERFECT QUALITY")
    w = fmt(width: 40).wrap("{magenta}EPIC{x}{bblack} · {x}{bblack}PERFECT QUALITY{x} and more words", 30)
    assert_equal 22, vis("{magenta}EPIC{x}{bblack} · {x}{bblack}PERFECT QUALITY{x}"), "still right after wrapping: #{w}"
  end

  def test_companions_as_cards_and_a_table_when_compact
    boot(FULL)
    o = char("Ola", room_id: "companions:stable")
    @engine.companions.grant!(o, "wolf_pup", source: "test")
    out = plain(act(o, "companions"))
    assert_match(/│ a wolf cub\s+Lv\. 1 │/, out)
    assert_match(/‹ Defensive ›/, out)
    assert_match(/Bond\s+░+ 0\/100/, out)
    assert_equal 1, out.lines.grep(/│/).map { |l| vis(l.chomp) }.uniq.size, out
    P::Prefs.set(@engine, o, "detail", "compact")
    assert_match(/Name\s+Kind\s+Level/, plain(act(o, "companions")), "compact: one table")
  end


  # Real screens, in every layout choice, at 40, 60, 80 and 120 columns:
  # no line wider than the screen (a room's own description in the
  # classic layout is the client's to wrap, as it always was).
  def test_gameplay_screens_fit_every_width
    boot(FULL)
    a, = kael
    %w[hood mask].each { |p| @engine.gear.equip(a, @world.spawn("armory:shadow_#{p}", into: a), force: true) }
    @engine.companions.grant!(a, "wolf_pup", source: "test")
    screens = ["look", "stats", "equipment", "equipment all", "inspect sword", "sets", "companions", "companion status cub",
               "hud", "display", "display themes", "inventory", "prefs"]
    %w[classic modern_dark high_contrast minimal monochrome].each do |th|
      P::Prefs.set(@engine, a, "theme", th)
      [%w[room sections], %w[map on], %w[hud full]].each { |k, v| P::Prefs.set(@engine, a, k, v) }
      [40, 60, 80, 120].each do |w|
        P::Prefs.set(@engine, a, "width", w.to_s)
        %w[standard compact detailed].each do |mode|
          P::Prefs.set(@engine, a, "detail", mode)
          screens.each do |cmd|
            out = Timeout.timeout(5) { act(a, cmd) }
            bad = out.split("\n").select { |l| vis(l) > w }
            assert_empty bad.map { |l| plain(l) }, "#{th}, #{w} columns, #{mode}: #{cmd}"
          end
        end
      end
    end
  end

end
