# frozen_string_literal: true

# Equipment appearance effects (docs/EFFECTS.md): an example set of effect
# categories, effects and an appearance score, built on the equipment and
# advancement packs. Every name, colour and number here is content: a game
# renames, removes or replaces it with configure_/remove_ or Studio records.
#
# Load after appearance and advancement:
#   game.content_packs: [example, worldkit, rpg, appearance, resources, equipment, combat, vehicles, economy, advancement, effects]

help_topic :effects, summary: "The visible effects of your equipment.",
                     commands: [["effects", "yours"], ["effects inspect <item>", "one explained"], ["effects mode simple | off", "how effects are shown to you"]],
                     examples: [["effects inspect sword", "why it glows"]],
                     text: <<~TEXT
  Advanced, rare or enchanted equipment can show it: flames along a blade,
  runes that glow, an aura when your equipment resonates. Others see only
  what they could see anyway: nothing in the dark, nothing under a closed
  cloak unless it shines through. Effects never change what the equipment
  does.
TEXT

appearance_policy palette: { crimson: "red", gold: "byellow", azure: "bblue", violet: "bmagenta", silver: "bwhite",
                             emerald: "bgreen", ember: "#ff7a1a" }

# -- categories (builders add their own) --------------------------------------------------------

effect_category :flame, name: "Flames", visibility: :transparent, short: "burning", order: 1
effect_category :glow, name: "Glows", visibility: :opaque, short: "glowing", order: 2
effect_category :runes, name: "Runes", visibility: :exposed, short: "rune-marked", order: 3
effect_category :aura, name: "Auras", visibility: :projected, short: "wreathed in light", order: 4
effect_category :hum, name: "Sounds", visibility: :audible, order: 5

# -- item effects ---------------------------------------------------------------------------------

# Refinement made visible: an edge that catches the light from +5, a
# glow from +10 that shines through cloth (opaque coverage: its "covered"
# text), replaced by the master's flames once ascended.
appearance_effect :keen_gleam, name: "Keen gleam", category: :glow, auto: true, applies: %w[weapon],
                               colors: %w[silver], ansi: %w[bwhite], short: "gleaming",
                               text: "{His} {item}'s edge gleams {color}.", detail: "Its edge gleams {color}, honed past any whetstone's reach.",
                               room: "{his} {item} gleaming", group: :blade_light, priority: 10,
                               when: { track: { id: :refinement, min: 5 } }

appearance_effect :inner_glow, name: "Inner glow", category: :glow, auto: true, applies: %w[weapon armor shield],
                               colors: %w[azure], ansi: %w[bblue], short: "glowing {color}",
                               text: "A soft {color} light seeps from {his} {item}.", detail: "A soft {color} light seeps from deep within it.",
                               covered: "A faint {color} light shows through {his} clothing.", vague: "Something about {him} glows faintly.",
                               activate: "{owner} {item} begins to glow {color}.", deactivate: "The glow in {owner} {item} fades.",
                               group: :blade_light, priority: 20, when: { track: { id: :refinement, min: 10 } }

appearance_effect :ascendant_flame, name: "Ascendant flame", category: :flame, auto: true, applies: %w[weapon],
                                    colors: %w[crimson gold], ansi: %w[red byellow], style: %w[bold],
                                    short: "wreathed in {color} flame",
                                    text: "{color} flames run along {his} {item}, edged in {color2}.",
                                    detail: "{Color} flames run along it, edged in {color2}, and leave no soot.",
                                    room: "{his} {item} wreathed in {color} flame", vague: "Firelight dances about {him}.",
                                    activate: "Flames kindle along {owner} {item}.", deactivate: "The flames on {owner} {item} gutter out.",
                                    combat: "{Color} fire trails {owner} {item} through the air.",
                                    replaces: %w[keen_gleam], group: :blade_light, priority: 30,
                                    when: { track: { id: :ascension, min: 1 } },
                                    customize: { colors: %w[crimson gold azure violet emerald ember], styles: true, text: true,
                                                 fee: { crowns: 25 } } do
  style :cold, name: "Cold fire", colors: %w[azure silver], text: "Cold {color} fire creeps along {his} {item}.",
               short: "sheathed in cold {color} fire"
  style :smoke, name: "Smouldering", short: "smouldering {color}", text: "{His} {item} smoulders, {color} embers drifting from it."
end

appearance_effect :socket_spark, name: "Gem spark", category: :glow, auto: true, applies: %w[weapon armor shield jewelry],
                                 colors: %w[crimson], ansi: %w[red], short: "sparkling",
                                 text: "A {color} spark winks in {his} {item}'s setting.", detail: "A {color} spark winks in its setting.",
                                 when: { socketed: { type: :gem } }, priority: 5

appearance_effect :old_runes, name: "Old runes", category: :runes, applies: %w[weapon armor shield],
                              colors: %w[gold], ansi: %w[byellow], short: "rune-carved",
                              text: "Old {color} runes are cut into {his} {item}.", detail: "Old {color} runes are cut into it.",
                              when: { not: { broken: true } }

appearance_effect :battle_worn, name: "Battle-worn", category: :runes, auto: true, applies: %w[weapon armor shield],
                                short: "battle-scarred", text: "{His} {item} is nicked and scarred from hard use.",
                                detail: "It is nicked and scarred from hard use.", priority: -10,
                                when: { durability: { max: 40 } }, suppressible: true

# Shown only after dark (re-checked when the hour, weather or a world
# condition changes, and on every move).
appearance_effect :moonlit, name: "Moonlit", category: :glow, auto: true, applies: %w[jewelry],
                            colors: %w[silver], ansi: %w[bwhite], short: "moon-pale",
                            text: "{His} {item} catches a light that isn't there.", when: { light: { max: 40 } }

# Machines: a reactor's glow on the vehicle itself (independent of who
# pilots it), and a hum only those nearby hear (in the dark too).
appearance_effect :reactor_glow, name: "Reactor glow", category: :glow, auto: true, applies: %w[component],
                                 colors: %w[azure], ansi: %w[bcyan], short: "glowing {color}",
                                 text: "{His} fusion core glows {color} through the vents.", room: "its vents glowing {color}",
                                 when: { proto: "motorpool:fusion_core", worn: true }
appearance_effect :reactor_hum, name: "Reactor hum", category: :hum, auto: true, applies: %w[component],
                                sound: "A low hum comes from {him}.", short: "humming", text: "It hums.",
                                when: { proto: "motorpool:fusion_core", worn: true }

# Unlockable cosmetics: bought from the forgehall's master smith, learned
# from a scroll, earned at ascension 3.
appearance_effect :starlight, name: "Starlight shimmer", category: :glow, colors: %w[violet silver], ansi: %w[bmagenta bwhite],
                              short: "shimmering with starlight", text: "Motes of {color} starlight drift about {his} {item}.",
                              detail: "Motes of {color} starlight drift about it.", room: "{his} {item} shimmering with starlight",
                              customize: { colors: true }, unlock: { npcs: %w[forgehall:master_smith], fee: { crowns: 50 } }
appearance_effect :master_mark, name: "Master's mark", category: :runes, colors: %w[gold], ansi: %w[byellow],
                                short: "master-marked", text: "A master's {color} mark is struck into {his} {item}.",
                                unlock: { track: :ascension, level: 3 }

# Temporary: a quenching oil (apply_effect for 60 seconds) overrides
# whatever else lights the blade while it lasts.
appearance_effect :oil_sheen, name: "Quenching sheen", category: :glow, colors: %w[emerald], ansi: %w[bgreen],
                              short: "slick with {color} oil", text: "{His} {item} is slick with {color} oil.",
                              group: :blade_light, override: true, duration: 60, priority: 0

# -- wearer effects (combined: sets and resonance, never recomputed here) ---------------------

appearance_effect :resonant_aura, name: "Resonant aura", category: :aura, scope: :wearer, auto: true,
                                  colors: %w[gold], ansi: %w[byellow], short: "wreathed in {color} light",
                                  text: "A faint {color} aura hangs about {him}, where {his} equipment hums as one.",
                                  room: "wreathed in a faint {color} aura", vague: "A faint glow hangs about {him}.",
                                  activate: "Your equipment hums as one, and a {color} aura settles about you.",
                                  deactivate: "The aura about you fades.", priority: 50,
                                  when: { resonance: { id: :attunement, threshold: 25 } }

appearance_effect :shadow_veil, name: "Shadow veil", category: :aura, scope: :wearer, auto: true,
                                text: "Shadows cling to {him} more than the light allows.", vague: "The shadows seem deeper about {him}.",
                                visibility: :senses, senses: %w[magic], when: { set: { id: :shadowstalker, pieces: 2 } }

appearance_effect :potion_glow, name: "Elixir glow", category: :aura, scope: :wearer, colors: %w[emerald], ansi: %w[bgreen],
                                short: "glowing {color}", text: "{His} skin gives off a faint {color} glow.",
                                room: "faintly glowing {color}", duration: 120

# -- an appearance score -------------------------------------------------------------------------

appearance_score :splendour, name: "Splendour", description: "How striking a weapon has become.", applies: %w[weapon] do
  points({ per_level: 1, per_tier: 2, tracks: { ascension: 3 }, sockets: 2, socket_types: { gem: 1 },
           quality: { fine: 1, superior: 2, exceptional: 4, masterwork: 6, perfect: 8 } })
  threshold 20, :old_runes
end

# Trusted pack predicates: a condition only code can express.
effect_condition(:named) { |item, _wearer, _api| item && item["named"] }

# == Entity effects (0.25.0) ======================================================================
# Effects of people, mounts, companions and machines themselves. Roles
# (entities:) come from what something is (character, npc, mount, vehicle,
# its vehicle category such as mech or riding_animal) and its role flags
# (companion, pet, familiar, summon, construct). Their state (a companion's
# stage, a bond, a mount's evolution) is the entity's own props: this pack
# only reads them; it is no pet or evolution system.

effect_category :mist, name: "Mists and shadows", visibility: :projected, short: "shadowed", order: 6
effect_category :trail, name: "Movement trails", visibility: :projected, order: 7
effect_category :machine, name: "Mechanical illumination", visibility: :transparent, short: "lit", order: 8
effect_category :spectral, name: "Spectral manifestations", visibility: :senses, order: 9

# Eyes that burn red while a vampire: on the eyes (else the face or head);
# a mask hides them, and a disguise keeps them from giving her away.
appearance_effect :crimson_eyes, name: "Crimson eyes", category: :glow, scope: :entity, entities: %w[character npc],
                                 colors: %w[crimson], ansi: %w[red], short: "red-eyed",
                                 text: "A dull {color} light burns in {his} {part}.", attach: %w[eyes face head], when_covered: :hide,
                                 room: "{his} eyes burning {color}",
                                 vague: "Two points of red light hang in the dark.", priority: 40
configure_appearance_transformation :vampire, fx: %w[crimson_eyes]

# A mount's hooves in flames once it has evolved (its own prop
# "evolution"), only while it moves; on its hooves, else its feet or legs.
appearance_score :mount_glory, name: "Glory", entities: %w[mount] do
  points({ entity_props: { evolution: 10 } })
  threshold 20, :flaming_hooves
end
appearance_effect :flaming_hooves, name: "Flaming hooves", category: :flame, scope: :entity, entities: %w[mount],
                                   colors: %w[crimson ember], ansi: %w[red #ff7a1a], short: "fire-hooved",
                                   text: "{color} flames dance around {his} {part}.", attach: %w[hooves feet legs],
                                   states: %w[moving combat], move: "{his} {part} trailing {color} embers",
                                   state_text: { running: "{color} fire streams from {his} {part} at every stride." },
                                   intensity_from: { from: :score, id: :mount_glory, steps: [40, 60] },
                                   stages: { "3": { text: "Roaring {color} fire wraps {his} {part}, scorching the air." } },
                                   when_missing: :hide, customize: { colors: %w[crimson azure violet emerald], intensity: [1, 3] }

# A companion's shadows (a flag "companion"; its prop "stage" and "bond"
# are its own, set by whatever raises it).
appearance_effect :drifting_shadows, name: "Drifting shadows", category: :mist, scope: :entity, auto: true, entities: %w[companion pet familiar],
                                     colors: %w[violet], ansi: %w[bmagenta], short: "shadow-wreathed",
                                     text: "Faint {color} shadows drift from {his} coat.",
                                     when: { entity_prop: { key: "stage", in: %w[shadow abyssal] } },
                                     intensity_from: { from: :prop, key: "bond", steps: [50, 90] },
                                     stages: { "2": { text: "{Color} shadows drift from {his} coat with every movement." },
                                               "3": { text: "Thick {color} shadow pours from {him}, swallowing the light." } },
                                     move: "trailing wisps of {color} shadow",
                                     summon: "{Color} shadows gather and take shape.", dismiss: "{His} shadows unravel into nothing.",
                                     customize: { colors: true }

# A mech's reactor: blue light through its conduits while powered; sparks
# when the reactor is damaged; a flood of light when it powers up.
appearance_effect :reactor_conduits, name: "Reactor conduits", category: :machine, scope: :entity, auto: true, entities: %w[mech],
                                     colors: %w[azure], ansi: %w[bblue], short: "conduit-lit",
                                     text: "{Color} energy pulses through the conduits around {his} {part}.", attach: %w[reactor torso], when_covered: :show,
                                     when: { powered: true }, when_damaged: :text, damaged: "Sparks spit from {his} damaged {part}.",
                                     actions: { power_on: "{Color} light floods {his} conduits as the reactor wakes." },
                                     state_text: { combat: "{Color} energy surges through the conduits around {his} {part}." }

# A halo unlocked by a blessing (a character's flag), its intensity theirs to choose.
appearance_effect :radiant_halo, name: "Radiant halo", category: :aura, scope: :entity, entities: %w[character],
                                 colors: %w[gold], ansi: %w[byellow], short: "haloed", text: "A soft {color} halo hangs above {his} head.",
                                 room: "beneath a soft {color} halo", unlock: { when: { flag: "blessed" } },
                                 customize: { colors: true, intensity: [1, 3] },
                                 stages: { "3": { text: "A blazing {color} halo crowns {him}." } }

# Seen only by those who can see spirits (their flag), whatever the light.
appearance_effect :spirit_tether, name: "Spirit tether", category: :spectral, scope: :entity, auto: true,
                                  text: "A thread of pale light ties {him} to something unseen.", visibility: :observer,
                                  observers: { flag: "spirit_sight" }, when: { flag: "bound_spirit" }

# Frost underfoot while moving through the cold (a status or a flag).
appearance_effect :frost_steps, name: "Frost steps", category: :trail, scope: :entity, auto: true, entities: %w[character npc companion],
                                text: "Frost creeps from {his} feet.", attach: %w[feet legs], states: %w[moving],
                                move: "leaving rime on the ground", when: { status: %w[frostbound] }
