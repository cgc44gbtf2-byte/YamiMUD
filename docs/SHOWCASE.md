# The showcase

An optional pack, `content/showcase`, for a server that shows what the engine does. It joins the demonstration areas of the 28 engine packs into one world to walk through, and gives visitors a place to sit, eat and watch. Nothing in the engine or its packs needs it or knows of it. `bin/yamimud --config config/showcase.yml` starts it, with a world, data and ports of its own beside the game's (1.2.0). To do without it, take `showcase` out of `game.content_packs`.

## The world

- **The Crossways**, west of the Hall of Arrival: the Hall of Trades (Smithy, Forgehall, Market Square, Dressing Room, Tanners' Lane) is north, the Hall of Arms (Training Grounds, Training Arena, Hall of Laurels, Motor Pool, Kennels) west, the Hall of Lands (Fallow Reach, the Marches, the Contested Front, the Wilds) south. The Scriptorium is north of the Silent Library.
- **The visitors' rooms**, south of the Hall of Arrival: Visitor Lounge, Cafeteria, Terrace, Viewing Gallery, Guest Rooms, Bath House. `help visitors` explains them in the game.

- **Tidegate** *(1.1.4)*, reached from the Hall of Lands (west): three areas that show [maps and navigation](MAPPING.md#the-demonstration). Tidegate Harbor has three floors, an inn, a private cottage, a lighthouse, and a bridge one can walk under. The Undertide below it is a map space of its own, behind a secret way, with tunnels that do not add up, a flooded stair and a chute out that goes one way. Lantern Isle is across the water, by a ferry with a timetable and a fare. `help tidegate` is their guide. They need no other pack; the ferry's fare, the cottage's owner and the isle's contested territory appear with the packs `economy`, `property` and `territory`.

- **Saltmere**, **Skyfield** and the **Starport** *(1.1.5)*, reached from the Hall of Lands (northeast, northwest and up): the sea, the air and space, each with a school, a shop and vessels ([what is where](ENVIRONMENTS.md#the-demonstration-areas)).

The ways between the areas are made when the server starts: only where both rooms exist, so any selection of packs is whole, and never over an exit someone built. An existing world is joined the same way. A world saved by the ready-made copy of 1.1.1, which had these rooms in the `sanctum` area, keeps them as they are; the commands work there too.

Two rooms can't be walked to, `companions:limbo` and `companions:pens`: the companion system keeps companions there that are away. A canoe from the Hall of Lands crosses the motor pool's river.

## Settings

The `showcase` section of `config/showcase.yml`, read only by this pack:

| Setting | Default | |
|---|---|---|
| `purse` | 5000 | copper bits each new character starts with, once; 0 for none |
| `open_keep` | true | the Wardens' Keep admits visitors (set once; what its holder or staff decide later stands) |
| `cafeteria.held` | 5 | servings of one guest that may exist at once |
| `cafeteria.per_hour` | 20 | servings one guest gets in any hour |
| `cafeteria.keeps_minutes` | 30 | then a serving spoils and is gone |
| `provisions.restores` | 5 | Health from food, Stamina from a drink |

## Free food

`menu` lists it, `menu stew` gets some. A guest's servings are remembered wherever they are: dropping one, putting it in a chest or leaving it behind doesn't make room for another. Each is bound to its guest, so it can't be given away, picked up by someone else, or sold; only its guest can eat it.

## Eating and drinking

`eat` and `drink` work on anything carried that has the item flag `food` or `drink`. Out of a fight it is done at once. In a fight it is the combat action `consume_provision`, by the rules of the fight's mode: a turn when it is turn-based, a round of preparation and one of execution in rounds, 1 s of preparation elsewhere; it can be interrupted, has its recovery, and a cooldown of 12 s shared by food and drink. The item goes only when what it gives has been given: broken off, or gone by then, nothing is lost or gained.

## The Viewing Gallery

`watch` tells what the guest would make out standing in the arena, by the engine's own rules of perception and recognition ([APPEARANCE.md](APPEARANCE.md)): nobody hidden, invisible or in the dark, and a stranger by their looks, not their name.

## Tests

`test/unit/test_showcase.rb` (this pack) and `test/unit/test_pack_loading.rb` (each pack by itself, all of them, and the showcase with any of them). The engine's own tests don't load it.
