# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"
require "yaml"

# (1.0.12) Ashen Dominion character creation: four freely chosen
# proficiencies, two rolled passives (each with its own 50/35/15 rarity
# roll), the introductory abilities the statistics allow, a kit with nothing
# twice, setup that is atomic and never repeats, persistence, the optional
# one-time update for older characters, and the settings' checks
# (docs/games/ASHEN_DOMINION.md#creation, data/settings.yml `creation`).
class TestAdCreation < Minitest::Test
  include AshenDominionSupport

  def step(id) = @engine.content.all(:chargen_step).find { |d| d.id == id }

  # The pack's own modules, through one of its blocks (they live in its
  # evaluation context, not at the top level).
  def pack(name) = step(:ad_confirm).hooks.values.first.binding.eval(name)

  def settings_path = File.join(@root, "content", "ashen_dominion", "data", "settings.yml")

  def configure!(&)
    s = YAML.safe_load_file(settings_path)
    yield s
    File.write(settings_path, YAML.dump(s))
  end

  def profs_data = ad_data("proficiencies").reject { |k, _| k == "general" }.values.reduce({}, :merge)
  def passives_data = ad_data("passives")
  def rarity_of = passives_data.flat_map { |r, l| l.map { |p| [p["id"], r] } }.to_h

  def act(c, line)
    s = c.session
    s.lines.clear
    verb, args = line.split(" ", 2)
    cmd = @engine.commands.lookup(verb, s.account.role) or return "Huh?"
    ctx = YamiMUD::Commands::Context.new(engine: @engine, session: s, actor: c, command: cmd, verb: verb, args: args.to_s)
    @engine.dispatcher.execute(ctx)
    s.lines.join("\n")
  end

  # -- proficiencies -------------------------------------------------------------------------------------

  def test_four_distinct_proficiencies_from_any_civilization
    ad_boot
    all = profs_data.keys
    assert_equal 58, all.size # (1.0.13; 33 before)
    ad_data("civilizations").each do |civ, cdef|
      c = YamiMUD::Character.new(id: "c-#{civ}", name: civ.capitalize, account_name: civ)
      step(:ad_civilization).call(:handle, nil, c, cdef["name"])
      others = (all - Array(cdef["specialties"])).first(4)
      assert_equal 4, others.size
      names = others.map { |id| profs_data[id]["name"] || id.split("_").map(&:capitalize).join(" ") }
      # one at a time, then the fourth finishes
      names.first(3).each_with_index do |n, i|
        assert_match(%r{#{i + 1}/4}, step(:ad_proficiencies).call(:handle, nil, c, n))
      end
      assert_equal true, step(:ad_proficiencies).call(:handle, nil, c, names.last), "#{civ}: none of its specialties, all allowed"
      assert_equal others, c["ad"]["proficiencies"]
    end
    c = YamiMUD::Character.new(id: "c-dupe", name: "Dupe", account_name: "dupe")
    step(:ad_civilization).call(:handle, nil, c, "1")
    assert_match(/named twice/, step(:ad_proficiencies).call(:handle, nil, c, "mining, mining, hacking, trading"))
    assert_match(/choose 4 in all/, step(:ad_proficiencies).call(:handle, nil, c, "1 2 3 4 5"))
    assert_nil c["ad"]["proficiencies"], "five is not four"
    assert_match(/Choose 4 more/, step(:ad_proficiencies).call(:handle, nil, c, "done"))
    info = step(:ad_proficiencies).call(:handle, nil, c, "info sniper mastery")
    assert_match(/Heartseeker|Long Shot|Marked Target/, info)
    assert_match(/needs perception/, info, "an introductory ability's requirement")
    assert_match(/Learned later/, info, "advanced abilities are not starting ones")
  end

  def test_confirmation_shows_ready_and_unmet_abilities
    ad_boot
    c = YamiMUD::Character.new(id: "c-sum", name: "Summa", account_name: "summa")
    step(:ad_civilization).call(:handle, nil, c, "1")
    assert_equal true, step(:ad_proficiencies).call(:handle, nil, c, "sniper mastery, hacking, mining, trading")
    assert_equal true, step(:ad_statistics).call(:handle, nil, c, "strength 10 durability 10")
    step(:ad_companion).call(:handle, nil, c, "1")
    step(:ad_heirloom).call(:handle, nil, c, "1")
    text = step(:ad_confirm).call(:prompt, nil, c)
    assert_match(%r{4/4}, text)
    assert_match(/ready/, text)
    assert_match(/not yet.*needs/, text, "an unmet requirement is shown with what it needs")
    assert_match(/2 passive gifts/, text)
    assert_match(/homestead/, text)
    assert_match(/Handbook/, text)
  end

  # -- passives ------------------------------------------------------------------------------------------

  def test_two_distinct_passives_from_a_pool_of_all_four_proficiencies
    ad_boot
    ap = pack("ADPassives")
    profs = %w[trading animal_handling hacking spear_mastery]
    pool = ap.pool(profs).values.flatten.map { |p| p["id"] }
    passives_data.values.flatten.each do |p|
      opens = p["any"] || (Array(p["proficiencies"]) & profs).any?
      assert_equal opens, pool.include?(p["id"]), "#{p['id']}: in the pool exactly when one of the four opens it"
    end
    %w[bargainer beast_friend packet_sniffer sandwalker].each { |id| assert_includes pool, id, "each of the four proficiencies adds its own" }
    c = ad_char("Pair", profs: profs)
    ids = ad_state(c)["passives"]
    assert_equal 2, ids.size
    assert_equal 2, ids.uniq.size
    ids.each { |id| assert_includes pool, id }
  end

  def test_each_passive_rolls_its_own_rarity_by_the_configured_weights
    ad_boot
    cr = pack("ADCreation")
    rng = Random.new(1)
    n = 20_000
    counts = Hash.new(0)
    n.times { counts[cr.roll_rarity(rng)] += 1 }
    assert_in_delta 0.50, counts["common"].to_f / n, 0.015
    assert_in_delta 0.35, counts["rare"].to_f / n, 0.015
    assert_in_delta 0.15, counts["legendary"].to_f / n, 0.015
    # two independent rolls: every combination happens, two legendaries included
    pairs = Hash.new(0)
    profs = %w[desert_survival hacking mining unarmed_combat] # (every rarity has several here)
    3000.times { pairs[cr.roll_passives(profs, 2, rng).map { |r| r[:rolled] }.sort] += 1 }
    [%w[common common], %w[common rare], %w[common legendary], %w[rare rare], %w[legendary rare], %w[legendary legendary]].each do |combo|
      assert_operator pairs[combo.sort], :>, 0, "#{combo.join(' + ')} can be rolled"
    end
    assert_in_delta 0.15 * 0.15, pairs[%w[legendary legendary]].to_f / 3000, 0.012, "independent: about 2% roll two legendaries"
    two = nil
    500.times { (r = cr.roll_passives(profs, 2, rng)).all? { |x| x[:passive]["rarity"] == "legendary" } and (two = r) and break }
    assert two, "two legendary passives can be obtained"
    assert_equal 2, two.map { |x| x[:passive]["id"] }.uniq.size
  end

  def test_an_empty_rarity_falls_back_to_the_next_one_down
    configure! { |s| s["creation"]["passive_rarity"] = { "common" => 0, "rare" => 0, "legendary" => 100 } }
    ad_boot
    cr = pack("ADCreation")
    profs = %w[trading animal_handling construction manufacturing] # (no legendary of their own: only the two open to all)
    legendary = pack("ADPassives").pool(profs)["legendary"].map { |p| p["id"] }
    assert_equal %w[aetherborn second_dawn].sort, legendary.sort
    got = cr.roll_passives(profs, 4, Random.new(3))
    assert_equal %w[legendary legendary rare rare], got.map { |r| r[:passive]["rarity"] }, "legendary until none is left, then rare"
    assert(got.all? { |r| r[:rolled] == "legendary" })
    assert_equal 4, got.map { |r| r[:passive]["id"] }.uniq.size
  end

  def test_a_second_legendary_can_be_turned_off
    configure! do |s|
      s["creation"]["passive_rarity"] = { "common" => 0, "rare" => 0, "legendary" => 100 }
      s["creation"]["allow_multiple_legendary_passives"] = false
    end
    ad_boot
    got = pack("ADCreation").roll_passives(%w[desert_survival hacking mining unarmed_combat], 2, Random.new(5))
    assert_equal %w[legendary rare], got.map { |r| r[:passive]["rarity"] }
  end

  def test_every_combination_of_four_proficiencies_can_receive_two_passives
    ad_boot
    ap = pack("ADPassives")
    ids = profs_data.keys
    smallest = nil
    ids.combination(4).each do |combo|
      n = ap.pool(combo).values.sum(&:size)
      smallest = n if smallest.nil? || n < smallest
      flunk "#{combo.join(', ')}: only #{n}" if n < 2
    end
    assert_operator smallest, :>=, 13, "the passives open to everyone are always there"
  end

  # Every pair of passives on one character: each modifier once, by its own
  # id; bonuses of the same kind add up to their limits; flags once.
  def test_every_pair_of_passives_combines_without_duplicating_or_exceeding
    ad_boot
    ap = pack("ADPassives")
    c = ad_char("Pairs", profs: %w[mining hacking trading animal_handling])
    all = passives_data.flat_map { |r, l| l.map { |p| p.merge("rarity" => r) } }
    assert_equal 45, all.size
    assert_equal [25, 13, 7], %w[common rare legendary].map { |r| passives_data[r].size }
    lim = ad_data("settings").dig("passives", "limits")
    all.combination(2).each do |a, b|
      c["ad"] = c["ad"].merge("passives" => [a["id"], b["id"]], "passive" => a["id"])
      ap.apply(c, @api)
      mods = c.stats.modifiers.select { |m| m.source == "ad_passive" }
      assert_equal Array(a["mods"]).size + Array(b["mods"]).size, mods.size, "#{a['id']} + #{b['id']}"
      assert_equal mods.size, mods.map(&:id).uniq.size, "#{a['id']} + #{b['id']}: no modifier twice"
      sv = ap.survival(c)
      %w[heat sand toxic aether].each { |k| assert_operator sv[k].to_f, :<=, lim["protection"], "#{a['id']} + #{b['id']}: #{k}" }
      assert_operator sv["hydration_decay"].to_f, :>=, lim["hydration_decay"]
      %w[mining salvaging prospecting medicine hacking].each { |sk| assert_operator ap.xp_bonus(c, sk), :<=, lim["xp"] }
    end
    # the same passive twice applies once
    c["ad"] = c["ad"].merge("passives" => %w[thick_hide thick_hide])
    ap.apply(c, @api)
    assert_equal 1, c.stats.modifiers.count { |m| m.source == "ad_passive" }
    # no op multiplies: passives add (and percentages add, not compound)
    assert(all.flat_map { |p| Array(p["mods"]) }.all? { |m| %w[add percent].include?(m["op"] || "add") })
  end

  # Two legendaries that answer the same event: each once, no loop.
  def test_legendary_mechanics_together_neither_loop_nor_repeat
    ad_boot
    c = ad_char("Legend", profs: %w[unarmed_combat swordsmanship desert_survival healing])
    c["ad"] = c["ad"].merge("passives" => %w[second_dawn mirage_step], "passive" => "second_dawn")
    pack("ADPassives").apply(c, @api)
    max = @rpg.resource_max(c, :health).to_f
    @rpg.set_resource(c, :health, (max * 0.1).floor)
    srand(1)
    5.times { @engine.events.publish(:combat_damage_applied, target: c, outcome: nil) }
    assert_in_delta (max * 0.1).floor + (max * 0.4), @rpg.resource_value(c, :health).to_f, 1.0, "Second Dawn once, not five times"
    assert_equal 1, c.heard.count { |l| l.include?("second dawn") }
  end

  # -- abilities, kit, setup -------------------------------------------------------------------------------

  def test_introductory_abilities_follow_statistics_and_advanced_ones_wait
    ad_boot
    profs = %w[swordsmanship heavy_weapons sniper_mastery mining]
    strong = ad_char("Able", profs: profs, stats: { "strength" => 10, "perception" => 10 })
    starters = profs.flat_map { |p| profs_data[p]["abilities"].select { |a| a["starter"] } }
    advanced = profs.flat_map { |p| profs_data[p]["abilities"].reject { |a| a["starter"] } }
    starters.each do |a|
      met = Hash(a["requires"]).all? { |st, min| @rpg.value(strong, st).to_f >= min }
      assert_equal met, known?(strong, a["id"]), "#{a['id']}: known exactly when its requirements are met"
    end
    assert_operator ad_state(strong)["abilities"].size, :>, 4, "more than the old four: up to eight"
    assert_operator ad_state(strong)["abilities"].size, :<=, 8
    advanced.each { |a| refute known?(strong, a["id"]), "#{a['id']} (#{a['rank']}) is learned from trainers, not given" }
    # a weak character: general abilities make up the minimum
    weak = ad_char("Weak", profs: %w[sniper_mastery hacking telekinesis heavy_weapons], stats: { "durability" => 10, "speed" => 10 })
    assert_operator ad_state(weak)["abilities"].size, :>=, 4
  end

  def test_the_kit_gives_each_item_once
    ad_boot
    c = ad_char("Kitted", profs: %w[rifle_mastery sniper_mastery pistol_mastery heavy_weapons])
    protos = c.items.map(&:proto_id)
    %w[ad_catalog:collective_carbine ad_catalog:longshot_rifle ad_catalog:meridian_sidearm ad_catalog:thresher_cannon].each do |w|
      assert_equal 1, protos.count(w), w
    end
    rounds = c.items.select { |i| i.proto_id == "ad_catalog:rifle_rounds" }
    assert_equal 1, rounds.size, "rifle and sniper rounds come as one box"
    assert_equal 40, rounds.first.gear["n"].to_i, "the larger of the two boxes (40 and 30), not both"
  end

  def test_setup_is_atomic_resumes_and_rolls_once
    ad_boot
    c = ad_char("Atom", profs: %w[mining salvaging prospecting construction])
    st = ad_state(c)
    passives = st["passives"]
    items = c.items.map(&:proto_id).sort
    # every later login gives nothing again
    3.times { @engine.events.publish(:character_login, character: c) }
    assert_equal items, c.items.map(&:proto_id).sort
    assert_equal passives, ad_state(c)["passives"]
    # a setup interrupted before its rolls were saved rolls the same again
    c["ad"] = c["ad"].merge("passives" => nil, "passive" => nil, "done" => c["ad"]["done"] - %w[passive kit complete])
    @engine.events.publish(:character_login, character: c)
    assert_equal passives, ad_state(c)["passives"], "the character's own generator: the same passives"
    assert_equal items, c.items.map(&:proto_id).sort, "and the kit's items already given are not given again"
    assert_equal ad_state(c)["passives"].sum { |id| Array(passives_data.values.flatten.find { |p| p["id"] == id }["mods"]).size },
                 c.stats.modifiers.count { |m| m.source == "ad_passive" }
  end

  def test_passives_persist_across_restart_reconnection_and_copyover
    ad_boot
    c = ad_char("Kept", profs: %w[telekinesis healing medicine trading])
    passives = ad_state(c)["passives"]
    mods = c.stats.modifiers.count { |m| m.source == "ad_passive" }
    @engine.events.publish(:character_login, character: c) # (a reconnection)
    assert_equal passives, ad_state(c)["passives"]
    @engine.save_character(c)
    ad_restart
    b = ad_load("Kept")
    assert_equal passives, ad_state(b)["passives"]
    assert_equal mods, b.stats.modifiers.count { |m| m.source == "ad_passive" }
    @engine.save_character(b)
    ad_restart(hot: true)
    d = ad_load("Kept")
    assert_equal passives, ad_state(d)["passives"]
    assert_equal mods, d.stats.modifiers.count { |m| m.source == "ad_passive" }
  end

  def test_the_first_wake_reveals_both_passives
    ad_boot
    c = ad_char("Woken", profs: %w[mining hacking trading medicine])
    text = c.heard.join("\n")
    assert_match(/INNATE PASSIVES/, text)
    ad_state(c)["passives"].each do |id|
      p = passives_data.values.flatten.find { |x| x["id"] == id }
      assert_includes text, "[#{rarity_of[id].upcase}] #{p['name']}"
    end
    out = act(c, "origin")
    ad_state(c)["passives"].each { |id| assert_includes out, passives_data.values.flatten.find { |x| x["id"] == id }["name"] }
  end

  # -- older characters ------------------------------------------------------------------------------------

  # A character as 1.0.11 made it: two proficiencies, one passive.
  def old_character(name)
    c = ad_char(name, profs: %w[swordsmanship mining])
    first = ad_state(c)["passives"].first
    c["ad"] = c["ad"].merge("passives" => nil, "passive" => first)
    @rpg.remove_modifiers(c, source: "ad_passive")
    pack("ADPassives").apply(c, @api)
    [c, first]
  end

  def test_the_update_for_older_characters_is_off_unless_turned_on
    ad_boot
    c, = old_character("Elder")
    @engine.events.publish(:character_login, character: c)
    refute(c.heard.any? { |l| l.include?("origin upgrade") })
    assert_match(/not offered/, act(c, "origin upgrade hacking"))
    assert_equal 2, ad_state(c)["proficiencies"].size
  end

  def test_the_update_for_older_characters_is_once_and_keeps_their_passive
    configure! { |s| s["creation"]["migration"]["enabled"] = true }
    ad_boot
    c, first = old_character("Veteran")
    @engine.events.publish(:character_login, character: c)
    assert(c.heard.any? { |l| l.include?("origin upgrade") }, "offered at login")
    assert_match(/already one of yours/, act(c, "origin upgrade mining"))
    assert_match(/At most 2/, act(c, "origin upgrade hacking trading medicine"))
    items = c.items.size
    act(c, "origin upgrade hacking, trading")
    st = ad_state(c)
    assert_equal %w[swordsmanship mining hacking trading], st["proficiencies"]
    assert_equal 2, st["passives"].size
    assert_equal first, st["passives"].first, "the passive they had is kept"
    refute_equal first, st["passives"].last
    assert_equal 120, @rpg.skill_value(c, "hacking", :natural).to_i
    assert_operator c.items.size, :>, items, "the new proficiencies' kits"
    # never again: not by the command, not by logging in, not after a restart
    after = [c.items.size, st["passives"], @rpg.skill_value(c, "hacking", :natural)]
    assert_match(/already taken it/, act(c, "origin upgrade medicine"))
    @engine.events.publish(:character_login, character: c)
    assert_equal after, [c.items.size, ad_state(c)["passives"], @rpg.skill_value(c, "hacking", :natural)]
    @engine.save_character(c)
    ad_restart
    b = ad_load("Veteran")
    @engine.events.publish(:character_login, character: b)
    assert_equal after[1], ad_state(b)["passives"]
    assert_match(/already taken it/, act(b, "origin upgrade medicine"))
  end

  def test_an_interrupted_update_finishes_without_giving_twice
    configure! { |s| s["creation"]["migration"]["enabled"] = true }
    ad_boot
    c, = old_character("Resumed")
    # the choice is recorded; the steps after it had not run
    c["ad"] = c["ad"].merge("migration_1012" => { "profs" => %w[medicine], "at" => 1, "done" => %w[proficiencies] })
    c["ad"] = c["ad"].merge("proficiencies" => %w[swordsmanship mining medicine])
    @engine.events.publish(:character_login, character: c)
    st = ad_state(c)
    assert_equal %w[proficiencies skills kit passive abilities complete], st["migration_1012"]["done"]
    assert_equal 2, st["passives"].size
    items = c.items.size
    @engine.events.publish(:character_login, character: c)
    assert_equal items, c.items.size
  end

  # (review) A character with two passives already, but only two starting
  # proficiencies: the update adds proficiencies, never a third passive.
  def test_the_update_never_gives_more_passives_than_creation_does
    configure! { |s| s["creation"]["migration"]["enabled"] = true }
    ad_boot
    c = ad_char("TwoGifts", profs: %w[swordsmanship mining])
    passives = ad_state(c)["passives"]
    assert_equal 2, passives.size
    @engine.events.publish(:character_login, character: c)
    offer = c.heard.join("\n")
    assert_match(/origin upgrade/, offer, "offered: room for two proficiencies")
    refute_match(/passive gift/, offer, "but no passive is promised")
    act(c, "origin upgrade hacking trading")
    st = ad_state(c)
    assert_equal %w[swordsmanship mining hacking trading], st["proficiencies"]
    assert_equal passives, st["passives"], "still the same two"
    assert_equal [], st["migration_1012"]["passives"]
  end

  # (review) An update interrupted part-way through its kit: the items
  # already given are not given again.
  def test_an_update_interrupted_in_its_kit_gives_no_item_twice
    configure! { |s| s["creation"]["migration"]["enabled"] = true }
    ad_boot
    c, = old_character("HalfKit")
    kit = profs_data["heavy_weapons"]["kit"].map { |k| k.split("*").first }
    first = kit.first
    # as if the kit step had given its first item when the server stopped
    @engine.world.spawn(first, into: c)
    c["ad"] = c["ad"].merge("proficiencies" => %w[swordsmanship mining heavy_weapons],
                            "migration_1012" => { "profs" => %w[heavy_weapons], "at" => 1, "done" => %w[proficiencies skills],
                                                  "kit_given" => [first] })
    @engine.events.publish(:character_login, character: c)
    assert_equal 1, c.items.count { |i| i.proto_id == first }, "#{first}: once"
    kit.drop(1).each { |k| assert_equal 1, c.items.count { |i| i.proto_id == k }, "#{k}: given once on resuming" }
    assert_includes ad_state(c)["migration_1012"]["done"], "complete"
  end

  # (review) With duplicates allowed, a repeated roll is kept, shown and
  # applied once.
  def test_a_duplicate_roll_when_allowed_is_kept_and_applied_once
    configure! { |s| s["creation"]["allow_duplicate_passives"] = true }
    ad_boot
    cr = pack("ADCreation")
    profs = %w[trading animal_handling construction manufacturing]
    rng = Random.new(2)
    dup = nil
    2000.times { (r = cr.roll_passives(profs, 2, rng).map { |x| x[:passive]["id"] }).uniq.size == 1 and (dup = r) and break }
    assert dup, "a passive can be rolled twice"
    c = ad_char("Twice", profs: profs)
    c["ad"] = c["ad"].merge("passives" => dup, "passive" => dup.first)
    ap = pack("ADPassives")
    ap.apply(c, @api)
    assert_equal dup, ap.ids_of(c), "both rolls are recorded"
    assert_equal 1, ap.all(c).size
    mods = Array(passives_data.values.flatten.find { |p| p["id"] == dup.first }["mods"]).size
    assert_equal mods, c.stats.modifiers.count { |m| m.source == "ad_passive" }, "its effect once"
    assert_match(/rolled twice/, ANSI.strip(ap.reveal(c, @api)))
    assert_match(/rolled twice/, ANSI.strip(act(c, "origin")), "and 'origin' says so too")
  end

  # Makes `proto` fail to be given, once (as a broken prototype would).
  def fail_once!(proto)
    lib = pack("ADLib")
    real = lib.method(:give)
    tripped = false
    lib.define_singleton_method(:give) do |api, spec, into|
      if !tripped && lib.parse_item(spec).first == proto
        tripped = true
        next nil
      end
      real.call(api, spec, into)
    end
    -> { lib.singleton_class.send(:remove_method, :give) }
  end

  # (review) An item of the update's kit that could not be made is not
  # recorded as given: the next login gives it, once.
  def test_an_update_item_that_fails_is_given_at_the_next_login
    configure! { |s| s["creation"]["migration"]["enabled"] = true }
    ad_boot
    c, = old_character("Retry")
    kit = profs_data["heavy_weapons"]["kit"].map { |k| k.split("*").first }
    broken = kit.first
    restore = fail_once!(broken)
    act(c, "origin upgrade heavy weapons")
    st = ad_state(c)["migration_1012"]
    refute_includes Array(st["kit_given"]), broken, "not recorded: it was not given"
    refute_includes st["done"], "kit"
    refute_includes st["done"], "complete"
    assert_equal 0, c.items.count { |i| i.proto_id == broken }
    kit.drop(1).each { |k| assert_equal 1, c.items.count { |i| i.proto_id == k }, k }
    @engine.events.publish(:character_login, character: c)
    kit.each { |k| assert_equal 1, c.items.count { |i| i.proto_id == k }, "#{k}: once in all" }
    assert_includes ad_state(c)["migration_1012"]["done"], "complete"
  ensure
    restore&.call
  end

  # (review) The same for a new character's kit.
  def test_a_starting_item_that_fails_is_given_at_the_next_login
    ad_boot
    restore = fail_once!("ad_catalog:canteen")
    c = ad_char("Thirsty", profs: %w[mining hacking trading medicine])
    refute ad_state(c)["done"].include?("kit"), "the kit is not done while an item is missing"
    assert_equal 0, c.items.count { |i| i.proto_id == "ad_catalog:canteen" }
    others = c.items.map(&:proto_id).sort
    @engine.events.publish(:character_login, character: c)
    assert_equal 1, c.items.count { |i| i.proto_id == "ad_catalog:canteen" }
    assert_equal (others + ["ad_catalog:canteen"]).sort, c.items.map(&:proto_id).sort, "only the missing one"
    assert_includes ad_state(c)["done"], "kit"
  ensure
    restore&.call
  end

  # -- settings ----------------------------------------------------------------------------------------------

  def test_settings_are_checked_when_the_pack_loads
    [[->(s) { s["creation"]["starting_proficiencies"] = 0 }, /starting_proficiencies/],
     [->(s) { s["creation"]["passive_rarity"] = { "common" => 50, "rare" => 35, "legendary" => 10 } }, /add up to 100/],
     [->(s) { s["creation"]["passive_rarity"] = { "common" => 50, "rare" => 50 } }, /common, rare and legendary/],
     [->(s) { s["creation"]["allow_duplicate_passives"] = "no" }, /true or false/],
     [->(s) { s["creation"]["starting_passives"] = 99 }, /starting_passives/],
     [->(s) { s["creation"]["migration"]["extra_passives"] = -1 }, /extra_passives/]].each do |change, message|
      original = File.read(settings_path)
      configure! { |s| change.(s) }
      err = assert_raises(YamiMUD::ContentError, YamiMUD::ConfigError, RuntimeError) { ad_boot }
      assert_match(message, err.message)
      @engine&.shutdown! rescue nil # rubocop:disable Style/RescueModifier
      File.write(settings_path, original)
    end
    ad_boot
    assert_equal 4, pack("ADCreation").proficiencies
  end
end
