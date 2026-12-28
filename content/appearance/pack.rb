# frozen_string_literal: true

# Appearance and Identity (docs/APPEARANCE.md): default attributes,
# templates, body features, disguises, transformations, services and
# visible conditions. Genre-neutral words; a game renames, removes or adds
# with configure_/remove_ or Studio records. Nothing here touches
# statistics: appearance is description only.
#
# Load after the packs it describes (equipment, combat, vehicles), e.g.
#   game.content_packs: [example, worldkit, rpg, resources, equipment, combat, appearance]

help_topic :appearance, summary: "How you look, how others see you, and whom you know.",
                        commands: [["appearance", "how you look and what you may change"], ["appearance options <feature>", "the choices"],
                                   ["appearance set <feature> <value>", "change one thing"], ["describe", "write your own description"],
                                   ["describe self", "what others see (also 'visible')"], ["introduce self", "tell the room your name"],
                                   ["remember <someone> as <name>", "name a stranger for yourself"], ["identities", "whom you know"],
                                   ["disguise | undisguise", "change how you present yourself"], ["appearance services", "what people here can change"]],
                        examples: [["appearance set hair_color silver", "silver hair"], ["introduce self as Wren to guard", "a name for the guard only"]],
                        text: <<~TEXT
  Where people go by introductions, strangers are shown by their looks
  until you know them. 'appearance done' finishes character creation.
TEXT

# -- attributes --------------------------------------------------------------------------------
# section: lead ("a tall man with silver hair and blue eyes"), body ("He has
# pale skin..."), detail (sentences), voice (inspect), marks, hidden (only in
# the short description). Attributes sharing a noun merge ("long silver hair").

appearance_attribute :presentation, name: "Presentation", type: :choice, section: :hidden, group: :identity, order: 0,
                                    options: [{ value: "man" }, { value: "woman" }, { value: "person" }], default: "person",
                                    description: "How you present (the word others use for you, and your pronouns)."
appearance_attribute :height, name: "Height", type: :number, unit: "cm", min: 40, max: 300, default: 170, group: :size,
                              section: :hidden, short_rank: 10, order: 1,
                              bands: [[120, "very short"], [155, "short"], [185, nil], [205, "tall"], [999, "very tall"]]
appearance_attribute :weight, name: "Weight", type: :number, unit: "kg", min: 5, max: 500, group: :size, section: :hidden, order: 2,
                              description: "Kept for the game's own use (scales, carts, bridges); not described."
appearance_attribute :build, name: "Build", type: :choice, group: :build, section: :hidden, short_rank: 12, order: 3,
                             options: %w[slight slender lean wiry athletic muscular broad-shouldered stocky heavyset portly gaunt]
appearance_attribute :apparent_age, name: "Apparent age", type: :choice, group: :age, section: :detail, short_rank: 40, order: 4,
                                    options: [{ value: "young", short: "young" }, { value: "youthful" }, { value: "in the prime of life", short: nil },
                                              { value: "middle-aged", short: "middle-aged" }, { value: "older" }, { value: "elderly", short: "elderly" },
                                              { value: "ancient", short: "ancient" }],
                                    phrase: "{He} look{s} {value}."
appearance_attribute :skin_color, name: "Skin colour", type: :choice, group: :skin, noun: "skin", section: :body, order: 6,
                                  options: %w[pale fair olive tan brown dark ebony ashen grey blue green golden]
appearance_attribute :skin_texture, name: "Skin texture", type: :choice, group: :skin, noun: "skin", section: :body, order: 5,
                                    options: %w[smooth weathered freckled leathery scaled downy]
appearance_attribute :hair_color, name: "Hair colour", type: :choice, group: :hair, noun: "hair", part: :head, section: :lead, order: 11,
                                  short: "{value}-haired", short_rank: 11,
                                  options: %w[black brown chestnut auburn red copper blond golden silver grey white blue green violet]
appearance_attribute :hair_length, name: "Hair length", type: :choice, group: :hair, noun: "hair", part: :head, section: :lead, order: 10,
                                   options: %w[shaved cropped short shoulder-length long waist-length]
appearance_attribute :hair_style, name: "Hair style", type: :choice, group: :hair, part: :head, section: :lead, order: 12,
                                  phrase: "worn {value}",
                                  options: ["loose", "in a braid", "in a topknot", "tied back", "in locks", "in a crest", "slicked back"]
appearance_attribute :eye_color, name: "Eye colour", type: :choice, group: :eyes, noun: "eyes", part: :eyes, section: :lead, order: 20,
                                 options: ["brown", "dark brown", "hazel", "green", "grey", "blue", "pale blue", "amber", "black", "violet", "gold"]
appearance_attribute :facial_features, name: "Facial features", type: :text, group: :face, part: :face, section: :body, order: 30,
                                       max_length: 60, editable: :creation,
                                       description: "A phrase: 'a hooked nose', 'high cheekbones and a narrow chin'."
appearance_attribute :facial_hair, name: "Facial hair", type: :choice, group: :face_hair, part: :face, section: :body, order: 31,
                                   options: ["stubble", "a short beard", "a full beard", "a forked beard", "a moustache", "a goatee", "long sideburns"]
appearance_attribute :complexion, name: "Complexion", type: :choice, group: :complexion, part: :face, section: :body, order: 32,
                                  phrase: "a {value} complexion",
                                  options: %w[ruddy sallow rosy weathered flawless pockmarked]
appearance_attribute :voice, name: "Voice", type: :choice, group: :voice, section: :voice, order: 40, editable: :creation,
                             phrase: "{His} voice is {value}.",
                             options: ["deep", "low and gravelly", "soft", "bright", "husky", "lilting", "rasping", "melodious", "quiet"]
appearance_attribute :posture, name: "Posture", type: :choice, group: :posture, section: :detail, order: 41, editable: :player,
                               phrase: "{He} stand{s} {value}.",
                               options: ["straight-backed", "with a slight stoop", "with a soldier's bearing", "loosely, at ease", "hunched", "with easy grace"]
appearance_attribute :distinguishing_features, name: "Distinguishing features", type: :text, group: :marks, section: :detail,
                                               order: 50, max_length: 120, editable: :creation,
                                               description: "A sentence others notice: 'A silver ring glints in {his} left ear.'"
appearance_attribute :scars, name: "Scars", type: :marks, part: nil, section: :marks, order: 51, max_marks: 6, editable: :staff,
                             phrase: "{value} runs across {his} {part}."
appearance_attribute :tattoos, name: "Tattoos", type: :marks, section: :marks, order: 52, max_marks: 8, editable: :staff,
                               phrase: "{value} is inked on {his} {part}."
appearance_attribute :piercings, name: "Piercings", type: :marks, section: :marks, order: 53, max_marks: 10, editable: :staff,
                                 phrase: "{value} pierces {his} {part}."

# Mounts and vehicles have attributes of their own.
appearance_attribute :species, name: "Species", type: :text, group: :species, section: :hidden, order: 60, editable: :staff
appearance_attribute :size, name: "Size", type: :choice, group: :size, section: :hidden, short_rank: 10, order: 61, editable: :staff,
                            options: %w[small large huge massive]
appearance_attribute :coat_color, name: "Coat", type: :choice, group: :coat, noun: "coat", section: :lead, short_rank: 15, order: 62,
                                  editable: :staff, options: %w[bay chestnut black grey white dun dappled piebald roan golden]
appearance_attribute :markings, name: "Markings", type: :text, group: :markings, section: :detail, order: 63, max_length: 100, editable: :staff
appearance_attribute :chassis, name: "Chassis", type: :text, group: :chassis, section: :hidden, order: 70, editable: :staff
appearance_attribute :color_scheme, name: "Colour scheme", type: :text, group: :paint, section: :hidden, short_rank: 15, order: 71, editable: :staff
appearance_attribute :paint_finish, name: "Paint finish", type: :choice, group: :paint, section: :hidden, short_rank: 12, order: 72, editable: :staff,
                                    options: %w[gleaming matte weathered rust-streaked scorched camouflaged chromed]
appearance_attribute :decals, name: "Decals", type: :text, group: :decals, section: :detail, order: 73, editable: :staff, max_length: 120,
                              phrase: "{value}."
appearance_attribute :insignia, name: "Insignia", type: :text, group: :insignia, section: :detail, order: 74, editable: :staff, max_length: 80,
                                phrase: "{His} flanks bear {value}."
appearance_attribute :id_markings, name: "Identification markings", type: :text, group: :id_markings, section: :detail, order: 75,
                                   editable: :staff, max_length: 40, phrase: "{His} hull is marked {value}."
appearance_attribute :modifications, name: "Cosmetic modifications", type: :text, group: :mods, section: :detail, order: 76,
                                     editable: :staff, max_length: 120

# -- templates ------------------------------------------------------------------------------------

appearance_template :humanoid do
  name "Humanoid"
  applies %w[character npc]
  noun_attribute :presentation
  nouns({ "man" => "man", "woman" => "woman", "person" => "person" })
  pronouns({ "man" => "he", "woman" => "she", "person" => "they" })
  pronoun :they
  unknown_noun "figure"
  identity_parts %w[face]
  noun_parts %w[face chest]
  max_adjectives 2
  disable :species, :size, :coat_color, :markings, :chassis, :color_scheme, :paint_finish, :decals, :insignia, :id_markings, :modifications
  rule when: { facial_hair: ["a full beard", "a forked beard"] }, forbid: { apparent_age: %w[young] },
       message: "A full beard doesn't suit someone so young."
end

appearance_template :human, inherits: :humanoid, name: "Human"
appearance_template :elf, inherits: :humanoid, name: "Elf" do
  feature :ears, :pointed_ears
  attribute :height, default: 180
end
appearance_template :dwarf, inherits: :humanoid, name: "Dwarf" do
  attribute :height, default: 135, min: 100, max: 170
  attribute :build, default: "stocky"
end

appearance_template :beast, name: "Beast" do
  applies %w[npc mount transformation]
  only %w[size coat_color markings species]
  noun_attribute :species
  noun "beast"
  pronoun :it
  max_adjectives 2
end
appearance_template :horse, inherits: :beast, name: "Horse" do
  applies %w[mount npc]
  noun "horse"
  noun_attribute nil
end
appearance_template :wolf, inherits: :beast, name: "Wolf" do
  applies %w[transformation npc]
  noun "wolf"
  noun_attribute nil
  attribute :size, default: "huge"
  attribute :coat_color, default: "grey"
end

appearance_template :vehicle, name: "Vehicle" do
  applies %w[vehicle]
  only %w[chassis color_scheme paint_finish decals insignia id_markings modifications]
  noun_attribute :chassis
  noun "vehicle"
  pronoun :it
  short "{paint_finish} {color_scheme} {noun}"
  enclosure :windowed
end
appearance_template :open_vehicle, inherits: :vehicle, name: "Open vehicle", enclosure: :open
appearance_template :mech, inherits: :vehicle, name: "Mech" do
  noun "mech"
  enclosure :sealed
end

appearance_policy recognition: :names, # introductions: strangers are shown by their looks until introduced
                  default_template: :human

# -- body features ---------------------------------------------------------------------------------

body_feature :pointed_ears, name: "pointed ears", part: :head, phrase: "{His} ears rise to delicate points."
body_feature :wings, name: "wings", part: :back, visible: :always, phrase: "Great leathery wings fold against {his} back."
body_feature :feathered_wings, name: "feathered wings", part: :back, visible: :always, phrase: "Feathered wings fold against {his} back."
body_feature :tail, name: "a tail", part: :tail, visible: :always, phrase: "A long tail sways behind {him}."
body_feature :horns, name: "horns", part: :head, visible: :always, phrase: "Curved horns sweep back from {his} brow."
body_feature :claws, name: "claws", part: :hands, phrase: "{His} fingers end in hooked claws."
body_feature :fangs, name: "fangs", part: :face, phrase: "Sharp fangs show when {he} smile{s}."
body_feature :extra_arms, name: "a second pair of arms", kind: :limb, part: :torso, visible: :always,
                          phrase: "A second pair of arms hangs below the first.",
                          adds_part: { lower_arms: { name: "lower arms", weight: 1.5, limb: true, grip: true, covers: %w[arms] } }
body_feature :prosthetic_hand, name: "a mechanical prosthetic", kind: :prosthetic, part: :hands, replaces: true,
                               phrase: "{His} right hand is replaced by a mechanical prosthetic."
body_feature :prosthetic_leg, name: "a prosthetic leg", kind: :prosthetic, part: :legs, replaces: true,
                              phrase: "{His} left leg ends in a jointed prosthetic of steel and leather."
body_feature :cyber_eye, name: "a cybernetic eye", kind: :implant, part: :face, phrase: "One of {his} eyes is a glinting cybernetic lens."
body_feature :artificial_heart, name: "an artificial heart", kind: :organ, part: :torso, visible: :internal

# -- disguises -------------------------------------------------------------------------------------

disguise_template :mask, name: "Mask", kind: :mask, identity: true, conceals: %w[facial_features facial_hair complexion],
                         adjectives: %w[masked], difficulty: 40, defeated_by: %w[scent]
disguise_template :hood, name: "Hood", kind: :hood, conceals: %w[hair_color hair_length hair_style], adjectives: %w[hooded]
disguise_template :wig, name: "Wig", kind: :wig, overrides: { hair_color: "black", hair_length: "long" }, difficulty: 15
disguise_template :makeup, name: "Theatrical makeup", kind: :makeup, identity: true, difficulty: 30,
                           conceals: %w[facial_features complexion], overrides: { complexion: "weathered" },
                           item: "wardrobe:disguise_kit", duration: 7200, defeated_by: %w[scent]
disguise_template :voice_modulator, name: "Voice modulator", kind: :voice, conceals: %w[voice], voice: "flat and synthetic"
disguise_template :illusion, name: "Glamour", kind: :illusion, identity: true, difficulty: 70, defeated_by: %w[truesight],
                             overrides: { hair_color: "golden", eye_color: "green" }, duration: 1800,
                             requires: { flag: "glamour_caster" }

# -- transformations ---------------------------------------------------------------------------------
# Appearance only: a vampire's thirst or a werewolf's strength belong to
# the statistics and combat systems, which hear transformation_applied.

appearance_transformation :vampire, name: "Vampirism", permanent: true, group: :curse, conflict: :refuse, priority: 5,
                         overrides: { complexion: "deathly pale" }, features: { mouth: "fangs" }, senses: %w[darkvision],
                         effects: ["{His} eyes gleam faintly red where the light is poor."],
                         message_on: "{red}A cold hunger settles in you.{x}"
appearance_transformation :werewolf, name: "Wolf shape", template: :wolf, group: :shape, conflict: :replace, priority: 10, duration: 600,
                          recognition: :unrecognizable, noun: "great grey wolf", senses: %w[scent darkvision],
                          effects: ["Its breath steams; its eyes are unsettlingly human."],
                          message_on: "{red}Your bones crack and lengthen; fur spills across your skin.{x}",
                          message_off: "You shudder back into your own shape."
appearance_transformation :demonic, name: "Demonic taint", group: :curse, conflict: :refuse, priority: 6, permanent: true,
                         overrides: { skin_color: "crimson" }, features: { brow: "horns", tail: "tail" }, adjectives: %w[horned],
                         recognition: :harder, difficulty: 30
appearance_transformation :mutation, name: "Mutation", priority: 3, conflict: :stack, features: { torso: "extra_arms" },
                          effects: ["{His} skin crawls with faint, shifting patterns."]
appearance_transformation :cybernetic_conversion, name: "Cybernetic conversion", permanent: true, priority: 2, conflict: :stack,
                                       features: { right_hand: "prosthetic_hand", eye: "cyber_eye" }, voice: "faintly metallic"
appearance_transformation :polymorph_toad, name: "Polymorph (toad)", group: :shape, conflict: :replace, priority: 20, duration: 60,
                                template: :beast, noun: "fat brown toad", recognition: :unrecognizable

# -- modifications ------------------------------------------------------------------------------------

appearance_mod :haircut, name: "Haircut", kind: :hair, choose: :hair_length, cost: { currency: "crowns", amount: 5 },
                         sources: %w[service quest admin], message: "You run a hand through your new haircut."
appearance_mod :restyle, name: "Restyle", kind: :hair, choose: :hair_style, cost: { currency: "crowns", amount: 4 },
                         sources: %w[service quest admin]
appearance_mod :hair_dye, name: "Hair dye", kind: :hair, choose: :hair_color, cost: { currency: "crowns", amount: 12 },
                          sources: %w[service item admin], duration: 86_400, message: "The dye takes; it will fade in a day or so."
appearance_mod :tattoo, name: "Tattoo", kind: :mark, add_mark: { attribute: "tattoos", text: "a small inked sigil", part: "arms" },
                        cost: { currency: "crowns", amount: 40 }, sources: %w[service admin],
                        room_message: "$n winces as the tattooist's needle works."
appearance_mod :piercing, name: "Piercing", kind: :mark, add_mark: { attribute: "piercings", text: "a silver ring", part: "ear" },
                          cost: { currency: "crowns", amount: 10 }, sources: %w[service admin]
appearance_mod :scar, name: "Scar", kind: :mark, add_mark: { attribute: "scars", text: "a jagged scar", part: "face" },
                      sources: %w[quest environment ability admin]
appearance_mod :aging, name: "Ageing", kind: :age, choose: :apparent_age, sources: %w[quest environment ability admin]
appearance_mod :prosthetic_hand, name: "Prosthetic hand", kind: :prosthetic, features: { right_hand: "prosthetic_hand" },
                                 cost: { currency: "crowns", amount: 300 }, sources: %w[service quest admin],
                                 message: "Gears click as you flex your new hand."
appearance_mod :cyber_eye, name: "Cybernetic eye", kind: :implant, features: { eye: "cyber_eye" },
                           cost: { currency: "crowns", amount: 500 }, sources: %w[service admin], permission: :play
appearance_mod :magical_alteration, name: "Glamour of youth", kind: :magic, set: { apparent_age: "youthful" }, duration: 3600,
                                    sources: %w[ability item admin]
appearance_mod :corruption, name: "Corruption", kind: :corruption, transformation: :demonic, sources: %w[quest environment admin]

# -- visible conditions ----------------------------------------------------------------------------------
# Read from combat, resources, the weather and flags when someone looks.

visible_condition :bleeding, source: :bleeding, text: "{He} {is} bleeding from {his} {part}.", group: :blood, priority: 50
visible_condition :mortal, source: :injury, ids: %w[mortal_wound deep_wound], text: "A grievous wound gapes in {his} {part}.",
                           group: :wound, priority: 40
visible_condition :bruised, source: :injury, ids: %w[bruise], text: "Bruises darken {his} {part}.", group: :bruise, priority: 10
visible_condition :burned, source: :injury, ids: %w[burn], text: "Angry burns blister {his} {part}.", group: :burn, priority: 20
visible_condition :broken, source: :disabled, text: "{His} {part} hang{s} uselessly.", group: :limb, priority: 30
visible_condition :near_collapse, source: :health, below: 25, text: "{He} {is} barely standing.", group: :health, priority: 30
visible_condition :hurt, source: :health, below: 70, text: "{He} look{s} hurt.", group: :health, priority: 10
visible_condition :exhausted, source: :resource, ids: %w[stamina], below: 20, text: "{He} look{s} out of breath.", group: :fatigue
visible_condition :stunned, source: :state, ids: %w[stunned staggered], text: "{He} look{s} dazed.", group: :state, priority: 20
visible_condition :unconscious, source: :state, ids: %w[unconscious incapacitated], text: "{He} lie{s} senseless on the ground.",
                                group: :state, priority: 90
visible_condition :poisoned, source: :flag, ids: %w[poisoned], text: "{He} look{s} feverish and unwell, {his} lips tinged grey.",
                             group: :sick
visible_condition :soaked, source: :environment, weather: %w[rain storm], outdoors: true, text: "{His} clothes are soaked through.",
                           group: :weather
visible_condition :snowy, source: :environment, weather: %w[snow blizzard], outdoors: true, text: "Snow clings to {his} shoulders.",
                          group: :weather
visible_condition :filthy, source: :flag, ids: %w[dirty], text: "{He} {is} filthy.", group: :dirt
visible_condition :bloodstained, source: :flag, ids: %w[bloodstained], text: "Dried blood stains {his} clothes.", group: :stains
visible_condition :battle_damage, source: :health, below: 50, applies: %w[vehicle], text: "{His} plating is buckled and scorched.",
                                  group: :hull, priority: 20
