# Ashen Dominion

An original science-fantasy survival MMORPG built entirely as a content pack (`content/ashen_dominion/`) on YamiMUD 1.0.6 (starter settlements and the handbook: 1.0.7; the expanded 200-room world: 1.0.9). It loads after the 24 bundled packs and uses their systems; the engine changes it needed are listed under [Engine changes](#engine-changes).

```
bin/yamimud --config config/ashen_dominion.yml                 # play (own data and backup directories)
bin/yamimud --config config/ashen_dominion.yml --check-content --strict   # all 25 packs: 0 errors, 0 warnings
bin/yamimud --config config/ashen_dominion.yml --expand-seeds  # an existing world: preview the 1.0.9 expansion (then --apply)
ruby contrib/ashen_dominion/build_world.rb [--check]           # rebuild (or check) world/*.json from data/
ruby -Ilib -Itest test/unit/test_ashen_dominion.rb             # the game's regression tests
```

## Contents

- [Layout](#layout)
- [The world](#the-world)
- [The expanded world](#the-expanded-world)
- [Concord Crossing](#concord-crossing)
- [Multiplayer and balance](#multiplayer-and-balance)
- [Expanding an existing world](#expanding-an-existing-world)
- [Running it](#running-it)
- [Character creation](#character-creation)
- [New player assistance (1.0.26)](#new-player-assistance-1026)
- [Shortcuts and automatic techniques (1.0.16)](#shortcuts-and-automatic-techniques-1016)
- [Staff tools, who and the title screen (1.0.14)](#staff-tools-who-and-the-title-screen-1014)
- [The progression framework (1.0.13)](#the-progression-framework-1013)
- [Proficiencies and abilities](#proficiencies-and-abilities)
- [Passives](#passives)
- [Heirlooms and Legacy](#heirlooms-and-legacy)
- [Companions](#companions)
- [Survival](#survival)
- [Equipment and crafting](#equipment-and-crafting)
- [The equipment collection (1.0.12)](#the-equipment-collection-1012)
- [Vehicles and mechs](#vehicles-and-mechs)
- [Economy and extraction](#economy-and-extraction)
- [Factions, territory and warfare](#factions-territory-and-warfare)
- [Construction](#construction)
- [Maps and the web client](#maps-and-the-web-client-120)
- [Things that happen by themselves](#things-that-happen-by-themselves-130)
- [Starter settlements](#starter-settlements)
- [The Frontier Survival Handbook](#the-frontier-survival-handbook)
- [PvE, protection and progression](#pve-protection-and-progression)
- [Achievements](#achievements)
- [Presentation and help](#presentation-and-help)
- [Persistence, reload and copyover](#persistence-reload-and-copyover)
- [Engine changes](#engine-changes)
- [Engine limitations](#engine-limitations)
- [Design decisions](#design-decisions)
- [Tests](#tests)

## Layout

| Path | What it holds |
|---|---|
| `data/settings.yml` | Every tunable number: creation, rarity weights, survival rates, penalties, protection, Legacy awards and tiers, training, economy, warfare. |
| `data/civilizations.yml` | The three civilizations: capital, start and home rooms, trainers, specialties, companions, heirlooms, suit. |
| `data/proficiencies.yml` | The 58 proficiencies in seven categories (reused or new skills), their abilities, practice, trainers and starting kits; 5 general abilities. |
| `data/techniques.yml` | (1.0.13) The techniques each proficiency adds to reach twelve over six mastery stages, compactly (stage, kind, effects); `lib/technique_gen.rb` turns them into abilities. |
| `data/progression.yml` | (1.0.13) New weapons and ammunition, tools, codices, ancient data cores, research notes, summoned allies and loot additions. |
| `data/technique_buildups.yml` | (1.0.13) Each new technique's own build-up line. |
| `data/passives.yml` | 25 common, 13 rare and 7 legendary passives. |
| `data/heirlooms.yml`, `companions.yml`, `items.yml`, `vehicles.yml`, `creatures.yml`, `construction.yml`, `achievements.yml`, `help.yml` | What their names say. |
| `data/world.yml` | The original 75 rooms, service NPCs, shops, quests and dialogues (unchanged since 1.0.6). |
| `data/world_expansion.yml` | (1.0.9) The 125 rooms added, the links from original rooms to them, and their NPCs, shops, quests and dialogues. |
| `data/companions_frontier.yml` | (1.0.9) Six companions anyone may have. |
| `lib/frontier.rb` | (1.0.9) The expansion's systems: the Prism Lock, deposits and machines, Concord Crossing, warehouses, properties, boards, a trainer. |
| `data/triggers.yml`, `data/works.yml` | (1.3.0) Conditions, triggers and timers; the Sealed Works. |
| `lib/*.rb` | How the data becomes engine content, one file per system. |
| `world/*.json` | Generated seed areas (nine areas plus `ad_catalog`, a room-less area of shared prototypes and the faction records). |
| `world/expansions/1.0.9.json` | (1.0.9) Generated: what 1.0.9 adds to a world seeded by an earlier release (the current seeds minus `contrib/ashen_dominion/seed_1.0.8.json`). |

Changing a definition means editing `data/` and reloading the pack (`reload ashen_dominion`) or restarting. Changing the world means editing `data/world*.yml` and running the generator. A server that has already seeded its world keeps it (seed areas are copied once, like every pack's). A live world is changed through the Studio, or, for a release's additions, through a [world expansion](#expanding-an-existing-world).

## The world

Nine areas and exactly 200 authored rooms (1.0.9; 75 in seven areas before). Every exit is two-way, and everything is reachable from every capital. Homesteads and other structures players build are construction rooms and are not counted.

| Area | Rooms (1.0.6 + 1.0.9) | Notes |
|---|---|---|
| Bastion Kharn (`ad_kharn`) | 25 (15 + 10) | Iron Dominion capital, on the northern escarpment. |
| Hollowmere (`ad_hollowmere`) | 25 (15 + 10) | Veiled Covenant capital, underground (the whole area is indoors). |
| Meridian Spire (`ad_meridian`) | 25 (15 + 10) | Meridian Collective capital, to the east. |
| The Ashen Waste (`ad_wastes`) | 30 (10 + 20) | The open desert linking everything; Ashmaw's lair, the Storm Scar, the fallen sky-ship. |
| The Aetherite Fields (`ad_fields`) | 20 (8 + 12) | Extraction; open PvP; the Brood Matriarch and the Slag Leviathan. |
| The Ruins of Ammar-Tal (`ad_ruins`) | 20 (6 + 14) | Ancient machines; hidden vaults; the Prism Lock; the Hollow Colossus and the Archon. |
| The Contested Reach (`ad_contested`) | 15 (6 + 9) | The war's objectives; open PvP; the Reaver Warlord. |
| The Underground Caverns (`ad_caverns`) | 20 (new) | Water, rails of the old world, voidstone; the Lithovore. |
| Concord Crossing (`ad_frontier`) | 20 (new) | The neutral town at the crossroads: no fighting anywhere in it. |

(1.3.0) [The Sealed Works](#things-that-happen-by-themselves-130), five rooms under the Survey Station, are not among the 200.

Every capital has trainers, merchants, a bank, storage, a medical facility with a station, crafting stations, water, a companion keeper and a home to wake in. Kharn and Meridian have vehicle dealers and garages. Capital rooms are flagged `safe` (no fighting at all), except one training hall in Kharn and one in Meridian (practice posts). Their areas are flagged `nopvp`. Rooms carry `danger` 0–5, which rises with distance; the tests check that average distance rises with danger. Rooms may also carry `aether` (exposure per second), `hazards` (`toxic_fumes`) and a water source.

## The expanded world

*(1.0.9; `data/world_expansion.yml`, `lib/frontier.rb`)*

The original 75 rooms keep their identifiers and definitions; `world.yml` is unchanged. New rooms hang off the original ones through `links` (exits added to original rooms). The directions the homestead rows use stay free.

- **Capitals (+10 each).** Each capital gains rooms in its own style:
  - **Kharn:** a gun battery with the bounty sergeant, a signal tower (research), an ashsteel foundry, the Iron Depot, Veterans' Row with a house for sale, a bonesetters' ward, a caravanserai, mech proving grounds and war-beast pens.
  - **Hollowmere:** a deep reservoir, glowmoss terraces, a scriptorium, a lensgrinders' workshop, the silk halls, the undervault, the lamplit burrows with a house, a ward of mending and a moth rookery.
  - **Meridian:** a research spire and observatory, bonded warehouses, an arcade of goods, solar gardens, glasshouse terraces with an apartment, recovery suites, a logistics yard and the patent office.
- **The waste (+20):** the old highway and its bandits, a wrecked sand-liner, a highway shelter, Redrock Gorge and the raptor eyrie, Rustpicker Camp (safe), salvage heaps, jackal warrens, the scorpion hollows, the sinkhole down to the caverns, the Storm Scar, the glassed crater (toxic), the fallen sky-ship, and the palm terraces and wayhouse ruins to build on.
- **The fields (+12):** the crystal spires and resonating chasm, the deep vein down to the caverns, the abandoned rigworks and pumpjack field (made for machines), a derelict excavator, the blighted seams and slag lakes (toxic), an aquifer well, silicon dunes, copper terraces and a survey station.
- **The ruins (+14):** the sunken plaza and obelisk court, a glyph gallery over a hidden reliquary, the Lexicon Stacks with a hidden cartographers' vault, an observatory dome, the gene laboratory, cloning vats and specimen cells, the coolant gallery and turbine hall, and the Prism Lock before the Throne of Ammar.
- **The reach (+9):** a checkpoint for each civilization, a trench line and minefield, Signal Hill and Relay Ridge, the Broken Bastion and a supply depot.
- **The caverns (20):** two ways in (the sinkhole from the waste and the deep vein from the fields). They hold a still reservoir, a sunless lake and blind-fish pools (water and food), an ancient cistern engine and tramway, crystal gardens and a voidstone geode, glowworms, fungal forests and their creatures, and the Lithovore's den.

**The Prism Lock.** The obelisks' tablet names three glyphs in order, and the Lexicon's tablet gives each glyph a colour. `align amber violet green` in the Lock attunes everyone standing there: a character flag that an exit condition (`ad_prism_attuned`) checks. Only they pass east. A wrong order burns, and nothing stays open for anyone else.

**New content (every piece has a use; the tests check each is placed, sold, dropped or crafted):**

| | Count | |
|---|---|---|
| Service NPCs | 23 | trainers, merchants, bankers, storage, surgeons, estate clerks, quest givers, a bounty officer, a menagerie |
| Enemy kinds | 20 | tiers 1-3: one player each |
| Elites | 10 | tier 4: one or two players |
| Regional bosses | 4 | Storm Sovereign, Slag Leviathan, the Archon of Ammar-Tal, the Lithovore (tier 5: two or three) |
| World boss | 1 | the Starfall Dreadnought (tier 6: four to six) |
| Quests | 25 | 7 repeatable (bounties and contracts) |
| Equipment and consumables | 41 | 25 with recipes; 5 more materials; the glow lantern every new character carries |
| Deposits | 16 | 5 new kinds: contaminated seams, groundwater, voidstone geodes, fungal blooms, reservoirs |
| Extraction machines | 3 | the mining drill (now a machine), a water pump, a salvage harvester |
| Companions | 6 | bought, tamed, hatched, built or earned |
| Vehicles | 4 | scout buggy, cargo hauler, tunnel crawler (follows the tramways into the caverns), salvage walker |
| Achievements / titles | 10 / 5 | the caverns, Concord, the Prism Lock, bosses, Starfall, bounties, contracts, quests, voidstone, companions |
| Blueprints | 4 | the homestead row, homestead, hold and annex (1.0.7), with two new construction zones |
| Residential properties | 4 | one in each capital and the Concord's lodging house, sold or let by estate clerks |

**Light.** Outdoors at night the waste is dark, and in the dark you can't make out, or target, what you fight. Every new character carries a glow lantern, and the caver's helmet has a lamp. Both are sold in every capital and at the Concord.

## Concord Crossing

The neutral settlement southwest of the Crossroads of Bone, three steps from every capital's gate.
- **Protection:** its territory type `ad_neutral` allows no PvP, no claims and no building; every room is `safe`, and the area is `nopvp`.
- **Services:**
  - a marketplace whose traders buy what players dig, whoever is online;
  - the Concord Bank;
  - the gathering hall (the steward's quests);
  - the notice wall: quests, and an IC board for contracts and bounties (`note write ad_notices`);
  - the bounty office: repeatable bounties and the regional bosses;
  - the recruitment hall: a party recruitment board (`note write ad_recruitment`) and a trainer who teaches every proficiency to Apprentice without standing;
  - public workshops (fabricator) and a refinery shed;
  - the menagerie, which sells frontier companions and stables any;
  - a motor pool and a clinic;
  - the common warehouse and a trade contract office (repeatable bulk contracts);
  - a water tower (free water);
  - Settlers' Row with the lodging house;
  - the Dry Well tavern.
- **Supply:** its shelves restock from its own condensers and from supply runs from Meridian and to Kharn's foundry.

## Multiplayer and balance

The world is balanced for 6-10 players online and stays playable alone.

- **Encounter sizes** follow creature tiers: normal enemies are tiers 1-3 (one player), elites tier 4 (one or two), regional bosses tier 5 (two to four), the world bosses tier 6 (four to six). The tests check every creature's tier against its rank.
- **Measured at natural difficulty (1.0.10).** `test/integration/test_ashen_dominion_balance.rb` fights every elite and boss as the game spawns it (the engine's headless simulation, side `proto`) against *prepared* characters: every statistic 22, 150 health, an ashsteel longsword and Dominion plate, no abilities, companions or consumables (real parties do better). Results (wins of 10, seed 11; `docs/reports/1.0.10-campaign-balance.txt` has every creature):

  | Rank | Fewer | The promised size |
  |---|---|---|
  | 51 elites | alone: from 0 to 10 (9 always win, 8 never) | two: 10 of 10, every one |
  | 23 regional bosses | two: 0-10 (some need three) | three: 10 of 10 (the Reaver Warlord 9); alone: 0 (the test) |
  | 6 world bosses | four: 0-3; five: 4-10 | six: 10 of 10, every one; three: 0 |

  An *advanced solo player* in the request's sense (with abilities, a companion and consumables) is not modelled by the simulation; prepared characters alone do not beat regional bosses there. That is stated as measured, not claimed.
- **Rewards by contribution (1.0.10):** encounters use the `ad_encounter` reward policy: damage dealt (1), damage taken from the foe (0.5: holding it) and support to allies in the fight (1: healing, buffs, protective states). Healers and defenders share without striking a blow. Quest kill credit goes to each eligible player once per defeat. Boss and elite Legacy, records and achievements go to everyone who took part.
- **The fallen keep their share (1.0.40):** a party member the enemy brought down, who had earned a share, gets it when the party wins, wherever they woke (`party_policy rewards: { fallen: true }`, `lib/encounters.rb`; [PARTIES.md](../PARTIES.md#rewards)). They are told on waking if the fight still goes on. Whoever walks away gets nothing. Tests: `unit/test_ad_party_rewards.rb`.
- **No camping, no monopolies.** Elites and bosses respawn after a short vacancy (elites 10-15 min, regional bosses 30 min, world bosses 90 min, once their conditions hold), one at a time per place; quest targets of shared quests are ordinary respawning creatures; every repeatable quest resets per character (30 min to 2 h), so no one blocks anyone; nothing waits on an inactive player.
- **Nothing depends on other players being online.** NPC shops sell and buy everything a player needs and digs. Production and trade routes restock them. Every quest can be done alone except the bosses, and bounties and contracts repeat.
- **Distances are short:** every capital is three steps from the Concord, and the caverns have two entrances.
- **Settlements and companions:** settlement upkeep, construction costs and companion budgets are unchanged; all 24 companions have the same statistic total.

`test/integration/test_ashen_dominion_multiplayer.rb` plays it with 1, 2, 6 and 10 players over Telnet, all created through character creation and acting through real commands, many at once. No creature is weakened (1.0.10):
- one player completing quests and selling to NPCs alone; breaking off a fight with an elite, then beaten by it and waking at home with everything they carried;
- two new players forming a party and moving together, bringing down a full-strength bandit with their companions and sharing the reward, trading, being kept from PvP in the Concord, and restarting;
- six miners competing for one seam: every unit taken is an item somewhere, and no more;
- six buyers at one shop at once: exactly one cell per purchase; six sellers at once: every seller paid, the ledger balanced;
- three prepared players and a healer on a full-strength regional boss: one defeat, one reward, the healer's support counted and rewarded;
- a house bought by one and closed to the others;
- building in the palm lots;
- two players founding a settlement on the same ground at the same moment: exactly one gets it;
- ten players paying, giving, depositing and withdrawing in a storm: every drams and every cell accounted for;
- six prepared players on the full-strength Starfall Dreadnought: one reward, one guaranteed drop;
- the reach's objectives and PvP rules;
- a restart with everyone;
- a copyover (real launcher) with two players connected;
- a content reload, a SIGKILL and a restored backup (real launcher): what was acknowledged is kept once, and the restore brings back exactly the backup.

The whole war is in `test/unit/test_ashen_dominion_warfare.rb` (see [Factions, territory and warfare](#factions-territory-and-warfare)).

## 1.0.11: branches, boss recognition, names and playtest fixes

- **Opposing paths.** Each civilization's storyline has two opposing paths, now quest branch groups: the Iron Oath (`kharn_iron_oath`: the Hammer or the Shield, chosen when taken), the Veiled Path (`hollow_veiled_path`: Mercy or Silence, chosen when completed; abandoning frees it) and the Founders' Ledger (`meridian_founders_ledger`: the Buyout or the Seizure, chosen when taken). One path per character; characters who held both are reconciled at login without losing anything earned. The `1.0.11` expansion brings the branch fields to existing worlds.
- **Every boss recognised.** All 23 regional and 6 world bosses have a defeat record counting every defeat, an achievement earned once, and a title of their own. Seven regional bosses (the Brood Matriarch, the Hollow Colossus, the Reaver Warlord, the Storm Sovereign, the Slag Leviathan, the Archon of Ammar-Tal, the Lithovore) had records that didn't exist, so nothing was kept; their titles: Broodbreaker, the Colossus-Feller, Warlord's End, Stormbreaker, Slagwalker, of the Archonfall, Stone-Eater's Bane. Ashmaw and the Starfall Dreadnought keep the achievements and titles they had (Ashmaw's Bane, Skybreaker). A boss without recognition now stops the pack from loading. Defeats before 1.0.11 of those seven weren't recorded and can't be recovered.
- **Names.** In the Ashen Dominion "build plan watch tower" plans the game's tower (it planned the bundled construction pack's timber tower); see [CONTENT_PACKS.md](../CONTENT_PACKS.md#names-several-packs-define). The Reavers' "Shield Bash" is now "Rim Slam": no place told it apart from the bundled Shield Bash technique.
- **Playtest fixes:** `perform rampart stance` (by name; ids still work); `combat actions` shows your own actions by name (the encounters' and companions' attacks are theirs only: players could perform them before); `stats strength` says "from the Kharn Greatblade"; "Abilities", not "Abilitys"; one Combat heading in `skills`; the wake-up comes first, with what the setup earned (skills, abilities, achievements, Legacy) in a few lines after it; the heirloom list's double full stop; the confirmation says 'y' works. The night report was checked: a carried lantern already lights the room (the jackals on the Caravan Way are seen at night in every weather, tested); the wake-up now says what the lantern is for, and a character in the dark without a light is told once how to get one.

## The campaign and encounters (1.0.10)

Within the same 200 rooms (no new areas or rooms):

- **139 quests** (43 repeatable). Kharn 26, Hollowmere 26, Meridian 27, the waste 10, the fields 10, the ruins 10, the caverns 11, the reach 6, the Concord 13. Kinds: each civilization's storyline, tutorials and settlement work, bounties, extraction contracts, crafting, exploration (some hidden: given only once a place is found), companion acquisition and evolution, heirloom tiers, vehicles and mechs, trade and transport, warfare, and branching choices (taking one branch closes the other: `!quest:` requirements). Repeatables reset per character (`reset`, 30 min-2 h) and pay modestly; rewards are drams, reputation, items and materials, so there are several routes forward (fighting, extraction and crafting, trade, building, war). Data: `data/campaigns.yml`; givers are placed in existing rooms.
- **51 elites** (39 new), each with a description, abilities (`data/encounters.yml`, 22 shared abilities as combat actions: area sweeps, ranged volleys, drains, armour shreds, roots), a behaviour (aggressive, territorial, cautious, defensive), strengths and weaknesses of terrain, time and weather (stronger by night, weaker in a sandstorm...), resistances, loot tables and respawn. Some guard a room, some wander a route. Elites near a capital stand only in its patrol, training or outskirt rooms, never in its safe core.
- **23 regional bosses** (16 new): phases (at 60% and 25%: summoned adds, a heal, an enrage), resistances and weaknesses, exclusive materials and gear, a rare companion (four of them), a title, a record and an achievement, and lore (`study <foe>` tells it, with its weaknesses).
- **6 world bosses**: Ashmaw (1.0.6) and the five of this release: the Colossus of the Shifting Sands, the Aetherite Devourer, the Starfall Dreadnought, the Hollow Sovereign and the Buried Leviathan. Each has lore, abilities, phases, exclusive rewards and **spawn conditions** (configurable in `encounters.yml`: players online, the time of day, the weather, a rival not standing in the same place). They are fought in the open world and rewarded by contribution (offense, defense, support).
- **Rewards don't inflate:** exclusive drops are guaranteed once per defeat to the group, materials are crafting inputs, drams come from the shops' sinks and sources as before.

`bin/yamimud` changes nothing here: the content reaches existing worlds through the `1.0.10` expansion (below).

## Expanding an existing world

(1.0.13) `1.0.13` adds the progression framework's 88 catalogue prototypes: weapons, ammunition and tools for the new proficiencies, codices, an ancient data core, research notes, five skill manuals, thirteen summoned allies, and every companion's two evolved forms (56, its own and its path's, each with its own look). It also repairs definitions an earlier release seeded, where a world still holds them exactly as seeded. A 1.0.12 world takes it alone; no rooms change. (1.0.12) Expansions to date: `1.0.9`, `1.0.10`, `1.0.11` (the quest branches) and `1.0.12`, the equipment collection: 91 catalog prototypes (the 79 set pieces, 9 materials and the three socket gems), five NPCs in rooms the world already has (three set merchants, the exiled warchief, the relic broker), their four shops and 21 quests. A 1.0.11 world takes `1.0.12` alone; older worlds take every expansion they lack, in order. Until it is applied, a 1.0.12 server refuses to start on that world, as before. 1.0.11's own manifest is kept exactly as 1.0.11 shipped it. During 1.0.12 development the generator had rewritten it to include the three gems, which a world that had already applied 1.0.11 would never have received. The gems are now in `1.0.12`.

(1.0.10) There are two expansions: `1.0.9` (the 200-room world) and `1.0.10` (the campaign and encounters: 3 prototypes in the reach, 94 in the catalog, the quests, givers and resets, and repairs of definitions 1.0.9 shipped, applied only where the world still has them as shipped). A 1.0.8 world takes both, in order; a 1.0.9 world takes `1.0.10`. Under the supervisor, deploy the release with `update apply <id> --approve-expansion` ([DEPLOYMENT.md](../DEPLOYMENT.md#world-expansions)); offline, use the commands below. A 1.0.8 or 1.0.9 server's own deployment can't do it (it has no expansion step): upgrade it offline once.

A server running 1.0.6-1.0.8 has the 75-room world in its data directory. Seed areas are copied only once, so the new release's files alone change nothing. The supported procedure, with the server stopped:

```sh
bin/yamimud --config config/ashen_dominion.yml --expand-seeds ashen_dominion          # preview: changes nothing
bin/yamimud --config config/ashen_dominion.yml --expand-seeds ashen_dominion --apply  # back up, verify, apply
```

- **Preview.** It lists what would be added (2 areas, 125 rooms, the original rooms' new exits, prototypes, resets and records), what is already there, and any conflicts. It exits 1 if there are conflicts.
- **Apply.**
  1. It makes a `-pre-expansion` backup.
  2. It verifies the backup: the backup's check must find exactly what the data's own check finds, and every file must be identical.
  3. It writes every changed area file, the record of the expansion (`world/expansions.json`) and the seeded list in one journalled transaction.
- **What it never touches:** characters, accounts, the economy, structures (homesteads included), properties, territories, NPCs and items already in the world, and every room's existing fields and exits. A builder's edit of an original room stays.
- **Twice is once:** the expansion is recorded, and everything already there is left as it is.
- **Conflicts** are found before anything is written, and refuse the whole apply:
  - an id already taken;
  - a direction an original room already uses for somewhere else (a player's structure entrance, a builder's exit);
  - coordinates another room holds;
  - an addition that would lead nowhere.

  `--skip-conflicts` leaves out exactly those additions, and no exit is left pointing at nothing. Link what was skipped by hand in the Studio.
- **Starting 1.0.9 without expanding:** the server does not seed the new areas behind the administrator's back. It logs that the expansion is pending and how to apply it. The game's content then refers to things the world doesn't have yet, so the boot reports errors, which a deployment's validation (`--boot-check`) also refuses.
- **New worlds** seed all 200 rooms at once and record the expansion as applied.
- **If something goes wrong:** stop the server and restore the backup the command named (`bin/yamimud --config ... --restore <name>`). Nothing is restored automatically.

Characters made before 1.0.9 keep everything. They have no glow lantern (it is in the new starting kit) and can buy one anywhere.

The machinery is the engine's (`World::SeedExpansion`), not this game's: any pack can ship `world/expansions/<name>.json`.

## Running it

`config/ashen_dominion.yml` keeps everything of this universe apart from the default world's (1.0.9), so both can run side by side on one host:
- data and backups;
- the fallback journal (`data-fallback_ashen_dominion`; the old shared `data-fallback` is listed as a legacy location to check);
- logs and metrics (`log/ashen_dominion/`);
- the deployment directories (`releases_ashen_dominion`, `shared_ashen_dominion`, `deployment_ashen_dominion`, `current_ashen_dominion`);
- ports 5000 (Telnet), 5443 (TLS), 5080 (WebSocket), 5090 (metrics) and 5100 (Studio). `websocket.public_url` advertises 5080 too; behind a reverse proxy, put the proxy's address there.

## Character creation

All characters are human. After the engine asks for a name, six `chargen_step`s ask for:

1. **A civilization.** This sets the start room and home (`entity["home"]`, used by respawn), the first trainers, the companions and heirlooms on offer, starting standing (own 150, others 0) and the capital's prices. It is not a class.
2. **Four proficiencies** (1.0.12; `creation.starting_proficiencies`), of all 58 (1.0.13; 33 before), all different, whatever the civilization. The screen shows how many are chosen (0/4 to 4/4), marks the civilization's specialties (never required), and `info <one>` gives a proficiency's description, the statistics it leans on, its introductory abilities and what they need, and what is learned later. They can be chosen one at a time or all at once; `remove` and `clear` change the choice.
3. **20 statistic points** over the eight statistics, at most 10 on one, or `auto`: the points the four proficiencies' introductory abilities need first, then the rest by their weights. The prompt says how many introductory abilities the suggestion makes ready. Applied by `starting_stats`. There is no Luck.
4. **One of the civilization's six companions.**
5. **One of the civilization's six heirlooms.**
6. **Confirmation**: civilization, all eight statistics, the four proficiencies with their descriptions and each introductory ability as ready or not yet (with what it needs), the companion, heirloom, homestead, handbook and kit, and that two passives will be revealed on waking.

The choices are kept in `char["ad"]`. On the first login, `ADSetup` runs ten steps, each recorded as done when it succeeds, so a crash, a copyover or a failure part-way never gives anything twice and retries what failed:

- home and standing;
- the four skills at 120, with any prerequisite skill at the level it needs (Weapon Mastery 50 for Swordsmanship, Rifle Mastery 100 for Sniper Mastery): each skill once, at the highest value any choice asks, never lowered;
- the two passives: rolled from the character's own generator (seeded by the character, so a retry after a crash rolls the same), recorded, then applied;
- the introductory abilities the statistics allow (up to eight), then general ones up to `minimum_abilities` (4);
- the heirloom, spawned, bound and worn;
- the kit: civilization suit (worn), canteen, water, rations, shelter kit, glow lantern, and each proficiency's tools and weapon, merged so that each item comes once (two firearms that share rounds give the larger box) and recorded item by item once it is given, so an interrupted kit never gives an item twice and an item that could not be made is given at the next login (the step is not done until every item is);
- the companion;
- 150 drams;
- newcomer protection.

### Creation settings and older characters (1.0.12)

`data/settings.yml` `creation` holds every rule, checked when the pack loads (a bad value refuses the pack and names the setting):

```yaml
creation:
  starting_proficiencies: 4
  starting_passives: 2
  passive_rarity: { common: 50, rare: 35, legendary: 15 }   # each passive's own roll; must add up to 100
  allow_duplicate_passives: false
  allow_multiple_legendary_passives: true
  migration: { enabled: false, extra_proficiencies: 2, extra_passives: 1 }
```

**Older characters.** A server can let characters made before 1.0.12 catch up, once: set `creation.migration.enabled: true`. At their next login they are told about `origin upgrade`: they may add up to two starting proficiencies (`origin upgrade <one> [<two>]`, or `none`), and receive one more passive, rolled with the new rarities from the pool of all their proficiencies, but only up to `starting_passives` in all (a character who already has two gets none); the passive they had is kept, never rerolled or removed. The choice is recorded before anything is given, each part (proficiencies, skills, kit, passive, abilities) is recorded as done, and each kit item once it is given (one that could not be made is given at the next login), and the whole is recorded as taken: it cannot be repeated by the command, by logging in again or after a restart, and an interrupted update finishes at the next login without giving anything twice. With it off (the default) nothing is offered.

## New player assistance (1.0.26)

For someone who has never played a MUD, and out of the way for everyone else. All of it is optional, nothing is a gate, and everything it knows comes from the systems already here. Files: `lib/assistance.rb`, `guide.rb`, `routes.rb`, `recommend.rb`, `training.rb`, `newcomers.rb`, `aftermath.rb`; settings in `data/assistance.yml`, the guide's chapters and pages in `data/guide.yml`, the guides and targets in `data/newcomers.yml` (placed by the generated seed area `ad_welcome`, which existing worlds receive at the next boot: no expansion, no maintenance).

### Commands

| Command | |
|---|---|
| `assistance [beginner\|standard\|veteran\|off]` | how much is said unasked; no argument shows the levels |
| `guide` | the current chapter; `next`, `progress`, `chapters`, `<chapter>`, `skip`, `reset`, `off`, `on` |
| `guide combat`, `survival`, `equipment`, `homestead`, `aether`, `heirloom`, `permissions` | one subject, with the commands for it |
| `guide route <destination>`, `guide trainer <proficiency>`, `guide merchant <goods>`, `guide shelter`, `guide capital`, `guide homestead` | the way there |
| `guide quests`, `quests recommended` | work that suits the character |
| `recommend [techniques\|proficiencies\|equipment\|companion]` | what is open now, what needs more, and why |
| `training [reset\|stop\|demo <technique>\|companion]` | at a training ground |
| `protection [end]` | newcomer protection: how long, what it covers, giving it up |
| `newbie <message>` | the newcomers' channel; `channels newbie off` leaves it |
| `mentor [on\|off\|ask <player>\|accept <player>\|end [<player>]]` | mentors |
| `aftermath` | the last defeat, explained |
| `recap` | where you left off |
| `newbiemod [mute <player> [minutes]\|unmute <player>\|list]` | staff (`admin`): moderate the channel; audited |

`compare <item> [<item>]` (engine) now takes two items without "with" and adds rank, requirements (met or not), sets with the pieces you wear, resistances, shield values and survival protection. `consider` adds how hard a fight it would be.

### Levels and hints

A character made from 1.0.26 on starts at `beginner`. Everyone made before stays as they were (`off`) until they type `assistance <level>` or `guide`. Kept on the character (`ad_assist`), so a restart, copyover or reload changes nothing.

Hints answer events (a resource threshold, a room entered, a command refused, an injury, an item received), never a timer. Each has a priority (`critical`, `important`, `routine`), a cooldown, a limit per session, and whether it may come during a fight; all share a gap and a session total that critical ones ignore. The level decides which priorities are heard. Hints: `parched`, `dehydrated`, `tainted`, `saturated`, `heat`, `sandstorm`, `fumes`, `aether_room`, `no_protection`; `no_ammo`, `tired`, `cooling`, `bad_target`, `wrong_weapon`, `injured`, `retreat`; `technique_open`, `trainer_here`, `heirloom_ready`, `better_item`; `leaving_city`, `hazard_region`, `contested`, `landmark`; `materials`, `heavy`, `storage_here`; `stuck`.

### The guide

Six chapters (A New Beginning, Learning to Survive, Combat Training, Character Progression, Establishing a Home, Beyond the Capital), 36 objectives, in any order. An objective is done by an event (a blow landed, a quest finished, a structure built) or by a command that worked; a refused command doesn't count. Someone turning to the guide later is credited with what is on record (kills, quests, gathering, places seen); a screen looked at before the guide began isn't on record.

A chapter's gift (water and rations, salves and ammunition, a hundred drams, building materials, a title) comes once. What is owed is written on the character (`ad_guide.claimed`) before anything is handed over and struck off piece by piece: an interruption is made good at the next login, and `guide reset` clears objectives, never claims.

### Finding the way

A breadth-first search over the world's own exits, through places the character may know: rooms they have been in, their own capital, the roads to the homestead rows, their homestead. Nothing else is ever a destination or passed through; hidden and undiscovered exits are left out, and an unknown place is answered "You know no place called that" without its name. Each step is asked of the rules walking uses (doors and keys, exit conditions, terrain, private property), and what bars a way is said. The answer has the distance, directions, dangers (danger 3 or more, toxic air, raw aether, PvP ground, long open desert) and a safer way where there is one within reason. Nobody is moved.

### Training grounds

The Drill Hall, the Resonance Choir and the Firing Range each have a practice post, a range target and a sparring frame: the engine's [practice targets](../COMBAT.md#practice-targets-1026). The older posts there are under the same rule. A target is whole again after every blow; a post never strikes; a frame's blow is at most 3% of your health and stops at half. They give no bond, records, Legacy or loot, and nothing wears out. From 1.0.32 they give practice: a proficiency gains at half the pace of a real opponent, up to 400 (Adept), and with it the techniques and abilities its ranks unlock; a companion's abilities count towards their mastery; statistics build a little ([below](#1032-statistics-grow-with-use)). Practice's other limits hold: the same target is worth less each time within five minutes, and a proficiency takes 400 a day. `training` measures damage, accuracy, what armour stopped, resources spent, defence and a companion's share.

### Newcomer protection

[As before](#pve-protection-and-progression): up to `character.newcomer_hours` (6) during which no player may attack them, ended at once by attacking a player. From 1.0.26 it also ends with progress (8 quests, a proficiency at Expert, the guide's last chapter) or by `protection end`, and a protected character doesn't count at a war's objectives: not present, no capture, no fortifying, no contribution (`war_participant :ad_newcomers`). Creatures, hazards and thirst never care.

### Channel and mentors

`newbie` allows one message in 4 seconds, 300 characters at most; a mute is kept on the character. A mentor needs a proficiency at Adept and a character 10 hours old, and guides at most three newcomers (protected, or under 14 days old). When a newcomer finishes three chapters while mentored, the mentor is credited: once per account, never their own, at most two a week, three for the title *Guide of the Waste*. Credit is a count and a title, so there is nothing to farm.

### After a defeat, after an absence

`aftermath` is worked out from the blows of the last minute: who, how much, which kinds, short water, aether, a storm, empty reserves, and two or three things to try. It is shown once on recovery to levels that hear important hints. Away three days or more, a player (not at `off`) is told at login what they were doing. Neither is on the score sheet.

### Settings (`data/assistance.yml`)

| Setting | Default | |
|---|---|---|
| `levels.new_characters`, `levels.existing_characters` | `beginner`, `"off"` | where each starts |
| `levels.<level>.hears`, `.guide` | | priorities heard; whether the guide speaks unasked |
| `limits.gap`, `limits.session` | 6, 60 | seconds between hints; hints a session |
| `hints.<id>` | | `priority`, `cooldown`, `session`, `combat`, `text` |
| `defeat.summary`, `defeat.seconds` | true, 60 | |
| `returning.days` | 3 | |
| `protection.ends_with.quests`, `.stage`, `.guide` | 8, Expert, beyond | leave one out to drop it |
| `protection.war_objectives` | false | true lets the protected take part |
| `mentors.*` | | `stage`, `hours`, `active`, `newcomer_days`, `credit_chapters`, `credit_per_week`, `title`, `title_after` |
| `channel.name`, `.seconds`, `.length` | newbie, 4, 300 | |
| `training.rooms`, `.posts`, `.gains`, `.frame_hit`, `.frame_floor` | | `gains: [skills]` (default from 1.0.32); `[]` gives nothing; `bond` and `records` can be added |
| `training.skill_rate`, `.skill_limit`, `.skill_limit_name` | 0.5, 400, Adept | practice at a target against a real opponent's, and where it ends |
| `routes.max`, `.careful` | 120, 3 | rooms searched; danger warned of |
| `strategies`, `roles` | | words and companion roles for each fighting style |

Engine setting: `game.suggestions` ([mistyped commands](../HELP.md#mistyped-commands-1026)). Events used: `command_completed`, `command_failed` (new), and the game's own.

## Shortcuts and automatic techniques (1.0.16)

The engine's shortcuts and automatic techniques ([guide](../AUTOMATION.md))
with the game's defaults:

- **Shortcuts.** Each of the 779 player techniques has one, kept in
  `data/technique_aliases.yml`: the initials of its name, lengthened where
  two would clash or a command starts with it (Twin Fang `tf`, Blade Dance
  `bd`, Falling Ash `fas`). `contrib/ashen_dominion/gen_aliases.rb` writes
  them for new techniques and never changes one already given; `--check`
  is run by the tests. Companions' techniques have none (players don't use
  them).
- **Whom each is for** comes from its type: strikes, shots, blasts, areas
  and weakenings at enemies, heals and enhancements for yourself or an
  ally, stances for yourself. A companion's strikes and signatures go at
  enemies, its defence is for itself, its support for an ally.
- **Permission.** Grandmaster (stage 6) techniques, summonings (Sentry
  Turret), transformations (Avatar of Embers) and every companion's
  ultimate are used automatically only after `autotech ultimates on`.
- **Help**: `help shortcuts`, `help autotech`, `help rotation`.

### Build examples

Each block is what a player types; the tests type every line of them.

**Melee: a Kharn swordsman** (Swordsmanship). The guard first, kept up
but never renewed while it holds; the staggering cut when it isn't on the
target already; the flurry; the wide arc only into a crowd.

```text
autotech add edge discipline
autotech add falling ash
autotech condition falling ash target lacks staggered
autotech add blade dance
autotech add bleeding line
autotech add severing arc
autotech condition severing arc enemies >= 3
autotech reserve stamina 20%
autotech on
rotation create Blade
```

**Ranged: a rifleman** (Rifle Mastery). Steady breath, armour-piercing
shots at healthy targets, flanking fire at range, a sweep for a crowd.

```text
autotech add held breath
autotech add armour piercer
autotech condition armour piercer target.hp >= 50%
autotech add flanking fire
autotech condition flanking fire target at range
autotech add strafing sweep
autotech condition strafing sweep enemies >= 3
autotech target armour piercer threat
autotech on
rotation create Rifle
```

**Supernatural: a pyrokinetic** (Pyrokinesis). A cauterising heal first
when hurt, then fire; a quarter of energy held back except for the heal;
the transformation only once ultimates are allowed.

```text
autotech add cauterise
autotech condition cauterise self.hp < 45%
autotech add flame wave
autotech condition flame wave enemies >= 2
autotech add kindle
autotech add ember dart
autotech reserve energy 25%
autotech reserve override cauterise on
autotech add avatar of embers
autotech condition avatar of embers outnumbered and not transformed
autotech on
rotation create Embers
```

**Healing: a party medic** (Healing). The most hurt ally, at thresholds
that rise with the size of the heal.

```text
autotech add radiant burst
autotech condition radiant burst party.hp < 50%
autotech add purify
autotech target purify party
autotech condition purify party.hp < 65%
autotech add soothing light
autotech target soothing light party
autotech condition soothing light party.hp < 85%
autotech add life ward
autotech reserve energy 30%
autotech reserve override radiant burst on
autotech on
rotation create Medic
```

**Engineering: a field engineer** (Engineering). The barricade and
overclock once a fight, the EMP when outnumbered, the coil for a crowd.

```text
autotech add fold-out barricade
autotech add overclock gear
autotech add emp charge
autotech condition emp charge outnumbered
autotech add tesla coil
autotech condition tesla coil enemies >= 3
autotech on
rotation create Engineer
```

**Companion: a bulwark hound** beside its owner. Its guard when it is
hurt, its steadying presence for its owner, its charge otherwise. (Name
your own companion and its techniques: `companion autotech <companion>`
shows what it knows.)

```text
companion autotech hound add brace the line
companion autotech hound condition brace the line self.hp < 50%
companion autotech hound add steadying presence
companion autotech hound target steadying presence owner
companion autotech hound add plated charge
companion autotech hound on
```

## Staff tools, who and the title screen (1.0.14)

- **Title screen.** `content/ashen_dominion/banner.txt`: the name in ASCII letters (fits 80 columns), the three civilizations in their colours, how many are online and the version. `motd.txt` follows entering the game with the four commands to start from. Both bundled configs point at them.
- **Creation.** Every step opens with a rule, its name and "step n of 6". The 58 proficiencies are shown in two columns once; after a pick, `info` or `remove`, a short line says what is chosen and how many are left, and `list` shows the menu again. No line ends in spaces; statistics are named in words.
- **Who.** Two `who_detail` columns: the player's civilization, in its colour, and the proficiency they are furthest in with its stage ("Hacking (Grandmaster)"). A character with neither shows blanks.
- **`max <player> [own|all] [parts] [set=, form=, mount=]`** (admins, audited). Own (the default): their proficiencies to Grandmaster and every technique those open, combined and synchronized ones whose stages are reached; Exalted (1000) standing with their civilization; every companion at its highest level and bond 100, evolved if beside them (`form=` picks the form), its companion proficiencies mastered, its passives and techniques settled; a vehicle (`mount=`, default the hover skiff; the driving it asks is raised; never a second of the same); their heirloom at every track's highest level; their civilization's set that asks most for what they know (`set=` names any), every piece at its highest levels and worn, what they wore moved to their pack. (1.0.15) Nothing beyond the parts named is raised: what a piece or the vehicle asks that they lack is reported, and `meet` raises it and lists it. `all` does the same for all 58 proficiencies. Naming parts (proficiencies, techniques, standing, companion, mount, heirloom, gear) does only those. Without `meet`, no statistic and no other skill changes, so a balance test keeps its build.
- **`profset <player> <proficiency> <stage | 0-1000>`** (admins, audited) sets one proficiency.
- **`restore`** (engine) clears every cooldown; on its `staff_restored` event the pack clears its equipment-set power cooldowns, a companion's gap between its own techniques and its self-repair and reveal timers (1.0.15).
- **The homestead outskirts.** Each trailhead had two aggressive creatures, and a newcomer walking home was set on by both at once (a Hollowmere healer died to two jackals at the Mirage Oasis in our measurements). On the way from each capital to its trailheads (the same route `handbook 15` gives), at the trailheads and on the homestead rows, wild creatures no longer start a fight with a player (a `combat_restriction`: only a creature not yet fighting is held back). They are still there to hunt, and fight back when attacked. Beyond the outskirts nothing changes.
- **Rounds for a firearm heirloom.** The Meridian Duelist (and the Longsight rifle) came without ammunition, so a Meridian newcomer who drew it could not hurt a sand jackal. Creation now gives the rounds a proficiency's kit gives with a weapon of the same class (40 pistol rounds; 30 rifle rounds), and a character made before gets them once at their next login (setup step `heirloom_rounds`), unless they carry some already.

## The progression framework (1.0.13)

Phase 1 of the classless progression framework: proficiencies and their techniques. Phase 2 adds combined techniques (below). (Synchronized techniques and behaviour modes follow in the last phase of 1.0.13.)

**Fifty-eight proficiencies in seven categories.** Melee (8), Ranged (8), Tactical (6), Supernatural (15), Technology (8), Survival (6) and Production (7). The spec's names replace older ones under the same ids, so characters keep their progress: Spearmanship (`spear_mastery`), Battlefield Medicine (`medicine`), Biomancy (`biological_manipulation`), Psionics (`psychic_manipulation`) and Scavenging (`salvaging`). Each keeps its old name as `formerly`, which character creation still accepts. Mental Manipulation is new. The three earlier proficiencies the spec doesn't list (Sensory Enhancement, Mental Resistance, Body Enhancement) stay under Supernatural, and Trading under Production.

Twenty-five proficiencies are new. Twenty reuse bundled skills (Dual Wielding, Axe Mastery, Blunt Weapons from `hammer_mastery`, Dagger Mastery, Archery, Throwing Weapons, Stealth, Evasion, Assassination, Tactical Command from `tactics`, Pyrokinesis, Cryokinesis, Electrokinesis, Geokinesis, Gravity Manipulation, Illusions, Tracking, Weaponsmithing, Armorsmithing, Chemistry from `alchemy`). Five are new skills: Shotgun, Energy Weapons, Demolitions, Mental Manipulation and Artificing. Shotguns, bows and thrown weapons are new weapon classes with their own ammunition.

**Six mastery stages, twelve techniques each.** Novice (0), Apprentice (200), Adept (400), Expert (650), Master (900) and Grandmaster (1000, added to the rank ladder). Every proficiency has 3/2/2/2/2/1 techniques by stage: 696 in all, 597 of them new. Each has its own name, description and build-up line. Variety comes from kinds, not damage: strikes, flurries, heavy blows, damage over time, area, multi-room reach, counters, stances, movement, healing and healing over time, restoration, control, concealment, detection, summoning, transformations, crafting, extraction, environment, vehicles, companions and trade. A test checks that no two techniques of one stage share both kind and effects. Survival and Production proficiencies are at most a third combat.

**Numbers** come from `lib/technique_gen.rb`: power by stage (×1.0 to ×1.8), a statistic requirement by stage (10 to 20), cooldowns and costs by kind, damage relative to the proficiency's existing Novice abilities, scaled by cooldown. A Grandmaster technique's cooldown is at least 90 seconds.

**How each is learned** (`mastery <proficiency>` shows it):

| Stage | Routes |
|---|---|
| Novice | two starters known with the proficiency; the third from trainers |
| Apprentice | trainers; one comes by itself on reaching the stage (milestone) |
| Adept | trainers; a combat codex from elite enemies |
| Expert | trainers once Honoured (standing 400) with **any** civilization that teaches it; research at a workshop |
| Master | a master's codex from regional bosses; an ancient data core |
| Grandmaster | a grandmaster's codex from world bosses |

Civilization trainers never lock anything out for good: reputation techniques need standing with any civilization that trains the proficiency, and every other route is open to all. `decipher` picks deterministically (earliest stage, then the proficiency you're best at, then the name), so there is no randomness to farm. A codex you aren't ready for is kept. Ancient data cores drop in ruins and, a quarter of the time (`progression.relic_core_chance`), at relic sites; that roll is seeded by character, site and time. Research costs drams and research notes by stage (`settings.techniques.research`) at a forge, fabricator, aether infuser or cybernetics bench, depending on the category.

**Runtime effects** (`lib/techniques.rb`) cover what the engine's technique effects can't express:
- damage over time, as an injury of the damage type that bleeds for eight seconds; it refreshes and never stacks;
- healing over time, capped at three running per character;
- revealing the hidden;
- summoned allies, one per character, which leave after their time, at logout, and give no rewards;
- transformations, one at a time (a new form ends the others);
- survival protection and better prices, for a set time;
- vehicle field repairs;
- tending a companion.

A technique's own effects never trigger other techniques.

**Combined techniques.** 52, in `data/combined_techniques.yml`, each needing two proficiencies at their own stages, so a hybrid build has something neither specialist has. Nearly all cross categories: Inferno Blade (Swordsmanship and Pyrokinesis), Thunder Fist, Gravitational Bastion, Foresight Shot, Phantom Veil, Arc Overdrive, Adaptive Physique, Siege Protocol, Junk Maelstrom, Caravan Network and more, including two Grandmaster ones (Starfall Blade, Singularity) and a Grandmaster healing (Phoenix Rite).
- The first proficiency is the base (its weapon or art, statistic and numbers). The other adds its statistic requirement, its resource where different, and a second effect: a burn or poison, a stun or a hold, a buff for allies, a guard, concealment afterwards, a summon, protection, prices.
- Hybrid numbers: ×1.05 power for ×1.15 cooldown, so a little less damage per second than a specialist's same-stage technique. The second effect is the reward. A test holds them to the same balanced envelope.
- Routes, spread so none is most of them:
  - trainers (anywhere either proficiency is taught);
  - reputation with any civilization that teaches either;
  - milestones, research;
  - skill manuals (five, `learn manual`, from elite and ruin loot);
  - combat, master's and grandmaster's codices, ancient data cores;
  - four story quests (a quest finished before you are ready teaches it once you are; research is always another way in);
  - equipment: Siege Protocol with a heavy gun, Aether-Charged Arsenal with an energy weapon, Heirloom Resonance with your heirloom. These are usable while you carry the equipment and never learned.
- Combat headers say COMBINED ART, or ULTIMATE for the Grandmaster ones. `mastery combined` lists them all; each proficiency's page lists the ones it takes part in.

**Companion passives.** `data/companion_passives.yml`, `lib/companion_passives.rb`; `passives` shows them.
- Every one of the 28 companions has its own **innate** passive, known from the start, and its own **evolution** passive, granted when it evolves (56 unique).
- **Progression:** the level-4 role passive it always had, and a role passive at bond 50 (six by role).
- One **trait** rolled from its category's curated pool (beast, construct, familiar). The roll is seeded by the companion, so it is the same every time.
- **Kinds** cover all ten in the spec: biological (regeneration), mechanical (self-repair with a wait), environmental (survival protection for the owner), combat and defensive (the companion's statistics), resource (the owner's stamina or health, or a gathering skill), sensory (spotting the hidden, with a wait), support (the owner's statistics), evolution and bond.
- **Rules:**
  - What a companion lends its owner applies only while it is active, alive and in the same room. It is transient, so never saved.
  - Several companions never add up: per statistic, resource and protection kind the best one counts, capped (`settings.companion_passives`).
  - Companion passives are abilities of the companion (no ability slots used), never one of the owner's two passive slots, and the owner's statistics never feed the companion.
  - A sweep every five seconds does the work; nothing in it triggers anything else.
- **Migration:** companions owned before 1.0.13 get their innate passive, a trait, their evolution's passive if they already evolved, and any role passive their bond already earned, at their owner's next login. This is idempotent.

**Companion techniques.** `data/companion_techniques.yml`, `lib/companion_techniques.rb`; `tactics` shows and orders them.
- Six for each of the 28 companions, beside its basic attack or aid: **strike** (level 1, a beginner's pair with the basic), **defence** (level 3), **support** (5), **trick** (6), **signature** (level 8 and bond 40) and **ultimate** (granted by its evolution; only the evolved template lists it, so it can't be taught). That is seven or eight actives each, in nine ability slots.
- **Its own numbers:** each is a combat action only creatures may use. Attacks scale from the basic: ×1.25 strike, ×1.7 signature, ×2.6 ultimate; flurries are split over their hits with 10% a hit for armour. Damage uses the companion's own strength, perception or ability output, heals its own ability output, intelligence or durability. Costs come from its own stamina, and each has its own cooldown (9–24 s; ultimates 120 s).
- **Effects:** defence guards the companion and shields its owner (+4 and +2 durability, 15 s). Support heals the owner (healers and familiars) or restores stamina. The trick depends on category: a beast staggers, a construct reveals the hidden and dims the target's perception, a familiar slows the target's reflexes. Signatures and ultimates add burns (refresh, never stack), states (bosses' control windows apply), boosts, heals for the owner or party, or guarding.
- **Choosing:** every second, for each companion beside its owner in a fight. In order: an aid ultimate when the owner is below half health; the healer's mend below 75%; support below 60%; defence when the companion is below 40% or the owner below 35%; then the ultimate against an elite or boss; the signature; a trick against an elite or boss; a strike. Only one at a time, never mid-action, on cooldown or without stamina. It fights whatever its owner is fighting, else the most dangerous foe here.
- **Modes:** aggressive and similar modes use all of it. Defensive, support and protective companions hold their attacks unless the foe is big or their owner is hurt. Passive companions only tend their owner. Manual companions only act on orders: `tactics <companion> <technique> [at <target>]`, subject to obedience.
- Healers' basic aid has healed since 1.0.12 (`balance.yml` `companion_heals`), but the combat AI never chose it: the tactician now uses it when the owner is below three quarters of their health.
- **Migration:** at the owner's next login (the passives' settle), with the ultimate for evolved companions. This is idempotent.

**Evolution paths.** `data/companion_paths.yml`, `lib/companion_paths.rb`.
- Each companion has two evolutions from level 10 and bond 30: **its own** (as before: its evolution passive and ultimate, and whichever of its aid and trick proficiencies it lacked) and **a path**: Vanguard (strength and durability for speed and perception), Skirmisher (speed and reflexes for durability and strength), Mystic (ability output and energy control for strength and durability) or Warden (durability and intelligence for speed and reflexes). Seven companions take each path.
- A path moves 10 points (6 and 4) and never adds any; nothing is taken below 4 (the rest comes from its next weakest). It brings the path's passive, its proficiency, its modes, and an ultimate of its own instead of its own form's.
- Every evolved form has its own catalogue prototype (`ad_catalog:cf_<companion>_evolved` and `cf_<companion>_<path>`), so its name and description change with it unless its owner renamed it.
- `companion evolve <name>` lists both forms with their trade-off and asks for one (an engine fix: it used to show evolution ids).

**Companion proficiencies.** `data/companion_proficiencies.yml`, `lib/companion_paths.rb`.
- **Nineteen,** the spec's fourteen among them, each only for bodies built for it:

  | | Beasts | Machines | Familiars |
  |---|---|---|---|
  | Attacks | Natural Weapons | Ballistics | Aether Manipulation |
  | Defence | Evasion | Shield Generation | Evasion |
  | Aid | Regeneration | Repair Systems | Regeneration |
  | Tricks, by role | Hunting, Tracking, Venom Control | Target Acquisition, Reconnaissance, Electronic Warfare | Dreamcraft |
  | Vanguard | Onslaught | Systems Overclocking | Onslaught |

  The other paths': Fleetness (Skirmisher: everything costs less), Resonance (Mystic: everything is ready sooner) and Aegis (Warden: shields and healing go further).
- **Access:** its attack and defence always; its aid (healers and medics) or its trick (others); the other of those at its own evolution, or its path's.
- **Practice:** each finished use of a technique counts once in each proficiency covering it (nothing else counts). Ranks at 0, 20, 60, 140 and 300 uses: Novice, Practised, Adept, Expert, Master. Each rank above Novice adds damage +2% to +5%, healing +5%, cooldowns −3% to −5%, stamina −5% (given back), control +0.25 to +0.4 s, or shielding +1 durability every two ranks. Cooldown cuts and refunds are capped at half.
- Kept in the companion's own data (saved with it). Its owner's statistics and proficiencies never count.

**Synchronized techniques.** `data/synchronized_techniques.yml`, `lib/synchronized.rb`; `mastery synchronized` lists them.
- **26**, for a character and a companion together. The character's half is a combined technique (the same generator, row and options), at ×0.9 power and ×1.25 cooldown. The companion's half is its own action (`ad_syncp_<name>_<b|c|f>`, creatures only) from its own statistics: **strike** (×1.4 its basic), **hold** (×1.0 and restrained 2 s), **guard** (it guards; its owner +3 durability for 15 s), **mend** (heals its owner, or everyone with a group heal, from the companion's own statistics) or **scout** (reveals the hidden; target −3 perception for 10 s).
- **Who:** `with` (category, roles, kinds, a companion proficiency it practises at a rank) and `bond`. Path proficiencies (Onslaught, Systems Overclocking, Resonance) open the greatest few, so evolution choices matter.
- **Learning:** script mode, taught by a 10-second sweep: proficiencies ready, and a companion that fits beside them at that bond. Never a trainer.
- **Using:** a combat action check (`combat_action_check`) names the first problem: no companion, away or stowed, down, stunned or held, a mode that doesn't allow it (default: all but passive; aids allow passive too), too tired, already moving. When the move starts, its partner is reserved (the tactician leaves it be); when it completes (hit or miss), the partner pays its stamina and makes its half, once per use. If the partner can't by then, its owner is told and it pays nothing.

**Behaviour modes.** `settings.companion_modes`, the tactician in `lib/companion_techniques.rb`.

| Mode | Attacks | Tricks | Tends owner below | Shields owner below | Reserve | Targets |
|---|---|---|---|---|---|---|
| aggressive | always | elites and bosses | 45% | 25% | 0 | the most hurt foe |
| defensive | when needed | elites and bosses | 60% | 45% | 14 | its owner's foe |
| passive | never | never | 60% | 35% | 0 | — |
| support | never | elites and bosses | 80% | 40% | 16 | its owner's foe |
| protective | always | when pressed | 45% | 60% | 14 | whoever attacks its owner |
| utility | when needed | always | 60% | 35% | 10 | its owner's foe |

- "When needed": against an elite or boss, when its owner is below 60%, or when two or more are on its owner. A healer's mend comes before support (60–90%). An aid ultimate goes when its owner is below half; an attack ultimate only against an elite or boss.
- Attacks never spend the reserve; aids may.
- **Weather** (outdoors): sandstorm → shields its owner 15 points sooner, a machine's tricks are blind; heatwave or above the heat threshold → reserve +10, tends 10 points sooner.
- **Limits:** one pick at a time, at least 2 s apart; not mid-move; not while reserved for its owner's synchronized move; manual companions only act on orders.

**Found by the live replay, and fixed.**
- **Reputation techniques** were gated on every use, so a later loss of standing would have taken them away. They now gate learning only (`learn_requires`, below).
- **Control on bosses:** elites, bosses and world bosses shrug off a stun or hold within 6, 10 or 14 seconds of the last (`settings.techniques.control_immunity`).
- **Burns you can see:** the attacker is told when their damage over time takes hold (a creature tells no one of its own burns).
- **Per-entity combat memory** was kept in an `ObjectSpace::WeakMap`, which lets the garbage collector drop values while the entity lives. It is now a `WeakKeyMap`. This affected technique timers, summon tracking and the 1.0.12 sets' combat state (Riposte readiness).
- **Summoned machines** fire and are hit on their frame or sensors (an `ad_machine` anatomy and natural gunfire, cutting-wheel and light-blade attacks), not claws and necks.
- **ULTIMATE** heads Grandmaster techniques only; Bastion Engine (stage 4, with a long cooldown) is a combined art.
- **Grandmaster flurries:** armour is taken from every hit, so Hundred-Blade Requiem's eight small hits did a fraction of a single great blow. A Grandmaster flurry gains 10% for each hit after the first; shorter flurries keep their own edge, many chances to land.
- **Ultimates are their own:** a Grandmaster attack has +0.25 accuracy, since a miss wastes a ninety-second wait. Grandmaster summons have allies no lower technique summons: Masterwork Fortification raises a walking citadel, and Sky Fortress a fortress gunship.
- **Names that read alike** were renamed: Mending Bulwark (beside Healing's Life Ward), Boulder Splitter (beside Mining's Rock Breaker) and Junk Maelstrom (beside Scavenging's Scrap Storm).

**Engine additions (generic).**
- A technique's optional `learn_requires`: a condition for learning only. Once learned, using the technique never asks it again (`requires` is still asked on every use).
- A technique's optional `hint` gives how it is learned in the game's words, for announcements and refusals ("EMP Charge is open to you now (by research at a workshop)" instead of "only as the game gives it").
- A bleed may carry its own tick text (`text`, `short`, `proxy`).
- Condition failures name a faction rather than its id.
- The `copyover` command's preflight runs as a sliced job: every check is still made, but with this content the checks take seconds, so players are served between packs.

**World.** The new items and summoned allies reach existing worlds as world expansion `1.0.13`. It adds 25 catalogue prototypes and no rooms, and keeps builders' edits.

## Proficiencies and abilities

(Before 1.0.13; see [the progression framework](#the-progression-framework-1013) for the current roster.) All 33 were skills of the classless skill system, in four categories (Combat, Supernatural, Technical, Survival).

**Reused bundled skills (17)**, renamed and recategorised with `configure_rpg_skill`; their own techniques, passives and trainers are untouched:

| Proficiency | Bundled skill |
|---|---|
| Swordsmanship | `swordsmanship` |
| Shield Mastery | `shield_mastery` |
| Unarmed Combat | `unarmed_combat` |
| Spear Mastery | `spearmanship` |
| Energy Manipulation | `energy_manipulation` |
| Healing | `restoration` |
| Sensory Enhancement | `heightened_senses` |
| Mental Resistance | `mental_resistance` |
| Body Enhancement | `energy_reinforcement` |
| Engineering | `engineering` |
| Vehicle Operation | `driving` |
| Desert Survival | `survival` |
| Mining | `mining` |
| Construction | `construction` |
| Medicine | `medicine` |
| Trading | `commerce` |
| Animal Handling | `animal_handling` |

**New skills (16):** Pistol Mastery, Rifle Mastery and Heavy Weapons (branches of Firearms), Sniper Mastery (a branch of Rifle Mastery, which it needs at 100), Powered Armor Operation, Psychic Manipulation, Telekinesis, Biological Manipulation, Robotics, Cybernetics, Hacking, Mech Piloting, Drone Operation, Salvaging, Prospecting and Manufacturing. Each has statistic scaling and practice rules: hits with its weapon class, crafting in its discipline, extraction of its resources, its techniques, or piloting a mech.

**Abilities.** Each proficiency has two starter abilities (Novice, learned automatically when the statistics they ask for are met) and at least one advanced ability (Adept, taught by trainers). There are 104 in all with the 5 general abilities. Each is a `skill_technique` with its own `combat_action`, built from its `type` (strike, unarmed, shot, blast, area, heal, buff, stance, debuff), so combat resolves it like any other action. Abilities support:

- statistic requirements (`requires`);
- the skill's rank (`skills`);
- equipment (`wielding` a weapon class);
- stamina and energy costs;
- cooldowns, preparation, range (rooms), patterns, hits, crit and stagger;
- effects: restore, timed modifiers and states, on self, the target or allies.

**Starting abilities (1.0.12).** Learned are the introductory (starter) abilities of the four proficiencies whose statistic requirements are met: up to eight. If that is fewer than `minimum_abilities` (4), general abilities (Second Wind, Brace, Desert Sprint, Field Dressing, Sand Toss) make up the number. Advanced (Adept) abilities are never given at creation: trainers, quests, equipment and practice teach them. The bundled Swordsmanship's two Novice techniques become trainer-taught here, so that a swordsman's four are this game's. That meant repeating the bundled unlock list; see the limitations.

**Trainers.** One trainer set per civilization, on three NPCs in its capital. It teaches every proficiency its data gives that civilization, up to the depth listed: specialties to Master, others less deep. Fees are in drams. Outsiders need standing 50 with that civilization (`training.cross_training_standing`), which quests and killing Reavers earn. Nothing is ever locked for good.

## Passives

Two passives (1.0.12; `creation.starting_passives`) are rolled at first login from a pool: the passives marked `any` (13) plus those listing any of the four chosen proficiencies. Each has its own rarity roll, common 50%, rare 35%, legendary 15% (`creation.passive_rarity`), and they are drawn without replacement (`allow_duplicate_passives: false`), so always different. With `allow_duplicate_passives: true` a passive can be rolled again: the repeat is recorded and shown ("rolled twice", at the first wake and by `origin`), and its effect applies once (effects are never doubled). Every combination is allowed, two legendaries included (`allow_multiple_legendary_passives: true`; set false, a second legendary roll becomes rare). If the rolled rarity has nothing left, the roll falls to the next rarity down. Every combination of four proficiencies can receive two (the tests check all 40,920). The rolls are recorded before their effects are applied and never made again: not at logout, reconnection, restart or copyover. Both are revealed when the character first wakes, in the game's rarity colours, and `origin` lists them.

**Combining passives.** Each passive's modifiers are applied once, under ids of their own (`ad_passive.<passive>.<n>`), so two passives never share or duplicate one, and passives add (no multiplying modifier). Survival protection and experience bonuses of the same kind add up to `passives.limits` (protection 60%, water loss -45%, experience +40% in a skill). Legendary mechanics are independent and each fires once per its own trigger (Second Dawn records its hour before healing, so nothing it sets off can fire it again). A passive can give:

- permanent modifiers (category `passive`, source `ad_passive`);
- survival protection and hydration-loss changes;
- percentage experience bonuses for named skills (`skill_progression_rule`);
- character flags (`ad_bargainer` gives 10% off at every shop; `ad_merchant_prince` another 10% off and 10% more for every sale; `ad_master_builder` 25% more done by each spell of building work: `passives` in `data/settings.yml`). *(1.0.42: the last two were set and read by nothing.)*

*(1.0.42)* A passive that gains something in an update reaches characters who already have it at their next login (`ADPassives.catch_up`: only what is missing is added).

Each legendary passive has its own mechanic, in `lib/passives.rb` or `lib/survival.rb`:

| Legendary | Mechanic |
|---|---|
| Aetherborn | The aether thresholds give Ability Output instead of penalties. |
| Second Dawn | Once an hour, falling below 15% health restores 40%. |
| Sandwalker | In a sandstorm: no sandblindness, no extra water or stamina loss, +15% Reflexes and +10% Speed, Strength and Perception. |
| Machine Whisperer | Rogue machines (`props.ad_machine`) never attack first. Striking one marks you as provoked. |
| Echo of the Ancients | Every ancient fragment extracted brings another, plus Legacy. |
| Waterbound | Half the water loss, and once an hour a free `fill` anywhere. |
| Mirage Step | One hit in ten leaves you `hidden` for 4 seconds. |

## Heirlooms and Legacy

There are 18 heirlooms, 6 per civilization: weapons, armour, artifacts, mechanical gear, vehicle components and biological pieces. Each is an item prototype with:

- `bind {mode: character, on: acquire}`;
- `no_trade`, `no_drop` and `no_destroy`, so it cannot be given, dropped, sold, salvaged or lost to enhancement;
- `unique: owner`;
- rarity legendary;
- tags `heirloom` and its civilization.

Setup also rebinds it to its owner explicitly.

**Growth.** Heirlooms take the bundled Refinement and Ascension tracks where they apply. They also take this game's own track, Lineage, and are counted by the Lineage resonance. Vehicle heirlooms are vehicle components (a mech reactor core, a drive core), so they also take Augmentation. Lineage:

- is paid in **Legacy**, an advancement resource;
- has four tiers (Dormant, Kindled, Awakened, Ascendant), each scaling its gains;
- needs a milestone for each tier after the first: achievement points, places found, bosses defeated, world bosses. The requirement type `ad_milestone` asks the character's achievement records, so growth needs deeds, not only resources.

Legacy is awarded for:

| Deed | Legacy |
|---|---|
| A boss (a world boss counts double) | 60 |
| An elite | 15 |
| A quest | 25 |
| Each achievement point | 2 |
| Every 50 units extracted | 10 |
| Every 25 items crafted | 10 |
| Every 2,500 drams of income | 10 |
| A structure built | 10 |
| A companion level | 5 |

The numbers are in `settings.yml`. `heirloom` (also `legacy`, `lineage`) shows the item, its Lineage level and tier, your Legacy, and what the next tier needs.

## Companions

There are 18 companion templates, 6 per civilization, on the bundled companion framework. They are beasts, constructs and familiars: desert wildlife, combat drones, recon drones, constructs, gene-modded creatures, utility companions and supernatural creatures. Each has:

- the eight statistics, summing to exactly **100** for every companion (the pack refuses to load otherwise), and a distinct role within its civilization;
- a growth profile (five new ones);
- the `ad_bond` bond with milestones;
- one active ability at level 1 and a role-fitting passive at level 4;
- an evolution at level 10 with bond 30;
- care: water for creatures, power cells for machines, aether dust for familiars;
- behaviour modes;
- recovery: rest, a recall to the aether, or a rebuild at a keeper;
- storage at the three keepers.

Constructs take drone plating. Every companion can be bought from its capital's keeper, which needs standing 50, so outsiders can buy too once trusted. Appearance comes from the companions' prototypes and the bundled appearance system.

## Survival

Survival uses the resource system: two resources, `hydration` (100) and `aether_exposure` (0–100). Their rates are projected by the engine, not ticked. `lib/survival.rb` changes the rates, as resource modifiers with source `ad_env`, when something they depend on changes:

- login;
- every move;
- equipping or removing gear;
- weather changes;
- time-of-day changes;
- pitching a shelter.

| Mechanic | How |
|---|---|
| Water | Base loss 0.004/s outdoors (about 14 an hour), halved indoors or sheltered, plus heat above 32°, plus sandstorms. Each is reduced by protection, then by the passive's change. Time offline costs nothing (`offline: false`). `parched` is below 35%, `dehydrated` below 10%: statistic penalties while inside the threshold, never damage. |
| Heat and cold | The engine's temperature (base, season, weather, terrain), plus this game's time-of-day offsets (+10 by day, −16 at night) and weather offsets, outdoors only. |
| Sandstorms | A climate weather state. Extra water and stamina loss; `sandblind` (−30% Perception) without 50% sand protection. |
| Aether | Exposure rises by a room's `aether` level and in aether storms, reduced by aether protection, and falls on its own. `tainted` is above 50%, `saturated` above 85%: penalties, or bonuses with Aetherborn. Glowmoss tea and purge capsules clear it. |
| Fumes | Rooms with `toxic_fumes` give the `fumes` penalty without 50% fume protection. |
| Exhaustion | A `cost_rule` multiplies the stamina cost of moving outdoors for heat, cold and sandstorms (at most ×2.5), reduced by protection. |
| Shelter | Indoor rooms (all of Hollowmere, built structures). `shelter` with a shelter kit shelters you where you stand for 30 minutes, until you move. |
| Protective gear | Worn items' `gear.props.survival` ratings (heat, sand, toxic, aether), summed and capped at 90%. |
| Food and water storage | Canteens refill (`fill`, at water sources). Water cells and condensed water are single drinks. Rations, cactus pulp and tea (`eat`) restore health, stamina and water, or purge aether. `condense` with a field condenser extracts water. |

Commands: `survival`, `drink`, `fill`, `eat`, `shelter`.

## Equipment and crafting

**Materials:** ashsteel, spirealloy, whisperglass, veilsilk, aetherite and cultured tissue.

**Weapon classes:** pistol, rifle, sniper rifle and heavy weapon. Each draws its own ammunition type straight from your packs, with no magazine (see the design decisions). Energy weapons use the bundled `energy` class and need no ammunition.

**Implants:** two `implant` slots added to the humanoid layout. The layout is redeclared with every slot it already had.

**The catalog** has 73 items: water and food, medicine, ammunition, melee weapons, firearms, energy weapons, shields, environment suits, light, medium, heavy and powered armour, implants, tools, extraction gear, vehicle components and companion gear. Requirements are statistics or skill ranks only.

**Stations:**

| Station | Discipline |
|---|---|
| Fabricator | fabrication, robotics |
| Cybernetics bench | cybernetics |
| Refinery | refining |
| Aether infuser | aether infusion |
| Medical station | medicine |

Each capital has its own. 28 recipes come from the catalog. The relevant proficiency adds to the crafting score (`craft_score_rule`).

**Item sets:** eighteen (1.0.12; see below). Durability, quality, rarity, repair, salvage, sockets, refinement, resonance and ascension are the bundled systems'.

## The equipment collection (1.0.12)

Eighteen sets: the three earlier civilization sets, unchanged (Bastion Warplate, Veilwalker, Meridian Field Kit), nine more civilization sets and six universal ones. Data: `data/equipment_sets.yml`. Code: `lib/sets.rb`. Players: `gearsets`, `gearsets <set>`, `help equipment sets`.

| Set | Pieces | Built for | Gives up | Full-set ability |
|---|---|---|---|---|
| Iron Juggernaut (Iron Dominion) | 6 | holding the line: plate, health, heavy guns | speed (mobility −4) | **Unstoppable:** above half health, 12% less damage taken; heavy guns +10% |
| Ashsteel Duelist (Iron Dominion) | 5 | sword and dagger, reflexes | armour | **Riposte:** a parry or dodge makes the next blow within 5 s deal +40%; +4% defence |
| Siegebreaker (Iron Dominion) | 5 | elites and bosses | nothing extra against the rest | **Breach:** +20% damage and 4 armour piercing against elites, regional and world bosses |
| Aetherweaver (Veiled Covenant) | 6 | energy, psychic and lightning damage | armour (protection 3) | **Resonant Weave:** those damage types +16% |
| Soulbinder (Veiled Covenant) | 5 | long fights, companions | burst | **Soul Tether:** 10% of damage dealt heals you; your companion +15% |
| Ascendant Oracle (Veiled Covenant) | 5 | evading, survival | damage | **Foresight:** +6% defence; below a third of health, a quarter back (every 3 min) |
| Ghost Circuit (Meridian Collective) | 5 | the opening strike | armour, sustained damage | **Ghost Protocol:** +45% against an unhurt enemy; +4% defence |
| Longshot (Meridian Collective) | 5 | rifles and sniper rifles | everything else | **Deadeye:** with a rifle, +10% critical chance and +15% damage |
| Nexus Engineer (Meridian Collective) | 6 | companions, drones, energy weapons | personal damage | **Overclock:** companions +25% dealt, −15% taken; energy weapons +10% |
| Dune Reaper (universal) | 5 | finishing the wounded, speed | armour | **Reap:** +30% against enemies below 30% health |
| Leviathan Carapace (universal) | 6 | the heaviest protection | speed (mobility −3) | **Abyssal Shell:** 10% less damage taken |
| Voidforged Regalia (universal) | 5 | hitting hard with aether | energy defence | **Event Horizon:** +12% damage, 5 armour piercing; energy damage taken +10% |
| Wasteland Sovereign (universal) | 6 | leading a party | little alone | **Sovereign's Banner:** you and party allies in the room +8% dealt, −5% taken (once) |
| Phoenix Protocol (universal) | 5 | not dying | damage | **Rebirth:** a killing blow leaves you standing and restores 35% (every 10 min) |
| Relic Hunter (universal) | 4 | exploring, old-world foes | armour, general damage | **Treasure Sense:** +20% against guardians and machines; one more cipher per survey |

**Details that matter.**
- Rebirth and Foresight cooldowns run on the wall clock and are saved with the character, so logging out, a reload or a restart does not reset them.
- Rebirth works at any health, 1 included: a blow that would defeat its wearer leaves them at 1 health; already at 1 health, the blow is turned aside entirely. Either way the core then restores 35%.
- Soul Tether heals a tenth of the health the target actually lost, not the size of the blow, so overkill on a weakened enemy heals nothing extra.
- Riposte is readied only by a full parry or dodge, not by a block or a partial defence.
- Sovereign's Banner applies to party allies in the room even if neither they nor their target wears any set.

**Bonuses.** Every set's bonuses are cumulative, at 2, 3, 4 and (where it has them) 5 pieces: statistics or maximum health. The complete set adds its ability, which `lib/sets.rb` resolves in combat (damage, mitigation, defence and critical formulas; the defence and damage events). The ability is a set effect (`ad_set_<ability>`) from the engine's item sets, so `sets`, `inspect` and GMCP show it. Pieces of different sets mix: three 2-piece bonuses from three sets all apply. The numbers are data (`mechanic:`).

**Not a ladder.** Piece statistics sit with the existing rare and epic gear (+1 or +2 a piece). Each set is built for a role and gives something up: the two heaviest are slow, the damage sets are lightly armoured, and the conditional ones are strong only where their condition holds. No full-set ability is an unconditional damage increase above 12%. Statistic totals over a whole set run from 8 (Relic Hunter, 4 pieces) to 15 (Wasteland Sovereign, 6 pieces); `docs/reports/1.0.12-equipment-sets.txt` has the table.

**Classless, and open to all.** Requirements are statistics and proficiency ranks only (a test checks every piece). Nothing asks for a civilization, and a civilization set worn by someone of another civilization works in full.

**Advancement.**
- Every piece is an ordinary weapon, armour, shield, jewel, accessory or implant, so refinement, ascension, specialization, sockets (most weapons and the epic body pieces have a gem socket), repair and equipment ranks apply as they do to all gear.
- Each new set has ascension bonuses: two pieces at Ascension I or higher add a bonus. The whole set at Ascension II or higher strengthens its ability by a quarter and adds an appearance effect.
- **Panoply** (resonance): pieces of any of the eighteen sets, the earlier three included (counted by set membership, so their unchanged items count). Each piece counts 2 points plus its refinement and ascension; other gear counts nothing, however far it is refined. Matched at 10 points, Kitted at 20, Panoplied at 34, with at least three pieces.
- **Appearance:** each complete set shows on its wearer, in its civilization's colour or its own (Iron Juggernaut "venting ember ash from heavy plate"); an ascended set burns brighter.

**Civilization sets** come four ways:
1. **Reputation and merchants.** Each civilization's quartermaster sells its three sets to anyone whose standing with that civilization is high enough, piece by piece: Trusted (50), Citizen (150), Honoured (400), Exalted (800). The quartermasters are the panoply warden on Bastion Kharn's rampart walk, the vestment keeper at Hollowmere's mirror pools, and the kit registrar in Meridian's observatory. A piece above your standing is refused with what it needs and what you have.
2. **Faction quests.** Each quartermaster gives three set quests and a repeatable requisition. The set quests ask for Trusted or Citizen standing and reward a piece and commendations; the requisition gives commendations and standing.
3. **Regional crafting.** Each piece is made only at a station in its own capital, with that civilization's metal or glass, rare materials and its commendations (Dominion commendations, Covenant sigils, Collective clearance chips).

**Universal sets:**
- **Dune Reaper.** Waste elites drop pieces (one kill in eight) and reaper chitin; crafted at any forge or fabricator.
- **Leviathan Carapace.** World bosses: the Buried Leviathan and Ashmaw always drop a piece, the other world bosses usually do. The Slag Leviathan gives scutes for its helm and greaves.
- **Voidforged Regalia.** Every regional boss gives a void ember and drops a piece three times in ten; void embers craft three of its pieces.
- **Wasteland Sovereign.** A six-quest campaign from the exiled warchief at Concord Crossing, through the waste and the Contested Reach to the Reaver Warlord and Signal Hill: a piece a step.
- **Phoenix Protocol.** Crafted from phoenix cells, which come from the Starfall Dreadnought, the machine bosses of the ruins and a few machine elites.
- **Relic Hunter.** Exploring: ten relic sites each give two relic ciphers on a first survey and one more every 20 hours. The relic broker's quests give two pieces; ciphers craft the rest.

**Pacing (6–10 players).**
- Standing is earned a little at a time (requisitions every two hours, quests once), so an Exalted piece takes days.
- Elite drops are around one kill in eight. Bosses always give materials.
- Every loot addition is a guaranteed entry with its own chance, so no existing drop became rarer.
- Merchant prices are 1.4 times the item's value, above the cost of crafting it.

**Preserved.** The three earlier sets, every existing item, recipe, shop, quest and loot entry are unchanged; nothing a character has is touched.

## Vehicles and mechs

Fourteen vehicle prototypes, sold by dealers (`list` shows them, `buy <vehicle>` buys one). *(1.0.36)* The **patched trike** (300 drams) and the **training mech** (1,500 drams) are first machines: the [outfitters](#economy-and-extraction) of every capital sell them, and anyone may drive them. The original eight:

| Vehicle | Category | Statistic profile | Movement |
|---|---|---|---|
| Sand bike | motorcycle | ground vehicle | off-road |
| Armoured transport | car | armoured vehicle | off-road |
| Sand crawler | tank | armoured vehicle | tracked |
| Mining crawler | tank | armoured vehicle | tracked |
| Hover skiff | hovercraft (new) | ground vehicle | skimming (new mode) |
| Dust glider | aircraft (new) | ground vehicle | flight (new mode; refuses sandstorms and aether storms) |
| Recon mech | mech | mech | mech walk |
| Heavy mech | mech | mech | mech walk |

Each keeps its own statistics, resources (hull, fuel or reactor), armour, components and damage policy. The bundled off-road, tracked and mech-walk modes now include the desert terrains.

**Pilots.** Two control policies, `ad_vehicle` and `ad_mech`, let a pilot matter only through the engine's `controller.` weights:

- 20% of the pilot's Reflexes and 0.01 × their Vehicle Operation or Mech Piloting go into the machine's Reflexes;
- a small weight goes into movement economy.

Nothing of the pilot's goes into the machine's Strength, Durability or hull. Driving needs Vehicle Operation 100–250 for the larger machines, and mechs need Mech Piloting 100 or 300. Garages, hangars and fuel or charging stations are room flags with a fuel price.

## Economy and extraction

| System | How |
|---|---|
| Currency | **Drams**, a digital currency. |
| Banks | The Ironbank (Kharn), the Covenant Treasury (Hollowmere), the Collective Bank (Meridian Spire). |
| Regions | Iron Reach, Hollow Reach, Meridian Reach and the Frontier, with price factors and demand from `settings.economy`. Each capital is cheap in what it makes and dear in what it lacks; the frontier is dear in everything but ore. |
| Taxes | Sales taxes into each civilization's treasury; the frontier levy. |
| Marketplace | The Waste Exchange: global, with fixed sales, auctions, buy orders and private sales. |
| Warehouses | Four. |
| Businesses | Founded with drams, with upkeep. |
| Production | Condensers in each capital refill the water shops. |
| Trade routes | Ore and crystal caravans from the camp to the capitals, and a water train back, paying the Sunscar toll. |
| Outfitters | *(1.0.36)* One where newcomers arrive in each capital, selling everything a proficiency starts with, all six kinds of ammunition by the thousand, and two first machines (`data/outfitting.yml`; the area `ad_outfitters`, which an existing world adds by itself). |
| Shops | 15 item shops and the vehicle dealers of Kharn, Meridian Spire and Concord. They buy what players bring, and a "good haggler" discount follows the bargainer flag. |

**Resources:** water, Aetherite, iron ore, copper, silicon, carbon composites, biological materials, alloy scrap, electronic components and ancient fragments.

**Deposits:** 15, of different kinds:

| Kind | Example |
|---|---|
| Renewable, continuous | Aetherite regrows slowly |
| Non-renewable | iron seams |
| Interval | copper, wreck fields |
| Environmental | biolume growth grows in aether storms |
| Concealed and exhaustible | ancient caches, found by prospecting with a scanner |
| Night-air water | for condensing |

The bundled mining, salvaging, foraging, prospecting and surveying activities also work these categories and lean on the proficiencies. Condensing is new. Aetherite is valuable, but each capital's demand and the frontier's prices make water, ore, scrap, composites and fragments worth carrying.

## Factions, territory and warfare

**Reputation.** The three civilizations and the Dune Reavers are gameplay factions with ranks and rivals. Quests reward standing. Killing Reavers raises standing with all three civilizations.

**Territory:**

- The three capitals are `ad_capital` territories: no PvP, no claims, no construction, never war objectives.
- The waste and the reach are `ad_waste` regions, where anyone may claim and build.
- Players found `ad_settlement`s, with upkeep, taxation, stability and influence (the bundled territory system).

**Warfare:**

- The three civilizations are open war factions (enlist); the Reavers are not. The civilizations are rivals of each other and hostile to the Reavers.
- Player organisations are the bundled `company` faction type; alliances and diplomacy are the bundled warfare and territory systems'.
- Holdings in the reach: Shardfall (capture point), the Aqueduct (control point and supply depot), and Thornwall Fort (a stronghold garrisoned by Reaver sentries).
- The war rule `aetherite_war` is won by score and territories, not kills. Its rewards are drams, reputation, treasury and influence.
- Water and Aetherite are war supplies. (1.0.10) Holding an objective costs water, and `war fortify` costs water handed in at a depot the company holds (the bundled warfare pack's sample asked for rations, which nobody here could get).
- (1.0.10) **The reach ground** (Redline outpost, Cinder Pass) is a holding of its own: fortifications built there (watch towers, walls, outposts) are in play in the war. The outpost quartermaster sells **breaching charges**, the game's siege equipment (`war siege <objective> charge`).
- A whole war is tested through players' commands (`test/unit/test_ashen_dominion_warfare.rb`): companies founded, a declaration on the Reavers, preparation, captures (standing on a point, working a control point, a stronghold only once its garrison is beaten at its own strength), holdings changing hands, victory and rewards paid once; then a war between companies: a watch tower built, fortified and besieged charge by charge, offline protection (nothing of an absent company can be taken), and a holding taken from its owners. The capitals and the Concord are never in play.

## Construction

There are five construction zones, all in the waste, fields or reach; none is in a capital. There are 11 blueprints across residential, commercial, industrial, infrastructure and defensive:

- dune shelter, upgradable to a sandstone house;
- warehouse (storage);
- trading post (business premises);
- field workshop (a fabricator);
- garage (garage and fuel flags);
- refinery (a refinery station);
- condenser station (water);
- watch tower (a fortification);
- outpost (a command post);
- scrap wall (a barrier).

Built rooms are indoors, so they are shelter. Structures decay faster in storms. Building needs a multitool (a hammer). Ownership, permissions, maintenance and taxation are the bundled construction, property and territory systems'.

## Maps and the web client (1.2.0)

The game uses the engine's maps ([MAPPING.md](../MAPPING.md)) and its web client ([WEB_CLIENT.md](../WEB_CLIENT.md)).

**The atlas** (`data/atlas.yml`, `lib/atlas.rb`) gives each of the 200 rooms its place. In every area each way is drawn straight in the direction it is named, so no map has to say that a room is not in its true place. They are for drawing only ([`map_sketch`](../MAPPING.md#coordinates-and-layout)): nothing in the world or in what is saved changes, worlds that already exist have them from the next start on, and a room to which a builder gives coordinates is drawn there.

**Marks.** Besides what the engine finds by itself (shops, banks, trainers, quests, stations, garages, lairs), maps show water, healers, storage and practice grounds. `map find water` lists the places with water a character knows, `travel water` goes to the nearest.

**Their own capital.** A newcomer's map has the whole of their capital, faintly until they have been there; its guides hand it out. That is the same knowledge `guide route` always gave directions from. Nothing else is told: the desert, the other cities, lairs and hidden places have to be found.

**Directions and travel.** `guide route <place>` gives the way as before, and the command that walks it (`travel ...`) where every room of it is on the character's map and nothing bars it. Travel makes ordinary moves and stops for a fight.

**The web client** (`lib/web.rb`) has the game's name, its words and the theme *Ashen*, in the colours of rust, sand and aether. Food, canteens, shelter kits and the heirloom offer their own commands in the inventory.

**Not used:** the engine's packs for water, air and space ([ENVIRONMENTS.md](../ENVIRONMENTS.md)). The game has its own survival (heat, thirst, aether, fumes: [Survival](#survival)), and two systems for the same would contradict each other.

## Things that happen by themselves (1.3.0)

The engine's [conditions](../CONDITIONS.md), [triggers](../TRIGGERS.md) and [timers](../TIMERS.md) at work, in `data/triggers.yml`: a small collection to play with and to copy from, with no Ruby in it. `trigger show ad_checkpoint`, `timer show ad_condensate` and `condition show ad_works_entry` show them in the game.

**The Sealed Works** (`data/works.yml`): five rooms under the Survey Station in the Aetherite Fields, where machines have gone on without anyone. An area of its own that every world gets at its next start; no room that was there is changed.

| What | How it is made |
|---|---|
| **The floor hatch** in the Survey Station opens for a works card *and* 10 in Hacking, *or* for anyone the Meridian Collective trusts (150). The card lies in the Abandoned Rigworks. The way down stays open for 90 seconds; going up is always possible | condition `ad_works_entry`, trigger `ad_hatch_opens` (`passage`), timer `ad_hatch_closes` |
| **Checkpoint Nine** lets the Collective's friends (50) pass, and whoever is on the rota | trigger `ad_checkpoint` on an exit, condition `ad_works_staff` |
| **The data terminal** puts anyone with 5 in Hacking, or who uses a hacking technique on it, on the rota for ten minutes. A wrong guess raises the alarm | triggers `ad_terminal_*`, passes |
| **The lockdown:** nobody passes, a security drone comes, and after two minutes it is over. Also when the server was down meanwhile | trigger and timer on a signal |
| **The condensers** fill a water cell every half hour, and keep three. What they made while the server was down is there, as far as the trough holds it | timer `ad_condensate`, `downtime catch_up` |
| **The frosted crate** holds one *moisture trap* for each character, once | trigger `ad_works_crate`, `limit 1 per actor` |
| **The moisture trap** is set down at home and switched on: a water cell an hour, until two are waiting | timer on a kind of thing |

**Alarms.** A watch tower that is attacked sounds its horn for the whole area, at most every three minutes (wind and weather don't count). A fight at the Redline Outpost sounds the siren of the Contested Reach.

Cells, trap and standing (5) are small next to what the game gives elsewhere: water for three, where the next well is a walk away.

## Starter settlements

*(1.0.7; `lib/settlements.rb`, `data/settlements.yml`)*

The starting locations are unchanged: Iron Dominion characters begin in Bastion Kharn's Muster Yard, Veiled Covenant characters in Hollowmere's Hall of Whispers, Meridian Collective characters on Meridian Spire's Grand Concourse.

Every new character is also given a **homestead** outside their capital, on a *homestead row* that leads off one of their civilization's two frontier trailheads:

| Civilization | Trailheads (row direction) |
|---|---|
| Iron Dominion | Caravan Way (west), Bone Flats (east) |
| Veiled Covenant | Windbreak Canyon (west), Mirage Oasis (south) |
| Meridian Collective | Glassfields (north), Sunscar Ridge (west) |

Each trailhead is on a road and near resources (salvage, deposits, water). The six rows are three separate frontiers.

**What a homestead is.** It is an ordinary construction structure, not an authored room. The 75 authored rooms are untouched (the request mentioned 200; the game has 75), and every settlement room has a structure id (`ad_wastes:s4_yard`, ...).
- **Yard:** a territory claim marker, a water condenser (`drink` and `fill` work there), a fabricator, and open ground in a zone that takes residential, industrial, commercial, defensive and infrastructure building.
- **Dug-out shelter**, down from the yard: indoors, with a cot, a lamp and a strongbox (a container; storage permission applies). A room with a bed: resting there recovers fastest.
- **Hatch** (1.0.33) over the way down: `cover`, `uncover` (or `close hatch`, `open hatch`), `lock hatch`. The construction system's own doors, so only those with entry can work it and only managers can lock it. Homesteads from before are furnished and get their hatch, open, once at the next start (`st["ad_furnished"]`). The furnishings are `data/homestead.yml`, seeded as the area `ad_dugout`.

**Rows.** A row is a chain of `ad_homestead_row` structures. Each row room has a homestead on either side and the next row room beyond. Rows are owned by the civilization (`gov:<civilization>`), so they never fall to abandonment. They are protected and open to everyone. Nothing else can be built on them.

**How it is granted.** The new character plans the homestead through `construction.plan!`, so every zone, site, geography and direction check applies. The pack then completes it as a script (`admin_complete!`), hands it to the character (`admin_owner!` to `c:<id>`) and protects it (`admin_protect!`). Grants alternate between the two trailheads, and a new row room is added whenever a row is full, so there is no capacity limit.

**Once only.**
- A character is granted one homestead, recorded in `char["ad"]`. Logging in again, a failed setup step, or losing the homestead never grants another.
- An account gets at most `max_per_account` (3). The count is of homesteads granted to the account, and deleting a character doesn't free its slot, so making and deleting characters gains nothing.
- Characters made before 1.0.7 get theirs at their next login, without being welcomed again.

**Ownership and territory.** The first time the owner stands in the yard, an `ad_homestead` territory (cost 0, contiguous, at most 12 rooms, inside the Ashen Waste) is founded in their name over the homestead's rooms. Rooms they add later (an upgrade's, an annex's) join it automatically, and `territory expand` claims more.

**Protection.** For `protection_days` (14), the structure can't be damaged, dismantled or abandoned, and the territory is protected from claims. A five-minute timer then lifts both, and from then on the homestead is defended like any other holding.

How the timer works (1.0.8, hardened in 1.0.9):
- **Recorded on the structure.** The introductory protection is `st["ad_intro"]`: its deadline, and for the structure and the territory whether this game applied it (`applied`), staff took it over (`admin`), or it ended (`ended`).
- **Found from persistent records, never from who is online.** The territory is looked up by its recorded id, and accepted only if it is an `ad_homestead` territory, held by the structure's owner, and actually containing the homestead's yard. Without a valid id, only a single territory that meets all three is taken (and its id recorded); another holding of the same owner, even of the same type, never is.
- **Staff protection is never lifted.**
  - Staff changing the structure's protection (`buildadmin protect`, which now publishes `construction_protection_changed`) or the territory's state takes it over for good.
  - A territory is released only if its last change to `protected` was this game's (its history names who). Staff's, or no record, is left alone and logged.
- **Offline owners:** protection ends on time whether the owner is online or not, and they are told once at their next login.
- **Earlier releases:** homesteads from 1.0.7 and 1.0.8 have no record. One is rebuilt from the deadline and the construction audit, and territories those releases left protected are reconciled by the same rules.

**Making it theirs.** Players use the ordinary commands (chapter 15 of the handbook prints them with the homestead's registry mark):
- `build rename <id> <name>`, `build name`, `build describe`;
- `build upgrade <id>` to a Homestead Hold (walls, a cistern room, more storage);
- `build plan homestead annex <direction>`;
- any blueprint the zone allows;
- `build lock`/`invite`/`repair`/`reinforce`.

**Respawn.** `respawn settlement` makes the character wake in their shelter after a defeat (it sets `char["home"]`, which the engine's respawn uses). `respawn capital` sets it back.

**Persistence.** Structures, rooms, owners, protection deadlines and territories are construction and territory state, saved by those systems. They survive restarts, copyover, pack reloads and content updates, which change blueprints, not structures.

## The Frontier Survival Handbook

Every character carries a bound, read-only book (`ad_catalog:frontier_handbook`, a notes-system written item of 15 pages). It is bound on acquire and can't be traded, dropped or destroyed.

| | Chapters |
|---|---|
| 1-4 | Getting Started and Basic Commands; Character Statistics; Proficiencies and Abilities; Combat and Equipment |
| 5-8 | Survival, Hydration and Environmental Hazards; Companions and Mounts; Heirlooms and Equipment Advancement; Resource Extraction and Crafting |
| 9-12 | Economy, Banking and Trading; Vehicles and Mechs; Property and Construction; Factions and Territorial Warfare |
| 13-15 | Parties and Cooperative Gameplay; Achievements and Character Progression; Directions to Your Settlement |

Chapters 1-14 are data (`data/handbook.yml`). A test checks that every command they quote exists.

(1.0.14) `handbook` and `read handbook` open on a contents page of four sections (First steps: 1-3 and 15; Staying alive: 4-7; Making a living: 8-11; The wider world: 12-14), not fifteen lines. `handbook <section>` lists a section's chapters, `handbook <chapter>` reads one with links back, to the contents and onward, and `handbook all` lists every chapter. Sections and chapters are links (`{send:...}`) where the client shows them, and plain words elsewhere. The sections are data (`sections` in `data/handbook.yml`); chapter numbers never change.

**Chapter 15 is written for its reader** each time the book is read (`read handbook 15`, `handbook 15`), at login, and when their homestead changes owner, rooms or blueprint. It gives:
- the settlement's name, region, owner, territory and protection;
- the way from the character's capital, found by a breadth-first search over the world's real exits at that moment (concealed exits are never given). If the road is cut, it says no way is known rather than guess;
- landmarks, facilities, the commands to customise and expand it, and how to set the respawn point.

If staff move a character's homestead (give them another), the record and the directions follow.

`handbook replace` (or logging in) restores a lost copy, never a second one (1.0.8):
- **A mislaid copy is recovered.** The search covers bags and other carried containers, strongboxes, vaults, vehicles, the ground: anywhere in the loaded world. The copy is returned to the character.
- **A lost copy is reissued.** A copy is only reissued when none is loaded. Each copy carries a serial recorded on the character, and a new copy gets a new serial.
- **An old copy is withdrawn.** A copy that was out of reach when a new one was issued (in unloaded storage) is superseded. It is withdrawn as soon as it moves or its owner logs in. `help ashen_homestead` and `help ashen_handbook` describe both.

## PvE, protection and progression

**Creatures.** There are 18 creatures in six statistic tiers, placed by danger:

- predators: jackals, glass scorpions, brood drones;
- scavengers and claim jumpers;
- rogue machines;
- mutants;
- rival patrols (Reavers);
- ancient guardians;
- elites: the reactor horror and the warden construct;
- regional bosses: the Brood Matriarch, the Hollow Colossus and the Reaver Warlord;
- a world boss: Ashmaw.

They have loot tables, and bosses carry the `boss` property that achievements read. There are 10 quests (three chains and a camp contract) and 5 dialogues.

**Protection:**

- Defeat respawns you at your civilization's home (`death_policy :player_defeat, respawn: :home`).
- A `combat_restriction` refuses PvP against a character under newcomer protection (6 hours after first login) or respawn protection (10 minutes after a defeat).
- Attacking another player gives up your own protection.
- PvP is otherwise the engine's rules: rooms and areas flagged `pvp` (the fields, the reach), or factions at war.

**Progression without levels:** skills, techniques, Legacy and heirloom growth, reputation, money, property, companions and achievements. Non-combat play earns Legacy and achievements like fighting does.

## Achievements

There are 13 records (kills, bosses, world bosses, places found by region, crafted, extracted, earned, businesses, companions, best companion level, structures, settlements, objectives). There are 22 achievements across exploration, combat, crafting, extraction, economy, companions and territory. They include a hidden one (the Heart Vault) and a unique world-first (the first to bring down Ashmaw). There are 13 cosmetic titles (they change a name, never a statistic) and 7 leaderboards, one of them monthly.

## Presentation and help

A theme, `ashen` (rust, sand and aether), and the help category *Ashen Dominion* with 11 topics:

- `ashen`;
- `ashen_creation`, `ashen_survival`, `ashen_progression`, `ashen_combat`, `ashen_equipment`;
- `ashen_companions`, `ashen_vehicles`, `ashen_commerce`, `ashen_construction`, `ashen_warfare`.

Commands: `origin`, `heirloom`, `survival`, `drink`, `fill`, `eat`, `shelter`, `handbook`, `respawn` and (1.0.9) `align`. All 200 rooms and every item have descriptions. The climates have their own sky descriptions and weather messages. There are no sprites. GMCP, MSDP, Telnet, WebSocket and the Studio work as they do for any pack. The Studio edits the generated areas and records like any other.

### 1.0.12: how progress looks

Progress shows on players and their companions through appearance effects that come from play (`lib/looks.rb`), laid out the engine's way ([EFFECTS.md](../EFFECTS.md#layout-1012)). Each civilization has its own colour: the Iron Dominion ember, the Veiled Covenant violet, the Meridian Collective azure. None of these looks changes a statistic.

| What | When | Shows |
|---|---|---|
| Heirloom Lineage | Lineage 4, then a legend at 12 | Iron oath-marks glow; Covenant heirlooms murmur and whisper; Meridian tallies light and hum with their history |
| Gems | set in an ascended weapon's socket (Ascension III opens one) | The ember garnet smoulders, the veil opal turns violet, the lattice sapphire's circuitry flickers |
| Evolved companions | once a companion evolves | Iron constructs glow at the seams; Covenant creatures trail violet motes; Meridian companions pulse along their lines |
| Mirage Step | the legendary passive | The air about its bearer wavers ("wavering like a mirage") |
| Ashmaw's Bane | the achievement (its reward flag `ad_ashmaw_bane`) | Unlocks the Glassfang mantle: `effects use glassfang mantle on me` |

The three gems (`data/items.yml`, `gems:`) are made from each civilization's own materials: the ember garnet at a forge, the veil opal at an aether infuser, the lattice sapphire at a fabricator. Each gives +2 to one statistic (strength, energy control, perception) while set. Achievements can now give flags as rewards as well as titles (`rewards: { flags: [...] }` in `data/achievements.yml`).

### 1.0.12: combat presentation

Fights read through the engine's combat presentation ([PRESENTATION.md](../PRESENTATION.md#combat-presentation)), in the game's own words (`data/combat_presentation.yml`, `lib/presentation.rb`, `lib/encounters.rb`):

- **Ability headers.** A proficiency's category names its abilities: TECHNIQUE (combat), AETHER ART (supernatural), TECH (technical), ABILITY (survival). Stances are DEFENSE, and an ability with a cooldown of 90 seconds or more is an ULTIMATE.
- **Signature abilities.** Riving Cut, Rampart Stance and Font of Life have their own lines ("You unleash a sweeping arc against Ashmaw.").
- **Build-ups.** Every technique (104, including the general abilities) and every companion's technique (28) has its own build-up, told under its heading to everyone who sees it: "◆ Oda — HUNDRED-HAND RUSH" is followed by "Oda's hands tense and begin to blur, gathering for something big.", and a bulwark hound "plants its forelegs and bares a jaw like a sprung trap."
- **Ranks.** Elites, regional bosses (REGIONAL BOSS) and world bosses are announced from their prototype's `ad_rank`.
- **Phases.** A boss's phase comes from its encounter as it runs: how many thresholds it has crossed, and what the last one did. Enrage is Enraged, adds are Reinforced, a heal is Resurgent, and the last threshold is the final phase. Its notes say what makes it stronger right now (night, a sandstorm). A phase is told with its words, its reinforcements and, in the cinematic mode, the banner again.
- **Telegraphs.** Ashmaw's Crushing Blow and Quake, the Dreadnought's Overload and Arc Discharge are telegraphed in the game's words ("Ashmaw burrows beneath the sand; the ground around it begins to collapse."), with the time they really take.
- **Ashmaw's own lines.** Ashmaw, the Starfall Dreadnought and the Colossus of the Shifting Sands have announcements and victory lines, and Ashmaw's bites and misses are narrated as its own.
- **Theme.** The `ashen` theme colours the combat roles in rust, sand and aether.

None of this changes an encounter: its abilities, phases, rewards and achievements are as they were. The world data is unchanged (no 1.0.12 expansion).

### 1.0.12: balance

Damage, cooldowns and resource costs were set from measured fights in the engine's own simulation, not estimated ([the report](../reports/1.0.12-combat-balance.txt) has the method and every figure). Numbers only: the formulas are unchanged; `data/balance.yml` holds the pack's numbers and `lib/balance.rb` applies them.

- **Auto-attacks are free.** Stamina is the techniques' budget and recovers between them. (Before, every auto-attack cost stamina, so it never recovered in a fight and most techniques cost more damage than they dealt.)
- **Weapons are within reach of each other.** A sword's auto-attacks are the reference; spears, sniper rifles and heavy guns are within 5%, rifles and pistols a little lower (they fight from range), bare hands and knuckle wraps 81%. Each firearm has a cadence of its own.
- **Close-combat specialists attack more often** with their own weapons, growing with the proficiency: up to +80% auto-attacks for unarmed combat (fists and wraps), +25% for swordsmanship, +20% for spearmanship. A Master of unarmed combat lands about 127 auto-attacks a minute against a Master swordsman's 69, and out-damages them.
- **Techniques add what their role and rank promise**, as a share of a sword's auto-attacks over a three-minute fight: single-target techniques 0.25 (Novice) and 0.35 (Adept); area techniques 0.15 and 0.22 on one target (more on groups). Energy techniques hit harder per use, because energy recovers slowly.
- **Utility techniques on one scale:** buffs, stances and debuffs by stat points times uptime (allies count 1.6x; control by the share of time a target is held); Adept worth about 5, Novice about 3.5, general abilities a step lower. Heals about 1.5 health a second for Novice, 2.2 for Adept.
- **Companions by role:** strikers deal 45% of a player's auto-attacks, scouts and trackers 35%, guardians 30%, healers and medics 18%; evolved forms about a fifth more (`companions` in `data/balance.yml`). Healers and medics now tend their owner (they had no effect before).
- **Elites and bosses** deal and take more (`creature_ranks`), so the promised group sizes still hold now that players keep their strength through a long fight. Ordinary creatures are unchanged.

Tests: `test/unit/test_ad_balance.rb`, `test/integration/test_ad_technique_balance.rb` (every damage technique in real fights) and `test/integration/test_ashen_dominion_balance.rb` (the encounter sizes).

### 1.0.42: the whole roster

Until now only the three hand-made techniques of each proficiency had been measured in fights. All 396 attacking techniques were, 18 to 42 fights of three minutes each, along with every weapon class.

- **Techniques of a kind and rank are worth about the same.** A weapon technique is a multiple of the weapon's own damage, so a dagger's, a thrown knife's or a pistol's did a third to a half of what a sword's or an art's did, and a Grandmaster's did anything from 24 to 137. Each technique far from its own kind is brought level (`worth` in `data/rounds.yml`); ultimates do 58 to 128. Nineteen synchronized techniques need a companion and were not measured.
- **Prices of a kind.** The first arts cost two to three times what the later schools' do, so Aether Bolt, ready every 4 seconds, could be paid for every 13. They cost 3 to 5 energy now. A few treatments cost next to nothing and cost a little more.
- **Every weapon proficiency is a specialist's.** Mastery made ordinary attacks quicker with swords, spears and fists only; with any other weapon it did nothing. Now it is up to +20% at Master for all of them (`specialists` in `data/balance.yml`). Daggers, polearms, hammers and energy weapons, never held against the rest, were far ahead in ordinary attacks and do less (`weapon_worth`).
- **Polearms are spear work:** they practised Spear Mastery and could use none of its techniques. Maces and batons take Blunt Weapons techniques.
- **Trade:** `side: sell` and `side: both` in `data/techniques.yml` raise what a sale brings (`sale`); six techniques about selling only made buying cheaper. All bonuses together stay under what a shop keeps, so nothing can be bought and sold back for a profit.
- **Treatment:** `cure: bleed` or `poison` puts an end to it (`ADTech.cure!`, `Combat::System#staunch`): Tourniquet, Cauterise, Combat Surgery, Stabilise, Purify, Purge Toxins. A wound stops bleeding and is still a wound.
- **Beginners of eighteen builds against each other**, 68 fights each, in starting gear: from about 35% won (Aether) to 70% (daggers, eased a little since), thirteen of them between 40% and 60%. (A build's share moves by 10 points or so with the fights' seeds.)
- **Suggested statistics** count what a proficiency's own blows grow with (`ADChargen.hits_with`).

Tests: `test/unit/test_ad_roster.rb`, `test/integration/test_ad_technique_balance.rb`.

### 1.0.31: exhaustion

When a player's stamina falls to 5% they are **exhausted** until it is back to 20%: techniques deal 80% of their damage and hit 90% as often, whatever they cost (a technique that costs only energy too). The one that spent the last of the stamina lands in full. Basic attacks, defences, fleeing and heals are untouched, and creatures and companions are not affected. The numbers are `exhaustion` in `data/balance.yml` (`{}` switches it off).

It is the combat state `exhausted`, so `score` and clients show it and automatic techniques can ask for it (`autotech condition <technique> self lacks exhausted`); `autotech reserve stamina 20%` avoids it. Before, running out of stamina stopped walking and nothing else.

Tests: `test/unit/test_ad_exhaustion.rb`.

### 1.0.39: aim, not muscle

What a pistol, a rifle, a sniper rifle or a bow does grows with Perception (weight 1.5), for ordinary shots and for techniques alike. The heavy gun and the scattergun grow with Strength like any other blow: someone has to hold them down. So do thrown weapons. Energy weapons grow with Ability Output, as before. It is the `stats:` of the weapon class (`lib/skills.rb`), so every weapon already in a world follows. Creatures have equal statistics and hit as before.

New characters with the spread the game suggests, in their starting gear, 40 fights for each pair:

| | 1.0.38 | 1.0.39 |
| --- | --- | --- |
| rifle, against sword, spear and heavy gun | 53% | 57% |
| bow, against sword and spear | 51% | 60% |

Tests: `test/unit/test_weapon_stats.rb`.

### 1.0.38: elemental auras

Whoever is clad in an element is dangerous to stand next to. Each foe trading blows with them hand to hand may be caught by it, once a round, whichever of the two strikes. Guns, bows and arts from a distance are safe, and so are allies.

- **From techniques**, for exactly as long as they last: Ice Armour, Heart of Winter, Ash Cloak, Avatar of Embers, Static Field, Living Storm, Aether Shell, Kinetic Shield and more. The chance is 16% and 2% more for each stage, more for a transformation.
- **From gear**: the frostbound heart, the meltdown core, the Phoenix and Voidforged pieces and others. Pieces add up, to 40% with everything.
- **From what a creature is made of**: the Frostbound Engine, the Storm Sovereign, the Slag Leviathan and seventeen more.

| Element | What it does to a foe |
| --- | --- |
| Cold | chilled: slower blows, harder to get away, techniques take a quarter longer to come back |
| Fire, poison | damage every 2 seconds |
| Lightning | jolted: slower to react, and what they are preparing may be lost |
| Acid | corroded: blows hurt them more |
| Aether | aether-sick: their techniques hit softer |
| Void | drained: weaker blows and arts |
| Mind, sand | they miss more |
| Force | off balance: slower blows and reactions |

Effects last 4 to 8 seconds, and the same aura can't catch the same foe again for 6 more. Being clad in the same element protects from it; cold and fire keep each other off; resistances lower the chance; poison does nothing to machines. `look` shows what someone is clad in and what has caught them, `affects` what is on you, `help auras` everything that has one.

Measured with an aura always on: a swordsman who wins 64% of fights against an equal wins 64 to 67% with ice or fire. It is an edge and never decides a fight by itself.

All of it is `data/auras.yml`, read by id, so it works in worlds that already exist. Tests: `test/unit/test_ad_auras.rb`.

### 1.0.32: statistics grow with use

Statistics used to be what character creation made them, for good. Now what practises a proficiency also builds the statistics it leans on: blades Strength and Reflexes, rifles Perception, hacking Intelligence, the aether arts Energy Control and Ability Output. Blows taken from creatures build Durability, those dodged or parried Reflexes. `growth` shows how far each has come.

- **How far.** At most +10 above where a statistic began. The first point takes 40 useful moments ("marks"), the second 80, the tenth 400: 2,200 in all.
- **How fast.** A statistic takes one mark in 20 seconds and 240 in a day, so the whole of it is nine or more days of long play, weeks of ordinary play.
- **What counts.** Whatever practises a proficiency, under practice's own rules: nothing for the same target over and over, allies, or your own other characters. Lessons, books and the start your origin gives build nothing.
- **Training grounds.** Practice targets build statistics half as fast and only the first +2.
- **Where it is.** The numbers are in `data/growth.yml`, the rules in `lib/growth.rb`. What has grown is the statistic's progression and is saved with the character; characters made before 1.0.32 begin at +0 and lose nothing.

**Practice by doing.** An ordinary attack didn't tell the skills what weapon it was made with, so the weapon proficiencies were practised by techniques at most, some (Axe Mastery, the guns, Archery) by nothing. They now see it. Swordsmanship, polearms, Unarmed Combat, Evasion, Battlefield Medicine and Mining had lost their direct practice in 1.0.13 and have it back: blows with the weapon, dodging, treating injuries, mining.

Tests: `test/unit/test_ad_growth.rb`.

### Rounds

*(1.0.36)* **Basic attacks go on every round**, beside whatever technique you prepare, use or recover from ([how](../COMBAT.md#basic-attacks-beside-techniques-1036)). How many depends on Speed and the weapon: a sword about 1.3 a round for a beginner, fists and pistols near that, a cannon one every other round. Techniques are typed by name or shortcut.

*(1.0.35)* The game fights in rounds of two seconds ([how rounds work](../COMBAT.md#rounds-1035)). `data/rounds.yml` says how many everything takes; `lib/rounds.rb` applies it.

| | Rounds |
| --- | --- |
| Ordinary attacks: fists, blades, spears, pistols, rifles, bows, shotguns | 1 |
| Heavy guns, sniper rifles, crossbows | 2 (one to bring to bear) |
| Hammers | 2 (one to recover) |
| Quick techniques, stances, enhancements | 2: prepared and used in one, one to recover |
| Stronger techniques (by cooldown and wind-up) | 3: one to prepare, one to use, one to recover; the strongest powers 4 |
| Healing: quick / strong | 2 / 3 |
| Transformations | 3 |
| Ultimates | 4 (2 to prepare); hard to interrupt |
| Reloading / fleeing | 2 / 1 |

**Balance.** Measured again for 1.0.36, with the same characters and seeds:

- Every weapon's basic attacks deal 85 to 105% of a sword's in a minute (bare hands 65 to 90%), and each hand-balanced technique adds what its rank promises (`test/integration/test_ad_technique_balance.rb`; `worth`, `weapon_worth` and `densities` in `data/rounds.yml`).
- Elites, regional and world bosses keep their party sizes (`test_ashen_dominion_balance.rb`). Surveyed: every regional boss falls to three and none to one, all six world bosses to six and none to three. Drill Champion Korva and the Reaver Warlord, both swordsmen in plate, lost some health: with nothing spent on defending they outlasted the parties they are meant for.
- Nine builds against each other, 216 fights, share won:

| | sword | spear | fists | pistol | rifle | sniper | heavy | fire | aether |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1.0.34 (no rounds) | 40% | 46% | 4% | 17% | 67% | 77% | 83% | 67% | 48% |
| 1.0.35 | 73% | 52% | 27% | 46% | 79% | 25% | 81% | 31% | 35% |
| 1.0.36 | 38% | 69% | 10% | 35% | 67% | 52% | 71% | 54% | 54% |

(Beginners' techniques, everything automatic, no companions.)

*(1.0.38)* **Fists.** Whoever has learned Unarmed Combat strikes faster from the start and gets through some armour, each blow a little lighter (`specialists` in `data/balance.yml`: `from`, `pierce`, `weight`). An untrained fist is as it was; someone picking it up blow by blow grows into it over the first 100 points. Share of fights won against the eight other builds (1.0.38: 192 fights each; 1.0.37: 64 to 80):

| Unarmed Combat | in starting gear | in plate, statistics 22 | Master, in plate |
| --- | --- | --- | --- |
| 1.0.37 | 29% | 5% | 39% |
| 1.0.38 | 56% | 55% | 64% |

*(1.0.38)* **Creatures' guns.** Thirteen creatures with guns had no rounds and punched. They shoot now, and never run out (`npc_ammo`). Their guns do part of what they would in a player's hands (`creature_guns`: pistols all of it, rifles about 70%, cannons 45%), which keeps patrols one prepared player's fight, elites and the Thornwall garrison a pair's, regional bosses three's. They are still harder than they were: a Reaver raider costs a prepared player about 40% of their health instead of 30%.

**Training.** Ten minutes against raiders teach as much as before rounds: swordsmanship +117 with blows alone and +159 with techniques (105 and 138 in 1.0.34). Three things that taught nothing do now: ordinary punches (and knuckle weapons) practise Unarmed Combat; a technique that only does harm (Aether Bolt, Ember Dart, Force Shove) practises its proficiency when it lands; a stance does when it is taken.

## Persistence, reload and copyover

Everything a character gains is ordinary engine state, saved by the engine:

- choices and setup progress in `char["ad"]`;
- statistics, skills, techniques and modifiers;
- items and their binding and advancement;
- Legacy, companions, reputation and money.

The pack keeps nothing in memory that matters: `lib/` modules are rebuilt from `data/` on every load. Survival modifiers are transient and recomputed on login. The tests cover a restart, a hot reboot (copyover) and `reload ashen_dominion`.

## Engine changes

Five defects found while building and testing the game (the fifth in 1.0.7). Each was fixed in the engine because the pack could not work correctly otherwise. Each has a test that fails with its fix reverted.

1. **Characters never got their starting statistics** (`rpg/library.rb`, `rpg/stat_block.rb`).
   - When any resource is given to NPCs by default (the bundled combat pack does this), the first read of a new character opened an empty block. `ensure_stats` then skipped the starting values, so `starting_stats` hooks were silently ignored.
   - `ensure_stats` now gives starting values to a character whose block has no base values of its own.
   - A character's own starting values no longer include profile-only statistics (a vehicle's) or skills, which a character never has.
2. **Vehicle dealers failed area validation** (`building/validator.rb`).
   - docs/VEHICLES.md documents dealers as shops whose `sells` lists vehicle prototypes, but the validator rejected any non-item.
   - It now accepts vehicle prototypes, and checks their `vehicle.price` for the "would be free" warning.
3. **Every login raised in the territory system** (`territory/integration.rb`). Arriving from nowhere (a login, a respawn) looked up `EMPTY` in the wrong module. The error was caught and logged, and the territory entered and left events of that arrival were lost.
4. **The time was asked before the calendars were read** (`environment.rb`). At boot, companions put away for offline owners move before the environment starts, and appearance effects ask the time of day on every move. `Environment#calendar` now reads the calendars when first asked.

5. **A protected territory couldn't grow** (`territory/claims.rb`, 1.0.7). `expand!` required a *held* state, which excludes `protected`, so a holder could never add a room to their own protected territory. Protection is meant to keep others out. `expand!` now also accepts a protected territory that has a holder; the authority, contiguity, size and cost checks are unchanged.

6. **An object deposit was always invalid** (`extraction/registry.rb`, `extraction/schema.rb`, 1.0.9). The prototype check of an item's `deposit` data reused the placed-deposit shape check, which demands a room or an area, while an object deposit may name neither. Every item deposit was dropped with a warning: the bundled `wilds:wreck` could never be salvaged, and `--check-content --strict` failed. The object case now skips only that one requirement.
7. **Staff protection changes had no event** (`construction/system.rb`, 1.0.9). `admin_protect!` now publishes `construction_protection_changed`, so the game can tell its own introductory protection from staff's.

Engine additions in 1.0.9, generic and documented in their own places:
- universe-isolated fallback journals ([HARDENING.md](../HARDENING.md));
- world expansions for existing worlds ([OPERATIONS.md](../OPERATIONS.md#upgrading));
- `Gear::System#seed_source`, controlled seeds for crafting, loot and advancement rolls in tests and simulations.

## Engine limitations

These were met while building the game. They are worked around in content where the docs allowed it; nothing in the engine was duplicated or bypassed.

- **Global `on` hooks get no ScriptAPI.** Timers, rules and actions are passed the api; pack event hooks are passed only the event. `ADHooks` (lib/core.rb) takes it from the character's session, or from the last timer or rule call (a one-second timer keeps it current). A first-class api argument for `on` hooks would remove this.
- **Temperature has no time of day.** `environment.temperature` combines base, season, weather and terrain. Burning days and freezing nights exist only in this game's survival calculation (`settings.survival.phase_temperature`), so other systems see the engine's temperature.
- **Weather temperature is a fixed table** for the built-in states. Custom states (heatwave, sandstorm, aetherstorm) get their offsets from this game's settings.
- **Custom practice rules can't filter on their own attributes.** The validator allows only the built-in `when` keys. Mech Piloting therefore filters mechs inside its `practice_event` block.
- **`configure_rpg_skill` replaces a skill's whole unlock list.** Changing the learning mode of two bundled Swordsmanship techniques meant repeating its eight unlocks.
- **Seed areas are copied once.** A release's additions reach an existing world through a world expansion (1.0.9); any other change after seeding needs the Studio.
- **Darkness hides what you fight.** Outdoors at night, without a light, creatures are only "someone" and can't be told apart or named; the game gives everyone a lantern rather than changing how the engine sees.

## Design decisions

- **No character experience or levels.** Progression is through skills, abilities, Legacy, reputation, equipment, companions and achievements.
- **Vehicle heirlooms are bound vehicle components,** not whole vehicles. Vehicles are registered property, not bindable items.
- **Firearms draw ammunition from your packs** rather than from magazines. The engine supports magazines (`capacity`, `reload`); this game keeps it simpler.
- **Newcomer protection is measured in real hours since the first login,** not hours played.
- **Each capital has one home for sale or rent (1.0.9),** and the Concord a lodging house. Most homes, shops, workshops and garages are still built in the waste.
- **Survival never kills.** It weakens.
- **The expansion adds; it never edits.** `world.yml` is the 1.0.6 world, unchanged, and `world_expansion.yml` only adds, so an existing world can be expanded safely and the manifest is an exact diff.
- **Homesteads are construction structures on rows, not authored rooms.** That keeps the authored rooms fixed, makes capacity unlimited, and gives ownership, upgrades, decay, permissions and persistence to the existing systems.
- **Homesteads are private by default.** Rows are public. Owners open their homesteads with `build invite`.
- **A homestead lost after its grant is not granted again** automatically. Staff can give one (`buildadmin owner`), and the handbook follows.

## Tests

(1.0.13)
- `test/unit/test_ad_synchronized.rb` (16): synchronized techniques with valid and invalid participants (learned only together; refused in words at no cost), unavailable companions, every behaviour mode and its choices, protective targeting, the stamina reserve and weather, no spam, every bonus and penalty named in words, `mastery synchronized`, companion cooldowns across a restart and a copyover, and a party fight against a world boss.
- `test/unit/test_ad_interactions.rb` (2): equipment sets, transformations, character passives and companion passives and boosts adding up under their own sources and coming off on their own; companion passives apart from a character's and capped.
- `test/unit/test_ad_companion_techniques.rb` (14) and `test/unit/test_ad_companion_paths.rb` (13): companion techniques, evolution paths and companion proficiencies.
- `test/unit/test_ad_companion_passives.rb` (13):
  - every companion's own innate and evolution passive; all ten kinds; curated trait pools; each a slot-free passive ability;
  - a new companion's innate passive and trait, with the character's own two passives untouched; the trait the same every time, across a restart;
  - the owner's gains while together and gone apart, never saved; several companions never adding up;
  - the owner's statistics never feeding the companion;
  - survival protection and resources; regeneration, and repair with its wait; spotting the hidden, then waiting;
  - the bond-50 and evolution passives;
  - migration at login, idempotent;
  - `passives` in words;
  - persistence across a restart.
- `test/unit/test_ad_combined.rb` (14):
  - about fifty, each needing two proficiencies, each a technique with a combat action, a name of its own and a build-up; the spec's eight examples; every category taking part, mostly across categories;
  - routes spread, quests always with research as another way;
  - the balance envelope, and resources from both;
  - both stages needed (a milestone comes by itself once both are reached);
  - trainers only for trainer and reputation routes, wherever either proficiency is taught; reputation through a foreign civilization;
  - a manual waiting until you are ready; equipment usable only with it, never learned;
  - a quest finished early teaching once ready, and research instead;
  - codices holding combinations;
  - `mastery` in words;
  - Inferno Blade in combat, burning and headed COMBINED ART;
  - combined transformations exclusive with the rest.
- `test/unit/test_ad_progression.rb` (25):
  - the roster: 58 proficiencies in seven categories; renamed ones keep their ids and old names; every proficiency trained somewhere;
  - twelve techniques each, split 3/2/2/2/2/1, every one a technique with a combat action and requirements; ids and names unique; variety within a stage; noncombat proficiencies mostly utility; damage within 1.0.12's balanced envelope, no one-shot ultimates;
  - Grandmaster reachable;
  - starters and milestones learned by themselves; trainers teach only trainer and reputation techniques;
  - reputation through a foreign civilization (requirements in names, not ids);
  - codices teach deterministically and wait when too early; data cores, from a stack; relic-site cores; research needs Expert, a workshop, drams and notes;
  - announcements in the game's words; former names in creation; existing characters keep techniques and skills across a restart;
  - damage over time refreshes and never stacks; capped healing over time; summon limit, expiry and logout; one transformation; timed protection and discounts.
  - the copyover preflight checks every pack in slices and still aborts on a broken one;
  - a reputation technique staying usable after standing falls; the attacker told of their burns; bosses' control immunity; per-entity state surviving garbage collection.
- `test/unit/test_skills.rb`: a technique's hint.
- `test/unit/test_ashen_dominion_world_upgrade.rb` (7): also a 1.0.12 world taking `1.0.13` alone.
- `test/integration/test_ashen_dominion_deployment.rb` (5): also a 1.0.12 universe upgraded through the supervisor.

(1.0.12)
- `test/unit/test_ad_equipment_sets.rb` (19): eighteen sets of four to six pieces with cumulative bonuses (the earlier three unchanged); requirements are statistics and proficiencies only, and another civilization's set works in full; mixing sets and Panoply; every full-set ability in combat (and only where its condition holds); an ascended set a quarter stronger; the complete set's appearance; merchants asking standing piece by piece; every acquisition route (merchant, quest, regional recipe for civilization sets; elites, regional and world bosses, crafting, campaign and exploration for universal ones) and loot that resolves; regional recipes refused elsewhere; relic surveys and their wait; `gearsets`, `inspect` and `sets` in words, never ids; the quests and merchants in the world. (Review) the banner reaching allies who wear no set; Rebirth and Foresight cooldowns surviving a real save, server restart and reload; Rebirth at exactly 1 health; Panoply counting set pieces only, the earlier sets' unchanged pieces included; Soul Tether healing by health actually lost; Riposte only after a full parry or dodge.
- `test/unit/test_ashen_dominion_world_upgrade.rb` (6): also a 1.0.11 world taking `1.0.12` alone, builders' edits and characters' things kept.
- `test/integration/test_ashen_dominion_deployment.rb` (4): also a 1.0.11 universe upgraded through the supervisor.

(1.0.10)
- `test/unit/test_ashen_dominion_campaign.rb` (7): the counts by area and kind, placement, every quest playable, branches, resets and hidden quests, the stack fix, abilities, phases, adds, spawn conditions, `study`, and support recognised at a regional boss's full strength.
- `test/unit/test_ashen_dominion_warfare.rb` (1): the whole war (above).
- `test/integration/test_ashen_dominion_balance.rb` (3): every elite and boss at natural difficulty.
- `test/integration/test_ashen_dominion_deployment.rb` (2): 1.0.8 and 1.0.9 universes upgraded through the supervisor.
- `test/unit/test_ashen_dominion_world_upgrade.rb` (5): offline upgrades from 1.0.8 and 1.0.9 (the worlds those releases seeded: `test/fixtures/ad_seeds/`), builders' edits kept.

(1.0.9)
- `test/unit/test_ashen_dominion_expansion.rb` (6 tests): every count promised; every NPC, creature, item, quest objective, deposit, machine, companion, vehicle, achievement and title placed or usable; the encounter tiers; the Prism Lock; the Concord's protection, bank, warehouse, trainer, boards and properties; a water pump; frontier companions; the lantern.
- `test/unit/test_ashen_dominion_world_upgrade.rb` (4 tests): a played 1.0.8 world (homestead, territory, money, kit, a builder's edit) expanded to 200 rooms with everything kept; preview changes nothing; twice adds nothing; conflicts refuse, or are skipped exactly; the command's verified backup and its restore; a new world with nothing pending.
- `test/integration/test_ashen_dominion_multiplayer.rb` (5 tests): see [Multiplayer and balance](#multiplayer-and-balance).
- `test_ashen_dominion.rb` now checks 200 rooms in nine areas, the original 75 kept, the new areas connected, the homestead rows' directions free and the Concord safe.
- Settlement protection hardening (1.0.9): only the homestead's own territory, verified by type, holder and the yard's membership, is released; staff protection is never lifted; territories earlier releases left protected are reconciled across a restart.

`test/unit/test_ashen_dominion_settlements.rb` (18 tests; 1.0.7-1.0.9) covers:
- allocation: each civilization's frontier, both trailheads, growing rows, once per character, the account cap, an existing character's first login;
- the structures: not authored rooms, fixtures, shelter, granted only, nothing built on rows, protection and its end;
- ownership: territory claimed on arrival, renaming, upgrading, annexing, respawn;
- protection ending for an offline owner, and a territory 1.0.7 left protected;
- the handbook recovered from a bag and a strongbox, a superseded copy withdrawn, one copy across a restart;
- the handbook: binding, 15 chapter titles, every quoted command real, replacement, chapter 15 directions walked step by step, after the road is cut, after a new road, after a move;
- persistence across a restart, a copyover and a pack reload.

The Telnet test also reads chapter 15, walks it to the yard and sets the respawn point, then checks both after a restart.

`test/unit/test_ashen_dominion.rb` has 26 tests (and `test/ashen_dominion_support.rb`). They boot all 25 packs, strict, on a copy of the content. They cover:

- the rooms, two-way exits and reachability, safety and danger by distance (havens apart);
- the generated files matching the data, and every shop, quest and trainer resolving;
- the creation steps, each civilization's setup, the starting abilities following statistics, and all 33 proficiencies being skills with abilities and trainers;
- (1.0.12) `test/unit/test_ad_creation.rb`: four distinct proficiencies from any civilization, two distinct passives from a pool of all four, the 50/35/15 rolls (two legendaries included), the fallback, every combination of four able to receive two, every pair of the 45 passives combining without duplicating or exceeding, legendaries that neither loop nor repeat, abilities that follow statistics (advanced ones never given), a kit with nothing twice, setup that is atomic and rolls once, persistence across restart, reconnection and copyover, the first-wake reveal, the update for older characters (off by default; once only; resumes), and the settings' checks;
- cross-civilization training;
- the passive distribution (300 rolls) and passives applied once, with idempotent setup;
- heirloom binding, and Lineage with Legacy and milestones;
- the 18 companions;
- water by place, weather and shelter; drinking, filling and eating; aether, protection and thresholds;
- abilities through combat, PvP protection and respawn, boss Legacy and Reaver standing;
- shops and a vehicle purchase, mining;
- territory and warfare, construction, achievements;
- persistence across a restart, a copyover and a pack reload.
