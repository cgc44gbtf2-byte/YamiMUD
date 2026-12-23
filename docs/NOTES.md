# Notes and boards

*(1.0.0)* Bulletin boards, letters between players, personal journals and written items (books, letters, scrolls, signs, documents), with one shared multiline editor. The system is pure Ruby, genre-independent and optional: it assumes no setting, faction or guild, and a game without it is exactly as it was.

- [Enabling and removing](#enabling-and-removing)
- [Definitions](#definitions)
- [Boards](#boards)
- [Permissions](#permissions)
- [Notes](#notes)
- [Reading](#reading)
- [Drafts and the editor](#drafts-and-the-editor)
- [Letters](#letters)
- [Journals](#journals)
- [Written items](#written-items)
- [Notifications](#notifications)
- [Moderation](#moderation)
- [Limits and sanitising](#limits-and-sanitising)
- [Persistence](#persistence)
- [Extension hooks](#extension-hooks)
- [Commands](#commands)
- [Configuration](#configuration)
- [Script API](#script-api)
- [Events](#events)
- [GMCP](#gmcp)
- [Studio](#studio)
- [Security](#security)
- [Tests](#tests)

## Enabling and removing

The system is dormant until a content pack or a Studio record declares a board. The bundled `notes` pack switches it on:

```yaml
game:
  content_packs: [example, worldkit, notes]
```

It gives an announcements board (staff write, everyone hears), a general OOC board, a staff-only board, an in-character town notice board standing in the Scriptorium (an area of the pack, with books, letter paper, a scroll, a read-only sign, a charter to sign, quills and ink), five journal folders, quill and ink as a writing material, ten note types for other systems to hook, and the `boards`, `notes`, `journal` and `writing` help pages.

`notes.enabled: false` (config) or `notes_policy enabled: false` keeps the definitions and every note but switches the system off. Without the pack, the commands answer "There are no boards in this world", nothing is saved and nothing else changes. Writable item prototypes (the `writable` key) are checked by the prototype schema whether or not the system runs.

## Definitions

Six kinds, declared in a pack (`note_board`, `configure_note_board`, `remove_note_board` and so on) or as global records in the Studio (`note_board`, `note_category`, `note_type`, `journal_folder`, `writing_material`, `notes_policy`), edited through the geography draft:

```ruby
note_category :community, name: "Community", order: 2
note_board :general, name: "General", category: :community, class: :ooc, subscribed: true, archive_days: 90
note_board :town, name: "Town notice board", scope: :object, objects: %w[notes:notice_board], class: :ic, anonymous: :allowed
note_board :guild, name: "Guild hall", requires: { "props" => { "guild" => "smiths" } }
note_board :council, name: "Council", scope: :private, members: %w[Ada Bram]
note_type :bounty, name: "Bounty", fields: %w[target reward], expires_days: 14, hook: :bounty_office
journal_folder :research, name: "Research"
writing_material :ink, name: "Quill and ink", tools: %w[notes:quill], consumes: { "notes:ink" => 1 }
notes_policy max_length: 8000, cooldown: 20, letters: true
```

A board's fields:

| Field | Meaning |
|---|---|
| `name`, `description`, `category`, `order` | how it is listed |
| `scope` | `global`, `area` (`areas`), `room` (`rooms`), `object` (`objects`: prototypes of the physical board) or `private` (`members`) |
| `remote` | used from anywhere although it has a place |
| `class` | `ooc` or `ic` |
| `listed` | false: not in `boards` (still usable by name) |
| `requires` | who the board exists for at all (an [access spec](#permissions)); others are told there is no such board |
| `access` | per permission: `read`, `write`, `reply`, `edit`, `delete`, `pin`, `lock`, `archive`, `moderate` |
| `members` | a private board's members (character names) |
| `anonymous` | `never`, `allowed` or `always` |
| `types` | note types that may be posted |
| `retention_days`, `archive_days` | notes are removed, or archived, this old (0: never) |
| `capacity`, `max_length`, `max_subject`, `cooldown`, `rate` | limits (else the policy's) |
| `notify` | `subscribers`, `eligible` (every reader) or `none` |
| `important` | everyone who can read it hears of new notes, whatever they subscribe to |
| `subscribed` | readers start subscribed |
| `threads`, `colors` | replies allowed; colour codes kept |

Definitions are validated as they load (scopes need their places, categories and types must exist, access specs use known keys, materials name prototypes); a pack with a bad definition fails to load, a bad Studio record is refused.

## Boards

`boards` lists the boards a character can read from where they stand, by category, with unread counts. Global boards are read anywhere; area and room boards in their area or room; a physical board where one of its objects stands (or is carried), unless it is `remote`. Staff reach every non-private board from anywhere.

Board identifiers never change, and notes are numbered per board for good: deleting a note leaves a gap, never a renumbering.

## Permissions

Each permission is checked separately, by the notes system itself, whoever asks (a command, the Studio, a script, a search, a notification). An access spec is a set of requirements, all of which must hold:

| Key | Holds when |
|---|---|
| `role` | the account's role is at least this (`player`, `builder`, `admin`, `owner`) |
| `staff` | the account's role is at least the policy's `staff_role` (`admin`) |
| `author` | the character wrote the note |
| `characters`, `accounts` | the character or account is named |
| `flags` | the character has any of the flags |
| `props` | the character's props have these values (a list: any of them) |
| `standing` | the character's standing with each faction is at least this |
| `builders` | the account builds the board's area (or the place it is used at) |
| `owners` | the character owns the physical board or its room (`owner`/`owners` props) |
| `members` | a member of the board |
| `ic` | true: in character (not flagged `ooc`); false: out of character |
| `rules` | each named `board_access_rule` says yes |
| `any` | any one of a list of specs holds |

Defaults: everyone reads, writes and replies; the author edits and deletes their own note; staff pin, lock, archive and moderate. A holder of `moderate` has pin, lock, archive, edit and delete too. Organization, faction, guild and property boards are expressed with `requires` (props, standing, flags, owners) or a `board_access_rule` from the pack that owns the organization.

A private board exists only for its members (and whoever its own `read` rule names): to anyone else it is "no such board", in listings, searches, subscriptions, notifications and the Studio. Staff moderate private boards only through `notemod` and the Studio, and every look is logged.

## Notes

A note has a number, board, author (character and account), subject, body, timestamps, edit count and editor, an optional parent (a reply) and thread root, a status (`published`, `archived`, `deleted`), pinned and locked flags, an optional type with fields and an expiry, mentions, and the IC/OOC class of its board.

- **Write** (`note write`), **reply** (`note reply`, `quote` to start from the note's words), **edit** and **delete** (the author, or moderators), **forward** (to another board, or as a letter), **pin**, **lock** (no more replies) and **archive** (moderators).
- **Anonymous** posts, where the board allows, show the policy's `anonymous_name`; the author is kept, and staff see it (`notemod author`). Searching by author never unmasks one.
- **Deletion** leaves a tombstone (who, when, why) that staff can restore, purged after `deleted_days`. A deleted note's subject and body are hidden everywhere a reader could meet them: board lists, thread headers and lines, searches and bookmarks. A reply whose subject only repeats that of a deleted note anywhere above it in the thread shows "Re: [deleted]". A reply's quote of a deleted note is taken out, and a quote of a reply shows that reply as it now reads, so nested quotes go too. The reply's own words stay. Quoting, forwarding and replying start from what readers may see, so nothing deleted is copied into new notes or letters. This holds after the tombstone is purged (and after any note with replies is removed for good): the board keeps only digests of what the replies may repeat (its subject, the quote of it), persisted with the board and bounded to 5,000 entries. Staff see everything through `notemod read`.
- **Edits are atomic**: the permission, lock, subject, body and pack filters are all checked against the new text before the note changes, so a refused edit changes nothing.
- **Expiry**: a typed note expires after its type's `expires_days`; the hourly sweep archives or removes notes by the board's retention and purges old tombstones.

## Reading

`board <board> [page]` lists newest first, pinned notes on top, with unread marks; `board read <board> <#>` reads one; `board thread <board> <#>` shows a note and its replies indented. `board archive` lists archived notes. `note unread` (or `next`) reads the next unread note anywhere, then unread letters. `board catchup` marks a board read. Read state is a high-water mark plus the notes read out of order, so it stays small on large boards.

`board search [<board>|all] <words> [by <author>] [subject <words>] [since <date>] [before <date>]` searches the boards the reader can read from where they are, and their own letters; results are capped (50).

`board subscribe`/`unsubscribe` choose what you hear about; `note bookmark <board> <#> [label]` keeps a note at hand (`note bookmarks`; a bookmark to a note that is gone shows nothing of it).

Everything goes through the presentation system: widths, wrapping, paging, themes, screen-reader output and ANSI. Text is stored as typed (cleaned) and escaped when shown, so colour codes appear as written unless the board allows `colors`.

## Drafts and the editor

Everything written at length goes through one editor (`Session::Handlers::NoteEditor`): lines are added as typed, and

| Command | Does |
|---|---|
| `.` | finish (post, send, save the entry, write the page) |
| `.s` | save the draft and stop |
| `.q` | give up (the draft is dropped) |
| `.l` | list the lines, numbered |
| `.p` | preview as it will look |
| `.i N text`, `.r N text`, `.d N`, `.d N-M` | insert before, replace, delete |
| `.c` | clear |
| `.t subject` | change the subject |
| `.h` | help |
| `..text` | a line starting with a dot |

Each change is saved to the writer's draft at once, so a dropped connection, a crash or a restart loses nothing: at the next login the summary mentions open drafts, `note drafts` lists them, `note continue [#]` reopens one, `note publish <#>` finishes it as it is, `note drop <#>` throws it away. If finishing fails (empty, too long, the board is locked), the editor stays open with the reason. Drafts are capped by `drafts` per character.

Short texts skip the editor: `note write general Hello = text` (`\n` for a line break).

## Letters

`note send <player>[,<player>] <subject> [= <text>]` writes a letter that only its author and recipients can read, wherever they are (`note letters`, `note reply letters <#>`). Letters live on an internal board, `_letters`, with no listing; each person's letter box keeps the newest `letter_box`. `letters: false` in the policy switches them off.

## Journals

A journal is its owner's alone: entries in folders (the pack's `journal_folder`s and up to `custom_folders` of their own), written, read, edited, moved, deleted and searched with `journal`. No player command reads another's journal. Staff can (`notemod journal <player>`), and each look is logged in the moderation log.

## Written items

An item prototype becomes writable with a `writable` key:

```json
"writable": { "kind": "book", "pages": 10, "page_length": 1500, "signable": true, "copyable": true }
```

| Key | Meaning |
|---|---|
| `kind` | `book`, `letter`, `scroll`, `sign`, `document` (a label) |
| `pages`, `page_length` | size |
| `title`, `text` | what is written to begin with |
| `readonly` | can't be written on (a sign, a charter) |
| `permanent` | written once, for good |
| `signable`, `sealable`, `copyable` | what can be done to it |
| `material` | a `writing_material` needed to write (tools carried, supplies used up) |

`read <item> [page]` (also a physical board: `read board`), `write <item> [page] [title <title>] [= <text>]` (the editor without `=`), `sign`, `seal`, `unseal` (anyone holding it can break a seal, and it shows who) and `copy <item> to <blank>`. Writing needs the item carried; reading needs it at hand; something that can't be picked up (a charter on a lectern) is signed where it lies. The writing is stored on the item itself (its `doc` prop), so it moves, trades and persists with it, through every inventory and ownership rule. Copies carry the writing and title, never signatures, seals or history. (1.0.14) A read-only book a game writes may carry a contents page of its own (the `doc` prop's `contents`, which may hold links): `read <item>` without a page shows it rather than every page at once, and `read <item> <page>` reads a page as before. Players never write one.

**Signatures vouch for content.** A signature records a digest of the title and every page as they were when signed. Writing on a signed document makes a new revision: the signatures move to the document's history together with the digest of what they signed (up to 20 revisions are kept), and the new text is unsigned until it is signed again. A signature whose digest no longer matches the content, because it was changed some other way (a prop edited by hand, a script), is shown as void. Signatures made before digests were kept stand as they were.

**Nothing is used up for nothing.** Place, state, page, text and title are all checked before any material is used or the item changes, so a refused write costs no ink.

## Notifications

When a note is posted, each online reader is told if they could read the board (checked for them, ignoring where they stand) and want to hear: the board is `important`, or their preference (`note prefs live all|subscribed|none`) and the board's `notify` say so. Mentions (`@name`) reach a reader who can read the board even if unsubscribed (`note prefs mentions off`). Nothing is said to anyone who can't read the board, so a private board's membership and an organization's notes never leak. At login a summary gives unread counts, new letters and open drafts (`note prefs login off`). GMCP carries the same, without bodies.

## Moderation

`note report <board> <#> <reason>` files a report (staff online are told). `notemod` (admin): `reports`, `resolve <#> [outcome]`, `log [n]`, `pin|unpin|lock|unlock|archive|unarchive|delete|restore <board> <#> [reason]`, `author <board> <#>`, `read <board> <#>` (any note, including deleted ones and private boards), `journal <player>`. `boardadmin` (admin): `list`, `info <board>`, `sweep`, `save`, `purge <board> confirm`. Every action is in the moderation log (bounded by `log_size`), and Studio actions are audited too.

## Limits and sanitising

Per account (alts share them; staff are exempt): a cooldown between posts (`cooldown`), posts per hour per board and overall (`rate`), and the same text twice within `duplicate_seconds` is refused. Subjects and bodies are cleaned of control and protocol characters (telnet, ANSI, invalid UTF-8) and capped (`max_subject`, `max_length`, `max_lines`). A board at `capacity` drops its oldest archived notes to make room, or refuses. `note_filter`s from packs can refuse text.

## Persistence

Through the engine's store: `notes/boards/<id>.json` (a board's notes and its sequence), `notes/people/<id>.json` (journal, drafts, read state, subscriptions, bookmarks, preferences), `notes/moderation.json` (reports and log). Changes are written in one transaction a few seconds after they happen and at every save, shutdown and hot reboot, so notes survive restarts and copyovers.

Nothing counts as saved until the store confirms it. Each board, person and the moderation record carries a revision. A write takes the revisions it carries with it and marks them saved only when it succeeds, whether it raises at once or reports to the callback of a background write. A failed write leaves everything unsaved and tries again later (5 s, then 10 s, 20 s, up to 5 minutes). A change made while a write is in flight stays unsaved for the next write, and a late confirmation of an older write never clears it. A forced write (save, shutdown, hot reboot) tries three times at once, reports whether it succeeded, and otherwise keeps the changes for the retries. `stats_h` counts `save_failures`.

A forced write that still fails after its retries is reported to the engine. `Engine#save_all!` first saves the world, then raises `StorageError` ("saved the world, but not notes (...)") instead of returning success. So shutdown reports that saving failed and leaves the running marker for recovery on the next boot, and a hot reboot (`copyover`) is cancelled before it would exec, with players told to play on and the admin told why. Once a later write succeeds, saves report success again. Data is checked as it is read. Writing on items persists with the items.

## Extension hooks

The notes system implements no faction, guild, bounty, war or property mechanics. It offers:

- **note types** (`note_type`) with fields and expiry, and `note_type_hook(:id) { |event, note, board, api| }` called on `posted`, `edited`, `deleted` and `expired`;
- **access rules** (`board_access_rule`) for membership a pack owns;
- **filters** (`note_filter`) on text;
- **system posts**: `api.notes.post_system(board, subject:, body:, type:, fields:)`;
- **events** for everything below.

The `notes` pack declares placeholder types (announcement, recruitment, treaty, war, bounty, contract, quest, property, settlement, guild) for such systems to hook.

## Commands

| Command | Use |
|---|---|
| `boards` | the boards here, with unread counts |
| `board` (`bboard`) | `[<board>] [page]`, `read`, `thread`, `search`, `subscribe`, `unsubscribe`, `archive`, `catchup`, `info` |
| `note` (`notes`) | `write`, `reply`, `edit`, `delete`, `forward`, `unread`/`next`, `catchup`, `drafts`, `continue`, `publish`, `drop`, `bookmark(s)`, `send`, `letters`, `report`, `prefs`, `search`, `read` |
| `journal` | `[folder]`, `write`, `read`, `edit`, `delete`, `move`, `search`, `folders`, `folder add/remove` |
| `read`, `write`, `sign`, `seal`, `unseal`, `copy` | written items |
| `notemod`, `boardadmin` | staff (admin) |

`board` shares its name with the vehicles' `board <vehicle> [position]`. Without the notes system, `board` is the vehicles' command, as before. With both, a line about notes (no words, a notes word such as `read`, or a board the player knows of) goes to the boards, and anything else to the vehicles. A board can't be named after a vehicle someone wants to board, so name boards accordingly, or rename the command (`notes.commands.board`).

## Configuration

```yaml
notes:
  enabled: true
  commands: {}   # rename: {note: post, board: bboard}
  aliases: {}    # add: {journal: [diary]}
```

The policy (`notes_policy`, or the `notes_policy` record `default`): `max_length` 8000, `max_subject` 80, `max_lines` 400, `cooldown` 20 s, `rate` 30 an hour, `capacity` 1000, `retention_days`, `archive_days`, `deleted_days` 30, `edit_minutes`, `duplicate_seconds` 600, `drafts` 10, `journal_entries` 500, `journal_length`, `custom_folders`, `letters` true, `letter_box` 200, `mentions` true, `login_summary` true, `anonymous_name` "Anonymous", `page_size` 15, `reports` 500, `log_size` 2000, `colors` false, `staff_role` admin, `protocol` true, `documents` (default `pages`, `page_length`, `max_pages`, `material`, `copy_material`).

## Script API

`api.notes` is the system: `post_system(board, subject:, body:, type:, fields:, author:)`, `notes_on(board, status:)`, `note(board, num)`, `can?(character, board, perm)`, `boards_for(character)`, `unread_count(character, board)`, `send_letter(character, names, subject:, body:)`, `journal_write(character, title:, body:)`, `stats_h`.

## Events

| Event | Data |
|---|---|
| `note_posted`, `note_replied` | note, board, author, parent |
| `note_edited` | note, board, by |
| `note_deleted` | note, board, by |
| `note_pinned`, `note_locked`, `note_archived` | note, board, by, on |
| `note_expired` | note, board |
| `note_read` | note, board, reader |
| `note_letter_sent` | note, author, to |
| `note_reported` | board, num, by, why |
| `note_moderated` | by, action, board, num, why |
| `note_subscription` | character, board, on |
| `journal_written` | character, entry (its number), folder |
| `document_written`, `document_read`, `document_signed`, `document_sealed`, `document_unsealed`, `document_copied` | character, item (from), page |

## GMCP

- `Notes.Unread`: `total`, `letters` (unread), `boards` (`id`, `name`, `unread`, `important`) the character follows and can read from anywhere; sent at login and after changes.
- `Notes.Notify`: `kind` (`post`, `reply`, `mention`, `letter`), `board`, `board_name`, `num`, `subject`, `author` (as shown: anonymous stays anonymous); never a body, and only to someone who may read it.

## Studio

The **Notes & Boards** tab:

- **Definitions**: categories, boards (scope, places, access, members, anonymity), note types, journal folders, materials and the policy, edited as global records through the geography draft, live and draft side by side with their problems; where each physical board stands in the world. (`GET /api/notes/defs`)
- **Preview**: a board's list or a note as players see it, at a width, for a live board or a draft record, with a sample text; nothing is written and no one's notes are shown. (`POST /api/notes/preview`)
- **Boards** (admins): every board with its counts and reports; its notes page by page (deleted and archived too, anonymous authors shown), with pin, lock, archive, delete, restore and purge. A private board's notes are shown only on an explicit, logged ask. (`GET /api/notes/boards`, `GET /api/notes/board`, `POST /api/notes/action`)
- **Moderation** (admins): open reports (resolve), the moderation log. (`GET /api/notes/moderation`, `POST /api/notes/resolve`)

Letters and journals are not in the Studio.

**Private boards in the Studio.** A board is private if its scope is `private` or it has a member list. Only the notes staff role (the policy's `staff_role`, `admin` by default) can see private boards anywhere in the Studio:

- the Notes tab's definitions (live and draft), problems, overrides and placements;
- the generic record routes (`/api/records`, `/api/record` and its create, set and delete), which answer as if the record weren't there, and the in-game record commands, which follow the same rule;
- geography draft and revision diffs, which leave out even the ids;
- previews, where a private board is "not found";
- the boards, board, action, moderation and resolve routes, including reports and log entries about private boards.

A preview never reads live notes. It renders only its sample note, with no replies, no parent and no read state but the sample reader's own.

## Security

Every action is checked by the notes system, never by its callers: board existence, reach, each permission, limits, note state. Hidden and private boards answer "no such board". Search, notifications, GMCP, the Studio and bookmarks go through the same checks. Text is cleaned of control codes and escaped when shown. Staff access to private boards and journals is logged. Saved data is checked as it is read, and storage is bounded (capacity, retention, letter boxes, drafts, journal entries, logs).

## Tests

`test/integration/test_notes.rb` (permissions, private and organization boards, proximity, physical boards, posting, editing, threads, stable numbers, limits, sanitising, anonymous posts, the editor and draft recovery after a disconnection, unread tracking, bookmarks, search, notification privacy, mentions, login summaries and GMCP, letters, journals, moderation, retention and expiry, restarts and hot reboots, batched saving, a 3,000-note board), `test/integration/test_notes_writing.rb` (written items, the editor's commands, definitions and their validation, type hooks, GMCP privacy, the Studio API) and `test/integration/test_notes_studio.rb` (the tab in the real front end). The main protections were mutation-checked: removing each makes a test fail.
