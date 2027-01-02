# Skills

Skills (1.0.0) are what a character knows how to do: swordsmanship, fire manipulation, stealth, blacksmithing, piloting, diplomacy, anything a game names. A character can learn any skill whose requirements they meet. There are no classes and no class trees. Skills unlock active techniques, abilities and spells, give passive modifiers, and open recipes, proficiencies, stances and combinations. Systems that already ask for "skill" (extraction, taming, vehicles, combat formulas) read them as they read any statistic.

The engine holds only the mechanism. Every skill, category, rank name, technique, trainer and number comes from a content pack or a Studio record. The bundled `skills` pack is an optional, genre-neutral example: eight categories with about 140 skills, a hierarchy, techniques, combinations and trainers, and a small area called the Training Grounds. Its companion pack `skill_combat` (loaded after `combat`) defines the techniques' combat actions, so the skills pack alone never switches combat on. A game can rename any of it, replace it, or leave it out.

- [How it is built](#how-it-is-built)
- [Categories and hierarchy](#categories-and-hierarchy)
- [Progression and ranks](#progression-and-ranks)
- [Statistics](#statistics)
- [Acquisition](#acquisition)
- [Techniques, abilities and spells](#techniques-abilities-and-spells)
- [Combinations](#combinations)
- [Passive effects](#passive-effects)
- [Practice](#practice)
- [Temporary access](#temporary-access)
- [Mastery and specialization](#mastery-and-specialization)
- [Trainers](#trainers)
- [Books, scrolls, training equipment and instructors](#books-scrolls-training-equipment-and-instructors)
- [Integration](#integration)
- [Commands](#commands)
- [Presentation](#presentation)
- [Events](#events)
- [GMCP](#gmcp)
- [Persistence](#persistence)
- [Studio](#studio)
- [Pack DSL and script API](#pack-dsl-and-script-api)
- [Settings](#settings)
- [Tests](#tests)

## How it is built

A skill is a [statistic](RPG.md) whose scope is `skill`, with a `skill` field that holds what only skills have. The design reuses what statistics already provide, so skills do not get a second progression system, registry or set of modifiers:

- **Value.** A skill's proficiency is the statistic's value: base plus progression plus modifiers, clamped to its range, rounded to tenths.
- **Ranks.** Ranks come from a [rank ladder](RPG.md#ranks).
- **Changes.** Every change is an RPG transaction: atomic, undone together on failure, and given an operation id when the caller supplies one. Each change is saved and announced (`stat_changed`, `stat_rank_changed`) like any other change.
- **Modifiers.** Passive effects and temporary access are ordinary modifiers, with their own source and category. Stacking rules, caps and combat formulas treat them as they treat equipment and effects.
- **Separate tracking.** A character's eight statistics, their skills and their equipment stay apart. Advancing a skill never raises a statistic, and a skill's passives change only what they name.

A character *has* a skill only when they have learned it, or while something lends them access to it. Until then the skill has no value, and the statistic table (`stats`, `Char.Stats`) never lists it, because skills have their own sheet. The library code is in `lib/yamimud/rpg/skills.rb` (definitions and validation) and `lib/yamimud/rpg/skill_service.rb` (the service, mixed into `api.rpg`).

## Categories and hierarchy

- **Categories.** A skill category is a statistic category marked `skill: true` (`skill_category :combat, name: "Combat"`). Categories are content, so a game can have two categories or twenty.
- **Branches.** A skill names its `parent` to become a branch, and `prereqs` to need other skills at given levels first. `prereq :other, nil` in `configure_rpg_skill` takes the prerequisites of an earlier pack's skill away *(1.2.0)*. A skill can have several prerequisites, and branches can fork without forming a class tree.
- **No inheritance downward.** A parent's progress never gives its branches anything. Mastering *Weapon Mastery* teaches no *Swordsmanship*.
- **Upward share.** A branch can pass a share of its own gains up to its parent (`parent_share: 0.25`). Gains never flow the other way.
- **Validation.** Definitions are checked when they load. A missing parent or prerequisite, a circular dependency (`skills: circular dependency a -> b -> a`) or a rank name the skill's ladder does not have is reported as a problem. Strict content refuses the pack. Otherwise the broken skills, and everything that depends on them, are left out, and the rest loads.

## Progression and ranks

Each skill keeps its own progression. The settings below come from the skill, or from the skill policy (`skill_policy`) when the skill does not set them.

| Setting | What it does |
|---|---|
| `ladder` | The rank ladder. The example pack's ladder is *I Novice* (0), *II Apprentice* (200), *III Adept* (400), *IV Expert* (650) and *V Master* (900). |
| `max` (`cap`) | The skill's cap. Proficiency is shown as a percentage of it. |
| `multiplier` | A multiplier on experience, from the policy or the skill. |
| `scaling` | Statistics that speed experience. See [Statistics](#statistics). |
| `milestones` | Named thresholds with a message and a `skill_mastery_achieved` event. |
| `mastery` | The value or rank that counts as mastered (`masteries`). |
| `skill_progression_rule` | A pack hook that sees every award and may change it (return a number) or refuse it (return `false`). The general `progression_rule` hooks also apply. |

A threshold anywhere (unlocks, passives, milestones, mastery, trainers, conditions) is either a number or one of the ladder's rank names, such as `"Adept"`.

Experience is awarded with `api.rpg.award_skill_xp(entity, skill, amount, source:)`. An award never goes past the cap or a teacher's limit. When it crosses a rank, the character is told ("Swordsmanship: Rank III - Adept.") and `skill_rank_advanced` is published.

## Statistics

A skill's `stats` are minimums for learning it, for example `stats strength: 8`.

A skill's `scaling` weights statistics for experience. The multiplier is `1 + Σ weight × (statistic ÷ stat_ref)`, where the policy's `stat_ref` defaults to 100. For example, the pack's Swordsmanship uses Strength 0.2, Reflexes 0.2 and Perception 0.1.

Skills never raise statistics. Statistics never give a skill that has not been learned.

## Acquisition

A skill's `methods` list how it may be learned and improved: `trainer`, `practice`, `combat`, `crafting`, `gathering`, `exploration`, `training` (equipment), `book`, `scroll`, `quest`, `achievement`, `faction`, `instructor`, `equipment`, `companion`, `transformation`, `script` and `admin`. Without its own list, a skill uses the policy's list. Practice counts as the method of what was practised: combat, crafting, gathering, exploration, or practice itself.

There are two ways to acquire a skill:

- **Automatic.** A skill marked `auto: true` is begun simply by using it. The first award of practice that meets its requirements teaches it.
- **Explicit.** Every other skill must be learned from a trainer, a book, a quest, an achievement (`grant on: :quest, id: …`), an instructor or a script, with its requirements met: prerequisites, statistics, `requires` (any [condition](EQUIPMENT.md#requirements): faction standing, quests, achievements, permissions) and an `exclusive` group.

`learn_skill(entity, skill, via:, force:)` is the one way skills are learned. Staff and scripts may `force` it.

## Techniques, abilities and spells

A technique is anything a skill opens: an active combat action, a stance, a spell, an ability, a recipe or a proficiency. Its `kind` is content. The example pack uses `technique`, `stance`, `ability` and `spell`. A technique is defined in one of two ways:

- inside a skill, with `unlock :quick_slash, at: "Novice", mode: :auto, action: :quick_slash`;
- on its own, with `skill_technique :burning_crescent, skills: {…}`.

The unlock mode says how a technique is learned once it is open:

| Mode | How it is learned |
|---|---|
| `auto` | Learned the moment it opens. |
| `trainer` | Taught by a trainer who lists it. |
| `book` | Learned from a book or scroll. |
| `quest` | Learned when its `quest` is completed. |
| `equipment` | Never learned. It can be used while its `equipment` condition holds, for example `wielding: "sword"`. |
| `script` | Only a pack's script teaches it. |

In any other mode, `equipment` is what *using* the technique needs: Shield Bash is learned from a trainer without a shield, but used only with one in hand (learned, lent or not). `techniques` shows a learned technique whose equipment is missing as needing it now.

(1.0.13) An optional `learn_requires` is a condition for learning only, such as standing with a faction whose trainers teach it. It is checked like `requires` while the technique is not yet known. Once it is learned, using it never asks the condition again, while `requires` is still asked on every use.

(1.0.13) An optional `hint` says how a player learns the technique, in the game's words, up to 160 characters. Announcements and refusals use it in place of the mode's own words: "EMP Charge is open to you now (by research at a workshop)" rather than "(only as the game gives it)". It changes nothing about how the technique is learned.

Having *access* (open, or usable with the equipment) is different from having *learned* it. `techniques` shows five states: learned, usable with your equipment *(gear)*, usable while lent skill lasts *(lent)*, available (under "Can learn now" when it can be learned by a trainer, book, quest or by itself; with `all`, "Given by the game" otherwise), and locked (with `all`, with what is missing). When a technique opens, `technique_unlocked` is published, and the character is told how to learn it.

**Lent skill never teaches a technique.** Whether a technique may be *learned* (automatically, from a trainer, a book or a quest) is judged on what the character has learned: the natural values of learned skills, without what equipment, transformations, grants or other temporary modifiers add. A technique opened only by lent skill is *lent* (`technique_unlocked` with mode `lent`): it can be used while the loan lasts and is gone when it ends; nothing is recorded as learned, so nothing outlives the source.

**Combat actions.** A technique's `action` names a [combat action](COMBAT.md). Actions keep running through the existing ability execution system. The only change is a gate: an action that some technique names needs that technique learned, usable with the equipment, or lent. Every other action works as before, and NPCs use the actions their prototypes give them. A technique whose action is not a combat action is reported at start-up and in the Studio.

**Effects.** What a combat action cannot say itself, a technique's `effects` do when its action completes:

| Effect | What it does |
|---|---|
| `{"restore": "health", "amount": 6, "scale": {"restoration": 0.02, "ability_output": 0.2}}` | Restores a resource: the amount plus each statistic's or skill's value times its weight. |
| `{"modifier": {"stat": "durability", "op": "add", "value": 4}, "duration": 20}` | A timed modifier (source `technique:<id>`, category `skill`); using it again refreshes it, never stacks it. |
| `{"state": "guarding", "duration": 8}` | A combat state. |

Each takes `to`: `self` (the default), `target`, or `allies` (the user and their allies here), and an optional `message`. `technique_used` is published with how many it changed. Damage needs no effect: a combat action's damage components can scale with skills, which are statistics (`stat: { fire_manipulation: 0.01 }`).

## Combinations

A technique can need several skills (`skills:`, all of them), alternative paths (`any_skills:`, a list of sets, any one of which will do), statistics or anything else as `requires:`, and equipment (`equipment:`). Combinations are techniques like any other, so nobody becomes a hybrid class to use one. Examples from the pack:

- Swordsmanship with Shield Mastery opens *Shield Bash*, *Guarded Counter* and *Guardian Stance*.
- Swordsmanship with Fire Manipulation opens *Flame-Infused Blade* (only with a sword in hand), *Burning Crescent* and *Crimson Blade Storm*.
- Archery with Lightning Manipulation opens *Charged Arrow* and *Thunder Volley*.
- Restoration with Energy Control 20 or more opens *Restorative Pulse* (heals the user and their allies).
- Archery *or* Crossbow Mastery at Adept opens *Steady Hands*.

## Passive effects

`passive at: "Adept", name: "Sword parrying", mods: [{ stat: :reflexes, op: :add, value: 2 }]` gives a modifier from the threshold on.

- **What a modifier is.** Passive modifiers are transient modifiers with category `skill` and source `skill:<id>`. Their stacking, caps and order are the statistics library's.
- **Never doubled.** Modifiers are worked out again after every change, and only the difference is applied, so a passive is never applied twice.
- **Data effects.** `effects:` are data for systems and packs that want them, such as `harder_to_detect` or `vehicle_handling`. `api.rpg.skill_effects(entity)` lists the ones reached.

A passive that the content does not name is never applied.

## Practice

Skills improve through meaningful use. Each skill's `practice` rules name a source, the experience a success (`xp`) or a failure (`fail_xp`) gives, an optional cooldown, and a `when` filter:

| Source (`on`) | The engine's event | `when` filters |
|---|---|---|
| `combat_hit` | `combat_damage_applied` | `weapon_classes`, `weapon_categories`, `weapon_tags`, `uses`, `action_kinds`, `action_categories`, `ranged` |
| `combat_defense` | `combat_defense_succeeded` | the above, and `defense` (`dodged`, `parried`, `blocked`, `partial`, or the kind of defence) |
| `craft` | `item_crafted` | `disciplines`, `recipes` |
| `extract` | `resource_extracted` | `resources`, `deposits`, `categories` (1.1.3: `ore`, `wood`, `fish`…) |
| `harvest` | `harvested` | |
| `treat` | `combat_injury_treated` | |
| `explore` | `actor_entered` | `terrains` |
| `technique` | a technique's effects changed something | `techniques` |
| `custom` | a pack's `practice_event` | its own `attrs` |

A rule only reaches those who have the skill, so give a skill with practice and nobody to teach it `auto: true`. In the example pack every weapon class, each craft, mining, logging, fishing, gathering, dodging, parrying, blocking and exploring raises its own skill from the first time on (1.1.3).

**On the skill's help page** (`help skill parrying`) and its card (`skill parrying`) "How it increases" is worked out from these rules, the trainers and the grants, so it says what is so: "This skill increases when you hit an opponent with an axe." A skill nothing raises says that there is no way to learn it yet (1.1.3).

The `custom` source is for a pack's own events (`practice_event(:spell_cast) { |payload, api| { actor:, target:, key:, success:, attrs: } }`).

**Anti-exploit.** Practice is limited so that it cannot be farmed:

- **Self-targeting.** Nothing is learned against oneself, or by treating oneself.
- **Friendly targets.** Nothing is learned against an ally, one's own other characters (the same account), or a target marked `no_practice`.
- **Invalid actions.** Only real events count: a cancelled or refused action publishes none.
- **Duplicate events.** The same event twice (the same act, job or treatment) gives nothing.
- **Cooldown.** Each skill has a per-character cooldown (`practice_cooldown`).
- **Repetition.** Repeating the same target or key within `repeat_window` gives less each time (× `repeat_decay`).
- **Daily cap.** `practice_daily` caps practice experience before multipliers. It is saved, so logging out does not reset it.
- **Recursion.** While an award is being made, practice gives nothing, so no reward or progression hook can earn further practice.
- **Doing nothing.** A technique practises only when its effects changed something: healing the unhurt teaches nothing.

## Temporary access

Something can lend a character access to a skill without teaching it. Each source is tracked separately:

| Source | How it lends access |
|---|---|
| Worn, working equipment | The item field `"skills": {"riding": 150}` |
| Active set bonuses | Their `skills` |
| Ascension tiers | Their `skills` |
| Transformations | Their `skills` field |
| A pack's `skill_source` hooks | Titles, companions, traits, effects, faction privileges, or anything a pack can see |
| Timed or permanent grants | `grant_skill_access(entity, skill, source:, value:, duration:)`, revoked with `revoke_skill_source` |

The value a source gives is added to the skill. The highest source counts, unless the policy says `temporary_stacking: :stack`.

**When a source ends.** Ending a source removes only that source's access: `skill_access_removed` is published, and learned skills are never touched. The engine works derived sources out again whenever equipment, transformations, titles or companions change, and at login.

**Lasting progress.** Whether temporary access earns lasting progress is the policy's `temporary_progress` (or the skill's own). This holds for skills begun by use (`auto`) too: using a skill that is only lent never begins it, whatever practice says.

| Value | Effect |
|---|---|
| `none` (default) | Nothing is gained. |
| `accumulate` | Progress is kept and counts once the skill is learned, but the skill stays unlearned. |
| `learn` | Using the skill teaches it. |

## Mastery and specialization

A specialization is a branch marked `specialization: true`, usually with a prerequisite at Expert. Examples are Defensive, Offensive and Precision Swordsmanship, and Offensive, Defensive, Construct and Utility Manipulation. A character may learn several specializations. Nothing is a permanent choice unless the content gives specializations an `exclusive` group. Specializations can have their own techniques, passives and branches. `masteries` lists the skills mastered and the specializations learned, and `specialization_learned` is published when one is learned.

## Trainers

`skill_trainer :village_swordsman, npcs: %w[skills:swordsman], skills: { swordsmanship: { max: 300, xp: 40, fee: { crowns: "10 + level / 10" } } }, techniques: %w[sweeping_cut]`

A trainer is a role that NPC prototypes play. No trainer teaches everything. For each skill a trainer can set:

| Setting | What it does |
|---|---|
| `max` | The highest value the trainer teaches. |
| `min` | Where the trainer's teaching starts. |
| `xp` | The experience a session gives. |
| `fee` | A formula of the student's current value, in any currency. |
| `materials` | Materials consumed, chosen as recipes choose them. |
| `requires` | Conditions for the student. |

The trainer as a whole can also `requires` statistics, faction standing, reputation, quests or achievements.

**Paying.** Training is paid through the economy in one unit. If the fee, the materials, the learning or the experience fails, nothing is paid and nothing changes.

**Dialogue.** Dialogue can offer training. The `skill:<id>>=<n>`, `skill:<id>` and `knows:<technique>` conditions choose the branch, and an `action:` effect runs a `world_action` that calls `api.rpg.train(player, skill, npc: npc)`.

`train` lists what the trainers in the room teach, at what cost, and what is missing. `train <skill or technique>` trains it, and `training_completed` is published.

## Books, scrolls, training equipment and instructors

- **Books and scrolls.** An item's `teaches_skill` (`{"skill", "technique", "xp", "start", "kind": "book"|"scroll", "consume", "requires"}`) teaches a skill or technique, or gives experience: `learn <item>`. It is used up unless `consume` is `false`.
- **Training equipment.** An item's `training` (`{"skills": {"swordsmanship": 6}}`) can be used for `practice <skill>` when it is in the room or carried. The practice limits apply.
- **Instructors.** A player can `teach <who> <skill>` a skill that allows `instructor`. The teacher needs `instructor.min` and can teach up to `share` of their own value, `xp` per session, once per `cooldown` for each pair.

## Integration

- **Combat.** Techniques gate actions. Practice counts hits and defences by weapon class and action. Passives are modifiers that combat formulas read.
- **Equipment, sets and ascension.** These can lend access. Conditions `skill`, `knows` and `wielding` are available everywhere conditions are, including equipment requirements and trainers.
- **Crafting, extraction and gathering.** Practice comes from their events. Recipes, deposits and companions that name a skill as a statistic read it directly.
- **Dialogue, quests and achievements.** Dialogue has its conditions. Quests and achievements can grant skills, and quest-mode techniques are learned when their quest is completed.
- **Factions.** Faction standing works through `requires`, and faction privileges through `skill_source`.
- **Companions, mounts, vehicles and mechs.** Taming and piloting requirements read skills. A pilot's skill may improve handling where a vehicle's content says so. It never changes a vehicle's own durability or structure, because skill passives apply only to the character who has the skill.
- **Transformations, appearance and disguise.** These can lend skills through `skills`.
- **Economy.** Fees and materials are paid through the economy's units.

## Commands

Names and aliases come from `rpg.skill_commands`.

| Command | What it shows or does |
|---|---|
| `skills [<category>]` | (1.0.19) One table: rank and a progress bar for each skill, each category a heading in it, *(temporary)* for access that is only lent. For example, `skills combat` or `skills magic`. |
| `skill <name>` | The skill card. |
| `skill tree [<name>]` | The tree, with each skill's state. |
| `skill progress` | Progress to each skill's next rank. |
| `skill requirements <name>` | What learning a skill needs, against what you have; how it is learned; who teaches it. |
| `abilities`, `techniques`, `spells` `[all \| <name>]` | (1.0.19) What you know as a table by skill (shortcut, cost, cooldown, ready now; *(gear)* or *(lent)* marks access that isn't learned, explained under it), then what you can learn now and how; the rest counted. `all` adds those the game gives and those locked, with what is missing. A name shows one in full: status, skill, shortcuts, cost, cooldown, how to use it or learn it. |
| `train [<skill or technique>]` | What the trainers here teach, or a training session. |
| `learn <technique or book>` | Learns a technique or studies a book. |
| `practice <skill>` | Practises with training equipment here. |
| `masteries` | The skills mastered and the specializations learned. |
| `teach <who> <skill>` | Teaches another player. |

## Presentation

The skill card uses the presentation system's [card](PRESENTATION.md#formatting), so it follows the player's width, theme, character set, colour setting and screen-reader mode. The card shows:

- the skill and its category;
- its description;
- Rank, such as `III - Adept`;
- Progress, such as `650/900`, measured to the next rank;
- Proficiency, as a bar and a percentage of the cap;
- Source: Learned, or each lending source;
- the skill it is a branch of;
- each technique and its state;
- specializations;
- passive effects, and the rank at which each applies.

Screen readers get the same content as labelled lines, without the frame.

## Events

| Event | When |
|---|---|
| `skill_learned` | A skill is learned. |
| `skill_experience_gained` | Experience is gained. |
| `skill_rank_advanced` | A skill crosses a rank. |
| `skill_mastery_achieved` | A milestone or mastery is reached. |
| `technique_unlocked` | A technique opens, whether learned at once or not. |
| `technique_learned` | A technique is learned. |
| `technique_used` | A technique's action completed (with how many its effects changed). |
| `skill_access_granted`, `skill_access_removed` | A source starts or stops lending access. |
| `specialization_learned` | A specialization is learned. |
| `training_completed` | A trainer or instructor session ends. |

`stat_changed` and `stat_rank_changed` are published too, as for every statistic.

## GMCP

`Char.Skills` goes to the player's own client when their skills change, only if what they would see differs from what was last sent:

```json
{"skills": [{"id": "swordsmanship", "name": "Swordsmanship", "category": "combat", "parent": "weapon_mastery",
             "value": 650, "natural": 650, "rank": "Expert", "rank_index": 4, "next_at": 900, "cap": 1000,
             "percent": 65, "learned": true, "sources": ["permanent"]}],
 "techniques": [{"id": "quick_slash", "name": "Quick Slash", "kind": "technique", "status": "learned", "action": "quick_slash"}]}
```

`techniques` lists learned, equipment-usable (`access`), lent (`lent`) and available techniques; locked techniques are left out. `Char.Stats` does not change. Skill categories are not added to it, and skills are not listed in it, so existing clients see what they saw before. `rpg.gmcp` switches both packages.

## Persistence

**Saved.** Learned skills and techniques, progression, the day's practice, and timed and permanent grants are saved in the character's statistics (`sk`), with the rest of the statistics.

**Restored.** They survive logout, restart, hot reboot, transformations, equipment changes and content updates. Content updates are safe because a skill that is removed and later restored keeps what was learned of it.

**Worked out again.** Access lent by equipment, sets, ascension, transformations and packs' sources is not saved. It is worked out again at login and whenever those things change, so it can never outlive its source. Passive modifiers are rebuilt the same way.

## Studio

The Skills workspace, under Character systems, shows:

- skill categories and the skill tree (roots, branches, specializations and prerequisites);
- techniques, with their skills (and alternatives), mode and action;
- trainers, with their NPCs and what they teach;
- each skill's progression preview: per rank, the threshold, the experience from the rank before at given statistics, and the techniques (combinations marked), passives, milestones and specializations that open there; its ancestors and trainers;
- what learning it needs.

Skills are `statistic` records with `scope: "skill"` and a `skill` field. Categories are `stat_category` records with `skill: true`. Techniques, trainers and the policy are `skill_technique`, `skill_trainer` and `skill_policy` records.

Like every statistics record, these go into the geography draft. They are validated, including circular dependencies and rank names, and published by admins, with the draft's history and audit. The draft shows what it would break before it is published.

The workspace uses these endpoints:

| Endpoint | Returns |
|---|---|
| `GET /api/skills/defs` | The tree, live and in the draft. |
| `POST /api/skills/preview` | A skill's progression path. |

## Pack DSL and script API

```ruby
rank_ladder(:skill_ranks) { rank "Novice", 0; rank "Apprentice", 200; rank "Adept", 400; rank "Expert", 650; rank "Master", 900 }
skill_policy ladder: :skill_ranks, max: 1000, temporary_progress: :none, practice_daily: 400
skill_category :combat, name: "Combat"
rpg_skill :swordsmanship, name: "Swordsmanship", category: :combat do
  parent :weapon_mastery
  prereq :weapon_mastery, 50
  stats strength: 8
  scaling strength: 0.2, reflexes: 0.2, perception: 0.1
  methods %w[trainer practice combat book instructor]
  practice on: :combat_hit, xp: 4, when: { weapon_classes: %w[sword] }
  unlock :quick_slash, at: "Novice", mode: :auto, action: :quick_slash
  passive at: "Adept", name: "Sword parrying", mods: [{ stat: :reflexes, op: :add, value: 2 }]
  milestone at: "Master", name: "Sword Master"
  grant on: :quest, id: "skills:the_phantom_blade"
end
configure_rpg_skill(:stealth) { passive at: "Adept", effects: [{ id: "harder_to_detect", amount: 10 }] }
skill_technique :burning_crescent, skills: { swordsmanship: "Adept", fire_manipulation: "Adept" }, mode: :trainer
skill_trainer :hermit, npcs: %w[skills:hermit], requires: { stat: :energy_control, min: 30 }, skills: { energy_manipulation: { max: 900 } }
skill_progression_rule { |entity, skill, amount, source, api| amount }
skill_source(:blessings) { |entity, api| entity["blessed"] ? { "restoration" => 75 } : nil }
practice_event(:spell_cast) { |payload, api| { actor: payload[:caster], target: payload[:target], key: payload[:id] } }
```

`remove_rpg_skill`, `configure_skill_technique`, `remove_skill_technique`, `configure_skill_trainer` and `remove_skill_trainer` change other packs' definitions. The pack names `rpg_skill` and `skill_technique` keep the generic `skill`/`ability` content kinds as they were.

Scripts use `api.rpg`:

| Task | Methods |
|---|---|
| Ownership | `api.rpg.has_skill?(e, id)`, `api.rpg.learned_skill?(e, id)`, `api.rpg.skill_sources(e, id)` |
| Proficiency | `api.rpg.skill_value(e, id)`, `api.rpg.skill_level(e, id)`, `api.rpg.skill_mastered?(e, id)` |
| Requirements | `api.rpg.skill_requirements(e, id, via:)` |
| Learning | `api.rpg.learn_skill(e, id, via:, force:)`, `api.rpg.learn_technique(e, id, via:, force:)` |
| Experience | `api.rpg.award_skill_xp(e, id, amount, source:, op:)` |
| Temporary access | `api.rpg.grant_skill_access(e, id, source:, value:, duration:)`, `api.rpg.revoke_skill_source(e, source)`, `api.rpg.refresh_skill_sources(e)` |
| Techniques | `api.rpg.technique_status(e, id)`, `api.rpg.technique_known?(e, id)`, `api.rpg.resolve_skill_unlocks(e)` |
| Training | `api.rpg.train(e, what, npc:)`, `api.rpg.teach(teacher, student, id)`, `api.rpg.use_skill_item(e, item)`, `api.rpg.practice(e, id)` |
| Passive effects | `api.rpg.skill_effects(e)` |

## Settings

| Setting | What it holds |
|---|---|
| `rpg.skill_commands` | The players' command names and aliases. |
| `rpg.gmcp` | Switches `Char.Skills`, as it switches `Char.Stats`. |

The skill policy is content (`skill_policy`), not configuration:

| Policy key | What it sets |
|---|---|
| `ladder` | The default rank ladder for skills. |
| `max` | The default cap. |
| `multiplier` | The experience multiplier. |
| `temporary_progress` | `none`, `accumulate` or `learn`. |
| `temporary_stacking` | `highest` or `stack`. |
| `practice_cooldown` | The cooldown between practice awards for one skill. |
| `practice_daily` | The daily cap on practice experience. |
| `repeat_window`, `repeat_decay` | How repetition is reduced. |
| `out_of_play` | (1.0.37) Skills the game doesn't use: left out of `skill tree`, help and lookups for those who don't have them. |
| `stat_ref` | The statistic value that scaling is measured against. |
| `methods` | The default acquisition methods. |

## Tests

| File | What it covers |
|---|---|
| `test/unit/test_skills.rb` | Definitions and the hierarchy; cycles and missing references; learning and prerequisites; experience, scaling, caps, ranks and milestones; techniques and the combat gate; combinations; passives; temporary access from equipment, transformations and pack sources; the temporary-progress policies; trainers and their refusals; books, posts and instructors; practice and its limits; quests, achievements and dialogue; persistence across a restart; commands; `Char.Skills` |
| `test/integration/test_skills_studio.rb` | The workspace, the preview, records in the draft (a cycle reported), permissions, and the view in the real front end |
