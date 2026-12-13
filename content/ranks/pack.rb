# frozen_string_literal: true

# Equipment ranks (docs/ADVANCEMENT.md#equipment-ranks): an example armor
# rank and weapon rank, with cosmetic appearance effects for the higher
# ranks. Every name, number, colour and word here is content: a game
# renames, rescales, removes or replaces it with configure_/remove_ or
# Studio records (Equipment > Definitions > equipment rank; Equipment >
# Ranks to try a formula on real equipment).
#
# Ranks give no bonuses (gear_policy rank_bonuses: false, the default),
# never replace set bonuses, and restrict nothing.
#
# Load after equipment and advancement (and appearance, for the effects):
#   game.content_packs: [..., equipment, advancement, appearance, effects, ranks]

help_topic :ranks, summary: "Armor and weapon ranks", category: :equipment, keywords: %w[rank score leaderboard armor weapon],
                   syntax: ["ranks", "ranks <companion or mount>", "ranks top [armor|weapon]"], text: <<~TEXT
  Your equipment earns a rank. Armor rank adds up everything you wear that
  is not a weapon (heavier pieces in the chest count for more); weapon rank
  is your best weapon's own. Quality, rarity, refinement, ascension, gems in
  sockets, protection or damage, and repair all count: a battered piece is
  worth less until it is mended.

  Ranks show in 'equipment', 'stats', when anyone looks at you, and on each
  weapon you inspect. Others can tell your ranks, and see their marks,
  only while they can see the equipment behind them: a cloak over your
  armor or a concealed blade tells them nothing. The highest ranks give
  off an aura that shows even so. Ranks are cosmetic: they give no bonus
  and restrict nothing.

  'ranks' shows yours and how far the next one is; 'ranks <name>' a
  companion's or mount's; 'ranks top' the best scores in the game.
TEXT

# -- the look of rank ---------------------------------------------------------------------------

# Rank marks are borne by the equipment itself: seen only while the
# equipment the rank counts can be seen (under a cloak, or with the blade
# concealed, they show nothing). The two highest marks are auras that
# project past clothes and cloaks (visibility: :projected).
effect_category :rank_mark, name: "Rank marks", visibility: :equipment, short: "marked by rank", order: 20

appearance_effect :steel_bearing, name: "Steel bearing", category: :rank_mark, scope: :entity, entities: %w[character npc companion mount],
                                  colors: %w[silver], ansi: %w[bwhite], short: "armored in polished steel",
                                  text: "{His} armor is polished to a {color} sheen, every strap and rivet in order.",
                                  room: "in polished armor", vague: "Polished metal catches what light there is.", priority: 5
appearance_effect :gilded_bearing, name: "Gilded bearing", category: :rank_mark, scope: :entity, entities: %w[character npc companion mount],
                                   colors: %w[gold], ansi: %w[byellow], short: "armored in {color}-chased plate",
                                   text: "{color} filigree runs along {his} armor, the work of masters.",
                                   room: "in {color}-chased armor", vague: "A warm glint of gold moves in the dark.",
                                   group: :armor_rank_look, priority: 20
appearance_effect :mythic_presence, name: "Mythic presence", category: :rank_mark, scope: :entity, visibility: :projected, entities: %w[character npc companion mount],
                                    colors: %w[crimson gold], ansi: %w[red byellow], short: "clad in legend",
                                    text: "{His} armor seems to drink the light, edged in {color}; the air about {him} is heavy, as before a storm.",
                                    room: "clad in armor of legend", vague: "Something about the dark there feels heavier.",
                                    activate: "Your armor settles about you like a held breath.", group: :armor_rank_look, priority: 30
appearance_effect :honed_menace, name: "Honed menace", category: :rank_mark, scope: :entity, entities: %w[character npc companion],
                                 colors: %w[silver], ansi: %w[bcyan], short: "carrying a deadly blade",
                                 text: "{His} weapon is carried like a promise: well-kept, well-used, and close to hand.",
                                 room: "with a deadly weapon at hand", priority: 15
appearance_effect :legendary_arms, name: "Legendary arms", category: :rank_mark, scope: :entity, visibility: :projected, entities: %w[character npc companion],
                                   colors: %w[crimson], ansi: %w[red], short: "bearing a legendary weapon",
                                   text: "{His} weapon draws the eye and will not let it go: a thing of {color} legend.",
                                   room: "bearing a legendary weapon", vague: "A {color} glint hangs in the dark like an ember.",
                                   activate: "Your weapon seems to wake in your hand.", group: :weapon_rank_look, priority: 35

# -- armor rank ---------------------------------------------------------------------------------

equipment_rank :armor, name: "Armor rank", measures: :armor, holders: %w[character npc companion mount], leaderboard: true, order: 1,
                       description: "Everything worn that is not a weapon, added up; heavier pieces where they matter most." do
  factor :base, 1
  factor :per_level, 0.5
  factor :tracks, { refinement: 1.5, ascension: 8, augmentation: 1.5 }
  factor :quality, { crude: -2, poor: -1, fine: 2, superior: 4, exceptional: 7, masterwork: 11, perfect: 16 }
  factor :rarity, { uncommon: 2, rare: 5, epic: 10, legendary: 18, mythic: 30, unique: 30 }
  factor :sockets, 4
  factor :attributes, { "armor.protection.*" => 1.0, "shield.block" => 0.2 }
  factor :condition, true # (a battered piece counts for less until repaired)
  slot_weights chest: 1.5, head: 1.0, legs: 1.0, back: 0.8, feet: 0.7, hands: 0.7, neck: 0.5, face: 0.5
  rank :bronze, min: 10, name: "Bronze", color: "{yellow}", description: "Kit that will turn a blow."
  rank :iron, min: 25, name: "Iron", color: "{white}", description: "Sound, serviceable protection."
  rank :steel, min: 45, name: "Steel", color: "{bwhite}", description: "Well-made armor, well-kept.",
               look: "{His} armor is good work, and kept like it.", effects: %w[steel_bearing]
  rank :gold, min: 80, name: "Gold", color: "{byellow}", description: "Masters' work, advanced past most.",
              look: "{His} armor marks {him} as someone of consequence.", effects: %w[gilded_bearing]
  rank :mythic, min: 140, name: "Mythic", color: "{bold}{red}", description: "Armor songs are written about.",
                look: "{His} armor is the stuff of legend.", effects: %w[mythic_presence]
end

# -- weapon rank --------------------------------------------------------------------------------

equipment_rank :weapon, name: "Weapon rank", measures: :weapon, holders: %w[character npc companion], leaderboard: true, order: 2,
                        description: "Each weapon on its own: its make, its advancement and what it can do." do
  factor :base, 2
  factor :per_level, 0.5
  factor :tracks, { refinement: 2, ascension: 10, sharpen: 1.5 }
  factor :quality, { crude: -2, poor: -1, fine: 3, superior: 6, exceptional: 10, masterwork: 15, perfect: 22 }
  factor :rarity, { uncommon: 3, rare: 7, epic: 14, legendary: 25, mythic: 40, unique: 40 }
  factor :sockets, 6
  factor :attributes, { "weapon.profiles.*.damage" => 1.5 }
  factor :condition, true
  rank :bronze, min: 10, name: "Bronze", color: "{yellow}"
  rank :iron, min: 22, name: "Iron", color: "{white}"
  rank :steel, min: 38, name: "Steel", color: "{bwhite}", effects: %w[honed_menace]
  rank :gold, min: 60, name: "Gold", color: "{byellow}", look: "{His} weapon is plainly no ordinary one.", effects: %w[honed_menace]
  rank :mythic, min: 100, name: "Mythic", color: "{bold}{red}", look: "{His} weapon is a legend in its own right.", effects: %w[legendary_arms]
end
