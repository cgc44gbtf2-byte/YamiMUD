# frozen_string_literal: true

# (1.0.12) How progress shows in Ashen Dominion: appearance effects that come
# from play, never granted by hand. Each civilization has its own colours:
# the Iron Dominion ember, the Veiled Covenant violet, the Meridian
# Collective azure. Words only: none of these changes a statistic.
#
#   - an heirloom's Lineage (it grows with its bearer's deeds): its marks
#     wake at Lineage 4 and are a legend at 12;
#   - a gem in an ascended weapon's socket glows in its setting;
#   - an evolved companion shows what it has become;
#   - Mirage Step, the legendary passive: the air wavers about its bearer;
#   - Ashmaw's Bane (the achievement) unlocks a mantle of black glass dust
#     for those who were there ('effects use glassfang mantle on me').

AD_FX_COLORS = { "iron_dominion" => [%w[ember], %w[#ff7a1a]], "veiled_covenant" => [%w[violet], %w[bmagenta]],
                 "meridian_collective" => [%w[azure], %w[bcyan]] }.freeze

# -- heirlooms: Lineage ------------------------------------------------------------------------------

AD_LINEAGE_LOOKS = {
  "iron_dominion" => {
    wake: { text: "Old oath-marks along {his} {item} glow {color}.", detail: "Old oath-marks along it glow {color}, one for every oath kept.",
            room: "{his} {item} glowing with oath-marks", short: "oath-marked" },
    legend: { text: "{Color} light runs through every notch of {his} {item}: three generations of the ramparts, remembered.",
              detail: "{Color} light runs through every notch in it: three generations of the ramparts, remembered.",
              room: "{his} {item} burning with old oaths", short: "burning with old oaths" }
  },
  "veiled_covenant" => {
    wake: { text: "{His} {item} murmurs, and {color} light moves in it like breath.", detail: "It murmurs, and {color} light moves in it like breath.",
            room: "{his} {item} murmuring {color}", short: "murmuring" },
    legend: { text: "{Color} voices thread through {his} {item}, every hand that ever held it whispering at once.",
              detail: "{Color} voices thread through it, every hand that ever held it whispering at once.",
              room: "{his} {item} whispering in {color} voices", short: "whispering" }
  },
  "meridian_collective" => {
    wake: { text: "Tally lines on {his} {item} light {color}, one by one.", detail: "Tally lines on it light {color}, one by one.",
            room: "{his} {item} lit with {color} tallies", short: "tally-lit" },
    legend: { text: "{His} {item} hums with {color} light, its whole history scrolling through the metal.",
              detail: "It hums with {color} light, its whole history scrolling through the metal.",
              room: "{his} {item} humming with {color} history", short: "humming with history" }
  }
}.freeze

AD_LINEAGE_LOOKS.each do |civ, looks|
  colors, ansi = AD_FX_COLORS.fetch(civ)
  appearance_effect :"ad_lineage_#{civ}", name: "Lineage awakened", category: :runes, auto: true, colors: colors, ansi: ansi,
                                           applies: %w[weapon armor shield jewelry accessory implant component],
                                           when: { tag: [civ], track: { id: :lineage, min: 4, max: 11 } }, priority: 60,
                                           **looks[:wake]
  appearance_effect :"ad_lineage_#{civ}_legend", name: "Lineage of legend", category: :runes, auto: true, colors: colors, ansi: ansi,
                                                  style: %w[bold], applies: %w[weapon armor shield jewelry accessory implant component],
                                                  when: { tag: [civ], track: { id: :lineage, min: 12 } }, priority: 65,
                                                  activate: "The marks on your {item} blaze {color}, and stay lit.", **looks[:legend]
end

# -- gems ------------------------------------------------------------------------------------------------

{ "ember_garnet" => [%w[ember], %w[#ff7a1a], "The garnet set in {his} {item} smoulders {color}.", "The garnet set in it smoulders {color}."],
  "veil_opal" => [%w[violet], %w[bmagenta], "{Color} light turns slowly in the opal set in {his} {item}.",
                  "{Color} light turns slowly in the opal set in it."],
  "lattice_sapphire" => [%w[azure], %w[bcyan], "Circuitry flickers {color} through the sapphire in {his} {item}.",
                         "Circuitry flickers {color} through the sapphire set in it."] }.each do |gem, (colors, ansi, text, detail)|
  appearance_effect :"ad_gem_#{gem}", name: "#{gem.split('_').map(&:capitalize).join(' ')} light", category: :glow, auto: true,
                                       colors: colors, ansi: ansi, applies: %w[weapon armor jewelry], text: text, detail: detail,
                                       short: "gem-lit", replaces: %w[socket_spark], priority: 8,
                                       when: { socketed: { type: :gem, proto: ["ad_catalog:#{gem}"] } }
end

# -- evolved companions ("it": a creature or a machine, whatever its look's template says) -----------------------------------------------------------------------------------

{ "iron_dominion" => ["Plating along its flanks glows {color} at the seams.", "glowing {color} at the seams"],
  "veiled_covenant" => ["{Color} motes drift from it like slow sparks.", "trailing {color} motes"],
  "meridian_collective" => ["{Color} light pulses along its cybernetic lines.", "pulsing {color} along its lines"] }.each do |civ, (text, room)|
  colors, ansi = AD_FX_COLORS.fetch(civ)
  appearance_effect :"ad_evolved_#{civ}", name: "Evolved", category: :glow, scope: :entity, auto: true, entities: %w[companion pet familiar],
                                          colors: colors, ansi: ansi, text: text, room: room, short: "evolved", priority: 40,
                                          when: { all: [{ entity_prop: { key: "stage", eq: "evolved" } },
                                                        { entity_prop: { key: "civilization", eq: civ } }] }
end

# -- Mirage Step, the legendary passive ------------------------------------------------------------------

appearance_effect :ad_mirage_shimmer, name: "Mirage shimmer", category: :mist, scope: :entity, auto: true, entities: %w[character],
                                      colors: %w[gold], ansi: %w[byellow],
                                      text: "The air about {him} wavers, as if {he} {is} not quite where {he} stand{s}.",
                                      room: "wavering like a mirage", short: "shimmering", priority: 70,
                                      when: { flag: "ad_mirage_step" }

# -- earned: Ashmaw's Bane --------------------------------------------------------------------------------

appearance_effect :ad_glassfang_mantle, name: "Glassfang mantle", category: :aura, scope: :entity, entities: %w[character],
                                        colors: %w[black silver], ansi: %w[bblack bwhite],
                                        text: "A mantle of black glass dust hangs about {his} shoulders, glittering {color2}.",
                                        room: "mantled in glittering black glass", short: "glass-mantled", priority: 75,
                                        unlock: { when: { flag: "ad_ashmaw_bane" } }, customize: { colors: true }
