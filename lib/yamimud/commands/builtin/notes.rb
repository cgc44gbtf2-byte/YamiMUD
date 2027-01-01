# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Notes and boards (docs/NOTES.md): boards, board, note, journal,
      # read, write, sign, seal, unseal, copy, and for staff notemod and
      # boardadmin. Names and extra aliases are config (notes.commands,
      # notes.aliases). Every check is the notes system's own: these
      # commands only parse and show.
      module NoteCommands
        module_function

        DEFAULTS = {
          "boards" => [], "board" => %w[bboard], "note" => %w[notes], "journal" => [], "read" => [], "write" => [],
          "sign" => [], "seal" => [], "unseal" => [], "copy" => [], "notemod" => [], "boardadmin" => []
        }.freeze

        BOARD_SUBS = {
          "[<board>] [page]" => "list a board (the boards here, without a name)",
          "read <board> <#>" => "read a note", "thread <board> <#>" => "a note with all its replies",
          "search [<board>|all] <words> [by <author>] [subject <words>] [since <date>] [before <date>]" => "find notes",
          "subscribe <board> | unsubscribe <board>" => "hear of new notes wherever you are",
          "archive <board> [page]" => "archived notes", "catchup <board>" => "mark everything read",
          "info <board>" => "about a board"
        }.freeze

        NOTE_SUBS = {
          "write <board> [anon] [type <type>] [field=value ...] <subject> [= <text>]" => "write a note (the editor, or at once with = text)",
          "reply <board> <#> [quote] [= <text>]" => "reply (quote: start from the note's words)",
          "edit <board> <#> [= <text>] | delete <board> <#> [reason]" => "change or remove your note",
          "forward <board> <#> to <board>|<player> [note]" => "pass a note on",
          "unread [board] | next" => "read the next unread note", "catchup <board>" => "mark a board read",
          "drafts | continue [#] | publish <#> | drop <#>" => "unfinished writing",
          "bookmark <board> <#> [label] | bookmarks | bookmark remove <#>" => "keep notes at hand",
          "send <player>[,<player>] <subject> [= <text>] | letters [#] | reply letters <#>" => "letters to players",
          "report <board> <#> <reason>" => "tell the staff about a note",
          "prefs [login on|off] [live all|subscribed|none] [mentions on|off]" => "notifications"
        }.freeze

        JOURNAL_SUBS = {
          "[folder]" => "your entries", "write [folder] <title> [= <text>]" => "a new entry",
          "read <#> | edit <#> [= <text>] | delete <#>" => "an entry", "move <#> <folder>" => "file it elsewhere",
          "search <words>" => "find entries", "folders | folder add <name> | folder remove <name>" => "folders"
        }.freeze

        def register(r, config = {})
          names = DEFAULTS.keys.to_h { |k| [k, (config.dig("commands", k) || k).to_s] }
          al = ->(k) { (DEFAULTS[k] + Array(config.dig("aliases", k))).map(&:to_s).uniq }
          r.register(names["boards"], aliases: al.("boards"), priority: 30, category: "communication", usage: names["boards"],
                                      help: "The bulletin boards you can read here, with their new notes.") { |ctx| boards(ctx) }
          # Another system's command of the same name (vehicles' "board <vehicle>")
          # keeps working: it gets what isn't about notes (docs/NOTES.md#commands).
          shared = r.find(names["board"])
          @shared_board = shared
          extra = shared ? " Anything else goes to '#{shared.usage}': #{shared.help}" : ""
          r.register(names["board"], aliases: al.("board"), priority: 30, category: shared ? shared.category : "communication",
                                     usage: "#{names['board']} [<board>|read|thread|search|subscribe|...]  ('help boards')",
                                     help: "Bulletin boards: #{BOARD_SUBS.map { |k, v| "#{names['board']} #{k} - #{v}" }.join('; ')}.#{extra}") { |ctx| board(ctx) }
          r.register(names["note"], aliases: al.("note"), priority: 30, category: "communication",
                                    usage: "#{names['note']} <write|reply|edit|unread|drafts|send|...>  ('help notes')",
                                    help: "Writing notes and letters: #{NOTE_SUBS.map { |k, v| "#{names['note']} #{k} - #{v}" }.join('; ')}.") { |ctx| note(ctx) }
          r.register(names["journal"], aliases: al.("journal"), priority: 30, category: "communication",
                                       usage: "#{names['journal']} [write|read|edit|delete|search|folders|...]",
                                       help: "Your private journal: #{JOURNAL_SUBS.map { |k, v| "#{names['journal']} #{k} - #{v}" }.join('; ')}.") { |ctx| journal(ctx) }
          r.register(names["read"], aliases: al.("read"), priority: 30, category: "objects", usage: "#{names['read']} <item> [page]",
                                    help: "Read a book, letter, scroll, sign or notice board.") { |ctx| read(ctx) }
          r.register(names["write"], aliases: al.("write"), priority: 30, category: "objects",
                                     usage: "#{names['write']} <item> [page] [title <title>] [= <text>]",
                                     help: "Write on something you hold (a page at a time).") { |ctx| write(ctx) }
          r.register(names["sign"], aliases: al.("sign"), priority: 30, category: "objects", usage: "#{names['sign']} <item>",
                                    help: "Sign a written item you hold.") { |ctx| doc_act(ctx, :sign_doc, "You sign") }
          r.register(names["seal"], aliases: al.("seal"), priority: 30, category: "objects", usage: "#{names['seal']} <item>",
                                    help: "Seal a letter or document you hold (it can't be read until the seal is broken).") { |ctx| doc_act(ctx, :seal_doc, "You seal") }
          r.register(names["unseal"], aliases: al.("unseal"), priority: 30, category: "objects", usage: "#{names['unseal']} <item>",
                                      help: "Open a sealed letter. Everyone can see that it was opened.") { |ctx| doc_act(ctx, :unseal_doc, "You break the seal on") }
          r.register(names["copy"], aliases: al.("copy"), priority: 30, category: "objects", usage: "#{names['copy']} <item> to <blank item>",
                                    help: "Copy what is written on one item onto a blank one.") { |ctx| copy(ctx) }
          r.register(names["notemod"], aliases: al.("notemod"), priority: 30, category: "staff", capability: "admin",
                                       usage: "#{names['notemod']} <reports|resolve|log|pin|lock|archive|delete|restore|author|read|journal> ...",
                                       help: "Moderate boards: reports, resolve <id> [outcome], log [n], pin|unpin|lock|unlock|archive|unarchive|delete|restore " \
                                             "<board> <#> [reason], author <board> <#>, read <board> <#>, journal <player> (every look is logged).") { |ctx| notemod(ctx) }
          r.register(names["boardadmin"], aliases: al.("boardadmin"), priority: 30, category: "staff", capability: "admin",
                                          usage: "#{names['boardadmin']} <list|info <board>|sweep|save|purge <board> confirm>",
                                          help: "Board administration (definitions are records: the Studio's Notes tab).") { |ctx| boardadmin(ctx) }
          @names = names
        end

        def cmd_name(k) = (@names || {})[k] || k

        def sys(ctx)
          s = ctx.engine.notes
          ctx.fail!("There are no boards in this world.") unless s.active?
          s
        end

        def guarded(ctx)
          yield
        rescue ValidationError => e
          ctx.fail!(e.message)
        end

        def show(ctx, text) = ctx.reply(ctx.engine.presentation.paged(ctx.session || ctx.actor, text))

        def num!(ctx, word)
          n = Integer(word.to_s.delete("#"), exception: false)
          ctx.fail!("Which note? (its number)") unless n&.positive?
          n
        end

        # "subject = body": [subject, body or nil]
        def split_body(text)
          i = text.index(" = ") || (text.start_with?("= ") ? 0 : nil)
          return [text.strip, nil] unless i

          [text[0, i].strip, text[(i + 3)..].to_s.gsub("\\n", "\n")]
        end

        # -- boards --------------------------------------------------------------------------------

        def boards(ctx)
          s = sys(ctx)
          show(ctx, s.view_boards(ctx.session || ctx.actor, ctx.actor))
        end

        def board_word(ctx, s, word, here: true)
          return s.letters_board if word.to_s.downcase == "letters"

          s.find_board(ctx.actor, word, here: here)
        end

        BOARD_WORDS = %w[list read thread search subscribe sub unsubscribe unsub archive archived catchup info].freeze

        def board(ctx)
          shared = @shared_board
          s = ctx.engine.notes
          return shared.call(ctx) if shared && (!s.active? || (!notes_board_line?(ctx, s) && vehicles_on?(ctx)))

          s = sys(ctx)
          me = ctx.actor
          w = ctx.argv
          sub = w.first.to_s.downcase
          guarded(ctx) do
            case sub
            when "", "list"
              w = w.drop(1) if sub == "list"
              return boards(ctx) if w.empty?

              b = board_word(ctx, s, w[0])
              return letters(ctx, s, w[1]) if b.equal?(s.letters_board)

              show(ctx, s.view_board(ctx.session || me, me, b, page: (w[1] || 1).to_i))
            when "read"
              b = board_word(ctx, s, w[1])
              return letters(ctx, s, w[2]) if b.equal?(s.letters_board)

              n = s.read_note(me, b, num!(ctx, w[2]))
              show(ctx, s.view_note(ctx.session || me, me, b, n))
            when "thread"
              b = board_word(ctx, s, w[1])
              show(ctx, s.view_thread(ctx.session || me, me, b, s.thread(me, b, num!(ctx, w[2]))))
            when "search" then search(ctx, s, w.drop(1))
            when "subscribe", "sub"
              b = board_word(ctx, s, w[1], here: false)
              s.subscribe(me, b, true)
              ctx.reply("You will hear of new notes on #{b.name}.")
            when "unsubscribe", "unsub"
              b = board_word(ctx, s, w[1], here: false)
              s.subscribe(me, b, false)
              ctx.reply("You will no longer hear of new notes on #{b.name}#{' (announcements still reach you)' if b['important']}.")
            when "archive", "archived"
              b = board_word(ctx, s, w[1])
              show(ctx, s.view_board(ctx.session || me, me, b, page: (w[2] || 1).to_i, archived: true))
            when "catchup"
              b = board_word(ctx, s, w[1])
              s.catch_up(me, b)
              ctx.reply("Everything on #{b.name} is marked read.")
            when "info"
              b = board_word(ctx, s, w[1], here: false)
              info(ctx, s, b)
            else
              b = board_word(ctx, s, w[0])
              return letters(ctx, s, w[1]) if b.equal?(s.letters_board)

              show(ctx, s.view_board(ctx.session || me, me, b, page: (w[1] || 1).to_i))
            end
          end
        end

        # Whether a "board ..." line is about notes: no words (with boards
        # here), a notes word, or a board the actor knows of.
        def notes_board_line?(ctx, s)
          w = ctx.argv.first.to_s.downcase
          return !s.boards_for(ctx.actor).empty? if w.empty?
          return true if BOARD_WORDS.include?(w) || w == "letters"

          YamiMUD.best_effort("notes: board word") { s.find_board(ctx.actor, w, here: false) } ? true : false
        rescue ValidationError
          false
        end

        def vehicles_on?(ctx) = ctx.engine.respond_to?(:vehicles) && ctx.engine.vehicles.enabled?

        def info(ctx, s, b)
          f = s.fmt_for(ctx.session || ctx.actor)
          me = ctx.actor
          perms = YamiMUD::Notes::PERMISSIONS.select { |pm| s.can?(me, b, pm, here: false) }
          rows = [["Board", "#{b.name} (#{b.id})"], ["Category", s.defs.category(b['category'])&.name || "-"],
                  ["Where", s.scope_word(b)], ["Kind", b["class"] == "ic" ? "in character" : "out of character"],
                  ["Notes", s.data(b.id).count.to_s], ["Anonymous", b["anonymous"]],
                  ["You may", perms.join(", ")], ["Subscribed", s.subscribed?(me, b) ? "yes" : "no"]]
          ctx.reply([f.header(b.name), f.wrap(s.shown(b["description"].to_s, b)), f.kv(rows)].join("\n"))
        end

        def parse_date(ctx, word)
          t = Time.strptime(word.to_s, "%Y-%m-%d").to_f
          t
        rescue ArgumentError
          ctx.fail!("Dates are written 2026-12-31.")
        end

        def search(ctx, s, words)
          me = ctx.actor
          b = nil
          if words.first && words.first.downcase != "all"
            b = YamiMUD.best_effort("notes: board") { board_word(ctx, s, words.first) } if words.size > 1
            words = words.drop(1) if b
          elsif words.first
            words = words.drop(1)
          end
          opts = { text: [] }
          key = :text
          words.each do |x|
            case x.downcase
            when "by" then key = :author
            when "subject" then key = :subject
            when "since" then key = :since
            when "before" then key = :before
            else (opts[key] ||= []) << x
            end
          end
          since = opts[:since] && parse_date(ctx, opts[:since].first)
          before = opts[:before] && parse_date(ctx, opts[:before].first)
          res = s.search(me, board: b.equal?(s.letters_board) ? nil : b, text: opts[:text].join(" "), author: Array(opts[:author]).join(" "),
                             subject: Array(opts[:subject]).join(" "), since: since, before: before)
          show(ctx, s.view_search(ctx.session || me, me, res))
        end

        def letters(ctx, s, num)
          me = ctx.actor
          return show(ctx, s.view_letters(ctx.session || me, me)) if num.nil?

          n = s.read_letter(me, num!(ctx, num))
          show(ctx, s.view_note(ctx.session || me, me, s.letters_board, n))
        end

        # -- notes ---------------------------------------------------------------------------------

        def note(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.argv
          sub = w.first.to_s.downcase
          rest = ctx.rest(1)
          guarded(ctx) do
            case sub
            when "", "help" then ctx.reply("#{cmd_name('note')}: #{NOTE_SUBS.map { |k, v| "#{k} - #{v}" }.join('; ')}.")
            when "write", "post" then write_note(ctx, s, rest)
            when "reply" then reply(ctx, s, rest)
            when "edit" then edit_note(ctx, s, rest)
            when "delete", "remove"
              b = board_word(ctx, s, w[1])
              n = s.delete(me, b, num!(ctx, w[2]), why: w.drop(3).join(" ").then { |x| x.empty? ? nil : x })
              ctx.reply("Note ##{n.num} on #{b.name} is deleted.")
            when "forward", "fwd" then forward(ctx, s, w.drop(1))
            when "unread", "next", "new"
              b = w[1] && board_word(ctx, s, w[1])
              found = s.next_unread(me, b)
              letter = s.letters_for(me).find { |n| n.author_id != me.id && !s.person(me).read?(YamiMUD::Notes::Store::LETTERS, n.num) } if found.nil? && b.nil?
              if found
                bb, n = found
                s.mark_read(me, bb.id, n)
                show(ctx, s.view_note(ctx.session || me, me, bb, n))
              elsif letter
                show(ctx, s.view_note(ctx.session || me, me, s.letters_board, s.read_letter(me, letter.num)))
              else
                ctx.reply("You have read everything#{b ? " on #{b.name}" : ''}.")
              end
            when "catchup"
              b = board_word(ctx, s, w[1])
              s.catch_up(me, b)
              ctx.reply("Everything on #{b.name} is marked read.")
            when "drafts" then drafts(ctx, s)
            when "continue", "resume"
              d = w[1] ? s.draft!(me, num!(ctx, w[1])) : s.drafts(me).max_by { |x| x["saved"].to_f }
              ctx.fail!("You have no drafts.") unless d
              s.open_editor(me, d)
            when "publish", "finish"
              d = s.draft!(me, num!(ctx, w[1]))
              ctx.reply(s.finish_draft(me, d, Array(d["lines"]).join("\n"), d["subject"]))
            when "drop", "discard"
              s.drop_draft(me, num!(ctx, w[1]))
              ctx.reply("Draft #{w[1]} thrown away.")
            when "bookmark", "mark"
              if w[1].to_s.downcase == "remove"
                s.unbookmark(me, num!(ctx, w[2]))
                ctx.reply("Bookmark removed.")
              elsif w[1].nil? || w[1].downcase == "list"
                bookmarks(ctx, s)
              else
                b = board_word(ctx, s, w[1], here: false)
                n = s.bookmark(me, b, num!(ctx, w[2]), w.drop(3).join(" "))
                ctx.reply("Bookmarked: #{b.name} ##{n.num}.")
              end
            when "bookmarks" then bookmarks(ctx, s)
            when "send", "letter", "mail" then send_letter(ctx, s, rest)
            when "letters", "inbox" then letters(ctx, s, w[1])
            when "report"
              b = board_word(ctx, s, w[1])
              s.report(me, b, num!(ctx, w[2]), w.drop(3).join(" "))
              ctx.reply("Thank you: the staff will look at it.")
            when "prefs", "notify" then prefs(ctx, s, w.drop(1))
            when "search" then search(ctx, s, w.drop(1))
            when "read"
              b = board_word(ctx, s, w[1])
              return letters(ctx, s, w[2]) if b.equal?(s.letters_board)

              show(ctx, s.view_note(ctx.session || me, me, b, s.read_note(me, b, num!(ctx, w[2]))))
            else ctx.fail!("#{cmd_name('note')} what? ('help #{cmd_name('note')}')")
            end
          end
        end

        def write_note(ctx, s, rest)
          me = ctx.actor
          words = rest.split(/\s+/)
          ctx.fail!("Usage: #{cmd_name('note')} write <board> <subject> [= <text>]") if words.size < 2
          b = board_word(ctx, s, words.shift)
          return send_letter(ctx, s, words.join(" ")) if b.equal?(s.letters_board)

          anon = false
          type = nil
          fields = {}
          loop do
            wd = words.first.to_s
            if wd.casecmp?("anon") || wd.casecmp?("anonymous")
              anon = true
            elsif wd.casecmp?("type") && words[1]
              words.shift
              type = words.first.downcase
            elsif (m = wd.match(/\A([a-z_]+)=(\S+)\z/))
              fields[m[1]] = m[2].tr("_", " ")
            else
              break
            end
            words.shift
          end
          subject, body = split_body(words.join(" "))
          ctx.fail!("What is it about? (a subject)") if subject.empty?
          s.check!(me, b, "write")
          if body
            n = s.post(me, b, subject: subject, body: body, anonymous: anon, type: type, fields: fields.empty? ? nil : fields)
            return ctx.reply("Posted on #{b.name} as ##{n.num}.")
          end
          s.clean_subject(subject, b)
          d = s.new_draft(me, "note", { board: b.id, subject: subject, anon: anon || nil, type: type, fields: fields.empty? ? nil : fields })
          s.open_editor(me, d)
        end

        def reply(ctx, s, rest)
          me = ctx.actor
          words = rest.split(/\s+/)
          b = board_word(ctx, s, words.shift)
          num = num!(ctx, words.shift)
          quote = false
          if words.first.to_s.casecmp?("quote")
            quote = true
            words.shift
          end
          _, body = split_body("x #{words.join(' ')}")
          if b.equal?(s.letters_board)
            orig = s.read_letter(me, num)
            subject = "Re: #{orig.subject.sub(/\ARe: /i, '')}"
            to = ([orig.author] + Array(orig.to_names)).uniq.reject { |n| n.casecmp?(me.name) }
            to = [orig.author] if to.empty?
            if body
              s.send_letter(me, to, subject: subject, body: body, parent: num)
              return ctx.reply("Your answer is sent.")
            end
            lines = quote ? s.quote_of(orig).split("\n") + [""] : []
            return s.open_editor(me, s.new_draft(me, "letter", { to: to, subject: subject, parent: num }, lines))
          end
          par = s.read_note(me, b, num)
          s.check!(me, b, "reply", note: par)
          if body
            n = s.post(me, b, subject: nil, body: body, parent: num, quote: quote ? s.quote_of(par) : nil)
            return ctx.reply("Your reply is ##{n.num} on #{b.name}.")
          end
          lines = quote ? s.quote_of(par).split("\n") + [""] : []
          d = s.new_draft(me, "reply", { board: b.id, parent: num, subject: "Re: #{s.subject_of(b, par).sub(/\ARe: /i, '')}" }, lines)
          s.open_editor(me, d)
        end

        def edit_note(ctx, s, rest)
          me = ctx.actor
          words = rest.split(/\s+/)
          b = board_word(ctx, s, words.shift)
          num = num!(ctx, words.shift)
          n = s.note!(b, num)
          s.check!(me, b, "edit", note: n)
          _, body = split_body("x #{words.join(' ')}")
          if body
            s.edit(me, b, num, body: body)
            return ctx.reply("Note ##{num} is changed.")
          end
          s.open_editor(me, s.new_draft(me, "edit", { board: b.id, num: num, subject: n.subject }, n.body.split("\n")))
        end

        def forward(ctx, s, words)
          me = ctx.actor
          b = board_word(ctx, s, words[0])
          num = num!(ctx, words[1])
          ctx.fail!("Usage: #{cmd_name('note')} forward <board> <#> to <board>|<player> [note]") unless words[2].to_s.casecmp?("to") && words[3]
          target = words[3]
          extra = words.drop(4).join(" ")
          tb = YamiMUD.best_effort("notes: target") { s.find_board(me, target) }
          if tb
            n = s.forward(me, b, num, to_board: tb, note_text: extra)
            ctx.reply("Forwarded to #{tb.name} as ##{n.num}.")
          else
            s.forward(me, b, num, to: target, note_text: extra)
            ctx.reply("Forwarded to #{target.capitalize}.")
          end
        end

        def send_letter(ctx, s, rest)
          me = ctx.actor
          to, text = rest.split(/\s+/, 2)
          ctx.fail!("Usage: #{cmd_name('note')} send <player>[,<player>] <subject> [= <text>]") if to.to_s.empty? || text.to_s.empty?
          subject, body = split_body(text)
          names = to.split(",")
          if body
            n = s.send_letter(me, names, subject: subject, body: body)
            return ctx.reply("Your letter to #{n.to_names.join(', ')} is sent.")
          end
          s.resolve_players(names)
          s.clean_subject(subject)
          s.open_editor(me, s.new_draft(me, "letter", { to: names, subject: subject }))
        end

        def drafts(ctx, s)
          list = s.drafts(ctx.actor)
          return ctx.reply("You have no drafts.") if list.empty?

          f = s.fmt_for(ctx.session || ctx.actor)
          rows = list.map do |d|
            what = case d["kind"]
                   when "note" then "note on #{d['board']}"
                   when "reply" then "reply to #{d['board']} ##{d['parent']}"
                   when "edit" then "edit of #{d['board']} ##{d['num']}"
                   when "letter" then "letter to #{Array(d['to']).join(', ')}"
                   when "journal" then d["entry"] ? "journal entry #{d['entry']}" : "journal entry"
                   when "page" then "page #{d['page']}"
                   end
            [d["n"].to_s, what, f.truncate(s.shown(d["subject"].to_s), 30), "#{Array(d['lines']).size} lines", s.when_text(d["saved"])]
          end
          ctx.reply([f.header("Drafts"), f.table(rows, headers: %w[# What Subject Length Saved]),
                     f.hint("'#{cmd_name('note')} continue <#>' to go on, 'publish <#>' to finish as it is, 'drop <#>' to throw away.")].join("\n"))
        end

        def bookmarks(ctx, s)
          me = ctx.actor
          list = s.bookmarks(me)
          return ctx.reply("You have no bookmarks.") if list.empty?

          f = s.fmt_for(ctx.session || me)
          rows = list.each_with_index.map do |(bm, b, n), i|
            [(i + 1).to_s, b ? b.name : "(gone)", n ? "##{n.num} #{f.truncate(s.shown(s.subject_of(b, n), b), 36)}" : "-", bm["label"].to_s]
          end
          ctx.reply([f.header("Bookmarks"), f.table(rows, headers: %w[# Board Note Label])].join("\n"))
        end

        def prefs(ctx, s, words)
          me = ctx.actor
          pr = s.person(me)
          words.each_slice(2) do |k, v|
            case k.to_s.downcase
            when "login" then pr.prefs["login"] = on_off!(ctx, v)
            when "mentions" then pr.prefs["mentions"] = on_off!(ctx, v)
            when "live"
              ctx.fail!("live: all, subscribed or none") unless YamiMUD::Notes::Notify::LIVE.include?(v.to_s.downcase)
              pr.prefs["live"] = v.downcase
            else ctx.fail!("Preferences: login on|off, live all|subscribed|none, mentions on|off.")
            end
          end
          s.dirty_person!(pr) unless words.empty?
          ctx.reply("Notifications: at login #{pr.prefs['login'] || 'on'}, new notes #{pr.prefs['live'] || 'subscribed'}, " \
                    "mentions #{pr.prefs['mentions'] || 'on'}.")
        end

        def on_off!(ctx, v)
          ctx.fail!("on or off") unless %w[on off].include?(v.to_s.downcase)
          v.downcase
        end

        # -- journal ------------------------------------------------------------------------------

        def journal(ctx)
          s = sys(ctx)
          me = ctx.actor
          w = ctx.argv
          sub = w.first.to_s.downcase
          guarded(ctx) do
            case sub
            when "", "list" then show(ctx, s.view_journal(ctx.session || me, me, s.journal_entries(me)))
            when "write", "new", "add"
              words = w.drop(1)
              folder = nil
              if words.size > 1 && (fid = YamiMUD.best_effort("notes: folder") { s.folder_id(me, words.first) })
                folder = fid
                words = words.drop(1)
              end
              title, body = split_body(words.join(" "))
              ctx.fail!("Give it a title.") if title.empty?
              if body
                e = s.journal_write(me, title: title, body: body, folder: folder)
                return ctx.reply("Saved as journal entry #{e['n']}.")
              end
              s.clean_subject(title)
              s.open_editor(me, s.new_draft(me, "journal", { folder: folder || s.default_folder, subject: title }))
            when "read", "show"
              e = s.journal_entry(me, num!(ctx, w[1]))
              show(ctx, s.view_entry(ctx.session || me, e, s.folders_for(me).find { |id, _, _, _| id == e["folder"] }&.[](1)))
            when "edit"
              e = s.journal_entry(me, num!(ctx, w[1]))
              _, body = split_body("x #{w.drop(2).join(' ')}")
              if body
                s.journal_edit(me, e["n"], body: body)
                return ctx.reply("Journal entry #{e['n']} is saved.")
              end
              s.open_editor(me, s.new_draft(me, "journal", { entry: e["n"], folder: e["folder"], subject: e["title"] }, e["body"].split("\n")))
            when "delete", "remove"
              s.journal_delete(me, num!(ctx, w[1]))
              ctx.reply("Journal entry #{w[1]} is gone.")
            when "move"
              e = s.journal_entry(me, num!(ctx, w[1]))
              s.journal_edit(me, e["n"], folder: s.folder_id(me, w.drop(2).join(" ")))
              ctx.reply("Moved.")
            when "search", "find" then show(ctx, s.view_journal(ctx.session || me, me, s.journal_search(me, w.drop(1).join(" "))))
            when "folders"
              f = s.fmt_for(ctx.session || me)
              rows = s.folders_for(me).map { |id, name, desc, own| [name, s.journal_entries(me, folder: id).size.to_s, own ? "yours" : desc.to_s] }
              ctx.reply([f.header("Journal folders"), f.table(rows, headers: %w[Folder Entries About])].join("\n"))
            when "folder"
              case w[1].to_s.downcase
              when "add", "new" then ctx.reply("Folder #{s.add_folder(me, w.drop(2).join(' '))} added.")
              when "remove", "delete"
                s.remove_folder(me, w.drop(2).join(" "))
                ctx.reply("Folder removed.")
              else ctx.fail!("#{cmd_name('journal')} folder add|remove <name>")
              end
            else
              fid = s.folder_id(me, w.join(" "))
              show(ctx, s.view_journal(ctx.session || me, me, s.journal_entries(me, folder: fid), folder: fid))
            end
          end
        end

        # -- written items ------------------------------------------------------------------------------

        # What you carry first, then what is in the room (your own book
        # before the blank ones on the shelf).
        def near(ctx, word, carried: false)
          found = Targeting.find(ctx.actor.contents, word)
          return found if found || carried

          ctx.room && Targeting.find(ctx.room.contents.reject { |e| e.equal?(ctx.actor) }, word)
        end

        def item!(ctx, word, carried: false)
          ctx.fail!("Which one?") if word.to_s.strip.empty?
          it = near(ctx, word, carried: carried)
          ctx.fail!("You don't #{carried ? 'have' : 'see'} that.") unless it
          it
        end

        def read(ctx)
          s = sys(ctx)
          me = ctx.actor
          ctx.require_args!
          words = ctx.argv
          page = words.size > 1 && Integer(words.last, exception: false) ? words.pop.to_i : nil
          guarded(ctx) do
            it = near(ctx, words.join(" "))
            # a physical board
            if it && (b = s.defs.all(:board).values.find { |x| x["scope"] == "object" && Array(x["objects"]).include?(it.respond_to?(:proto_id) && it.proto_id) })
              return show(ctx, s.view_board(ctx.session || me, me, s.find_board(me, b.id), page: page || 1))
            end
            ctx.fail!("You don't see that.") unless it
            title, pages, sigs, seal = s.read_doc(me, it)
            ctx.fail!("#{it.name.capitalize} has #{pages.size} page#{'s' if pages.size != 1}.") if page && !page.between?(1, pages.size)
            show(ctx, s.view_doc(ctx.session || me, it, title, pages, sigs, seal, page))
          end
        end

        def write(ctx)
          s = sys(ctx)
          me = ctx.actor
          ctx.require_args!
          head, body = split_body(ctx.args)
          words = head.split(/\s+/)
          title = nil
          if (i = words.index { |x| x.casecmp?("title") })
            title = words[(i + 1)..].join(" ")
            words = words[0...i]
          end
          page = words.size > 1 && Integer(words.last, exception: false) ? words.pop.to_i : 1
          guarded(ctx) do
            it = item!(ctx, words.join(" "), carried: true)
            s.check_writing!(me, it, page)
            if body
              s.write_doc(me, it, page, body, title: title)
              return ctx.reply("You write on #{it.name}.")
            end
            d = s.new_draft(me, "page", { item: it.id, page: page, subject: title }, s.pages_of(it)[page - 1].to_s.split("\n"))
            s.open_editor(me, d)
          end
        end

        def doc_act(ctx, meth, verb)
          s = sys(ctx)
          ctx.require_args!
          guarded(ctx) do
            it = item!(ctx, ctx.args, carried: meth != :sign_doc)
            s.public_send(meth, ctx.actor, it)
            ctx.reply("#{verb} #{it.name}.")
          end
        end

        def copy(ctx)
          s = sys(ctx)
          a, b = ctx.args.split(/\s+to\s+/i, 2)
          ctx.fail!("Usage: copy <item> to <blank item>") if a.to_s.strip.empty? || b.to_s.strip.empty?
          guarded(ctx) do
            from = item!(ctx, a)
            to = item!(ctx, b, carried: true)
            s.copy_doc(ctx.actor, from, to)
            ctx.reply("You copy #{from.name} onto #{to.name}.")
          end
        end

        # -- staff --------------------------------------------------------------------------------------

        def notemod(ctx)
          s = sys(ctx)
          me = ctx.actor
          ctx.fail!("Only staff moderate boards.") unless s.staff?(me)
          w = ctx.argv
          sub = w.first.to_s.downcase
          guarded(ctx) do
            case sub
            when "", "reports"
              f = s.fmt_for(ctx.session || me)
              rows = s.reports.map { |r| [r["id"].to_s, "#{r['board']} ##{r['num']}", r["by"], f.truncate(r["why"], 40), s.when_text(r["t"])] }
              ctx.reply(rows.empty? ? "No open reports." : [f.header("Reports"), f.table(rows, headers: %w[# Note By Why When])].join("\n"))
            when "resolve"
              s.resolve_report(me, num!(ctx, w[1]), w.drop(2).join(" "))
              ctx.reply("Report #{w[1]} resolved.")
            when "log"
              f = s.fmt_for(ctx.session || me)
              rows = s.moderation_log((w[1] || 30).to_i).map do |e|
                [s.when_text(e["t"]), e["by"], e["action"], [e["board"], e["num"] && "##{e['num']}", e["character"]].compact.join(" "), e["why"].to_s]
              end
              ctx.reply(rows.empty? ? "Nothing logged." : [f.header("Moderation log"), f.table(rows, headers: %w[When By Action What Why])].join("\n"))
            when "pin", "unpin", "lock", "unlock", "archive", "unarchive"
              b = s.board_def!(w[1])
              what = { "pin" => "pinned", "lock" => "locked", "archive" => "archived" }[sub.delete_prefix("un")]
              n = s.set_flag(me, b, num!(ctx, w[2]), what, !sub.start_with?("un"))
              past = { "pin" => "pinned", "unpin" => "unpinned", "lock" => "locked", "unlock" => "unlocked", "archive" => "archived",
                       "unarchive" => "brought back from the archive" }[sub]
              ctx.reply("Note ##{n.num} on #{b.name}: #{past}.")
            when "delete"
              b = s.board_def!(w[1])
              n = s.delete(me, b, num!(ctx, w[2]), why: w.drop(3).join(" ").then { |x| x.empty? ? nil : x })
              ctx.reply("Note ##{n.num} on #{b.name} is deleted.")
            when "restore"
              b = s.board_def!(w[1])
              n = s.restore(me, b, num!(ctx, w[2]))
              ctx.reply("Note ##{n.num} on #{b.name} is back.")
            when "author"
              b = s.board_def!(w[1])
              n = s.data(b.id)[num!(ctx, w[2])] or ctx.fail!("There is no such note.")
              s.check!(me, b, "moderate", here: false)
              s.log_moderation(me, "author", board: b.id, num: n.num)
              ctx.reply("Note ##{n.num} on #{b.name} was written by #{n.author} (account #{n.account || '-'}).")
            when "read"
              b = s.board_def!(w[1])
              n = s.data(b.id)[num!(ctx, w[2])] or ctx.fail!("There is no such note.")
              s.check!(me, b, "moderate", here: false)
              s.log_moderation(me, "read", board: b.id, num: n.num) if b["scope"] == "private" || n.deleted?
              show(ctx, s.view_note(ctx.session || me, me, b, n, staff: true))
            when "journal"
              ctx.fail!("Whose?") unless w[1]
              id = s.resolve_players([w[1]]).first&.first
              list = s.journal_for_staff(me, id)
              show(ctx, s.view_journal(ctx.session || me, me, list))
            else ctx.fail!("notemod reports|resolve|log|pin|unpin|lock|unlock|archive|unarchive|delete|restore|author|read|journal")
            end
          end
        end

        def boardadmin(ctx)
          s = sys(ctx)
          me = ctx.actor
          ctx.fail!("Only staff administer boards.") unless s.staff?(me)
          w = ctx.argv
          f = s.fmt_for(ctx.session || me)
          guarded(ctx) do
            case w.first.to_s.downcase
            when "", "list"
              rows = s.defs.all(:board).values.map do |b|
                d = s.data(b.id)
                [b.id, b.name, b["scope"], b["class"], d.count.to_s, d.count("archived").to_s, d.count("deleted").to_s, s.capacity_of(b).to_s]
              end
              ctx.reply([f.header("Boards"), f.table(rows, headers: %w[Id Name Scope Kind Notes Archived Deleted Capacity])].join("\n"))
            when "info"
              b = s.board_def!(w[1])
              ctx.reply([f.header(b.name, b.id), f.kv(b.data.map { |k, v| [k, v.is_a?(Hash) || v.is_a?(Array) ? JSON.generate(v) : v.to_s] })].join("\n"))
            when "sweep"
              s.sweep
              ctx.reply("Retention and expiry applied.")
            when "save"
              s.flush(force: true)
              ctx.reply("Saved.")
            when "purge"
              b = s.board_def!(w[1])
              ctx.fail!("This removes every note on #{b.name} for good: 'boardadmin purge #{b.id} confirm'.") unless w[2] == "confirm"
              d = s.data(b.id)
              n = d.size
              d.notes.values.each { |x| d.remove(x) } # (nothing of the board is left to redact)
              d.gone.clear
              s.dirty_board!(d)
              s.log_moderation(me, "purge", board: b.id, why: "#{n} notes")
              ctx.reply("#{b.name}: #{n} notes removed.")
            else ctx.fail!("boardadmin list|info <board>|sweep|save|purge <board> confirm")
            end
          end
        end
      end
    end
  end
end
