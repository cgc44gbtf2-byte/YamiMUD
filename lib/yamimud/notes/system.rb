# frozen_string_literal: true

module YamiMUD
  module Notes
    # The notes system (engine.notes). One responsibility per module:
    #
    #   Store      persistence (boards, people, moderation), flushing
    #   Access     who may do what, where
    #   Posting    writing, editing, deleting, moderation, letters, limits, retention
    #   Reading    boards, lists, threads, search, unread, subscriptions, bookmarks
    #   Journals   personal notes in folders
    #   Documents  physical written items
    #   Drafts     drafts and the editor
    #   Notify     notifications, login summaries, Notes.* GMCP
    #   Views      how it all looks
    #
    # Dormant without definitions (no pack or record mentions notes) or
    # with notes.enabled false: no command works, nothing is saved or
    # changed. Removing the notes pack leaves a game exactly as it was
    # (docs/NOTES.md).
    class System
      include Store
      include Access
      include Posting
      include Reading
      include Journals
      include Documents
      include Drafts
      include Notify
      include Views

      attr_reader :defs, :stats, :engine
      attr_writer :clock

      def initialize(engine)
        @engine = engine
        @pack_ops = {}
        @pack_hooks = {}
        @defs = Registry.empty
        @enabled = false
        @started = false
        @stats = Hash.new(0)
        @recent = {}
        @boards = {}
        @people = {}
        @mod = { "log" => [], "reports" => [], "rseq" => 0 }
      end

      def world = @engine.world
      def config(key, default = nil) = @engine.config["notes.#{key}"].then { |v| v.nil? ? default : v }
      def enabled? = @enabled
      def active? = @enabled && @running
      def policy(key) = @defs.policy[key.to_s]
      def now = @clock ? @clock.call : Time.now.to_f

      def active!
        raise ValidationError, "There are no boards in this world." unless active?
      end

      def publish(name, **payload) = @engine.events.publish(name, **payload)

      def guarded(what)
        yield
      rescue StandardError, ScriptError => e
        Log.exception(e, what)
        nil
      end

      # -- definitions ---------------------------------------------------------------------------

      def pack_loaded(pack, ops, hooks)
        @pack_ops[pack] = ops
        @pack_hooks[pack] = hooks
      end

      def pack_unloaded(pack)
        @pack_ops.delete(pack)
        @pack_hooks.delete(pack)
      end

      def flat_ops(pack_ops = @pack_ops)
        @engine.rpg.ordered_packs(pack_ops.keys).flat_map { |p| pack_ops[p].map { |op| [p, op] } }
      end

      def merged_hooks(pack_hooks = @pack_hooks)
        out = Registry::HOOK_KINDS.to_h { |k| [k, {}] }
        @engine.rpg.ordered_packs(pack_hooks.keys).each { |p| pack_hooks[p].each { |k, v| out[k]&.merge!(v) } }
        out
      end

      def live_records = world ? world.geography.records : {}

      def check_pack(name, ops, hooks)
        before = Registry.build(flat_ops(@pack_ops.except(name)), {}, hooks: merged_hooks(@pack_hooks.except(name))).problems
        after = Registry.build(flat_ops(@pack_ops.merge(name => ops)), {}, hooks: merged_hooks(@pack_hooks.merge(name => hooks))).problems
        after - before
      end

      def check_records(records)
        base = Registry.build(flat_ops, {}, hooks: merged_hooks).problems
        Registry.build(flat_ops, records, hooks: merged_hooks).problems - base
      end

      def rebuild!
        was = @enabled
        @defs = Registry.build(flat_ops, live_records, hooks: merged_hooks)
        @enabled = config("enabled", true) != false && policy("enabled") != false && !@defs.empty?
        @defs.problems.each { |p| Log.warn("notes: #{p}") }
        Log.info("notes: #{@defs.ids(:board).size} boards") if @enabled && !was
        if @started
          @enabled ? start : stop
        end
        @defs
      end

      def definitions_changed! = rebuild!

      # Previews (Studio) against other definitions.
      def with_defs(defs)
        was = @defs
        @defs = defs
        yield
      ensure
        @defs = was
      end

      # -- running -------------------------------------------------------------------------------

      def start
        stop if @running
        @started = true
        return unless @enabled

        unless @loaded
          load_all!
          @loaded = true
        end
        @running = true
        subscribe!
        @engine.scheduler.every(3600.0, owner: :notes, name: "notes.sweep", initial_delay: 60.0) { sweep }
        online_players.each { |c| protocol_dirty(c) }
      end

      # Back to dormant: events and timers go; everything is saved as it is
      # (enabling again restores it).
      def stop
        flush(force: true) if @running
        @engine.events.unsubscribe_owner(:notes)
        @engine.scheduler.cancel_owner(:notes)
        @flush_task = @proto_task = nil
        @running = false
      end

      def subscribe!
        ev = @engine.events
        o = :notes
        %i[character_login character_restored character_reconnect].each do |n|
          ev.subscribe(n, owner: o) { |e| guarded("notes login") { logged_in(e[:character]) } }
        end
        ev.subscribe(:saving_all, owner: o) { flush(force: true) }
      end

      # -- for other systems (api.notes) ------------------------------------------------------------

      # A note written by the game itself (a faction announcement, a bounty,
      # a war declaration): no author's limits, every notification.
      def post_system(board, subject:, body:, type: nil, fields: nil, author: nil)
        post(author, board, subject: subject, body: body, type: type, fields: fields, system: true)
      end

      # Notes on a board, for a system's own use (its own boards).
      def notes_on(board, status: "published")
        board = board_def!(board)
        d = @boards[board.id] or return []
        d.sorted.select { |n| status.nil? || n.status == status.to_s }
      end

      def note(board, num) = (b = @defs.board(board)) && @boards[b.id]&.[](num.to_i)

      # Staff actions from the Studio (its own role checks; audited there
      # and logged here): pin, unpin, lock, unlock, archive, unarchive,
      # delete, restore, purge.
      def staff_action(by, board_id, num, action, why = nil)
        board = board_def!(board_id)
        d = data(board.id)
        n = d[num.to_i] or raise ValidationError, "There is no note #{num} on #{board.name}."
        case action.to_s
        when "pin", "unpin" then n.pinned = action == "pin" ? true : nil
        when "lock", "unlock" then n.locked = action == "lock" ? true : nil
        when "archive" then n.status = "archived"
        when "unarchive", "restore"
          n.status = "published"
          n.deleted = nil
        when "delete"
          n.status = "deleted"
          n.pinned = nil
          n.deleted = { "by" => by.to_s, "at" => now.round(1), "why" => why&.to_s&.slice(0, 200) }.compact
        when "purge" then retire!(d, n)
        else raise ValidationError, "action: pin, unpin, lock, unlock, archive, unarchive, delete, restore or purge"
        end
        dirty_board!(d)
        log_moderation(by, action, board: board.id, num: n.num, why: why)
        n
      end

      # A reader for previews (the Studio): nothing of theirs is kept.
      # Views inside it look at nothing live: no replies, no parents, no
      # read state but the sample reader's own (docs/NOTES.md#studio).
      def with_preview_reader(c)
        had = @people.key?(c.id)
        @people[c.id] ||= Person.new(c.id, c.name)
        was = @previewing
        @previewing = true
        yield
      ensure
        @previewing = was
        @people.delete(c.id) unless had
      end

      def stats_h
        @stats.merge("boards" => @boards.size, "notes" => @boards.values.sum(&:size), "people" => @people.size,
                     "reports" => @mod["reports"].count { |r| r["open"] }, "log" => @mod["log"].size)
      end
    end
  end
end
