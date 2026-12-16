# Achievements, titles, records and leaderboards

*(1.0.0)* The engine keeps count of what characters do, and a game decides what that is worth.

- A **record** is a number kept for a character: opponents defeated, rooms travelled, money earned.
- An **achievement** is a goal, met by records, statistics, other achievements or staff's judgement. Its rewards are given exactly once.
- A **title** is a name worn with a character's own. It changes no statistic unless its definition says so.
- A **leaderboard** ranks characters, accounts or factions, from a cache, a page at a time.
- The **hall of fame** remembers world-firsts, unique feats, who holds a record and who held it before, each season's best, and characters who are gone.

The system is pure Ruby, optional, classless and genre-independent. Every category, record, achievement, title, leaderboard and season is a definition. Without definitions it is dormant, and a game behaves exactly as it did without it.

**It owns no fighting, money or land.** It listens to the engine's events, and pays rewards through the systems that own them: the [economy](ECONOMY.md) issues money with one-time ids, the world makes items, [statistics](RPG.md) take modifiers, [companions](COMPANIONS.md) grant companions.

## Contents

- [For players](#for-players)
- [Enabling](#enabling)
- [Records](#records)
- [Achievements](#achievements)
- [Rewards](#rewards)
- [Titles](#titles)
- [Leaderboards](#leaderboards)
- [Seasons](#seasons)
- [The hall of fame](#the-hall-of-fame)
- [Staff: giving, reviewing, taking back](#staff-giving-reviewing-taking-back)
- [Commands](#commands)
- [DSL reference](#dsl-reference)
- [Hooks](#hooks)
- [Script API](#script-api)
- [Events](#events)
- [GMCP](#gmcp)
- [The Studio](#the-studio)
- [Configuration](#configuration)
- [Persistence and security](#persistence-and-security)
- [Performance](#performance)
- [The example pack](#the-example-pack)
- [Limitations](#limitations)
- [Tests](#tests)

## For players

- `records` shows what is on record for you: for all time, this week, this month and, while a season runs, this season.
- `achievements` shows what there is to earn. `achievements progress` and `achievements completed` narrow it; `achievement <name>` shows what one asks and gives.
- `titles` lists the titles you hold. `title equip <name>` wears one with your name, and `title unequip` takes it off.
- `leaderboards` lists the standings and where you are. `leaderboard <name> [page]` shows one. `leaderboards privacy on` keeps you off all of them.
- `halloffame` shows what the world remembers.

`help achievement basics` says the same in the game.

## Enabling

Add the `achievements` pack to `game.content_packs`, or declare definitions of your own in a pack or as records in the Studio. The system wakes when at least one definition of its kinds exists.

```yaml
achievements:
  enabled: true     # false: keep everything on record, switch the system off
  commands: {}      # rename a command: {achievements: feats, leaderboards: standings}
  aliases: {}       # extra aliases: {halloffame: [legends]}
```

Dormant, it subscribes to no event, saves nothing, and its commands say "Nothing is kept on record in this world."

## Records

A record is declared with `record_stat`. It names a built-in **source**, lists what to **track**, or has neither (then only scripts and staff move it).

```ruby
record_category :combat, name: "Combat"
record_stat :foes_defeated, name: "Opponents defeated", category: :combat, source: :kills, regional: true
record_stat :best_companion, name: "Highest companion level", source: :companion_level, aggregate: :max
record_stat :fish, name: "Fish caught", unit: "fish",
            track: [{ event: :fish_caught, who: :angler, amount: :count, where: { kind: %w[trout pike] } }]
```

**Each value is kept several ways at once:**

- for the character, and for their account (the sum of its characters);
- for the factions they belong to, with `faction: true`;
- for all time, this week (ISO week, UTC), this month and this season;
- by the area it happened in, with `regional: true`.

| Field | Meaning |
|---|---|
| `source` | a built-in source (below), or a pack's `record_source` hook (then `events:` lists the events to hear) |
| `track` | `[{event:, who:, amount:, where:, unique:, region:}]`: the payload key of the character (default: `actor`, `character`, `owner`, `by`, `entity`, `buyer`), a number or a payload key for the amount (a list counts its size), payload values that must match, and a payload key counted once ever |
| `aggregate` | `sum` (default), `max` (the best value) or `last` |
| `visibility` | `public`, `private` (only its owner sees it) or `hidden` |
| `cooldown` | counted at most once in this many seconds |
| `max_per_hour` | no more than this much in a clock hour |
| `regional`, `faction` | also kept by area; also kept for the character's factions |

### Built-in sources

Each hears engine events and leaves out what would be farming.

| Source | Counts | Left out |
|---|---|---|
| `kills`, `boss_kills`, `victories` | opponents defeated (`boss_kills`: flagged `boss`, or with the prototype property `boss`) | one's own companions; `kills` and `boss_kills` never count players |
| `player_defeats` | other players defeated | characters of one's own account; the same victim again within `repeat_window` |
| `defeats`, `deaths` | times defeated, times killed | |
| `damage_dealt`, `damage_taken` | damage, as the combat system applied it | damage to oneself and one's own |
| `healing_done` | resources restored to others, where the change's reason says healing | oneself and one's own |
| `distance`, `rooms_discovered` | rooms travelled; different rooms entered | a room is found once |
| `quests_completed` | different quests completed | a quest repeated |
| `items_crafted`, `items_enhanced`, `equipment_advanced` | items made, successful enhancements, equipment levels | |
| `resources_gathered` | units extracted and items harvested | |
| `wealth_earned`, `wealth_spent` | money paid to, or by, a character | anything with another character on the other side; payment types not in `income_types` / `spend_types` (deposits, escrow, refunds) |
| `purchases`, `businesses_founded`, `properties_bought` | purchases from shops, businesses founded, properties bought | a property bought again |
| `territories_founded` | territories founded | |
| `territories_captured`, `objectives_captured` | taken in war, for the **faction** | |
| `war_contribution` | war contribution points (already diminishing in the [warfare](WARFARE.md) system) | |
| `structures_built` | structures built | upgrades and rebuilding; the same structure again |
| `companions_acquired`, `companions_tamed`, `companions_evolved`, `companion_level` | companions gained, tamed, evolved; a companion's level (use `aggregate: :max`) | the same companion again |
| `social` | speech and emotes | with nobody else there, with only one's own characters or the link-dead, a message under two characters, more than one per `social_cooldown` |
| `world_events` | world events a character was present for (in its area or zone) | the same event again within `repeat_window` |

**Money.** The economy publishes `economy_money_moved` (from, to, currency, amount, type, source) whenever `pay` or `issue` succeeds. A transaction's legs don't name who was paid when coins pass from hand to hand, so this event does.

## Achievements

```ruby
achievement_category :deeds, name: "Deeds"
achievement :hundred_victories, name: "A Hundred Victories", category: :deeds, points: 20,
            description: "Defeat a hundred opponents.", requires: %w[first_victory],
            criteria: [{ record: :foes_defeated, min: 100 }], rewards: { items: [{ item: "laurels:medal" }] }
```

**Criteria.** A list; all must hold (`any: true`: one is enough). Progress is the average of how far along each is.

| Criterion | Met when |
|---|---|
| `{record:, min:, period:, region:}` | the record reaches `min` (default 1), in a period (`lifetime`, `weekly`, `monthly`, `season`) or a region |
| `{stat:, min:, kind:}` | a statistic reaches `min`; `kind` is `natural` (default) or `effective` |
| `{achievements: [...], min:}` | those achievements are earned (or `min` of them) |
| `{points: n}` | the character has `n` achievement points |
| `{requires: {...}}` | the engine's own conditions hold (`flag`, `quest`, `reputation`, `rank`...) |
| `{title:}` | a title is held |
| `{faction_rank:, faction:}` | a rank's id, or a level (a number: that level or higher), in any faction or the one named |
| `{hook:}` | a pack's `achievement_condition` answers true, or `[current, target]` |

A record's achievement is looked at when the record moves, and a statistic's when the statistic changes. The rest (conditions, hooks, titles, ranks) are looked at when the character logs in, on the tick, and after `check!`.

**Kinds.**

| Field | Effect |
|---|---|
| (none) | incremental: earned once, when the criteria are met |
| `hidden: true` | listed by name; what it asks and gives is kept back until it is earned |
| `secret: true` | not listed, and not found by name, until it is earned |
| `repeatable: true` or `{max:, cooldown:}` | earned again, from what was done since the last time (below); needs a record criterion |
| `unique: true` | one holder in the world; the hall of fame records who |
| `first: true` | anyone may earn it; the hall records who was first |
| `scope: :account` | earned once for the account, from the account's records; every character of it has it |
| `season: true` or a season's id | earned once each season (or `max` times, if repeatable), from that season's records |
| `manual: true` | nothing earns it: staff give it |
| `review: true` | when the criteria are met, staff approve or deny it |
| `requires: [...]` | other achievements that must be earned first |
| `hall: true` | written into the hall of fame when first earned |
| `announce:` | `none`, `self` (default), `room` or `world` |

**Repeats.** A repeat counts only what is new:

- Each record criterion keeps a baseline by region and by period. This week's baseline means nothing next week, and laps elsewhere are not laps in the hall.
- A repeat needs at least one record criterion met again from its baseline. A condition, a statistic or a title that has held all along never earns it again, even with `any: true`.

**Seasons.**

- A seasonal achievement keeps each season apart: how often it was earned (`ss`), its repeat baselines (`sb`) and its last time, which its cooldown runs from (`sl`). `max` applies to the season.
- A review remembers the season it was met in. Approved after that season ended, it counts for that season only: this season's count, baselines and cooldown don't move.
- Each season may raise its own review, and a denial lasts its season.
- A denial is kept with the achievement's holder: denying an account's achievement holds for every character of the account.
- Entries saved before seasons were kept apart have their count, baselines and last time moved into the records of the season they were last earned in. That happens at start, and again before any change, so approving a historical review never clears this season's cooldown or progress.

## Rewards

```ruby
rewards: { titles: %w[angler], currency: { default: 25 }, items: [{ item: "laurels:medal", count: 2 }],
           reputation: { rivermen: 10 }, stats: { fishing: 1 }, recipes: %w[smoked_trout], companions: %w[otter],
           flags: %w[fished], unlocks: %w[boathouse], cosmetics: %w[fishing_hat], hooks: %w[fanfare] }
```

| Key | Given through |
|---|---|
| `titles` | this system (below) |
| `currency` | `economy.issue` with a one-time operation id; `default` is the default currency |
| `items` | `world.spawn` into the character |
| `reputation` | the gameplay factions' standing |
| `stats` | `rpg.progress` with a one-time operation id (skills and abilities that are statistics) |
| `recipes`, `companions` | the crafting and companion systems |
| `flags` | a character flag |
| `unlocks` | a character flag and a note in their file: `{flag: "boathouse"}` in any condition, `api.achievements.unlocked?(c, "boathouse")` in a script (access to a place or an opportunity) |
| `cosmetics` | a note in their file: `api.achievements.cosmetic?(c, "fishing_hat")` (an appearance a pack offers) |
| `hooks` | a pack's `achievement_reward` (an ability, a spell, anything of the pack's own) |

**Settlement: each part once, retried until it is given.**

- Earning an achievement writes one **settlement record** for each part of its rewards (a title, one currency, one stack of items, one standing, and so on). It goes into the file of the character it is owed to: the character who earned it, even when the achievement is the account's. Another character of the account who logs in first gets none of it.
- Each record has its own operation id: `ach:<achievement>:<holder>:<n>:<part>` (`n`: which time it was earned). Money and statistics also carry it to the ledger, which refuses a second payment.
- Amounts are fixed when it is earned: changing a definition later doesn't change what was promised. A `default` currency is settled then too: the default where the character was (or the world's), and paid in it wherever they are later.
- **The holder keeps what it issued.** The achievement's holder (the character, or the account) keeps every operation it ever issued and who it went to (`settled`). If an account's achievement is revoked and another of its characters earns it again, nothing already issued is issued again, and every record stays with its first recipient. At start, achievements paid before settlement records existed are marked issued for each time they were paid (all parts but titles), so revoking and re-earning them pays nothing twice.
- **Money within the limits.** Money is issued within the economy's issuing limits, in tranches. Each tranche has its own ledger operation id: the first is the one money always had (`<base>:<currency>`), the next are `:2`, `:3`, and so on. A `default` part whose currency the same reward also names outright is paid under `<base>:default:<currency>`, so both are paid in full. A part's operation is fixed when it is owed (`lop`), so a definition changed later doesn't change it. The record keeps how much was issued (`issued`), so it is marked done only when all of it is. What the limits hold back stays owed, is paid as they allow, and doesn't count toward giving up (`reward_waiting` is audited once). An issue the ledger already knows counts as paid for what the ledger recorded.
- A record is **pending** until given, then **done**, and a done record is never given again. That holds across retries, restarts, hot reboots, revocations and re-awards.
- A part that fails stays pending, with its error and the number of tries. It is tried again at login, and on the tick after a delay that doubles from `retry_delay` (60 s). After `reward_retries` (5) tries it is **failed** and waits for staff: `achadmin retry <player> [operation]`, or Retry in the Studio's Players view. Each failure is audited as `reward_failed`, the last one marked `final`, and `achadmin validate` lists who has failed parts.
- Items are counted one at a time. A stack that fails half way delivers the rest next time, never twice.
- Earning and the first delivery are one unit. If the unit fails as a whole, the entry, the records, the items, the flags and the money are all put back.
- A character who is away is given what is owed when they next log in.
- Saves from before settlement records: entries whose rewards were not all paid become records owed to the character who earned them, at their next login. Money paid before keeps its operation id, so it is not paid again.
- All rewards are optional.

**Rewards never feed themselves.** Nothing a reward moves counts toward a record: money issued by an achievement is not money earned, and a reward hook that calls `record!` counts nothing. So no achievement can pay for its own next time.

Taking an achievement back does not take back what it paid, except its titles. It finds every character the holder's index says it rewarded, alternates and characters who are away included, and takes its nonpermanent titles from them (and from the account). Title rewards still owed are cancelled, never given. Titles taken back are owed again if it is earned again; a permanent title stays where it is, and nothing else is given twice.

## Titles

```ruby
title :sir, text: "Sir", position: :prefix, kind: :honorary, staff: true            # Sir Kael
title :shadow_king, text: "the Shadow King", position: :suffix, rarity: :legendary  # Kael the Shadow King
title :conqueror, text: "Conqueror of the North", position: :standalone             # Kael, Conqueror of the North
```

| Field | Meaning |
|---|---|
| `text` | what is shown (default: the name); no colour codes |
| `position` | `prefix`, `suffix` (default) or `standalone`; `format` overrides it (`"%{title}: %{name}"`) |
| `kind` | `rank` (an office), `honorary`, `profession`, `reputation`, `strength` (natural strength), `feat` or `event` |
| `rarity`, `color` | a rarity from the policy's `rarities` (each has a colour), or a colour of its own |
| `visibility` | `public` (in `titles all`), `hidden` or `secret` (not listed until held) |
| `requires` | criteria (as an achievement's) whoever wears it must meet |
| `auto: true` | given by itself when `requires` holds |
| `lapse: true` | taken away when `requires` no longer holds |
| `duration` | seconds it lasts (temporary); it runs out on time whether or not anyone holding it is here |
| `exclusive: true` | one holder in the world; a new holder takes it from the old, and the hall remembers both; released when it runs out or is taken back |
| `transferable: true` | its holder may pass it on (`title give`) |
| `permanent: true` | staff take it back only with force; it outlives the achievement that gave it |
| `staff: true` | only staff give it, or an achievement staff gave or approved |
| `scope: :account` | held by the account: every character of it may wear it |
| `effects` | modifiers applied while it is worn |

**A title grants no bonus by default.** Only a title that lists `effects` changes anything, only while it is worn, and only if the policy's `title_effects` is on. Effects are ordinary modifiers of source `title`, so the effective statistic moves and the natural one does not. `titles` marks such a title "has effects".

```ruby
title :mighty, text: "the Mighty", position: :prefix, effects: [{ stat: :strength, op: "add", value: 5 }]
```

**Running out and taking back.**

- Temporary titles run out on the tick whether or not their holder is online, from an index that survives restarts.
- An exclusive title's reservation is released, and its hall entry is closed with "until".
- It comes off every character wearing it: for an account's title, every character of the account, online or not. Its effects come off those who are here at once, and off the others when they log in.
- A title given again before it runs out keeps the later time. One passed on keeps its time and runs out on its new holder.

**Offices, honours, professions, reputation and strength are told apart by `kind`**, and by what they rest on:

```ruby
# an office: held while the faction rank is, and no longer
title :officer, text: "Officer", position: :prefix, kind: :rank, auto: true, lapse: true, requires: [{ faction_rank: 50 }]
# natural strength: a modifier does not earn it
title :strong, text: "the Strong", kind: :strength, auto: true, lapse: true, requires: [{ stat: :strength, min: 50 }]
# reputation with a group
title :friend_of_the_river, kind: :reputation, auto: true, requires: [{ requires: { reputation: "rivermen", min: 50 } }]
```

**Nobody wears what they don't hold.** Holding is a record in the character's (or account's) file. Only an achievement's reward, an automatic title's own conditions, a transfer the title allows, staff, or trusted pack code write it. A worn title that is no longer held, or no longer qualified for, comes off.

**Where titles come from.** An achievement's reward; a quest or an event, through a condition (`auto: true, requires: [{ requires: { quest: "the_long_road" } }]`) or a pack's own `on(:quest_completed) { |e| api.achievements.grant_title!(e[:actor], "roadwarden") }`; a faction rank or a reputation; a statistic (skill mastery); a record of equipment or companions; staff; and, for unique world-level feats, a `unique` achievement or an `exclusive` title.

**Where titles show.**

- In `who` (policy `who_titles`).
- In a room and when a character is looked at (policy `look_titles`): "Kael the Shadow King is here."
- In GMCP, and wherever a pack calls `api.achievements.decorated_name(character)`.

With the [appearance](APPEARANCE.md) system's introductions, a title is shown only to a viewer who sees the character under their own name. A stranger, someone disguised or someone seen only vaguely is shown as before, so a title gives no name away.

## Leaderboards

```ruby
leaderboard :victors, name: "Victors", source: { record: :foes_defeated }, hall: true
leaderboard :victors_week, name: "Victors of the Week", source: { record: :foes_defeated }, period: :weekly
leaderboard :strongest, name: "Strongest", source: { stat: :strength, kind: :natural }
leaderboard :strongest_now, name: "Strongest Now", source: { stat: :strength, kind: :effective }
leaderboard :war_effort, name: "War Effort", source: { record: :war_contribution }, subject: :faction
```

| Source | Ranks by |
|---|---|
| `{record:}` | a record, in the board's `period` and `region` |
| `{stat:, kind:}` | a statistic, `natural` (default) or `effective`: two boards, never mixed |
| `{achievements: :points}` or `:count` | achievements earned |
| `{wealth: true}` or a currency | money carried |
| `{equipment: <rank track>}` | the [equipment](EQUIPMENT.md) system's own score for a rank track |
| `{companions: :level}` or `:count` | the highest companion level; companions owned |
| `{territories: true}`, `{structures: true}` | territories held; structures standing |
| `{faction: :members}`, `:treasury`, `:territories`, `:structures` | a faction's strength (with `subject: :faction`) |
| `{hook:}` | a pack's `leaderboard_source` |

| Field | Meaning |
|---|---|
| `subject` | `character` (default), `account` (records and achievements) or `faction` |
| `period` | `lifetime` (default), `weekly`, `monthly` or `season` (a record's boards) |
| `region` | an area: only what happened there (a `regional` record) |
| `sort` | `desc` (default) or `asc` |
| `size` | how many are shown (policy `board_size`, 100) |
| `minimum` | the least value that is ranked (by default, more than nothing) |
| `min_participants` | the board is not shown to players until this many are ranked |
| `ties` | `shared` (the same value shares a rank, and the next is skipped) or `earliest` (whoever got there first) |
| `refresh` | seconds a cached ranking is kept (policy `board_refresh`, 30) |
| `hall: true` | the hall of fame follows who leads it |
| `include_staff` | staff and test characters are ranked too |
| `visibility` | `public`, or `staff` |

**Who is not ranked.**

- Characters whose role is in the policy's `exclude_roles` (builders, admins, owners), and characters with a flag from `exclude_flags` (`test_character`). Their own records are kept; they are on no board, first to nothing, and take no unique feat.
- **Nor through others.** An account's and a faction's files keep everything on record, which their own achievements read. Apart from that they keep a ranked total of what their eligible characters did, and only that total is ranked. A faction also counts only eligible members in `members`, and an account with no eligible character is not ranked at all.
- A change of role, an exclusion flag or a legacy moves the rankings at once. The character leaves the character boards, and their part of their account's and factions' totals is taken out (a faction keeps who contributed what, so it can be). `achadmin rebuild` makes every total again from the files.
- Characters with a legacy.

**Privacy.** `leaderboards privacy on` keeps a character off every public list:

- the boards, and their account's name on account boards;
- the standings of a period that has ended (they are filtered again as they are shown, so someone hiding now is taken out of the past);
- a season's standings, in the hall and in `ranking_season_ended`;
- the hall of fame's entries that came from a leaderboard, while they hide (staff still see them).

Their achievements are not announced to the world either (to the room at most), and a secret achievement is never announced beyond its earner.

**Totals that respect time.** Every value carries when it last changed. So an account's or a faction's total for a record with `aggregate: :last` is the latest value from any of its characters, whatever the order the characters are kept in. That holds by region and by period, when the totals are made again after an eligibility change, and after a restart.

**Account achievements.** An account's achievement remembers every character who earned it (`ew`, for a repeatable one too). On any board of achievement points or counts, a character's or an account's, it counts only while one of them is eligible. One earned only by staff or test characters ranks for no one: not for the account, and not for its eligible characters. If an earner later loses eligibility, the boards of every character of the account follow at once. So do they when an account's achievement is awarded or taken back: every character of the account, away or not, stands where it now should without logging in. An entry saved before earners were kept starts its history with its last earner (`who`), at start or when it is next earned, so a later earning adds to it rather than replacing it. Owning it is unchanged: it is still the account's.

**Accounts are shown by a character, never the login.** An account's row reads "Kael's household" (policy `account_label`), after its earliest eligible character who is public. With no such character, the account is not shown.

**What is published.** A period's standings, a season's standings and the hall's leaders come only from public boards (not `visibility: :staff`) with at least `min_participants` public names. A board for staff only with `hall: true` is a definition problem.

**Periods.** When a week, a month or a season ends, the board starts again and keeps its last standings ("Last time: 1st Alice (5)...").

## Seasons

A season is a named stretch of time. While one runs, every record also counts for it, seasonal achievements can be earned, and seasonal boards rank.

```ruby
ranking_season :first_laurels, name: "The First Laurels"                          # staff start and end it
ranking_season :thaw, name: "The Thaw", starts: "2027-03-01", ends: "2027-06-01"  # runs by itself (UTC)
```

- Staff: `achadmin season start <id or a name of their own>`, `achadmin season end`, or the Studio.
- One season runs at a time. Each run has its own key (`first_laurels#2`), so a season can be held again.
- When it ends, the best of each seasonal board (policy `season_top`, 3) go to the hall of fame, and seasonal values start from nothing next time. Lifetime records are untouched.

## The hall of fame

| Kind | What |
|---|---|
| `first` | the first to earn an achievement with `first: true` |
| `unique` | who holds a unique achievement or an exclusive title, and who held the title before |
| `record` | who leads a board with `hall: true`, and who led it before ("until ...") |
| `season` | a season's best |
| `legacy` | a character who is gone |
| `feat` | what staff wrote down, and achievements with `hall: true` |

Entries carry the name as it was, so they outlive the character.

**Legacies.** `achadmin legacy <player> [note]` (or `legacy!`) is for a character who is gone for good: dead, retired, deleted. Their achievements, points, titles and best records are written into the hall. They leave every board, and nothing more is recorded for them. What they did stays on file.

## Staff: giving, reviewing, taking back

Staff are those with the policy's `staff_role` (admin by default). Every change is audited with who made it.

- **Roleplay and world-level feats.** An achievement with `manual: true` has no automatic qualification: `achadmin grant <player> <achievement> [note]`. Staff may give any other achievement the same way, waiving its criteria.
- **Review.** An achievement with `review: true` waits for staff once its criteria are met: `achadmin pending`, `achadmin approve <id> [note]`, `achadmin deny <id> [note]`. A denial stands until staff grant it themselves.
- **Revocation.** `achadmin revoke <player> <achievement>` removes the entry, a world-first or unique claim, its hall entry, and the titles it gave (never a permanent one).
- **Titles.** `achadmin title grant|revoke|force <player> <title>`.
- **Records.** `achadmin record set|add <player> <record> <n>`; boards and achievements follow.
- **The hall.** `achadmin hall add <player> <text>`, `achadmin hall remove <id>`.
- **Rewards.** `achadmin retry <player> [operation]` tries again what failed; `achadmin show <player>` lists what is owed.

A player who is away is found by name: grants wait in their file.

## Commands

| Command | What it does |
|---|---|
| `achievements [completed\|progress\|<category>]` | an overview, what is earned, what is under way, or one category |
| `achievement <name>` | one achievement |
| `titles [all]` | titles held, or every title there is to earn |
| `title equip <name>`, `title unequip`, `title give <player> <name>` | wear, take off, pass on |
| `records [<category>]` | your records |
| `leaderboards [privacy on\|off]` | every board, or your privacy |
| `leaderboard <name> [page]` | one board |
| `halloffame [firsts\|unique\|records\|seasons\|legacies\|feats] [page]` | the hall of fame |
| `achadmin ...` (admin) | `status`, `validate`, `audit [n]`, `show <player>`, `grant`, `revoke`, `pending`, `approve`, `deny`, `title`, `record`, `season`, `hall`, `legacy`, `retry`, `check <player>`, `rebuild`, `tick` |

Stock aliases: `achieve`, `rankings`, `ranking`, `hof`. Names and aliases are configuration (`achievements.commands`, `achievements.aliases`); hints in the output use the names in force.

## DSL reference

Each kind has a declaring method, `configure_<kind>` and `remove_<kind>`.

| Method | Declares |
|---|---|
| `achievement_category`, `record_category` | groupings (`name`, `description`, `order`) |
| `record_stat` | a record ([Records](#records)) |
| `achievement` | an achievement ([Achievements](#achievements), [Rewards](#rewards)) |
| `title` | a title ([Titles](#titles)) |
| `leaderboard` | a leaderboard ([Leaderboards](#leaderboards)) |
| `ranking_season` | a season ([Seasons](#seasons)) |
| `achievement_policy` | settings ([Configuration](#configuration)) |

The same definitions are records in the Studio (`achievement`, `title`, `record_stat`, `leaderboard`, `ranking_season`, `achievement_category`, `record_category`, `achievement_policy`). A record overrides a pack's definition, or switches it off with `enabled: false`. In a record, `season` is `"any"` or a season's id, and `repeatable` is `{}` or `{max:, cooldown:}`.

## Hooks

Trusted pack code. Builders never run code.

```ruby
record_source(:singing) { |event, data, api| data[:singers].map { |c| [c, data[:verses]] } }  # [[character, amount], ...]
achievement_condition(:lucky) { |character, criterion, api| character.flag?("lucky") }         # true/false or [current, target]
achievement_reward(:fanfare) { |character, achievement, api| "a fanfare" }                     # the text shown
leaderboard_source(:fame) { |subject, board, api| subject.reputation.values.sum }                  # a number, or nil
```

## Script API

`api.achievements` is the system.

| Call | Does |
|---|---|
| `record!(character, record, amount = 1, region:, unique:)` | moves a record (with its own limits); returns the amount counted |
| `record_faction!(faction_id, record, amount)` | the same for a faction as a whole |
| `record_value(character, record, period = nil, region:)` | a record's value |
| `earned?(character, achievement)`, `evaluate(character, definition)` | whether it is earned; `{"done", "progress", "parts"}` |
| `earn!(character, definition)` | awards it if it can be earned (nil otherwise) |
| `check!(character)` | looks at everything they could have earned |
| `grant_title!(character, title, from:, seconds:)`, `holds_title?`, `held_titles`, `equipped_title`, `decorated_name(character)` | titles |
| `unlocked?(character, id)`, `cosmetic?(character, id)` | what rewards opened |
| `board_page(definition, page:, viewer:)`, `rank_of(definition, subject_key)` | standings |
| `hall(kind:)`, `season`, `points_of(document)`, `subject("c:<id>")` | the hall, the season, points, a subject's file |
| `defs` | the definitions in force (`defs.achievement(id)`, `defs.find(:title, "word")`...) |

Staff's operations (`grant_achievement!`, `revoke_achievement!`, `approve!`, `deny!`, `revoke_title!`, `admin_record!`, `start_season!`, `end_season!`, `hall_add!`, `hall_remove!`, `legacy!`, `rebuild_boards!`) take who is acting first: a staff character, or a string naming the script.

## Events

| Event | Payload |
|---|---|
| `achievement_progress` | character, achievement, progress (at each quarter of the way) |
| `achievement_pending` | character, subject, achievement (awaits review) |
| `achievement_earned` | character, subject, achievement, times, points, first, by |
| `achievement_rewarded` | character, achievement, rewards (texts) |
| `achievement_revoked` | character, subject, achievement, by |
| `title_granted` | character, subject, title, from, until, by |
| `title_revoked` | character, subject, title, why |
| `title_equipped`, `title_unequipped` | character, title (and was) |
| `title_transferred` | character (who has it now), from, title |
| `leaderboard_leader_changed` | leaderboard, subject, was, value (boards with `hall: true`) |
| `ranking_season_started`, `ranking_season_ended` | season, key, name (and ends, or standings) |
| `hall_of_fame_entry` | entry, kind, subject, name, text |
| `economy_money_moved` (economy) | from, to, currency, amount, type, source |

Events of a change that pays or moves something are published once the change has succeeded.

## GMCP

| Package | When | Content |
|---|---|---|
| `Achievements.Summary` | login | points, earned, total, title, name (with the title), season |
| `Achievements.Earned` | on earning | the achievement, its rewards, first |
| `Achievements.Progress` | each quarter of the way | id, name, progress |
| `Achievements.Titles` | login, and when titles change | equipped, name, titles |
| `Achievements.Season` | login, season start and end | id, name, key, started, ends |

`achievement_policy protocol: false` switches them off.

## The Studio

The **Achievements & Rankings** workspace (under Character systems) has nine views.

- **Overview:** the season (start, end, history), what awaits review (approve, deny), the policy, a tick, a rebuild.
- **Achievements, Titles, Records, Leaderboards:** the definitions, live or in the geography draft, with the problems a draft would add. Achievements show criteria, rewards and how many hold each; titles show how they read and whether they have effects; records show their sources; leaderboards show live standings a page at a time.
- **Players** (admins): one character's achievements, titles, records and audit; give, revoke, set a record, write into the hall, record a legacy.
- **Hall of fame**, **Validation**, **Audit**.

Definitions are records: edited, validated, reviewed, published and rolled back with the Studio's drafts. Builders read; admins change. Routes: `/api/achievements/{defs,overview,board,subject,validate,audit,admin}`.

## Configuration

`achievement_policy` (or the record `achievement_policy`):

| Setting | Default | Meaning |
|---|---|---|
| `tick` | 30 | seconds between ticks |
| `staff_role` | admin | who gives, reviews and takes back |
| `exclude_roles` | builder, admin, owner | roles on no leaderboard |
| `exclude_flags` | test_character | character flags on no leaderboard |
| `page_size`, `board_size` | 10, 100 | rows a page; rows a board shows |
| `board_refresh` | 30 | seconds a ranking is cached |
| `max_board_entries` | 5000 | entries a board keeps (the worst are dropped) |
| `sample_per_tick` | 25 | online characters looked at again each tick |
| `repeat_window` | 3600 | seconds before the same victim or event counts again |
| `social_cooldown` | 60 | seconds between counted conversations |
| `max_unique` | 20000 | distinct things remembered for one record of one character |
| `income_types`, `spend_types` | issue, wage, loot, interest, payment, commission, freight; payment, fee, tax, bank_fee, freight | payment types that count as earned and spent |
| `announce` | self | who hears of an achievement by default |
| `rarities` | common to legendary | rarity names and their colours |
| `who_titles`, `look_titles` | true, true | titles in `who`; titles in rooms and when looked at |
| `title_effects` | true | whether any title's effects apply |
| `season_top`, `hall_size`, `legacy_records` | 3, 2000, 8 | a season's entries in the hall; the hall's size; records in a legacy |
| `audit_size` | 5000 | audit entries kept |
| `protocol` | true | GMCP |
| `reward_retries`, `retry_delay` | 5, 60 | tries before a reward part waits for staff; the first delay between tries (it doubles) |
| `account_label` | %{name}'s household | how an account is shown on a board |

## Persistence and security

**Files** (flat JSON, under the data directory):

- `achievements/subjects/<key>.json`: one character, account or faction (records, achievements, titles, settings; a character's rewards owed, `owed`; an account's or faction's ranked total, `rk`, and a faction's contributions, `by`).
- `achievements/boards/<id>.json`: one leaderboard's entries.
- `achievements/state.json`: the season, the hall of fame, world-firsts, unique holders, what awaits review.
- `achievements/audit.json`.

Every change is queued into the world's next snapshot, with the money and items a reward moved. After a crash, a restart or a hot reboot, everything comes back to one consistent moment. No existing file or save format changed; a world without the system writes none of these.

| Threat | What stops it |
|---|---|
| duplicate rewards | settlement records with their own operation ids, kept through revocation and re-award; items counted one by one; the ledger's operation ids |
| rewards feeding themselves | nothing a reward moves counts toward a record |
| staff and test characters in totals | accounts and factions rank only what eligible characters did |
| leaks through history | standings and hall entries are filtered by privacy, visibility and `min_participants` |
| repeatable events | `unique` keys (a room, a quest, a structure, a companion), `repeat_window`, cooldowns, hourly caps; repeats counted from baselines by region and period |
| self-kill farming | one's own characters and companions never count; the same victim once per window |
| money going round | anything between two characters is neither earned nor spent |
| empty-room chatter | speech counts only with someone else there, once per cooldown |
| unauthorized titles | holding is the only way to wear; staff titles need staff; transfers only where allowed |
| manipulated rankings | boards move only with records and samples; staff and test characters are left out; staff's edits are audited |
| artificial progression | records move only on engine events, trusted pack code and audited staff commands; players have no command that moves one |
| probing | a secret achievement can't be found by name; a hidden one keeps its details back; staff boards are staff's |
| staff's tools | `achadmin` needs the admin capability; every operation checks the actor again |

## Performance

- The system subscribes only to the events its records use.
- A record change updates the character's, account's and factions' cells, the boards of that record and the achievements that ask for it: no scan.
- A leaderboard request reads a sorted cache. The cache is rebuilt at most once per `refresh` seconds, and only for boards that changed. Nothing in a request reads the characters or the subjects.
- Boards of statistics, wealth, equipment and holdings are sampled: at login and logout, when the statistic changes, and `sample_per_tick` characters each tick.
- `achadmin rebuild` is the one operation that reads every subject, and only when staff ask.

`bin/bench-achievements` (10,000 characters on record, 200 online, in the development container):

| Measure | Result |
|---|---|
| a damage event (one record) | 0.07 ms |
| a victory (three boards, their achievements) | 0.2 ms |
| rebuilding one board's cache (5,000 entries) | 28 ms |
| a leaderboard page | 0.01 ms (median) |
| `leaderboards` (13 boards) | 0.5 ms |
| a tick | 3.6 ms |

## The example pack

`content/achievements` is original and genre-neutral. Every record is fed by a built-in source, so the pack needs no other: what a world doesn't have stays at zero.

| Kind | Examples |
|---|---|
| Records | opponents and players defeated, distance and places found (regional), items made, resources, structures (factions too), money earned and spent, war contribution, companions, conversations, world events, commendations (staff only) |
| Achievements | incremental (A Hundred Victories), hidden (Giant Feller), secret (Restless), repeatable (Dependable), unique and world-first (First of All), account-wide (Laureate), seasonal (Season's Best), staff-given (Storyteller), staff-reviewed (Settlement Founder), any-of (Proprietor), of achievements (Well Rounded), regional (Among the Laurels) |
| Titles | suffix (the Proven), prefix (Pathfinder, Master), standalone (Magnate of the Exchange); an office (Officer: auto, lapses); temporary (Season's Best); exclusive and transferable (First Citizen); account-wide (the Laureate); none has effects |
| Leaderboards | lifetime, weekly, monthly, seasonal; regional; by account; by faction (a record, members, territories); achievement points with ties to the earliest |
| Season | The First Laurels (staff start and end it) |
| Area | The Hall of Laurels: three rooms, a medal and a wreath |

## Limitations

- Records count from the day a record is defined: nothing is reconstructed from before.
- `wealth` boards rank money carried, not bank balances; use a `leaderboard_source` hook for a game's own notion of wealth.
- Account boards rank records and achievements only.
- Conditions, hooks, titles and ranks in criteria are looked at on login and on the tick, not the instant they change (statistics and records are immediate).
- Taking an achievement back does not claw back money or items.
- Legacies are recorded by staff or a script; the engine does not delete characters by itself.

## Tests

| File | Covers |
|---|---|
| `test/unit/test_achievements_rules.rb` | definitions: defaults, indexes, what is refused, packs and records |
| `test/integration/test_achievements.rb` | dormancy, records from events, every kind of achievement and criterion, rewards exactly once, review, away characters, restart and hot reboot, a failed award |
| `test/integration/test_achievements_titles.rb` | display, who may wear what, effects only where defined, offices and strength, temporary, exclusive and transferable titles, staff |
| `test/integration/test_achievements_rankings.rb` | order, ties, minimums, pages, periods, regions, accounts, factions, natural against effective, privacy and exclusion, the cache, the hall, legacies |
| `test/integration/test_achievements_security.rb` | farming, money between players, chatter, limits, duplicate rewards, staff's tools, input, command names, events and GMCP, warfare |
| `test/integration/test_achievements_studio.rb` | the workspace: permissions, the audit, records and drafts, every view in the real front end |
| `test/integration/test_achievements_performance.rb` | thousands on record, 20,000 events, cached pages, the tick, a restart; a dormant system |
| `test/integration/test_achievements_hardening.rb` | settlement records, retries and half-delivered items; account rewards and their earner; older saves; repeats by region and period; unchanged requirements; rewards that would feed themselves; seasonal limits and reviews across seasons; staff and test characters in totals; role, flag and legacy changes; privacy on boards, past standings, seasons and the hall; account names; titles running out offline, exclusive release, account titles, transfers, restarts |
| `test/integration/test_achievements_integrity.rb` | an account's rewards issued once whichever character earns them again, older saves; money in tranches within the issuing limits, after a missed record, in the default currency of when it was owed; revocation across alternates and characters who are away, pending titles cancelled; seasons' own baselines, cooldowns and counts; account-wide denials; `last` combined by time; account achievements of excluded characters; each across restarts |
