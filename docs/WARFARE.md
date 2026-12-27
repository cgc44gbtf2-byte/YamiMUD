# Faction Warfare

Faction warfare (1.0.0) covers:
- organisations that players and NPCs belong to;
- diplomacy between them;
- formal wars fought over the territories of the [territory system](TERRITORY.md);
- objectives that are captured and besieged;
- contribution, supplies and NPC forces;
- rewards and consequences.

It is genre-independent and classless. Every faction type, diplomatic state, war rule, objective, reward, supply and formula is data from content packs or builders' records.

Warfare owns no land and fights no fights:
- **Land:** who holds a territory is the territory system's to say. A capture is a change of controller there, with method `conquest`.
- **Fighting:** hitting things is [combat](COMBAT.md)'s.
- **Money:** it belongs to the [economy](ECONOMY.md).
- **Property:** private property inside a territory stays its owners' when the land around it changes hands ([property](PROPERTY.md) never looks at warfare).

Without definitions, or with `warfare.enabled: false`, the system is dormant:
- no command works;
- nothing is saved;
- territory and combat behave exactly as without it.

## Contents

- [For players](#for-players)
- [Concepts](#concepts)
- [Commands](#commands)
- [Building wars](#building-wars)
- [DSL reference](#dsl-reference)
- [Hooks](#hooks)
- [Script API](#script-api)
- [Events](#events)
- [GMCP](#gmcp)
- [The Studio](#the-studio)
- [Configuration](#configuration)
- [Persistence, recovery and security](#persistence-recovery-and-security)
- [Performance](#performance)
- [Operations](#operations)
- [Extension points](#extension-points)
- [The example pack](#the-example-pack)
- [Limitations](#limitations)

## For players

**Factions.**
- `faction list` shows every faction and `faction join <name>` asks to join one. An open faction takes you at once.
- `faction create <name>` founds your own, if the world lets players found factions.
- A faction's ranks decide who may invite, recruit, promote, speak in diplomacy, declare war, surrender, or take from the treasury.

**Diplomacy.**
- `diplomacy` shows how your faction stands with every other.
- Making things better takes both sides: one proposes, the other accepts.
- Making things worse (rival, hostile) takes one.
- Alliances and friendships open trade and passage through each other's land. Pacts and ceasefires stop members fighting each other.

**War.**
- A war is declared with `war declare <faction>`. Both sides prepare, then fight, continuously or in scheduled windows.
- Walking into enemy land takes nothing. Its objectives must be taken and held. Depending on the objective, that means:
  - being there;
  - working it (`war capture`);
  - breaking its structure (`war siege`, or attacking it);
  - beating its garrison;
  - delivering supplies.
- Hold every objective of a territory long enough and the territory changes hands.
- Everything you do counts towards your contribution: fighting, taking damage while defending, healing, taking and defending objectives, delivering, repairing, scouting (`war contribution`). Rewards go to those who took real part.
- New factions are protected for a time, objectives of factions with nobody online can't be taken, and safe rooms stay safe.

The player help topic is `help warfare`.

## Concepts

### Factions

A faction is the territory system's controller `faction:<id>`. Warfare decides who belongs to it: the territory system asks for membership, rank, relations and agreements. A faction has one of three origins:

| Origin | Declared by | Members |
|---|---|---|
| content, NPC | a pack's `war_faction` or a `war_faction` record | NPCs through their prototype's `faction` field |
| content, hybrid | the same, with `open: true` or a faction type that admits players | NPCs and players |
| player | a player (`faction create`), where `war_policy player_factions` is on | players |

Each faction has:
- members and their ranks;
- applications and invitations;
- recruitment requirements;
- a treasury (an economy treasury account `war_<id>`);
- a headquarters (a room in land it holds);
- announcements, talk, supplies and a history of membership and events.

New player factions are protected from war for `protection.new_faction_hours`. Declaring a war ends your own protection.

**Ranks** have an id, a name, a level and permissions: `invite recruit kick promote demote ranks diplomacy declare_war surrender treasury supplies objectives announce headquarters settings dissolve`, or `*` for all of them. The default ranks are Leader (`*`), Officer, Member and Recruit; types and factions define their own. **Permissions never escalate.** Nobody may:
- give a rank at or above their own level;
- change the rank of someone at or above it;
- define a rank at or above it;
- grant a permission they don't hold.

The leader's rank passes only by `faction leader` or succession.

**Succession:** when a leader leaves, the highest-ranked, longest-serving member leads. A player faction left with nobody dissolves.

**Dissolution** (the leader, or staff):
- is refused while the faction is at war;
- abandons its territories;
- pays its treasury to whoever dissolved it, in one transaction;
- clears its diplomacy.

Recruitment requirements (`requires` on a faction or a type): `{standing: {faction: minimum}, stats: {stat: minimum}, role: <role>, condition: <hook id>}`.

### Diplomatic states

| State | Territory relation | Flags |
|---|---|---|
| neutral | neutral | |
| friendly | neutral | trade, passage; by agreement |
| allied | allied | trade, passage, resource_sharing, non_aggression, joins_wars; by agreement |
| rival | hostile | |
| hostile | hostile | npc_attack |
| at war | hostile | npc_attack, pvp; only a war sets it |
| ceasefire | neutral | non_aggression; by agreement; lapses after 48 h into hostile |
| non-aggression pact | neutral | non_aggression; by agreement |
| vassal | allied | trade, passage, non_aggression, joins_wars; directed (who is whose); by agreement |

Packs add their own states with `war_diplomacy_state` and configure the built-in ones.

How diplomacy feeds the rest of the game:
- **Territory:** the territory system sees each state's relation. Its agreements (`trade`, `passage`, `resource_sharing`, `non_aggression`) open the territory topics they always open.
- **Combat:** `non_aggression` stops members of the two factions from attacking each other. A duel both sides agreed to is still allowed.
- **NPCs:** `npc_attack` lets warfare's NPC units engage.

**Consent:** a state that improves the relation, or is marked `proposal`, needs the other side to accept. One that makes it worse is declared by one side. A proposal:
- lapses after `proposal_hours`;
- may be accepted, rejected or cancelled;
- may carry terms (`pay <amount>`), paid from the proposer's treasury in the same transaction as the acceptance, at most once.
- is checked in full before anything happens when it is accepted: both factions still exist, it has not lapsed, no war has begun between them since (only that war's own peace offer stands), the protection hooks allow it now, and the proposer's treasury can pay the terms. A refused acceptance moves no money and leaves the proposal standing. The payment and the new state (or, for a peace offer, the end of the war) are one unit: if anything in it fails, the payment is rolled back and the war, the diplomacy, the cooldowns and the objectives are put back exactly as they were, with no news given (no audit entries, events or faction history). The war's settlement, history and announcements follow only once the peace holds.

Timed states (`hours`) lapse into their `after` state.

### Wars

A war is fought under a **war rule**, a warfare model. The rule sets:
- who may declare it, what it costs, and the cooldown after it;
- how long sides prepare;
- when fighting happens: continuously, or in weekly windows in UTC;
- who may join;
- how it is won, surrendered, or ends by itself;
- its player-against-player rule;
- its rewards and consequences.

**Phases:** preparing → active ⇄ paused (outside a scheduled window) → ended.

**Sides:** attackers and defenders, each led by the faction that declared or was declared on.

**Allies:** a faction may join a side if its diplomatic state with that side's leader has `joins_wars` (allied, vassal) and the rule admits allies (`participation.allies`, `max_allies`). Against every foe on the other side, the checks of a declaration apply:
- its state with the foe must be one the rule's `declare.from` lists, so a pact, ceasefire, friendship or alliance with a foe keeps it out;
- no declaration cooldown may be running for the pair;
- the foe must not be under new-faction protection;
- it must not already fight that foe in another war;
- `protection.max_wars` and a pack's `war_protection` hooks (asked with `join`) apply.

It never fights beside a faction it is at war with. Joining ends its own new-faction protection.

**War zone:** the rule's `territories`, or every territory the defender holds. **Objectives:** the rule's own list, or every objective in the zone.

**Declaring is refused when:**
- the factions aren't in a state the rule lists in `declare.from` (default neutral, rival, hostile); a pact or alliance has to end first;
- the target is under new-faction protection;
- the pair fought within the cooldown;
- either side already fights `protection.max_wars` wars;
- the declarer has fewer than `declare.min_members` members;
- the target is too small (`protection.max_size_ratio`);
- a pack's `war_protection` hook refuses.

The declaration cost comes from the treasury unless `declare.treasury: false`.

**Victory** comes from whichever of these is met first:
- `victory.score`: points, from captures (the objective's `value`) and from holding objectives (`points` per minute);
- `victory.objectives`: a number or `all`, optionally held for `hold_minutes`;
- `victory.territories`: territories taken;
- a pack's condition hook.

At `max_hours` the side ahead wins (`expired`); a tie is a draw.

**Diplomacy under war:** while a war between two factions is being fought, their state is the war's. Nothing else replaces it until the war ends:
- no proposal, including one made before the war;
- no lapse;
- no staff setting.

Only peace for that war (`war peace`, `war ceasefire`, a peace proposal) ends it.

**Surrender** (when `surrender.allowed`, after `after_hours`, optionally paying `cost`) ends the war if the side's leader surrenders. An ally surrendering only withdraws. **Peace:** a peaceful state proposed during a war (`war peace`, `war ceasefire`, or `diplomacy propose`) is a peace offer, and accepting it ends the war.

**At the end:**
- diplomacy becomes the rule's `peace.state` (default ceasefire) for `peace.hours`, except between factions still at war with each other in another war (that war's state stands);
- the war's objectives are released: their holders stay, but captures under way, deliveries and anyone working them are cleared;
- the declaration cooldown starts;
- rewards and consequences are settled;
- NPC units stand down;
- the war goes into history.

### Objectives

An objective is a room with a kind: capture point, control point, command post, flag, stronghold, fortification, supply depot, resource installation, transport hub, strategic NPC, gate, wall, barrier, siege engine, or custom. Its **states**, which persist:

| State | Meaning |
|---|---|
| neutral | nobody holds it |
| controlled | held by a faction |
| capturing | a side is taking it |
| contested | both sides are there (progress stops) |
| disabled | its structure is breached |
| recovering | just taken (it can't change hands again for its cooldown) |
| protected | can't be taken (a safe room, a protected territory, or its own setting) |

Only objectives of wars being fought are looked at, once per tick. **One war per objective:** a war takes the objectives of its zone that no other war in progress fights over. With several wars over the same ground, the oldest war has an objective; only it captures and scores it, until it ends.

**Strategic NPCs** (`npc`): the objective tracks one instance. It adopts the one standing in its room, or its holder fields one (at most once per garrison respawn interval, or 5 minutes). A defeat captures the objective only if all of these hold:
- it is that instance (or, with none tracked, one in the room that the holder fields);
- it fell in the objective's room;
- it fell during a fought war in which the objective is in play;
- every capture rule holds: protection, safe rooms, the cooldown, offline protection and the objective's requirements (occupation by someone of the side, interaction, combat).

A capture happens once per change of hands: a repeated defeat, or a second capture for the same holder, changes nothing and publishes nothing.

**Requirements** (`requires`, several allowed; occupation by default):

| Requirement | Means |
|---|---|
| occupation | someone of the side is there (counted on the tick) |
| interaction | someone keeps working it: `war capture`, renewed by staying |
| combat | no garrison left alive there, and its structure (if any) breached |
| delivery | the capturing faction has delivered its `supplies` (`war deliver`) |
| custom:<hook> | a pack's `war_condition` hook says yes |

**Capture rate:** progress builds at `1 / capture_seconds` per second, multiplied by:

| Factor | Effect | Rule setting (`capture`) |
|---|---|---|
| presence | +25% per extra fighter, at most double | `presence` |
| structures | halved while a structure stands | `structures` |
| supplies | `shortage_factor` while the faction is short | `supply` |
| stability | from 1.5 (unstable land) to 0.5 (stable land) | `stability` |
| population | √(defenders online ÷ attackers online), between 0.5 and 1.5 | `war_policy protection.imbalance` |

A pack's `war_capture_formula` (named by `capture.formula`) replaces the arithmetic. With no challenger, progress falls back, faster when defenders are there.

**Blocked** captures show why (`war objectives`, GMCP, Studio):
- offline protection: the holder isn't an NPC faction and has nobody online and no garrison;
- too few defenders or attackers online (`participation.min_defenders`, `min_attackers`);
- unmet requirements.

### Territory capture

A side that holds every objective of a territory, except those with `holds_territory: false`, for the rule's `capture.duration` minutes takes the territory. It goes through the territory system:
- `set_controller!` with method `conquest`, then the state `occupied`;
- stability −10;
- the territory's own history and audit record it.

The territory's first holder taking it back liberates it. **Entering a territory alone never transfers it.** Private property inside is never touched.

### Siege

An objective with `durability` has a structure (a gate, a wall, a barrier). Ways to wear it down:
- combat damage to its structure entity (an entity with the property `war_objective` naming it);
- `war siege <objective> <equipment>` with an item whose prototype or properties give `siege_damage` (and optionally `siege_uses`), once per tick per person.

Only the holder's enemies may damage it, during a fought war.

At zero the structure is breached: the objective is disabled. After `recover_seconds` (if set) it stands again at a quarter. While a gate (an objective with `exit`) stands, its exit is held against the holder's enemies; breached, they pass. The exit itself is never changed.

Maintaining structures:
- **Repair** (`war repair`), by the holder or allies, costs the objective's `repair` materials and the logistics `repair_cost`. It restores 10%.
- **Fortify** (`war fortify`, rank permission `objectives`) raises the maximum by 10%, up to twice the design. It costs `reinforce_cost`.

### Contribution

Contribution kinds: `damage defense_damage healing support capture defense delivery repair logistics reinforcement reconnaissance operation kill custom`.

Where each comes from:
- **Combat events:** damage dealt; damage taken in an objective your faction holds; defeats of enemies; supporting actions (an action of category `heal`, `support`, `buff`, `restore` or `cure` on allies).
- **The capture engine:** capturing; defending (being at a contested objective, or pushing progress back).
- **Logistics:** handing in supplies; delivering them.
- **Siege:** repairs and fortification.
- **Scouting:** `war scout` in the war zone, once a minute per room.
- **Content:** `api.warfare.record_contribution`.

Kills are one kind among many. Weights come from `war_policy contribution.weights`, overridden per rule.

**Battlefield kinds** (`damage`, `defense_damage`, `healing`, `support`, `kill`) count only while the war is being fought, and only on its battlefield: its zone and the rooms of its objectives, or anywhere with the rule's `pvp.zone: everywhere`. Defending damage counts in an objective of that war that the defender's faction holds.

**Healing** is credited to the healer who did it, for what the ally's vital resource actually regained (topping up someone already whole counts for nothing). A restoration counts only when:
- it names its healer (`by:` on the resource change, as for party credit: `api.rpg.restore(ally, :health, n, by: healer)`);
- the healer is carrying out a healing ability (category or kind `heal`, `healing`, `restore`, `cure`) aimed at that ally at that moment (while the ability's `combat_action_performed` or `combat_action_completed` event is dispatched);
- the ally is not the healer.

Regeneration, potions, self-healing and what other actors restore count for nothing. A companion's healing is its controller's.

**Other support** (buff, support) counts only for an ally who is fighting or faces an enemy in the room.

**Several wars at once:** damage and kills go to the war between those two factions. Healing and support go to the war the two allies fight together, on whose battlefield the ally stands. Where several such wars meet, the war is the one whose enemies the ally is fighting, else the one whose enemies are in the room, else the one this room is an objective of; if that still leaves more than one, nothing is credited. `record_contribution` without `war:` credits the only war the character fights, or the one whose battlefield they stand on; when that is still ambiguous it credits nothing rather than the wrong war. Nothing is credited for nothing (a zero amount).

**Anti-farming:**
- the same target counts at most `same_target_max` times in `same_target_seconds`;
- each kind has diminishing returns: points shrink as that kind's recent total passes `soft_cap`, which decays with `half_life`.

**Eligibility** for rewards: `min_score` points and `min_minutes` between first and last contribution. `war contribution`, `war rankings` and the Studio show it.

### Logistics

A faction's supplies are counts per supply kind (`war_supply`).

**In:**
- **Items handed in** (`faction deposit <item>`) at a supply depot the faction holds, or at its headquarters. The item is used up first, then counted, in one change, so nothing is duplicated.
- **Territory yield:** territories the faction holds produce supplies (`generated`, per hour, by territory id or tag).

**Out:**
- reinforcements (a garrison's `supply`/`amount`, or `reinforce_cost`);
- repairs (`repair_cost`);
- fortification;
- deliveries to objectives that need them;
- the upkeep of each objective held during a fought war (`objective_upkeep`, per hour).

A faction that can't pay upkeep is **short**: its captures slow down by `shortage_factor`, and it hears about it.

A pack turns all of this off with `war_policy logistics: { enabled: false }`, or changes any cost. A pack's `war_supply_rule` can change or waive a cost.

### NPC forces

| Behaviour | How |
|---|---|
| garrisons | an objective's `garrison` (`proto`, `count`, `respawn_seconds`, `supply`, `amount`) is kept up for its holder while a war is fought |
| patrols | an objective's `patrol` rooms are walked by one of its garrison, a step per tick |
| assaults | an NPC faction on the attacking side sends units from its headquarters to enemy objectives (they count as presence) |
| reinforcements | each unit costs supplies where logistics are on |
| retreat | below `npc.retreat_below` percent health a unit falls back home and withdraws |
| targeting | units engage enemies who come into their room, and those they walk in on, through `combat.engage` |

Limits come from `war_policy npc`: `max_units` overall, `max_per_objective`, `max_patrols`, and `max_moves_per_tick`. Paths are short breadth-first searches through exits (at most 2000 rooms), cached. A pack's `war_tactic` chooses a unit's next room, or holds or retreats it. NPC factions have no offline protection: their soldiers never log out.

### Rewards and consequences

A rule's `rewards` name reward tables (`war_reward`) for these groups:
- `winners` and `losers` (eligible contributors on each side);
- `participants` (everyone with any contribution);
- `contributors` (everyone eligible);
- `top` (the three highest).

An entry's own `who` picks a different group. Entry types:

| Type | Effect |
|---|---|
| reputation | standing with a faction (the recipient's, or `faction`) |
| currency | money (`amount`, `currency`) |
| item, material | `count` × `item` into the recipient's inventory |
| title | a title (character property `titles`) |
| achievement | an achievement (property `achievements`, event `war_achievement`) |
| discount | a character flag (`flag`, default `war_discount_<faction>`): shops grant discounts with the requirement `flag:<id>` |
| resource_access | a territory permit (`topic`, `hours`) in the war zone |
| treasury | money into each winning (or losing) faction's treasury |
| territory_stat | a statistic of the faction's territories in the zone |
| supply | supplies for the faction |

A rule's `consequences` fall on the losers, or the winners with `on: winners`:

| Type | Effect |
|---|---|
| territory_loss | their territories in the zone go to the winners' leader |
| treasury_penalty | `percent` or `amount` of their treasury to the winners |
| occupation | the zone's territories the winners hold become occupied |
| stability | a statistic of their territories changes |
| reparations | `amount` a day for `days`, each installment at most once |
| surrender_terms | a diplomatic `state` (default vassal) with the winners |
| reputation | their members' standing with the winners changes |

Nothing takes character progression away unless a pack writes an entry that does.

**Reliability:**
- **Once only:** every grant and consequence has a one-time id, recorded in the war only once it has succeeded, and in the ledger for money. A crash, a restart or a second settlement pays nothing twice. A character also remembers the rewards they have had (`war_rewards`).
- **Failures:** a grant that fails (an exception, a missing prototype, an economy refusal) is kept in the war with its error (`settle_failures`). The settlement stays open (no `settled`), and `war_settlement_failed` is published.
- **Retries:** the tick retries an open settlement, backing off from 30 seconds to an hour, until everything is done. Recipients are fixed at the first attempt.
- **Restarts:** the war's file holds what was paid and what failed, so a restart, a hot reboot or a crash in the middle resumes the settlement on the next tick.
- **Items:** item rewards are all or nothing. The prototype is checked first, and any copies made before a failure are taken back.
- **Absent characters:** grants for characters who are offline go to a persistent waiting list. They are granted when the character logs in (and retried every 12 ticks while they are online). A grant is removed from the list only once it has succeeded; a failed one stays, with its attempts counted.
- **Consequence operations:** each operation of a consequence has its own completion id, kept in the war (`consequence_ops`) once it has succeeded: one per territory handed over or occupied, per faction's penalty, reparations or terms, per territory whose statistic changes, and per member whose reputation changes. A retry, a restart or a second settlement runs only what is not done, so nothing is applied twice or left half done. No error is swallowed: a failed operation is raised after the others have been tried, and the consequence stays open. A ledger error is never taken for an empty treasury. Members who are away get their reputation change when they come in (the waiting list).
- **Fixed recipients:** who and what a consequence falls on is fixed at its first attempt and kept in the war (`consequence_targets`): the factions on each side, the losers' members (for reputation), the territories they held (for statistics and for handing over) and each faction's penalty sum. A retry after characters have left or joined a faction, territories have changed hands or a treasury has changed falls on the same ones, for the same sums. A territory that has meanwhile passed out of the losers' hands is not taken from its new holder.
- **Reparations:** an installment the treasury cannot pay is missed, as the terms say (`war_reparations_missed`). An installment that fails for any other reason is kept with its error and tried again five minutes later, under the same one-time id.
- **Resource access:** these rewards are granted as a system (the territory system's `grant_permit!` with `force: true`), with no governor's authority needed.

### Protection and balancing

| Safeguard | Setting |
|---|---|
| new faction protection | `protection.new_faction_hours` (a faction's own `protected_hours`) |
| protected territories | objectives in a territory in the state `protected` can't be taken (`protection.protected_territories`) |
| safe zones | objective rooms flagged `safe` (or `protection.safe_flag`) can't be taken, and war never lifts PvP there |
| optional PvP | a rule's `pvp.enabled`; `war_policy war_pvp` |
| offline protection | `protection.offline` |
| minimum attackers and defenders | rule `participation.min_attackers`, `min_defenders` |
| population imbalance | `protection.imbalance` |
| capture cooldowns | an objective's `cooldown_seconds`, else `protection.capture_cooldown` |
| declaration cooldowns | rule `declare.cooldown_hours`, else `protection.declare_cooldown_hours` |
| anti-griefing | `protection.max_wars`, `protection.max_size_ratio`, consent for better relations, the declare-from rule, `war_protection` hooks |
| anti-farming | see [Contribution](#contribution) |
| disconnects | a character who logs out stops working objectives at once and still counts as present for `protection.logout_grace` seconds; nothing punishes leaving |
| alliance limits | rule `participation.allies`, `max_allies`; never against an ally |

**PvP:** war lifts only the server's default no-PvP rule, and only between players of factions at war, in a war being fought, inside the war zone (or everywhere with `pvp.zone: everywhere`). The following still win, as do combat's own checks:
- `nopvp` rooms and areas;
- safe rooms;
- territory `pvp` and `combat` policies.

## Commands

| Command | Words |
|---|---|
| `faction` | (yours), `info [faction]`, `list`, `create <name> [type:<id>]`, `join <faction>[: message]`, `invite <player>`, `accept <faction>`, `decline <faction>`, `applications`, `approve <name>`, `reject <name>`, `leave`, `kick <member>`, `promote <member> <rank>`, `demote <member> <rank>`, `rank define <id> <level> [perm,...] [name]`, `rank remove <id>`, `ranks`, `leader <member>`, `members [faction]`, `treasury [deposit|withdraw <amount>]`, `hq [set]`, `announce <text>`, `say <text>`, `history`, `supplies`, `deposit <item>`, `dissolve confirm` |
| `diplomacy` (`diplo`) | (status), `states`, `proposals`, `propose <faction> <state> [<n>h] [pay <amount>]`, `accept <id>`, `reject <id>`, `cancel <id>` |
| `war` (`wars`) | (list), `info <war>`, `declare <faction> [rule:<id>]`, `join <war> [attackers|defenders]`, `surrender [war]`, `peace [war] [state]`, `ceasefire [war]`, `objectives [war]`, `capture [objective]`, `siege <objective> <equipment>`, `repair [objective]`, `fortify [objective]`, `deliver <supply> <amount> [objective]`, `supplies`, `contribution [war]`, `rankings [war]`, `history`, `territory`, `scout`, `rules` |
| `waradmin` (admin) | `end <war> <outcome> [side]`, `objective <id> <owner|none> [state]`, `relation <a> <b> <state>`, `supply <faction> <kind> <amount>`, `dissolve <faction>`, `tick`, `validate`, `audit [n]` |

`faction:<id>` anywhere in a `faction`, `diplomacy` or `war` command picks which of your factions acts. The command names and aliases are configurable (`warfare.commands`, `warfare.aliases`). Every staff change is audited.

## Building wars

1. Declare territories, as the [territory system](TERRITORY.md) describes, with faction controllers.
2. Declare factions (`war_faction`) with headquarters, and faction types (`war_faction_type`) if players may found factions.
3. Declare objectives in those territories' rooms:
   - capture points for occupation;
   - control points for interaction;
   - gates and walls with `durability`, `repair` and `exit`;
   - strongholds with a `garrison`;
   - depots with `depot: true`.
4. Declare supplies (`war_supply`) and the items that count as them.
5. Declare a war rule (`war_rule`): its zone, preparation, schedule, victory, rewards, consequences and peace.
6. Optionally:
   - relations between content factions (`war_relation`);
   - diplomatic states of your own (`war_diplomacy_state`);
   - a `war_policy`.

Records with the same names (`war_faction_type`, `war_faction`, `war_diplomacy_state`, `war_relation`, `war_rule`, `war_objective`, `war_reward`, `war_supply`, `war_policy` with id `default`) add, change or disable (`enabled: false`) what packs declare. They are edited in the Studio through the geography draft, with review, publishing and rollback. Problems are reported (unknown references, two objectives in one room, a relation set to war...) and the definition is left out rather than failing the game.

## DSL reference

```ruby
war_faction_type :company, name: "Company", player: true, max_members: 60, cost: { amount: 100 },
                           ranks: [{ id: "captain", name: "Captain", level: 100, permissions: ["*"] }, { id: "hand", level: 1 }]
war_faction :wardens, name: "The Wardens", type: :host, npc: true, open: true, hq: "front:camp_north",
                      requires: { standing: { wardens: 100 } }, max_members: 300, protected_hours: 0
war_diplomacy_state :truce, name: "Truce", relation: :neutral, non_aggression: true, proposal: true, hours: 24, after: :rival
war_relation :old_feud, a: :wardens, b: :reavers, state: :rival
war_rule :border_war, preparation_hours: 1, max_hours: 72, schedule: { windows: [{ days: [5, 6], from: "18:00", to: "23:00" }] },
                      declare: { cost: { amount: 100 }, min_members: 3, cooldown_hours: 24, from: %w[rival hostile], max_active: 5 },
                      territories: %w[the_ford], participation: { min_attackers: 2, min_defenders: 1, allies: true, max_allies: 2 },
                      victory: { score: 1000, objectives: "all", hold_minutes: 30, territories: 1 },
                      surrender: { allowed: true, after_hours: 2, cost: { amount: 50 } }, pvp: { enabled: true, zone: "war_zone" },
                      capture: { duration: 5, formula: :steady }, contribution: { min_score: 10, weights: { kill: 2 } },
                      rewards: { winners: :spoils, contributors: :pay, top: :honours },
                      consequences: [{ type: :treasury_penalty, percent: 10 }, { type: :reparations, amount: 20, days: 7 }],
                      peace: { state: :ceasefire, hours: 48 }
war_objective :bridge, name: "the Bridge", kind: :capture_point, room: "front:bridge", territory: :the_ford,
                       requires: %w[occupation], capture_seconds: 120, points: 5, value: 100, cooldown_seconds: 300
war_objective :gate, kind: :gate, room: "front:gate", exit: "east", durability: 300, repair: { "front:timber" => 1 },
                     requires: %w[combat], recover_seconds: 1800, holds_territory: false
war_objective :keep, kind: :stronghold, room: "front:keep", garrison: { proto: "front:guard", count: 3, respawn_seconds: 300,
                     supply: "rations", amount: 1 }, patrol: %w[front:keep front:yard], structure: "front:keep_door"
war_reward :spoils, entries: [{ type: :currency, amount: 50 }, { type: :title, title: "of the Ford" }]
war_supply :rations, name: "Rations", unit: "crate", items: { "front:ration_crate" => 10 }, generated: { river: 6 }, max: 5000
war_policy tick: 10, player_factions: true, creation_cost: { amount: 100 }, max_factions_per_character: 1,
           protection: { new_faction_hours: 48, offline: true }, npc: { max_units: 200 },
           logistics: { objective_upkeep: { rations: 1 }, reinforce_cost: { rations: 2 } }
```

Each kind also has `configure_<kind>` and `remove_<kind>`. The fields and their types are in the Studio's record forms (`/api/warfare/defs` → `record_types`). Ranks are `{id, name, level 0-1000, permissions}`.

## Hooks

Hooks are trusted pack code; builders never run code. Each hook is named and chosen by name in data where there may be several.

| DSL | Called with | Returns |
|---|---|---|
| `war_capture_formula(:id) { \|objective, ctx, api\| }` | the objective, {side, present, defenders_online, attackers_online, supplied, durability, max_durability, base} | progress per second |
| `war_contribution_formula(:id) { \|kind, amount, ctx, api\| }` | {weight, recent, points, war} | points |
| `war_victory_condition(:id) { \|war, api\| }` | the war's view | `"attackers"`, `"defenders"`, `"draw"` or nil |
| `war_protection(:id) { \|a, b, what, api\| }` | factions, and what is asked (`declare`, `capture:<objective>`, `diplomacy:<state>`) | nil, false or a reason |
| `war_condition(:id) { \|character, faction, what, api\| }` | recruitment, founding, `custom:` requirements | true, false or a reason |
| `war_supply_rule(:id) { \|faction, why, cost, api\| }` | a cost about to be paid | a changed cost, or false to waive it |
| `war_structure(:id) { \|objective, event, data, api\| }` | `damaged`, `breached`, `repaired`, `fortified`, `captured` | (ignored) |
| `war_participant(:id) { \|character, what, api\| }` | (1.0.26) someone about to count at an objective: `presence`, `capture`, `fortify` or a contribution's kind | nil, or why not: they are not counted present, earn no contribution, and are told the reason if they asked |
| `war_tactic(:id) { \|npc, unit, api\| }` | an NPC unit | a room id, `:hold`, `:retreat` or nil |

## Script API

`api.warfare` is the system. These are the methods meant for packs and scripts:

| Method | Returns |
|---|---|
| `api.warfare.active?` | whether warfare runs |
| `api.warfare.faction(id)`, `api.warfare.find_faction(word)`, `api.warfare.factions` | faction documents |
| `api.warfare.factions_of(character)`, `api.warfare.member_of?(character, faction_id)` | membership |
| `api.warfare.state_between(a, b)`, `api.warfare.at_war?(a, b)`, `api.warfare.hostile?(a, b)` | diplomacy |
| `api.warfare.enemies?(a, b)` | whether two actors are on opposite sides of a war being fought |
| `api.warfare.live_wars`, `api.warfare.war(id)`, `api.warfare.war_view(war)` | wars |
| `api.warfare.objective_def(id)`, `api.warfare.objective_brief(definition)`, `api.warfare.objectives_at(room)` | objectives |
| `api.warfare.record_contribution(character, kind, amount, target: nil, war: nil)` | points credited (0 when the war is ambiguous) |
| `api.warfare.add_supplies!(faction, kind, amount, why:)` | supplies |
| `api.warfare.register_structure!(id, attrs)`, `api.warfare.unregister_structure!(id)` | run-time objectives (construction) |
| `api.warfare.simulate(objective_id, attackers:, defenders_online:)` | a capture forecast |
| `api.warfare.stats_h` | counters |

Conditions in content come from the hooks above and from the faction standing requirements the gameplay system already has (`faction:<id>>=<n>`). Rewards set flags that quests, dialogue and shops test (`flag:<id>`).

## Events

Every event can be subscribed to with `on :<event> do |e| ... end`.

| Event | Payload |
|---|---|
| `war_faction_created` | faction, name, by, origin |
| `war_faction_dissolved` | faction, by, why |
| `war_application` | faction, character, message |
| `war_invitation` | faction, character, by |
| `war_member_joined` | faction, character, how |
| `war_member_left` | faction, character_id, name, how |
| `war_rank_changed` | faction, character_id, from, to, by |
| `war_leader_changed` | faction, from, to, how |
| `war_announcement` | faction, by, text |
| `war_treasury_changed` | faction, amount, currency, by |
| `war_diplomacy_proposed` | proposal, from, to, state, by, war |
| `war_diplomacy_changed` | a, b, from, to, by |
| `war_diplomacy_rejected`, `war_diplomacy_cancelled` | proposal, from, to, state, by |
| `war_diplomacy_expired` | proposal, from, to, state |
| `war_declared` | war, attackers, defenders, rule, by, starts |
| `war_started` | war |
| `war_phase_changed` | war, from, to |
| `war_joined` | war, faction, side, by |
| `war_surrendered` | war, faction, by, whole_side |
| `war_ended` | war, outcome, winner, winners, losers, why |
| `war_objective_state_changed` | war, objective, from, to, owner |
| `war_objective_captured` | war, objective, faction, from, side |
| `war_objective_damaged` | war, objective, amount, durability, by, how |
| `war_objective_repaired` | war, objective, amount, durability, by |
| `war_objective_fortified` | war, objective, amount, max, durability, by |
| `war_territory_captured` | war, territory, faction, from, liberated |
| `war_structure_registered` | objective, by |
| `war_contribution` | war, character, kind, points, total |
| `war_reward_distributed` | war, winner, recipients |
| `war_settlement_failed` | war, failed (the grants still open), attempt |
| `war_achievement` | character, achievement, war |
| `war_consequence` | war, type, side |
| `war_reparations_missed` | from, to, amount |
| `war_supply_changed` | faction, supply, amount, total, why, by |
| `war_shortage` | faction, objective, war |
| `war_npc_spawned` | war, faction, objective, npc, role |
| `war_npc_retreated` | npc, faction, objective |
| `war_npc_withdrawn` | npc_id, faction, objective |

Territory changes caused by war also publish the territory system's own events (`territory_claimed` with method `conquest`, `territory_state_changed`).

## GMCP

| Package | When | Data |
|---|---|---|
| `War.Faction` | login, joining, leaving | id, name, rank, permissions, members, supplies (or {}) |
| `War.Status` | login, declarations, phase changes, the end | wars: [{id, name, phase, side, attackers, defenders, score, captures, starts, ends_by, fighting, outcome, winner}] |
| `War.Objectives` | entering or leaving an objective's room, state changes | room, objectives: [{id, name, kind, state, owner, owner_name, progress, capturer, durability, max_durability, blocked, requires, war}] |
| `War.Territory` | with War.Objectives | room, territories: [{id, name, state, controller, faction, war, pending, objectives}] |
| `War.Contribution` | when yours changes (once per tick at most) | wars: [{war, total, by, eligible}] |

Updates are gathered during a tick and sent once per character. `war_policy protocol: false` turns them off.

## The Studio

The **Faction Warfare** workspace is under *Organizations and warfare* (see [STUDIO.md](STUDIO.md)). Builders read it; admins change things.

| View | What |
|---|---|
| Wars | each war in progress: sides, score, territories, objectives, its end; details (objectives, contribution ranking, log); End… (admins, confirmed) |
| Objectives | every objective: state, holder, capture progress and structure bars, why a capture is blocked; Set… (admins) |
| Factions | members, ranks and permissions, applications, diplomacy, history, treasury, supplies; Dissolve… (admins, confirmed) |
| Diplomacy | relations other than neutral, proposals; Set a relation… (admins) |
| Logistics | supplies of every faction, shortages; Adjust… (admins) |
| History | finished wars, faction and fighter rankings |
| Simulation | how long a capture takes under given numbers, with this world's formulas (nothing changes) |
| Definitions | the policy, hooks, and every definition (live, or the geography draft) with + new from templates and Edit (records, through the draft) |
| Validation | missing rooms, territories, prototypes, exits; ranks; leaderless factions |
| Audit | every change with who made it (admins) |

Endpoints (`/api/warfare/...`):
- **Builders:** `defs`, `overview`, `faction`, `war`, `history`, `validate`, `simulate`.
- **Admins:** `audit` and `admin` (`POST`; actions `tick`, `end_war`, `objective`, `relation`, `supply`, `dissolve`).

Every write is checked on the server and audited as `Studio:<account>`.

## Configuration

| Setting | Default | |
|---|---|---|
| `warfare.enabled` | `true` | false: keep everything saved but switch the system off |
| `warfare.commands` | `{}` | rename commands: {war: conflict, faction: guild} |
| `warfare.aliases` | `{}` | extra aliases |

The rest is the pack's `war_policy` (or the record `war_policy/default`):

| Setting | Default | |
|---|---|---|
| `tick` | 10 | seconds between warfare ticks |
| `player_factions` | true | players may found factions |
| `creation_cost`, `creation_requires` | none | founding a faction |
| `max_members` | 200 | members per faction (a type or faction may say otherwise) |
| `max_factions_per_character` | 1 | |
| `invite_hours`, `proposal_hours` | 72, 48 | lifetimes |
| `protection` | see [Protection and balancing](#protection-and-balancing) | new_faction_hours 24, offline true, safe_flag safe, min_attackers 1, min_defenders 0, imbalance true, capture_cooldown 300, declare_cooldown_hours 24, max_wars 3, max_size_ratio 0 (off), protected_territories true, logout_grace 60 |
| `contribution` | see [Contribution](#contribution) | weights, half_life 3600, soft_cap 200, same_target_seconds 120, same_target_max 3, min_score 10, min_minutes 0 |
| `npc` | see [NPC forces](#npc-forces) | enabled, max_units 200, max_per_objective 6, max_moves_per_tick 50, max_patrols 40, retreat_below 25, engage true |
| `logistics` | enabled | shortage_factor 0.5, objective_upkeep {}, reinforce_cost {}, repair_cost {} |
| `war_pvp` | true | war may lift the default no-PvP rule |
| `announce`, `protocol` | true | messages to members; GMCP |
| `staff_role` | admin | who counts as staff in warfare |
| `history_size`, `audit_size` | 200, 5000 | per faction; overall |
| `default_rule` | the first rule | the rule `war declare` uses without `rule:` |

## Persistence, recovery and security

Files, under the data directory:
- `warfare/factions/<id>.json`: one faction;
- `warfare/wars/<id>.json`: one war, with its contribution and rewards paid;
- `warfare/state.json`: diplomacy, proposals, cooldowns, objectives, NPC units, structures, pending rewards, reparations;
- `warfare/history.json` and `warfare/audit.json`.

Every change is queued into the world's next snapshot, which is written as one journaled transaction. A capture, the territory it moves and the money it costs land together, and after a crash the world comes back to one consistent moment. Hot reboots keep everything; objective progress and contribution carry on.

| Risk | Guard |
|---|---|
| duplicate rewards | a one-time id per grant, recorded only after it succeeded; ledger op ids for money; the character's own record; pending grants for absent characters |
| failed or partial rewards | kept open and retried (also after a restart); item grants all or nothing |
| conflicting wars | one war per objective; no peace imposed on factions still at war elsewhere; territories fought over in another war are not handed over by a consequence; diplomacy locked during a war |
| resource duplication | items are destroyed before supplies are counted; supply spending is all or nothing |
| unauthorized declarations | rank permission `declare_war`, checked on the server for commands, the script API and the Studio |
| permission escalation | rank rules (see [Factions](#factions)); Studio writes need admin |
| ownership corruption | territories change only through the territory system's own transitions; property is never touched |
| transactions | treasury payments, penalties, treaty terms and rewards run in economy units (`atomic`) |
| interrupted operations | captures are tick-based state, not sessions; a logout clears interaction and starts the grace |

## Performance

Only wars in progress and their objectives are visited, once per tick. There is no world-wide scan:
- presence is read from the objective's room;
- rooms → objectives and characters → factions are indexed;
- per-tick results (who is online, an actor's factions) are computed once per tick;
- GMCP is batched per tick;
- NPC work is capped (see [NPC forces](#npc-forces));
- NPC paths are cached.

`bin/bench-warfare [players] [wars] [npc_units] [ticks]` measures the tick and the move path. On the development machine, with every player crowded into the front's seven rooms (the worst case: every objective contested by hundreds):

| Load | Tick median | p95 | Move into an objective's room |
|---|---|---|---|
| 1,000 players, 18 factions, 8 wars, 200 NPC units | 18 ms | 20 ms | 0.06 ms |
| 3,000 players, 42 factions, 20 wars, 600 NPC units | 97 ms | 124 ms | 0.11 ms |

With the default 10-second tick, that is under 1% and about 1% of one core.

## Operations

- **Switching off:** `warfare.enabled: false` keeps every file and leaves territory and combat untouched. Removing the pack does the same.
- **Monitoring:**
  - `waradmin validate` and the Studio's Validation view after content changes;
  - `waradmin audit` and the Studio's Audit view for changes;
  - `stats_h` (`last_tick_ms`) for load.
- **Stuck wars:** `waradmin end <war> <outcome> [side]` settles them normally (rewards once, consequences once).
- **Ownership mistakes:** `waradmin objective` resets an objective. Territory holders are fixed with `territoryadmin assign`, which is audited.
- **Backups:** warfare files are part of the world's data directory and of every backup.

## Extension points

**Construction and base building** call these:
- `register_structure!(id, attrs)` adds an objective at run time, with the objective fields: a wall, a camp's command post. It persists and is indexed like a declared one.
- `unregister_structure!(id)` removes it.
- `war_structure` hooks hear what happens to structures.

**Other extension points:**
- capture, contribution and victory formulas, protections, supply rules and NPC tactics are hooks (see [Hooks](#hooks));
- new diplomatic states are data.

## The example pack

`warfare` ([content/warfare/pack.rb](../content/warfare/pack.rb)) is The Contested Front:
- two rival factions, the Ashford League and the Vale Compact;
- Stonebridge, a contested territory, with five objectives:
  - the Ford, a capture point;
  - the Watchpost, worked by interaction;
  - Stonebridge Gate, with a structure, repaired with timber and broken with a battering ram;
  - Stonebridge Keep, with a garrison paid in rations;
  - the Supply Depot;
- a border war rule with rewards (spoils, service pay, honours, a merchants' discount flag) and consequences (a treasury penalty, lost stability);
- a negotiated ceasefire at the end, and a pack-defined truce.

It works with any other packs.

## Limitations

- Siege damage from combat needs the structure to be an entity the combat system can hit. The pack's gate is damaged with `war siege` and a battering ram.
- Contribution for healing comes from healing abilities whose scripts name the healer (`by:`) when they restore; for other support, from combat actions of support categories. Healing outside the combat system is credited through `record_contribution`.
- NPC assaults start from a faction's headquarters and take one objective at a time.
- Scheduled windows are in UTC.
