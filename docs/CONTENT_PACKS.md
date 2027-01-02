# Content packs and the DSL

Gameplay lives in content packs: trusted Ruby files on disk, loaded by the operator. Builders never run code; they edit data. [examples/dsl_reference.rb](../examples/dsl_reference.rb) is a complete, loadable tour of the DSL and of every engine event.

## Bundled packs

List them in `game.content_packs` in this order (each builds on the ones before it). All are optional except what your own packs rely on.

| Pack | What it adds | Docs |
|---|---|---|
| `example` | a small sanctum, an NPC behaviour, a content command, the basic help topics | this page |
| `worldkit` | setting-neutral terrains, a calendar, climates, movement rules, room flags | [WORLD_BUILDING.md](WORLD_BUILDING.md) |
| `rpg` | eight default statistics, rank ladders | [RPG.md](RPG.md) |
| `resources` | Health, Stamina, Energy | [RESOURCES.md](RESOURCES.md) |
| `equipment` | slots, layouts, materials, weapon classes, recipes, the `armory` area | [EQUIPMENT.md](EQUIPMENT.md) |
| `combat` | actions, modes, projectiles, anatomies, injuries, AI, the `arena` area | [COMBAT.md](COMBAT.md) |
| `vehicles` | mounts, vehicles, mechs, ships, drones, the `motorpool` area | [VEHICLES.md](VEHICLES.md) |
| `advancement` | equipment advancement: Essence and Ember, a Novice/Adept/Master tier schema, Refinement, Ascension and Augmentation (vehicle components), master smithing (an NPC, a runeforge or a strong enough player), the Attunement resonance, and the `forgehall` area with essence shards, soul jars and ember cells | [ADVANCEMENT.md](ADVANCEMENT.md) |
| `effects` | equipment appearance effects: flame, glow, rune, aura and sound categories; a gleam, glow and ascendant flame following refinement and ascension; gem sparks, battle wear, moonlit jewellery, a mech's reactor glow and hum; a resonance aura and a shadow veil for the Shadowstalker set; unlockable starlight and master's marks; a quenching oil and an elixir glow (temporary); the Splendour score; a runed blade and a scroll of starlight. Since 0.25.0, entity effects too:<br>• a vampire's crimson eyes (on the eyes, hidden under a helm or a disguise)<br>• a mount's flaming hooves (from an evolution score, while moving, with a galloping text, a trail and a roaring stage)<br>• a companion's drifting shadows (by stage and bond, with summoning lines and a trail)<br>• a mech's reactor conduits (powered; sparks when the reactor is damaged; a power-on line)<br>• a radiant halo unlocked by a blessing<br>• a spirit tether only spirit-sighted observers see<br>• frost steps<br>• a shadow-wolf companion<br>Load after `appearance` and `advancement` | [EFFECTS.md](EFFECTS.md) |
| `ranks` | equipment ranks (1.0.0): an armor rank (everything worn that is not a weapon, chest-weighted) and a weapon rank (each weapon on its own), Bronze to Mythic, from quality, rarity, refinement, ascension, sockets, protection or damage and condition; both with leaderboards; rank looks and five appearance effects (steel bearing, gilded bearing, mythic presence, honed menace, legendary arms); cosmetic, no bonuses. Load after `appearance` and `advancement` | [ADVANCEMENT.md](ADVANCEMENT.md#equipment-ranks) |
| `skills` | classless skills (1.0.0, [docs/SKILLS.md](SKILLS.md)): Novice to Master ranks; eight categories (combat, defensive, energy and magical, elemental, sensory and stealth, crafting and gathering, companion and transportation, knowledge and social) with about 140 skills; Weapon Mastery, Elemental Magic and Unarmed Combat hierarchies and specializations; Swordsmanship techniques rank by rank; combinations (Shield Bash, Burning Crescent, Charged Arrow, Restorative Pulse...), every technique naming a combat action of its own (healing, stances and buffs as technique effects); practice rules; five trainers and the Training Grounds area (a post, books, a scroll, a quest, a dialogue). Load after `rpg` (and `equipment`). It never switches combat on | [SKILLS.md](SKILLS.md) |
| `skill_combat` | the combat actions of the `skills` pack's techniques (1.0.0): Quick Slash to Sovereign Blade, Shield Bash, Burning Crescent and the other combinations, Restorative Pulse, Flame Bolt; damage scaled by skills. Load after `combat` and `skills` | [SKILLS.md](SKILLS.md#techniques-abilities-and-spells) |
| `ascension` | equipment ascension (1.0.0, [docs/ASCENSION.md](ASCENSION.md)): Ascension I-III on the advancement pack's track (capacities, looks, a socket for weapons, a permanent third tier, reversion), an Awakening track for the Shadowstalker garb with ascended set bonuses, nine specializations (Brutality, Precision, Rupture by a master, Evasion and more), an Ascendance resonance, looks, and a dialogue action for the master smith. Load after `advancement` and `effects` |
| `companions` | companions, pets and summons (0.26.0): six categories (beasts, mounts, familiars, summons, constructs, hirelings), each with its own active limit; a wolf that is tamed with meat or netted, grows, bonds, learns a rending bite and a flanking strike, evolves into a dire, shadow (reversible) or spirit wolf, is reborn and ascends, and breeds; a warhorse bought from the stablemaster and ridden; an owl familiar (bound, telepathic); summoned fire sprites (upkeep) and skeletons; clay golems built at the workshop that fuse into an iron golem; scout drones that take armour plating; a sellsword on wages; a rescued villager; drakes that hatch from eggs and lay them; hunger, fodder and maintenance; personalities; bond milestones; hunter's-bond and familiar-link synchronization; injury, recall, rebuild and unravel recovery; the kennels-and-stables and workshop storage; the `companions` area. Load after `rpg`, `resources`, `equipment`, `combat` (and `vehicles`, `economy`, `appearance` for mounts, prices and looks) | [COMPANIONS.md](COMPANIONS.md) |
| `parties` | parties (1.0.0): switches the party system on with five organizational roles (defender, damage dealer, support, healer, scout; labels only) and the default policy (six members, invitation-only, weighted rewards, free-for-all loot), and the `party` help page. Works with any other packs | [PARTIES.md](PARTIES.md) |
| `notes` | notes and boards (1.0.0): switches the notes system on with an announcements board, a general board, a staff board and an in-character town notice board in the Scriptorium (an area with books, letter paper, a scroll, a sign, a charter, quills and ink), five journal folders, quill and ink, ten note types for other systems to hook, and the `boards`, `notes`, `journal` and `writing` help pages. Works with any other packs | [NOTES.md](NOTES.md) |
| `extraction` | resource extraction (1.0.0): switches the extraction system on and demonstrates it in The Wilds: ore, stone, gems, timber, fish, herbs and scrap; mining, quarrying, logging, fishing, foraging, salvaging, replanting, surveying and prospecting; renewable, nonrenewable and exhaustible deposits with every regeneration model; a concealed gem pocket and the map that shows it; a licensed face with a fee; deforestation and muddy water from overwork; a steam drill; the `extraction` and `machines` help pages. Works with any other packs (best with `rpg`, `resources`, `equipment`) | [EXTRACTION.md](EXTRACTION.md) |
| `territory` | territorial claims (1.0.0): switches the territory system on and demonstrates it in The Marches: a region held by the Wardens; Highwater, a walled town with an entry fee for outsiders, no fighting between players and extraction for its people; the Wardens' Keep for them and their allies; a protected shrine; the Wildwood for sale; open fields to found and grow settlements in, with upkeep. Works with any other packs (best after `economy`, and `extraction`) | [TERRITORY.md](TERRITORY.md) |
| `property` | property ownership (1.0.0): switches the property system on and demonstrates it on Tanners' Lane: Rose Cottage (a two-room house with tiers and room to extend), the Corner Shop (business premises), the Old Warehouse, the Coach House (vehicles and mounts) and an empty plot, sold by the estate clerk; keys, codes, guests, furniture, weekly leases, taxes to the territory the lane is in, maintenance and insurance. Works with any other packs (best after `economy` and `territory`) | [PROPERTY.md](PROPERTY.md) |
| `appearance` | attributes for people, beasts and vehicles; humanoid, human, elf, dwarf, beast, horse, wolf, vehicle and mech templates; wings, tails, horns, prosthetics and implants; masks, hoods, wigs, makeup, voice modulators and glamours; vampirism, wolf shape, demonic taint, mutation, cybernetic conversion and a polymorph; haircuts, dye, tattoos, piercings, scars and prosthetics; visible conditions; the `wardrobe` area with layered clothes and a barber | [APPEARANCE.md](APPEARANCE.md) |
| `economy` | two example currencies (coins and credits), banks, regions, taxes, merchants (dynamic prices, a pawnbroker, a harbour), market boards and a credit exchange, premises for a business, a farm, mill and bakery production chain, a warehouse with insured freight, a fish-cart trade route paying a lane toll, the `market` area | [ECONOMY.md](ECONOMY.md) |
| `environments` | places and what they do (1.1.5): kinds of environment, gravity, fourteen ways of moving, fourteen exposures from cold to radiation, traits, weapon rules, the resource Breath, six skills | [ENVIRONMENTS.md](ENVIRONMENTS.md) |
| `aquatic` | water (1.1.5): terrains, eight skills, hulls from raft to deep-sea vessel, diving equipment, harpoon guns and torpedoes, an otter, pearls and wrecks, jetties and domes, a ferry, and Saltmere | [ENVIRONMENTS.md](ENVIRONMENTS.md) |
| `aviation` | air (1.1.5): flight skills, planes, a glider, a helicopter, an airship, wings, parachutes, a hawk, gases of the upper air, hangars, and Skyfield | [ENVIRONMENTS.md](ENVIRONMENTS.md) |
| `space` | space (1.1.5): six skills, spacecraft with reactor, life support, shields and drives, suits, magnetic boots and thrusters, survey drones, asteroids and derelicts, moon habitats, and the Starport | [ENVIRONMENTS.md](ENVIRONMENTS.md) |

Each pack may ship seed areas in `content/<pack>/world/*.json`, copied into the data directory once; builders then edit them online.

## Writing a pack

Enable packs in config (`game.content_packs`). A pack is `content/<name>/pack.rb`, evaluated with a `PackContext` as `self`. Everything a pack declares is staged and registered only if the whole pack evaluates, so a pack can be hot-reloaded (`reload <pack>`) and unloaded cleanly.

```ruby
# Generic definitions: the engine stores them, your game gives them meaning.
race :elf do
  name "Elf"
  traits :night_vision
  modifiers agility: 2
  on_apply { |character| character[:race] = "elf" }   # hook
end
define_kind :spell                                     # invent new kinds
spell(:spark) { cost 3 }

# NPC behaviour, attached by builders by name.
behavior :greeter do
  on(:actor_entered) { |npc, event, api| api.say(npc, "Welcome!") }
  every(60, jitter: 20) { |npc, api| api.wander(npc) }
end

# Extra character-creation steps after the name prompt.
chargen_step :choose_race, order: 10 do
  prompt { |session, char| "Choose a race: " }
  handle { |session, char, input| char[:race] = input; true }   # or return an error String
end

command("score", help: "Your sheet.") { |ctx| ctx.reply("Race: #{ctx.actor[:race]}") }
on(:before_move) { |e| e.cancel!("Not now.") if e[:actor][:rooted] }
channel :newbie
help_topic :rules, "Be kind."
every(600) { |api| api.announce("The wind howls.") }
include_file "skills.rb"
```

Built-in kinds are `race`, `character_class`, `trait`, `skill`, `ability`, `transformation`, `quest`, `behavior`, `chargen_step`, `who_detail` (1.0.14), `score_section` (1.0.19: a section of the score sheet, or rows added to one; [docs/SCORE.md](SCORE.md#for-content-packs)) and `help_topic`. They are only names, except `who_detail`: a column of the `who` list (`who_detail :origin, order: 10 do heading "Origin"; text { |char, viewer, api| char["origin"] } end`; words or nil, columns nobody fills are left out). World-building kinds (0.7.0) are `terrain`, `climate`, `calendar`, `room_flag`, `exit_condition`, `exit_resolver`, `movement_rule`, `generator`, `world_action` and `record_type`; 0.9.0 adds `personality`, `need`, `activity`, `occupation`, `dialogue`, `mechanism`, `resource` and `condition_type` ([docs/AUTONOMY.md](AUTONOMY.md#9-content-pack-dsl-and-api)); see [docs/WORLD_BUILDING.md](WORLD_BUILDING.md#11-content-pack-dsl-reference). The economy (0.20.0) adds `currency`, `bank`, `economic_region`, `tax_policy`, `marketplace`, `production_facility`, `warehouse`, `trade_route`, `toll` and `economy_policy` (each with `configure_*` and `remove_*`), plus `economy_formula(stage)` for `price`, `sell_price`, `interest`, `fee`, `tax`, `exchange`, `haggle`, `production` and `freight`, `economy_requirement(kind)` for classless requirements and `on_economy_event`; see [docs/ECONOMY.md](ECONOMY.md#content). Appearance (0.22.0) adds `appearance_attribute`, `appearance_template`, `body_feature`, `disguise_template`, `appearance_transformation`, `appearance_mod`, `visible_condition` and `appearance_policy`, with the hooks `appearance_validator`, `appearance_condition(id)` and `detection_rule`; see [docs/APPEARANCE.md](APPEARANCE.md#definitions-builder-reference). *(1.0.12)* Combat presentation adds `combat_narration` (narration templates), `combat_presentation` (labels, terms, display defaults, boss announcements, effect descriptions), and the hooks `combat_rank` (elites and bosses) and `combat_boss_status` (a boss's phase); actions and states take `presentation:`, states `transform:`, and appearance transformations `combat_phrase` and `combat_announce`, all words only; see [docs/PRESENTATION.md](PRESENTATION.md#packs-and-builders). The bundled `worldkit` pack defines generic, setting-neutral terrains, a calendar and climates. [examples/dsl_reference.rb](../examples/dsl_reference.rb) is a complete, loadable tour, including the full list of engine events. Hooks receive a `ScriptAPI` (`say`, `emote`, `move`, `wander`, `tell`, `broadcast`, `spawn`, `destroy`, `after`, `every`, ...) as a stable facade over engine internals.

*(1.3.0)* `condition`, `condition_kind`, `trigger` and `timer` are data that happens by itself: see [CONDITIONS.md](CONDITIONS.md), [TRIGGERS.md](TRIGGERS.md) and [TIMERS.md](TIMERS.md).

Packs may also ship seed areas in `content/<pack>/world/*.json`. These are copied into the data directory once, then builders can edit them online.

## Checking packs before using them

```sh
bin/yamimud --check-content                  # the packs in the configuration
bin/yamimud --check-content mypack,other     # these packs, in this order
bin/yamimud --check-content --strict         # warnings fail too (exit 1)
rake content:check                           # the same; PACKS=a,b and STRICT=1
```

*(0.29.0)* This loads the packs into a throwaway engine, exactly as a server would. It uses a temporary data directory and opens no ports. It never touches the configured data, so it can run beside a live server, before a `reload` or a `copyover`.

It reports:
- **Load failures:** errors and warnings while the packs load, such as a pack that fails validation (it is skipped, as a server would skip it) or an unknown command option.
- **Definition problems:** each system's own (statistics, resources, combat, equipment, economy, appearance, vehicles, companions).
- **World problems:** every area and the geography, through the Studio's validator. That covers exits to missing rooms, resets of missing prototypes, unknown room flags, unreachable rooms and overlapping coordinates.
- **Integrity:** the world's integrity, and NPCs naming behaviours no pack defines.

```
Checked 3 packs (example, badcode, broken), 2 areas.
error   area broken              broken:a north: leads to missing room broken:nowhere
error   area broken              reset r1: unknown prototype broken:ghost
error   behaviours               NPCs use behaviour patrol_nowhere, which no pack defines
error   loading                  loading content pack badcode: YamiMUD::ContentError: content pack badcode failed validation: command 'frobnicate': unknown options wobble
error   loading                  content pack badcode skipped
warning area broken              broken:a: unknown room flags sparkly
warning area broken              broken:guard: unknown behaviour 'patrol_nowhere'
warning area broken              1 room(s) nothing leads to: broken:b
5 errors, 3 warnings.
```

- **Exit code:** 1 with errors, or with warnings under `--strict`; otherwise 0.
- **A skipped pack:** its world is checked once its code loads.
- **The bundled packs** check clean with `--strict`, and `test/unit/test_content_checker.rb` keeps them so.

## Reloading some of a pack

*(1.3.0)* `reload <pack>` reads a pack's files again, all of them (owners). When only data has changed, less will do:

| Command | |
|---|---|
| `reload mypack check` | reads and checks the files, says what is different, and changes nothing |
| `reload mypack conditions`, `triggers`, `timers` | takes up only those definitions, or several of them together. Commands, hooks, tasks and everything else go on untouched; timers whose definition has not changed keep their clocks |
| `reload mypack undo` | puts back the definitions from before the last such reload |

The whole pack is read and checked first, by the rules of a full reload, pinning included. If anything is wrong, what runs stays as it is. Other kinds of definitions have links to each other and to running code, so they need the full reload.

## Names several packs define

(1.0.11, `Content::Names`) Packs often define things with the same name: the bundled construction pack and a game's own pack may both have a "Watch Tower". Whatever a player or builder types for a definition (a blueprint, a recipe, a skill or technique, a companion, a vehicle, a set, an achievement... every registry's `find`) resolves the same way:

1. an exact id (`my_watch_tower`), or a namespaced one, `<pack>:<id or name>` (`construction:watch_tower`, `mygame:watch tower`);
2. exact names, else names and ids starting with the words;
3. matches from one pack: as before;
4. matches from several packs: the one from the pack whose area the player stands in;
5. otherwise nothing is chosen: the player is shown every match with its namespaced id.

An id typed by a player that is also another pack's name ("watch tower" is the bundled tower's id) is treated as a name. Code (scripts, data) giving an exact id gets that id.

`--check-content` lists every shared name: a **note** where each pack owns areas (each place picks its own; players elsewhere are asked), a **warning** where no place can tell them apart (rename one). The Studio's Validation panel shows the same list (`GET /api/content/names`).

## Multiple universes

Since 0.7.0 one server can host several independent universes: each is a top-level zone with its own worlds, calendar, climates, rules and map coordinate space (see [docs/WORLD_BUILDING.md](WORLD_BUILDING.md)). For complete isolation (separate accounts and data) a universe can still be its own config file with its own `data_dir`, `backup_dir`, `content_packs` and `start_room`, run from the same checkout with `--config` on its own port.

## In-game help

`help` lists the commands a player may use by category, then the help topics; `help topics` shows each topic's summary; `help <word>` shows the topic and the command of that name (a topic can share its name with a command or alias), and otherwise the topics and commands that mention the word. Help topics come from packs, so a world shows help only for the systems it runs:

```ruby
help_topic :fighting, summary: "How fights work", text: <<~TEXT
  'attack <who>' starts a fight; ...
TEXT
```

The bundled packs define `newbie`, `movement`, `communication`, `client`, `shops`, `yamimud` (example), `statistics` (rpg), `vitals` (resources), `equipment` and `crafting` (equipment), `fighting` (combat), `vehicles` and `mounts` (vehicles). The command reference for documentation is generated from the registry: `rake docs:commands` writes [COMMANDS.md](COMMANDS.md).

