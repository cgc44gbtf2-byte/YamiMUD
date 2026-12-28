# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"

# (1.0.11) What playtesting found in the Ashen Dominion, each checked as
# reported and kept from coming back.
class TestAshenDominionPlaytest < Minitest::Test
  include AshenDominionSupport

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
  end

  # "── Abilitys ──" (a plural made by adding an s).
  def test_the_abilities_heading
    ad_boot
    c = ad_char("Speller")
    out = act(c, "abilities")
    assert_match(/Abilities/, out)
    refute_match(/Abilitys/, out)
    assert_match(/Techniques/, act(c, "techniques"))
  end

  # Two "Combat" headings: the game's skills and the bundled Weapon
  # Mastery came from two categories of the same name.
  def test_one_heading_per_category_name
    ad_boot
    c = ad_char("Sorter", profs: %w[swordsmanship shield_mastery])
    out = act(c, "skills")
    assert_operator out.lines.count { |l| l.strip == "Combat" }, :<=, 1, out
    # (1.0.13) this game's weapon proficiencies are "Melee Combat"
    assert_equal 1, out.lines.count { |l| l.strip == "Melee Combat" }, out
    melee = out.split(/^Melee Combat$/).last
    %w[Swordsmanship Shield\ Mastery].each { |s| assert_includes melee, s }
    assert_includes out, "Weapon Mastery"
    tree = act(c, "skill tree")
    heads = tree.lines.map(&:strip).select { |l| l.end_with?("Combat") && !l.include?("-") }
    assert_equal heads.uniq, heads, tree
  end

  # The darkness report. A carried lantern lights the room (the engine
  # counts every light its occupants carry): a new character on the Caravan
  # Way at night sees the jackals in every weather the desert has. Without
  # one the room is dark, and the player is told why, once.
  def test_a_new_character_sees_what_attacks_at_night
    ad_boot
    c = ad_char("Nightwalker")
    assert(c.items.any? { |i| i.proto_id == "ad_catalog:glow_lantern" }, "the starting kit has the lantern")
    assert(c.heard.any? { |t| t.gsub(/\s+/, " ").include?("your glow lantern lights the dark while you carry it") }, "and the wake-up says what it is for")
    road = @world.room("ad_wastes:caravan_way")
    env = @engine.environment
    env.set_time(env.calendar_for(road).id, hour: 1)
    @world.place_character(c, road)
    jackal = @world.spawn("ad_catalog:sand_jackal", into: road)
    # (1.0.14) the Caravan Way is a homestead trailhead, where wild things
    # no longer start a fight: the newcomer starts this one
    assert_raises(YamiMUD::ValidationError) { @c.engage(jackal, c) }
    @c.engage(c, jackal)
    %w[clear cloudy overcast rain fog storm sandstorm aetherstorm heatwave].each do |w|
      road.define_singleton_method(:__w) { w }
      env.define_singleton_method(:weather) { |_r| w }
      refute env.dark_for?(road, c), "#{w}: lit by the lantern (light #{env.light(road)})"
      refute_equal :none, @c.target_view(c, c, jackal, 0), "#{w}: the jackal is seen"
    end
    # without a light: dark, and said once
    lantern = c.items.find { |i| i.proto_id == "ad_catalog:glow_lantern" }
    @world.transfer(lantern, @world.room("ad_kharn:gate"))
    assert env.dark_for?(road, c)
    c.heard.clear
    @world.place_character(c, @world.room("ad_wastes:old_highway"))
    @world.move_actor(c, road)
    @world.move_actor(c, @world.room("ad_wastes:old_highway"))
    assert_equal 1, c.heard.count { |t| t.include?("too dark here") }, "told once, not at every step: #{c.heard}"
  end

  # Five achievements and the homestead's notices arrived before the
  # wake-up and buried the passive gift.
  def test_the_wake_up_comes_first
    ad_boot
    # (the helper's characters record what they are told; this one also
    # honours a hold, as a real character's send_text does)
    c = ad_char("Sleeper", login: false)
    heard = c.heard
    c.define_singleton_method(:send_text) { |t| @deferred_text ? @deferred_text << t : heard << YamiMUD::ANSI.strip(t.to_s) }
    @engine.events.publish(:character_login, character: c)
    wake = c.heard.index { |t| t.include?("You wake in") }
    assert wake, c.heard.join("\n---\n")
    before = c.heard[0...wake]
    refute(before.any? { |t| t.include?("Achievement earned") }, "no achievement before the wake-up: #{before}")
    refute(before.any? { |t| t.match?(/complete|finished|built|learned|Legacy/i) }, "nothing of the setup before it: #{before}")
    assert_match(/Something in you is different/, c.heard[wake], "the passive gift is told with the wake-up")
    # (1.0.30) one screen: what the setup set off is not told at all (the
    # player did none of it), and each thing is said once
    text = c.heard[wake]
    assert_empty c.heard[(wake + 1)..], "nothing after it"
    refute_match(/Achievement|Already earned|Legacy|is finished|rank rises|is open to you now/, text)
    assert_match(/^You are trained in .+ and .+\./m, text)
    assert_equal 1, text.scan("Ready to use:").size
    refute_includes text, "Your abilities:"
    assert_match(/^What to do first:  guide next$/, text)
    assert_match(/^Someone to ask:    talk guide$/, text)
    assert_match(/^Everything else:   handbook$/, text)
    assert_operator text.lines.map { |l| l.chomp.size }.max, :<=, 60, "fits a phone: #{text}"
    earned = @engine.achievements.earned_list(@engine.achievements.subject("c:#{c.id}") || {})
    refute_empty earned, "earned all the same"
    # (1.0.31) a blank line before the room, and Navigation, which the first
    # step into the world begins, has begun without being announced
    assert text.end_with?("\n"), "room for the room"
    assert @engine.rpg.learned_skill?(c, "navigation")
    c.heard.clear
    @engine.events.publish(:actor_entered, actor: c, room: c.room, from: nil, direction: nil)
    refute(c.heard.any? { |l| l.include?("Navigation") }, c.heard.inspect)
  end

  # What goes wrong in the setup is still said (only its own chatter isn't).
  def test_the_wake_up_keeps_what_matters
    ad_boot
    c = ad_char("Dreamer")
    setup = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADSetup")
    api = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADHooks").api(c)
    c.heard.clear
    setup.welcome(c, api, ["{bred}Something went wrong preparing your kit; it will be tried again when you next log in.{x}",
                           "{green}Dreamer's Homestead is finished.{x}", "{cyan}Your armor rank rises to {yellow}Bronze{cyan}!{x}", "+10 Legacy"])
    assert_equal 2, c.heard.size, c.heard.inspect
    assert_includes c.heard.last, "Something went wrong preparing your kit"
  end

  # Heirloom 5 (the Sunder Cannon) ended "reason.."; the confirmation asked
  # for 'yes' though 'y' works.
  def test_chargen_text
    ad_boot
    c = Character.new(id: "c-poly", name: "Poly", account_name: "poly")
    c["ad"] = { "civ" => "iron_dominion", "stats" => { "strength" => 5 }, "proficiencies" => %w[swordsmanship engineering],
                "companion" => "bulwark_hound", "heirloom" => "sunder_cannon" }
    step = @engine.content.get(:chargen_step, :ad_heirloom)
    text = YamiMUD::ANSI.strip(step.call(:prompt, nil, c))
    refute_match(/[^.]\.\.(\s|\z)/, text, text)
    assert_match(/Sunder Cannon.*reason\.$/, text)
    confirm = @engine.content.get(:chargen_step, :ad_confirm) || @engine.content.all(:chargen_step).max_by { |d| d[:order].to_i }
    asked = YamiMUD::ANSI.strip(confirm.call(:prompt, nil, c).to_s) rescue ""
    assert_match(/'yes' \(or 'y'\)/, asked) unless asked.empty?
    assert_equal true, confirm.call(:handle, nil, c, "y"), "'y' begins, as at account creation"
  end

  # 'combat actions' listed every pack's ~200 action ids, and 'perform'
  # wanted an id ("perform ad_rampart_stance").
  def test_combat_actions_and_perform_by_name
    ad_boot
    c = ad_char("Bulwark", profs: %w[swordsmanship shield_mastery])
    out = act(c, "combat actions")
    assert_match(/Rampart Stance/, out, "a learned ability, by name")
    refute_match(/\bad_[a-z_]+/, out, "no internal ids")
    refute_match(/Rim Slam|Bastion|Bite\b|Claw\b|Rending bite/, out, "no creature's or companion's attacks")
    refute_match(/Bulwark of Kharn/, out, "nor an ability not yet learned")
    assert_operator out.split(",").size, :<, 40, out
    room = @world.room("ad_wastes:old_highway")
    @world.place_character(c, room)
    c["ad_newcomer_until"] = nil
    foe = @world.spawn("ad_catalog:highway_bandit", into: room)
    @c.engage(c, foe)
    declared = []
    @engine.events.subscribe(:combat_action_declared, owner: :test) { |e| declared << e[:act].defn.id if e[:actor].equal?(c) }
    out = act(c, "perform rampart stance")
    refute_match(/know no action|don't see/, out)
    assert_includes declared, "ad_rampart_stance", out
    assert_match(/isn't something you can do|know no action/, act(c, "perform ad_shield_bash"), "a creature's attack is not a player's")
  end

  # 'stats strength' named a modifier's source "item:i-mxsgj19k0272f".
  def test_stats_name_where_a_value_comes_from
    ad_boot
    c = ad_char("Lifter")
    out = act(c, "stats strength")
    assert_match(/from the Kharn Greatblade \(equipment\)/, out)
    refute_match(/item:i-/, out)
  end

  # ... and no player-facing screen shows an internal id: every statistic
  # and resource, the skill, effect, equipment, combat and building lists,
  # for a character of each civilization (staff still see ids).
  INTERNAL = /\b(?:item|set|tech|technique|rank|state|injury|spell|ascension|resonance|eq):[a-z0-9_-]+|\bi-[a-z0-9]{10,}\b|\bn-[a-z0-9]{10,}\b|\bad_[a-z][a-z_]+\b/

  def test_no_internal_ids_on_players_screens
    ad_boot
    cmds = ["score", "stats", "resources", "skills", "skill tree", "abilities", "abilities all", "techniques all", "eq", "inventory",
            "effects self", "companions", "survival", "reputation", "achievements", "titles", "quests", "wallet", "combat",
            "combat actions", "combat history", "recipes", "build blueprints", "structures", "heirloom", "legacy"]
    { "iron_dominion" => %w[swordsmanship engineering], "veiled_covenant" => %w[healing biological_manipulation],
      "meridian_collective" => %w[rifle_mastery hacking] }.each_with_index do |(civ, profs), i|
      c = ad_char("Reader#{%w[a b c][i]}", civ: civ, profs: profs)
      shown = cmds + @rpg.defs.stats.keys.map { |s| "stats #{s}" } + @rpg.defs.resources.keys.map { |r| "resource #{r}" }
      shown.each do |cmd|
        out = act(c, cmd).to_s
        hits = out.scan(INTERNAL).uniq - ["ad_watch_tower"] # (the one name two packs share: shown as ashen_dominion:ad_watch_tower to pick it)
        assert_empty hits, "#{civ}: '#{cmd}' shows #{hits.first(5)}"
      end
    end
  end
end
