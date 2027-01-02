# frozen_string_literal: true

require_relative "../triggers_support"

# Conditions that can be combined (docs/CONDITIONS.md).
class TestConditions < Minitest::Test
  include TriggersSupport

  E = YamiMUD::Conditions::Expression

  def write(text) = E.write(E.parse(text))

  # -- the language ------------------------------------------------------------------------

  def test_not_binds_before_and_and_before_or
    assert_equal "(item:a:card and skill:hacking>=40) or faction:union>=200", write("item:a:card and skill:hacking >= 40 or faction:union >= 200")
    assert_equal "item:a:card and (skill:hacking>=40 or faction:union>=200)", write("item:a:card and (skill:hacking>=40 or faction:union>=200)")
    assert_equal "(not flag:x and flag:y) or flag:z", write("not flag:x and flag:y or flag:z")
    assert_equal "not (flag:x and flag:y)", write("!(flag:x & flag:y)")
    assert_equal "flag:a or (flag:b and not flag:c)", write("flag:a || flag:b && !flag:c")
  end

  def test_what_is_written_reads_back_the_same
    ["flag:a", "not flag:a", "light>=30", "money>=5", "indoors", "companion", "(flag:a or flag:b) and not (flag:c and flag:d)",
     "item:a:card>=3 or resource:health<50%", "time:8-18 and weather:rain"].each do |t|
      tree = E.parse(t)
      assert_equal tree, E.parse(E.write(tree)), t
    end
  end

  def test_lists_and_objects_say_the_same_as_text
    want = E.parse("flag:a and (flag:b or not flag:c)")
    assert_equal want, E.parse(["flag:a", { "any" => ["flag:b", { "not" => "flag:c" }] }])
    assert_equal want, E.parse('["flag:a", {"any": ["flag:b", {"not": "flag:c"}]}]')
    assert_equal want, E.parse({ "all" => ["flag:a", { "any" => ["flag:b", "!flag:c"] }] })
  end

  def test_mistakes_are_explained_and_nothing_is_ever_run
    { "" => /empty/, "flag:a flag:b" => /join 'flag:b' with/, "(flag:a" => /'\)' is missing/, "flag:a)" => /a '\)' too many/,
      "and flag:a" => /missing before/, "flag:a and" => /ends too soon/, "skil:hacking>=3" => /did you mean skill/,
      "system('ls')" => /system|kind:value/, "`ls`" => /kind:value/, "flag:a; exit" => /kind:value/, "{\"all\": []}" => /empty/,
      "{broken" => /valid JSON/, "chance:200" => /0 to 100/, "stat:strength" => /write stat/, "role:king" => /roles are/,
      "territory:king" => /one of/ }.each do |text, msg|
      e = assert_raises(ValidationError, text) { Conditions.compile(text) }
      assert_match msg, e.message, text
    end
    assert_raises(ValidationError) { Conditions.compile("#{'(' * 30}flag:a#{')' * 30}") }
    assert_raises(ValidationError) { Conditions.compile((["flag:a"] * 60).join(" and ")) }
    assert_raises(ValidationError) { Conditions.compile("flag:#{'a' * 2000}") }
  end

  def test_random_text_never_breaks_the_reader
    rng = Random.new(20_270_101)
    bits = ["flag:a", "and", "or", "not", "(", ")", "!", "&&", "|", ">=", "3", "item:", ":", "\"", "{", "}", "[", "]", "#{1}", "%", "é", "\0", "skill:x>=2"]
    2000.times do
      text = Array.new(rng.rand(1..12)) { bits.sample(random: rng) }.join(rng.rand < 0.5 ? " " : "")
      begin
        Conditions.compile(text)
      rescue ValidationError
        nil
      end
    end
    pass
  end

  # -- asking ----------------------------------------------------------------------------------

  def test_the_bunker
    boot
    ann = player
    proto("access_card")
    cond = "item:t:access_card and skill:swordsmanship>=40 or faction:guild>=200"
    r = @cond.ask(cond, actor: ann)
    refute r.met
    words = @cond.refusal(r)
    assert_match(/access card/, words)
    assert_match(/standing 200 with guild \(yours is 0\)/i, words)
    assert_match(/, or /, words)

    item("access_card", into: ann)
    refute @cond.met?(cond, actor: ann), "the card alone is not enough"
    @engine.rpg.learn_skill(ann, "swordsmanship", start: 45, force: true)
    assert @cond.met?(cond, actor: ann)

    bea = player("Bea")
    bea.adjust_reputation("guild", 250)
    assert @cond.met?(cond, actor: bea), "or the faction's leave"
  end

  def test_kinds
    boot
    ann = player
    ann.set_flag("veteran")
    item("token", into: ann)
    item("token", into: ann)
    { "flag:veteran" => true, "flag:rookie" => false, "item:t:token" => true, "item:t:token>=2" => true, "item:t:token>=3" => false,
      "item:t:token=2" => true, "stat:strength>=1" => true, "stat:strength>=100000" => false, "room:t:a" => true, "room:t:b" => false,
      "money>=0" => true, "money>=5" => false, "party>=1" => true, "party>=2" => false, "player" => true, "fighting" => false,
      "companion" => false, "vehicle" => false, "indoors" => false, "chance:100" => true, "chance:0" => false,
      "role:admin" => false, "quest:none" => false, "achievement:none" => false, "pass:vault" => false,
      "here:t:lever" => false, "light>=0" => true, "state:flooded" => false, "transformation:wolf" => false,
      "territory:controller" => false, "controls:nowhere" => false, "timer:none" => false, "affinity>=1" => false }.each do |text, want|
      assert_equal want, @cond.met?(text, actor: ann), text
    end
    @engine.environment.set_condition("room:t:a", "flooded")
    item("lever")
    assert @cond.met?("state:flooded and here:t:lever", actor: ann)
    @engine.environment.set_time("default", hour: 12)
    assert @cond.met?("time:8-18 and not phase:night", actor: ann)
    refute @cond.met?("time:22-5", actor: ann)
  end

  def test_every_kind_can_be_asked_about_nobody
    boot
    Conditions.all_kinds.each do |k|
      text = k.usage.split(" or time").first.gsub(/\[[^\]]*\]/, "").sub("<area:key>", "t:a").sub("<prototype>", "t:x").sub("<prototype>=<state>", "t:x=on")
              .sub("<class or tag>", "x").sub("<percent>", "5").sub("<who>", "members").sub("<from>-<to>", "1-2").sub("<role>", "admin").sub(">=<n>", ">=1").gsub(/<[a-z ]+>/, "x")
      r = @cond.ask(text)
      assert_nil r.error, "#{k.id}: #{text}"
    end
  end

  def test_asking_changes_nothing
    boot
    ann = player
    before = JSON.generate(ann.to_h)
    mutations = @world.mutations
    Conditions.all_kinds.each { |k| @cond.ask("#{k.id}:x>=1", actor: ann) }
    assert_equal before, JSON.generate(ann.to_h)
    assert_equal mutations, @world.mutations
  end

  def test_staff_see_every_part_and_players_no_secrets
    boot
    ann = player
    r = @cond.ask("flag:chosen_one and item:t:a_card", actor: ann)
    assert_equal "You need a card.", @cond.refusal(r), "a flag's name is not told"
    lines = @cond.preview(r).map { |l| ANSI.strip(l) }
    assert_equal 3, lines.size
    assert_match(/no\s+flag:chosen_one \(not told to players\)/, lines[1])
    assert_nil @cond.refusal(@cond.ask("flag:chosen_one", actor: ann))
  end

  # -- names ---------------------------------------------------------------------------------------

  def test_named_conditions
    boot
    ann = player
    record("condition", "cleared", { "when" => "flag:cleared or role:admin", "message" => "The guard shakes his head." })
    record("condition", "vault", { "when" => "condition:cleared and item:t:card" })
    proto("card")
    r = @cond.ask("condition:vault", actor: ann)
    refute r.met
    assert_equal "The guard shakes his head.", @cond.refusal(r)
    ann.set_flag("cleared")
    assert_equal "You need a card.", @cond.refusal(@cond.ask("condition:vault", actor: ann))
    item("card", into: ann)
    assert @cond.met?("condition:vault", actor: ann)
  end

  def test_a_condition_that_asks_for_itself_does_not_hold
    boot
    record("condition", "x", { "when" => "condition:y" })
    record("condition", "y", { "when" => "not condition:x" })
    assert_match(/asks for itself/, @cond.find("x").error)
    refute @cond.met?("condition:x", actor: player)
  end

  # -- the same everywhere ---------------------------------------------------------------------------

  def test_exits
    boot
    ann = player
    proto("card")
    ex = @a.get_exit("east")
    ex.requires = "item:t:card and not flag:banned"
    assert_equal ["item:t:card and not flag:banned"], ex.requires
    assert_equal "You need a card.", type(ann, "east").lines.first.strip
    item("card", into: ann)
    type(ann, "east")
    assert_equal @b, ann.room
    # as before: plain kinds separated by spaces, with the same words
    @b.get_exit("east").requires = "flag:key time:!night"
    assert_equal %w[flag:key time:!night], @b.get_exit("east").requires
    @engine.environment.set_time("default", hour: 12)
    assert_match(/Something prevents you/, type(ann, "east"))
    ann.set_flag("key")
    type(ann, "east")
    assert_equal @c, ann.room
    assert_raises(ValidationError) { ex.requires = "item:t:card and" }
    assert_raises(ValidationError) { ex.requires = "karma:3" }
  end

  # As a builder types it: a combined condition is one entry, spaces and all.
  def test_an_exit_s_conditions_through_the_editor
    boot
    field = Building::Forms.exit.find { |f| f.name == "requires" }
    ex = @a.get_exit("east")
    set = ->(v) { field.set.call(ex, v, nil); ex.requires }
    assert_equal ["(flag:clerk and player) or role:builder"], set.("(flag:clerk and player) or role:builder")
    assert_equal ["not flag:banned"], set.("not  flag:Banned")
    assert_equal ["not flag:banned", "time:night"], set.("+time:night"), "a plain one beside it"
    assert_equal ["(not flag:banned) and time:night"], field.get.call(ex), "shown as it may be written back"
    assert_equal ["(not flag:banned) and time:night"], set.(field.get.call(ex).join(" "))
    assert_equal ["time:night"], set.("= time:night")
    assert_equal ["time:night", "flag:a or flag:b"], set.("+ flag:a or flag:b")
    assert_equal ["time:night"], set.("- flag:a or flag:b")
    assert_equal ["time:night", "skill:hacking>=40"], set.("time:night skill:hacking >= 40"), "a list as ever"
    assert_equal ["time:night"], set.("-skill:hacking>=40")
    assert_equal [], set.("none")
    set.("time:night")
    assert_raises(ValidationError) { set.("(flag:a or flag:b") }
    assert_equal ["time:night"], ex.requires, "a mistake changes nothing"
  end

  # The draft checker reads a combined condition part by part: it neither
  # takes "clerk or flag:x" for the name of a role (which would have kept the
  # area from being published) nor misses what does not exist.
  def test_the_area_checker_reads_combined_conditions
    boot
    proto("card")
    record("condition", "card_or_rank", { "when" => "item:t:card or faction:guild>=10" })
    ex = @a.get_exit("east")
    check = lambda do |v|
      ex.requires = v
      r = Building::Validator.new(@engine).validate(@a.area)
      [r.errors, r.warnings].map { |l| l.grep(/east/).grep_v(/no way back/) }
    end
    ["role:builder or flag:x", "(item:t:card and player) or fighting", "player", "fighting", "condition:card_or_rank",
     "not condition:card_or_rank and time:night", "time:night", "item:!t:card"].each { |v| assert_equal [[], []], check.(v), v }
    _, w = check.("item:t:nothing and role:builder")
    assert_match(/requires item: no prototype t:nothing/, w.join)
    _, w = check.("flag:x or condition:nobody")
    assert_match(/nothing is called nobody/, w.join)
    _, w = check.("condition:nobody")
    assert_match(/no condition 'nobody'/, w.join)
  end

  def test_the_studio_s_preview_of_a_conversation
    boot
    d = { "start" => "hi", "nodes" => { "hi" => { "text" => "Well?", "choices" => [
      { "text" => "both", "if" => ["flag:a and money >= 5"] }, { "text" => "either", "if" => ["flag:b or not item:t:card"] },
      { "text" => "plain", "if" => ["!flag:b", "faction:guild>=10"] }, { "text" => "broken", "if" => ["(flag:a or"] }
    ] } } }
    open = ->(state) { Studio::Preview.new(@engine, d, state).run(nil, [])["choices"].select { |c| c["available"] }.map { |c| c["text"] } }
    assert_equal %w[either], open.({})
    assert_equal %w[both either], open.({ "flags" => %w[a b], "money" => 5, "items" => ["t:card"] })
    assert_equal %w[plain], open.({ "flags" => %w[a], "items" => ["t:card"], "factions" => { "guild" => 10 } })
  end

  def test_not_equal
    boot
    ann = player
    assert @cond.met?("item:t:card != 1", actor: ann)
    item("card", into: ann)
    refute @cond.met?("item:t:card!=1", actor: ann)
    assert @cond.met?("item:t:card=1 and item:t:card != 2", actor: ann)
  end

  # A quest's requirement was cut at 120 characters, without a word.
  def test_a_long_requirement_of_a_quest_is_kept_whole
    boot
    long = (1..20).map { |i| "flag:a_rather_long_name_#{i}" }.join(" or ")
    assert_operator long.length, :>, 500
    data = Records.check("quest", { "name" => "Errand", "requires" => "#{long} | role:player" })
    assert_equal [long, "role:player"], data["requires"]
    e = assert_raises(ValidationError) { Records.check("quest", { "name" => "Errand", "requires" => "flag:#{'x' * 1100}" }) }
    assert_match(/longer than 1000/, e.message)
  end

  def test_a_named_condition_on_an_exit_saves_and_loads
    boot
    record("condition", "card_or_rank", { "when" => "item:t:card or faction:guild>=10" })
    ex = @a.get_exit("east")
    ex.requires = "condition:card_or_rank"
    again = Exit.from_h(JSON.parse(JSON.generate(ex.to_h)))
    assert_equal ["condition:card_or_rank"], again.requires
    ann = player
    assert_match(/You need card or standing 10 with guild/i, type(ann, "east"))
    ann.adjust_reputation("guild", 10)
    type(ann, "east")
    assert_equal @b, ann.room
  end

  # Releases before 1.3.0 refuse to load a world with a condition they can't
  # read; they find a way that is shut instead, so a rollback still starts.
  def test_an_older_release_finds_the_way_shut
    boot
    ex = @a.get_exit("east")
    ex.requires = ["time:night", "item:t:card or flag:clerk"]
    h = JSON.parse(JSON.generate(ex.to_h))
    assert_equal ["time:night", Exit::LATER], h["requires"], "only what it can read"
    h["requires"].each { |c| assert Exit.plain(c), c }
    assert_equal ["time:night", "item:t:card or flag:clerk"], Exit.from_h(h).requires, "nothing is lost here"
    # saved by the older release, which kept only what it knows
    back = Exit.from_h(h.except("asks"))
    @a.add_exit(back)
    ann = player
    assert_match(/prevents you/, type(ann, "east"), "shut, not open")
    assert_same @a, ann.room
    ex.requires = ["time:night"]
    assert_equal({ "requires" => ["time:night"] }, ex.to_h.slice("requires", "asks"), "a plain one is written as ever")
  end

  def test_mechanisms_dialogue_quests_and_equipment
    boot
    ann = player
    proto("card")
    lever = item("lever", mechanism: { "states" => %w[off on], "actions" => { "pull" => { "to" => "on", "requires" => ["item:t:card or flag:master"] } } })
    assert_match(/You can't pull a lever \(a card\)/i, type(ann, "pull lever"))
    ann.set_flag("master")
    type(ann, "pull lever")
    assert_equal "on", @engine.interactions.state_of(lever)

    assert_raises(ValidationError) { Gameplay::Dialogue.check_condition!("flag:a and") }
    turn = Gameplay::Dialogue::Turn.new(player: ann, npc: npc("clerk"), dialogue: "d", node: "n", system: @engine.gameplay)
    dia = @engine.gameplay.dialogue
    assert dia.met?(turn, "flag:master and not item:t:card")
    refute dia.met?(turn, "flag:master and item:t:card")
    assert dia.met?(turn, "!flag:nobody")

    record("quest", "errand", { "name" => "Errand", "requires" => "flag:master and item:t:card>=2 | !flag:banned", "objectives" => "flag:done" })
    q = @engine.gameplay.quests.get("errand")
    assert_match(/2 x a card \(you have 0\)/, @engine.gameplay.quests.refusal(ann, q))
    2.times { item("card", into: ann) }
    assert_nil @engine.gameplay.quests.refusal(ann, q)

    ok, = Gear::Conditions.check(@engine, ann, { "when" => "item:t:card and flag:master" })
    assert ok
    ok, why = Gear::Conditions.check(@engine, ann, { "when" => "flag:master and item:t:key" })
    refute ok
    assert_equal "key", why
    record("condition", "trusted", { "when" => "item:t:card" })
    assert Gear::Conditions.met?(@engine, ann, { "condition" => "trusted" })
  end

  def test_a_packs_own_kind
    root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), root)
    dir = File.join(root, "content", "kindly")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "pack.rb"), <<~RUBY)
      condition_kind :karma do
        usage "karma>=<n>"
        help "how good they have been"
        met { |c, value| [c.actor && c.actor["karma"].to_i >= value[/\\d+/].to_i, "a better conscience"] }
      end
      condition(:saintly) { set :when, "karma>=10"; message "Only the good may pass." }
    RUBY
    @root = root
    boot(packs: PACKS + %w[kindly])
    ann = player
    assert_equal "Only the good may pass.", @cond.refusal(@cond.ask("condition:saintly", actor: ann))
    ann["karma"] = 12
    assert @cond.met?("karma>=10 and condition:saintly", actor: ann)
  end
end
