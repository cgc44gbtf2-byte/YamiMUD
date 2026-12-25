# frozen_string_literal: true

# Equipment ascension (docs/ASCENSION.md): an example built on the
# advancement pack's Ascension track and the armory's items. Every name,
# number, material and effect here is content: a game renames, removes or
# replaces it with configure_/remove_ or Studio records. Nothing in the
# engine is fantasy, science fiction or anything else.
#
# Load after equipment, advancement and effects (its looks are
# appearance effects; without the effects pack they simply don't show):
#   game.content_packs: [example, worldkit, rpg, resources, equipment, combat, economy, advancement,
#                        appearance, effects, ascension]

help_topic :ascension, summary: "Ascending equipment, specializations and reversion.",
                       commands: [["ascension", "what you carry"], ["ascension <item>", "its tiers, capacities and specializations"],
                                  ["ascension preview <item>", "what the next tier takes and gives"], ["ascend <item>", "the cost ('confirm' to do it)"],
                                  ["specializations <item>", "what suits it"], ["specialize <item> <specialization>", "give or improve one ('specialize remove <item>')"],
                                  ["revert <item>", "undo a tier: half its cost comes back"]],
                       examples: [["ascension preview sword", "what it would take"], ["ascend sword confirm", "do it"]],
                       text: <<~TEXT
  Refined weapons, armor and jewelry can ascend (Ascension I to III) at a
  master smith's: each tier makes room for more attributes and opens
  specializations. Ascension III is permanent. The Shadowstalker garb
  awakens instead ('ascend <piece> awakening'), and the set rewards
  ascended pieces worn together ('sets shadowstalker').
TEXT

# -- the advancement pack's Ascension track, given ascension tiers ------------------------------
# (its costs, chance and service stay the advancement pack's: essence, and
# a master's work; these add names, capacities, bonuses and reversion)

configure_enhancement :ascension, ascension: {
  capacity: { attributes: 6, specialized: 0 },
  tiers: [
    { name: "Ascension I", description: "The piece wakes.", capacity: { attributes: 1, specialized: 1 },
      item: { tracks: { refinement: 5 } } },
    { name: "Ascension II", description: "It remembers every blow.", capacity: { attributes: 1 },
      looks: %w[ascended_runes],
      variants: [{ if: { categories: %w[armor] }, attributes: [{ path: "armor.protection.*", op: :percent, value: 5 }] }] },
    { name: "Ascension III", description: "It will never be ordinary again.", capacity: { attributes: 1, specialized: 1 },
      irreversible: true, looks: %w[ascended_flames], hook: :ascension_toast,
      variants: [{ if: { categories: %w[weapon] }, sockets: { gem: 1 } }] }
  ],
  reversion: { allowed: true, full: true, materials: 0.5, money: 0.5, resources: 0.5,
               keep: { specializations: true, attributes: true, sockets: false, enchantments: true } }
}

# A smith's word when a piece reaches its last tier (any pack can listen
# to ascension_completed too).
ascension_hook :ascension_toast do |_kind, data, _api|
  data[:actor].send_text("The master smith nods slowly: few pieces ever get this far.") if data[:actor].respond_to?(:send_text)
end

# -- a second track: the Shadowstalker garb awakens -----------------------------------------------

ascension_track :awakening, name: "Awakening", description: "The shadow-woven garb remembers its maker." do
  applies %w[clothing weapon]; eligible({ rarities: %w[rare epic] }); chance 1; on_failure :none
  resource_cost :essence, { type: :table, values: [40, 90, 160] }
  capacity specialized: 0
  ascension_tier "Stirring", capacity: { specialized: 1 }, mods: [{ stat: :perception, op: :add, value: 2 }]
  ascension_tier "Wakeful", mods: [{ stat: :reflexes, op: :add, value: 2 }], looks: %w[waking_shadows]
  ascension_tier "Unbound", mods: [{ stat: :speed, op: :add, value: 3 }], unlocks: %w[umbral_step], irreversible: true
  reversion allowed: true, materials: 1, money: 1, resources: 0.75
end

configure_item_set :shadowstalker, ascension: {
  track: :awakening, mode: :cumulative,
  thresholds: [
    { key: :guarded, name: "Guarded", pieces: 2, mods: [{ stat: :durability, op: :add, value: 3 }] },
    { key: :thrifty, name: "Thrifty shadows", pieces: 4, mods: [{ stat: :energy_control, op: :percent, value: 5 }] },
    { key: :veiled, name: "Veiled in step", pieces: 2, specialization: :evasion, mods: [{ stat: :reflexes, op: :add, value: 3 }] },
    { key: :sovereign, name: "Shadow sovereign", complete: true, min_tier: 2, unlocks: %w[shadow_sovereignty],
      looks: %w[sovereign_shroud] }
  ]
}

# -- specializations --------------------------------------------------------------------------------
# One per piece (the "specialized" capacity), from a group: a new one of
# the same group replaces the old. Costs are essence, a rank at a time.

{
  brutality: ["Brutality", "Heavier blows.", %w[weapon], [{ stat: :strength, op: :add, value: 2 }],
              [{ path: "weapon.damage", op: :percent, value: 6 }]],
  precision: ["Precision", "Truer strikes.", %w[weapon], [{ stat: :perception, op: :add, value: 3 }], []],
  devastation: ["Devastation", "Blows that find the weak point.", %w[weapon], [{ stat: :ability_output, op: :add, value: 2 }], []],
  swiftness: ["Swiftness", "A quicker recovery between strikes.", %w[weapon], [{ stat: :speed, op: :add, value: 2 }], []],
  arcane: ["Arcane", "It carries power that is not muscle.", %w[weapon jewelry], [{ stat: :ability_output, op: :add, value: 3 }], []],
  fortification: ["Fortification", "It turns blows aside.", %w[armor shield], [{ stat: :durability, op: :add, value: 2 }],
                  [{ path: "armor.protection.*", op: :percent, value: 6 }]],
  efficiency: ["Efficiency", "Less effort for the same work.", %w[armor jewelry], [{ stat: :energy_control, op: :add, value: 3 }], []]
}.each do |id, (name, desc, applies, mods, attrs)|
  specialization id, name: name, description: desc, applies: applies, group: (applies.include?("weapon") ? :offense : :defense),
                     min_tier: 1, max_rank: 3, mods: mods, attributes: attrs,
                     resources: { essence: { type: :linear, base: 40, per: 40 } },
                     remove: { refund: 0.5 }, replace: { refund: 0 }
end

# A master's specialization: it needs the forgehall's master (or a
# runeforge, or someone strong enough to do the work themselves).
specialization :rupture, name: "Rupture", description: "It opens wards as easily as flesh.", applies: %w[weapon],
                         group: :offense, min_tier: 2, max_rank: 2, services: %w[master_smithing],
                         mods: [{ stat: :ability_output, op: :percent, value: 4 }],
                         resources: { essence: { type: :table, values: [150, 300] } }, looks: %w[rupture_glow],
                         remove: { refund: 0.5 }

# The awakened garb's own: matching pieces of the set reward it.
specialization :evasion, name: "Evasion", description: "Harder to pin down.", applies: %w[clothing], tracks: %w[awakening],
                         min_tier: 1, mods: [{ stat: :reflexes, op: :add, value: 1 }],
                         resources: { essence: 30 }, remove: { refund: 1 }

# -- resonance and ranks count ascension -----------------------------------------------------------

resonance_category :ascendance, name: "Ascendance", description: "Ascended equipment worn together." do
  applies %w[weapon armor shield jewelry clothing]
  points({ ascension: 4, specializations: { "*" => 1, rupture: 3 } })
  min_items 2
  threshold 8, name: "Kindred", mods: [{ stat: :durability, op: :add, value: 1 }]
  threshold 16, name: "Ascendant", mods: [{ stat: :ability_output, op: :add, value: 2 }], looks: %w[ascendant_halo]
end

# -- looks (appearance effects: cosmetic only) ---------------------------------------------------------

appearance_effect :ascended_runes, name: "Ascended runes", category: :runes, colors: %w[silver], ansi: %w[bwhite],
                                   short: "rune-traced", text: "{Color} runes pulse across {his} {item}.",
                                   detail: "{Color} runes pulse across it, slow as a heartbeat."
appearance_effect :ascended_flames, name: "Ascended flames", category: :flame, colors: %w[black violet], ansi: %w[bblack magenta],
                                    short: "coiled in {color} flame", text: "{Color} flames coil around {his} {item}.",
                                    detail: "{Color} flames coil around it without burning."
appearance_effect :rupture_glow, name: "Rupture glow", category: :glow, colors: %w[violet], ansi: %w[magenta],
                                 short: "haloed in {color}", text: "Faint {color} energy surrounds {his} {item}.",
                                 detail: "Faint {color} energy surrounds it."
appearance_effect :waking_shadows, name: "Waking shadows", category: :mist, colors: %w[grey], ansi: %w[bblack],
                                   short: "shadow-wrapped", text: "Shadows stir in the folds of {his} {item}.",
                                   detail: "Shadows stir in its folds."
appearance_effect :sovereign_shroud, name: "Sovereign shroud", category: :aura, scope: :wearer, colors: %w[black], ansi: %w[bblack],
                                     text: "A shroud of living shadow hangs about {him}.", vague: "The dark seems to gather about {him}.",
                                     room: "enveloped in living shadow"
appearance_effect :ascendant_halo, name: "Ascendant halo", category: :aura, scope: :wearer, colors: %w[crimson], ansi: %w[red],
                                   text: "A {color} aura radiates from {his} equipment.", vague: "A {color} glow hangs about {him}.",
                                   room: "wreathed in a {color} aura"

# -- NPCs and dialogue use the same operations --------------------------------------------------------
# A dialogue choice {"action": "master_ascends"} (or a routine step, or a
# world event's hook) has the forgehall's master ascend what the player
# wields: an ordinary ascension, with its costs, chance, events and
# record (api.gear.ascend; specialize, unspecialize and revert likewise).

world_action :master_ascends do
  run do |api, npc, player|
    g = api.gear
    item = g.worn_items(player).keys.find { |i| g.ascendable?(i) }
    svc = g.defs.adv_service("master_smithing")
    if item && svc
      begin
        g.ascend(player, item, service: [svc, npc])
      rescue StandardError => e
        player.send_text(e.message)
      end
    end
  end
end
