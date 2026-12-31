# Parties

*(1.0.0)* Players adventuring together: forming a party, inviting and joining, leaders and assistants, organizational roles, party chat, ready checks and marks, moving together, fighting side by side, sharing rewards and loot, companions and mounts, and the interfaces a future instance or dungeon system builds on. The party system is pure Ruby, game-agnostic and optional: no class, race, faction, currency or lore is assumed, and a game without it is exactly as it was.

- [Enabling and removing](#enabling-and-removing)
- [Definitions](#definitions)
- [Parties and members](#parties-and-members)
- [Invitations, joining and recruitment](#invitations-joining-and-recruitment)
- [Leadership and succession](#leadership-and-succession)
- [Roles](#roles)
- [Communication](#communication)
- [What members see of each other](#what-members-see-of-each-other)
- [Moving together](#moving-together)
- [Combat](#combat)
- [Rewards](#rewards)
- [Loot](#loot)
- [Companions, mounts and vehicles](#companions-mounts-and-vehicles)
- [Instances](#instances)
- [Persistence and lifecycle](#persistence-and-lifecycle)
- [Commands](#commands)
- [Configuration](#configuration)
- [Script API](#script-api)
- [Events](#events)
- [GMCP](#gmcp)
- [Studio](#studio)
- [Security](#security)

## Enabling and removing

The system is dormant until a content pack or a Studio record declares something about parties. The bundled `parties` pack switches it on with five roles and the default policy:

```yaml
game:
  content_packs: [example, worldkit, rpg, resources, equipment, combat, appearance, vehicles, economy, companions, parties]
```

It works with any combination of packs: combat, resources, equipment, companions, vehicles and appearance are used when they are loaded and ignored when they aren't. `parties.enabled: false` (config) or `party_policy enabled: false` keeps the definitions but switches the system off.

Removing the pack removes everything: the commands answer "There are no parties in this world", nothing is saved, combat answers its own questions as before (the party system is a combat *extension*, registered only while it runs) and no other system's behaviour changes.

## Definitions

Three kinds, each declared by packs (`<dsl>`, `configure_<dsl>`, `remove_<dsl>`) and refined by builders as global records (drafts, revisions, publishing and rollback as for every record; `enabled: false` removes one):

| DSL | Record | What |
|---|---|---|
| `party_role` | `party_role` | an organizational label: `name`, `abbrev`, `description`, `color` (a colour tag), `max` per party, `default` (given to newcomers), `order` |
| `party_reward` | `party_reward` | a reward type granted on a party's shares: `kind` (`currency`, `stat`, `resource`, `reputation`, `quest`, `custom`), `target` (which currency, statistic, resource or faction; for `quest`, a prototype whose kill is credited), `amount` (or `rule`, a `party_formula`), `per` (`defeat` or `completion`), `applies` (victim prototypes; none = all), `split` (true: the amount is split by shares; false: each eligible member gets it), `solo` (false: only party members) |
| `party_policy` | `party_policy` (id `default`) | every setting below; nested settings (`comm`, `permissions`, `rewards`, `loot`, `instances`) merge key by key |

```ruby
party_role :defender, name: "Defender", abbrev: "DEF", color: "{cyan}"
configure_party_role :healer, name: "Medic", max: 1
remove_party_role :scout
party_reward :experience, kind: :stat, target: :experience, amount: 100
party_reward :bounty, kind: :currency, target: :crowns, amount: 25, applies: %w[dungeon:ogre]
party_policy max_size: 8, visibility: :public, rewards: { method: :equal }, loot: { method: :need_greed, roll_quality: :fine }
```

### Policy

| Setting | Default | Meaning |
|---|---|---|
| `enabled` | true | false: dormant |
| `max_size` | 6 | members (and, with `companions_count`, their active companions) |
| `max_assistants` | 2 | assistant leaders |
| `companions_count` | false | active companions take party places |
| `visibility` | `invite` | new parties' visibility: `public`, `invite`, `private` |
| `requirements` | none | a condition (as equipment requirements) a character must meet to be in a party |
| `invite_seconds` | 120 | an invitation (and a join request) lasts this long |
| `invite_rate` | 6 | invitations one character may send a minute |
| `invite_cooldown` | 30 | seconds before someone who declined can be invited by the same person again |
| `max_pending` | 5 | invitations waiting for one character |
| `leader_grace` | 60 | seconds a leader may be away before someone else leads (0: at once) |
| `member_grace` | 0 | seconds a member may be away before they drop out (0: never) |
| `expire_seconds` | 3600 | a party with no one online for this long is disbanded (0: never) |
| `persistence` | `temporary` | `none`, `temporary` (survives a hot reboot), `persistent` (survives restarts) |
| `history_size`, `history_seconds` | 50, 86400 | party communication kept |
| `comm` | see [Communication](#communication) | `range`, `instances`, `block_flags`, `deaf_flags`, `rules` |
| `permissions` | see [Leadership](#leadership-and-succession) | who may do what |
| `show_location` | `party` | `party`, `area` (only members in your area), `never` |
| `resources` | all | resource ids members see of each other |
| `level_stat` | none | a statistic that is a character's level (shown; used by level-adjusted rewards) |
| `show_ranks` | true | equipment ranks in members' rows (when the game has them) |
| `ready_seconds`, `mark_seconds` | 30, 600 | ready checks and marks last this long |
| `follow`, `retreat` | true | following and group retreat |
| `friendly_fire`, `allies` | false, true | see [Combat](#combat) |
| `rewards`, `loot`, `instances` | see below | |
| `protocol_interval` | 0.5 | seconds between GMCP updates |
| `name_length` | 30 | party names (0: no names) |

A bad setting is reported (content check, Studio, log) and its default kept.

### Hooks

Trusted pack code (builders never run code):

```ruby
party_distribution(:by_role) { |members, ctx, api| members.to_h { |id, r| [id, r["score"] + 10] } }   # rewards.method custom
party_formula(:by_level) { |victim, recipients, ctx, api| api.rpg.value(victim, :level) * 10 }       # a reward's amount
party_loot_rule(:healers_first) { |items, members, ctx, api| { items.first => members.first } }       # loot.method custom
party_requirement(:sworn) { |character, party, ctx, api| character.flag?("sworn") || "You must be sworn." } # ctx[:action]: :join or :instance
party_comm_rule(:no_ghosts) { |speaker, listener, kind, api| listener&.flag?("ghost") ? "beyond the veil" : nil }
```

Every party [event](#events) is a callback: `on :party_member_joined do |e| ... end`.

## Parties and members

A party has its own id (`pt-…`), never its leader's: handing over leadership, or a leader leaving, keeps the party, its marks, history, instances and settings. Members are kept by character id (and name) in joining order. Finding a character's party is one hash lookup; nothing polls.

Each member has a position (`leader`, `assistant`, `member`), a role (a label), whether they are online (and since when they are away), whom they follow, their ready-check answer and their privacy choices. A character is in at most one party.

## Invitations, joining and recruitment

`party invite <player>` forms a party if the inviter has none. The invited player `accept`s or `decline`s; an invitation expires after `invite_seconds`. The checks, all server-side: the inviter may invite (`permissions.invite`), the target is online and in no party, the party has room, the target meets the requirements, the inviter isn't sending too many (`invite_rate`), the target hasn't just declined this inviter (`invite_cooldown`) and has room for more invitations (`max_pending`).

Visibility:

- **public**: listed by `party list`; anyone who meets the requirements `party join`s at once.
- **invite** (invitation-only): listed while recruiting; `party join` asks the leader and assistants, who let them in with `party invite`.
- **private**: never listed; an invitation is the only way in.

`party recruit <note>` lists the party with a note (`party recruit off` stops). Listings show the party's name, leader, size, how to join and the note: never where its members are.

## Leadership and succession

The leader can do everything; assistants (`party promote`, `party demote`; up to `max_assistants`) what `permissions` allows; members talk, follow, set their own role, answer ready checks and leave. Defaults:

| Permission | Default | |
|---|---|---|
| `invite`, `kick`, `announce`, `ready`, `mark`, `gather`, `retreat`, `role` | assistant | `role`: others' roles (everyone sets their own) |
| `recruit`, `loot`, `rewards`, `visibility` | leader | |

Nobody removes someone of their own rank or higher. Only the leader disbands the party, names it, chooses assistants and hands over leadership (to someone online).

**Succession.** When the leader leaves, or stays away past `leader_grace`, the next leader is an online assistant, else an online member, the longest in the party first (an offline one if no one is online; it changes again when someone returns). A leader who returns within the grace keeps leading. Each change publishes `party_leader_changed` with `reason` `transfer`, `succession` or `admin`.

## Roles

`party role <role>` (or `party role <member> <role>` with the `role` permission; `none` clears it). Roles are labels for coordination: defender, damage dealer, support, healer and scout in the `parties` pack. They are not character classes: they restrict no skill, ability, equipment or progression and grant nothing. A game defines its own, renames them, limits them (`max`), gives newcomers one (`default`) or disables them.

## Communication

- **Party chat** (`pchat <message>`, aliases `gt`, `ptell`): to the members who can hear it.
- **Announcements** (`party announce`): highlighted; `permissions.announce`.
- **Notifications**: joins, departures, leadership, ready checks, members starting to fight or falling.
- **History** (`party history [n]`): the last `history_size` messages within `history_seconds`. Each message and announcement records who received it (the speaker and those who could hear it as it was said), and history shows a member only those: never what was said out of their range, across an instance, while they were deaf or offline, or before they joined (this time). Notices every member was told are everyone's. A message saved before recipients were recorded shows to its speaker only.
- **Ready checks** (`party ready check [label]`; answers `party ready yes|no`): done when everyone online has answered or after `ready_seconds` (no answer counts as not ready). The result (`ready`, `not_ready`, `no_answer`, `all_ready`) is an event.
- **Marks** (`party target <who>`, `party mark here [label]`, `party gather [label]`, `... clear`): a target or a place for everyone, for `mark_seconds`.

Who hears, for each listener (`comm`):

| | |
|---|---|
| `range` | `any` (default), `universe` (the same `universe` area prop: planes), `area`, `room` |
| `instances` | `same` (default): never across instances (the `instance` area prop); `any` |
| `block_flags` | a speaker with one of these flags can't speak to the party (default `silenced`) |
| `deaf_flags` | a listener with one of these flags hears nothing |
| `rules` | the `party_comm_rule`s to apply (none named: all) |

`:party_message` is published before delivery and may be cancelled with a reason. Text is the speaker's words only: colour, link and control codes are escaped and line breaks removed, so a message can't imitate the party's or the system's own lines.

## What members see of each other

`party` (and `Party.Members`) shows each member as the viewer may see them: name, position, role, online or away, where they are (as `show_location` says; never past an instance's edge, where it is "elsewhere"; never when the member has hidden it with `party privacy location off`), resources as percentages (`resources`), whether they are fighting, their level (`level_stat`), equipment ranks (when the game has them and `show_ranks`), active companions and mount, combat states, and their ready-check answer. Someone away shows only that, and for how long. Names are members' own: party members know each other.

## Moving together

- `party follow [member|leader|off]`: when the followed member walks through an exit, every follower who was with them walks through it too.
- `party retreat <dir>`: those following the caller run that way: fleeing (combat's own `flee`, with its chances) if fighting, walking if not.
- `party gather [label]`: marks the caller's place and calls the party there.
- `party board <vehicle>`: those following the caller board the same mount or vehicle.

Each member moves through the same code a typed command does: doors and locks, exit conditions, terrain and timed travel, `:before_move` vetoes, hazards, a vehicle's seats, capacity, locks and its owner's permissions. Someone who can't is told why and stays; the rest go on. Party membership never opens an exit, makes room aboard or skips a hazard. Following stops while fighting (flee first).

## Combat

The party system is a combat extension:

- Members (and their companions) are **allies**: area attacks and stray projectiles spare them unless the game's combat `friendly_fire` is on. (`allies: false` turns this off.)
- Members **can't attack each other** unless `friendly_fire` is true in the party policy; a duel or spar both agreed to still goes ahead. Outsiders: combat's usual rules.
- `party assist [member]` joins a member's fight (combat's `assist`), or attacks the marked target, or assists the leader. `party protect <member>` guards them (combat's `defend <ally>`: intercepting attacks, with its chances). `party target <who>` marks the target for everyone.
- Notifications: a member starting a fight (once per fight) and a member falling, to those who could hear them.
- **Threat** is combat's own: defenders hold attention by doing what draws it, not by being in a party.

Being in a party grants no statistic and no action, and allows no ability a character hasn't learned.

## Rewards

Combat works out each defeat's rewards (money in the victim's purse or minted, loot, faction standing, quest kills; [COMBAT.md](COMBAT.md)) and the shares of those who earned them. A party's part, the sum of its members' shares, is then shared among its **eligible** members by the party's **method**, and the game's party reward types are granted on those shares, once.

**Contribution** in an encounter (an engagement): damage dealt to the defeated, damage prevented (mitigated or intercepted), healing given to other members while they fight (a resource change made `by:` the healer; `api.parties.credit` for anything else), support actions (utility actions on members, restoring their other resources, interceptions), capped:

| `rewards` | Default | |
|---|---|---|
| `method` | `weighted` | `individual` (by contribution only), `equal`, `weighted` (`base` for being there + the rest by contribution), `level` (by `level_stat`), `custom` (`rule`, a `party_distribution`) |
| `methods` | all | those a party may choose (`party rewards <method>`) |
| `proximity`, `rooms` | `area`, 3 | `room`, `rooms` (within `rooms` exits), `area`, `universe`, `any` |
| `idle_seconds` | 300 | idle this long and contributing nothing: no share |
| `offline` | false | disconnected members share |
| `fallen` (1.0.40) | false | a member defeated in this fight who had earned a share of it still gets it, wherever they are by then |
| `base` | 0.25 | the weighted method's part for being there |
| `min_contribution` | 0 | the least part of the party's contribution that counts (individual, weighted) |
| `level_gap`, `level_penalty` | 10, 0.5 | more than `level_gap` levels below the highest eligible member: that part of a share |
| `heal_cap` | 1.0 | healing counts up to this × the damage the party took in the encounter |
| `support_cap`, `support_value` | 20, 5 | support actions counted, and what each is worth |

**Eligible**: in the game, online (unless `offline`), in the same instance as the defeat, within `proximity`, and not idle without contributing. With `fallen`, a member who was defeated while fighting the one that has now fallen (in the last 15 minutes), and who had earned a share, is eligible wherever they woke up, in another instance too; they must still be in the game and online, and whoever walked away without falling gets nothing. The participation report (`party_encounter_participation`, published even when no one is eligible) says why each member got nothing: `idle`, `too far`, `disconnected`, `offline`, `another instance`. Where the defeat happened is combat's to say (the room it fell in, from the body when the defeated is gone); if no one can be shown to be there, no one is.

**No one eligible means no reward.** The party's answer replaces combat's recipients, even when it is empty: then nothing is paid, minted, credited or dropped for that defeat (as when no one earns a share in combat itself). Ineligible members never fall back to combat's own list; players outside any party keep combat's own share.

**Safeguards.** Only damage to the defeated counts; healing counts only for others, only while they fight, never past `heal_cap`; support is capped; idle, absent, disconnected and far-away members get nothing (no AFK farming), except, with `fallen`, one who fell in this fight having earned a share; a companion's part is its owner's, never a share of its own; a defeat is shared once (combat's own once-only guard, the party's, and an operation id on every grant: a currency issue or statistic change for a reward refuses a repeat); members far below the party's level get less (no power-levelling).

**Once, across systems and restarts.** A defeat's quest kill is credited under one operation, the same whether combat credits it or a party's `quest` reward does (`Quests#note_kill(actor, proto, op:)`), so one defeat counts once for each objective. Reputation and custom rewards carry operation ids too. The operations done are kept on the character (`RewardLedger`, the last 200, saved with them), so a repeat is refused after a restart as well; currencies use the economy ledger's operation ids and statistics and resources the RPG library's. Operation names include combat's per-boot prefix, so a new defeat after a restart never matches an old one. Instance completion keys include the claim's time: a key claimed again is a new run.

**Reward types** (`party_reward`, `per: defeat`): currency (`economy.issue`), a statistic's progress (`rpg.progress`), a resource restored, faction reputation, a quest kill credited, or a pack's own (`custom`). Completion rewards (`per: completion`) are granted by [instances](#instances).

## Loot

When everyone sharing a defeat is in one party, its method places the drops (`party loot <method>`; `loot.methods` lists those allowed):

| Method | |
|---|---|
| `free_for_all` | combat's own: the body is reserved for those who earned it, and any of them takes anything |
| `round_robin` | each item to the next eligible member in turn (the turn carries over) |
| `need_greed` | items of `roll_quality` or better (all, by default) are rolled for: `party loot need|greed|pass <#>`; need beats greed; no answer in `roll_seconds` is a pass; members who could never have it (bound to someone else, a unique item they own, offline) pass automatically; need is refused for an item whose requirements you don't meet |
| `master` | everything waits for the master looter (the leader, or `party loot master <member>`): `party loot give <item> <member>` to an eligible member |
| `individual` | each eligible member gets loot rolled for them alone, instead of the shared drops (never as well) |
| `contribution` | each item to a member drawn by their share |
| `custom` | the policy's `loot.rule` (`party_loot_rule`) |

**Rolls through restarts.** Pending rolls, with their answers, are saved with the parties and restored when their party and item are still where they were (a hot reboot; a cold start of persistent parties); their timers carry on. A roll whose item was destroyed or moved is dropped and the item's reservation cleared. A reservation whose roll no longer exists (temporary parties after a cold start, persistence `none`, a disbanded party, a dropped roll) or a master looter's hold for a party that is gone reserves nothing: the item is free to those who earned it, then to anyone. While the party system is switched off nothing is enforced; switched back on, rolls end on time, and one whose item was taken meanwhile is dropped (the item stays where it is, unreserved).

An item assigned to a member is **reserved** for them for `lock_seconds` (then for anyone eligible; after the corpse's own lock, anyone). No one else can take it (`before_get`). With `deliver` (default), it moves into the member's inventory at once when they are there and can take it, through every inventory rule (capacity, binding, unique items); otherwise it waits where it fell and they are told why. Items are only ever combat's drops (individual loot replaces them); every move is the world's own transfer, whole or not at all.

## Companions, mounts and vehicles

Companions keep their own statistics and equipment and remain their owner's: membership changes no ownership. A companion's contribution counts toward its owner's (never a share of its own: no duplicate rewards). With `companions_count`, active companions take party places. Mounts and vehicles keep their own seats, capacity and control: `party board` only asks each member's own boarding.

## Instances

Not a dungeon system: the interfaces one builds on, so parties work the same in every instance. An instance is claimed by a party under a key the instance system chooses; it keeps a **roster** of who may be in it.

| Method | |
|---|---|
| `entry_check(party, requirements)` | `{member id => nil or why}`: group entry eligibility |
| `instance_claim(party, key, requirements:, roster:, by:, data:)` | claims; the roster is the members eligible now (or those named); `by` needs the `ready` permission |
| `instance_eligible(char, key)` | nil or why: on the roster, still in the party, still meeting the requirements |
| `instance_add(actor, key, char)` | a replacement: a party member, added by those `instances.replacement` allows (`leader`, `assistant`, `never`), meeting the requirements |
| `instance_dungeon_check(actor, key)` | a ready check of kind `instance` (its result carries the key) |
| `instance_objective(key, id, amount, target:)` | shared objective progress |
| `instance_checkpoint(key, id, room)` / `instance_reentry(char)` | checkpoints; `[key, room]` of the latest a reconnecting member may return to |
| `instance_encounter(key, id, engagement)` | who on the roster took part in a (boss) encounter |
| `instance_complete(key, shares:, rewards:)` | completion rewards (`per: completion`) to the eligible roster, once |
| `instance_release(key)` | |

Joining the party never adds anyone to a roster; leaving it removes them, and coming back doesn't restore it. Rooms of an instance carry the `instance` area prop: party chat, marks, member locations and rewards never cross it. Party requirements receive `ctx[:action] == :instance`.

## Persistence and lifecycle

Parties are saved with the store (`parties/parties.json`, in the background when they change and on every save) by `persistence`: `persistent` parties survive restarts; `temporary` ones (the default) survive a hot reboot but not a cold start; `none` keeps nothing. After a restart everyone is away until they log in. Saved parties are checked as they are read: nobody in two parties, exactly one leader, assistants within the limit, unknown roles dropped, instances whose party is gone forgotten.

Disconnection marks a member away (`leader_grace`, `member_grace`, `expire_seconds` decide what follows); reconnecting brings them back. A leader's grace runs only while someone online could take over: with everyone away it waits, and the first member back leads if the grace is over. `expire_seconds: 0` keeps an abandoned party indefinitely (with `persistence: persistent`, through restarts too). Invitations, join requests, ready checks, marks and rolls expire; a disbanded party's invitations, rolls and instances go with it. One scheduled task wakes at the earliest deadline anything can act on; a deadline still due after its run is checked once a second at most (logged), never in a loop. Pending loot rolls are saved with the parties.

## Commands

`party` (alias `group`) and `pchat` (aliases `gt`, `ptell`); names and aliases are configuration. `party` alone shows your party.

| | |
|---|---|
| `party create [name]`, `party invite <player>`, `party accept [party]`, `party decline [party]`, `party invites` | forming |
| `party leave`, `party kick <member>`, `party disband` | leaving |
| `party leader <member>`, `party promote <member>`, `party demote <member>` | leadership |
| `party role [<member>] <role>|none`, `party role` | roles |
| `party ready [yes|no]`, `party ready check [label]` | ready checks |
| `party follow [member|leader|off]`, `party gather [label]`, `party retreat <dir>`, `party board <vehicle>` | moving |
| `party assist [member]`, `party protect <member>`, `party target <who>|clear`, `party mark <who>|here [label]|clear` | fighting |
| `party loot [method]`, `party loot master <member>`, `party loot give <item> <member>`, `party loot need|greed|pass [#]` | loot |
| `party rewards [method]` | rewards |
| `party list`, `party join <party>`, `party recruit <note>|off`, `party visibility public|invite|private`, `party name <name>` | recruitment and settings |
| `party announce <message>`, `party history [n]`, `pchat <message>` | talking |
| `party privacy location on|off` | privacy |

`help party` (the `parties` pack's help page).

## Configuration

```yaml
parties:
  enabled: true
  command: party
  aliases: [group]
  chat_command: pchat
  chat_aliases: [gt, ptell]
```

Everything else is the policy (content and Studio), so it can change without a restart.

## Script API

`api.parties` is the system: `api.parties.party_of(char)`, `api.parties.same_party?(a, b)`, `api.parties.member_row(viewer, party, member)`, `api.parties.credit(healer, :healing, 25, target: tank)` (credited in the target's fight, so a healer standing back counts), `api.parties.grant(:completion, { char => 1.0 }, key: "my-event")`, the [instance](#instances) methods, and the actions (`create`, `invite`, `accept`, `leave`, `chat`, `ready_check`, `follow`...), each checking everything itself and raising `ValidationError` with the reason.

## Events

| Event | Data |
|---|---|
| `party_created` | party, leader |
| `party_disbanded` | party, reason (`disbanded`, `empty`, `expired`, `admin`), by |
| `party_invited` | party, inviter, target |
| `party_invite_declined` | party, target, inviter |
| `party_invite_expired` | party, target_id, inviter_id |
| `party_join_requested` | party, character |
| `party_member_joined` | party, character, via (`invite`, `public`) |
| `party_member_left` | party, member_id, name, reason (`left`, `kicked`, `expired`, `admin`), by |
| `party_leader_changed` | party, leader_id, name, was_id, reason (`transfer`, `succession`, `admin`), by |
| `party_assistant_changed` | party, member_id, name, assistant, by |
| `party_role_changed` | party, member_id, name, role, was, by |
| `party_policy_changed` | party, setting (`loot`, `rewards`, `master`, `visibility`, `recruiting`), value, by |
| `party_message` | party, actor, message, kind (`chat`, `announce`); cancellable |
| `party_ready_check_started` | party, by, check |
| `party_ready_check_answered` | party, character, ready |
| `party_ready_check_completed` | party, result (`ready`, `not_ready`, `no_answer`, `all_ready`, `kind`, `data`) |
| `party_marked`, `party_gathered` | party, by, kind, mark |
| `party_follow_changed` | party, character, following |
| `party_moved` | party, leader, from, direction, moved, failed |
| `party_retreated`, `party_boarded` | party, by, (direction,) moved/boarded, failed |
| `party_encounter_participation` | party, victim, defeat, contributions (`{id => damage, prevented, healing, support, score, level, excluded, share}`) |
| `party_rewards_distributed` | party, victim, defeat, method, shares |
| `party_rewards_granted` | per, key, victim, given (`{id => {reward => amount}}`) |
| `party_loot_distributed` | party, victim, defeat, method, items |
| `party_loot_assigned` | party, item, character, via |
| `party_loot_roll_started`, `party_loot_roll_answered`, `party_loot_rolled` | party, roll, item, character, choice, results, winner_id |
| `party_instance_claimed` | party, key, roster, excluded |
| `party_instance_roster_changed` | party, key, added or removed, by |
| `party_instance_objective`, `party_instance_checkpoint`, `party_instance_encounter` | party, key, ... |
| `party_instance_completed` | party, key, recipients, given |
| `party_instance_released` | party, key |

The engine's `resource_changed` event carries `by` (who made the change, when the caller said; 1.0.0), which is how healing is credited.

## GMCP

Change-only, every `protocol_interval` at most, to each member's own client:

- `Party.Info`: `in_party`, `id`, `name`, `leader`, `visibility`, `size`, `occupied`, `max`, `loot`, `rewards`, `master`, `recruiting`, `marks` (as the viewer may see them), `check`, `you` (your position). Out of a party: `{"in_party": false}`.
- `Party.Members`: `members`, one row each as in [What members see](#what-members-see-of-each-other).
- `Party.Invites`: `invites` waiting for you (`party`, `name`, `by`, `expires`).

Party chat also goes out as `Comm.Channel.Text` (channel `party`).

## Studio

The **Parties** tab:

- **Designer**: roles, reward types and the policy (its settings in words, the pack hooks loaded), edited as global records through the geography draft; live and draft side by side with their problems.
- **Simulate rewards**: members with damage, damage prevented, healing, damage taken, support, level, idle time, presence and connection; how a pool would be shared by every method under the live or draft policy, with the caps and exclusions applied, and which reward types would be granted. Nothing in the world changes. (`POST /api/parties/simulate`)
- **Live** (admins): every party, its members (online, position, role, following, ready), invitations, rolls, instances, marks and recent history; staff actions (disband, remove a member, set the leader, clear marks, cancel a ready check), audited. (`GET /api/parties/live`, `GET /api/parties/show`, `POST /api/parties/action`)

`GET /api/parties/defs` gives the definitions (builders).

## Security

Every action is validated by the party system itself, whoever calls it (commands, Studio, scripts): membership, position and permission, limits, expiry. Only the leader promotes, transfers or disbands; nobody removes their equal or superior. Invitations are rate-limited, capped and cooled down after a decline. Messages can't be spoofed (codes escaped, line breaks removed; the speaker is the server's). Rewards are granted once and never to someone absent, idle or elsewhere; loot is reserved and moved by the server, through every inventory rule. Party information (locations, marks, chat, rewards) never crosses an instance's edge. Saved data is checked as it is read.
