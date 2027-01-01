# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../ashen_dominion_support"

# (1.0.42) The roster looked over as a whole: techniques, passives and
# weapon masteries do what their pages say, and ask a price like the rest
# of their kind. What each technique is worth in a fight:
# integration/test_ad_technique_balance.rb.
class TestAdRoster < Minitest::Test
  include AshenDominionSupport

  def setup
    super
    ad_boot({ "combat" => { "mode" => "ad_rounds" } })
  end

  def abilities = ad_data("proficiencies").reject { |k, _| k == "general" }.values.reduce({}, :merge)
  def master(name, *skills, stat: 24, **kw)
    c = ad_char(name, **kw)
    ADVANCED_STATS.each { |s| @rpg.set_base(c, s.to_sym, stat) }
    skills.each { |s| @rpg.learn_skill(c, s, via: "admin", start: 950.0, force: true) unless @rpg.learned_skill?(c, s); @rpg.set_base(c, s, 950) } # rubocop:disable Style/Semicolon
    c
  end

  def use!(c, id, target: nil)
    @rpg.learn_technique(c, id, via: "admin", force: true) unless @rpg.technique_known?(c, id)
    a = @c.act(c, @c.defs.action(id), target: target, by: :player)
    stop = @t + 9
    while @t < stop
      advance(0.5)
      @c.run_timeline
    end
    a
  end

  # -- trade ------------------------------------------------------------------------------------------------

  def price(c, event, was = 1000)
    @engine.events.publish(event, actor: c, shop: {}, shop_id: "x", keeper: nil, proto: nil, item: nil, price: was, currency: "drams")[:price]
  end

  def test_selling_techniques_raise_what_a_sale_brings
    c = master("Seller", "weaponsmithing", "commerce", profs: %w[weaponsmithing construction])
    assert_equal [1000, 1000], [price(c, :before_buy), price(c, :before_sell)]
    use!(c, "ad_weapon_appraisal")
    assert_equal [1000, 1150], [price(c, :before_buy), price(c, :before_sell)], "it sells weapons for what they are worth; buying is no cheaper"
    use!(c, "ad_haggle")
    assert_equal [940, 1150], [price(c, :before_buy), price(c, :before_sell)]
    advance(3600)
    assert_equal [1000, 1000], [price(c, :before_buy), price(c, :before_sell)], "for a while only"
  end

  def test_a_merchant_prince_is_more_than_a_bargainer_and_nobody_lives_off_one_counter
    plain, bargainer, prince = [nil, "bargainer", "merchant_prince"].map.with_index do |p, i|
      c = master("Trader#{%w[a b c][i]}", "commerce", profs: %w[trading construction])
      ADPASS.call(self, c, [p].compact)
      c
    end
    assert_equal [1000, 1000], [price(plain, :before_buy), price(plain, :before_sell)]
    assert bargainer.flag?("ad_bargainer"), "any shop's own discount"
    assert_equal 1000, price(bargainer, :before_sell)
    assert_equal [900, 1100], [price(prince, :before_buy), price(prince, :before_sell)]
    # the best trader there can be, at every shop: buying a thing to sell it back loses money
    use!(prince, "ad_baron_of_the_exchange")
    buy = price(prince, :before_buy, 10_000) / 10_000.0 * 0.9
    sell = price(prince, :before_sell, 10_000) / 10_000.0
    @engine.gameplay.index.all("shop").select { |s| s["room"].to_s.start_with?("ad_") }.each do |s|
      up = (s["markup"] || 1.0).to_f
      down = (s["markdown"] || 0.5).to_f
      assert_operator down * sell, :<, up * buy * 0.95, s["name"]
    end
  end

  # A character with exactly these passives.
  ADPASS = lambda do |test, c, ids|
    w = test.instance_variable_get(:@world)
    st = (c["ad"] || {}).merge("passives" => ids, "passive" => ids.first)
    c["ad"] = st
    rpg = test.instance_variable_get(:@rpg)
    rpg.remove_modifiers(c, source: "ad_passive")
    %w[ad_bargainer ad_merchant_prince ad_master_builder].each { |f| c.clear_flag(f) if c.flag?(f) }
    test.pack("ADPassives").apply(c, test.instance_variable_get(:@api))
    w.mark_dirty(c)
  end

  def pack(name) = @engine.content.all(:chargen_step).find { |d| d.id == :ad_confirm }.hooks.values.first.binding.eval(name)

  # -- passives ----------------------------------------------------------------------------------------------

  def test_every_passive_gives_something_and_says_what
    words = pack("ADReference")
    ad_data("passives").each do |rarity, list|
      list.each do |p|
        said = words.passive_words(p)
        assert(said.any? || p["unique"], "#{p['id']} (#{rarity}) gives nothing its page can name")
        Array(p["flags"]).reject { |f| f == "ad_mirage_step" }.each { |f| assert_operator words.passive_words("flags" => [f]).size, :==, 1, "#{p['id']}: what does #{f} do?" }
      end
    end
  end

  def test_a_master_builder_does_more_at_each_spell_of_work
    a = master("Mason", profs: %w[construction mining])
    b = master("Helper", profs: %w[construction mining])
    ADPASS.call(self, a, ["master_builder"])
    ADPASS.call(self, b, [])
    hook = @engine.construction.defs.hooks[:labor].find { |id, _| id.to_s == "ad_master_builder" }.last
    assert_equal 12.5, hook.call(a, {}, 10.0, @api)
    assert_nil hook.call(b, {}, 10.0, @api)
  end

  # Whoever was born with a passive before it gave this gets it at their
  # next login, once, and what they had is not taken off and on again.
  def test_an_older_character_catches_up_as_they_log_in
    c = ad_char("Elder", profs: %w[heavy_weapons construction])
    ADPASS.call(self, c, %w[iron_constitution second_heart])
    ids = -> { @rpg.block(c).modifiers.map(&:id).select { |i| i.start_with?("ad_passive.") }.sort }
    whole = ids.call
    assert_includes whole, "ad_passive.iron_constitution.0", "stamina comes back faster"
    @rpg.remove_modifiers(c, id: "ad_passive.iron_constitution.0") rescue @rpg.remove_modifier(c, "ad_passive.iron_constitution.0") # rubocop:disable Style/RescueModifier
    refute_equal whole, ids.call
    @rpg.set_resource(c, :health, @rpg.resource_max(c, :health))
    hp = @rpg.resource_value(c, :health)
    2.times { @engine.events.publish(:character_login, character: c, session: nil) }
    assert_equal whole, ids.call
    assert_equal hp, @rpg.resource_value(c, :health)
  end

  # -- treatment ---------------------------------------------------------------------------------------------

  def test_treatment_stops_the_bleeding_and_leaves_the_wound
    c = master("Medic", "medicine", profs: %w[medicine construction])
    %w[ad_dot_slashing_3 ad_dot_poison_3].each { |i| @c.apply_injury(c, @c.defs.injury(i), type: "slashing") }
    deep = @c.defs.all(:injury).then { |l| l.respond_to?(:values) ? l.values : l }.find { |i| i["bleed"] && i["mods"] }
    @c.apply_injury(c, deep, type: "slashing")
    bleeding = -> { @c.injuries(c).select { |i| i["bleed"] }.map { |i| i["type"] }.sort }
    assert_equal ["ad_dot_poison_3", "ad_dot_slashing_3", deep.id].sort, bleeding.call
    api = @api
    pack("ADTech").cure!(api, c, c, ["bleed"])
    assert_equal ["ad_dot_poison_3"], bleeding.call, "poison is another matter"
    assert_equal ["ad_dot_poison_3", deep.id].sort, @c.injuries(c).map { |i| i["type"] }.sort, "a deep wound is still a wound"
    pack("ADTech").cure!(api, c, c, ["poison"])
    assert_empty bleeding.call
    hp = @rpg.resource_value(c, :health)
    20.times { advance(1); @c.run_timeline } # rubocop:disable Style/Semicolon
    assert_operator @rpg.resource_value(c, :health), :>=, hp, "and no tick comes after"
    # used as a player uses it
    @c.apply_injury(c, @c.defs.injury("ad_dot_slashing_3"), type: "slashing")
    use!(c, "ad_tourniquet")
    assert_empty(@c.injuries(c).select { |i| i["bleed"] })
  end

  def test_dew_is_water
    c = master("Dew", "survival", profs: %w[desert_survival construction])
    @rpg.set_resource(c, :hydration, 40)
    @rpg.set_resource(c, :stamina, 50)
    use!(c, "ad_dew_collection")
    assert_operator @rpg.resource_value(c, :hydration), :>, 46
    assert_operator @c.cooldown_left(c, @c.defs.action("ad_dew_collection")), :>, 600, "never a way round carrying water"
  end

  # -- weapons -----------------------------------------------------------------------------------------------

  # Mastering a weapon used to do nothing for ordinary attacks unless it
  # was a sword, a spear or a fist.
  def test_mastering_any_weapon_quickens_ordinary_attacks_with_it
    spec = ad_data("balance")["specialists"]
    abilities.each do |id, p|
      Array(p["practice"]).select { |r| r["on"] == "combat_hit" }.flat_map { |r| Array(r.dig("when", "weapon_classes")) }.each do |cls|
        next if id == "dual_wielding"

        s = spec[(p["reuse"] || id).to_s]
        assert s, "#{id}: mastering it does nothing for its own weapon"
        assert_includes s["classes"], cls, id
      end
    end
    bonus = pack("AD_SPECIALIST_BONUS")
    c = master("Axe", "axe_mastery", profs: %w[axe_mastery construction])
    act = Struct.new(:defn, :profile, :actor).new({ "category" => "basic_attack" }, { "class" => "axe" }, c)
    assert_in_delta 0.2, bonus.call(act, @api), 0.001
    act.profile = { "class" => "pistol" }
    assert_equal 0.0, bonus.call(act, @api), "with that weapon, not another"
  end

  def test_a_polearm_takes_spear_techniques
    c = master("Pike", "spearmanship", profs: %w[spear_mastery construction])
    @g.worn_items(c).keys.select { |i| @g.view(i).weapon }.each { |i| @g.unequip(c, i) }
    @g.equip(c, @world.spawn("ad_catalog:bridgekeeper_halberd", into: c), force: true)
    assert_empty Array(@rpg.technique_status(c, "ad_skewer").last)
    assert @rpg.technique_usable?(c, "ad_skewer") if @rpg.respond_to?(:technique_usable?)
    @world.place_character(c, @world.room("ad_wastes:old_highway"))
    foe = @world.spawn("ad_catalog:reaver_warlord", into: c.room)
    @rpg.ensure_stats(foe)
    use!(c, "ad_skewer", target: foe)
    @g.worn_items(c).keys.select { |i| @g.view(i).weapon }.each { |i| @g.unequip(c, i) }
    @g.equip(c, @world.spawn("ad_catalog:vibro_saber", into: c), force: true)
    e = assert_raises(YamiMUD::ValidationError) { use!(c, "ad_impaling_lunge", target: foe) }
    assert_match(/spear or a? ?polearm/, e.message.tr("\n", " "))
  end

  # The suggested spread puts points into what a proficiency hits with, and
  # a page names it whatever its reader is holding.
  def test_what_a_weapon_grows_with_is_advised_and_told
    cg = pack("ADChargen")
    { "energy_weapons" => "ability_output", "pyrokinesis" => "energy_control", "rifle_mastery" => "perception", "axe_mastery" => "strength",
      "hacking" => "intelligence" }.each do |prof, stat|
      spread = cg.auto_stats([prof, "construction"], 20, 10)
      assert_operator spread[stat].to_i, :>=, 4, "#{prof}: #{spread}"
      assert_equal 20, spread.values.sum
    end
    c = ad_char("Reader", profs: %w[mining tracking])
    page = lambda do |line|
      s = FakeSession.new(c, "player")
      @engine.dispatcher.dispatch(s, line)
      ANSI.strip(s.lines.join(" ")).gsub(/\s+/, " ")
    end
    assert_match(/Ability Output and Energy Control add to the damage/, page.call("help charged bolt"))
    assert_match(/Strength adds to the damage/, page.call("help cleave"))
    assert_match(/up to 20% more at Master/, page.call("help axe mastery"))
    assert_match(/about 1 slashing damage/, page.call("help hamstring"))
  end

  def test_a_shock_baton_stuns
    c = master("Watch", "hammer_mastery", profs: %w[blunt_weapons construction])
    @world.place_character(c, @world.room("ad_wastes:old_highway"))
    foe = @world.spawn("ad_catalog:reaver_raider", into: c.room)
    @rpg.ensure_stats(foe)
    blow = lambda do |cls, category = "basic_attack"|
      act = Struct.new(:defn, :profile, :actor).new({ "category" => category }, { "class" => cls }, c)
      act.defn.define_singleton_method(:id) { :attack }
      400.times { @engine.events.publish(:combat_damage_applied, act: act, target: foe, amount: 3, outcome: nil) }
      @c.states(foe).key?("stunned").tap { @c.clear_state(foe, "stunned") }
    end
    refute blow.call("hammer")
    refute blow.call("stunner", "heavy_attack"), "its ordinary blows"
    assert blow.call("stunner")
    refute blow.call("stunner"), "and not again at once"
    advance(13)
    assert blow.call("stunner")
  end

  # -- prices ------------------------------------------------------------------------------------------------

  # Aether Bolt came round every four seconds and cost what nobody could pay
  # more than every thirteen: a school's first strike is within reach as
  # often as it is ready.
  def test_a_novices_strike_can_be_paid_for_as_often_as_it_is_ready
    dear = @rpg.technique_actions.filter_map do |id, list|
      t = Array(list).first
      d = @c.defs.action(id)
      next unless d && d["kind"] == "attack" && t.skills.any? && t.skills.values.all? { |r| r.to_s == "Novice" } && d["cooldown"].to_f >= 4

      rate = Hash(d["costs"]).values.sum.to_f / d["cooldown"]
      "#{id} #{rate.round(2)}" if rate > 0.8
    end
    assert_empty dear, "points a second"
  end

  def test_the_bundled_techniques_ask_what_this_games_own_ask
    top = { "Novice" => 13, "Apprentice" => 16, "Adept" => 22, "Expert" => 22, "Master" => 22, "Grandmaster" => 24 }
    off = @rpg.defs.techniques.values.filter_map do |t|
      n = Array(t.requires.is_a?(Hash) ? (t.requires["all"] || [t.requires]) : nil).map { |r| r["min"].to_f }.max or next
      rank = t.skills.values.map(&:to_s).max_by { |r| top.keys.index(r) || 0 }
      "#{t.id} #{n.round} at #{rank}" if rank && n > top.fetch(rank, 24)
    end
    assert_empty off
  end

  def test_a_weakening_blow_does_its_own_kind_of_harm
    { "ad_hamstring" => "slashing", "ad_trick_shot" => "piercing", "ad_bone_breaker" => "blunt", "ad_chill_touch" => "cold",
      "ad_short_circuit" => "lightning", "ad_whispered_doubt" => "psychic" }.each do |id, type|
      assert_equal [type], @c.defs.action(id)["damage"].map { |d| d["type"] }, id
    end
  end
end
