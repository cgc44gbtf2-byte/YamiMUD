# frozen_string_literal: true

module YamiMUD
  module Notes
    # Persistence (mixed into Notes::System), through the engine's store:
    #
    #   notes/boards/<board>.json    a board's notes and its number sequence
    #   notes/people/<character>.json  journal, folders, drafts, read marks,
    #                                subscriptions, bookmarks, preferences
    #   notes/moderation.json        the moderation log and reports
    #
    # Boards are read at start (all of them: each is bounded by its
    # capacity); a character's file when they are first needed. Changes
    # mark what changed; one flush writes only that, in the background
    # (and at once on saving_all, before a restart or hot reboot).
    module Store
      BOARDS = "notes/boards"
      PEOPLE = "notes/people"
      MOD = "notes/moderation.json"
      LETTERS = Notes::LETTERS
      FLUSH_SECONDS = 5.0

      def board_path(id) = "#{BOARDS}/#{id}.json"
      def person_path(id) = "#{PEOPLE}/#{safe_file(id)}.json"
      def safe_file(id) = id.to_s.gsub(/[^a-zA-Z0-9_-]/, "_")

      def store = @engine.respond_to?(:store) ? @engine.store : nil

      def load_all!
        @boards = {}
        @people = {}
        @mod = { "log" => [], "reports" => [], "rseq" => 0 }
        st = store or return
        st.list(BOARDS).each do |rel|
          doc = st.read_json(rel)
          next unless doc.is_a?(Hash) && doc["board"].is_a?(String)

          @boards[doc["board"]] = BoardData.from_h(doc["board"], doc)
        rescue StandardError => e
          Log.warn("notes: skipping #{rel}: #{e.message}")
        end
        doc = st.read_json(MOD)
        if doc.is_a?(Hash)
          @mod["log"] = Array(doc["log"])
          @mod["reports"] = Array(doc["reports"])
          @mod["rseq"] = doc["rseq"].to_i
        end
        n = @boards.values.sum(&:size)
        Log.info("notes: #{n} notes on #{@boards.size} boards") if n.positive?
      rescue StandardError => e
        Log.warn("notes: could not read the boards: #{e.message}")
      end

      def data(id)
        id = id.to_s
        @boards[id] ||= BoardData.new(id)
      end

      def person(c_or_id, name = nil)
        id = c_or_id.respond_to?(:id) ? c_or_id.id : c_or_id.to_s
        name ||= c_or_id.name if c_or_id.respond_to?(:name)
        p = @people[id]
        unless p
          doc = YamiMUD.best_effort("notes: person") { store&.read_json(person_path(id)) }
          p = doc.is_a?(Hash) ? Person.from_h(id, doc) : Person.new(id, name)
          @people[id] = p
        end
        p.name = name if name && p.name != name && (p.dirty = true)
        p
      end

      def dirty_board!(b)
        b.dirty = true
        schedule_flush
      end

      def dirty_person!(p)
        p.dirty = true
        schedule_flush
      end

      def dirty_mod!
        @mod_rev = mod_rev + 1
        schedule_flush
      end

      def mod_rev = @mod_rev ||= 0
      def mod_saved = @mod_saved ||= 0
      def mod_dirty? = mod_rev > mod_saved

      # Anything not yet confirmed written.
      def unsaved? = @boards.each_value.any?(&:dirty) || @people.each_value.any?(&:dirty) || mod_dirty?

      def schedule_flush(delay = FLUSH_SECONDS)
        return unless @running && !@flush_task&.live?

        @flush_task = @engine.scheduler.after(delay, owner: :notes, name: "notes.save") { flush }
      end

      # After a failed write: try again later, waiting longer each time
      # (5 s, 10 s, 20 s... at most RETRY_MAX), nothing marked clean.
      RETRY_MAX = 300.0
      SYNC_TRIES = 3

      def save_failed(error)
        @save_failures = (@save_failures || 0) + 1
        @stats[:save_failures] = (@stats[:save_failures] || 0) + 1
        delay = [FLUSH_SECONDS * (2**[@save_failures - 1, 6].min), RETRY_MAX].min
        Log.warn("notes: save failed (#{error.class}: #{error.message}); kept in memory, retrying in #{delay.round} s")
        @flush_task = nil if @flush_task && !@flush_task.live?
        schedule_flush(delay)
      end

      def save_confirmed(snapshot)
        @save_failures = 0
        snapshot.each do |obj, r|
          if obj == :mod
            @mod_saved = [mod_saved, r].max
          else
            obj.saved!(r)
          end
        end
        schedule_flush if unsaved? # changed while the write was in flight
      end

      # Writes what changed (synchronously with force: before a restart).
      #
      # Nothing is marked clean until the store confirms the write: each
      # object's revision at the time is kept with the write and recorded
      # as saved only on success; a failure (raised, or reported to the
      # callback of a background write) keeps it all dirty and retries.
      # Returns true when everything was written (force:), false if not,
      # nil for a background write.
      def flush(force: false)
        @flush_task = nil
        st = store or return false
        docs = {}
        snapshot = []
        @boards.each_value do |b|
          next unless b.dirty

          docs[board_path(b.id)] = b.to_h
          snapshot << [b, b.rev]
        end
        @people.each_value do |p|
          next unless p.dirty

          docs[person_path(p.id)] = p.to_h
          snapshot << [p, p.rev]
        end
        if mod_dirty?
          docs[MOD] = @mod.merge("format" => 1)
          snapshot << [:mod, mod_rev]
        end
        if docs.empty?
          @forced_failure = nil if force
          return true
        end

        @stats[:saves] += 1
        if force
          # before a restart there is no later: try a few times at once
          tries = 0
          begin
            tries += 1
            st.transaction { |tx| docs.each { |rel, d| tx.write_json(rel, d) } }
          rescue StandardError => e
            retry if tries < SYNC_TRIES
            @forced_failure = "#{e.class}: #{e.message}"
            save_failed(e)
            return false
          end
          @forced_failure = nil
          save_confirmed(snapshot)
          true
        else
          st.transaction_async(label: "notes", callback: lambda { |error|
            error ? save_failed(error) : save_confirmed(snapshot)
          }) { |tx| docs.each { |rel, d| tx.write_json(rel, d) } }
          nil
        end
      rescue StandardError => e
        @forced_failure = "#{e.class}: #{e.message}" if force
        save_failed(e)
        false
      end

      # Why the last forced write (a save, shutdown or hot reboot) failed
      # for good, while its changes are still unsaved; nil when nothing is
      # at risk. The engine's save reports it (Engine#save_all!).
      def save_failure
        return nil unless @forced_failure

        unsaved? ? @forced_failure : (@forced_failure = nil)
      end

      # -- the moderation record --------------------------------------------------------------------

      def log_moderation(by, action, board: nil, num: nil, why: nil, extra: {})
        entry = { "t" => now.round(1), "by" => by.respond_to?(:name) ? by.name : by.to_s, "action" => action.to_s,
                  "board" => board, "num" => num, "why" => why }.merge(extra).compact
        @mod["log"] << entry
        max = policy("log_size").to_i
        @mod["log"] = @mod["log"].last(max) if @mod["log"].size > max
        dirty_mod!
        publish(:note_moderated, by: by, action: action.to_s, board: board, num: num, why: why)
        entry
      end

      def moderation_log(n = 50) = @mod["log"].last(n.clamp(1, 1000)).reverse
      def reports(open_only: true) = @mod["reports"].select { |r| !open_only || r["open"] }.reverse
    end
  end
end
