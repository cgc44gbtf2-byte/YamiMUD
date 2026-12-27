# frozen_string_literal: true

module YamiMUD
  module Notes
    # Notifications and Notes.* GMCP (mixed into Notes::System).
    #
    # A new note is told to the online players who may read its board
    # (reach aside: a subscriber hears of a note on the town's notice board
    # wherever they are) and want to hear: by their preference ('note
    # prefs live all|subscribed|none') and the board's (notify none,
    # subscribers, eligible; important boards always). A mention (@Name)
    # is told to the one named if they may read the board; a letter only
    # to its recipients. A player who may not read a board never learns a
    # note was written there, nor who belongs to a private one.
    #
    #   Notes.Unread  {total, letters, boards: [{id, name, unread, important}]}
    #   Notes.Notify  {kind: post|reply|letter|mention, board, board_name, num, subject, author}
    #
    # At login: a summary of unread notes on subscribed and important
    # boards, new letters, mentions and unfinished writing.
    module Notify
      LIVE = %w[all subscribed none].freeze

      def tell(c, text) = c.respond_to?(:send_text) && c.send_text(text)

      def online_players = world.players.select { |c| c.respond_to?(:online?) && c.online? }

      def wants?(c, board, pr)
        return true if board["important"]

        mode = pr.prefs["live"] || "subscribed"
        return false if mode == "none" || board["notify"] == "none"
        return true if mode == "all" || board["notify"] == "eligible"

        subscribed?(c, board, pr)
      end

      def author_label(n) = n.anonymous ? policy("anonymous_name") : n.author.to_s

      def notify_new(n, board, author)
        return unless @running

        told = {}
        kind = n.parent ? "reply" : "post"
        online_players.each do |c|
          next if author && c.equal?(author)

          pr = person(c)
          next unless can?(c, board, "read", here: false) && wants?(c, board, pr)

          told[c.id] = true
          what = n.parent ? "A reply on" : (board["important"] ? "An announcement on" : "A new note on")
          tell(c, "{byellow}[Boards]{x} #{what} #{board.name}: ##{n.num} \"#{shown(n.subject, board)}\" by #{author_label(n)}. " \
                  "('board read #{board.id} #{n.num}')")
          gmcp_notify(c, kind, board, n)
          protocol_dirty(c)
        end
        Array(n.mentions).each do |name|
          c = world.character(name)
          next unless c&.online? && !told[c.id] && !(author && c.equal?(author))

          pr = person(c)
          next if pr.prefs["mentions"] == "off" || !can?(c, board, "read", here: false)

          tell(c, "{byellow}[Boards]{x} #{author_label(n)} mentioned you on #{board.name} (##{n.num}: \"#{shown(n.subject, board)}\").")
          gmcp_notify(c, "mention", board, n)
          protocol_dirty(c)
        end
      end

      def notify_letter(n, author)
        return unless @running

        n.to.each do |id|
          c = online_players.find { |x| x.id == id } or next
          next if c.equal?(author)

          tell(c, "{byellow}[Letters]{x} A letter from #{n.author}: \"#{shown(n.subject)}\". ('note letters' to read it)")
          gmcp_notify(c, "letter", letters_board, n)
          protocol_dirty(c)
        end
      end

      def register_gmcp
        %w[Notes.Notify Notes.Unread].each { |n| @engine.register_gmcp_package(n, owner: :notes) { active? && policy("protocol") } }
      end

      def gmcp_notify(c, kind, board, n)
        s = c.respond_to?(:session) ? c.session : nil
        return unless policy("protocol") && s.respond_to?(:gmcp)

        s.gmcp("Notes.Notify", { "kind" => kind, "board" => board.id, "board_name" => board.name, "num" => n.num,
                                 "subject" => n.subject, "author" => author_label(n) })
      end

      # -- unread counts (GMCP) ---------------------------------------------------------------------

      def unread_summary(c)
        pr = person(c)
        rows = boards_for(c, here: false).filter_map do |b|
          next unless subscribed?(c, b, pr) || b["important"]

          { "id" => b.id, "name" => b.name, "unread" => unread_count(c, b, pr), "important" => b["important"] ? true : nil }.compact
        end
        letters = policy("letters") ? unread_letters(c, pr) : 0
        { "total" => rows.sum { |r| r["unread"] } + letters, "letters" => letters, "boards" => rows }
      end

      def protocol_dirty(c)
        return unless @running && policy("protocol") && c.respond_to?(:session) && c.session.respond_to?(:gmcp)

        (@proto_dirty ||= {})[c.id] = c
        return if @proto_task&.live?

        @proto_task = @engine.scheduler.after(0.5, owner: :notes, name: "notes.protocol") { flush_protocol }
      end

      def flush_protocol
        @proto_task = nil
        list = (@proto_dirty || {}).values
        @proto_dirty = {}
        list.each { |c| send_unread(c) }
      end

      def send_unread(c)
        s = c.respond_to?(:session) ? c.session : nil
        return unless policy("protocol") && s.respond_to?(:gmcp)
        return if s.respond_to?(:gmcp?) && !s.gmcp?("Notes.Unread")

        s.gmcp("Notes.Unread", unread_summary(c))
      end

      # -- login ------------------------------------------------------------------------------------------

      def logged_in(c)
        return unless active? && c.is_a?(Character)

        pr = person(c)
        send_unread(c)
        return if !policy("login_summary") || pr.prefs["login"] == "off"

        sum = unread_summary(c)
        parts = []
        unless sum["boards"].empty?
          unread = sum["boards"].select { |r| r["unread"].positive? }
          parts << "#{unread.sum { |r| r['unread'] }} unread note#{'s' if unread.sum { |r| r['unread'] } != 1} " \
                   "(#{unread.map { |r| "#{r['name']} #{r['unread']}" }.join(', ')})" unless unread.empty?
        end
        parts << "#{sum['letters']} new letter#{'s' if sum['letters'] != 1}" if sum["letters"].positive?
        open = pr.drafts.values.select { |d| d["open"] }
        tell(c, "{byellow}[Boards]{x} You have #{parts.join(' and ')}. ('note unread' to read#{', \'note letters\'' if sum['letters'].positive?})") unless parts.empty?
        return if open.empty?

        d = open.max_by { |x| x["saved"].to_f }
        tell(c, "{byellow}[Boards]{x} You were writing \"#{d['subject'] || d['title'] || 'something'}\" when you left; " \
                "'note continue' to go on, 'note drafts' to see your drafts.")
      end
    end
  end
end
