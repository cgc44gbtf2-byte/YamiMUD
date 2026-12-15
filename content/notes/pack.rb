# frozen_string_literal: true

# Notes and boards (docs/NOTES.md): bulletin boards, letters, personal
# journals and written items. This pack switches the notes system on with
# a small, genre-neutral set: an announcements board (staff write,
# everyone hears), a general OOC board, a staff-only board, an IC notice
# board standing in the Scriptorium (read where it stands), journal
# folders, quill and ink, and note types that other systems can hook
# (announcement, recruitment, treaty, war, bounty, contract, quest,
# property, settlement, guild). The types carry fields and expiry only:
# the systems that act on them hook them (note_type_hook) without this
# pack implementing any of them.
#
# A game renames, removes or adds boards, categories, types, folders and
# materials (configure_note_board, remove_note_board... or records in the
# Studio's Notes tab) and sets its own notes_policy. Without this pack,
# or with every board removed, the system stays dormant.

notes_policy max_length: 8000, cooldown: 20, rate: 30, letters: true, mentions: true, login_summary: true

note_category :news, name: "News", description: "Announcements from the people who run the game.", order: 1
note_category :community, name: "Community", description: "Talk among players.", order: 2
note_category :world, name: "In the world", description: "Boards that exist in the game world.", order: 3
note_category :staff, name: "Staff", description: "For the staff.", order: 9

note_board :announcements, name: "Announcements", category: :news, class: :ooc, important: true, subscribed: true,
                           description: "News from the staff. Everyone hears of a new announcement.",
                           access: { "write" => { "staff" => true }, "reply" => { "staff" => true } }, types: %w[announcement], order: 1
note_board :general, name: "General", category: :community, class: :ooc, subscribed: true, archive_days: 90,
                     description: "Anything about the game: questions, ideas, meeting up.", order: 2
note_board :staff, name: "Staff", category: :staff, class: :ooc, listed: false,
                   description: "Notes among the staff.", requires: { "staff" => true }, order: 9
note_board :town, name: "Town notice board", category: :world, class: :ic, scope: :object, objects: %w[notes:notice_board],
                  anonymous: :allowed, archive_days: 30, max_length: 3000,
                  description: "Notices pinned up by the townsfolk, read where the board stands.",
                  types: %w[recruitment bounty contract quest property], order: 3

journal_folder :journal, name: "Journal", description: "Everyday entries.", order: 1
journal_folder :backstory, name: "Backstory", description: "Who your character was before.", order: 2
journal_folder :diary, name: "Diary", description: "In character, day by day.", order: 3
journal_folder :research, name: "Research", description: "What you have found out.", order: 4
journal_folder :quests, name: "Quests", description: "Tasks, leads and promises.", order: 5

writing_material :ink, name: "Quill and ink", description: "A quill to hold and ink to spend: one pot a page.",
                       tools: %w[notes:quill], consumes: { "notes:ink" => 1 }

{ announcement: ["Announcement", %w[], 0], recruitment: ["Recruitment", %w[group contact], 30], treaty: ["Treaty", %w[parties terms], 0],
  war: ["Declaration of war", %w[against reason], 0], bounty: ["Bounty", %w[target reward], 14], contract: ["Contract", %w[task pay], 14],
  quest: ["Quest", %w[task reward], 30], property: ["Property", %w[place price], 30], settlement: ["Settlement", %w[place], 0],
  guild: ["Guild", %w[guild], 0] }.each_with_index do |(id, (name, fields, days)), i|
  note_type id, name: name, fields: fields, expires_days: days, order: i + 1
end

help_topic :boards, summary: "Bulletin boards: read, post, reply, search.", category: :communication,
                    keywords: %w[board boards bulletin note notes post reply thread subscribe unread search],
                    syntax: ["boards", "board <board> [page]", "board read <board> <#>", "board thread <board> <#>",
                             "board search [<board>|all] <words> [by <author>]", "board subscribe <board>",
                             "note write <board> <subject> [= <text>]", "note reply <board> <#> [quote]", "note unread"], text: <<~TEXT
  Boards hold notes. 'boards' lists those you can read from where you are,
  with how many notes you haven't read. Some boards are everywhere; others
  belong to an area, a room, or a board standing in the world, which you
  read where it stands ('read board').
  Reading: 'board <board>' lists its notes (newest first, pinned ones on
  top), 'board read <board> <#>' reads one, 'board thread <board> <#>'
  reads it with its replies. 'note unread' (or 'note next') reads the next
  note you haven't. Notes keep their numbers for good: a deleted note
  leaves a gap. 'board archive <board>' shows archived notes; 'board
  search' finds notes by words, author, subject or date.
  Writing: 'note write <board> <subject>' opens the editor (see 'help
  writing'); add '= text' to post at once. 'note reply', 'note edit' and
  'note delete' work on a board and number; 'note forward' passes a note
  on; 'note report' tells the staff about one.
  Hearing: 'board subscribe <board>' tells you of new notes wherever you
  are; 'note prefs' sets what you hear and whether you get a summary at
  login. Someone writing @yourname tells you too.
  See also: help notes, help journal, help writing.
TEXT

help_topic :notes, summary: "Notes, drafts, bookmarks and letters.", category: :communication,
                   keywords: %w[note notes draft drafts letter letters mail bookmark forward report prefs anonymous],
                   syntax: ["note write <board> [anon] [type <type>] <subject>", "note drafts | continue [#] | publish <#> | drop <#>",
                            "note send <player> <subject> [= <text>]", "note letters [#]", "note bookmark <board> <#>",
                            "note prefs [login on|off] [live all|subscribed|none]"], text: <<~TEXT
  Everything you write is a draft until you finish it, saved as you go:
  if you are disconnected, 'note drafts' lists it and 'note continue'
  picks it up again ('note publish <#>' finishes it as it is, 'note drop'
  throws it away).
  On boards that allow it, 'anon' posts without your name (the staff can
  still see who wrote it). 'type <type>' marks a note as a kind (a bounty,
  a recruitment...) and 'field=value' fills its details.
  Letters: 'note send <player>[,<player>] <subject>' writes a letter only
  they (and you) can read; 'note letters' lists yours, 'note reply letters
  <#>' answers one.
  'note bookmark <board> <#> [label]' keeps a note at hand; 'note
  bookmarks' lists them.
TEXT

help_topic :journal, summary: "Your private journal.", category: :communication,
                     keywords: %w[journal diary backstory research quests folder entry],
                     syntax: ["journal [folder]", "journal write [folder] <title> [= <text>]", "journal read <#>",
                              "journal edit <#>", "journal search <words>", "journal folders"], text: <<~TEXT
  Your journal is yours alone: no other player can read it. Entries are
  kept in folders (journal, backstory, diary, research, quests, and your
  own: 'journal folder add <name>'). 'journal write diary A long day'
  opens the editor; 'journal read <#>', 'journal edit <#>', 'journal move
  <#> <folder>' and 'journal delete <#>' work on an entry; 'journal search'
  finds words in all of them.
TEXT

help_topic :writing, summary: "Books, letters, scrolls, signs and the editor.", category: :objects,
                     keywords: %w[read write sign seal unseal copy book letter scroll editor quill ink page],
                     syntax: ["read <item> [page]", "write <item> [page] [title <title>] [= <text>]", "sign <item>",
                              "seal <item>", "unseal <item>", "copy <item> to <blank item>"], text: <<~TEXT
  Some things can be written on: books, letters, scrolls, documents. 'read
  <item> [page]' reads one (signs and notice boards too); 'write <item>
  [page]' opens the editor on a page of something you carry; some need a
  quill in hand and ink to spend. 'sign' puts your name to it, 'seal'
  closes a letter until someone breaks the seal ('unseal' - it shows).
  'copy <item> to <blank>' copies what is written, where copying is
  allowed. Some writing can't be changed once made, and some can't be
  written on at all.
  The editor: type lines to add them. '.' finishes, '.q' quits (your draft
  stays), '.s' saves, '.p' previews, '.l' lists lines with numbers, '.i N
  text' inserts before line N, '.r N text' replaces it, '.d N' or '.d N-M'
  deletes, '.c' clears, '.t <subject>' changes the subject, '.h' for help.
  A line starting with '.' is typed as '..'.
TEXT
