# The engine's packs, and what each needs

The engine comes with 28 packs, each of which can be left out, and an optional one that joins their demonstration areas. Four of them, for water, air and space, are new in 1.1.5. A server loads the ones in `game.content_packs`, in that order; the order of the ready-made [config/yamimud.yml](../config/yamimud.yml) suits every selection.

"Needs" is the smallest set with which a pack has no errors and no warnings under the strict check (`bin/yamimud --check-content PACK,PACK --strict`). `test/unit/test_pack_loading.rb` holds this table true: it checks and boots every row.

| Pack | What | Needs |
|---|---|---|
| `example` | the starting hall and sample content | nothing |
| `worldkit` | terrains, calendar, climates | nothing |
| `rpg` | the eight statistics | nothing |
| `resources` | Health, Stamina, Energy | nothing |
| `equipment` | equipment, crafting, item sets | nothing |
| `combat` | combat and projectiles | `rpg`, `resources`, `equipment` |
| `vehicles` | mounts, vehicles, mechs, ships, drones | `worldkit`, `rpg`, `resources`, `equipment` |
| `economy` | money, shops, trade | `equipment` |
| `advancement` | equipment advancement | `equipment` |
| `appearance` | looks, descriptions, introductions, disguises | `equipment` |
| `effects` | status effects | `equipment`, `appearance` |
| `ranks` | equipment ranks | `equipment`, `advancement` |
| `skills` | skills and techniques | `rpg`, `resources`, `equipment`, `combat`, `skill_combat` |
| `skill_combat` | skills in combat | `rpg`, `resources`, `equipment`, `combat` |
| `ascension` | equipment ascension | `equipment`, `advancement`, `appearance`, `effects` |
| `companions` | companions | `worldkit`, `rpg`, `resources`, `equipment`, `vehicles` |
| `parties` | parties | nothing |
| `notes` | notes, boards, journals | nothing |
| `extraction` | resource gathering | `worldkit`, `equipment` |
| `territory` | territorial claims | `worldkit` |
| `property` | property and real estate | `equipment` |
| `warfare` | faction warfare | nothing |
| `construction` | building | nothing |
| `achievements` | achievements, titles, leaderboards | nothing |
| `environments` | kinds of places, ways of moving, cold, pressure, breath, radiation ([ENVIRONMENTS.md](ENVIRONMENTS.md)) | `rpg`, `resources` |
| `aquatic` | swimming, diving, boats, ships, submarines; Saltmere | `worldkit`, `rpg`, `resources`, `equipment`, `combat`, `vehicles`, `environments` |
| `aviation` | flying, gliding, aircraft; Skyfield | the same |
| `space` | orbit, spacecraft, stations, a moon; Starport | the same |
| `showcase` | joins the areas above into one world, and the visitors' rooms | `example`; joins whichever of the others are on ([SHOWCASE.md](SHOWCASE.md)) |

- `skills` and `skill_combat` belong together: the first has the skills and techniques, the second the actions those techniques perform.
- `aquatic`, `aviation` and `space` do not need one another. They add trainers, shops, companions, deposits and blueprints when the packs for those are on.
- The smallest server is `example` alone, or a pack of your own ([how](guides/CONTENT_PACK_DEVELOPMENT.md)).
- With `game.strict_content: true`, as in the ready-made configuration, a server refuses to start if any pack fails to load; with `false` it skips that pack, logs why, and goes on.

A pack can ask whether another is on, for what it adds only beside it: `pack?(:combat)` (1.1.2) is true when that pack comes before it in `game.content_packs`.
