# World content as a file

Areas, zones and records can be written to a file and read into another YamiMUD, or into the same one under another name (1.3.0). Administrators only. This is for **content**: [backups](OPERATIONS.md) are for everything, and stay the way to keep a game safe.

```
export town hills                  two areas
export zone:north                  a zone with all its areas
export records:quest               every global quest
export record:faction:wardens      one record
export town only npcs,quest as smiths.json
```

Files are in `data/exports`, `.json` or `.yml`.

## What is in it

Rooms with exits, NPC, item and vehicle prototypes, resets, and every kind of record: quests, dialogue, shops, factions, deposits, territories, triggers, timers, conditions and those of packs. Each file has a format version, what it was made from, a checksum, and a list of what it **needs**: other areas, prototypes, records and packs' definitions it points to without holding them.

**Never in it:** accounts, characters, builders' and owners' names, what players built or placed, vehicles' insides, things lying about, money, and Ruby. A pack's code travels as a pack.

## Reading one in

```
import                             the files there are
import smiths.json                 what it would change; nothing is done
import apply smiths.json           does it
import apply smiths.json replace   ... putting the file's version over what differs
import apply town.json as newtown  ... as an area of another name
```

| Mode | Where something is there already and differs |
|---|---|
| (none) | nothing is imported, and the differences are listed |
| `skip` | what is there stays; the rest is added |
| `replace` | the file's version is put in its place |

First everything is looked at: the format, the checksum, every room, exit, prototype and record by the same rules as in the Studio, and whether what it needs is there. Any error ends it there. Then it is **all or nothing**: if one step fails, everything is put back as it was. Nothing is ever deleted: what the file does not mention stays. Builders, owners and players' rooms of an area that is replaced stay, too. Every area changed gets a revision (`revision list <area>`), so an import can be taken back later.

`as` renames an area and everything inside the file that points to it. It is how a region is copied within one game.

## In the Studio

**Import & Export** under Administration: choose what, download it; paste or choose a file, see what it would change, and apply that. The same rules and permissions hold.

**Large files.** Looking at a file takes about half a second for each 1,000 rooms, and the game waits for it. The Studio takes files up to half a megabyte; larger ones go into `data/exports` and are read with the command.

## Trust

A file is data, and is read as such: no YAML objects or aliases, at most 16 MB; the commands read only from `data/exports`, and follow no links. Still, a file decides what quests give and what triggers do. Look at what `import` lists before applying one that is not yours.
