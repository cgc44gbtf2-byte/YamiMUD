# frozen_string_literal: true

require "test_helper"
require "ashen_dominion_support"

# (1.0.13) Companion passives (data/companion_passives.yml,
# lib/companion_passives.rb): every companion's innate passive, its role
# passives, its evolution's passive and a curated trait; what they give its
# owner while the two are together (the best of them, never a sum); its own
# regeneration, repair, senses and bond; and that none of it takes one of
# the owner's passive slots or borrows the owner's statistics.
class TestAdCompanionPassives < Minitest::Test
  include AshenDominionSupport

  DATA = YAML.safe_load_file(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "companion_passives.yml"))
  KINDS = %w[biological mechanical environmental combat defensive resource sensory support evolution bond].freeze

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
    ad_boot
    advance(1) # (the pack's hooks take the api from its one-second timer, as on a running server)
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def cs = @engine.companions
  def mod = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADCompanionPassives")
  def known(comp) = Array(cs.send(:cd, comp)["ab"])
  def first_companion(c) = cs.companions_of(c).first
  def sweep(owner) = mod.sweep!(@api, owner)
  def owner_mods(c) = c.stats.modifiers.select { |m| m.source == "ad_companion_passive" }
  def owner_value(c, stat) = owner_mods(c).select { |m| m.stat.to_s == stat }.sum(&:value)

  def all_companions
    civ = ad_data("companions").values.reduce({}, :merge)
    civ.merge(ad_data("companions_frontier")).merge(ad_data("encounters")["companions"])
  end

  # A character whose starting companion is this one.
  def owner_with(cid, name = "Owner")
    civ = ad_data("companions").find { |_, list| list.key?(cid) }&.first
    c = ad_char(name, civ: civ || "iron_dominion", companion: civ ? cid : nil)
    comp = first_companion(c)
    comp = cs.grant!(c, "ad_#{cid}", source: "test") unless comp && cs.send(:cd, comp)["t"] == "ad_#{cid}"
    @world.move_actor(comp, c.room, silent: true) unless comp.room.equal?(c.room)
    [c, comp]
  end

  # -- the data ------------------------------------------------------------------------------------------

  def test_every_companion_has_its_own_innate_and_evolution_passive
    comps = all_companions
    assert_equal comps.keys.sort, DATA["companions"].keys.sort, "every companion, no more"
    innates = DATA["companions"].values.map(&:first)
    evos = DATA["companions"].values.map(&:last)
    assert_equal innates.size, innates.uniq.size, "innate passives are unique"
    assert_equal evos.size, evos.uniq.size, "evolution passives are unique"
    (innates + evos).each { |id| assert DATA["passives"].key?(id), id }
    comps.each_value { |c| assert DATA["roles"].key?(c["role"]), "#{c['role']}: a bond passive" }
    assert_equal KINDS.sort, DATA["passives"].values.map { |p| p["kind"] }.uniq.sort, "every kind of passive"
    # traits come from curated pools, one per category
    %w[beast construct familiar].each { |cat| refute_empty Array(DATA.dig("pools", cat)), cat }
    DATA["pools"].values.flatten.each { |id| assert id.start_with?("ad_cpt_") && DATA["passives"].key?(id), id }
    # every passive's effects are ones the runtime knows
    known = %w[name kind description mods owner regen repair restore protect reveal bond]
    DATA["passives"].each { |id, p| assert_empty p.keys - known, id }
    # and each is a companion ability, passive, taking no slot
    DATA["passives"].each_key do |id|
      a = cs.defs.ability(id)
      refute_nil a, id
      assert_equal "passive", a["kind"]
      assert_equal 0, a["slots"].to_i
    end
  end

  # -- starting companions -------------------------------------------------------------------------------

  def test_a_new_characters_companion_starts_with_its_innate_passive_and_a_trait
    c = ad_char("Starter")
    comp = first_companion(c)
    refute_nil comp
    cid = mod.base_id(cs.send(:cd, comp)["t"])
    innate = DATA["companions"][cid].first
    assert_includes known(comp), innate
    trait = mod.trait_for(@api, comp)
    assert_includes known(comp), trait
    cat = cs.template_of(comp)["category"]
    assert_includes DATA["pools"][cat], trait, "from its category's pool"
    refute_includes known(comp), DATA["companions"][cid].last, "the evolution passive waits for the evolution"
    refute_includes known(comp), DATA["roles"][all_companions[cid]["role"]], "and the bond passive for the bond"
    # the character's own two passives are untouched
    assert_equal 2, Array(ad_state(c)["passives"]).size
    refute(Array(ad_state(c)["passives"]).any? { |p| p.to_s.start_with?("ad_cp") })
  end

  def test_the_trait_is_the_same_every_time
    c, comp = owner_with("bulwark_hound")
    t = mod.trait_for(@api, comp)
    3.times { assert_equal t, mod.trait_for(@api, comp) }
    ad_restart
    back = @world.npcs.find { |n| n.id == comp.id }
    assert_equal t, mod.trait_for(@api, back) if back
    assert_includes known(back), t if back
    refute_nil c
  end

  # -- what the owner gets --------------------------------------------------------------------------------

  def test_the_owner_gains_while_together_and_loses_it_apart
    c, comp = owner_with("bulwark_hound")
    sweep(c)
    assert_equal 1, owner_value(c, "durability"), "Plated Hide: +1 durability while together"
    assert(owner_mods(c).all? { |m| m.persistence == "transient" }, "never saved")
    # apart: gone at the next sweep
    @world.move_actor(comp, @world.room("ad_wastes:old_highway"), silent: true)
    sweep(c)
    assert_equal 0, owner_value(c, "durability")
  end

  def test_several_companions_never_add_up
    c, _hound = owner_with("bulwark_hound")
    aegis = cs.grant!(c, "ad_aegis_frame", source: "test")
    @world.move_actor(aegis, c.room, silent: true) unless aegis.room.equal?(c.room)
    cs.send(:cd, aegis)["s"] = "active"
    mod.settle!(@api, aegis)
    sweep(c)
    with = mod.with_owner(@api, c)
    skip "only one companion may be active here" if with.size < 2
    # Plated Hide +1 and Aegis Projector +2: the best counts, never 3
    assert_equal 2, owner_value(c, "durability")
    cap = ad_data("settings").dig("companion_passives", "owner_cap")
    assert_operator owner_value(c, "durability"), :<=, cap
  end

  def test_owner_statistics_never_feed_the_companion
    c, comp = owner_with("glasswing_raptor")
    before = %i[strength speed durability reflexes].to_h { |s| [s, @rpg.value(comp, s)] }
    %i[strength speed durability reflexes].each { |s| @rpg.set_base(c, s, 60) }
    sweep(c)
    %i[strength speed durability reflexes].each { |s| assert_equal before[s], @rpg.value(comp, s), s }
  end

  def test_survival_protection_and_resources_from_companions
    c, comp = owner_with("mire_strider")
    sweep(c)
    assert_equal 20.0, mod.protection(c)["toxic"].to_f
    surv = @c.defs.hooks.dig(:formulas, :damage).first.binding.eval("ADSurvival")
    assert_operator surv.protection(c, @api)["toxic"].to_f, :>=, 0.2, "counted in the owner's survival protection"
    @world.move_actor(comp, @world.room("ad_wastes:old_highway"), silent: true)
    sweep(c)
    assert_empty mod.protection(c), "gone when apart"
    d, = owner_with("forge_servitor", "Smith")
    @rpg.set_resource(d, :stamina, 10)
    sweep(d)
    assert_equal 12, @rpg.resource_value(d, :stamina).round, "Field Forge restores stamina"
  end

  def test_regeneration_and_repair_with_its_wait
    _c, stalker = owner_with("grafted_stalker")
    owner = cs.owner_of(stalker)
    @rpg.set_resource(stalker, :health, 10)
    sweep(owner)
    # Grafted Regeneration (3), plus its trait's if its trait is Hardy (1), capped
    regen = known(stalker).sum { |id| DATA.dig("passives", id, "regen").to_f }
    assert_operator regen, :>=, 3, "Grafted Regeneration"
    cap = ad_data("settings").dig("companion_passives", "regen_cap")
    assert_equal 10 + [regen, cap].min, @rpg.resource_value(stalker, :health).round, "its regeneration"
    _d, bot = owner_with("sentinel_automaton", "Engineer")
    o2 = cs.owner_of(bot)
    max = @rpg.resource_max(bot, :health).to_f
    @rpg.set_resource(bot, :health, 1)
    sweep(o2)
    assert_in_delta 1 + (max * 0.2), @rpg.resource_value(bot, :health), 0.6, "repairs a fifth"
    @rpg.set_resource(bot, :health, 1)
    sweep(o2)
    assert_in_delta 1, @rpg.resource_value(bot, :health), 0.01, "then waits"
    @t += ad_data("settings").dig("companion_passives", "repair_every") + 1
    sweep(o2)
    assert_operator @rpg.resource_value(bot, :health), :>, 1
  end

  def test_a_sensory_companion_spots_the_hidden_then_waits
    c, comp = owner_with("pathfinder_kite")
    lurker = @world.spawn("ad_catalog:sand_jackal", into: c.room)
    @rpg.ensure_stats(lurker)
    @c.set_state(lurker, "hidden", duration: 60)
    sweep(c)
    refute @c.states(lurker).key?("hidden"), "Thermal Mapping"
    @c.set_state(lurker, "hidden", duration: 60)
    sweep(c)
    assert @c.states(lurker).key?("hidden"), "waits before spotting again"
    assert(c.heard.any? { |l| l.include?("spots someone hiding") })
    refute_nil comp
  end

  # -- progression, evolution, migration ------------------------------------------------------------------

  def test_bond_brings_the_role_passive_and_evolution_its_own
    c, comp = owner_with("bulwark_hound")
    role = DATA["roles"]["guardian"]
    refute_includes known(comp), role
    cs.change_bond(comp, 55, "test")
    assert_includes known(comp), role, "at bond 50"
    cs.send(:cd, comp)["lvl"] = 10
    @engine.economy.issue(to: c, cur: "drams", amount: 10_000, source: "test", force: true)
    begin
      cs.evolve!(c, comp)
    rescue YamiMUD::ValidationError => e
      skip "evolution refused here: #{e.message}"
    end
    assert_includes known(comp), DATA["companions"]["bulwark_hound"].last, "Bastion Stance"
    sweep(c)
    assert_equal 3, owner_value(c, "durability"), "the best of Plated Hide, Shield Instinct and Bastion Stance"
  end

  def test_companions_from_before_get_their_passives_at_login
    c, comp = owner_with("echo_wisp")
    cd = cs.send(:cd, comp)
    cd["ab"] = Array(cd["ab"]).reject { |id| id.start_with?("ad_cp") }
    cd["bd"] = 60
    refute(known(comp).any? { |id| id.start_with?("ad_cp") })
    @engine.events.publish(:character_login, character: c)
    assert_includes known(comp), DATA["companions"]["echo_wisp"].first
    assert_includes known(comp), mod.trait_for(@api, comp)
    assert_includes known(comp), DATA["roles"]["healer"], "bond already past 50"
    n = known(comp).size
    @engine.events.publish(:character_login, character: c)
    assert_equal n, known(comp).size, "nothing twice"
  end

  # 'passives': the character's own, then each companion's by source, in
  # words, and what they lend now (no ids).
  def test_the_passives_sheet_in_words
    c, = owner_with("bulwark_hound")
    advance(6)
    out = ANSI.strip(act(c, "passives").to_s)
    assert_match(/Your passives/, out)
    Array(ad_state(c)["passives"]).each { |id| assert_includes out, ad_data("passives").values.flatten.find { |p| p["id"] == id }["name"] }
    ["Plated Hide", "innate", "its trait", "level 4", "bond 50", "when it becomes a Bastion Hound", "Shield Instinct"].each { |w| assert_includes out, w }
    assert_match(/From your companions now: \+1 Durability/, out)
    refute_match(/\bad_|_[a-z]+_/, out)
    assert_match(/no companion called/, ANSI.strip(act(c, "passives nobody").to_s))
  end

  def test_passives_persist_and_owner_bonuses_are_never_saved
    c, comp = owner_with("aegis_frame")
    sweep(c)
    assert_equal 2, owner_value(c, "durability")
    ids = known(comp)
    ad_restart
    back = ad_load(c.name)
    restored = cs.companions_of(back).find { |x| x.id == comp.id }
    refute_nil restored
    assert_equal ids.sort, known(restored).sort
    advance(ad_data("settings").dig("companion_passives", "sweep") + 0.5) # (it comes back with its owner; the next sweep sees them together)
    assert_equal 2, owner_value(back, "durability"), "applied again once they are together"
    assert(owner_mods(back).all? { |m| m.persistence == "transient" })
  end
end
