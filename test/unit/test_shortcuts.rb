# frozen_string_literal: true

require "test_helper"
require "combat_support"

# (1.0.16) Combat::Shortcuts in the engine: content's default aliases
# checked at load, the order a line is read in, a player's own by the
# action's id (kept through a rename), ambiguity never running anything.
class TestShortcuts < Minitest::Test
  include YamiMUD
  include CombatSupport

  Sess = Struct.new(:character, :account, :lines) do
    def send_line(l) = lines << ANSI.strip(l.to_s)
    def gmcp(*) = nil
  end
  Acct = Struct.new(:role, :name)

  def type(c, line, role: "player")
    s = Sess.new(c, Acct.new(role, c.name.downcase), [])
    @engine.dispatcher.dispatch(s, line)
    s.lines.join("\n")
  end

  LANCES = <<~RUBY
    combat_action :flame_lance, name: "Flame Lance", kind: :attack, uses: :unarmed, cooldown: 5, aliases: %w[fl], order: 900
    combat_action :frost_lance, name: "Frost Lance", kind: :attack, uses: :unarmed, cooldown: 5, aliases: %w[fl frl], order: 901
    combat_action :bad_words, name: "Bad Words", kind: :attack, uses: :unarmed, aliases: ["inventory", "look", "n", "Two Words", "quit", "x" * 13]
    combat_action :beast_bite, name: "Beast Bite", kind: :attack, uses: :unarmed, users: :npcs, aliases: %w[bb]
  RUBY

  def started
    seen = []
    @engine.events.subscribe(:combat_action_started, owner: :test) { |e| seen << e[:act].defn.id.to_s }
    seen
  end

  def test_content_aliases_are_checked_when_they_load
    pack("lances", LANCES)
    boot(PACKS + %w[lances])
    sc = @engine.shortcuts
    probs = sc.problems.join("\n")
    assert_match(/fl' is also flame_lance's|alias 'fl' is also/, probs, "two actions' alias")
    assert_match(/alias 'inventory' is a command/, probs)
    assert_match(/alias 'look' is reserved/, probs)
    assert_match(/alias 'n' is a direction/, probs)
    assert_match(/alias 'Two Words' must be a letter/, probs)
    assert_match(/alias 'quit' is (reserved|a command)/, probs)
    assert_match(/alias 'xxxxxxxxxxxxx' must be/, probs)
    refute sc.table.key?("fl"), "a disputed alias belongs to neither"
    assert_equal "frost_lance", sc.table["frl"]
    refute sc.table.key?("bb"), "a creature's action is not typed"

    # and --check-content says so
    cfg = build_config(@root, "game" => { "content_packs" => PACKS + %w[lances], "start_room" => "sanctum:hall" })
    chk = Content::Checker.new(cfg).run
    assert(chk.errors.any? { |f| f.where == "aliases" && f.message.include?("'inventory' is a command") }, chk.report)
  end

  def test_the_order_a_line_is_read_in_and_names_as_commands
    pack("lances", LANCES)
    boot(PACKS + %w[lances])
    seen = started
    a = char("Aria")
    b = npc
    type(a, "kill sparrer")
    run_for(3)
    out = type(a, "frl")
    run_for(3)
    assert_includes seen, "frost_lance", "a default alias: #{out}"
    seen.clear
    run_for(6)
    type(a, "flame lance sparrer")
    run_for(3)
    assert_includes seen, "flame_lance", "a name as a command, with its target"

    # a command's name or alias always wins; a shortcut beats an abbreviation
    assert_match(/'look' can't be a shortcut|is a command/, type(a, "alias look flame lance"))
    out = type(a, "alias sc flame lance")
    assert_match(/'sc' is now Flame Lance/, out)
    assert_match(/was short for 'scan'|was short for/, out, "the player is told what the abbreviation was")
    seen.clear
    run_for(6)
    type(a, "sc")
    run_for(3)
    assert_includes seen, "flame_lance"
    refute_nil b
  end

  def test_ambiguity_runs_nothing
    pack("lances", LANCES)
    boot(PACKS + %w[lances])
    seen = started
    a = char("Aria")
    npc
    type(a, "kill sparrer")
    seen.clear
    out = type(a, "perform lance")
    assert_empty seen
    refute_match(/Flame Lance.*Frost Lance/, out) # ('lance' starts neither name)
    out = type(a, "perform f")
    assert_match(/could be .*Flame Lance.*Frost Lance/, out)
    out = type(a, "alias q f")
    assert_match(/could be .*Flame Lance.*Frost Lance/, out)
    run_for(3)
    refute_includes seen, "flame_lance"
    refute_includes seen, "frost_lance"
  end

  def test_own_alias_follows_the_action_through_a_rename_and_survives_a_save
    pack("lances", LANCES)
    boot(PACKS + %w[lances])
    a = char("Aria")
    assert_match(/'zap' is now Flame Lance/, type(a, "alias zap flame lance"))
    assert_equal({ "zap" => "flame_lance" }, a["tech_aliases"])
    pack("lances", LANCES.sub('name: "Flame Lance"', 'name: "Ember Spear"'))
    @engine.loader.reload("lances")
    assert_match(/zap\s+Ember Spear/, type(a, "alias"), "the same technique, by its new name")
    # saved with the character (and so through a restart or a copyover)
    back = Character.from_h(JSON.parse(JSON.generate(a.to_h)))
    assert_equal({ "zap" => "flame_lance" }, back["tech_aliases"])
  end

  def test_switched_off_default_and_limits
    pack("lances", LANCES)
    boot(PACKS + %w[lances], "combat" => { "aliases" => { "max_personal" => 2 } })
    a = char("Aria")
    assert_match(/'frl' no longer means Frost Lance for you/, type(a, "alias remove frl"))
    assert_match(/Huh/, type(a, "frl"))
    assert_match(/'frl' is Frost Lance again/, type(a, "alias reset frl"))
    type(a, "alias aa flame lance")
    type(a, "alias bb flame lance")
    assert_match(/You have 2 shortcuts already/, type(a, "alias cc flame lance"))
    assert_match(/no shortcut 'zz'/, type(a, "alias remove zz"))
  end

  def test_off_switch
    pack("lances", LANCES)
    boot(PACKS + %w[lances], "combat" => { "aliases" => { "enabled" => false, "names" => false } })
    a = char("Aria")
    assert_match(/Huh/, type(a, "frl"))
    assert_match(/Huh/, type(a, "flame lance"))
    assert_match(/no techniques to give shortcuts/, type(a, "alias zz flame lance"))
  end
end
