# Changelog

Each system has its own document in [docs/](docs/README.md), with its design, configuration, measured performance and tests.

## 1.0.0 — Stable release

The end of the road from 0.26.2: the systems tested together and as an attacker would (0.27), measured and fixed under load (0.28), made dependable to upgrade, back up and extend (0.29), and now frozen. Report: [docs/reports/1.0.0-stable.md](docs/reports/1.0.0-stable.md).

- **What 1.x keeps stable** ([docs/STABILITY.md](docs/STABILITY.md)), recorded in `test/fixtures/api.json` and read from the code by `YamiMUD::APISurface`:
  - the pack DSL (384 methods);
  - the script API (58) and the documented methods of `api.rpg` and the others (15);
  - the events packs subscribe to (278) and the GMCP packages clients read (47);
  - the settings (197), launcher options (11) and commands with their aliases (273);
  - data schema 10.

  `test/unit/test_public_api.rb` fails if anything recorded disappears or is renamed, or if anything new isn't recorded (`bin/gen-api-manifest`, `rake api:manifest`).
- **Deprecations are visible.** A deprecated setting still works and logs what replaces it (`Config::DEPRECATED`). The one so far is `security.first_account_owner`, now `dev_first_account_owner`.
- **The content guard kept Kernel's methods private.** Since 0.4 its restrictions were redefined with `define_method`, which made `system`, `spawn`, `fork`, `exec`, `abort`, `open` and the others public on every object. They are private again, as Ruby's own are, and still refused inside content. Found because the public-surface test lost `ScriptAPI#spawn` from its list in the full suite, once an earlier test had installed the guard.
- **Ready for Minitest 6.** The suite printed one Minitest 6 deprecation (`assert_equal` with a `nil` expected value); it is fixed. The test helper now fails such an assertion, as Minitest 6 will, and no other test reaches one.
- **Measured once more**, with every pack and 1,000 busy players on the 2-CPU host: 35% CPU, round trip p50 3.1 ms, p99 33 ms, no connections lost (0.28.0: 43%, 4.0 ms, 43 ms; within run-to-run variation).

### Fixed before the public release

Each fix has a regression test in `test/unit/test_release_fixes.rb`. Each test was checked by removing its fix and seeing it fail.

1. **Effect administration.** `effects staff` used its own ownership checks, which let a builder change items bound to a player that were lying on the ground. It now uses the shared staff rules (`StaffAccess`, `YamiMUD::Ownership`), like every other builder command: a player's companions, vehicles, bound items (anywhere), corpse and what those hold take `admin`. A builder may still change themselves and what they carry. Players' own changes ask one central question (`Ownership.owned_by?`), so another player's companion is never yours, whatever its props say.
2. **Vehicle spawning.** `vehicleadmin spawn` checked only the destination room. It now needs builder rights over the prototype's own area too, as `spawn` does, and refuses prototypes that aren't vehicles or mounts.
3. **Safe restores.** `--restore` copies the backup to a staging directory and checks it there; any error leaves everything unchanged. Only then are the directories swapped. A failure during the swap is rolled back. A restore killed part-way is finished or undone, from a journal, by the next `--restore` and by the next server start, before anything opens or creates the data directory. The data check now reports a document that isn't a JSON object as an error rather than crashing on it. `test_storage.rb`'s restore test used a bare `1` as a player file; it now uses a player object.
4. **Prompt perception.** `%{target}` now follows combat's perception rules (sight, distance, darkness, concealment, a vehicle's sensors): a name and condition only at full view, a shape when glimpsed, "someone" out of sight. Before, it named any opponent and gave their condition.
5. **Prompt conditions.** `%{target}` and `%{companion}` use the combat system's vital resource for each creature, mount, vehicle or mech (`combat.vital` or a pack's extension), not the first prompt resource.
6. **Help permissions.** A topic, a pack's or a Studio record can no longer lower an entry's permission: the stricter one stands, so a topic named after an admin command stays admin-only. The Studio's help index, categories and previews now show only what the signed-in role may read.

### Release hardening

Each fix has regression tests in `test/unit/test_release_hardening.rb` (and, for the offline tools, `test/integration/test_backups.rb`). Each test was checked by removing its fix and seeing it fail.

1. **Maintenance lock.** `data.maintenance.lock`, beside the data directory and outside the part a restore replaces. It is held by a restore from its first check to the swap, by the recovery of an interrupted restore, and by a server's start until the server holds its own data lock. Two restores can no longer run at once, and a server can't open or create the data directory while a restore changes it. A restore refuses while a server is running, checked under the same lock. The lock is re-entrant within one process and released when the process ends.
2. **Validation.**
   - The data check reports as an error any `null`, list, string or number where a player, account, area, world-state or `meta.json` document must be an object, and any area room that isn't an object. Before, `null` documents were silently skipped as if missing. A missing `meta.json` is still allowed.
   - Recovery trusts a restore journal only if it is exactly what a restore writes, with its paths this data directory's own siblings. Otherwise recovery and the server's start stop and touch nothing.
3. **Help records in the Studio.** The general record routes (`/api/records`, `/api/record`, create, set, delete) apply the effective help permissions to `help_topic` records, like the Presentation tab: a builder can't list, read or change a record for an admin command or an admin topic, whatever the record itself says.
4. **Offline tools.** `--fsck`, `--fsck --repair`, `--create-owner` and `--set-role` hold the maintenance lock until they exit. They are refused while a restore or a server's start holds it, and they finish or undo an interrupted restore before reading anything. Before, they took only the data directory's own lock, which a restore replaces.
5. **In-game record commands.** `reclist` and `recedit` (show, set, create, delete) apply the same help-record rule as the Studio, from one shared check (`Presentation::Help.record_readable?`). A builder can't list, read, change or delete a restricted help record in an area they build, nor create one for an admin command.

### Parties

A universal, optional party system ([docs/PARTIES.md](docs/PARTIES.md)), switched on by the new `parties` pack. It assumes no class, race, faction, currency or lore, and a game without it is unchanged.

- **Management:** create and disband; invite, accept, decline, with expiry, rate limits, a cooldown after a decline and a cap on waiting invitations; leave and kick; hand over leadership; assistant leaders; a configurable size (companions can count); public, invitation-only and private parties; recruitment listings and join requests; automatic succession when a leader leaves or stays away past a grace period. A party has its own id, never its leader's.
- **Members** show name, position, role, online or away, location (only as the policy and the member allow, never past an instance's edge), configured resources, fighting, level, equipment ranks, companions, mount, combat states and ready answer.
- **Roles** are content-defined labels (defender, damage dealer, support, healer, scout in the pack). They can be renamed, limited or disabled, and restrict and grant nothing.
- **Communication:** party chat (`pchat`), announcements, notifications, history with retention, ready checks, target and location marks. Chat respects range, planes, instances, blocking flags and pack rules, and codes are escaped so messages can't be spoofed.
- **Movement:** follow a member; the group moves when they do, each member through every rule of their own (locks, hazards, capacity, vetoes). Group retreat, gathering, boarding together.
- **Combat:** members are allies and can't attack each other unless the policy allows friendly fire (agreed duels go ahead). Assist, protect and party targets drive combat's own commands. Fight and fall notifications. No bonuses, no unlearned abilities.
- **Rewards:** a party's share of a defeat is split by individual contribution, equally, weighted, by level, or by a custom formula. Contributions are damage dealt, damage prevented, healing (credited through the new `by` on `resource_changed`), support and participation. Proximity, idle, disconnection, instance, healing and support caps and a level gap guard against AFK farming, artificial contribution and power-levelling. Defeats are shared once, with operation ids on every grant. Party reward types cover currency, statistic progress, resources, reputation, quest kills and custom rewards.
- **Loot:** free for all, round robin, need before greed (timers and automatic passes), master looter, individual (replacing the shared drops), by contribution, or custom. Items are reserved per member and delivered through every inventory rule, whole or not at all.
- **Companions** keep their owners and statistics; their contribution is their owner's, never a second share.
- **Instance interfaces** for a future dungeon system: claiming, entry eligibility, a roster that party membership never adds to, replacements, dungeon ready checks, shared objectives, checkpoints and re-entry, boss participation, completion rewards granted once.
- **Persistence:** temporary (survives hot reboots), persistent (survives restarts) or none. Saved state is repaired as it is read. Grace periods, expiry and one deadline timer (no polling).
- **Commands** `party` and `pchat` have configurable names and aliases; GMCP `Party.Info`, `Party.Members` and `Party.Invites` are change-only. The Studio has a Parties tab: definitions, a reward simulator, live parties and audited staff actions.
- **Combat extension hooks** `ally?`, `attack_restriction`, `reward_weights` and `distribute_loot` are open to any engine system.
- **Hardening pass:**
  - **Loot rolls survive restarts.** Pending rolls and their answers are saved with the parties and restored on a hot reboot (or a cold start of persistent parties) when their party and item are still in place. Otherwise they are dropped and the reservation released. A reservation pointing at a vanished roll, or a master looter's hold for a gone party, no longer blocks an item forever. Rolls whose items were taken while the system was off are dropped when it comes back.
  - **No fallback for rewards.** When a party finds no eligible member, combat now accepts the empty answer and pays nothing, instead of restoring its original recipients. Combat now tells the extension where the defeat happened, so a defeat with no killer whose victim is already gone can't slip past the distance and instance checks. The participation report is published even when no one is eligible.
  - **No scheduler spin.** A leader's grace deadline now counts only while someone online could take over. Before, with everyone away, an expired deadline was rescheduled every 0.05 seconds forever. The first member back takes the lead, a still-due deadline is checked at most once a second (logged), and abandoned-party expiry and `expire_seconds: 0` (indefinite) are tested.
  - **History respects who heard.** Every message and announcement records its recipients, and history shows a member only what reached them: never what was out of range, across an instance, said while deaf or offline, or said before they joined.
  - **One defeat, one quest credit.** Combat's quest kills and a party's `quest` reward share one operation per defeat, through `Quests#note_kill(..., op:)` and a new per-character `RewardLedger` (saved with the character, bounded). Reputation and custom rewards also have operation ids, so nothing is credited twice, even after a restart. Defeat operation keys include combat's per-boot prefix, and instance completion keys include the claim time.
  - **Fixed:** a `quest` reward with no `amount` was skipped; it now credits the kill.
  - **Fixed (found staging a boss fight with every pack):** a party's target mark outlived its target, showing as "someone". A beaten target is now unmarked.
- **Fixed (found staging an endgame boss fight):**
  - **Companions kept up only on foot.** A following companion stayed behind when its owner rode a mount or vehicle through an exit. It now follows the same way (`vehicle_moved`), with the same rules: doors, a staying companion stays, and nothing follows a passenger inside a vehicle's own rooms.
  - **Shots read "Your shoot grazes…".** A blow was named after its weapon profile. Ranged weapons now name what they loose, so you see "Dov's arrow", or "shot" when there's no ammunition. A profile may set its own `noun`. An attack with no weapon profile uses the action's name.
  - **Area attacks were anonymous in the room.** "The attack devastates…" was shown even to people watching the attacker. In the same room, an area attack is now told with its maker and name: "Grakk's earthshatter wounds your arms!". From another room it stays anonymous, as before.

  Regression tests are in `test_companions_world.rb` and `test_combat_ranged.rb`. Each was checked by removing its fix.
- **Mounted combat: regression coverage and fixes.**
  - **Directional and multi-target requests are checked whole.** `ready_combatant` and `preflight!` now take an action's full arguments: every target, a direction, a room, an item and its data. They check them on copies and pass them through untouched. Before, only the first target was checked, and a spell aimed in a direction with no one targeted was refused ("Attack whom?").
  - **Turn order holds after a hand-over.** A queued action now begins only on its actor's turn, including when a hand-over's hold ends mid-round. Before, it could begin off-turn.
  - **Refused hand-overs in rider and mount modes keep whoever was fighting.** Before, the mode's side was reported as fighting while the other one actually fought. The switch the mode asks for is retried with the rider's next order, including a plain `attack`.
  - **A cooldown that starts after a hand-over still holds for the new combatant.** This covers an action still being delivered when the fight changed hands, which starts its cooldown only when it completes.
  - Tests are in `test_mounted_regressions.rb` (7 tests). Each fix was checked by removing it.
- **Mounted combat: final hardening.**
  - **No bypasses.** A switch never buys time, a fresh cooldown, free costs or an extra turn:
    - the new combatant waits out the old one's recovery plus the switch itself (`mounted_switch_delay`, default 0.5 s, checked);
    - a blow already being delivered finishes rather than being cancelled;
    - cooldowns running on the old one hold for the new one for the rest of the engagement, without touching either entity's own record;
    - in turn-based fights a switch may only happen on the fighting one's turn, and uses it. A passive member's turn now passes at once instead of waiting out the turn timer.
  - **Checked first.** An automatic hand-over runs `Combat#preflight!` on the requested ability (state, cooldowns, statistics, requirements, weapons, reach, target and its restrictions, affordability). A failed request changes nothing and cancels nothing.
  - **Atomic.** `Combat#hand_over` checks everything before changing anything: grappling, the newcomer's state, whose turn it is, and the rules for every opponent. Refused switches keep who fights, targets, engagements, queued actions and the chosen mode. A refused hand-over when taking the reins leaves the one already fighting at it.
  - **Tests** are in `test_mounted_hardening.rb` (11 tests). They cover recovery, the switch delay, cooldowns across switches, failed spells (no energy, on cooldown, no target), grappling, an incapacitated rider, PvP with two opponents, turn-based fights, mounting a grappling horse, being thrown, being knocked out in the saddle, and each one's own statistics, resources and injuries. Each guarantee was checked by removing it.
- **Mounted combat modes.** This hardens the mounted combat added earlier in 1.0.0.
  - A rider picks `mounted auto|rider|mount`. The choice is kept on the character, and a mount's control policy can limit it with `mounted_modes` and set the default with `mounted_combat`. Both are checked in packs and in Studio records. The older `rider_weapons: false` still means mount only.
  - In **rider** mode the rider fights in person with their own weapons, martial arts, unarmed blows, spells and skills, no weapon needed.
  - In **mount** mode the mount fights.
  - In **auto** mode (the default) the choice is made when the fight starts and held for the whole engagement. Equipping, unequipping, breaking or repairing a weapon never switches who fights mid-fight. Asking for what only the other can do hands over: a spell or kick goes to the rider, a bite to the mount. An action may also name its side (`mounted:`).
  - **Hand-overs** (`Combat#hand_over`) happen on those requests, on mode changes, and when the reins are taken or let go mid-fight.
    - The old combatant's declared and queued actions are cancelled with their refund policy, and it stops attacking on its own.
    - The new combatant takes up its opponents and target at the same distance.
    - Hand-overs are refused while either is grappling, and when the newcomer can't fight.
  - **Unchanged:** cooldowns, resources, injuries and abilities stay each one's own. Rider and mount flee (on the mount's legs), disengage and close distance together.
  - **Hooks and events:** the new combat extension hooks are `ready_combatant`, `passive?`, `moves_with` and `carrier_of`, plus `Combat#ready_combatant`, `#passive?`, `#partners` and `#carrier`. The new event is `combat_combatant_switched`.
  - **Studio:** the control-policy summary shows the settings, and the live vehicle table shows who fights a ridden mount.
  - Machines and mechs are untouched.
  - Tests are in `test_mounted_combat.rb` (new) and the Studio vehicles integration test. Each part was checked by removing it.
- **Hardened blow naming:**
  - **Weapon profile `noun`** is now a checked field. It must be 1 to 40 letters, spaces, apostrophes or hyphens, with no markup. It is checked in packs' weapon classes, in Studio records and in item prototypes. The Studio's item preview shows what each profile is called in combat (`Gear.profile_noun`), and its weapon-class summary lists the nouns. The bundled weapons that shoot without ammunition name what they fire: beam, shot, cannon burst, shell, burst, laser bolt and stun bolt.
  - **Spells and creature attacks are never "shots".** Only a wielded weapon that shoots is named for its ammunition or "shot". A weaponless attack with a projectile, such as a firebolt or a spit, is named by its projectile type, and the action's range no longer counts.
  - **Same-room area attacks respect each reader's perception.** Each reader is told the maker and the attack only if they perceive the maker, whether they are the one hit or an onlooker. Appearance's rules decide: darkness, hiding, blindness, disguises and names not yet learned. Without appearance, combat's own hidden and invisible rule applies. Everyone else reads "The attack…".
  - **Tests** use the bundled content: the arena bow and arrows, the combat pack's firebolt and shockwave, the war mech's autocannon, the arena wolf, the wardrobe's iron mask, and packs adding a frost lance and a spit. They are in `test_combat_area_perception.rb` (new), `test_combat_ranged.rb`, `test_gear.rb`, `test_vehicles.rb` and the Studio gear integration test. Each part was checked by removing it.
- **Mounted combat.** A rider holding a weapon now fights from the saddle with their own attacks, skills, spells and stats. Before, every blow was the mount's bite. Empty-handed, the mount still fights for them. Fleeing carries both, and dismounting releases the mount. Machines are unchanged.
  - The combat extension hook is `fights_in_person?`, and `Combat#controlled` gives what a player controls.
  - A game can switch this off with `configure_control_policy :mount, rider_weapons: false`.
  - Getting off a vehicle now releases control by what is controlled, not by who fights.
  - Tests are in `test_vehicles.rb`. Each part was checked by removing it.

### Equipment ranks

An **armor rank** for everything worn that is not a weapon and a **weapon rank** for each weapon, built on the advancement and appearance systems ([docs/ADVANCEMENT.md](docs/ADVANCEMENT.md#equipment-ranks)).

- **Configurable in content:** `equipment_rank` (a Studio-editable global record): scoring factors (base, levels, tracks, tiers, quality, rarity, categories, materials, tags, sockets, item attributes, condition, a formula rule), slot weights, holders, 1–32 thresholds with names, colours, looks, appearance effects and optional modifiers, and an optional leaderboard. The new `ranks` pack is a complete example.
- **Armor adds up, weapons stand alone.** Armor is the weighted sum (or average) of counted pieces. Each weapon has its own score and rank, and the holder's weapon rank is their best weapon's.
- **Always current.** Ranks are computed in the equipment refresh, so equipping, removing, enhancing, ascending, socketing, damage and repair change them at once. A change publishes `equipment_rank_changed` and tells the holder, owner or rider.
- **Cosmetic by default.** Ranks add no statistic, restrict nothing and leave sets and resonance alone. `gear_policy rank_bonuses: true` applies a rank's `mods`, and `ranks: false` turns ranks off.
- **Characters, companions and mounts**, each ranked on what it wears.
- **Shown everywhere:** `equipment`, `stats`, `inspect`, `companion status`, a mount's status, the new `ranks` command (yours, a companion's or mount's, `ranks top`), descriptions (each rank's look and effects, only where the counted items can be seen), the detailed sheet, and `Char.Equipment` `ranks`.
- **Appearance:** a rank's effects are the holder's entity effects. The new `equipment_rank` wearer condition lets any effect ask for a rank.
- **Studio:** Equipment → Ranks shows the formulas, thresholds and effects, and has a calculator for items or a live entity against live or draft definitions (`POST /api/gear/preview/ranks`).
- **Fixed on the way:**
  - a mount is now recognised as one, not counted as an NPC, by the rank holder rules;
  - equipment modifiers with the `rank:` source are removed when the rank falls.
- **Review and hardening:**
  - **Turning ranks off works everywhere.** `gear_policy ranks: false` removes ranks from every player-facing path: commands, `inspect`, status screens, descriptions, the sheet, rank effects, the `equipment_rank` condition and GMCP. This holds even for holders not yet recomputed. Turning ranks off or back on tells no one their rank fell or rose. The leaderboard is kept.
  - **What others see.** Observers judge ranks only by what they can see: covered and concealed pieces count for nothing, so armor under a coat can read as a lower rank. A new effect visibility, `equipment`, is for marks borne by the gear, shown only while the visible gear reaches the rank. `projected` stays for intended auras that show past cloaks. The `ranks` pack uses equipment marks, with projected auras for its mythic ranks.
  - **Poor light hides what full light hides.** At vague perception an effect shows its `vague` text only if full sight would show it. Before, an effect on a covered or concealed item, or a rank mark whose gear was out of sight, could appear in the dark. Opaque glows and projected auras are unchanged.
  - **Averaged tracks can't be gamed by concealment.** A hidden piece counts as zero, not as absent, so hiding weak pieces can't make an `aggregate: :average` rank look higher than it is.
  - **One rounding rule.** Item scores, what each piece adds, totals, weapons, inspection, GMCP, the leaderboard and the Studio follow one rule, set by `gear_policy rank_precision` (default 1 decimal). Ranks are decided on the number shown. The Studio preview now uses the game's own summary.

### Interface: readability, organization and consistency

How the game is shown, made consistent and adjustable, with no change to what happens in it. Report: [docs/reports/1.0.0-interface.md](docs/reports/1.0.0-interface.md); design: [docs/PRESENTATION.md](docs/PRESENTATION.md), [docs/HELP.md](docs/HELP.md).

- **One formatter.** `engine.presentation.format_for(viewer)` lays out every screen: headers, tables, lists, key-value pairs, bars, dividers, messages, wrapping and pages. Widths are measured without colour tags, and output follows each viewer's theme, width, character set and screen reader. `Views.table` is now this table, so columns no longer shift around coloured text. Help, `commands`, inventory, equipment, statistics, resources, recipes, shops, quests, companions, vehicle status and combat status use it.
- **Themes.** 22 semantic roles; `default`, `muted`, `high_contrast` and `plain`; more from packs (`presentation_theme`) and the Studio.
- **Preferences** (`prefs`, `theme`): theme, width, detail, prompt, combat messages, ASCII or Unicode, paging (`more`), screen reader, autolook and brief rooms. They are kept in the character's settings (no schema change), with server defaults in `presentation.*`.
- **Prompts** (`prompt`): `classic` (the old prompt, still the default), `minimal`, `standard`, `detailed`, `off`, or a template of 15 tokens with sections that show only when they apply. Resources come from the game's own definitions.
- **Combat messages** are told to the attacker, the defender and onlookers as before, with the same perception. Each reader now gets them in their own colours, in `compact`, `standard` or `detailed` form, with companions' attacks told apart. The wording lives in message templates that packs (`message_template`) and the Studio can change.
- **Companions and mounts in combat.** Owners and riders hear their companion's or living mount's fight by name, injuries and bleeding included, in their own colours and with the amounts. A machine's pilot still hears "you". The prompt follows the fight of the mount you ride. Found by watching live fights.
- **Detailed look.** `prefs detail detailed` lays out a person you look at: description, one coloured line per effect you perceive, equipment by slot in the colour of its strongest effect. The prose view is unchanged.
- **Help.**
  - 16 categories.
  - Command entries are generated from the commands' metadata; topics come from the engine, packs and the Studio.
  - Entries have titles, aliases, syntax, arguments, requirements, examples, related entries and permissions.
  - Search is ranked; also new: `help newplayer`, `help topics`, `help command <name>`, and `help_category` for packs.
- **Studio: Presentation tab.**
  - Help files and categories, with previews.
  - A theme editor with a live sample screen; message templates; a prompt designer; an output preview.
  - Previews are rendered by the server in any width, character set and screen-reader mode.
- **Documentation reorganized:**
  - five guides: player, builder, content packs, engine, server administration;
  - generated API and configuration references, and an A-Z index of every section;
  - tests keep them current.
- **Public surface:** 3 DSL methods, 4 commands and 10 settings added (recorded in `test/fixtures/api.json`); nothing removed.
- **Results:** 1,232 runs (157 more than before these sections: 18 for equipment ranks, 43 for parties, 43 for the boss-fight fixes, mounted combat, its modes, hardening and regressions, and blow naming), 0 failures and no deprecation warnings on both reactors (1,090,332 assertions on epoll, 1,094,131 on select). One select run failed in `test_vehicle_crash.rb`: a construction finishing after a hot reboot printed between the vehicle list and the prompt the test waited for. The test now allows such news there; it passed alone and in the next full run.

## 0.29.0 — Documentation, deployment and developer experience

The third step to 1.0: upgrades, backups and content checking an operator and a builder can rely on, and documentation that tests keep true. Report: [docs/reports/0.29.0-deployment.md](docs/reports/0.29.0-deployment.md).

- **Data schema 10.** Companion data (0.26.0) was written under schema 9, which 0.23.0–0.25.x also accept. Started on today's data, one of those would have dropped every companion's record at its next save. The bump stops them; nothing is rewritten.
- **Saved fields pinned to the schema.** `test/unit/test_save_format.rb` reads each kind of entity's saved fields from its `to_h` source. A new field fails it until the schema is bumped.
- **Upgrades tested on real older saves.** `test/fixtures/saves/0.27.0` was written by 0.27.0's own code: a player with coins, a wielded sword, a jeep she owns and a wolf pup. `test/integration/test_upgrades.rb` boots this engine on it and checks:
  - the migration runs, with a backup first;
  - she logs in with her old password, and everything she had is there;
  - the world, the ledger and `fsck` check out, and the data still loads after this engine's own save and a restart.
  - With companion data ignored on load, as a 0.25 engine would, it fails.
- **Backups:**
  - `--list-backups` shows each backup's schema, players, accounts, snapshot and size.
  - New `--check-backup NAME` checks a backup on a temporary copy.
  - `--restore` refuses a backup from a newer engine before changing anything (it used to move the data aside first), and says when a restored backup will be migrated.
  - `test/integration/test_backups.rb` drives the real launcher through a restore.
- **Runbook:** OPERATIONS.md now covers:
  - what is backed up, when, and why it is consistent;
  - off-site copies;
  - restoring step by step;
  - upgrading, and why there is no downgrade across a schema bump;
  - a table of every data schema.
- **`bin/yamimud --check-content [PACKS] [--strict]`** (and `rake content:check`) loads packs into a throwaway engine, with no ports and a temporary data directory. It reports:
  - load failures;
  - each system's definition problems;
  - the Studio validator's findings for every area and the geography;
  - world integrity, and missing behaviours.

  It exits 1 on errors, or on warnings with `--strict`. On the bundled packs it found the problems below, all fixed; they now check clean.
- **Room flags the systems read are known flags.** Combat's `pvp`, `arena` and safe flag, economy's `premises` and companions' crafting stations (`workshop`) were unknown to the validator. The room editor refused them, so builders couldn't make an arena, business premises or a workshop. Each system now declares the flags it reads.
- **`no_entry` works.** It was documented since 0.7.0 as a built-in room flag but did nothing. Now nobody walks into such a room (staff `goto` and the engine's own moves still can), and it is left out of "nothing leads to" warnings. The companions pack's holding rooms (`limbo`, `pens`) carry it.
- **Bundled content:**
  - `motorpool:alley` no longer shares the stable's coordinates on the map;
  - an area of prototypes alone, like the effects pack's, no longer warns that it has no rooms.
- **Documentation:**
  - 17 settings missing from `config/yamimud.yml` added, so it documents every setting as OPERATIONS.md says;
  - the launcher's new options are in OPERATIONS.md;
  - the README's version, test commands and links are current;
  - `bin/gen-command-docs` loads every bundled pack;
  - `test/unit/test_docs.rb` keeps all of this true.
- **Tests:** `test_migration_to_schema_9` no longer pins the current schema.
- **Results:** 1,069 runs, 0 failures on both reactors (1,092,131 and 1,088,483 assertions).

## 0.28.0 — Performance and stress testing

Measured with every content pack loaded for the first time since 0.9.0, then fixed what that showed. Report: [docs/reports/0.28.0-performance.md](docs/reports/0.28.0-performance.md); tables in [docs/CAPACITY.md](docs/CAPACITY.md#0280-the-whole-engine). Same 2-CPU host and workload, 0.27.1 → 0.28.0:

| Busy players, every pack | 0.27.1 | 0.28.0 |
|---|---|---|
| 1,000, plain telnet | 87% CPU, p50 190 ms, p99 1.4 s | 43% CPU, p50 4.0 ms, p99 43 ms |
| 500, GMCP clients | 256 of 500 disconnected while logging in | 28% CPU, p50 2.9 ms, p99 16 ms |
| 500 in one room, plain | p50 19 s | p50 6.3 ms |
| 250 in one room, GMCP | p95 2.7 s | p95 50 ms |
| A `look` in a room of 850 NPCs | 620 ms | 23 ms |

- **Movement stamina costs are soft changes.** Before, every step with a stamina cost made a durable commit with an fsync, and held the mover's output until it was done. The writer thread used 2.34 s of CPU in a 20 s window at 500 players; now essentially none. A crash loses at most one snapshot interval of walking stamina.
- **Perception uses the light memo.** It used to search every occupant's belongings for a light, once per occupant: O(n²) per look.
- **`Room.Occupants` is throttled per player.**
  - At most two lists per `appearance.occupants_interval` (0.5 s), so a single change still shows at once.
  - The interval grows past 20 occupants, and deferred lists go out 50 per loop iteration.
  - Before, every arrival rebuilt every watcher's list, and crowds of GMCP players overflowed their output buffers and were disconnected.
- **Machine resources are machines' only.** The vehicle pack's hull, fuel, battery, reactor energy, heat, shield and oxygen now say `players false`. Every player had them, in `resources` and in every vitals update and prompt.
- **Nothing is built for a client that won't take it.**
  - `Session#gmcp?(package)` checks first, and `Session.wants_gmcp?` does the same for any session-like object.
  - `Session#gmcp` now checks before resolving the payload.
  - Applies to occupant lists, appearance, looks, vitals and `Room.Info`.
- **An entity's effects are rebuilt on a move only if the last build read the room**, as items' already were.
- **Smaller fixes:**
  - command lookup uses an index per role (it scanned 265 commands);
  - configuration keys are split once;
  - the resource restriction check evaluates only thresholds that restrict the activity;
  - a unit of work compares an area-change counter instead of walking every area;
  - an occupant entry works out perception and recognition once.
- **Shutdown no longer waits for a builder's combat simulation.** Simulation workers inherited the engine's signal handlers, which only queue a signal for a game loop the worker doesn't run, so a busy worker ignored TERM and shutdown (and copyover) waited with no limit.
  - Workers now restore default signal handling.
  - Stopping one waits 2 s, then kills it.
  - A worker whose pipe closes exits quietly instead of printing a backtrace.
  - Found when the Studio fuzz failed 1 run in 4 on the select reactor. `test_shutdown_does_not_wait_for_a_long_simulation` reproduces it with the launcher's handlers in place: with 0.27.1's worker the run did not finish within 600 s; now it stops in well under 5 s.
- **Benchmarks:**
  - `bench/load.rb` gains `--full` (every pack), `--gmcp` (clients accept GMCP) and `--timing FILE` (CPU per command, event handler, scheduled task and thread, from `bench/handler_timing.rb`);
  - its report shows data and journal size and the worst slow iteration;
  - `YAMIMUD_SAMPLE_TOP` sets the sampler's depth.
- **Tests:**
  - `rake test:parallel` runs the suite over one process per CPU: 316 s instead of about 580 s on 2 CPUs;
  - `rake test:timings` refreshes `test/timings.json`.
- **Results:** 1,053 runs, 0 failures on both reactors (1,085,555 and 1,088,752 assertions).

## 0.27.1 — Ownership review fixes

Four reported issues, all about builders reaching what belongs to players. Each was reproduced by a test that fails on 0.27.0: 5 tests in `test/integration/test_permission_audit.rb` (4 command tests and the Studio route table); all pass now. Report: [docs/reports/0.27.1-ownership-review.md](docs/reports/0.27.1-ownership-review.md).

- **One answer to "is this a player's?"** `YamiMUD::Ownership` (new) is used by both staff commands and the Studio. A thing is a player's if it is, or is held by:
  - a player character;
  - a companion a player owns or controls;
  - a vehicle a player owns, co-owns or rents;
  - an item bound to a character or an account;
  - a player's corpse.

  `claim` looks at a thing and what holds it; `stake` also looks inside it, for destruction.
- **`purge` never destroys a player's things.** Every target is checked before anything is destroyed, contents included, so a crate holding a player's bound item counts.
  - A named target that is a player's is refused, and nothing is purged.
  - `purge all` leaves players' things and says how many it left.
  - Admins may still purge anything. Purges are now audited.
- **Ownership-aware staff commands.** `StaffAccess.entity!` now uses `Ownership.claim`, so a player's companion and what it carries are admins' in `stat`, `mind`, `mech`, `combatadmin` and `vehicleadmin`.
  - The same gap was found and fixed in two commands outside the report: `gear <npc>` (it checked only the NPC's area) and `appearance for <npc>` (it had no area check for NPCs at all).
  - `vehicleadmin destroy` now also checks what is aboard.
- **Studio:** the NPC view, statistics, resources, equipment and resource-node routes use the same check (`live_entity!`). A player's companion is admins', even in an area its builder builds. Equipment changes on an NPC's item that is a player's are admins' too.
- **`combatadmin mode` checks everyone in the fight.** The mode belongs to the whole engagement, so the builder must be allowed to act on every participant. A fight with a player in it is admins'.
- **`spawn` checks where an NPC appears.** It now needs the destination room's area as well as the prototype's. Items still go to the builder's own inventory.
- **Tests:**
  - A 0.24 appearance test had a builder with no areas restyle an NPC: the gap above. It now checks the refusal, then the same change by a builder of the NPC's area.
  - The leak test treats appearance's light memo as a bounded cache. It is capped at 10,000 rooms and emptied when the hour or weather changes. It failed once (0 → 8 rooms) when the memo had just been emptied before the first measurement; the test then passed 3 times out of 3 run alone.
- **Results:** 1,052 runs, 0 failures on both reactors (1,088,157 and 1,091,562 assertions).

## 0.27.0 — Integration and security testing

The first step of the road to 1.0: the engine tested as a whole and as an attacker would test it. Each bug below was found by one of the new tests, reproduced by a test that fails without the fix, and fixed. Full report: [docs/reports/0.27.0-integration-security.md](docs/reports/0.27.0-integration-security.md).

- **New tests:**
  - a permission audit: every command and every Studio route as tables of who may use them;
  - a whole-engine randomized test: three telnet players, every system, invariants after every burst, and restarts compared before and after;
  - hostile input: telnet bytes, hostile TCP connections and fuzzed Studio payloads;
  - hostile content: 27 kinds of misbehaving content code through three entry points;
  - `test/unit/test_found_027.rb`, one small regression test per bug.
- **Staff commands follow the Studio's rules.** Builders' `stat`, `combatadmin`, `vehicleadmin`, `envcond`, `mind`, `mech` and the shop staff commands worked anywhere, players included. They now act only in areas their user builds (`Commands::Builtin::StaffAccess`). Players, what players carry and players' vehicles are admins'.
  - `companionadmin` is now admin-only.
  - `vehicleadmin` with no argument, `list` and `owner` are admin-only too.
- **Ambiguous aliases removed.** These words each named two commands:
  - `cadmin` is now only `combatadmin`; `companionadmin` is `compadmin`.
  - `lock` is the door command, not `lockon`.
  - `mech` is the mechanism command, not `vehicle`.
  - `hold` no longer opens `cargo`.
  - `storage` is the admin storage-status command, not `warehouse`.
- **Studio:**
  - Previewing a missing draft was an internal error; it is now a 404, checked for permission first.
  - Numeric fields sent as arrays or objects crashed routes; all 19 are now validated (400). A non-numeric string is now a 400 instead of being read as 0.
- **Combat:** a flee executing when its fighter left the world ran with no room and failed. Pending actions are now cancelled when a character is removed, and an action whose actor has no room is cancelled.
- **Content safeguards:**
  - Content raising a bare `Exception`, `Interrupt`, `SignalException`, `NoMemoryError` or `SecurityError` got past every boundary and stopped the server. `Guard.section` now contains these as `ContentFailure`.
  - `Signal.trap`, ending threads and raising in other threads are now refused inside content, like the other OS restrictions.
  - The measured cost to `Guard.section` is within noise.
- **Tests:** an economy test helper ignored the role it was given; it passes it through now.
- **Results:** 1,048 runs, 0 failures on both reactors (1,093,551 and 1,093,982 assertions).

## 0.26.2 — Companion review fixes, second round

Three more reported issues. Each was reproduced by a failing test first: 4 of the 6 new tests in `test/unit/test_companions_review.rb` failed on 0.26.1, and the other 2 guard behaviour that was already right.

- **Resurrection can't exceed ownership limits.** A dead companion that can be brought back is now counted as held: permanent death destroys the companion, so every dead one is recoverable. Before, it was left out of the count, so an owner at the limit could lose a companion, acquire another, then resurrect the first. Restoring (`companion restore`) now checks capacity before anything is paid or changed.
- **Legacy synchronizations are upgraded.** A running synchronization saved by 0.26.0 has no partner recorded. When it is restored, its owner is now recorded and the companion marked for saving, so damage sharing works for it as for new ones. Before, it gave its bonuses but shared no damage.
- **Release removes companion modifiers.** Releasing a companion now removes every companion modifier at once: passive abilities, mastery, milestones, evolutions, rebirth, ascension and augmentations. Synchronization modifiers already went in 0.26.1. Before, they stayed until the next restart, so a released NPC's statistics differed before and after one. If the unit fails, the guard's refresh puts them back.
- **Randomized test:** wolves now die and are resurrected during runs. Two new invariants are checked after every step: nobody holds more than the limit (dead companions included), and no NPC that isn't a companion keeps companion modifiers. With either fix undone, the matching invariant fails (seed 1 for release modifiers, seed 24 for resurrection).

## 0.26.1 — Companion review fixes

Six reported issues in the companion framework. Each was reproduced by a failing test first (`test/unit/test_companions_review.rb`, 18 tests; 14 of the 17 written against 0.26.0 failed on it, and the other 3 guard behaviour that was already right) and is now fixed. The randomized test gained the operations and invariants that cover them.

- **Fusion ingredients are distinct.** One companion named twice (`companion fuse golem golem confirm`) is refused before anything happens. Before, the same golem counted as two ingredients and its growth was inherited twice.
- **Synchronization ends with ownership.** The synchronization records the character it joined, and `end_sync!` is the one way it ends, on that character. It is called by release, transfer (before the owner changes), fusion, storage, dismissal, defeat, permanent loss, logout, and direct destruction of the entity (`entity_destroyed`).
  - Before, release, transfer and destruction left the old owner with the modifiers, the sense flags and the reference, and damage sharing followed the companion to its new owner.
  - Inside an economy unit that fails, the synchronization comes back with its effects and timer. Release and transfer also restart the companion's other timers when their unit fails.
- **Damage sharing conserves damage.** Sharing moved from an after-the-fact heal (`combat_damage_applied`) into combat's damage application, as a new combat extension hook, `share_damage`.
  - The companion's share is capped at the health it has left, and the owner takes the rest, in one resource transaction. Nothing is restored, so overkill can't become healing.
  - A companion brought to 0 is defeated by combat's own defeat check, which applies its recovery policy.
  - Only the character the synchronization joined, while they still own the companion, shares harm.
- **Temporary control commands, it does not own.** `require_owner!` guards every permanent change in the system and in the commands: equipment, abilities, evolution, devolution, rebirth, ascension, synchronization, training, renaming, storage, restoring, dismissing, trade, lending, release, fusion, augmentation and breeding. A borrower is told the companion isn't theirs. Modes, following, attacking, guarding, scouting, patrols and feeding stay open to them.
- **One capacity check on the final state.** `capacity_after(owner, gain:, lose:, change:)` replaces the per-operation checks. A limit is broken only when the final state is over it and worse than now. It is used by every acquisition, retrieval (no longer refused at the ownership limit for a companion already owned), evolution (the same companion, counted once in its new group), devolution (now checked), fusion (the sources' places freed, the result's group checked), breeding, offers and acceptance, recovery, login and calling back.
  - Found by the randomized test while making this change: a recovering companion was marked active before the check, so a second mount could join. It now waits until there is room.
- **Offers are revalidated.** `transfer_check!` runs when a companion is offered and again inside the unit when the offer is accepted. It checks that the giver still owns it, both players are in the world and in the same room, it can still change hands (not bound, summoned, fighting or untransferable), and the taker has room. A refused acceptance pays nothing.
- **Tests:** a 0.26.0 mount test depended on the vehicle system's unseeded cooperation roll; the companion test support now seeds it. The shared-damage test now uses combat's damage application instead of the removed event path.

## 0.26.0 — Companions, pets and summons

One data-driven framework (`Companions::System`, docs/COMPANIONS.md) for every kind of companion: pets, wild beasts, familiars, summons, spirits, undead, constructs, golems, robots, drones, mercenaries, recruited and rescued NPCs, and rideable companions. A companion is an ordinary world entity (an NPC, or an NPC with a vehicle spec) with companion data of its own. Its statistics, resources, equipment, combat, riding and looks are the existing systems'. No competing NPC, combat, equipment, resource, transformation, mount or appearance system is added. Without definitions the system is dormant.

- **Definitions:** 17 kinds, each a pack DSL method and a global record type:
  - categories (with capacity groups) and templates (with inheritance; not classes);
  - acquisition methods, personalities, growth profiles, care needs, bond profiles, abilities;
  - evolutions, rebirth and ascension, fusion and augmentation, breeding;
  - summons, synchronization, recovery policies, storage, and the policy.
  Validation covers shapes, references and inheritance loops. Hooks: `companion_growth_rule`, `companion_condition`.
- **Statistics:** the eight default statistics (no luck), the companion's own; fixed or rolled per template.
- **Acquisition** (13 methods), each one economy unit:
  - taming with trust over timed, interruptible attempts and bait;
  - capture with tools;
  - eggs that incubate and hatch exactly once;
  - buying from sellers; crafting and manufacture at stations;
  - recruiting, contracts with wages, rescue;
  - quests and staff grants; summoning; breeding.
- **Ownership:** `max_owned`; `max_active` per capacity group; companions that wait when there is no room; transfers with a price; temporary control (`companion lend`); binding; release; ownership history.
- **Care, personality, bond:**
  - optional needs that fall lazily (slower offline and when stabled) and cost obedience and bond when low; feeding and tending;
  - personalities (obedience, following, assisting, fighting style, favourite foods);
  - bond milestones that unlock abilities, modes, synchronization and declared modifiers. Bond is never turned into statistics by itself.
- **Progression:**
  - levels on a formula curve, and fixed or random growth with affinities and caps;
  - training with diminishing returns and limits;
  - abilities (active, passive, cooperative) in slots, learned by requirements or by themselves, active ones as existing combat actions; mastery by use.
- **Evolution:**
  - branching and reversible (prototype, name, layout, appearance template and statistics change; equipment the new body can't wear comes off);
  - rebirth with retained growth and a growth bonus; ascension tiers;
  - fusion and augmentation (transactional); breeding with cooldowns, generation limits, inheritance and mutation, live young or eggs.
- **Behaviour:**
  - modes: passive, defensive, aggressive, protective, support, autonomous, manual, guard, scout, patrol;
  - obedience with refusal cooldowns;
  - following through exits under the same rules as anyone (no passing closed doors);
  - scouting reports; patrols on one timer each.
- **Combat** through a combat extension:
  - player-against-player rules and safe rooms apply between owners;
  - nobody's companion turns on its own side;
  - rewards for a companion's share go to its owner once;
  - abilities add actions;
  - companions take their owner's side by mode on `combat_hostility`;
  - wild calls for help never recruit companions;
  - experience once per defeat.
  Combat gained the extension hooks `owner_of`, `reward_to`, `extra_actions` and `helps?`, and a companion's own combat behavior comes first.
- **Defeat and recovery:** incapacitate, retreat, injury, recall, dismiss, reconstruct, death (or permanent death) and terminate; restoration by NPCs, stations, items and costs.
- **Summoning:** costs, requirements, environment, duration, upkeep, limits, no recursion. Summons are ephemeral (never saved, so a restart can't duplicate them); familiars are called and dismissed by name.
- **Synchronization:** declared modifiers on owner and companion, senses as owner flags, shared harm, cooldowns. Everything is cleaned up on expiry, defeat, storage, dismissal, release and logout, and running ones are restored at boot.
- **Mounts** through the vehicle system's ownership while a template's `mount` condition holds. **Appearance** through flags, props, template `fx` and the summon and dismiss events.
- **Storage:** stables, kennels and workshops with categories, capacity, daily fees and slower care, used where the companion is (nothing teleports). Owners who log out have their companions stowed in a limbo room and back at login or reconnection.
- **Persistence:** companion data is saved with the entity (`"companion"`). The owner index, derived state and modifiers are rebuilt at boot, and pending timers are restarted once each. Ids are entity ids, and companions are never copied.
- **Transactions and events:** every operation that pays, consumes or creates is an economy unit (guarded data and base statistics, spawned entities destroyed, items and resources back). 22 `companion_*` events are published after commit.
- **GMCP:** `Companion.List`, `Status`, `Stats`, `Resources`, `Abilities`, `Equipment`, `Bond`, `Progression` and `Appearance`, to the owner only, coalesced, and only when changed.
- **Commands:**
  - `companions`;
  - `companion` with 46 subcommand words (a few are aliases), irreversible ones asking for `confirm`;
  - `tame` (shared with the vehicle commands), `capture`, `hatch`;
  - staff `companionadmin`.
- **Studio:** a Companions tab: designer; template preview (statistics by level, curve, evolution tree, abilities, bond, care, costs, recovery, slots, appearance); live list. Routes `GET /api/companions/defs`, `POST /api/companions/preview`, `GET /api/companions/live`.
- **Example content:** the `companions` pack and area (see docs/CONTENT_PACKS.md).
- **RPG:** `companion` is a built-in modifier source category.
- **Performance** (measured): 1,000 companions have 0 timers and add nothing to an idle world. A step with 2 followers costs 142 µs (25 µs alone). System start costs 16 ms with 1,000 companions and 198 ms with 5,000.

## 0.25.0 — Universal appearance effects

The equipment appearance effects framework now covers everything that can be described:

- characters and NPCs;
- companions, pets, familiars, summons and constructs;
- mounts;
- vehicles and mechs;
- objects.

It remains one framework, `Appearance::Effects` (docs/EFFECTS.md), now split into a file per responsibility. Each entity has its own effects, independent of its owner, rider or pilot. No pet, evolution or bonding system is added: those are an entity's own state, which conditions read.

- **Entity effects** (`scope: entity`; `wearer` still works). Roles: kind, vehicle category, role flags, pack `effect_role` hooks. Sources:
  - automatic definitions;
  - entity prototypes' appearance `effects`;
  - templates' (species') and transformations' new `fx`;
  - the entity's own added, switched-off, temporary, customized and hidden effects;
  - entity scores.
- **Conditions:** `role`, `template`, `trait`, `feature`, `status` (flags, combat and vehicle states), `powered`, `occupied`, `entity_prop` (a companion's stage or bond, a mount's evolution), `vital`, `motion`.
- **Entity scores:** `appearance_score` with `entities`, from props, resources, transformations, templates, roles, worn items' scores and resonance; thresholds turn on effects.
- **Attachment points** (`attach`, in order: relocation) from:
  - the combat anatomy (lost parts gone, disabled parts damaged);
  - body features and template attribute parts;
  - equipment and component slots.
  Missing, damaged and covered points each have a rule (`when_missing`, `when_damaged`, `when_covered`) and texts of their own. Nothing assumes a humanoid body.
- **Intensity** 1–10 from a score, track, level, prop or resource (`intensity_from`), or the player's choice. `stages` replace texts and colours as it rises.
- **States:** idle, moving, walking, running, the movement mode, flying, swimming, mounted, unmounted, powered, combat, injured, exhausted, summoned and dismissed. They limit when an effect shows (`states`, `not_states`) and choose its words (`state_text`). Only states that definitions name are worked out.
- **Movement and action lines:**
  - `move` phrases join arrival and departure lines per observer, for people, mounts and vehicles, rate-limited;
  - `actions`, `summon` and `dismiss` lines come from combat actions, vehicle modes, power and states, and the `entity_summoned` and `entity_dismissed` events a pet system can publish.
  Words only: no trail is left in the world.
- **Visibility:**
  - observer-specific effects (`visibility: observer` with `observers` conditions);
  - those fooled by a disguise don't see the disguised person's own effects;
  - effects on covered points follow coverage;
  - owners know their companions', mounts' and vehicles' hidden effects;
  - everything else follows the 0.24.1 resolver.
- **Ownership and customization:** owners (vehicle owners, `owner`, `companion_of`, `master` or `bonded_to` props, or a pack's `effect_owner` hook) can:
  - customize colours, style, text, intensity and place;
  - hide effects;
  - put cosmetics on their entities.
  Unlocks can be earned by conditions (`unlock.when`) by the entity that meets them.
- **Events:** every `equipment_effect_*` event is also published as `appearance_effect_*`, with `entity` and `source`; `combined_appearance_effect_changed` is new; entity score events. All are published after commit, as before.
- **GMCP:** `Char.Look` effects carry `intensity`, `part` and `on` (self or equipment); `effect_scores` goes to owners only.
- **Room listings:** vehicles, and riders with their mounts, show their own effects.
- **Commands:**
  - `effects self`;
  - `effects inspect` takes any target (all of it for owners, what you perceive otherwise);
  - customize, hide, show and use work on yourself and your entities, with `intensity` and `place`;
  - staff `apply`, `remove` and `test` work on entities.
- **Studio:** a Scene view and `POST /api/appearance/scene_preview` show several entities together, as described in the Scene entry in docs/STUDIO.md. The effects table lists the entity fields.
- **Example content:** crimson eyes, flaming hooves, drifting shadows, reactor conduits, a radiant halo, a spirit tether, frost steps and a shadow-wolf companion.
- **Persistence:** an entity's own state lives in its existing appearance data. No migration is needed.
- **Performance** (measured): one look at a busy room of 15 entities costs 1.4 ms (0.24 ms without effects); every description there, cached, 0.9 ms. Dependency signatures cover only what definitions read, and a refresh that changes nothing no longer rebuilds an entity's effects. Single-wearer figures: a cached description costs 49 µs, up from 37; an activation check 48 µs, up from 22.

## 0.24.1 — Equipment effects: stabilization

These are fixes for five issues found in a review of 0.24.0's equipment appearance effects. Each was reproduced by a test in `test/unit/test_effects_review.rb` before it was fixed. The report is `docs/reports/0.24.1-effects-fixes.md`.

- **Transformation conditions never matched.** The `transformation` condition compared the transformation *instance's* id (`id`) instead of the transformation's (`tf`), so no effect tied to a transformation ever turned on. It now reads the transformations in force (several at once, ended ones excluded even before their timer). The wearer cache key includes them, and an expiring transformation re-checks effects, so the deactivation is announced once. Instance ids are unchanged.
- **Ground items kept stale environmental effects.** The environment was part of an item's effect cache only when someone carried the item. An item on the ground or in an unowned container kept the effects of the light it was first seen in. The key now uses the room the item is actually in, wherever that is.
- **Item tags and item looks skipped the visibility rules.**
  - Listings and looks ignored senses, darkness, blindness, partial perception and category defaults. Owner-only and hidden effects showed on items nobody carried.
  - One resolver now decides for every path: room, inventory and equipment listings, item looks, character, mount and vehicle descriptions, combat lines, activation messages, `Char.Look` and `Char.Equipment`.
  - Effects that need a sense the owner lacks are no longer listed to the owner either, in `effects`, `effects inspect` or `Char.Equipment`.
  - Studio previews still hear sounds.
- **Stacks merged different cosmetic states.** An item's own appearance state is now part of its stack key, and items with live temporary effects never merge. Ordinary items stack as before. A split gives each part its own copy of the state. Customizing an item of a stack, or putting an unlocked cosmetic on one, now splits that one item off first (undone with a failed unit), so one fee or unlock decorates one item.
- **Temporary effects after a restart.**
  - Only the earliest end per entity got a timer, holders were not primed, timers were duplicated on every application, outlived their items and survived failed units.
  - Now each item or wearer has exactly one timer for its next end. It is set again after every change, cancelled when nothing is left or the entity is destroyed, and set only on commit inside a unit.
  - At startup and at login, holders are primed silently and ended entries are removed.
  - Each deactivation is announced once.
- **Event payloads.** Found by the new randomized test: when an item left its holder (merged into a stack, destroyed), its effect's deactivation was published with `item: nil`, as if it were a wearer effect. A deactivation could then be announced as the wearer's own. Activation and deactivation events now carry `item_id`. Items that leave are deactivated quietly.
- **Performance** (measured): a floor item's tag costs 16.2 µs, up from 10.7 µs (it now checks perception); a customized item's stack key 1.3 µs, up from 0.3 µs; plain stack keys are unchanged. Descriptions, refreshes and activation checks are unchanged within noise.

## 0.24.0 — Equipment appearance effects

A data-driven framework for the visible effects of equipment (docs/EFFECTS.md): flames along an ascended blade, a glow that shows through clothing, runes, an aura when equipment resonates, a mech's reactor glow and hum. It extends the appearance system: effects are appearance records, rendered by the same renderer and filtered by the same perception rules, and they read advancement, sets and resonance from the equipment system without recomputing them. Effects are cosmetic: none changes a statistic, damage, light or anything else that plays.

- **Definitions.** Three new record types (DSL, Studio, `configure_`/`remove_`):
  - `effect_category`: games define their own families;
  - `appearance_effect`: texts for every context, colour names with ANSI codes through a palette, conditions, priority, stacking, exclusive groups, replacements, suppression, temporary overrides, duration, visibility, senses, suppressibility, customization rules, styles, unlocks;
  - `appearance_score`: points from quality, rarity, levels, tiers, sockets, materials, tags, props and resonance, with thresholds that turn on effects.
  All of them are validated, including injection, control characters, unknown codes and nesting.
- **Sources and conditions.** Effects come from prototypes, from an item instance's own state (one sword's change never touches another), from automatic definitions, from score thresholds, and from temporary applications. Conditions cover:
  - the item: rarity, quality, category, tag, material, track levels and tiers, attributes, sockets, condition, durability, broken, props, flags, scores, worn, slot, prototype;
  - the wearer: sets, resonance, abilities, transformations, unlocks, other worn items;
  - the environment: light, weather, outdoors;
  - everything the equipment conditions read;
  - `all`, `any` and `not`, and trusted pack predicates (`effect_condition`).
- **Activation.** Effects turn on and off automatically, never per tick: on equipment refreshes, item changes, appearance changes, moves, environment events, timers and effect operations.
- **Who sees what.** Effects follow light, darkness, distance, blindness, invisibility, vehicle enclosure, senses and clothing coverage. Visibility is `exposed`, `transparent`, `opaque` (with a covered text), `senses`, `audible`, `projected` or `owner`. Text, room lines, listings, activation and combat messages, Studio previews and GMCP share one filter.
- **Text.** Effects appear in descriptions (two at most, then a summary line), examine (all of them), room lines, item looks, inventory, equipment and floor listings (brief tags), activation messages and rate-limited combat lines.
- **Display modes** per observer: full, simple, colour, text and off. Colour mode falls back to words for clients without colour, and every colour is also a word.
- **Mounts, vehicles and mechs.** A vehicle's components carry its effects, independent of its pilot, whose own effects follow the cockpit's enclosure.
- **Customization and unlocks.** Players can choose colours and styles and write their own text (sanitized and bounded), hide effects, and choose a display mode. Cosmetics are unlocked from NPC services, consumable items or advancement. Fees go through economy units.
- **Events**, published only after commit and never for rolled-back changes: `equipment_effect_activated`, `equipment_effect_deactivated`, `equipment_effect_applied`, `equipment_effect_removed`, `equipment_effect_unlocked`, `equipment_effect_customized`, `appearance_score_changed`, `appearance_threshold_reached`, `combined_equipment_effect_changed`.
- **GMCP.** `Char.Look` gains `effects` (only what the observer perceives, without ids). `Char.Equipment` gains each item's own `effects` and visible scores.
- **Commands.** `effects` (alias `cosmetics`): inspect, hide, show, toggle, mode, preview, customize, unlocked, use, remove, learn, buy; staff apply, remove, aura, unlock, test.
- **Studio.** An Equipment effects view in the Appearance tab:
  - definitions;
  - a one-effect previewer for every text in every mode;
  - a fully equipped previewer for NPCs, mounts, vehicles and mechs at chosen advancement levels, with combined effects, modes and GMCP.
  Routes: `POST /api/appearance/effect_preview`, and the appearance preview with `equipped` and item specs.
- **Persistence.** An item's own effect state and a character's unlocks, mode, hidden and temporary effects are saved in existing appearance data. Derived effects are never saved. No migration is needed.
- **Performance** (measured, `bench/effects_bench.rb`):
  - a cached description costs 35 µs, against 19 µs without effects;
  - an equipment refresh costs 105 µs, against 72 µs;
  - an item's cached effects cost 1.2 µs.
  Caches are per item and per wearer, and descriptions are cached per observer.
- **Example pack** `effects`.

### Fixed (review of 0.23.0)

Each was reproduced by a test before its fix (`test/unit/test_advancement_review.rb`):

- Two resources whose overflow converts into each other recursed until the stack overflowed. A conversion back into a resource already in the chain is now refused.
- A pack's `advancement_formula` that raised, or returned a non-finite number, broke every view of the item. It is now skipped, and logged once.
- Resonance and set changes made inside an economy unit that then failed were still announced. Both are now announced on commit, and never during a rollback (new `economy.rolling_back?`).
- Resource amounts are now checked: finite, positive, and at most 10^12.
- A player doing their own advancement work paid themselves a service fee. A service fee now goes to the NPC's shop, or nowhere.
- The scaling memo could serve one item's scaled view to another item with different state.
- An item's used capacity counted the levels of advancement tracks that don't use capacity, so a sword at refinement 14 could take no gem. Found while testing this release.

The Grammar placeholder pattern now allows digits (`{color2}`).

## 0.23.0 — Equipment advancement

A data-driven equipment advancement framework (docs/ADVANCEMENT.md). It extends the 0.13 enhancements rather than adding a competing system: an `enhancement` is an advancement track, levels stay in the item's own state, `enhance` stays the command, and statistic bonuses still flow through the equipment modifiers. Every name, tier, material, currency, resource, limit and formula is content.

- **Tracks.** Optional new enhancement fields:
  - tiers, inline or from a reusable `advancement_schema` (levels per tier, materials, costs, chance, scale, prerequisites, services, failure);
  - formulas (linear, exponential, stepped, table, or a pack's `advancement_formula`) for costs, quantities and chances;
  - progression resource costs, eligibility filters and prerequisites between tracks;
  - services, transfer rules and lifecycle rules.
  The most a track can go is now 1000 levels (was 100).
- **Equipment attribute scaling.** Protection, damage, durability, value, weight, capacity, shield, props and vehicle component data scale with levels:
  - flat additions, percentages that add up (never compound), multipliers, derived properties and item-conditional modifiers;
  - once per view, from base values, only on what the item already has unless a modifier says `create`;
  - never on character statistics.
- **Progression resources** (`advancement_resource`):
  - held by characters, NPCs and vehicles, stored in items and containers (`advancement.store`), granted by consumables (`advancement.grants`);
  - capacity with overflow (refuse, cap, lose, convert), conversions, optional experience conversion from an RPG resource, source restrictions;
  - salvage returns stored resources.
- **Services** (`advancement_service`): NPCs, stations, or qualified players by condition, with fees (to the NPC's shop, to another player, or out of the economy), materials, chance bonuses and level limits.
- **Transfer** of advancement between compatible items: fees, level and resource losses, a cap, source destruction, binding and ownership rules.
- **Resonance** (`resonance_category`):
  - points from worn items (levels, tiers, quality, rarity, category, material, tags, an item's own points, or a pack rule) times slot weights. A two-handed weapon counts both hands, and an item never counts twice;
  - thresholds (cumulative or highest), progressive steps, per-item bonuses, effects and unlocks, minimum items and requirements;
  - derived in the equipment refresh like set bonuses, never saved. Vehicles resonate with their own components.
- **Vehicles and mechs:** advancing components changes the vehicle's own properties and statistics, never the pilot's.
- **Lifecycle:** defined for damage, breaking (`on_break`), repair, other tracks, transformation and reforging (`g.transform_item`, `on_transform`), salvage (`salvage_refund`), sale, trade, drop, collateral, transfer and destruction. Advancement belongs to the item instance; different states never stack; an item holding resources never stacks or splits.
- **Transactions:** every advancement, transfer and resource operation is one economy unit:
  - materials are set aside (new public `economy.set_aside`) and destroyed only on commit;
  - money goes through the ledger; resources, item state and RPG costs are guarded;
  - nested units are savepoints;
  - events are published only after the outermost unit commits. New events: `equipment_advanced`, `advancement_failed`, `advancement_tier_reached`, `advancement_transferred`, `advancement_resource_stored`, `advancement_resource_consumed`, `resonance_changed`, `resonance_threshold_reached`.
- **Fixed** (found by the new randomized test): goods an open economy unit had set aside could be chosen again as materials inside a nested savepoint. When the savepoint failed, the outer unit spent one item less than its committed events said. Crafting's planner now never offers set-aside goods (regression test `test_goods_set_aside_are_not_chosen_again_inside_the_unit`, which fails without the fix).
- **Warnings:** two Ruby warnings under `RUBYOPT=-W2`, present since 0.22.0, are gone (an unused variable in `appearance/physical.rb`, a duplicate `attr_reader` in `economy/ledger.rb`). The full suite again runs without warnings.
- **Commands:**
  - `enhance inspect`, `requirements`, `preview`, `transfer ... [confirm]` and `at <provider>`;
  - `resonance [bonuses]`;
  - `advancement [resources | absorb | deposit | withdraw | convert | experience]`.
  Names and aliases come from `gear.advancement_commands`.
- **Studio:** the Equipment tab's **Advancement** and **Resonance** views (item before and after, costs per level, resonance of items worn together); the four new record types in Definitions with summaries; drafts, publishing, rollback, permissions and validation as for every global record.
- **Example pack** `advancement` with the `forgehall` area.
- **Persistence:** item state `"advr"`, balances in `craft_data["advr"]`; attribute scaling and resonance are derived. Data schema 9 (the migration rewrites nothing; the bump stops an older engine from dropping stored resources).
- **Tests:** 37 new runs in `test_advancement.rb` (26), `test_resonance.rb` (8), `test_advancement_fuzz.rb` (1, randomized) and `test/integration/test_advancement_studio.rb` (2).
  - The full suite: 860 runs, 0 failures, on both reactors.
  - The randomized test passed 100 of 100 seeds (300 steps) and 30 of 30 long runs (1,000 steps) after the fix above; before it, 1 of 20 long runs failed.
  - One existing test changed: `test_migration_to_schema_8` no longer pins the current schema.
- **Performance (measured):** a full refresh of 5 advanced worn items with resonance takes 112 µs (47 µs without advancement); a view rebuild with two scaling tracks 87 µs (45 µs plain; 230 µs the first time for given levels); an advancement 470–500 µs. Without the advancement pack nothing measurable changes against 0.22.2.

## 0.22.2 — Vehicles, sensors and combat follow perception

Two concerns raised after 0.22.1 were confirmed by failing tests, and the audit found four more of the same kind. Each is fixed and tested in `test/unit/test_appearance_visibility_vehicles.rb` (10 tests; all failed before the fixes). Report: [docs/reports/0.22.2-visibility.md](docs/reports/0.22.2-visibility.md).

- **Vehicles bypassed visibility (reported).**
  - Targeting and `all` matched a vehicle in a dark room or flagged hidden by name.
  - The room listing showed hidden vehicles, and showed a vehicle in dim light by its full name.
  - Now vehicles follow perception: unseen ones are neither listed nor targeted, and a shape is "a vehicle" (or its template's `unknown_noun`). You always see the vehicle you are aboard.
- **Combat target details under vague perception (reported).**
  - `Char.Combat`, `combat` status and `consider` gave a shape's condition; `consider` also gave its weapons and injuries.
  - The check ignored distance, so a target a room away counted as clearly seen.
  - Now condition shows only at full sight in the same room. A shape gets position (range band, rooms, direction), as ranged combat needs. Sensors holding a contact give position, not condition. Out of sight is "someone".
- **Sensors (found by the audit).**
  - The contact list showed strangers by their real name, and `lockon`/`gun` matched contacts by it.
  - Now contacts are labelled as the reader sees them ("a life sign" when unseen) and matched by what shows, with numbers (`2.life`). Vehicles keep their type names.
- **Real names elsewhere (found by the audit).**
  - `combat history` named everyone by real name.
  - The vehicle crew list did too, and an offline crew member appeared by character id.
  - `Char.Vehicle`'s `lock` gave the real name, and lock-on messages described a target a room away as if it stood next to you.

Results (measured):

- the full suite: 823 runs, 0 failures, on both reactors;
- a vehicle room listing: about 12 µs more per vehicle (6 vehicles: 15 µs → 85 µs);
- the sensors list: 134 µs → about 180 µs.

## 0.22.1 — Stabilisation: visibility, savepoints, trade rollback, the Studio's Appearance tab

All five reported issues were reproduced by tests before any change; each fix is shown by those tests. The work found more: player-facing replies that named people, and two savepoint coin bugs found by a new fuzz. Full report: [docs/reports/0.22.1-stabilization.md](docs/reports/0.22.1-stabilization.md).

**GMCP visibility and identity correlation (high, confirmed).**
- In dim light, `Char.Look` sent a shape's full short description ("a very tall, red-haired woman").
- References were the same for a person seen fully, as a shape, as a stranger and as someone known, so a client could connect what its player couldn't.
- Every GMCP field is now built at the observer's level of perception (no look at all for someone unperceived).
- References are stable only for people seen fully and recognised. Otherwise they are per sighting and per level of sight.
- A combat target gone from sight is sent as "someone", without condition or direction.
- The GMCP audit of combat, communication, vehicles, equipment and economy found no other field beyond what text shows.

**Targeting under partial visibility (medium, confirmed).**
- A shape in dim light could be targeted by a known name or by its hidden hair colour, and `all` included invisible people.
- Targeting now distinguishes full, vague and none: shapes match only their vague words, and `all`/`all.x`/`2.x` count only those perceived.
- Senses still target normally.
- **Found by the audit:** player-facing replies named the target by their real name, teaching it to anyone who targeted a stranger by their looks. Fixed in give, pay, trade, talk, hire, business sale, loans, combat attack/assist/consider/challenge, and vehicle fire, release and sensor locks.

**Nested savepoints and guarded records (high, confirmed).**
- Guards were tracked for the whole unit, so a nested unit guarding a record (or vehicle ownership, or appearance data) the outer unit had guarded took no copy. If it failed, its changes survived.
- Each savepoint now guards for itself, at any depth, and undo runs newest first, so an outer failure still restores the oldest copy.
- **Found by the new savepoint fuzz** (coins and change):
  - a failed savepoint's restored coins could merge into a stack the outer unit had set aside to spend (lost when it committed);
  - change split off coins made by the outer unit was destroyed on a nested failure (lost), or, once kept, outlived its source when the outer unit failed (created).
- Now stacks set aside by an open unit are never merge targets, and split change rejoins the coins it came from.

**Partial-stack trade rollback (high, confirmed).**
- A refused trade of part of a stack let the returned part merge into the giver's other items before its reservation was restored, so the open trade referenced a destroyed item.
- Now the part stays protected from merging the whole way back, and is reserved again on arrival (not before: a reserved item moving away cancels its trade).
- **Nested refund suppression (confirmed):** a refund made while an outer unit rolled back reset the event suppression, letting the rollback's item moves reach packs. The previous state is now restored.

**The Studio's Appearance tab (medium, confirmed).** The 0.22.0 changelog claimed it, but the front end had none. It is now in `public/studio/studio.js`:
- **Designer** for every appearance record type and the recognition policy, through drafts, publishing and rollback;
- **appearance editor** for NPC, mount, vehicle and mech prototypes and worn items (coverage and cosmetics), via the new prototype field `appearance`, checked when saved;
- **text preview** from a stranger's, an acquaintance's and a discerning acquaintance's points of view, with unsaved changes, layered clothing, disguises, transformations, lit, dim or dark light, and live or draft definitions, reporting validation problems.

The duplicate Economy tab is removed. Its first `viewEconomy` (the shop manager) had been shadowed by the second; it is now the Economy tab's Shops view.

**Tests.**
- New: `test_appearance_visibility.rb` (GMCP and targeting), `test_economy_savepoints.rb` (savepoints, coins, partial-stack trades, event suppression), `test_economy_savepoint_fuzz.rb` (randomized nested units with a record model and every invariant), and `test/integration/test_appearance_studio.rb`. The last runs the real `studio.js` under Node with a small fake DOM (`test/studio_harness.js`) against a real Studio server.
- **Results (measured):**
  - the full suite: 813 runs, 0 failures, on both reactors;
  - the savepoint fuzz: 0 of 100 seeds failed (before the coin fixes, 37 of 40);
  - the finance fuzz: 0 of 30;
  - the command fuzz: 0 of 15.
- **Performance (measured, against 0.22.0):**
  - a GMCP person reference costs 12.5 µs instead of 5 µs (it now checks perception);
  - a look payload 35 µs instead of 29 µs;
  - targeting, listings, name resolution and the economy bench are unchanged within noise.
- `bench/appearance_bench.rb` no longer crashes after printing.
- **Review fixes:**
  - a failed move back in a trade rollback no longer leaves the item unmergeable (tested);
  - two hand-built possessives now use `pn_s`;
  - Studio views that poll clear any previous poll first.

## 0.22.0 — Appearance and identity

A modular appearance and identity system ([docs/APPEARANCE.md](docs/APPEARANCE.md)), pack `appearance`. It is text only, genre-neutral, data-driven and dormant without the pack: without it, every entity is shown by its name, exactly as before.

**Appearance.**
- Attributes are definitions with types (choice, text, number with bands, marks, bool), sections, phrases, short-description ranks, body parts and edit rights (player, creation, staff, none). The pack defines the 19 requested attributes, plus a presentation attribute that picks the noun and pronouns, and attributes for beasts and vehicles.
- Templates inherit and carry defaults, options, ranges, required attributes, anatomical features, formats and data-only validation rules. They apply to species, NPCs, mounts, vehicles and transformations, and are not classes.
- Appearance never reads or changes statistics.

**Anatomy.** Body features (wings, tails, horns, claws, fangs, extra limbs, prosthetics, implants, organs) sit on the existing anatomy:
- missing parts come from combat's lost parts, and damaged ones from injuries;
- replaced, concealed and transformed parts come from features, coverage and transformations.

No second anatomy is kept.

**Descriptions.**
- Short, room, look and examine text is generated per observer.
- Modes: generated, custom or hybrid (authored text is hidden while a disguise hides who someone is).
- Grammar handles missing attributes, pronoun and verb agreement, merged phrases ("long silver hair worn in a braid"), no repetition, and a length limit cut at a sentence. The brief's example reads as written: "Varek is a tall, broad-shouldered man with silver hair and pale blue eyes. … A scar runs across his left cheek. He wears a weathered black coat over a reinforced leather vest. His right hand is replaced by a mechanical prosthetic."

**Clothing layers.**
- Items have a worn description, layer, coverage, transparency, visibility (visible, hidden, concealable), concealed attributes, open or closed state, material, colours, condition-dependent text, adjectives ("masked", "heavily armored") and a disguise.
- Everything else comes from the equipment system.
- Outer layers hide what they cover: a closed coat hides a vest and a sheathed dagger, a helmet hides hair and face, and armour over face and chest makes "a figure" (with "they").
- Hidden items never show in look, examine, inspect, listings or GMCP.

**Identity.**
- Internal id, actual name, presented persona and per-observer recognition are separate.
- Modes are `names` (traditional) and `introductions` (strangers shown by their looks).
- Commands: `introduce self [as <alias>] [to <someone>]`, `remember`, `forget`, `recognize`, `identities`.
- Records are kept per observer, by persona id, so renames don't break them.
- Text names people through person references, resolved for each reader as their output is written, in text and GMCP alike. Movement, speech, emotes, socials, combat narration, NPC routines, mounting, boarding and trade all use them.
- Targeting matches people by what the actor sees: a real name never learned matches nothing.
- Player input can't forge a reference.

**Disguises.**
- Worn disguises (masks, helmets, hoods, wigs) and applied ones (makeup, prosthetics, voice modulators, illusions, abilities, devices) have kits, requirements, attribute choices and expiry.
- Seeing through a disguise is by sense, by one passive check per observer from the game's own statistics, by `recognize` after a cooldown, or by watching it go on.
- A failed check reveals nothing.
- Introducing yourself masked teaches the mask's name.

**Transformations.** Layered overlays (vampirism, wolf shape, demonic taint, mutation, cybernetic conversion, polymorph) with priorities, conflict groups (replace, refuse, stack), expiry that survives restarts and full restoration. They grant senses and change recognition. Mechanical effects stay with their systems, through the events.

**Modifications.** Haircuts, dye, restyling, tattoos, piercings, scars, ageing, prosthetics, implants, glamours and corruption go through one path:
- they come from NPC services, items, quests, crafting, abilities, the environment or staff;
- each has requirements, sources, permissions, permanent or temporary duration, and validation;
- costs are charged in the same economy unit as the change.

**Visibility.** Darkness, dim light, weather and distance, blindness (a flag or a blinding combat state), invisibility, hiding (a flag or combat's hidden state, with a spot check), vehicle enclosure (open, windowed, tinted, sealed) and senses (darkvision, thermal, truesight, scent, sensors) are decided in one place, which every name, description, listing, target and client message asks.

**Visible conditions** come from combat (injuries, bleeding, disabled limbs, states), resources (health, stamina), the weather and flags, one per group.

**Mounts, vehicles, mechs.**
- They have separate profiles (chassis, colour scheme, paint, decals, insignia, markings; species, size, coat).
- Their components, weapons and damage come from their systems.
- Pilot and vehicle never share appearance.
- Occupants are seen as the enclosure and the observer's senses allow.

**Commands.** `appearance` (set, options, done, open/close, services, order, preview, and `for <someone> …` for staff, audited, builders for NPCs and admins for players), `describe`, `visible`, `introduce`, `remember`, `forget`, `recognize`, `identities`, `disguise`, `undisguise`. `look`, `examine` and `inspect` (which now also inspects people) render through the system, and `who` can hide names.

**Builders.** Eight record types in the Studio, an Appearance tab with a preview (a prototype or unsaved data, wearing chosen items, as a stranger and as an acquaintance see it), prototype `appearance` data for NPCs, vehicles and worn items, and pack hooks for validators, conditions and detection.

**Events.** `appearance_changed`, `description_changed`, `identity_introduced`, `identity_recognized`, `identity_forgotten`, `disguise_applied`, `disguise_removed`, `disguise_detected`, `transformation_applied`, `transformation_removed`, `body_feature_changed`, `equipment_visibility_changed`. Inside an economy unit, appearance data is restored if the unit fails, and the events wait for it (or are dropped).

**GMCP.** `Char.Appearance`, `Room.Occupants`, `Char.Look`, with opaque references per observer and persona. Existing messages naming people (`Comm.Channel.Text`, `Char.Combat`, `Char.Vehicle`, `Economy.Trade`) now carry person references, resolved per reader.

**Persistence.** `appearance` in character, NPC and vehicle files (format 1), and cosmetic item state in item properties. Older entities get template defaults and keep their descriptions; nothing is created by reading.

**Performance, measured** (`bench/appearance_bench.rb`, median of three runs, 20 people):

| Operation | First build | After optimisation |
|---|---|---|
| a name | 70 µs | 7–8 µs |
| a 20-person room listing | 2.2–2.5 ms | 0.33–0.38 ms |
| a message resolved for 50 readers | 3.4–3.7 ms | 0.59–0.63 ms |
| a line with no reference | – | 0.1 µs |

**Engine changes.**
- `Targeting` matches as the command's actor sees.
- `Session#write`, `Session#gmcp` and `Character#send_text` resolve person references, and `ANSI.clean_input` removes their characters.
- `Entity#pn`/`#pn_s`; `World#appearance`; prototype field `appearance`.
- Gear's `inspect` also inspects people.
- Combat, vehicle, economy and command messages use person references.

**Tests.** There are 3 new test files: 67 tests and 611 assertions. The full suite is 786 runs, 0 failures, on both reactors. The work found and fixed two regressions in existing code: `inspect` was briefly shadowed by a duplicate command (now merged), and one combat line wrongly gave a definition a person reference. See [docs/reports/0.22.0-appearance.md](docs/reports/0.22.0-appearance.md).

## 0.21.7 — Nested units are savepoints; partial stacks put back

Both reported findings were checked. Both were real, and the second was worse than reported.

**Partial-stack rollback (medium, confirmed).** Part of a stack split off inside a unit and given to someone already holding the same goods merged into their stack inside the unit. The rollback then found the part gone and skipped it. Measured before the fix: a failed unit that took 2 of 5 stored apples out of a warehouse left the player with 3 (1 + 2) and storage with 3, so the player kept 2 for free and the fee went back. Now a part split off in a unit (`vault.split`) joins no stack until the unit succeeds. After the fix: 1 held, 5 stored. Market sales, storing, trade offers and cancels split partial stacks too; they were probed and already rolled back correctly.

**Nested units (medium reported; high as measured).** A nested `atomic` joined the outer unit, so when an inner failure was rescued, nothing it had done was undone, and the outer unit committed the half-finished work. Its events also reached packs. Measured before the fix: a trade refused inside a larger unit had already paid Bram Cy's 100 crowns (90 after the fee), given Cy Bram's 3 apples, and told packs about the apple move, while reporting `:refused` with the trade still open. Now a nested unit is a savepoint in both the ledger and the economy unit. An inner failure puts back its own money, coins, records and goods, drops the events and messages it queued (putting things back is heard by no pack), and leaves the outer unit's work to stand or fall with it.

**Trades ended inside a unit.** The leftover return from 0.21.6 now covers a trade completed inside a larger unit that then fails, not only a cancelled one. Its money and holds go back, and its goods go back into their stacks rather than staying reserved for a trade that no longer exists.

**Cost (measured, 3 runs each).** A nested unit now copies the ledger's small per-currency counters and marks the unit's lists. An empty outer and nested pair went from 3.6-3.7 µs to 6.9-9.4 µs, so each nested unit costs about 3.5-5 µs more. A unit with no nesting is unchanged. Next to a payment (8k-17k per second, measured in stage 4), this is an estimated few per cent at most for units that nest.

**Tests.** There are 3 new regression tests (each fails on 0.21.6), for 719 runs on both reactors. The finance fuzz passed 30 more seeds (700-729).

## 0.21.6 — Trade rollback, legacy loans, release checks

The three reported findings were checked; all three were real, and the first was worse than reported. A fourth bug turned up in the fuzz.

**A refused trade could give items away (high, worse than reported).** Item moves inside the trade's unit were deferred for packs, but the trade put its items back by hand after the unit had failed, so packs heard items return that they never saw leave. Worse: a stackable item offered to someone holding the same kind merged into their stack inside the unit, and a refused trade then left it there. Measured before the fix: Bram 3 apples and Cy 2 became Bram 0, Cy 5. Now the putting back is the unit's own `on_rollback`, and stacks join only when the unit succeeds. A refused trade leaves Bram 3 and Cy 2, and packs hear nothing.

**Unsecured legacy loans took collateral (medium).** `bank pledge` accepted collateral for a loan migrated from 0.21.0 as unsecured, whose default branch never returned or seized it. Collateral is now refused for these loans, and their default also returns anything already pledged (a safety net for loans saved in between).

**Release didn't check the collateral was still held (medium).** A release now checks that the item exists and sits in that loan's escrow, that the money is in the loan's escrow, and that the vehicle still carries the loan's lien, before delivering anything.

**Trade money stuck after a failed unit (medium, found by the fuzz).** A trade cancelled inside an economy unit (an actor moved during one) refunded its escrow and ended. If the unit then failed, its rollback put the money back into an escrow whose trade no longer existed, until the owner logged in again. Now the refund is made again after a rollback, holds included.

**Tests.** There are 4 new regression tests (each fails without its fix), for 716 runs on both reactors. The finance fuzz now counts apples (conservation), has business owners trade their businesses, and pledges an offered business mid-trade so that trades are refused. 60 seeds were run with no failures. The fourth bug failed 3 of 40 seeds before its fix.

## 0.21.5 — Collateral management, loan migration, item events held for packs

The four outstanding items, checked and done.

**Loans saved by older versions** ([docs/ECONOMY.md](docs/ECONOMY.md#banks-run-by-players)). There was no migration, and two problems were confirmed:
- a 0.21.0 offer had no `secured`, so taking it raised an error;
- goods pledged under 0.21.1-0.21.2 were saved without their value, counted as nothing, so fully secured loans got margin calls and fell due after the grace period.

`businesses.json` now has format 2. Format 1 is brought up to date once at load:
- offers get today's collateral requirement;
- active unsecured loans stay unsecured (`legacy`) and default as they did;
- pledged goods are valued again;
- every loan gets a collateral basis.

`defaulted` loans can be repaid and forgiven again.

**Item events held for packs during transactions.** Escrow moves, coins and trades inside an economy unit published `transferred`, `entity_spawned`, `entity_destroying` and `entity_destroyed` at once, so a pack's hook heard moves that a failed unit then undid.
- Pack hooks are now `transactional` subscriptions. Inside a unit these events reach them only once it succeeds, in order (a coin made and merged away as the unit finishes is heard made, then gone), and not at all if it fails, including the moves that put things back.
- Engine subscribers (stacking, reservations) still hear them at once.
- `EventBus#subscribe(..., transactional:)` and `EventBus#hold`.

**Collateral after partial repayments.** A loan's collateral basis is `loan` (all of it until repaid, as before) or `outstanding` (in proportion to what is still owed). It comes from policy `business.collateral_basis` or the offer (`business lend ... basis outstanding`), and is fixed with the loan. Margin calls, the stripping line and releases use it.

**More collateral, and some back.**
- `bank pledge <loan> ...` adds collateral to an active loan and clears a margin call it answers.
- `bank release <loan> <thing | amount>` returns what isn't needed (refused below the requirement).
- `business release <loan> <thing | amount>` lets the bank give back anything, lifting liens.
- Events `economy_loan_pledged` and `economy_loan_released`.

**Tests**: 4 new:
- a margin call answered, then releases (refused below the line);
- bank releases;
- the outstanding and loan bases, and the policy default;
- a format-1 file rewritten as the old versions left it, then loaded, migrated, kept from false margin calls, the unsecured loan defaulting;
- pack hooks hearing item events only for units that succeed, in order.

The finance fuzz now also pledges more, releases (borrower and bank) and offers outstanding-basis loans: clean over 40 seeds, with 7 to 10 top-ups and 3 to 4 releases a run. The leak scenario pledges and releases every round. Full suite 712 runs, no failures, on both reactors.

## 0.21.4 — Economy audit: escrow, tolls, a finance fuzz

A second audit of the economy, aimed at what 0.21 added (player banks, secured loans, liens, tolls, the trade and rollback changes).

**Fixed**
- **Escrow could be emptied by its owner (serious).** Escrow accounts belong to whoever paid into them, and `bank transfer` only checked ownership. So a player could move out the money behind their own buy orders, bids, shipment fees, contract deposits or a loan's pledged money, leaving the order or pledge with nothing behind it. `bank transfer ... to <account>` could also push money into any account, someone's escrow or `sys:issuer` included. Players now act only on bank accounts: they can see escrow, purses, tills, treasuries and system accounts, but can't withdraw, transfer, share or close them, and transfers reach only bank accounts (or players).
- **Fleeing skipped tolls.** Moving through an exit in a fight (fleeing, pursuing) doesn't stop at the gate, so a toll was never charged. It is now charged on arrival. Whoever can't pay slips through, told so, and `economy_toll_evaded` lets a game react; a fight isn't blocked by a gate.
- A test was too strict: the escrow storeroom, created on first use inside a unit that then failed, was counted as left behind (it is made once and kept). The aborted-unit check in the services fuzz counts items.

**Tests**: 
- **A new randomized finance run** (`test_economy_finance_fuzz.rb`, 400 steps). It covers bank deposits and withdrawals, terms and interest; loans offered, taken with random pledges (goods, money, vehicles, businesses, duplicates), repaid (sometimes in the wrong currency), forgiven, falling due, margin calls and foreclosures; stripping attempts; trades with vehicles and businesses; standing sales; destroyed collateral and staff overrides; tolls walking and fleeing; closures; aborted units; time passing.
  - Every 10 steps it checks ledger, coins, escrow, liens, duplicates and every loan's pledge (active loans hold all of it, finished ones none), and ends with a restart that must reproduce the finances.
  - About 20 to 25 loans and 4 to 9 foreclosures a run. Clean over 65 seeds (and 16 more before it was tuned toward loans).
- Regression tests for the escrow and flee findings.
- The command fuzz now also tries escrow, purse, treasury and system account ids and transfers between them, and checks that buy orders stay fully held.
- The four older randomized runs over 25 more seeds each: clean (apart from the over-strict check above).
- Full suite 708 runs, no failures, on both reactors.

## 0.21.3 — Collateral review: fixes

All six findings of a review of 0.21.2 were confirmed and fixed, each with a test (`test/unit/test_economy_collateral_review.rb`).

**Fixed**
- **Duplicate collateral.** The same business, vehicle or item could be pledged several times in one loan and counted each time (a business worth 800 counted as 2,400). Each thing is now pledged once. Pledged money is checked as a total: two pledges of 6,000 from 10,000 carried used to pass one at a time.
- **Trades changed ownership outside their unit.** Vehicles and businesses changed hands after the money and items had moved and committed. A business pledged after being offered was refused at that point, so the buyer had paid and got nothing. Ownership now moves inside the trade's unit, so a late refusal moves nothing, money included. `trades.accept` also returned `:done` for a refused trade; it now returns `:refused`.
- **Stripping a pledged business.** Its owner could withdraw its money or unstock its goods after pledging it. Now:
  - a pledged business can't pay out (withdraw, dividend, unstock) what would take its loan's collateral below what it must be worth;
  - collateral is valued as it stands (vehicles and businesses now, escrowed goods and money as pledged);
  - a loan that falls short gets a margin call (`economy_loan_margin_call`) and falls due after `business.margin_grace` hours (24; `-1` only warns).
- **Repayment currency.** `bank repay` dropped the currency it parsed: `bank repay ln1 5 credits` on a crowns loan repaid 5 copper bits. A repayment in another currency is now refused.
- **Vehicle rollback.** A failed pledge or foreclosure restored a vehicle's owner and lien but not its history, and published vehicle events before the step succeeded. Units now guard a vehicle's ownership and history together (`economy.guard_vehicle`); vehicle events and ownership audit lines raised inside a unit wait for it, and are dropped if it fails.
- **Staff could clear a lien.** `clear_owner` deleted a pledged vehicle's ownership, lien included. Both `clear_owner` and `set_owner` now refuse a pledged vehicle without `force:`. The staff command needs an explicit `override` (`vehicleadmin owner <id> <player|none> override`), which is audited, written into the vehicle's history, and recorded on the loan as collateral lost.
- Rolled-back records are restored in place: nested records (a loan inside its bank) keep their identity instead of being replaced by copies that callers don't hold.

**Tests**: 6 new, one per finding (including a foreclosure made to fail part-way, after which the jeep's owner, lien and history are exactly as before and no owner change was announced). Full suite 705 runs, no failures, on both reactors.

## 0.21.2 — Vehicles and businesses as collateral

**New** ([docs/ECONOMY.md](docs/ECONOMY.md#banks-run-by-players))
- **A loan from a player bank can be secured by vehicles and businesses**, alongside goods and money: `bank borrow <loan> pledging vehicle jeep, business Bram's Goods, 3 gold`.
  - **A vehicle** is valued at what a dealer would give for it (price, dealer factor, condition); it must be wholly the borrower's and at the bank.
  - **A business** is valued at its money plus its appraised stock; it must be wholly the borrower's, and not the lending bank.
- **Liens.** Pledged vehicles and businesses stay with the borrower and keep working (driven, trading), but can't change hands. Refused while the lien stands:
  - vehicles: `transfer`, dealer sales, sharing, co-ownership, trade offers, any change of owner;
  - businesses: standing sales, `trade offer business`, `business transfer`, share changes, closing (including closing by itself).
  - Repaid or forgiven, the lien is lifted. Foreclosed, the vehicles and businesses pass to the bank's largest owner, with whatever the business holds.
- Pledging, lifting and seizing are part of the loan's settlement steps and are undone with them: a borrow refused inside its unit leaves no lien. The escrow audit reports a lien whose loan is over.
- Vehicle API: `lien`, `set_lien`, `lift_lien`, `trade_in_value`; `set_owner(..., force:)` for the lender ([docs/VEHICLES.md](docs/VEHICLES.md)).

**Tests**: 3 new:
- a vehicle under a lien: refused in a frozen unit with no lien left; still drivable; transfer, owner change, co-owning and trade refused; lifted when repaid, then transferable;
- a foreclosure taking a pledged jeep and business (the business refusing sale, gift, share change, closing and trade while pledged, and trading on meanwhile);
- the audit finding a lien without a loan.

The leak scenario pledges a jeep every round. Full suite 699 runs, no failures, on both reactors.

## 0.21.1 — Player bank loans are secured by collateral

**Changed** ([docs/ECONOMY.md](docs/ECONOMY.md#banks-run-by-players))
- **Every loan from a player bank is secured; unsecured lending is gone.**
  - **The offer** names what the pledge must be worth: at least `collateral` percent of the loan (policy `business.collateral`, 100 by default), or more with `business lend ... secured <value>`.
  - **Borrowing:** the borrower pledges goods and/or money with `bank borrow <loan> pledging <goods or money>[, ...]`. Goods are appraised at what they are worth there (never a shop's asking price), money at face value. Bound and no-trade goods can't be pledged.
  - **Escrow:** the pledge waits in escrow, untouchable.
  - **Repaid or forgiven:** the pledge comes back.
  - **Due unpaid:** what is owed comes from the borrower's accounts at the bank first. If that isn't enough, the loan is **foreclosed**: the bank takes the pledged money (up to what is owed) and the pledged goods (into its stock), and the foreclosure goes on the borrower's record for every lender. Unpaid unsecured "defaults" no longer exist.
- `bank loans` and `business loans` show each loan's collateral; `bank accounts` shows pledged money. Event `economy_loan_foreclosed` (with what was seized) replaces `economy_loan_defaulted`; `economy_loan_taken` carries the collateral's worth.
- The escrow audit knows pledges: collateral held for a live loan is not an orphan, and collateral left behind by a loan that is over is reported.

**Tests**: the loan tests are rewritten for secured lending:
- refused without a pledge or with too little;
- a pledge of goods and money held in escrow, then returned in full on repayment;
- a due loan repaid from the borrower's deposits, its pledge waiting at the bank;
- a foreclosure that keeps the goods and money and records it;
- bound, no-trade, wrong-currency and short pledges refused;
- forgiving returns the pledge;
- closing waits for loans.

The real-server test pledges, borrows, repays after a SIGKILL and gets the pledge back. The leak scenario pledges and redeems every round. Full suite 696 runs, no failures, on both reactors.

## 0.21.0 — Banks run by players; tolls; freight costs in prices

**New** ([docs/ECONOMY.md](docs/ECONOMY.md))
- **Banks run by players.** A business of the kind `bank` is a bank at its premises, open while someone minds it, used with the usual `bank open`, `deposit`, `withdraw` and `bank transfer`.
  - **Terms:** owners set them with `business bank`: interest a year, a maintenance fee, a deposit fee, a daily withdrawal limit, currencies.
  - **Deposits** stay in the depositors' own accounts; the owners can't spend them.
  - **Fees and interest:** fees go to the business, and interest is paid from the business's own money, never created. What it can't pay is owed, and paid first next time.
  - **Loans** of its own money: `business lend`, then `bank borrow` and `bank repay` at the bank, plus `business loans` and `business forgive`. When a loan falls due, what is owed is taken from the borrower's accounts at that bank, and the rest is a **default** on the borrower's record, shown to every lender.
  - **Selling** a bank keeps its depositors and loans. **Closing** one waits for active loans, then pays every depositor back, in the same all-or-nothing unit as the rest of the closure.
- **Tolls**, a new definition kind (`toll`): fixed charges for entering rooms or passing exits, on foot and/or by vehicle (the driver pays), into a treasury, with classless exemptions. A mover who can't pay is turned back. Tolls are checked after every other rule about the move, so a move refused anyway costs nothing. Trade routes list the tolls on their way, and caravans pay them. In the Studio's Economy tab like every other definition.
- **Freight costs in prices.** Each unit a caravan brings carries its landed cost: price, margin, and its share of the trip's cost and tolls. The destination shop keeps an average over its stock and never asks less while it holds the goods. A toll raised on a road shows in the shelf price at the far end. `economy_policy logistics: { tolls:, landed_costs: }` turn them off.
- **Example pack:** the harbour lane toll (2 copper bits on foot or by cart, couriers with `flag:harbor_pass` free), paid by the fish cart too.
- Events `economy_toll_paid`, `economy_loan_taken`, `economy_loan_repaid`, `economy_loan_defaulted`; GMCP `Economy.Business` carries a bank's terms and loans.

**Fixed**
- **A caravan with nothing to carry still paid its trip cost**, which was destroyed before the goods were counted. Departure is now planned, then paid and loaded in one unit.
- `trade_route` docs said `keep` was the destination's level; it is what the source keeps.

**Tests**: 8 new: a player bank's deposits, fees and interest (no new money: the issued supply is unchanged), owed interest, and the bank closing when nobody minds it; loans repaid, taken when due, defaulted and on record, and closing a bank that has depositors; a bank sold with its depositors; the lane toll on foot (paid, turned back, exempt, NPCs free); by vehicle; caravans paying tolls, with the landed cost in the shelf price; a caravan with nothing to carry; and, on a real server, a player bank with a deposit and a loan through SIGKILL, then the toll over telnet. The leak scenario now also runs a bank (a deposit, a loan borrowed and repaid, closing) and a toll every round (clean at 12 and 30 rounds). The four randomized economy runs, over 20 more seeds each: clean. Full suite 694 runs, no failures, on both reactors.

## 0.20.3 — Economy transactions: all or nothing, events after commit, settlement steps

From a review of the economy's transaction guarantees.

**Fixed**
- **A business closure could stop part-way.** If a step was refused (a frozen account, say), closing could already have cancelled auctions and moved goods. Closing now happens in one unit that also undoes goods and records, and production stops only after it has succeeded. A refused closure changes nothing (tested with a frozen account, auctions with bids, stock, warehouse goods and a running facility).
- **Units now undo more than money.** A failed `economy.atomic` restored accounts and coins but not:
  - goods moved in escrow, now undone: put in, handed out, re-filed, and parts split off escrowed stacks;
  - the records it changed, now undone: listings, contracts, shipments, businesses, and their history lines.
  Goods handed to someone inside a unit join their stacks only when it succeeds.
- **Economy events and messages went out before the unit finished.** A quest or faction could react to a payment that was then rolled back. Events (`economy_transaction`, `economy_market_*`, `economy_contract_*`, ...), messages about money and goods, and `Economy.Notice` now wait for the outermost unit to succeed, and are dropped if it fails. New hooks: `economy.after_commit`, `economy.on_rollback`, `economy.guard(record)`.
- **Change coins could be created on rollback.** Within one unit, a payment gave change and a second payment split a coin off that change. If the unit then failed, the split coin was put back into the purse instead of being removed with the change, adding coins from nothing.

**New**
- **Settlement steps.** Each step of a contract (every wage period, completion), shipment (delivery, failure) and auction (settlement) runs at most once through `economy.settle_once(record, step)`. The record keeps its settled steps, saved with the money, so this doesn't depend on the ledger's bounded idempotency window. Every transaction a step makes names it in its meta (`settlement`).
- A start-up warning when `storage.durable_ack` is off: acknowledged payments could then be lost in a crash.

**Checked, not changed**
- **"Acknowledged transactions can be lost before the next snapshot."** Not so with `storage.durable_ack`, which is on by default: a reply about money is held until the snapshot holding it is on disk. A new real-server test pays, deposits and SIGKILLs the server the moment each reply arrives, three times over, and every acknowledged change survives. With `durable_ack` off, the same test loses them, which is why there is now a warning.

**Not in this release**: banks run as player businesses, and tolls with transport costs feeding regional prices (see [What is not done yet](docs/ECONOMY.md#what-is-not-done-yet)).

**Tests**: 5 new: a refused closure changes nothing; a failed unit restores listings, escrow and stacks; events and messages follow the unit; each step of a long contract settles once; acknowledged money survives an immediate SIGKILL (real server). The randomized services run now also aborts units after market business and checks that listings, escrow, money, items and entities are exactly as before. The four randomized economy runs were run over 30 more seeds each (120 runs, clean). Full suite 686 runs, no failures, on both reactors.

## 0.20.2 — Closing and selling player businesses

**New** ([docs/ECONOMY.md](docs/ECONOMY.md#businesses))
- **Closing a business**: `business close` (a preview), then `business close confirm`, by an owner of at least `close_share` percent (51 by default). Production stops, its marketplace's auctions and orders are cancelled (goods and bids go back), storage owed at warehouses is paid, the money is shared out among the owners by their shares, and the stock and warehouse goods go to whoever closes it (into their hands at the premises, else to collect). Staff are let go; the account and stockroom are removed. It can't close while carrying shipments.
- **Closing by itself**: with `economy_policy business: { close_unpaid: N }`, after N payroll periods in a row without paying its upkeep or taxes (the owners are warned each time); its goods go to the largest owner.
- **A standing sale offer**: `business sell <price> [to <player>]` (sole owner), `business sell off`, `business forsale`, and `business buy <name>` at the premises, the seller there or not. Everything goes with it: account, stock, staff, facilities. Any change of ownership withdraws the offer. (Face-to-face sales in a `trade` work as before.)
- GMCP `Economy.Business` carries a sale offer (to whoever may take it, and to the owners). Events `economy_business_offered` and `economy_business_closed`.

**Fixed**
- **Items duplicated out of escrow.** When escrow handed a stack to someone already holding the same stack (buying part of a market listing, collecting, taking from a warehouse, a cancelled listing coming back), the transfer joined it to their stack and escrow then joined it a second time: buying 2 apples into a pile of 2 gave 6. A stack merge now does nothing for an item that has already been merged away.
- **Shipments failed when the carrier held the same goods.** Loading joined the shipper's goods to the carrier's own stack, so the shipment looked lost and failed, and the carrier kept the goods. Lent goods (shipments, rentals, repairs) are bound before they move, so they never join a stack.
- **Coin money paid while a player was away couldn't be spent.** Dividends and wages in a coin-only currency (crowns) went to the purse account, which coin currencies never spend from. Players in the game are now paid in coin, and coin money waiting in a purse becomes coins when its owner arrives.
- An auction house that switched its marketplace off (`business auction off`) left its open auctions with no market to settle in: they are cancelled now, goods and bids returned.
- A rolled-back transaction that had closed an account restored the account but not its owner's index; closed accounts left empty owner entries behind.
- Freight paid to a carrier's business that no longer exists goes to the carrier.

**Tests**: 7 new: closing (shares, stock, warehouse goods, production, auctions with bids, the account and stockroom removed, minority owners refused), closing waiting for shipments, a standing sale (private offers, stale offers), closing by itself after unpaid periods, an auction house stopping, goods out of escrow into a stack counted once (warehouse, market, cancelled listing, collection, trade, shipment), and coin money paid while away. The leak scenario now founds, stocks, sells and closes a business every round. Full suite 681 runs, no failures, on both reactors.

## 0.20.1 — Economy audit: bugs, errors and leaks

An audit of the economy: a leak scenario, a fuzz of every economy command with odd input, 60 more seeds of each randomized economy run (240 runs, all clean), and a code review.

**Fixed**
- **Shipments bypassed item binding.** A bound or no-trade item could be shipped to another player, and loading it replaced its binding (taken off entirely on delivery). Bound items can't be shipped now; no-trade items only to yourself.
- **A number that wasn't a listed number picked the last thing.** `warehouse take 0` (or `take x`) took the last stored item; the same for `buyback`, `business unstock`/`price`, `business facility remove`, `order cancel`, and taking back or looking at a trade offer. Only 1 to the list's length picks anything now.
- **`buy 99999999999999999999` raised an error** (a number too big for an array index), as did `get 99999999999999999999.sword` and other counted targets anywhere in the game; they now match nothing.
- **A shipment whose loading was cut short** (a full hold) couldn't be finished: the rest stayed in escrow and the shipment could only fail. `freight load` takes the rest.
- **Production runs that failed after starting to prepare** still drew the region's resources and paid running costs. Costs, the operator's money and the job now go together or not at all, and resources are drawn only once the job has started.
- **Leaks and growth**: the hourly issue-limit counters kept up to 512 old hours and were copied in every transaction (now only the last two hours are kept); finished shipments and contracts had no count limit (now at most 2,000 each, besides the 7 and 30 days); wallet updates kept closed connections until the next wallet change; per-seller listing counts kept sellers with none.
- **Rolling back a transaction** looked through every remembered operation id to forget its own; now it forgets just its own.
- Produced goods now join identical stacks in a facility's storeroom.

**Tests**: 9 new: a leak scenario of whole economy rounds (payments, shops, the market boards, auctions, buy orders, trades, contracts, warehouses, freight, collections, logouts) with production running, checking that nothing removed stays alive and no collection grows (clean at 12 and 40 rounds); every economy command with odd input (about 42,000 lines, as a player and as staff, over 6 seeds); and one regression test for each bug above. The leak checks are shared in `test/leak_support.rb`. Full suite 674 runs, no failures, on both reactors.

## 0.20.0 — Economy: production, logistics, Studio, protocols (stage 4 of 4, release)

The economy is complete: stages 1–3 (0.20.0.pre1–pre3, below) plus this stage. Built on 0.15.8 and benchmarked against it.

**New** ([docs/ECONOMY.md](docs/ECONOMY.md))
- **Production facilities**: a room, an operator NPC, recipes or a vehicle blueprint, a schedule, working hours, storage, source and supplied shops, running costs. Runs go through the existing crafting and vehicle-construction systems (no second crafting system). Extraction and farming draw on a region's `resources` and run dry when overworked. Player businesses add facilities of their own (`business facility`).
- **Warehouses**: per-owner (player or business) storage spaces in the vault, with daily fees into a treasury.
- **Freight**: shipments with fees, carrier deposits, deadlines and insurance; goods bound to the carrier in transit and loadable into vehicles; delivery into a warehouse space or a collection; late, lost, stolen and destroyed goods handled by policy; transport businesses paid into their account. Commands `shipment`, `freight`, `warehouse`, `facility`.
- **Trade routes**: NPC caravans moving stock between shops, paid till to till, with travel time, capacity and risk.
- **Studio Economy tab**: every economy definition as a record (kept apart from balances), a quote and currency preview against live or draft definitions, and live figures for admins.
- **GMCP**: `Economy.Shop`, `Economy.Trade`, `Economy.Market`, `Economy.Business`, `Economy.Shipment`, `Economy.Notice`, each to the player concerned only (`Char.Wallet` from stage 1).
- **Staff tools**: `ledger escrow`, `anomalies`, `duplicates`, `reconcile`, `market`, `facilities`, `shipments`.
- **Shortcuts**: `shop`, `offer`, `accept`, `cancel`, `bid`, `buyout`, `stock`, `price`, `payroll`.
- **Integration interfaces** for systems not built here (factions, territory, housing, skills, quests, transformation): classless `requires` with `economy_requirement`, `production` and `freight` formulas, premises checks, contract conditions, events.
- **Example pack**: a farm → mill → bakery chain, a warehouse with insured freight, a fish-cart trade route.

**Performance**: `bench/economy.rb` measures small, medium and large economies on 0.15.8 and on 0.20.0 with the economy pack off and on. Ledger snapshots of touched accounts no longer use Marshal; the shard index, pricing settings and stockroom keys are cached; player lookups by id are O(1); sealed history is serialized once. Results and the comparison are in [docs/ECONOMY.md](docs/ECONOMY.md#performance).

**Fixed**
- A TERM signal that arrived while the server was still booting (or restoring a copyover) killed it with an unhandled `SignalException` instead of shutting it down cleanly: signal handlers are now installed at the start of boot. Seen once as an intermittent failure of a copyover test.
- Production listened for a `constructed` event; vehicles publish `vehicle_constructed`.
- The new freight integration test waited on a stale prompt and could send `deliver` before an admin's `transfer` had moved the carrier (1 failure in 4 runs); it now waits for the transfer message (6 of 6 runs pass).

**Tests**: 16 new (15 unit, including a 400-step randomized whole-economy run with restart equivalence, clean over 25 seeds; 1 real-server freight test through SIGKILL with GMCP). Full suite 665 runs, no failures, on both reactors.

## 0.20.0.pre3 — Economy, stage 3 of 4: marketplaces, auctions, businesses, contracts

**New** ([docs/ECONOMY.md](docs/ECONOMY.md))
- **Escrow and collections**: listed, ordered, lent and delivered items wait in a vault that no player or other system can reach; money waits in ledger escrow accounts. Both are saved in the same snapshot as the items and the ledger. Whatever is due to someone (proceeds, refunds, purchases, goods won) waits in their collection at that place, collected with `collect`, or is delivered at once where the place allows. `ledger orphans` finds anything held for nothing.
- **Marketplaces** (local, regional or global): fixed prices and sell orders; private offers; auctions with minimum bids, increments, held bids, refunds when outbid, buyouts and late-bid extension; buy orders; listing fees and commissions (to a treasury, a business, or destroyed); commission taxes; automatic settlement; search; offline buyers and sellers.
- **Shops**: consignment (`consign`; goods sold through the shop's list, the shop keeps a commission) and special orders (`order`: paid now, filled at the next restock, collected at the shop).
- **Player businesses**, founded by anyone on premises:
  - shared ownership and dividends; roles and permissions; invited members and hired NPCs; payroll, upkeep and business taxes (never paying what it can't afford);
  - its own account, stock (the very items) and prices; a storefront using the usual `list` and `buy`; statements and history from the ledger;
  - ownership transfer or sale through a trade; auction houses that run a marketplace;
  - hooks for future property and organisation systems.
- **Contracts**: delivery, procurement, manufacturing, commissions, repair, service, employment, equipment and vehicle rental. Escrowed pay and deposits; deadlines; lent items bound to their holder and taken back if overdue; cancellation penalties. Independent of quests, with events and a condition hook for them.
- **Supply** reports money stored in accounts and reserved in holds and escrow.
- **Example pack**: the market boards (local, crowns), the Orbital Exchange (global, credits, delivers at once), consignment at the pawnbroker, special orders at the grocer, an empty shopfront with a clerk to hire, a founding fee and upkeep.

**Fixed**
- Buying part of a listed stack failed: the escrow reservation blocked the split.
- Lent items could have been sold where a game allows selling bound items.
- A wage paid by a business was folded into the hourly NPC-wage aggregate, so it never appeared in statements.

**Tests**: 24 new (22 unit for stage 3, including a 500-step randomized services run, clean over 30 seeds; 1 real-server test of markets, consignment, a business and a contract through SIGKILL; plus a listing surviving a copyover in the existing copyover test). Full suite 649 runs, no failures, on both reactors.

## 0.20.0.pre2 — Economy, stage 2 of 4: merchants, regions, taxes, dynamic prices, trading

**New** ([docs/ECONOMY.md](docs/ECONOMY.md))
- **Merchants**:
  - kinds: NPCs, vending machines, travelling traders, player-owned (`owner`) and organisation or government shops (`treasury`);
  - finite capital (they can't buy what they can't afford);
  - buying by prototype, category or flag, with `refuse` and `requires` (classless);
  - wholesale tiers, discounts by requirement, haggling through a game formula;
  - **item instances**: a shop with `instances` keeps the very items it buys (quality, durability, enhancements, sockets, history) in a persistent stockroom and sells them on;
  - **buyback** for the seller, for what they were paid.
- **Prices** are one exact calculation (worth, currency, region factors, dynamic factor, shop factors, formulas), rounded once. Selling never pays more than buying back costs, nor more than the customer recently paid, so no buy-sell loop makes money.
- **Regions**: local currency; price factors by item, category or flag down a region hierarchy; restricted goods; shortages (staff command or world events); simulated demand that keeps stock and prices moving with few players.
- **Dynamic prices** (opt-in, per shop or region): bounded, damped steps; a floor and a ceiling; reversion when trade stops. Saved with the snapshot.
- **Taxes**:
  - kinds: sales (inclusive or not), import and export (by where goods came from), transaction (player payments and trades), employment (wages), banking (interest), exchange;
  - exemptions by requirement; revenue to treasuries or destroyed, in the same transaction as what is taxed;
  - `register_policy_source` is the interface for future factions, governments and territory.
- **Secure trading**: items, stacks, coins, account money and vehicles, both ways. Everything offered is reserved (items), held (account money) or in escrow (coins). Any change withdraws both acceptances, and completion is all-or-nothing through the world's transfer rules. Configurable fees and cancellation on moving, disconnecting or dying; trades expire. After a crash or copyover everything goes back to its owner.
- **Commands**: `buyback`, `haggle`, `trade`; `list`, `buy`, `sell` and `value` show money and taxes in the currency's own terms. Staff `ledger`: `treasury`, `prices`, `shortage`. Games without the economy pack see the same shop messages as before.
- **Example pack**: the grocer has dynamic prices, wholesale tiers and haggling; a pawnbroker keeps instances and allows buyback; a harbour has its own region, cheaper fish and an import duty; the townsfolk buy bread.

**Fixed**
- Coins could be counted twice when one payment nested in another in the same unit (a tax on a purchase): coins the first payment had set aside were taken again, leaving coins the ledger didn't know about. Found by the new tests; regression test added.
- Item origins were dropped on load (`org` was not a known gear key).

**Benchmark baseline**: the stage-4 comparison will be against 0.15.8 (no longer 0.15.5). With no 0.15.8 copy on disk, it was reconstructed from this tree by removing the economy: files the economy touched were restored from 0.15.5, with the 0.15.6–0.15.8 fixes in them reapplied. Its own suite passes: 580 runs, as recorded for 0.15.8.

**Tests**: 23 new (1 stage-1 regression; 21 unit for stage 2, including a vehicle sold through a trade and an 800-step randomized commerce run, clean over 40 seeds; 1 real-server test of shops and trading through SIGKILL). Full suite 626 runs, no failures, on both reactors.

## 0.20.0.pre1 — Economy, stage 1 of 4: currencies, the ledger, coins, banks

The first stage of the Universal Economy, Commerce and Logistics System ([docs/ECONOMY.md](docs/ECONOMY.md)). Stages 2–4 (merchants and dynamic prices, taxes, secure trading; marketplaces, auctions, businesses, contracts; production, logistics, the Studio tab, protocols, benchmarks) follow before 0.20.0.

**New**
- **Currencies defined by content**: denominations or decimals, coins or account money (`counter`, `digital`, `physical`, `hybrid`), relative values, per-currency transfer fees, issue caps and maximum supply. Undefined ids (the old `gold`) still work as implicit currencies, so games without the pack are unchanged.
- **One double-entry ledger** for every amount in the game: purses, bank accounts, shop tills, escrow. Integer amounts, exact rational rates, balanced transactions, holds, freezing, atomic groups with full rollback (ledger and coin items), idempotent operation ids, history in sealed segments with archiving, and everything saved in the same snapshot transaction as the characters and items concerned.
- **Physical coins** as stackable items, tracked by the ledger (coins that appear or vanish outside the economy are recorded), paid with exact change in the fewest coins, lootable, droppable, destructible.
- **Banks**: in rooms or remote, personal/joint/business accounts with shared permissions, lazy exact interest, periodic and deposit fees, daily withdrawal limits, transfers to players who are away (with a note at their next login), currency exchange with a spread. Economic regions set the local currency and rates.
- **Commands**: `wallet`, `currencies`, `pay`, `give <amount> to`, `deposit`, `withdraw`, `bank`, `exchange`, `transactions`; staff `ledger` (supply, accounts, transactions, audit, coin audit, orphaned holds, issue/remove, freeze, corrections, stats), all audited. GMCP `Char.Wallet`, MSDP `MONEY`.
- **Migration**: 0.15 purses and shop wallets move into the ledger once, the first time they are seen. Every money call site (shops, crafting fees, repairs, quests, dialogue, scripts, wages, vehicle refuelling, repair, purchase and sale, combat loot) now goes through the ledger.
- Example pack `economy`: crowns (gold, silver, copper coins), credits (digital), the Royal Bank, a remote credit union, a region and a tax policy, and the `market` area.

**Fixed along the way**
- `give` split a stack twice when giving part of it (a second piece was left behind as a separate stack).
- Content packs and area files are read as UTF-8, so a pack can use non-ASCII names and symbols (`₵`); before, such a pack failed to load.
- `World#spawn` takes a block to prepare an entity before it is placed (used to set a coin stack's size before it can merge).

**Tests**: 23 new (21 unit including a 600-step randomized fuzz with audits and restart equivalence; 2 real-server: SIGKILL in the middle of a burst of payments, and copyover). Full suite 603 runs, no failures, on both reactors.

## 0.15.8 — Integration tests fail on swallowed server errors

- **Gap closed**: errors the server catches, logs and carries on from (`Log.exception`, `best_effort`) were only checked in a few hand-written places. A real server started by an integration test could log one and the test would still pass.
- Every integration test now fails on any such error:
  - in-process servers (the `IntegrationHelpers` harness, 17 files): every `Log.exception` during the test;
  - real servers in child processes (`TestCrash` and its subclasses: world, vehicle, RPG, resources, gear and combat processes; `TestCopyover`, `TestSandbox`, `TestCapacity`): their `server.log` is scanned for incidents after the server stops.
- The check runs after teardown, so cleanup always happens. Tests that cause such errors on purpose (content that raises, calls `exit` or recurses forever, a full disk, failed reloads, unapproved pinned content: 8 tests) declare them with `expect_swallowed(/pattern/)`; any other error in them still fails, and a declared pattern that matches nothing fails too, so declarations can't go stale.
- Result: apart from those 8 declared cases, no integration test (133) logs a swallowed error, real servers included. A planted error in the vehicle system fails both a real-server test and an in-process one.

## 0.15.7 — Leak coverage: crafting, Studio, world building, copyover

**New tests**
- `test/unit/test_leaks.rb`: four scenarios (play: combat, gear, vehicles, remote control, challenges and logouts; crafting and vehicle construction; world building: publishing areas that add and remove rooms; the Studio: sessions, drafts, room create/delete, validation, publish, discard), each run for 4 warm-up rounds and two measured batches of 12 (`LEAK_ROUNDS`). Before each measurement two simulated hours pass and everything is saved, so what is bounded by time or by the next save has settled. Checked: what the rounds created and removed (characters, NPCs, items, vehicles, rooms, drafts, Studio sessions) is garbage-collected, and no Hash/Array/Set reachable from the engine grows with the number of rounds (every collection is measured, by path). Collections bounded by design are listed with their bound (metric reservoirs, the combat log archive, the rewarded-defeats guard).
- `test_repeated_copyovers_accumulate_nothing`: six copyovers of the real server with a plain, a Mudlet-like (MCCP) and a TLS player connected; after each, the process's open descriptors, threads, child processes, the TLS front process's descriptors, files in data/ and memory must hold steady.

**Leaks they found, fixed**
- **Copyover left hash workers behind**: the password-hash worker processes weren't stopped before exec. Their pipes closed on exec, so they exited, but nobody waited for them: two zombie processes per copyover, forever. The first boot's workers never exited at all, because the TLS front process, forked after them, held copies of their pipes. Copyover now stops and reaps the workers before exec (and starts new ones if the exec fails); after six copyovers there are exactly the TLS front and two live workers.
- **Decayed corpses were never forgotten**: combat kept every corpse (and what was in it) in its corpse map after it decayed or was destroyed. They are forgotten when they leave the world.
- **Removed rooms stayed in the save caches**: a room removed by publishing kept its dirty mark and its cached save fragment (the JSON of its contents) forever. Both go with the room.

Tests: 6 new. Full suite 580 runs on both reactors.

## 0.15.6 — Code review: errors and performance

**Errors fixed**
- **Unequip calls that always failed**: combat called `gear.unequip(..., force: true)`, a keyword `unequip` doesn't take, so the call raised and was swallowed every time. A crippled hand kept wielding its weapon (the player was told "You can no longer hold X!"), and a thrown weapon landed still marked as worn. (On defeat the later system move removed worn items anyway.) The calls now pass a reason (`:injury`, `:thrown`, `:defeat`), which is what overrides a refusing `before_unequip`.
- **The test suite could miss swallowed errors**: `best_effort` logs each kind of error only a few times per process, and that count was never reset between tests, so the first test to hit an error used up the logging and later tests saw nothing (this is how the bug above passed the suite). The budget now resets for every test, and the error capture covers vehicles, conditions, crafting and gear as well as combat.
- **Fallbacks that hid bugs**: vehicle `eject … rescue leave` and `transfer … rescue move_to` rescued every StandardError, so a real bug would have taken the fallback silently. They now fall back only when the game refuses (ValidationError).

**Leaks fixed**
- **Combat challenges and consents** were never removed: a challenge nobody accepted stayed forever, keyed by the characters themselves (keeping logged-out characters in memory), and each duel/spar consent stayed after its hour ran out. Expired ones are pruned as new ones are made, and an entity's offers go when it leaves the world.
- **Cancelled scheduler tasks** kept their closure and owner until their original time came round (up to an hour for decay and long timers), and stayed in the heap. A cancelled task now lets go of both at once, finished tasks let go of their work, and the heap is compacted when cancelled entries outnumber live ones.

**Performance** (measured; base = 0.15.5 on the same machine, runs interleaved)
- **Removing an entity scanned every pending timer**: `World#unregister` calls `cancel_owner`, which walked the whole heap, once per entity and per item inside it. Tasks are now indexed by owner: with 20,000 pending timers, 1,563 µs → 0.5 µs per removal (destroying a chest of 100 items: ~156 ms → 0.05 ms). `Scheduler#size` is O(1) (was 4.6 ms with 70,000 entries).
- **Undefined statistics raised an exception on every use**: vehicles look up `payload_capacity`, which the shipped packs don't define, on every engineering calculation and movement step. Each lookup scanned every statistic by name, raised `ValidationError` and rescued it. Unknown statistics are now 0 without a search or an exception (vehicles, combat, equipment conditions), and statistic name lookups are remembered per registry version.
- Combat extension hooks: which extensions implement a hook is worked out once (not `respond_to?` on every call), and guarded-section labels are no longer built on every call. Gear views set their attributes without building a symbol per attribute.
- 1,000 active vehicles (bench/vehicles.rb, two interleaved runs each): CPU 74–75% → 65–66%, pulse p99 165–174 → 111–114 ms, GC 66 → 34 runs (2.8 → 1.7 s), with slightly more work done (1,183 → 1,206 steps/s). The large combat benchmark (bench/combat.rb, 1,200 engagements) shows no difference outside run-to-run noise (strikes/s 636–708 for both).

**Checked, nothing found**: every Ruby file parses without warnings (one unused variable in bench/autonomy.rb removed) and the whole suite runs clean under `-w`; a whole-codebase check of keyword arguments against method definitions (Prism) finds no other mismatches; no bare `rescue`, no leftover debug output, every data write is atomic; a leak probe (fights, gear, vehicles, remote control, logouts, repeated 20 rounds) finds nothing that accumulates.

Tests: 7 new (thrown weapon and crippled hand, expired challenges, scheduler ×4). Full suite 574 runs on both reactors; stability runs at `FUZZ_SEEDS=15 FUZZ_OPS=400` pass (6.4 million assertions).

## 0.15.5 — Cross-room shots and copyover

- **Projectile capacity bypass**: whether an attack launches was decided again at release. A shot committed against someone in the same room (no projectile, so no place in the air claimed) whose target stepped out before it was loosed launched anyway, past `max_active`/`per_actor`. The decision is now made at commit together with the place in the air; such a shot misses ("X is no longer there.").
- **Copyover and construction**: timed construction stages resumed only on login; players restored by a copyover don't log in, so their build stopped for good. They resume on restoration too, and a stage is never scheduled twice.
- **Copyover and remote control**: a character's remote control was dropped by a copyover although their session carried on. The link now waits through the boot and comes back with the session; one whose session doesn't return lapses when boot completes, as before.
- Tests: an integration test runs a live copyover with a docked fighter, a jeep with cargo driving a route with its driver, a drone under remote control and a build in progress, and checks all of it carries on (and nothing is saved twice); unit tests for the shot and for a remote link nobody returns for. Full suite 567 runs on both reactors.

## 0.15.4 — Construction, projectiles, crash recovery and benchmark labels

**Vehicle construction**
- **Materials reserved, not spent**: a stage's materials were destroyed the moment it started, so cancelling, a crash or a lost project meant lost materials. They are now reserved for the stage (exactly the units it needs; stacks are split) with the Equipment System's own reservations: they can't be dropped, given, sold, worn or used elsewhere, are consumed only when the stage completes, and come back on `construct cancel`. A reserved material taken away by the system (a death, staff) stops the project and releases the rest. The Equipment System now accepts other reservation owners (`register_reservation_owner`), so its guards, its moved-item handling and the stability run's invariants know construction reservations.
- **Recipe stages matched by job id**: a recipe stage was matched to any `item_crafted` of that recipe (and the handler wasn't subscribed, so a recipe stage never completed). It now follows its own crafting job's id: another craft of the same recipe can't advance it or lose its output. A failed craft or a cancelled job puts the stage back; after a restart or at login a recipe stage whose job finished meanwhile moves on, and timed stages resume (they weren't resumed before).
- **Components that can't be installed**: a component that failed to install was left loose inside the new vehicle with only a log line. Blueprints are now checked before anything is reserved (every component must physically fit the chassis, with the Studio designer's checks; power and heat are the owner's to balance later), and a part that still can't be fitted at assembly goes to the builder, who is told, and is recorded on the project.
- `construct status` and `construct cancel`; event `vehicle_construction_cancelled`.

**Combat**
- **Projectile capacity checked before anything is spent**: `projectiles.max_active` and `per_actor` were checked at launch, after the ammunition, stamina and costs had been committed, so a shot refused for lack of room in the air cost the shooter anyway. The check is now part of validation; a place is claimed at commit (two shots can't both take the last one) and given back at launch, cancellation or recovery.

**Crash recovery**
- `test/integration/test_vehicle_crash.rb` kills the real launcher with SIGKILL with a carrier and a docked fighter, a jeep on a route, a drone under remote control and a build in progress, and checks the data files and the restarted game: nothing saved twice, docking intact, the route carrying on, remote control lapsed, reservations intact and the build finishing exactly once; and kills it again the moment a build finishes. (A driver in an outside seat whose session died with the server is treated as logged out at that moment: they step off where they were saved, consistently on both sides.)

**Benchmarks**
- The vehicle results said `"version": "0.14.0"` (measured during 0.15.0 development before the bump). Re-measured as 0.15.4 (1,000 active: CPU 67%, p99 156 ms; 100 active: 10%, p99 24 ms; 0 duplicates on reload) and docs/VEHICLES.md updated. Older files with a series/version mismatch are kept as measured and listed in the new bench/results/README.md; `test_bench_results.rb` fails on any new mismatch.

Tests: 12 new (construction ×7, projectile capacity, crash recovery ×2, benchmark labels ×2). Full suite 564 runs on both reactors; stability runs at `FUZZ_SEEDS=15 FUZZ_OPS=400` pass (6.5 million assertions).

## 0.15.3 — World building stabilization

A fourth randomized run drives world building through the builders' own commands (areas, rooms, `dig`, `link`/`unlink`, doors, exit fields, room fields, deletions, prototypes, spawning, resets, templates, cloning, generation, bulk edits, zones and reparenting, area and geography drafts, publishing and rollback, forced and not, in the foreground and as background jobs, walkers moving about, saves and restarts). After every step: every room registered once and in its area, every exit leading to a room that exists, nobody and nothing in a room that's gone, drafts never registered live, the zone tree acyclic with every parent existing, every area in an existing zone, no duplicate ids; after every restart every area definition and every draft equal to what it was; after every rollback the area equal to its revision. Background and foreground publishing give identical results. Fixed:

- **Exits to nowhere**: deleting a room (live, or by publishing a draft without it) left every exit into it from other rooms and areas in place. Players got "That way leads nowhere", maps drew them, and the next draft of the other area couldn't publish ("leads to missing"). They are now dropped with the room, in one pass over the world however many rooms go, and saved.
- **Forced publish and rollback** could bring back exits to rooms that had been deleted since, and an area's zone that had been deleted since. Dangling exits are dropped (logged) and such an area becomes top level.
- **Forced geography rollback** could leave areas inside zones that no longer exist. They become top level.

Tests: `test_stability.rb` gains the world-building run (`FUZZ_SEEDS=25 FUZZ_OPS=500`: 12.6 million assertions; all-background and all-foreground publishing runs too) and a regression test for each fix. Full suite 552 runs on both reactors.

## 0.15.2 — Equipment stabilization

A third randomized run, for equipment (spawning, giving, dropping, bags, wearing, wear and breakage, repair, enhancement, sockets, crafting and cancelling, stack splitting, salvage, loot, binding, deaths with corpses, logouts and logins, saves and restarts), checking after every step that every item is where its holder says, worn only on a real slot of its holder, never inside itself, in valid stacks, reserved only for a job its owner has, that every crafting job's materials are reserved for it, that worn items' modifiers are present and no modifier outlives its item, that no id is duplicated, and that a restart loses no item and invents none. Fixed:

- **Materials stuck reserved forever**: a crafter killed mid-job left the job's materials in the corpse reserved for a job that no longer existed, so nobody could take, use or sell them. Moving a reserved item by system (death, staff) now cancels its job and releases the rest; an orphaned reservation is cleared.
- **Combat wear lost at shutdown**: wear below the batching threshold, held in memory, was dropped by a shutdown or copyover. A full save now asks systems to flush batched changes first (event `saving_all`).

Tests: `test_stability.rb` gains the equipment run (`FUZZ_SEEDS=25 FUZZ_OPS=500` passes, 3.8 million assertions) and a regression test for each fix. Full suite 548 runs on both reactors.

## 0.15.1 — Vehicle and combat stabilization

Randomized operation sequences (vehicles, mounts, crews, docking, towing, remote control and fights together; and combat alone), with invariants checked after every step, plus a review of restarts and edge cases. Fixed:

**Combat**
- After a restart, hits and costs could silently not happen: act numbers restart with the process while entities remember recent resource operation ids (saved with them), so a new act could look like an old one. Operation ids now carry a per-boot prefix.
- NPCs defeated with a recovery (incapacitated) before a restart stayed helpless forever; timed states and bleeding of NPCs didn't resume either. NPCs now resume at start as players do at login.
- Bleeding after a restart showed "You bleed." without bleeding (tick numbers restarted at 1). Ticks are numbered from the injury's time.
- Fleeing and pursuit moved a vehicle combatant without its crew. They now go through an extension (`exit_usable?`, `move_combatant`): the whole vehicle moves, only through exits it can take.

**Vehicles**
- Occupants: someone enclosed in a vehicle can't strike out or be targeted (fights started against them are with the vehicle; area attacks hit the vehicle); climbing in mid-fight hands the fight to the vehicle. Riders and open positions stay exposed.
- A vehicle locked in melee can't drive off: it flees (combat's rules).
- A pilot knocked out or killed lets go of the controls (seat kept); `pilot` takes them back.
- A destroyed or dead mount (an NPC) stayed in the vehicle index.
- A wrecked carrier evacuated docked vehicles' crews out of their cockpits; docked vehicles now leave with their crews aboard, and items in its rooms are moved out.
- Docked mounts could wander off (their AI and routines now hold) and stayed "docked" when moved.
- Remote control: ends with the operator's session; after a restart a character's lapses (the vehicle returns to its autonomy) and an NPC's resumes.
- Restarts: a step under way is not resumed and the vehicle isn't left "moving"; autopilot routes resume from where the vehicle is (a step leaves the route on arrival); movement operation ids are unique across restarts (they collided and stopped every resumed route).
- Client updates were attempted for NPC remote operators (an error every protocol tick).

**Tests**: `test/unit/test_stability.rb` (21 tests: both randomized runs, `FUZZ_SEEDS`/`FUZZ_OPS` to widen them, and a regression test for each fix). Full suite 545 runs on both reactors; 25 seeds × 600 operations each of the randomized runs pass.

## 0.15.0 — Universal Mount, Vehicle and Mechanical Entity System

New, optional (pack `vehicles`; nothing changes for worlds without it). See [VEHICLES.md](docs/VEHICLES.md).

**Model**
- `YamiMUD::Vehicle`, an independent persistent entity (never an item), saved in its room's area state with its components and cargo inside it; living mounts are NPCs with a `"vehicle"` prototype field.
- Configurable categories with natures biological, mechanical, supernatural and hybrid; scales with explicit size rules (no absolute immunity unless a policy says so).
- Owner, co-owners, access lists, renters, controller, remote operator, combatant, crew positions and autonomous AI are separate relationships.

**Statistics and resources**
- RPG library: statistics with `scope: :profile` and `stat_profile` (statistics, resources, caps, progression `training | upgrades | none`, `exclusive`). Machines are upgraded, not trained. A pilot's attributes never become a vehicle's; only explicit control-policy weights (`"controller.reflexes"`) let a pilot contribute.
- Machine resources (hull, fuel, battery, reactor energy, heat, shield, oxygen) in the example pack; costs fall on the entity that pays them.

**Components, power, damage**
- Components and hardpoint weapons are Equipment items with `"vehicle"` data; slots gain `hardpoint`, `size`, `accepts`, `channel`. Engineering totals (mass, power and draw per channel, heat, cooling, cargo, thrust, protection) limit installation.
- Power systems with channels and allocation, a scheduled power tick per powered vehicle, heat, overheating, emergency shutdown; operational states with restrictions, modifiers, drains, durations and exclusions.
- Damage policies turn component condition into disabled systems and hardpoints, lost mobility or sensors, leaks and states; occupants are hurt only by explicit rules; wrecks resolve occupants, interiors, cargo and tows.

**Movement, interiors, sensors**
- Movement modes and profiles (terrains, indoors, media, conditions, weather), room-size and exit restrictions, throttle and acceleration, A* autopilot routes with waypoints and replanning.
- Interiors: per-vehicle areas built from templates that travel by reference; stations; bays; docking, landing and takeoff; no containment cycles.
- Sensors with ranges, acquisition, locks, stealth and ECM; Perception never extends range.

**Combat (no separate engine)**
- Combat extension API (`Combat::System#extend_with`): authorization, weapon channels (concurrent actions on separate channels, per-channel cooldowns), per-entity vital resource, statistic maps, scale, damage and hit factors, weapon items, occupants, listeners, defeat, action restrictions, injuries and costs. Turrets per gunner, ramming, boarding, locks, component targeting through hit anatomies. Machines are not wounded.
- Melee weapon choice now tries every wielded weapon with a melee profile (a mech with a cannon and a claw uses the claw).

**Mounts, drones, economy, construction**
- Mount behaviour: taming, trust, loyalty, fear, feeding, hunger, refusal, panic, independence; a ridden mount's own AI and routines pause.
- Autonomy profiles: manual, assisted, autonomous, remote; orders hold, follow, escort, pursue, patrol, guard, return, wander; return when low.
- Dealers (buy, rent), selling, registration, shared and faction ownership, garages/stables/hangars, fuel and charging stations, cans, towing, repair, salvage.
- Blueprints with material and crafting-recipe stages; crash-safe projects.

**Interfaces**
- 36 player commands (with aliases for the names in the spec) and `vehicleadmin` (see [docs/COMMANDS.md](docs/COMMANDS.md)); none abbreviable; `exit` outside a vehicle still lists exits.
- `Char.Vehicle` GMCP (change-only, only to those aboard), MSDP `VEHICLE*`, a web-client vehicle line, room views with vehicles and riders.
- Studio **Vehicles & Mounts** tab: designer through the geography draft, vehicle preview (statistics, power, mass, movement, armour, weapon compatibility, cargo, pilot contribution) computed from data, live view for admins.
- DSL: every kind with `configure_` and `remove_`, `vehicle_policy`, `vehicle_formula` (move_time, occupant_damage, cooperation, sensor, fuel), `vehicle_requirement`, `on_vehicle_event`; `api.vehicles`, `api.weather`.

**Persistence**
- Schema 7 → 8. Vehicles registered with dedupe on load (a vehicle saved in two places comes back once), seats and NPC crews reconciled, power ticks, routes, autonomy and states resumed after restarts and copyover.

**Measured** (bench/vehicles.rb, 2 vCPUs): 10,000 persistent + 100 active vehicles 9.5% of one core, pulse p99 16 ms; 10,000 + 1,000 active (1,200 steps/s, 250 mechs fighting) 68%, p99 135 ms; reload of 11,272 vehicles with no duplicates. See [docs/VEHICLES.md](docs/VEHICLES.md#performance-measured).

**Tests**: 44 unit tests and 2 integration tests for the milestone, covering every required property. Full suite: 524 runs, 8,426 assertions, 0 failures on both the epoll and the select reactor; the existing tests pass unchanged except one migration expectation made relative to `Migrator::CURRENT`.

## 0.14.0 — Universal Combat and Projectile System

Optional pack `combat` ([docs/COMBAT.md](docs/COMBAT.md)): engagements of timed actions on a deterministic event timeline; one resolution pipeline for hybrid (default), automatic, manual, real-time and turn-based modes; dodge, block, parry, counter, intercept, guard and cover; range bands inside rooms; ranged attacks across rooms with separate line of sight and line of effect; projectiles that travel room by room (direct, arcing, homing, piercing, area, ricochet, continuous, returning); area patterns; hit locations, injuries and states; grappling; defeat without permanent death; rewards; NPC combat AI and threat; PvP and logout rules; separate controller, combatant and target identities; structured logs; a deterministic headless simulator with balance reports and replays; change-only GMCP/MSDP; a web-client combat line; a Combat tab in the Studio (designer, previews, simulator in a separate process). No races, classes, skills or spells.

## 0.13.0 — Universal Equipment, Crafting and Item Set System

Optional pack `equipment` ([docs/EQUIPMENT.md](docs/EQUIPMENT.md)): item categories, slots and body layouts, materials, quality and rarity, durability, weapon and armour data, damage types, requirements, equipment modifiers with sources, item sets, encumbrance, containers and stacks, binding, crafting jobs on the scheduler with reservations and seeded outcomes, components, enhancements, sockets, repair, salvage, loot tables, merchant services, change-only GMCP/MSDP and an Equipment tab in the Studio.

## 0.12.0 — Universal Resource System

[docs/RESOURCES.md](docs/RESOURCES.md): Health, Stamina and Energy by default (independent of the statistics) and any resource a pack defines (Mana, Chakra, Rage, Hunger...); capacity policies, reservations, all-or-nothing multi-entity transactions with duplicate protection, lazy event-driven recovery and decay, thresholds with restrictions instead of death, movement costs, the `resources` command, prompt bars, change-only GMCP/MSDP and web-client bars, safe offline inspection and editing of characters, and a Resource Designer in the Studio.

## 0.11.0 — Universal RPG Library

[docs/RPG.md](docs/RPG.md): eight configurable, independent default statistics (Strength, Speed, Durability, Reflexes, Perception, Energy Control, Ability Output, Intelligence) in a content pack, with progression, modifiers (sources, stacking, expiry, persistence policies), rank ladders, the players' `stats` command, GMCP/MSDP and a Statistics Designer in the Studio.

## 0.10.0 — World Building Studio

[docs/STUDIO.md](docs/STUDIO.md): a browser-based graphical editor and administration tool (explorer, map editor, NPC, dialogue, quest, mechanism, economy and environment designers, drafts, undo/redo, review, publishing and rollback) on the same validation, permission, persistence and publishing services as the in-game commands.

## 0.9.0 — Autonomous world

[docs/AUTONOMY.md](docs/AUTONOMY.md): NPCs with needs, personalities, memory, relationships, knowledge and occupations deciding by utility; branching dialogue; a dynamic economy; interactive mechanisms and structures; regenerating resources and spreading environmental conditions. Measured: 10,000 NPCs and 25,700 rooms on 2 vCPUs at 19% CPU, loop p99 6 ms.

## 0.8.0 — Gameplay services

Draft-aware building commands, geography drafts and revisions, engine-run shops, factions and quests, large publishes as background jobs, per-NPC pace and guaranteed-shortest paths ([docs/WORLD_BUILDING.md](docs/WORLD_BUILDING.md)).

## 0.7.0 — World building

[docs/WORLD_BUILDING.md](docs/WORLD_BUILDING.md): a geography above areas (universes, worlds, continents, regions) with inherited environment, rules and restrictions; terrain; conditional, secret, temporary, destructible and dynamic exits; time, seasons and weather; NPC routines; maps; procedural generation; a draft-based building workflow.

## Up to 0.6 — Engine and hardening

The engine: single-threaded event loop, transactional JSON persistence with a write-ahead journal, durable acknowledgement, backups and crash recovery, hot reboot (copyover) with TLS players kept connected, Telnet with GMCP/MSDP/MSSP/MCCP2/MXP/MTTS/CHARSET/NAWS, TLS and WebSocket listeners, a browser client, Mudlet integration, scrypt passwords in worker processes, rate limits, a Landlock sandbox and content pinning ([docs/HARDENING.md](docs/HARDENING.md), [docs/CAPACITY.md](docs/CAPACITY.md): 4,000 concurrent players on 2 CPUs, p99 under 30 ms).
