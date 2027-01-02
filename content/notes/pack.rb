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
                    commands: [["boards", "those you can read here, with how many are unread"], ["board <board> [page]", "its notes, newest first"],
                               ["board read <board> <#>", "read one ('board thread' with its replies)"], ["note unread", "the next note you haven't read"],
                               ["board search [<board> | all] <words> [by <author>]", "find notes"], ["note write <board> <subject> [= <text>]", "post one"],
                               ["note reply <board> <#> [quote]", "answer one"], ["board subscribe <board>", "hear of new notes anywhere"],
                               ["note prefs", "what you hear, and a summary at login"]],
                    examples: [["board read news 12", "note 12 on the news board"], ["note write general Lost dog = Brown, answers to Rex", "post at once"],
                               ["board search all bounty by Aria", "Aria's bounties"]],
                    text: <<~TEXT
  Some boards are everywhere; others belong to an area, a room or a board
  standing in the world ('read board' where it stands). Notes keep their
  numbers for good: a deleted note leaves a gap. 'board archive <board>'
  shows archived notes. Someone writing @yourname tells you too.
  See also: help notes, help journal, help writing.
TEXT

help_topic :notes, summary: "Notes, drafts, bookmarks and letters.", category: :communication,
                   keywords: %w[note notes draft drafts letter letters mail bookmark forward report prefs anonymous],
                   commands: [["note drafts", "what you were writing"], ["note continue [#]", "pick a draft up again"],
                              ["note publish <#>", "finish it as it is ('note drop <#>' throws it away)"],
                              ["note send <player> <subject> [= <text>]", "a letter only they can read"], ["note letters [#]", "your letters"],
                              ["note bookmark <board> <#> [label]", "keep a note at hand ('note bookmarks' lists them)"],
                              ["note write <board> anon <subject>", "post without your name, where allowed"]],
                   examples: [["note send Aria Meeting = Noon, at the well", "a letter to Aria"], ["note continue", "after a disconnect"]],
                   text: <<~TEXT
  Everything you write is a draft until you finish it, saved as you go.
  The staff can still see who wrote an anonymous note. 'type <type>' marks
  a note as a kind (a bounty, a recruitment...) and 'field=value' fills its
  details.
TEXT

help_topic :journal, summary: "Your private journal.", category: :communication,
                     keywords: %w[journal diary backstory research quests folder entry],
                     commands: [["journal [folder]", "your entries"], ["journal write [folder] <title> [= <text>]", "a new entry"],
                                ["journal read | edit | delete <#>", "one entry"], ["journal move <#> <folder>", "file it elsewhere"],
                                ["journal search <words>", "in all of them"], ["journal folder add <name>", "a folder of your own"]],
                     examples: [["journal write diary A long day", "opens the editor"], ["journal search dragon", "every mention"]],
                     text: <<~TEXT
  Your journal is yours alone: no other player can read it. Folders:
  journal, backstory, diary, research, quests, and your own.
TEXT

help_topic :writing, summary: "Books, letters, scrolls, signs and the editor.", category: :objects,
                     keywords: %w[read write sign seal unseal copy book letter scroll editor quill ink page],
                     commands: [["read <item> [page]", "read it (signs and notice boards too)"], ["write <item> [page]", "open the editor on it"],
                                ["sign <item>", "put your name to it"], ["seal <item>", "close a letter ('unseal' breaks it, and it shows)"],
                                ["copy <item> to <blank item>", "copy what is written, where allowed"]],
                     examples: [["write letter", "the editor opens"], ["seal letter", "before you send it"]],
                     text: <<~TEXT
  Some things need a quill in hand and ink to spend; some writing can't be
  changed once made, and some things can't be written on at all.

  In the editor, type lines to add them:

    .         finish
    .q        quit (your draft stays)
    .s        save
    .p        preview
    .l        list lines with numbers
    .i N txt  insert before line N
    .r N txt  replace line N
    .d N      delete line N (or N-M)
    .c        clear
    .t subj   change the subject
    .h        help

  A line starting with '.' is typed as '..'.
TEXT

help_details :topic,
             journal: "Use it for what your character would write down: people met, clues, plans, prices. Entries can be searched, and pages can be sealed or given to others only as real letters."
