# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.26) Ashen Dominion's new player assistance: levels and hints, the
# guide, directions, recommendations, training grounds, protection, the
# newbie channel, mentors, and what follows a defeat or an absence
# (docs/games/ASHEN_DOMINION.md#new-player-assistance).
class TestAdAssistance < Minitest::Test
  include YamiMUD
  include AshenDominionSupport

  CAPITALS = { "iron_dominion" => ["ad_kharn:muster_yard", "ad_kharn:drill_hall", "guide_kharn"],
               "veiled_covenant" => ["ad_hollowmere:hall_of_whispers", "ad_hollowmere:resonance_choir", "guide_hollowmere"],
               "meridian_collective" => ["ad_meridian:grand_concourse", "ad_meridian:firing_range", "guide_meridian"] }.freeze

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0.0
    ad_boot
    @hint_clock = 1_800_000_000.0
    mod("ADAssist").clock = -> { @hint_clock }
    mod("ADSurvival").time_of_day = "day" if mod("ADSurvival").respond_to?(:time_of_day=)
  end

  def teardown
    mod("ADAssist").clock = nil if @c
    super
  end

  def mod(name) = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval(name)

  def run_line(c, line, role: "player")
    s = FakeSession.new(c, role)
    @engine.dispatcher.dispatch(s, line)
    ANSI.strip(s.lines.join("\n"))
  end

  def go(c, id) = @world.move_actor(c, @world.room(id), silent: true)

  def play(seconds)
    (seconds * 2).to_i.times do
      tt = @t + 0.5
      while (n = @c.timeline.next_at) && n <= tt
        @t = n
        @c.run_timeline(@t)
      end
      @t = tt
      @engine.scheduler.run_due
    end
  end

  def heard(c, re) = c.heard.grep(re)
  def guide(c) = c["ad_guide"] || {}
  def carried(c) = c.contents.sum { |i| i.is_a?(Item) ? Gear::ItemData.qty(i) : 0 }

  def finish_chapter(c, ch)
    g = mod("ADGuide")
    g.objectives(c, ch, @api).each_key { |id| g.complete!(c, id, @api) }
  end

  # -- levels -----------------------------------------------------------------------------------

  def test_a_new_character_begins_with_the_guide_and_one_made_before_does_not
    c = ad_char("Kael")
    assert_equal "beginner", mod("ADAssist").level(c)
    assert mod("ADGuide").started?(c)
    assert_match(/^What to do first:  guide next$/, c.heard.join("\n"))

    fresh = ad_char("Vess")
    before = fresh["ad"].dup
    fresh["ad_assist"] = nil
    fresh["ad_guide"] = nil
    @engine.events.publish(:character_login, character: fresh)
    assert_equal before.keys.sort, fresh["ad"].keys.sort
    assert_equal "off", mod("ADAssist").level(fresh), "an existing character keeps normal play"
    refute mod("ADGuide").started?(fresh)
  end

  def test_the_levels_are_chosen_kept_and_survive_a_restart
    c = ad_char("Kael")
    assert_match(/beginner.*full guidance.*\(now\)/m, run_line(c, "assistance"))
    { "standard" => "standard", "veteran" => "veteran", "off" => "off", "disabled" => "off", "beginner" => "beginner" }.each do |say, is|
      run_line(c, "assistance #{say}")
      assert_equal is, mod("ADAssist").level(c)
    end
    assert_match(/Usage: assistance/, run_line(c, "assistance sideways"))
    run_line(c, "assistance veteran")
    run_line(c, "equipment")
    saved = JSON.parse(JSON.generate(c.to_h))
    back = Character.from_h(saved)
    assert_equal "veteran", mod("ADAssist").level(back)
    assert_equal guide(c), guide(back)
  end

  # -- the guide --------------------------------------------------------------------------------

  def test_real_play_completes_objectives_in_any_order_and_never_bars_anything
    c = ad_char("Kael")
    assert_match(/Chapter 1: A New Beginning/, run_line(c, "guide"))
    run_line(c, "survival") # (chapter two, first)
    assert mod("ADGuide").done?(c, "conditions")
    refute mod("ADGuide").done?(c, "stats")
    run_line(c, "score stats")
    assert mod("ADGuide").done?(c, "stats")
    assert_equal 1, heard(c, /Look over your statistics: done/).size
    run_line(c, "score stats")
    assert_equal 1, heard(c, /Look over your statistics: done/).size, "said once"
    run_line(c, "eat nothing-at-all")
    refute mod("ADGuide").done?(c, "food"), "a refused command is no objective"
    run_line(c, "eat ration")
    assert mod("ADGuide").done?(c, "food")
    assert_match(/✔|done/, run_line(c, "guide survival-chapter") + run_line(c, "guide chapters"))
  end

  def test_a_chapter_pays_once_whatever_is_reset_skipped_or_replayed
    c = ad_char("Kael")
    %w[equipment heirloom mastery techniques companions].each { |l| run_line(c, l) }
    before = carried(c)
    run_line(c, "score stats")
    assert_equal 1, heard(c, /Chapter complete: A New Beginning/).size
    after = carried(c)
    assert_operator after, :>, before
    assert_equal 1, heard(c, /You receive .*water/).size

    run_line(c, "guide reset")
    refute mod("ADGuide").done?(c, "stats")
    %w[equipment heirloom mastery techniques companions].each { |l| run_line(c, l) }
    run_line(c, "score stats")
    assert_equal after, carried(c), "nothing is given twice"

    back = Character.from_h(JSON.parse(JSON.generate(c.to_h)))
    assert mod("ADGuide").claimed?(back, "beginning")
  end

  def test_a_reward_interrupted_halfway_is_completed_once_at_the_next_login
    c = ad_char("Kael")
    g = mod("ADGuide")
    owed = g.owed_for(c, "beginning", @api)
    c["ad_guide"] = guide(c).merge("claimed" => { "beginning" => owed.last(1) })
    n = carried(c)
    g.pay_owed!(c, @api)
    assert_operator carried(c), :>, n
    n = carried(c)
    g.pay_owed!(c, @api)
    assert_equal n, carried(c)
  end

  def test_skip_off_and_the_topic_pages
    c = ad_char("Kael")
    run_line(c, "guide skip")
    assert_equal ["beginning"], guide(c)["skipped"]
    assert_match(/Chapter 2/, run_line(c, "guide"))
    %w[combat survival equipment homestead aether heirloom permissions].each do |p|
      out = run_line(c, "guide #{p}")
      refute_match(/Usage|don't|Huh|wrong/, out.lines.first.to_s, p)
      assert_operator out.lines.size, :>, 4, p
    end
    run_line(c, "guide off")
    c.heard.clear
    run_line(c, "score stats")
    assert_empty c.heard
    assert_match(/Guide progress/, run_line(c, "guide progress"))
  end

  def test_an_old_character_turning_to_the_guide_is_credited_with_what_is_on_record
    c = ad_char("Kael")
    c["ad_assist"] = nil
    c["ad_guide"] = nil
    c.quest_log["completed"] = { "ad_kharn:first_patrol" => { "n" => 1 } }
    run_line(c, "guide")
    assert mod("ADGuide").done?(c, "quest")
    refute mod("ADGuide").done?(c, "stats")
    assert_equal "off", mod("ADAssist").level(c), "asking for the guide changes no preference"
  end

  def test_every_objective_names_a_working_command_and_a_known_trigger
    g = mod("ADGuide")
    cmds = @engine.commands.all.flat_map { |x| [x.name, *x.aliases] }
    g::OBJECTIVES.each do |id, (_, o)|
      assert o["event"] || o["commands"], "#{id} can't be completed"
      Array(o["commands"]).each { |name, _| assert_includes cmds, name, id }
      assert_includes g::HAD.keys, o["had"], id if o["had"]
    end
  end

  # -- the capitals' guides ----------------------------------------------------------------------

  def test_each_capital_has_a_guide_who_answers_everything
    CAPITALS.each do |civ, (room, _, id)|
      c = ad_char("Kael#{civ[0]}", civ: civ)
      go(c, room)
      npc = c.room.npcs.find { |n| n.proto_id == "ad_welcome:#{id}" }
      assert npc, civ
      d = @engine.gameplay.dialogue
      lines, conv = d.start(c, npc)
      assert_match(/trainers|train/i, conv.choices.map { |x| x["text"] }.join)
      topics = conv.choices.map { |x| x["to"] } - %w[bye]
      assert_equal %w[gear grow home merchants next survive train trainers work world], topics.map(&:to_s).sort
      topics.size.times do |i|
        out, conv = d.choose(c, conv, i + 1)
        text = ANSI.strip(out.grep(String).join("\n"))
        assert_operator text.size, :>, 40
        refute_match(/ad_\w+:|\bnil\b|%\{/, text)
        _, conv = d.choose(c, conv, 1)
      end
      _, over = d.choose(c, conv, conv.choices.size)
      assert_nil over
      assert lines
    end
  end

  def test_a_guide_can_be_ignored_and_speaks_to_strangers_too
    c = ad_char("Kael", civ: "meridian_collective")
    go(c, "ad_kharn:muster_yard")
    npc = c.room.npcs.find { |n| n.proto_id == "ad_welcome:guide_kharn" }
    lines, = @engine.gameplay.dialogue.start(c, npc)
    assert_match(/not one of ours/, lines.join)
  end

  # -- hints --------------------------------------------------------------------------------------

  def test_hints_keep_to_levels_cooldowns_gaps_and_sessions
    c = ad_char("Kael")
    a = mod("ADAssist")
    c.heard.clear
    assert a.hint!(c, :parched, @api, pct: 40, action: "'drink' now.")
    refute a.hint!(c, :parched, @api, pct: 40, action: "x"), "cooldown"
    refute a.hint!(c, :heavy, @api, load: "x"), "the gap between two hints"
    assert a.hint!(c, :dehydrated, @api, pct: 5, action: "x"), "a critical one comes at once"
    @hint_clock += 601
    3.times { assert a.hint!(c, :parched, @api, pct: 40, action: "x"); @hint_clock += 601 }
    refute a.hint!(c, :parched, @api, pct: 40, action: "x"), "four in a session"
    @engine.events.publish(:character_login, character: c)
    assert a.hint!(c, :parched, @api, pct: 40, action: "x"), "a new session"

    @hint_clock += 7200
    run_line(c, "assistance standard")
    refute a.hint!(c, :trainer_here, @api, npc: "x")
    assert a.hint!(c, :parched, @api, pct: 40, action: "x")
    @hint_clock += 7200
    run_line(c, "assistance veteran")
    refute a.hint!(c, :parched, @api, pct: 40, action: "x")
    assert a.hint!(c, :dehydrated, @api, pct: 5, action: "x")
  end

  def test_off_says_nothing_unasked
    c = ad_char("Kael")
    run_line(c, "assistance off")
    @hint_clock += 100_000
    c.heard.clear
    hints = mod("ASSIST")["hints"].keys
    hints.each { |k| refute mod("ADAssist").hint!(c, k, @api), k }
    @rpg.set_resource(c, :hydration, 3)
    go(c, "ad_kharn:drill_hall")
    3.times { run_line(c, "inspect zzz") }
    run_line(c, "score stats")
    assert_empty heard(c, /^\s*(ℹ|⚠|✔)|'drink'|'guide/i)
  end

  def test_thirst_and_danger_are_told_with_what_helps
    c = ad_char("Kael")
    c.heard.clear
    @rpg.set_resource(c, :hydration, 100)
    @rpg.consume(c, :hydration, 85, partial: true)
    assert_equal 1, heard(c, /water is down/).size, c.heard.inspect
    assert_match(/drink|guide route water/, heard(c, /water is down/).first)
    assert_match(/route water|route medical|./, run_line(c, "guide route water"))
  end

  def test_every_hint_says_which_command_helps
    names = @engine.commands.all.flat_map { |x| [x.name, *x.aliases] }
    mod("ASSIST")["hints"].each do |id, h|
      assert_includes %w[critical important routine], h["priority"], id
      said = h["text"].scan(/'([a-z]+)/).flatten
      assert said.any? || h["text"].include?("%{"), "#{id} names nothing to do"
      said.each { |w| assert_includes names, w, "#{id} names a command that isn't there" unless %w[s t].include?(w) }
    end
  end

  # -- commands misspelt -------------------------------------------------------------------------

  def test_a_misspelt_command_is_answered_and_nothing_is_done
    c = ad_char("Kael")
    n = carried(c)
    assert_match(/Unknown command\. Did you mean 'equipment'\?/, run_line(c, "equpiment"))
    assert_match(/Inspect what\?\nUsage: inspect/, run_line(c, "inspect"))
    run_line(c, "dorp cloak")
    assert_equal n, carried(c)
    refute_match(/newbiemod|holylight|goto/, run_line(c, "newbiemo") + run_line(c, "gotoo"))
  end

  # -- finding the way -------------------------------------------------------------------------------

  def test_directions_lead_there_and_move_nobody
    CAPITALS.each do |civ, (start, ground, _)|
      c = ad_char("Way#{civ[0]}", civ: civ)
      go(c, start)
      r = mod("ADRoutes")
      way, = r.find(c, @api, "training")
      assert_equal ground, way.to.id
      assert_equal start, c.room.id
      at = c.room
      way.steps.each do |dir, to|
        at = @world.room(at.exits[dir].to)
        assert_equal to, at
      end
      %w[water bank storage medical crafting merchant trainer homestead shelter].each do |w|
        found, = r.find(c, @api, w)
        assert found, "#{civ}: #{w}"
      end
      assert_match(/Distance/, run_line(c, "guide homestead"))
      assert_match(/The way/, run_line(c, "guide trainer")) unless r.taught(c.room, @api).any?
    end
  end

  def test_unknown_hidden_and_closed_places_stay_so
    c = ad_char("Kael")
    r = mod("ADRoutes")
    far = @world.rooms.find { |x| x.id.start_with?("ad_") && !r.known?(c, x, @api) && x.area.key != "ad_catalog" }
    out = run_line(c, "guide route #{ANSI.strip(far.name).downcase}")
    assert_match(/You know no place called/, out)
    refute_includes out, ANSI.strip(far.name)

    # a secret room in their own city: neither the way nor the name
    secret = @world.room("ad_kharn:drill_hall")
    c.explored.delete(secret.id)
    into = @world.rooms.flat_map { |x| x.exits.values.select { |ex| ex.to == secret.id } }
    into.each { |ex| ex.define_singleton_method(:hidden?) { true } }
    out = run_line(c, "guide route drill hall")
    assert_match(/You know no place called/, out)
    refute_includes out, "The Drill Hall"
    refute_match(/west \(2/, run_line(c, "guide route training"))
  end

  def test_a_barred_way_says_what_bars_it
    c = ad_char("Kael")
    r = mod("ADRoutes")
    go(c, "ad_kharn:muster_yard")
    to = @world.room("ad_kharn:drill_hall")
    into = @world.rooms.flat_map { |x| x.exits.values.select { |ex| ex.to == to.id } }
    into.each { |ex| ex.define_singleton_method(:closed?) { true }; ex.define_singleton_method(:locked?) { true } }
    way, what, note = r.find(c, @api, "training")
    assert_equal 1, way.blocked.size
    assert_match(/Barred.*locked/m, ANSI.strip(r.text(c, @api, way, what, note)))
  end

  # -- recommendations -----------------------------------------------------------------------------------

  def test_equipment_is_recommended_only_if_it_can_be_used_and_judged_by_use
    c = ad_char("Kael")
    @eco.set_balance(c, "drams", 10_000) if @eco.respond_to?(:set_balance)
    e = mod("ADRecommend").equipment(c, @api)
    assert_kind_of Hash, e
    (e[:carried] + e[:buy]).each do |x|
      item = x.is_a?(Hash) ? x[:item] || x[:proto] : x.first
      assert item
    end
    assert_match(/Judged by what it does for you, not by rank/, run_line(c, "recommend equipment"))
    c2 = ad_char("Weak", stats: { "intelligence" => 10, "perception" => 10 }, profs: %w[trading])
    out = run_line(c2, "recommend equipment")
    now = out[/You could buy now.*?(?=\n\n|Later)/m].to_s
    refute_match(/Dominion plate/, now)
  end

  def test_recommendations_tell_now_from_later
    c = ad_char("Kael")
    t = run_line(c, "recommend techniques")
    assert_match(/You can learn now.*Next, with more training/m, t)
    assert_match(/You could start now.*Later/m, run_line(c, "recommend proficiencies"))
    assert_match(/bond/, run_line(c, "recommend companion"))
    assert_match(/Suggestions for you/, run_line(c, "recommend"))
  end

  def test_quests_recommended_suit_every_way_of_playing
    c = ad_char("Kael")
    a = run_line(c, "quests recommended")
    assert_equal a, run_line(c, "guide quests")
    assert_match(/First Patrol/, a)
    kinds = CAPITALS.keys.flat_map { |civ| mod("ADQuests").list(ad_char("Q#{civ[0]}", civ: civ), @api).flat_map { |x| x[:styles] } }.map(&:to_s).uniq
    %w[combat exploration crafting gathering construction companions].each { |k| assert_includes kinds, k }
  end

  # -- the training ground ------------------------------------------------------------------------------------

  def test_every_capital_has_a_training_ground
    CAPITALS.each_value do |_, ground, _|
      kinds = @world.room(ground).npcs.map { |n| n.props&.dig("ad_training") }.compact.sort
      assert_equal %w[practice_post range_target sparring_frame], kinds, ground
    end
  end

  def test_training_measures_and_gives_nothing
    c = ad_char("Kael")
    go(c, "ad_kharn:drill_hall")
    play(1)
    before = [JSON.generate(c.to_h["skills"] || {}), c.quest_log["completed"].to_h.size, @g.resource_balance(c, "legacy"), @engine.economy.ledger.balance(c.id, "drams"), carried(c),
              @world.room("ad_kharn:drill_hall").npcs.size, JSON.generate((c.to_h["achievements"] || {}).to_a.sort_by(&:to_s).to_s)]
    weapon = @c.wielded_weapons(c).first
    wear = @g.view(weapon).durability_pct
    run_line(c, "kill post")
    play(30)
    run_line(c, "riving cut")
    play(6)
    out = run_line(c, "training")
    assert_match(/Damage\s*:?\s+\d+.* a second/, out)
    assert_match(/Accuracy/, out)
    assert_match(/Riving Cut\s+100%/, out)
    assert_match(/Spent\s*:?\s+4 stamina/, out)
    refute_match(/Defence/, out, "a post doesn't hit back")
    run_line(c, "training stop")
    refute @c.engaged?(c)
    after = [JSON.generate(c.to_h["skills"] || {}), c.quest_log["completed"].to_h.size, @g.resource_balance(c, "legacy"), @engine.economy.ledger.balance(c.id, "drams"), carried(c),
             @world.room("ad_kharn:drill_hall").npcs.size, JSON.generate((c.to_h["achievements"] || {}).to_a.sort_by(&:to_s).to_s)]
    assert_equal before, after
    assert_equal wear, @g.view(weapon).durability_pct, "and wears nothing out"
  end

  def test_a_target_cannot_be_beaten_nor_a_trainee
    c = ad_char("Kael")
    go(c, "ad_kharn:drill_hall")
    c.stats["strength"] = 5000.0 if c.stats.respond_to?(:[]=)
    run_line(c, "kill frame")
    play(120)
    run_line(c, "training stop")
    frame = c.room.npcs.find { |n| n.props&.dig("ad_training") == "sparring_frame" }
    assert frame, "still standing"
    assert_operator @rpg.resource_value(c, :health), :>, @rpg.resource_max(c, :health) * 0.4
    assert_match(/Defence/, run_line(c, "training"))
    assert_empty c.heard.grep(/Achievement earned: .*(kill|blood)/i)
  end

  def test_a_demonstration_and_the_companion_exercise
    c = ad_char("Kael")
    assert_match(/needs a target/, run_line(c, "training demo riving cut"))
    go(c, "ad_kharn:drill_hall")
    @engine.companions.companions_of(c).each { |x| @world.move_actor(x, c.room, silent: true) }
    out = run_line(c, "training demo riving cut")
    assert_match(/Costs.*4 stamina/, out)
    assert_match(/no technique called/, run_line(c, "training demo zzz"))
    bond = @engine.companions.companions_of(c).map { |x| JSON.generate(x.props || {}) }
    # (obedience is a roll; here it is controlled: it obeys)
    @engine.companions.rng = Object.new.tap { |r| r.define_singleton_method(:rand) { |*| 0.0 } }
    assert_match(/goes for/, run_line(c, "training companion"))
    play(12)
    assert_match(/Companion\s*:?\s+\d/, run_line(c, "training"))
    run_line(c, "training stop")
    assert_equal bond, @engine.companions.companions_of(c).map { |x| JSON.generate(x.props || {}) }
  end

  # -- comparing --------------------------------------------------------------------------------------------------

  def test_compare_shows_what_matters
    c = ad_char("Kael")
    give = ->(id) { @world.move_entity(@world.spawn_item(id, c), c) rescue @world.spawn_item(id, c) }
    give.("ad_armory:vibro_saber") if @world.prototype("ad_armory:vibro_saber")
    out = run_line(c, "compare saber")
    assert_match(/damage \(avg\)/, out)
    assert_match(/weight/, out)
    assert_match(/durability/, out)
    assert_match(/rank/i, out)
    assert_match(/Rank and price say little/, out)
    two = run_line(c, "compare saber greatblade")
    assert_match(/Comparison/, two)
    refute_match(/Now:/, two)
  end

  # -- protection -----------------------------------------------------------------------------------------------------

  def test_protection_ends_by_progress_and_never_reaches_a_wars_objectives
    c = ad_char("Kael")
    assert_match(/no other player can attack you/, run_line(c, "protection"))
    assert_match(/creatures, heat, thirst/, run_line(c, "protection"))
    why = @engine.warfare.participant_refusal(c, :capture)
    assert_match(/newcomer protection/, why)
    c.quest_log["completed"] = (1..8).to_h { |i| ["q#{i}", { "n" => 1 }] }
    @engine.events.publish(:quest_completed, actor: c, quest: "q8")
    refute mod("ADProtection").newcomer?(c)
    assert_nil @engine.warfare.participant_refusal(c, :capture)
    assert_match(/not protected/, run_line(c, "protection"))
  end

  def test_protection_can_be_given_up_and_finishing_the_guide_ends_it
    c = ad_char("Kael")
    run_line(c, "protection end")
    assert mod("ADProtection").newcomer?(c), "asked first"
    run_line(c, "protection end now")
    refute mod("ADProtection").newcomer?(c)
    d = ad_char("Dara")
    finish_chapter(d, "beyond")
    refute mod("ADProtection").newcomer?(d)
  end

  # -- the channel and mentors ------------------------------------------------------------------------------------------

  def test_the_newbie_channel_is_paced_and_moderated
    a = ad_char("Kael")
    b = ad_char("Mira")
    say = ->(c, t) { @engine.events.publish(:channel_message, channel: "newbie", actor: c, message: t).cancelled? }
    refute say.(a, "hello")
    assert say.(a, "hello again"), "one moment between two"
    assert say.(b, "x" * 400)
    assert_match(/permitted|Unknown|Huh/, run_line(a, "newbiemod mute Mira 5"))
    assert_match(/off the newbie channel for 5 minutes/, run_line(a, "newbiemod mute Mira 5", role: "admin"))
    assert say.(b, "let me talk")
    assert_match(/Mira: 5/, run_line(a, "newbiemod", role: "admin"))
    run_line(a, "newbiemod unmute Mira", role: "admin")
    refute say.(b, "thanks")
  end

  def test_mentors_volunteer_and_are_thanked_once_per_account
    m = ad_char("Tarn")
    n = ad_char("Kael")
    assert_match(/you need Adept/, run_line(m, "mentor on"))
    m.instance_variable_set(:@created_at, (Time.now - 86_400 * 30).utc.iso8601)
    @rpg.set_skill(m, "ad_swordsmanship", 400) if @rpg.respond_to?(:set_skill)
    m["ad_mentor"] = { "on" => true }
    assert_match(/Tarn/, run_line(n, "mentor"))
    run_line(n, "mentor ask tarn")
    assert_match(/mentor accept kael/, m.heard.join("\n"))
    run_line(m, "mentor accept kael")
    assert_equal "Tarn", n["ad_mentee"]["by"]
    %w[beginning survive combat].each { |ch| finish_chapter(n, ch) }
    assert_equal 1, m["ad_mentor"]["n"]
    finish_chapter(n, "growth")
    assert_equal 1, m["ad_mentor"]["n"], "once"

    # the same account again, and the mentor's own
    alt = ad_char("Kaeltwo")
    alt.account_name = n.account_name
    mod("ADNewcomers").credit!(m, alt.account_name.downcase, @api)
    assert_equal 1, m["ad_mentor"]["n"]
    own = ad_char("Mine")
    own.account_name = m.account_name
    assert_match(/can't mentor yourself/, run_line(own, "mentor ask tarn"))
    run_line(m, "mentor end kael")
    assert_nil n["ad_mentee"]["by"]
    assert_empty Array(m["ad_mentor"]["with"])
  end

  # -- afterwards --------------------------------------------------------------------------------------------------------

  def test_a_defeat_is_explained
    c = ad_char("Kael")
    assert_match(/no defeat on record/, run_line(c, "aftermath"))
    foe = ad_char("Raider")
    comp = Struct.new(:components, :attacker, :controller, :act)
    defn = Struct.new(:name)
    act = Struct.new(:defn)
    af = mod("ADAftermath")
    af.note(c, comp.new([{ "type" => "slashing", "final" => 30.0 }, { "type" => "thermal", "final" => 10.0 }], foe, nil, act.new(defn.new("Riving Cut"))), 40.0, @api)
    @rpg.set_resource(c, :hydration, 10)
    af.record!(c, foe, @api)
    out = run_line(c, "aftermath")
    assert_match(/Raider, with Riving Cut/, out)
    assert_match(/30 slashing, 10 thermal/, out)
    assert_match(/short of water/, out)
    assert_match(/Drink before you fight/i, out)
    assert_match(/You keep what you carry/, out)
    refute_match(/What happened/, run_line(c, "score"))
  end

  def test_someone_back_after_days_is_told_where_they_were
    c = ad_char("Kael")
    c.heard.clear
    c.last_login = (Time.now - 10 * 86_400).utc.iso8601
    @engine.events.publish(:character_login, character: c)
    play(3)
    assert_match(/Where you left off.*10 days away/, c.heard.join("\n"))
    c.heard.clear
    run_line(c, "assistance off")
    @engine.events.publish(:character_login, character: c)
    play(3)
    refute_match(/Where you left off/, c.heard.join("\n"))
    assert_match(/Where you left off/, run_line(c, "recap"))
  end

  # -- kept ---------------------------------------------------------------------------------------------

  def test_everything_is_kept_over_a_restart_and_a_copyover
    c = ad_char("Kael")
    %w[equipment heirloom mastery techniques companions].each { |l| run_line(c, l) }
    run_line(c, "score stats")
    run_line(c, "assistance standard")
    c["ad_newbie_mute"] = Time.now.to_f + 900
    run_line(c, "guide skip") # (chapter two)
    had = [guide(c), mod("ADAssist").level(c), c["ad_newcomer_until"], carried(c)]
    [false, true].each do |hot|
      ad_restart(hot: hot)
      c = ad_load("Kael")
      assert_equal had, [guide(c), mod("ADAssist").level(c), c["ad_newcomer_until"], carried(c)], "hot: #{hot}"
      assert mod("ADNewcomers").muted?(c)
      refute(c.heard.any? { |h| h.include?("You receive") })
      assert_equal 3, @world.room("ad_kharn:drill_hall").npcs.count { |n| n.props&.dig("ad_training") }, "no target is doubled"
      assert_equal 1, @world.room("ad_kharn:muster_yard").npcs.count { |n| n.proto_id == "ad_welcome:guide_kharn" }
    end
  end

  def test_a_world_made_before_gets_the_guides_and_grounds
    ad = File.join(@root, "content", "ashen_dominion", "world", "ad_welcome.json")
    kept = File.read(ad)
    @engine.shutdown!
    FileUtils.rm_rf(Dir[File.join(@root, "{data,world}*")])
    FileUtils.rm(ad)
    ad_boot
    assert_empty @world.room("ad_kharn:drill_hall").npcs.select { |n| n.props&.dig("ad_training") }
    c = ad_char("Kael")
    @engine.save_all!
    @engine.shutdown!
    File.write(ad, kept)
    ad_boot
    CAPITALS.each_value do |room, ground, id|
      assert(@world.room(room).npcs.any? { |n| n.proto_id == "ad_welcome:#{id}" }, room)
      assert_equal 3, @world.room(ground).npcs.count { |n| n.props&.dig("ad_training") }, ground
    end
    assert ad_load("Kael")
    assert c
  end

  def test_consider_says_how_hard_a_fight_would_be
    c = ad_char("Kael")
    go(c, "ad_wastes:crossroads")
    c.heard.clear
    run_line(c, "consider scavenger")
    assert_match(/easy fight|its match|hard fight/, c.heard.join)
    go(c, "ad_wastes:bone_flats")
    c.heard.clear
    run_line(c, "consider alpha")
    assert_match(/An elite/, c.heard.join)
  end

  def test_dry_food_is_eaten_and_costs_a_little_water
    c = ad_char("Kael")
    was = @rpg.resource_value(c, :hydration).to_f
    n = carried(c)
    assert_match(/You eat/, run_line(c, "eat ration"))
    assert_equal n - 1, carried(c)
    assert_operator @rpg.resource_value(c, :hydration).to_f, :<, was
  end

  # -- for screen readers ---------------------------------------------------------------------------------------------------

  def test_a_screen_reader_gets_words
    c = ad_char("Kael")
    Presentation::Prefs.set(@engine, c, "screenreader", "on")
    assert @api.format(c).sr?
    %w[guide assistance recommend protection training mentor recap].each do |l|
      refute_match(/[█░✘✔─┌│]/, run_line(c, l), l)
    end
    run_line(c, "score stats")
    assert_match(/Look over your statistics: done/, run_line(c, "guide"))
  end
end
