# frozen_string_literal: true

require "test_helper"
require "timeout"
require_relative "../appearance_support"
require_relative "../combat_support"

# Presentation hardening (1.0.0): narrow screens (tables that once
# recursed for ever, stacked tables, wrapping and truncation that end and
# stay within the width), what room sections and the minimap may tell
# (dim light, disguises, hidden and secret exits, figures not made out),
# and the technical combat note read from real resolved outcomes.
class TestPresentationFormatting < Minitest::Test
  include YamiMUD
  P = Presentation

  def fmt(width: 40, unicode: true, sr: false, theme: P::Theme::CLASSIC)
    P::Format.new(P::Style.new(theme: theme, width: width, unicode: unicode, screen_reader: sr, detail: "standard", page: 0, options: {}))
  end

  def widest(text) = text.to_s.split("\n").map { |l| ANSI.visible_length(l) }.max.to_i

  def test_a_narrow_last_column_no_longer_recurses_for_ever
    f = fmt(width: 40)
    # (four columns of 8 at 40 columns; words of nine letters: the old
    # wrap floor of 10 gave a first piece wider than its column, and the
    # row was laid out again and again)
    rows = [["a" * 20, "b" * 20, "c" * 20, "wrappings wrappings wrappings"]]
    out = Timeout.timeout(2) { f.table(rows, headers: %w[One Two Three Four]) }
    assert_operator widest(out), :<=, 40, out
    assert_includes ANSI.strip(out), "wrapping", "the text is still there"
  end

  def test_tables_that_cannot_fit_are_stacked
    f = fmt(width: 40)
    rows = [["Spirit wolf", "Beasts", "25", "90.0", "defensive", "The Barracks"], ["Snowy owl", "Familiars", "18", "85.0", "support", "here"]]
    out = f.table(rows, headers: %w[Name Kind Level Bond Mode Where])
    plain = ANSI.strip(out)
    assert_operator widest(out), :<=, 40, plain
    assert_match(/^  Spirit wolf$/, plain, "each row's first cell on a line")
    assert_match(/^    Kind: Beasts\u00A0· Level: 25\u00A0· /, plain, "then the others under it, with their headings")
    assert_includes plain.tr("\u00A0", " ").gsub(/\s+/, " "), "Where: The Barracks"
    cat = ANSI.strip(f.stacked([["", "Physical", "", ""], ["STR", "  Strength", "12", "E+"]], %w[Abbr Statistic Value Rank], 2))
    assert_equal "Physical STR Statistic: Strength · Value: 12 · Rank: E+", cat.tr("\u00A0", " ").split.join(" "), "a category row is its title alone"
    assert_match(/\A  Physical\n  STR\n    Statistic:/, cat)
    wide = f.table([["x" * 5] * 3], headers: %w[A B C])
    refute_match(/A:/, ANSI.strip(wide), "tables that fit stay tables")
  end

  def test_wrapping_and_truncation_end_and_stay_within_the_width
    f = fmt(width: 40)
    samples = ["{red}word{x} " * 30, "漢字かなカナ" * 12, "a" * 300, "{bold}é{x}" * 50, "mixed 漢字 {green}colour{x} and https://example.com/#{'x' * 80}"]
    samples.each do |s|
      (2..30).each do |n|
        w = Timeout.timeout(1) { f.wrap(s, n) }
        assert_operator widest(w), :<=, n, "wrap #{s[0, 12].inspect} at #{n}"
        t = Timeout.timeout(1) { f.truncate(s, n) }
        assert_operator ANSI.visible_length(t), :<=, n, "truncate at #{n}"
        refute_match(/\{[a-z]*\z/, t, "a colour tag is never cut in half")
      end
      (1..3).each { |n| assert_operator ANSI.visible_length(f.truncate(s, n)), :<=, n, "too narrow for the ellipsis: #{n}" }
      fitted = f.fit("    #{s}", 30)
      assert_operator widest(fitted), :<=, 30
    end
  end

  def test_the_mono_mode_keeps_weight_and_drops_every_colour
    text = "{red}a{x} {bgreen}b{x} {bg_blue}c{x} {#ff8800}d{x} {bg#112233}e{x} {c196}f{x} {bgc22}g{x} {bold}h{x} {underline}i{x} {dim}j{x} {reverse}k{x} {italic}l{x}"
    out = ANSI.render(text, mode: :mono)
    refute_match(/\e\[(?:3[0-9]|9[0-7]|4[0-7]|10[0-7]|38;|48;)/, out)
    %w[1 4 2 7 3].each { |code| assert_includes out, "\e[#{code}m" }
    assert_equal "a b c d e f g h i j k l", ANSI.strip(out.gsub(/\e\[[0-9;]*m/, ""))
    assert_equal "none", P::Theme::BUILTIN["monochrome"]["style.colour"]
    assert_equal "full", P::Theme::BUILTIN["classic"]["style.colour"]
  end

  # (1.0.0) A wrapped prompt keeps its typing space within the width: the
  # space counts when the lines are fitted.
  def test_a_wrapped_prompt_and_its_space_stay_within_the_width
    prompt = P::Prompt.allocate
    rng = Random.new(7)
    (40..60).each do |w|
      f = fmt(width: w)
      edge = "#{'a' * 20} #{'b' * (w - 21)} " # without its space exactly w; with it, one over
      out = prompt.send(:fit, edge, f)
      assert(out.split("\n").all? { |l| ANSI.visible_length(l) <= w }, "#{w}: #{out.inspect}")
      assert out.end_with?(" "), "still ends with the space for typing"
      30.times do
        words = Array.new(rng.rand(3..12)) { "{red}#{'x' * rng.rand(1..14)}{x}" }
        text = "#{words.join(' ')}> "
        out = prompt.send(:fit, text, f)
        assert(out.split("\n").all? { |l| ANSI.visible_length(l) <= w }, "#{w}: #{ANSI.strip(out).inspect}")
        assert out.end_with?("> "), out
        assert_equal ANSI.strip(text).split, ANSI.strip(out).split, "nothing lost or split"
      end
    end
    # (a filler of every length in front puts a break after each label in turn)
    (0..40).each do |n|
      labels = "#{'x' * n} {red}HP 100/100{x} {yellow}STA 90/100{x} cub {green}50%{x} owl -3 [a grey wolf: badly wounded] > "
      out = ANSI.strip(prompt.send(:fit, labels, fmt(width: 40)))
      %w[HP STA cub owl].each { |l| refute_match(/#{l}\n/, out, "#{n}: a label stays with its number: #{out.inspect}") }
      refute_includes out, "\u00A0", "plain spaces given back"
      assert(out.split("\n").all? { |l| l.length <= 40 }, out.inspect)
    end
    fits = "#{'a' * 38} "
    assert_same fits, prompt.send(:fit, fits, fmt(width: 40)), "a prompt that fits is untouched"
  end

  def test_headers_labels_bars_and_cards_stay_within_the_width
    [40, 60].each do |w|
      [true, false].each do |uni|
        %w[rule box underline bracket plain].each do |hs|
          f = fmt(width: w, unicode: uni, theme: P::Theme::CLASSIC.merge("style.header" => hs))
          assert_operator widest(f.header("A rather long title for a narrow screen, longer than it", "and some text at the right")), :<=, w, hs
        end
        f = fmt(width: w, unicode: uni)
        assert_operator widest(f.kv([["An unusually long label for a value", "a value long enough that it has to wrap onto the next line or two"]])), :<=, w
        assert_operator widest(f.bar(30, 100, size: 80, label: "Health")), :<=, w
        assert_operator widest(f.progress(3, 7, size: 80, label: "To the next rank")), :<=, w
        card = f.card(["漢字のなまえ" * 4, ["a long name on the left of the card", "Lv. 25"]],
                      [["Bond", [["Bond", f.progress(90, 100, size: 30)]]],
                       ["Profiles", [[:table, [["Damage", "5–11.25", "3.75–10", "1–2"]], ["", "Slashing", "Thrusting", "Bludgeon"]]]]])
        assert_operator widest(card), :<=, w, ANSI.strip(card)
        sources = f.card([], [["Bonuses", [["+6.9 Strength", "total bonus"], "  base +2.3, Sharpen x2 +2.3, a ruby +2.3, an amber +1"]]])
        assert_operator widest(sources), :<=, w
        assert_includes ANSI.strip(sources).gsub(/[│|]/, " ").split.join(" "), "a ruby +2.3, an amber +1", "an indented line wraps, never cut short"
        assert_operator widest(f.suggest(["display theme modern_dark", "display mode compact", "display hud compact"])), :<=, w
      end
    end
  end
end

class TestPresentationPerception < Minitest::Test
  include AppearanceSupport
  P = YamiMUD::Presentation

  def room = @world.room("wardrobe:dressing")
  def shop = @world.room("wardrobe:barbershop")
  def bram = @bram ||= person("Bram", attrs: { "presentation" => "man", "hair_color" => "black", "height" => 170 })
  def cy = @cy ||= person("Cy", attrs: { "presentation" => "woman", "hair_color" => "red", "height" => 210 })

  def sections(viewer)
    P::Prefs.set(@engine, viewer, "room", "sections")
    YamiMUD::Commands::Views.room(viewer.room, viewer, engine: @engine)
  end

  def classic(viewer)
    P::Prefs.set(@engine, viewer, "room", "classic")
    YamiMUD::Commands::Views.room(viewer.room, viewer, engine: @engine)
  end

  def test_dim_light_tells_nobody_apart
    aboot
    cy
    barber = @world.spawn("wardrobe:barber", into: room)
    barber.set_flag("aggressive")
    f = @engine.presentation.format_for(bram)
    @engine.environment.stub(:light, 30) do
      out = sections(bram)
      text = plain(out)
      refute_match(/^Players$/, text, "a figure in dim light isn't known to be a player")
      assert_match(/^Others\n(  .*figure.*\n){2,}/, text)
      refute_match(/link-dead/, text, "nor marked link-dead, which only players are")
      refute_includes out, f.c(:hostile, @a.room_line(barber, bram)), "nor coloured hostile for a nature nobody can see"
      refute_includes out, f.c(:accent, @a.room_line(cy, bram)), "nor in the players' colour"
      lines = classic(bram).lines.grep(/figure/)
      assert_operator lines.size, :>=, 2
      assert(lines.all? { |l| l.start_with?("{bwhite}") }, "classic: one colour for figures, NPC or player: #{lines.inspect}")
    end
    @a.instance_variable_set(:@light_memo, {}) # (light is remembered for a second)
    lit = sections(bram)
    assert_match(/^Players\n/, plain(lit), "in good light a player is a player")
    refute_includes lit, f.c(:hostile, @a.room_line(barber, bram)), "an aggressive flag alone is not hostility shown"
  end

  def test_a_disguise_not_seen_through_is_one_of_the_others
    aboot
    @world.move_actor(cy, shop)
    wear(cy, "wardrobe:iron_mask")
    bram
    @world.move_actor(cy, room)
    @a.rng = Dice.new(0.99)
    refute_equal "Cy", name_of(cy, bram), "the mask works"
    text = plain(sections(bram))
    refute_match(/^Players$/, text, "a stranger in a mask is not shown to be a player")
    assert_match(/^Others\n/, text)
    refute_match(/link-dead/, text)
    refute_match(/link-dead/, plain(classic(bram)))
  end

  def test_a_room_description_wraps_flush_in_sections
    aboot
    room.description = "Mirrors line the walls; racks of coats, hoods and masks crowd every corner of this long, low room."
    P::Prefs.set(@engine, bram, "width", "40")
    text = plain(sections(bram))
    desc = text.lines.drop(1).take_while { |l| !l.strip.empty? }
    assert_operator desc.size, :>=, 2, text
    assert(desc.all? { |l| !l.start_with?(" ") && l.chomp.length <= 40 }, "prose wraps flush, not as a hanging list line: #{desc.inspect}")
  end

  def test_the_minimap_keeps_hidden_and_secret_exits_hidden
    aboot
    bram.explore!(room.id)
    bram.explore!(shop.id)
    P::Prefs.set(@engine, bram, "map", "on")
    r = YamiMUD::Mapping::Renderer.new(@world, unicode: true)
    shop.add_exit(YamiMUD::Exit.new(direction: "up", to: room.id, flags: %w[hidden]))
    shop.add_exit(YamiMUD::Exit.new(direction: "down", to: room.id, flags: %w[secret]))
    room.add_exit(YamiMUD::Exit.new(direction: "up", to: shop.id, flags: %w[hidden]))
    m = r.minimap(room, viewer: bram)
    refute_match(/[▲▼↕]/, m, "no way up or down shown for exits the viewer can't see")
    refute_match(/way up|way down|up and down|exits up|exits down/, m, "nor in the legend")
    assert_match(/▲|▼|↕/, r.minimap(room, viewer: bram, builder: true), "builders see them")
    bram.discover!(shop.id, "down")
    assert_match(/▼/, r.minimap(room, viewer: bram), "a secret exit once found")
    # the way back from the shop hidden: the link is one-way to this viewer
    %w[up down].each { |d| shop.remove_exit(d) }
    shop.exits["west"].flags << "hidden"
    link = r.minimap(room, viewer: bram)[/\{dim\}─\{x\}/]
    assert link, "a link whose way back is hidden is drawn as one-way: #{r.minimap(room, viewer: bram).inspect}"
    shop.exits["west"].flags.delete("hidden")
    refute_match(/\{dim\}─\{x\}/, r.minimap(room, viewer: bram), "both ways seen: an ordinary link")
  end
end

class TestTechnicalCombatNote < Minitest::Test
  include CombatSupport

  def setup_fight
    pack("tech", <<~RUBY)
      combat_policy random: 0, crit: { enabled: false }
      combat_formula(:damage) do |comps, _ctx, _api|
        comps + [comps.first.merge("type" => "fire", "raw" => 6.0, "pen" => 0.0)]
      end
    RUBY
    boot(PACKS + %w[tech])
    att = char("Aria")
    seen = char("Onlooker")
    d = npc("arena:dummy")
    d["resist"] = { "slashing" => 0.25, "blunt" => 0.25, "piercing" => 0.25 }
    d["immune"] = ["fire"]
    [att, seen].each { |c| YamiMUD::Presentation::Prefs.set(@engine, c, "combat", "technical") }
    outcomes = []
    @engine.events.subscribe(:combat_damage_mitigated, owner: :t) { |e| outcomes << e[:outcome] }
    @c.engage(att, d)
    @c.hold(d)
    @c.act(att, "attack", target: d)
    run_for(6)
    o = outcomes.find { |x| x.components.is_a?(Array) && x.components.any? { |c| c["type"] == "fire" } }
    [att, seen, d, o]
  end

  def test_the_note_reads_the_resolved_components
    att, seen, _d, o = setup_fight
    assert o, "a real outcome with a fire component"
    phys = o.components.reject { |c| c["type"] == "fire" }
    assert(phys.all? { |c| c["by"].is_a?(Hash) }, "mitigation recorded what each stage took")
    defender = @c.technical_note(o, :defender)
    type = phys.first["type"]
    dealt = phys.sum { |c| c["final"] }
    assert_includes defender, "#{type.tr('_', ' ')} #{@c.tech_num(dealt)} + fire 0", "damage by type, as resolved"
    assert_match(/prevented [\d.]+: .*immunity 6/, defender, "immunity named, not counted as armour")
    assert_match(/resistance [\d.]+/, defender, "resistance named")
    src = @c.mitigation_sources(o.components).sum { |_, n| n }
    total = o.components.sum { |c| c["raw"] - c["final"] }
    assert_in_delta total, src, 0.2, "the sources add up to what was prevented"
    attacker = @c.technical_note(o, :attacker)
    assert_match(/prevented #{Regexp.escape(@c.tech_num(total))}/, attacker, "the attacker learns how much, in all")
    refute_match(/immunity|resistance|armour \d|durability|shield/, attacker, "but not the defender's protections")
    refute_match(/crit/, defender, "nor does the defender learn the attacker's chances")
    line = att.heard.find { |l| l.include?("[") && l.include?("prevented") }
    assert line, "the attacker's technical line: #{att.heard.last(5).inspect}"
    refute(seen.heard.any? { |l| l.include?("prevented") || l =~ /\[.*%/ }, "onlookers get no numbers: #{seen.heard.last(5).inspect}")
  end

  def test_vulnerability_and_the_floor
    boot
    comps = [{ "type" => "slashing", "raw" => 10.0, "final" => 6.0, "by" => { "armor" => 2.0, "resistance" => 4.0, "durability" => 1.0 } },
             { "type" => "fire", "raw" => 10.0, "final" => 12.0, "by" => { "armor" => 0.0, "resistance" => -2.0 } }]
    src = @c.mitigation_sources(comps).to_h
    assert_in_delta 4.0, src.values.sum, 0.01, "the floor gave some back: the stages scale down to what was prevented"
    assert_in_delta 2.0 / 7 * 4, src["armour"], 0.01
    o = YamiMUD::Combat::Resolution::Outcome.new(chances: {}, raw: 20.0, final: 18.0, components: comps)
    assert_match(/vulnerable \+2/, @c.technical_note(o, :defender))
  end
end
