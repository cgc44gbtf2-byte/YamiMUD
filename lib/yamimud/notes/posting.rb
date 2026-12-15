# frozen_string_literal: true

require "digest"

module YamiMUD
  module Notes
    # Writing on boards (mixed into Notes::System): posting, replying,
    # editing, deleting, forwarding, letters; pinning, locking, archiving
    # and reports; the limits (lengths, cooldowns, rates, duplicates,
    # capacity) and the sweep that applies retention and expiry.
    #
    # Text is kept as written (cleaned: valid UTF-8, no control characters,
    # no forged person references, bounded); it is escaped when shown, so
    # colour codes show as typed unless the board and the policy allow
    # colours, and links and protocol sequences never pass.
    module Posting
      MENTION = /(?<![\w@])@([A-Za-z][A-Za-z'-]{1,30})/

      # -- text -----------------------------------------------------------------------------------

      def clean_subject(text, board = nil)
        max = (board && board["max_subject"]) || policy("max_subject")
        s = ANSI.clean_input(text.to_s.tr("\r\n\t", "   ")).squeeze(" ").strip
        raise ValidationError, "A note needs a subject." if s.empty?
        raise ValidationError, "That subject is too long (at most #{max} characters)." if s.length > max

        s
      end

      def clean_body(text, board = nil, max: nil)
        max ||= (board && board["max_length"]) || policy("max_length")
        lines = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub("?").gsub(/\r\n?/, "\n").split("\n", -1)
        lines = lines.map { |l| ANSI.clean_input(l.tr("\t", "  ")) }
        lines.shift while lines.first&.strip&.empty?
        lines.pop while lines.last&.strip&.empty?
        body = lines.join("\n").gsub(/\n{3,}/, "\n\n")
        raise ValidationError, "There is nothing written." if body.strip.empty?
        raise ValidationError, "That is too long (at most #{max} characters)." if body.length > max
        raise ValidationError, "That is too many lines (at most #{policy('max_lines')})." if lines.size > policy("max_lines")

        body
      end

      # How stored text is shown: as written, colour codes only where they
      # are allowed, never links or protocol sequences.
      def shown(text, board = nil)
        colors = policy("colors") && (board.nil? || board["colors"])
        colors ? ANSI.escape_links(text.to_s) : ANSI.escape(text.to_s)
      end

      def run_filters(text, author, board)
        @defs.hooks[:filters].each do |id, hook|
          v = guarded("notes filter #{id}") { hook.call(text, author, board, @engine.api) }
          raise ValidationError, v if v.is_a?(String) && !v.empty?
        end
      end

      # -- limits ---------------------------------------------------------------------------------

      def limit_key(c) = c.respond_to?(:account_name) && c.account_name.to_s != "" ? "a:#{c.account_name.to_s.downcase}" : "c:#{c.id}"

      def check_limits!(c, board, body)
        return if staff?(c)

        key = limit_key(c)
        t = now
        list = (@recent[key] ||= [])
        list.reject! { |x| x[0] < t - 3600 }
        cd = board["cooldown"] || policy("cooldown")
        if cd.to_f.positive? && (last = list.reverse.find { |x| x[1] == board.id }) && t - last[0] < cd
          raise ValidationError, "Wait a little before writing on #{board.name} again (#{(cd - (t - last[0])).ceil}s)."
        end
        brate = board["rate"]
        if brate && brate.positive? && list.count { |x| x[1] == board.id } >= brate
          raise ValidationError, "You have written enough on #{board.name} for now."
        end
        prate = policy("rate").to_i
        raise ValidationError, "You have written enough notes for now; try again later." if prate.positive? && list.size >= prate

        dup = policy("duplicate_seconds").to_f
        digest = Digest::SHA256.hexdigest(body.strip.downcase.squeeze(" \n"))[0, 16]
        if dup.positive? && list.any? { |x| x[2] == digest && t - x[0] < dup }
          raise ValidationError, "You have just written that."
        end
        nil
      end

      def note_written!(c, board, body)
        (@recent[limit_key(c)] ||= []) << [now, board.id, Digest::SHA256.hexdigest(body.strip.downcase.squeeze(" \n"))[0, 16]]
      end

      def capacity_of(board) = board["capacity"] || policy("capacity")

      # Room for one more: expired and archived notes go first; a board
      # full of live notes refuses until moderators make room.
      def make_room!(board, d)
        cap = capacity_of(board)
        live = d.notes.values.reject(&:deleted?)
        return if live.size < cap

        victims = live.reject(&:pinned).select(&:archived?).sort_by(&:num)
        victims.first(live.size - cap + 1).each do |n|
          retire!(d, n)
          @stats[:pruned] += 1
        end
        raise ValidationError, "#{board.name} is full." if d.notes.values.count { |n| !n.deleted? } >= cap
      end

      # -- posting ---------------------------------------------------------------------------------

      # A note on a board (a reply when `parent` is a note number there).
      def post(c, board_id, subject:, body:, parent: nil, anonymous: false, type: nil, fields: nil, quote: nil, system: false)
        active!
        board = board_def!(board_id)
        d = data(board.id)
        par = nil
        if parent
          par = d[parent]
          raise ValidationError, "There is no note #{parent} on #{board.name}." unless par && (par.published? || par.archived?) && !par.deleted?
          raise ValidationError, "Note #{par.num} is locked." if par.locked && !(c && can?(c, board, "moderate"))
          raise ValidationError, "#{board.name} doesn't take replies." if board["threads"] == false
        end
        unless system
          check!(c, board, par ? "reply" : "write", note: par)
          raise ValidationError, "You can't write on #{board.name} in character just now." if board["class"] == "ic" && c.flag?("ooc") && !staff?(c)
        end
        subject = clean_subject(subject || (par && "Re: #{subject_of(board, par).sub(/\ARe: /i, '')}"), board)
        body = clean_body(quote ? "#{quote}\n\n#{body}" : body, board)
        run_filters("#{subject}\n#{body}", c, board) unless system
        check_limits!(c, board, body) unless system
        anon = anonymous_for(board, anonymous)
        tdef = type && (@defs.type(type) or raise ValidationError, "There is no note type #{type}.")
        if tdef && !Array(board["types"]).empty? && !board["types"].include?(tdef.id)
          raise ValidationError, "#{board.name} doesn't take #{tdef.name} notes."
        end
        fields = clean_fields(tdef, fields)
        make_room!(board, d)
        n = Note.new(num: d.next_num, board: board.id, subject: subject, body: body, created: now.round(1),
                     author_id: c&.id, author: c ? c.name : "System", account: c.respond_to?(:account_name) ? c.account_name : nil,
                     anonymous: anon || nil, parent: par&.num, root: par ? (par.root || par.num) : nil, status: "published",
                     type: tdef&.id, fields: fields, class: board["class"])
        n.expires = (now + (tdef["expires_days"] * 86_400)).round if tdef && tdef["expires_days"].to_f.positive?
        n.mentions = mentions_in(body)
        d.add(n)
        dirty_board!(d)
        @stats[:posted] += 1
        note_written!(c, board, body) if c && !system
        if c
          pr = person(c)
          pr.mark_read(board.id, n.num, d.notes.keys.sort)
          dirty_person!(pr)
        end
        if par
          publish(:note_replied, note: n, board: board.id, author: c, parent: par.num)
        else
          publish(:note_posted, note: n, board: board.id, author: c, parent: nil)
        end
        type_hook(tdef, "posted", n, board)
        notify_new(n, board, c)
        n
      end

      def anonymous_for(board, asked)
        case board["anonymous"]
        when "always" then true
        when "allowed" then asked ? true : nil
        else
          raise ValidationError, "#{board.name} doesn't take anonymous notes." if asked

          nil
        end
      end

      def clean_fields(tdef, fields)
        return nil if fields.nil? || fields.empty?
        raise ValidationError, "Only typed notes carry fields." unless tdef

        allowed = Array(tdef["fields"])
        out = {}
        fields.each do |k, v|
          k = k.to_s.downcase
          raise ValidationError, "#{tdef.name} notes have no field #{k} (#{allowed.join(', ')})." unless allowed.include?(k)

          out[k] = ANSI.clean_input(v.to_s.tr("\r\n", "  "))[0, 200]
        end
        out
      end

      def mentions_in(body)
        return nil unless policy("mentions")

        names = body.scan(MENTION).flatten.map(&:downcase).uniq.first(10)
        names.empty? ? nil : names
      end

      def type_hook(tdef, event, note, board)
        return unless tdef && tdef["hook"] && (hook = @defs.hooks[:type_hooks][tdef["hook"]])

        guarded("note type hook #{tdef['hook']}") { hook.call(event.to_s, note, board, @engine.api) }
      end

      def board_def!(id)
        b = id.is_a?(Gear::Def) ? id : @defs.board(id)
        raise ValidationError, "There is no such board." unless b

        b
      end

      def note!(board, num)
        n = data(board.id)[num.to_i]
        raise ValidationError, "There is no note #{num} on #{board.name}." if n.nil? || n.deleted?

        n
      end

      # -- editing and deleting ---------------------------------------------------------------------

      def edit(c, board_id, num, subject: nil, body: nil)
        active!
        board = board_def!(board_id)
        n = note!(board, num)
        check!(c, board, "edit", note: n)
        mod = n.author_id != c.id
        raise ValidationError, "Note #{n.num} is locked." if n.locked && !can?(c, board, "moderate")
        mins = policy("edit_minutes").to_f
        if !mod && mins.positive? && now - n.created.to_f > mins * 60 && !staff?(c)
          raise ValidationError, "Note #{n.num} can no longer be edited."
        end
        raise ValidationError, "Change what?" if subject.nil? && body.nil?

        # everything is checked before the note changes at all
        new_subject = subject ? clean_subject(subject, board) : n.subject
        new_body = body ? clean_body(body, board) : n.body
        run_filters("#{new_subject}\n#{new_body}", c, board) unless staff?(c)
        n.subject = new_subject
        n.body = new_body
        n.mentions = mentions_in(new_body)
        n.edited = now.round(1)
        n.edited_by = mod ? c.name : nil
        n.edits = n.edits.to_i + 1
        dirty_board!(data(board.id))
        log_moderation(c, "edit", board: board.id, num: n.num) if mod
        publish(:note_edited, note: n, board: board.id, by: c)
        type_hook(n.type && @defs.type(n.type), "edited", n, board)
        n
      end

      def delete(c, board_id, num, why: nil)
        active!
        board = board_def!(board_id)
        n = note!(board, num)
        check!(c, board, "delete", note: n)
        mod = n.author_id != c.id
        n.status = "deleted"
        n.pinned = nil
        n.deleted = { "by" => c.name, "at" => now.round(1), "why" => why&.to_s&.slice(0, 200) }.compact
        dirty_board!(data(board.id))
        @stats[:deleted] += 1
        log_moderation(c, "delete", board: board.id, num: n.num, why: why) if mod
        publish(:note_deleted, note: n, board: board.id, by: c)
        type_hook(n.type && @defs.type(n.type), "deleted", n, board)
        n
      end

      # Moderators bring a deleted or archived note back.
      def restore(c, board_id, num)
        board = board_def!(board_id)
        n = data(board.id)[num.to_i] or raise ValidationError, "There is no note #{num} on #{board.name}."
        check!(c, board, "moderate")
        raise ValidationError, "Note #{n.num} is already up." if n.published?

        n.status = "published"
        n.deleted = nil
        dirty_board!(data(board.id))
        log_moderation(c, "restore", board: board.id, num: n.num)
        n
      end

      # pin, lock, archive (and their undoing): each its own permission.
      def set_flag(c, board_id, num, what, on)
        board = board_def!(board_id)
        n = note!(board, num)
        perm = { "pinned" => "pin", "locked" => "lock", "archived" => "archive" }.fetch(what)
        check!(c, board, perm, note: n)
        case what
        when "archived"
          raise ValidationError, "Note #{n.num} is #{on ? 'already archived' : 'not archived'}." if n.archived? == on

          n.status = on ? "archived" : "published"
        else
          n.public_send(:"#{what}=", on ? true : nil)
        end
        dirty_board!(data(board.id))
        log_moderation(c, "#{on ? '' : 'un'}#{perm}", board: board.id, num: n.num)
        case what
        when "pinned" then publish(:note_pinned, note: n, board: board.id, by: c, on: on)
        when "locked" then publish(:note_locked, note: n, board: board.id, by: c, on: on)
        else publish(:note_archived, note: n, board: board.id, by: c, on: on)
        end
        n
      end

      # -- forwarding and letters ---------------------------------------------------------------------

      # A note's words as a quote, as readers may see them (a quote of a
      # since-deleted note inside it is taken out).
      def quote_of(n, board = nil) = quote_text(n, body_of(nil, n), board)

      # The quote as it was made from the note's own words (what a reply
      # that quoted it begins with).
      def raw_quote_of(n) = quote_text(n, n.body)

      def quote_text(n, body, board = nil)
        who = n.anonymous ? policy("anonymous_name") : n.author
        # (as a posted body stores it: no trailing spaces, so a reply's
        # stored quote is recognised later)
        lines = body.to_s.split("\n").first(40).map { |l| "> #{l}".rstrip }
        "#{who} wrote#{board ? " on #{board.name}" : ''}:\n#{lines.join("\n")}"
      end

      def text_digest(text) = Digest::SHA256.hexdigest(text.to_s)[0, 24]
      def bare_subject(t) = t.to_s.sub(/\A(re:\s*|fwd:\s*)+/i, "").strip.downcase

      # Removes a note for good. If replies remain, what they may repeat of
      # it (its subject, the quote of it) is kept as digests, so their
      # redaction outlives the note (Views#subject_of, #body_of).
      def retire!(d, n)
        unless d.replies(n.num).empty?
          q = raw_quote_of(n)
          d.remember_gone(n.num, { "p" => n.parent, "s" => text_digest(bare_subject(n.subject)), "q" => [q.length, text_digest(q)] }.compact)
        end
        d.remove(n)
      end

      def forward(c, board_id, num, to_board: nil, to: nil, note_text: nil)
        board = board_def!(board_id)
        n = note!(board, num)
        check!(c, board, "read", note: n)
        body = "#{note_text.to_s.strip.empty? ? '' : "#{note_text}\n\n"}[Forwarded from #{board.name} ##{n.num}]\n#{quote_of(n)}"
        subject = "Fwd: #{subject_of(board, n)}"[0, policy("max_subject")]
        if to
          send_letter(c, to, subject: subject, body: body)
        else
          post(c, to_board, subject: subject, body: body).tap { |x| x.forwarded = n.ref }
        end
      end

      def letters_board
        @letters_board ||= Gear::Def.new(:board, LETTERS, BOARD_DEFAULTS.merge("name" => "Letters", "scope" => "private",
                                                                              "threads" => true, "notify" => "none"), "engine")
      end

      # A letter to players (online or not): only its author and recipients
      # ever read it.
      def send_letter(c, names, subject:, body:, parent: nil)
        active!
        raise ValidationError, "Letters aren't sent in this world." unless policy("letters")

        to = resolve_players(names)
        raise ValidationError, "Send it to whom?" if to.empty?
        raise ValidationError, "At most 10 recipients." if to.size > 10

        board = letters_board
        d = data(LETTERS)
        par = parent && d[parent]
        raise ValidationError, "There is no such letter." if parent && !(par && letter_party?(c, par))

        subject = clean_subject(subject, board)
        body = clean_body(body, board)
        run_filters("#{subject}\n#{body}", c, board)
        check_limits!(c, board, body)
        prune_letters(d, to.map(&:first))
        n = Note.new(num: d.next_num, board: LETTERS, subject: subject, body: body, created: now.round(1), author_id: c.id,
                     author: c.name, account: c.account_name, to: to.map(&:first), to_names: to.map(&:last), status: "published",
                     parent: par&.num, root: par ? (par.root || par.num) : nil, class: "ooc")
        d.add(n)
        dirty_board!(d)
        note_written!(c, board, body)
        pr = person(c)
        pr.mark_read(LETTERS, n.num)
        dirty_person!(pr)
        @stats[:letters] += 1
        publish(:note_letter_sent, note: n, author: c, to: n.to)
        notify_letter(n, c)
        n
      end

      # [[character id, name]], from names of players who exist.
      def resolve_players(names)
        Array(names).flat_map { |x| x.to_s.split(/[\s,]+/) }.map(&:strip).reject(&:empty?).uniq(&:downcase).map do |nm|
          on = world.character(nm)
          next [on.id, on.name] if on

          ch = YamiMUD.best_effort("notes: player") { @engine.players&.exists?(nm) ? @engine.players.load(nm) : nil }
          raise ValidationError, "There is no player called #{nm}." unless ch

          [ch.id, ch.name]
        end
      end

      # A recipient's box holds letter_box letters: the oldest go first.
      def prune_letters(d, ids)
        max = policy("letter_box").to_i
        ids.each do |id|
          mine = d.notes.values.select { |n| Array(n.to).include?(id) }.sort_by(&:num)
          mine.first([mine.size - max + 1, 0].max).each do |n|
            n.to = n.to - [id]
            n.to.empty? && n.author_id != id ? d.remove(n) : nil
          end
        end
      end

      # -- reports ----------------------------------------------------------------------------------------

      def report(c, board_id, num, why)
        board = board_def!(board_id)
        n = note!(board, num)
        check!(c, board, "read", note: n)
        why = ANSI.clean_input(why.to_s.tr("\r\n", "  ")).strip[0, 300]
        raise ValidationError, "Say what is wrong with it." if why.empty?
        raise ValidationError, "You have already reported that note." if @mod["reports"].any? { |r| r["open"] && r["board"] == board.id && r["num"] == n.num && r["by_id"] == c.id }

        r = { "id" => (@mod["rseq"] += 1), "board" => board.id, "num" => n.num, "by" => c.name, "by_id" => c.id, "why" => why,
              "t" => now.round(1), "open" => true }
        @mod["reports"] << r
        @mod["reports"] = @mod["reports"].last(policy("reports").to_i) if @mod["reports"].size > policy("reports").to_i
        dirty_mod!
        publish(:note_reported, board: board.id, num: n.num, by: c, why: why)
        world.players.each do |s|
          next unless s.online? && staff?(s) && can?(s, board, "moderate", here: false)

          tell(s, "{yellow}[Boards] A note on #{board.name} (##{n.num}) was reported. 'notemod reports' to see it.{x}")
        end
        r
      end

      def resolve_report(c, id, outcome = nil)
        r = @mod["reports"].find { |x| x["id"] == id.to_i } or raise ValidationError, "There is no report #{id}."
        board = board_def!(r["board"])
        check!(c, board, "moderate", here: false)
        raise ValidationError, "Report #{id} is already resolved." unless r["open"]

        r["open"] = false
        r["resolved"] = { "by" => c.name, "t" => now.round(1), "outcome" => outcome.to_s[0, 200] }.compact
        dirty_mod!
        log_moderation(c, "resolve", board: r["board"], num: r["num"], why: outcome, extra: { "report" => r["id"] })
        r
      end

      # -- the sweep ------------------------------------------------------------------------------------------

      # Retention, archiving, expiry and tombstones (hourly, and on demand).
      def sweep
        t = now
        @defs.all(:board).each_value do |board|
          d = @boards[board.id] or next
          ret = (board["retention_days"] || policy("retention_days")).to_f
          arc = (board["archive_days"] || policy("archive_days")).to_f
          gone = policy("deleted_days").to_f
          changed = false
          d.notes.values.each do |n|
            age = t - n.created.to_f
            if n.deleted?
              if gone.positive? && t - n.deleted.to_h["at"].to_f > gone * 86_400
                retire!(d, n)
                changed = true
              end
              next
            end
            if n.expires && t >= n.expires.to_f && n.published?
              n.status = "archived"
              changed = true
              type_hook(n.type && @defs.type(n.type), "expired", n, board)
              publish(:note_expired, note: n, board: board.id)
            elsif arc.positive? && n.published? && !n.pinned && age > arc * 86_400
              n.status = "archived"
              changed = true
            end
            next unless ret.positive? && !n.pinned && age > ret * 86_400

            retire!(d, n)
            changed = true
          end
          dirty_board!(d) if changed
        end
        @stats[:sweeps] += 1
      end
    end
  end
end
