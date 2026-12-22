# frozen_string_literal: true

# Companions (data/companions.yml; docs/COMPANIONS.md): eighteen templates,
# six per civilization, on the companion framework: statistics, growth,
# bond, abilities, evolution, equipment slots, behaviour modes, care,
# defeat and recovery, storage. Each civilization's companion vendor sells
# its own six to anyone, and the others' to those it trusts.
#
# Balance: every starting companion's eight statistics add up to the same
# budget, and each has one active ability and one learned at level 4. What
# differs is the shape (a guardian is durable and slow, a scout fast and
# fragile), never the total.

COMPANION_BUDGET = 100

# (1.0.9) Six frontier companions (data/companions_frontier.yml), for
# anyone: bought, tamed, hatched, built or earned in the expanded world.
FRONTIER_COMPANIONS = ADLib.load("companions_frontier").freeze
# (1.0.10) Four rare companions from the regional bosses' eggs and kits
# (data/encounters.yml `companions`), acquired the frontier way.
RARE_COMPANIONS = ADLib.load("encounters")["companions"].freeze
AD_ALL_COMPANIONS = (ADLib::COMPANIONS.to_a + [["frontier", FRONTIER_COMPANIONS], ["rare", RARE_COMPANIONS]]).freeze
AD_ARTICLE = ->(name) { "#{%w[a e i o u].include?(name[0].downcase) ? 'an' : 'a'} #{name}" }
AD_CIV_OF = AD_ALL_COMPANIONS.flat_map { |civ, list| list.keys.map { |id| [id, civ] } }.to_h.freeze

# -- growth, care, bond -----------------------------------------------------------------------------------
companion_growth :ad_brute, name: "Heavy", mode: :random, train_limit: 20 do
  per_level strength: [0.5, 1.0], durability: [0.6, 1.2], speed: [0.2, 0.5], perception: [0.2, 0.6]
  training strength: 0.5, durability: 0.5
end
companion_growth :ad_predator, name: "Hunter", mode: :random, train_limit: 20 do
  per_level strength: [0.4, 0.9], speed: [0.5, 1.1], reflexes: [0.4, 1.0], perception: [0.4, 1.0]
  training speed: 0.5, reflexes: 0.5
end
companion_growth :ad_scout, name: "Scout", mode: :fixed, train_limit: 20 do
  per_level speed: 0.9, reflexes: 0.8, perception: 1.0, intelligence: 0.3
  training perception: 0.5, speed: 0.4
end
companion_growth :ad_machine, name: "Machine", mode: :fixed, train_limit: 15 do
  per_level strength: 0.7, durability: 1.0, intelligence: 0.4, perception: 0.4
  training durability: 0.4, intelligence: 0.4
end
companion_growth :ad_mystic, name: "Mystic", mode: :fixed, train_limit: 20 do
  per_level energy_control: 0.9, ability_output: 0.8, perception: 0.5, reflexes: 0.3
  training energy_control: 0.5, ability_output: 0.4
end

companion_care :hydration, name: "Water", max: 100, decay: 3, foods: %w[ad_catalog:water_cell ad_catalog:condensed_water ad_catalog:cactus_pulp],
                           tags: %w[beast_food], restore: 40, low: 25, obey: -0.2, bond_loss: 0.4, offline: 0.0
companion_care :power, name: "Charge", max: 100, decay: 2, foods: %w[ad_catalog:power_cell], tags: %w[power], restore: 60, low: 20,
                       obey: -0.3, offline: 0.0
companion_care :attunement, name: "Attunement", max: 100, decay: 2, foods: %w[ad_catalog:aether_dust ad_catalog:aetherite_shard],
                            tags: %w[aether], restore: 50, low: 20, obey: -0.25, bond_loss: 0.3, offline: 0.0

companion_bond :ad_bond, name: "Bond", max: 100, obey: 0.25 do
  milestone 10, name: "Familiar", unlocks: { modes: %w[aggressive] }, message: "It answers to your voice now."
  milestone 30, name: "Trusting", unlocks: { mods: [{ stat: "reflexes", value: 2 }] }
  milestone 50, name: "Loyal", unlocks: { sync: true, mods: [{ stat: "durability", value: 2 }] }
  milestone 80, name: "Bound", unlocks: { mods: [{ stat: "perception", value: 3 }] }
  gain :feed, 1
  gain :favorite, 2
  gain :train, 0.5
  gain :battle, 0.2
  gain :victory, 0.5
  gain :time, 0.5
  gain :command, 0.02
  loss :defeat, 3
end

# -- abilities -------------------------------------------------------------------------------------------
# Each companion's first ability is an attack or an aid; its second, a
# passive learned at level 4 that fits its role.
AD_ROLE_PASSIVE = {
  "guardian" => [{ stat: "durability", value: 3 }], "bodyguard" => [{ stat: "durability", value: 3 }],
  "ranged support" => [{ stat: "perception", value: 3 }], "scout" => [{ stat: "speed", value: 3 }],
  "scout and spotter" => [{ stat: "perception", value: 3 }], "psychic scout" => [{ stat: "energy_control", value: 3 }],
  "ambusher" => [{ stat: "reflexes", value: 3 }], "support and repair" => [{ stat: "intelligence", value: 3 }],
  "aerial striker" => [{ stat: "speed", value: 3 }], "healer" => [{ stat: "ability_output", value: 3 }],
  "forager and pack animal" => [{ stat: "strength", value: 3 }], "debuffer" => [{ stat: "energy_control", value: 3 }],
  "striker" => [{ stat: "reflexes", value: 3 }], "hauler and medic" => [{ stat: "strength", value: 3 }],
  "scavenger" => [{ stat: "perception", value: 3 }], "tracker" => [{ stat: "perception", value: 3 }]
}.freeze

AD_ALL_COMPANIONS.each do |civ, list|
  list.each_with_index do |(id, c), i|
    first, second = c["abilities"]
    construct = c["category"] == "construct"
    familiar = c["category"] == "familiar"
    healer = %w[healer support\ and\ repair hauler\ and\ medic].include?(c["role"])
    action = if healer
               { category: :special, kind: :utility, prep: 0.8, cooldown: 20 }
             elsif construct || familiar
               { category: :special, kind: :attack, uses: :none, prep: 0.5, cooldown: 6,
                 damage: [{ "type" => familiar ? "psychic" : "piercing", "base" => [4, 8],
                            "stat" => { familiar ? "ability_output" : "perception" => 0.5 } }],
                 accuracy: { "perception" => 0.6, "reflexes" => 0.4 } }
             else
               { category: :special, kind: :attack, uses: :natural, profile: "bite", mult: 1.4, prep: 0.3, cooldown: 6 }
             end
    # (1.0.12) its own build-up, told under its heading (data/combat_presentation.yml)
    msgs = ADLib.load("combat_presentation").dig("abilities", first.to_s)
    action = action.merge(messages: msgs) if msgs
    combat_action first.to_sym, name: first.sub(/\Aad_/, "").split("_").map(&:capitalize).join(" "), order: 1200 + i * 2 + civ.size, users: :npcs, **action # (1.0.11: the companion's own)
    if healer
      companion_ability first.to_sym, name: first.sub(/\Aad_/, "").split("_").map(&:capitalize).join(" "), kind: :active,
                                      action: first.to_sym, learn: { level: 1, auto: true },
                                      description: "Tends its owner's wounds."
    else
      companion_ability first.to_sym, name: first.sub(/\Aad_/, "").split("_").map(&:capitalize).join(" "), kind: :active,
                                      action: first.to_sym, learn: { level: 1, auto: true },
                                      mastery: [{ uses: 25, name: "Practised", mods: [{ stat: "strength", value: 1 }] }]
    end
    companion_ability second.to_sym, name: second.sub(/\Aad_/, "").split("_").map(&:capitalize).join(" "), kind: :passive,
                                     mods: AD_ROLE_PASSIVE.fetch(c["role"], [{ stat: "durability", value: 2 }]),
                                     learn: { level: 4, auto: true }
  end
end

# (1.0.13) Companion passives (data/companion_passives.yml): each its own
# passive ability (slots 0, so none crowds out an active one); what they do
# beyond the companion's own statistics runs in lib/companion_passives.rb.
# (phase 3c) with the evolution paths' passives (data/companion_paths.yml)
AD_COMP_PASSIVES = ADLib.load("companion_passives").then do |d|
  d.merge("passives" => d["passives"].merge(ADLib.load("companion_paths")["passives"]) { |k, _, _| raise YamiMUD::ContentError, "ashen_dominion: passive #{k} twice" })
end.freeze
AD_CP_BOND_AT = 50
AD_COMP_PASSIVES["passives"].each do |pid, p|
  innate = AD_COMP_PASSIVES["companions"].values.any? { |(i, _)| i == pid }
  role = AD_COMP_PASSIVES["roles"].value?(pid)
  learn = if innate then { level: 1, auto: true }
          elsif role then { bond: AD_CP_BOND_AT, auto: true }
          end
  mods = Array(p["mods"]).map { |stat, value| { stat: stat.to_s, value: value } }
  companion_ability pid.to_sym, **{ name: p["name"], kind: :passive, description: p["description"], slots: 0,
                                    mods: mods.empty? ? nil : mods, learn: learn }.compact
end

# How a frontier companion is obtained (companions_frontier.yml `acquire`).
def ad_frontier_acquisition(id, c)
  a = c["acquire"]
  base = { name: "#{a['method'].capitalize}: #{c['name'].downcase}", method: a["method"].to_sym, templates: ["ad_#{id}"] }
  case a["method"]
  when "purchase"
    companion_acquisition :"ad_buy_#{id}", **base, npcs: %w[ad_frontier:menagerie_keeper],
                                                     costs: { money: { ADLib.currency.to_sym => c["price"].to_i } }
  when "tame"
    companion_acquisition :"ad_tame_#{id}", **base, targets: ["ad_catalog:#{a['target']}"], bait: a["bait"].map { |b| "ad_catalog:#{b}" },
                                                      chance: a["chance"], skill: { perception: 0.004, intelligence: 0.002 }, duration: 4,
                                                      trust: { gain: 1, needed: a["trust"] }, interrupt: %w[move combat damage],
                                                      failure: { trust_loss: 1, message: "It shies away into the dark." }
  when "hatch"
    companion_acquisition :"ad_hatch_#{id}", **base, egg: "ad_catalog:#{a['egg']}", incubation: a["incubation"]
  when "manufacture"
    companion_acquisition :"ad_build_#{id}", **base, station: "fabricator", costs: { items: [{ proto: "ad_catalog:#{a['kit']}", qty: 1 }] }
  when "quest"
    companion_acquisition :"ad_earn_#{id}", **base
  end
end

# (1.0.13) companion techniques (lib/companion_techniques.rb): the basic,
# the role's passive and six of its own, with a slot to spare
AD_COMP_SLOTS = 9

# -- templates and evolutions -------------------------------------------------------------------------------
AD_RECOVERY = { "beast" => :ad_rest, "construct" => :ad_rebuild, "familiar" => :ad_recall }.freeze
AD_STORAGE = { "beast" => "stable", "construct" => "workshop", "familiar" => nil }.freeze

AD_ALL_COMPANIONS.each do |civ, list|
  list.each do |id, c|
    stats = c["stats"].transform_keys(&:to_sym)
    total = stats.values.sum
    raise YamiMUD::ContentError, "ashen_dominion: companion #{id} has #{total} statistic points, not #{COMPANION_BUDGET}" unless total == COMPANION_BUDGET

    layout = c["category"] == "construct" ? :machine : :quadruped
    companion_template :"ad_#{id}", name: c["name"], category: c["category"].to_sym, proto: "ad_catalog:companion_#{id}",
                                    growth: c["growth"].to_sym, bond: :ad_bond, behavior: (Array(c["modes"]).include?("defensive") ? :defensive : :passive), ability_slots: AD_COMP_SLOTS,
                                    recovery: AD_RECOVERY[c["category"]], layout: layout,
                                    transferable: c["category"] != "familiar", bind: c["category"] == "familiar" do
      stats(**stats)
      innate, = AD_COMP_PASSIVES["companions"].fetch(id)
      role_passive = AD_COMP_PASSIVES["roles"].fetch(c["role"])
      abilities c["abilities"] + [innate, role_passive] + ADCompTech.own(id)
      # (1.0.13) a beginner's pair: its basic and its first technique
      starting [c["abilities"].first, innate, ADCompTech.id(id, "strike")]
      care Array(c["care"])
      modes Array(c["modes"]) | ADCompanionModes::GRANTED
      personalities Array(c["personalities"]) if c["personalities"]
      props({ civilization: civ, role: c["role"], kind: c["kind"] })
    end
    evo = c["evolves"]
    # (1.0.13) its own look as well as its own name (ad_catalog:cf_<id>_evolved)
    companion_template :"ad_#{id}_evolved", name: evo["to"], inherits: :"ad_#{id}", proto: "ad_catalog:cf_#{id}_evolved" do
      stats(**evo["stats"].transform_keys(&:to_sym))
      innate, = AD_COMP_PASSIVES["companions"].fetch(id)
      # (1.0.13) its ultimate is only for what it becomes
      abilities c["abilities"] + [innate, AD_COMP_PASSIVES["roles"].fetch(c["role"])] + ADCompTech.own(id) + [ADCompTech.id(id, "ultimate")]
      props({ civilization: civ, role: c["role"], kind: c["kind"], stage: "evolved" })
    end
    companion_evolution :"ad_#{id}_evolution", name: "Becoming #{AD_ARTICLE.(evo['to'])}", from: ["ad_#{id}"], to: :"ad_#{id}_evolved",
                                               requires: { all: [{ level: 10 }, { bond: 30 }] },
                                               description: "#{evo['description']} Its own way: its own shape, its evolution passive and ultimate.",
                                               grants: [AD_COMP_PASSIVES["companions"].fetch(id)[1], ADCompTech.id(id, "ultimate")]

    if %w[frontier rare].include?(civ)
      ad_frontier_acquisition(id, c)
      next
    end

    vendor = ADLib.civ(civ)
    npc = { "iron_dominion" => "ad_kharn:kennelmaster", "veiled_covenant" => "ad_hollowmere:beastwarden",
            "meridian_collective" => "ad_meridian:foundry_clerk" }.fetch(civ)
    companion_acquisition :"ad_buy_#{id}", name: "Buying a #{c['name'].downcase}", method: :purchase, templates: ["ad_#{id}"],
                                           npcs: [npc], costs: { money: { ADLib.currency.to_sym => c["price"].to_i } },
                                           requires: { faction: vendor["faction"], min: ADLib.setting(:training, :cross_training_standing) || 50 }
  end
end

# -- defeat, recovery, storage ----------------------------------------------------------------------------
companion_recovery :ad_rest, name: "Licking its wounds", outcome: :injury, delay: 90, health: 50, bond_loss: 1
companion_recovery :ad_recall, name: "Back into the aether", outcome: :dismiss, health: 100
companion_recovery :ad_rebuild, name: "Wrecked", outcome: :reconstruct,
                                npcs: %w[ad_kharn:kennelmaster ad_meridian:foundry_clerk ad_kharn:engine_marshal],
                                costs: { money: { ADLib.currency.to_sym => 25 } }, health: 100

companion_storage :ad_kennels, name: "the Kharn Kennels", rooms: %w[ad_kharn:kennels], npcs: %w[ad_kharn:kennelmaster], hold: "companions:pens",
                               categories: %w[beast construct], capacity: 20, fee: { ADLib.currency.to_sym => 2 }, care: 0.5
companion_storage :ad_grotto, name: "the Beastwarden's Grotto", rooms: %w[ad_hollowmere:beastwardens_grotto], npcs: %w[ad_hollowmere:beastwarden],
                              hold: "companions:pens", categories: %w[beast familiar], capacity: 20, fee: { ADLib.currency.to_sym => 2 }, care: 0.5
# (1.0.9) the expansion's pens: Kharn's war-beast pens, the Covenant's
# moth rookery and the Concord's menagerie
companion_storage :ad_war_pens, name: "the War-Beast Pens", rooms: %w[ad_kharn:war_beast_pens], npcs: %w[ad_kharn:beast_handler],
                                hold: "companions:pens", categories: %w[beast construct familiar], capacity: 20, fee: { ADLib.currency.to_sym => 2 }, care: 0.5
companion_storage :ad_rookery, name: "the Moth Rookery", rooms: %w[ad_hollowmere:moth_rookery], npcs: %w[ad_hollowmere:beast_handler],
                               hold: "companions:pens", categories: %w[beast construct familiar], capacity: 20, fee: { ADLib.currency.to_sym => 2 }, care: 0.5
companion_storage :ad_menagerie, name: "the Concord Menagerie", rooms: %w[ad_frontier:menagerie], npcs: %w[ad_frontier:beast_handler],
                                 hold: "companions:pens", categories: %w[beast construct familiar], capacity: 30, fee: { ADLib.currency.to_sym => 2 }, care: 0.5
companion_storage :ad_foundry, name: "the Drone Foundry", rooms: %w[ad_meridian:drone_foundry], npcs: %w[ad_meridian:foundry_clerk],
                               hold: "companions:pens", categories: %w[construct beast], capacity: 20, fee: { ADLib.currency.to_sym => 2 }, care: 0.5

# Constructs take plating (an augmentation of the framework).
companion_fusion :ad_plating, name: "Drone plating", kind: :augmentation,
                              sources: AD_ALL_COMPANIONS.map(&:last).flat_map { |l| l.select { |_, c| c["category"] == "construct" }.keys.map { |k| "ad_#{k}" } },
                              item: "ad_catalog:drone_plating", max: 2, mods: { durability: 3 }

# (1.0.9) "A Spark in the Ruins": the menagerie keeper wakes the sentinel
# core for whoever completes it (once: the quest is not repeatable).
on(:quest_completed) do |e|
  next unless e[:quest].to_s == "concord_spark" && e[:actor].is_a?(YamiMUD::Character)

  api = ADHooks.api(e[:actor]) or next
  begin
    api.companions.grant!(e[:actor], "ad_sentinel_core", source: "quest")
    e[:actor].send_text("Keeper Amadi sets the sentinel core into a frame of black metal. Its glyphs wake, and it turns to you.")
  rescue YamiMUD::ValidationError => err
    e[:actor].send_text("The keeper frowns: #{err.message}")
  end
end

# Companion levels give Legacy (settings legacy.companion_level).
on(:companion_leveled) do |e|
  owner = e[:owner]
  next unless owner.is_a?(YamiMUD::Character)

  api = ADHooks.api(owner) or next
  ADLegacy.award(owner, api, ADLib.setting(:legacy, :companion_level).to_i, "a companion grew")
end
