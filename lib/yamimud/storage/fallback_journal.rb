# frozen_string_literal: true

module YamiMUD
  class Store
    # Secondary write-ahead journal in another location (storage.fallback_dir).
    # If the primary data directory cannot be written, committed transactions
    # are made durable there, served to readers from an overlay, and replayed
    # into the primary (in order) once it recovers, or at the next boot.
    #
    # Ownership (1.0.9, hardened in 1.0.10). Several universes (configurations,
    # e.g. the default world and Ashen Dominion) may share a fallback
    # location; nothing is ever replayed into a universe unless it provably
    # belongs to it.
    #
    # * Identity: every data directory has a universe record
    #   (data_dir/universe.json): the complete universe id (a UUID), the data
    #   directory it was last opened at, a restore epoch, the fallback
    #   location last used, a history, and a checksum over all of it.
    # * Each universe journals in its own directory, named after its complete
    #   id only (u-<uuid>), so renaming or moving the data directory doesn't
    #   lose it; owner.json there names the universe, its data directory and
    #   epoch, with a checksum. Every journalled operation carries the
    #   universe id and epoch.
    # * Replayed automatically: only this universe's own journal (verified
    #   owner, same data directory and epoch, every operation tagged with this
    #   universe and epoch, no damage).
    # * Moved vs cloned: a data directory found somewhere other than where
    #   its record says is a clone if the original is still there with the
    #   same id (the clone becomes a new universe and never touches the
    #   original's journal), otherwise a move (the record follows it; pending
    #   transactions wait for the administrator's --confirm-relocation).
    # * Anything else with pending transactions blocks the boot, is listed by
    #   --fallback-status and is decided by an administrator: adopted
    #   (--adopt-fallback FILE --confirm DIGEST) or set aside
    #   (--set-aside-fallback FILE). Nothing is ever deleted automatically;
    #   damaged journals are kept for inspection.
    module FallbackJournal
      UNIVERSE_FILE = "universe.json"
      OWNER_FILE = "owner.json"
      JOURNAL_FILE = "wal-fallback.jsonl"
      ADOPTIONS_FILE = "adoptions.jsonl"
      UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/

      def fallback_active? = @fallback_active

      def fallback_path = @fallback&.path

      attr_reader :universe, :fallback_blocked, :fallback_survey

      # -- universe records ---------------------------------------------------------------------

      def self.checksum(data) = OpenSSL::Digest::SHA256.hexdigest(JSON.generate(data.reject { |k, _| k == "check" }.sort.to_h))

      def self.seal(data) = data.merge("check" => checksum(data))

      def self.sealed?(data) = data.is_a?(Hash) && data["check"].is_a?(String) && data["check"] == checksum(data)

      # Reads data_dir/universe.json, verified. nil if there is none (and
      # create is false). A record that is unreadable, whose checksum
      # doesn't match, or whose id isn't a complete UUID raises: identity is
      # never guessed. Records from 1.0.9 (no checksum) are accepted and
      # sealed when written next.
      def self.read_universe(root)
        path = File.join(root, UNIVERSE_FILE)
        return nil unless File.exist?(path)

        data = begin
          JSON.parse(File.read(path))
        rescue JSON::ParserError, EncodingError
          nil
        end
        ok = data.is_a?(Hash) && data["id"].to_s.match?(UUID) && (data["check"].nil? || sealed?(data))
        unless ok
          raise StorageError, "#{path} is not a valid universe record (unreadable, incomplete id or checksum mismatch). " \
                              "Nothing was changed. Restore it from a backup of this data directory; never copy one from another universe."
        end
        data["epoch"] = data["epoch"].to_i
        data
      end

      def self.write_universe(root, data)
        AtomicFile.write(File.join(root, UNIVERSE_FILE), "#{JSON.generate(seal(data))}\n", fsync: true)
        data
      end

      # This data directory's universe, created at first use (create: true).
      def self.universe_of(root, create: true)
        found = read_universe(root)
        return found if found || !create

        write_universe(root, { "id" => SecureRandom.uuid, "data_dir" => root, "created" => Time.now.utc.iso8601,
                               "epoch" => 0, "history" => [] })
      end

      def self.note!(root, universe, event)
        universe["history"] = (Array(universe["history"]) + [event.merge("at" => Time.now.utc.iso8601)]).last(50)
        write_universe(root, universe)
      end

      # (BackupManager) A data directory restored from a backup starts a new
      # recovery generation: fallback transactions written before the
      # restore are never replayed into it without an administrator's
      # decision.
      #
      # (1.0.11) The generation is a fresh random id every time, and the
      # epoch is one more than the highest the universe has had (the backup's
      # own, the live data's being replaced, and `seen`), so restoring the
      # same backup twice never yields the same recovery identity (1.0.10
      # derived the epoch from the backup alone: the second restore of a
      # backup repeated the first one's epoch, and transactions journalled
      # between the two restores matched it). A backup without a universe
      # record (before 1.0.9) takes the live data's identity: restoring
      # doesn't make the universe someone else.
      def self.restored!(root, backup, live: nil, seen: 0)
        live_u = begin
          live && read_universe(live)
        rescue StorageError
          nil
        end
        u = read_universe(root)
        u ||= live_u && live_u.slice("id", "created", "history").merge("data_dir" => live_u["data_dir"] || live)
        return nil unless u

        same = live_u && live_u["id"] == u["id"]
        top = [u["epoch"].to_i, same ? live_u["epoch"].to_i : 0, same ? live_u["epoch_high"].to_i : 0, seen.to_i].max
        u["history"] = Array(live_u["history"]) if same # (the universe's history goes on: restores included)
        u["epoch"] = top + 1
        u["epoch_high"] = u["epoch"]
        u["generation"] = SecureRandom.uuid
        note!(root, u, { "event" => "restored", "backup" => backup, "epoch" => u["epoch"], "generation" => u["generation"] })
      end

      # (1.0.11) Whether something tagged with (epoch, generation) belongs
      # to the universe's current recovery generation. Before a universe's
      # first 1.0.11 restore it has no generation, and neither have its
      # journalled operations: the epoch decides, as in 1.0.10.
      def self.current_generation?(universe, epoch, generation)
        universe && epoch.to_i == universe["epoch"].to_i && generation == universe["generation"]
      end

      # The dedicated journal directory of a universe: named after its
      # complete id only (1.0.9 used the data directory name and 8 characters).
      def self.universe_dir(fallback_root, universe) = File.join(File.expand_path(fallback_root), "u-#{universe['id']}")

      # -- owners -------------------------------------------------------------------------------------

      # owner.json of a journal directory: {status: :none | :invalid | :ok, owner}.
      def self.read_owner(dir)
        path = File.join(dir, OWNER_FILE)
        return { status: :none, owner: nil } unless File.exist?(path)

        data = JSON.parse(File.read(path))
        ok = data.is_a?(Hash) && data["universe"].to_s.match?(UUID) && data["data_dir"].is_a?(String) &&
             (data["check"].nil? || sealed?(data))
        ok ? { status: :ok, owner: data.merge("epoch" => data["epoch"].to_i) } : { status: :invalid, owner: data }
      rescue JSON::ParserError, EncodingError
        { status: :invalid, owner: nil }
      end

      def self.write_owner(dir, root, universe)
        AtomicFile.write(File.join(dir, OWNER_FILE),
                         "#{JSON.generate(seal({ 'universe' => universe['id'], 'data_dir' => root, 'epoch' => universe['epoch'].to_i,
                                                 'generation' => universe['generation'], 'since' => Time.now.utc.iso8601 }.compact))}\n", fsync: true)
      end

      # A 1.0.9 journal directory (<data dir name>-<8 characters>) whose
      # verified owner is this universe, here, at this epoch, takes the new
      # name, so its pending transactions are replayed as before; anything
      # less certain is left for the administrator.
      def self.rename_legacy_dir!(root, universe, fallback_root)
        loc = File.expand_path(fallback_root)
        target = universe_dir(fallback_root, universe)
        return nil if File.exist?(target) || !File.directory?(loc)

        Dir.children(loc).sort.each do |name|
          next unless name.end_with?("-#{universe['id'][0, 8]}")

          dir = File.join(loc, name)
          o = read_owner(dir)
          next unless File.directory?(dir) && classify(o, root, universe) == :own

          e = entry(File.join(dir, JOURNAL_FILE), o[:owner], :own, universe)
          next unless e[:problems].empty? && e[:intact]

          File.rename(dir, target)
          Log.info("fallback journal directory #{dir} renamed #{target} (1.0.10 names journals by the complete universe id)") rescue nil
          return target
        end
        nil
      end

      # -- surveying (never writes) ------------------------------------------------------------

      # Every fallback journal this universe could be concerned with, without
      # changing anything: the current location, the location its record
      # says it used last, and the legacy locations; each journal directory
      # in them and each journal file at their root. Each entry:
      # {path, dir, status, owner, pending, ops, problems, digest, tags}.
      #
      # status: :own (replayable), :restored (own, older epoch),
      # :relocated (own id, another data directory), :foreign (another
      # universe's), :unowned (no or invalid owner record), :legacy (a
      # journal file at a location's root, written before 1.0.9).
      def self.survey(root, universe, fallback_root, legacy_roots = [])
        locations = [fallback_root, universe&.dig("fallback_dir"), *legacy_roots].compact.map { |d| File.expand_path(d) }.uniq
        found = []
        locations.each do |loc|
          next unless File.directory?(loc)
          unless File.readable?(loc) && File.executable?(loc)
            found << { path: loc, dir: loc, location: loc, current: false, status: :unreadable, owner: nil, pending: 0, ops: [],
                       problems: [], tags: [], digest: nil, intact: false }
            next
          end

          file = File.join(loc, JOURNAL_FILE)
          found << entry(file, nil, :legacy, universe) if File.file?(file)
          names = begin
            Dir.children(loc).sort
          rescue SystemCallError
            found << { path: loc, dir: loc, location: loc, current: false, status: :unreadable, owner: nil, pending: 0, ops: [],
                       problems: [], tags: [], digest: nil, intact: false }
            []
          end
          names.each do |name|
            dir = File.join(loc, name)
            next unless File.directory?(dir) && (File.exist?(File.join(dir, JOURNAL_FILE)) || File.exist?(File.join(dir, OWNER_FILE)))

            o = read_owner(dir)
            status = classify(o, root, universe)
            current = universe && fallback_root && dir == universe_dir(fallback_root, universe)
            found << entry(File.join(dir, JOURNAL_FILE), o[:owner], status, universe, location: loc, current: current)
          end
        end
        found
      end

      def self.classify(o, root, universe)
        return :unowned unless o[:status] == :ok
        return :foreign unless universe && o[:owner]["universe"] == universe["id"]
        return :relocated unless o[:owner]["data_dir"] == root
        return :restored unless current_generation?(universe, o[:owner]["epoch"], o[:owner]["generation"])

        :own
      end

      def self.entry(path, owner, status, universe, location: nil, current: false)
        pending, problems = File.file?(path) ? Journal.new(path, fsync: false, create: false).pending_with_report : [[], []]
        tags = pending.flatten.map { |op| [op["universe"], op["epoch"], op["generation"]] }.uniq
        { path: path, dir: File.dirname(path), location: location, current: current, status: status, owner: owner,
          pending: pending.size, ops: pending, problems: problems, tags: tags,
          digest: File.file?(path) ? OpenSSL::Digest::SHA256.file(path).hexdigest : nil,
          intact: universe && tags.all? { |u, e, g| u == universe["id"] && current_generation?(universe, e, g) } }
      end

      # Why these surveyed journals stop the boot (nil: nothing does).
      # Replayable: only this universe's own journal at the current
      # location, undamaged, every operation tagged with this universe and
      # epoch. Another universe's journals are left alone and don't block.
      def self.blocking(survey)
        survey.select do |e|
          next false if %i[foreign unreadable].include?(e[:status])
          next true unless e[:problems].empty? # (damage is never truncated away)
          next false if e[:pending].zero?

          !(e[:status] == :own && e[:current] && e[:intact])
        end
      end

      def self.words(e)
        why = case e[:status]
              when :legacy then "written before 1.0.9: no owner recorded"
              when :unowned then "its owner record is missing or invalid"
              when :relocated then "this universe's, recorded for #{e.dig(:owner, 'data_dir')}"
              when :restored then "this universe's, from before it was restored from a backup (epoch #{e.dig(:owner, 'epoch')})"
              when :own then e[:current] ? "this universe's" : "this universe's, at a previous fallback location"
              when :unreadable then "a fallback location that can't be read here"
              else "another universe's"
              end
        why += "; operations tagged with another universe or epoch" if %i[own relocated restored].include?(e[:status]) && !e[:intact]
        why += "; damaged: #{e[:problems].first(2).join('; ')}" unless e[:problems].empty?
        why
      end

      def self.blocked_message(root, bad)
        list = bad.map { |e| "#{e[:path]} (#{e[:pending]} pending; #{words(e)})" }.join("; ")
        "fallback journal transactions whose universe can't be confirmed as this one (#{root}): #{list}. " \
          "Nothing has been replayed or deleted. Inspect them with 'bin/yamimud --config <this config> --fallback-status'; " \
          "if they belong to this universe, adopt them with '--adopt-fallback <file> --confirm <digest>'; to keep them out, " \
          "'--set-aside-fallback <file>'; if this data directory was moved, '--confirm-relocation'."
      end

      # -- relocation: moved or cloned --------------------------------------------------------

      # Where this universe was opened from before, if not here:
      # nil (here), :moved (the old place is gone, or holds something else),
      # :cloned (the original is still there with the same id).
      def self.relocation(root, universe)
        was = universe["data_dir"].to_s
        return nil if was.empty? || File.expand_path(was) == root

        other = begin
          read_universe(was)
        rescue StorageError
          nil
        rescue SystemCallError
          return :unknown # (e.g. a sandbox that can't see the original place)
        end
        other && other["id"] == universe["id"] ? :cloned : :moved
      end

      # A clone becomes a universe of its own: a new id, the original noted.
      # The original's journals are then simply another universe's.
      def self.split_clone!(root, universe)
        old = universe["id"]
        fresh = { "id" => SecureRandom.uuid, "data_dir" => root, "created" => Time.now.utc.iso8601, "epoch" => 0,
                  "cloned_from" => { "id" => old, "data_dir" => universe["data_dir"] }, "history" => Array(universe["history"]) }
        note!(root, fresh, { "event" => "cloned", "from" => old, "from_dir" => universe["data_dir"] })
      end

      # The administrator says this data directory was moved here: the record
      # and this universe's journal directories follow it, so pending
      # transactions recorded for the old place are replayed at the next
      # start. Refused if the original is still there (a clone).
      def self.confirm_relocation!(root, fallback_root, legacy_roots = [])
        u = read_universe(root) or raise StorageError, "#{root} has no universe record; nothing to relocate"
        kind = relocation(root, u)
        raise StorageError, "#{root} is where this universe already lives; nothing to relocate" if kind.nil? && survey(root, u, fallback_root, legacy_roots).none? { |e| e[:status] == :relocated }
        if kind == :cloned
          raise StorageError, "the original data directory #{u['data_dir']} still holds this universe (#{u['id']}): this is a copy, " \
                              "not a move. Start it to make it a universe of its own; it never takes the original's journal."
        end

        moved = []
        survey(root, u, fallback_root, legacy_roots).each do |e|
          next unless e[:status] == :relocated

          write_owner(e[:dir], root, u)
          moved << e[:dir]
        end
        from = u["data_dir"]
        u["data_dir"] = root
        note!(root, u, { "event" => "moved", "from" => from, "journals" => moved })
        { from: from, journals: moved }
      end

      # -- administrator decisions ---------------------------------------------------------

      def self.short(digest) = digest.to_s[0, 16]

      def self.tx_digest(ops)
        OpenSSL::Digest::SHA256.hexdigest(JSON.generate(ops.map { |o| o.reject { |k, _| %w[tx universe epoch generation adoption adopted_from].include?(k) } }))
      end

      def self.ledger(dir) = File.join(dir, ADOPTIONS_FILE)

      def self.ledger_entries(dir)
        path = ledger(dir)
        return [] unless File.exist?(path)

        File.readlines(path).filter_map do |l|
          JSON.parse(l)
        rescue JSON::ParserError
          nil
        end
      end

      def self.ledger_append(dir, entry)
        File.open(ledger(dir), File::WRONLY | File::APPEND | File::CREAT, 0o600) do |f|
          f.write("#{JSON.generate(entry.merge('at' => Time.now.utc.iso8601))}\n")
          f.flush
          f.fsync
        end
      end

      # What adopting `path` would do, without doing it:
      # {path, digest, transactions, duplicates, problems, foreign, refusal}.
      def self.adoption_preview(root, universe, fallback_root, path)
        path = File.expand_path(path)
        raise StorageError, "#{path} does not exist" unless File.file?(path)

        dir = universe_dir(fallback_root, universe)
        raise StorageError, "#{path} is this universe's own current journal; it is replayed at start, there is nothing to adopt" if File.expand_path(File.join(dir, JOURNAL_FILE)) == path

        pending, problems = Journal.new(path, fsync: false, create: false).pending_with_report
        owner = read_owner(File.dirname(path))
        tagged = pending.flatten.map { |o| o["universe"] }.compact.uniq
        foreign = tagged - [universe["id"]]
        foreign << owner[:owner]["universe"] if owner[:status] == :ok && owner[:owner]["universe"] != universe["id"] && !foreign.include?(owner[:owner]["universe"])
        done = ledger_entries(dir)
        adopted_tx = done.select { |e| e["state"] == "done" }.flat_map { |e| Array(e["transactions"]) }
        digest = OpenSSL::Digest::SHA256.file(path).hexdigest
        txs = pending.map { |ops| tx_digest(ops) }
        dups = txs.select { |d| adopted_tx.include?(d) }
        refusal = if foreign.any?
                    "its transactions belong to another universe (#{foreign.join(', ')}); adopt them in that universe instead"
                  elsif done.any? { |e| e["state"] == "done" && e["source_sha256"] == digest }
                    "this exact journal was already adopted into this universe"
                  elsif pending.empty?
                    "it holds no pending transactions"
                  elsif txs.all? { |d| dups.include?(d) }
                    "every transaction in it was already adopted into this universe"
                  end
        { path: path, digest: digest, transactions: pending.size, duplicates: dups.size, problems: problems, foreign: foreign,
          refusal: refusal, ops: pending }
      end

      # Administrator decision: the pending transactions of `path` belong to
      # this universe. `confirm` must be the digest --fallback-status (or a
      # first try) showed, so exactly what was inspected is adopted. Damaged
      # journals need partial: true (only intact, committed transactions are
      # adopted; the file is kept whole). Crash-safe: the adoption is
      # recorded before and after; an interrupted one is completed or
      # abandoned by finish_adoptions!. Already-adopted transactions are
      # never adopted twice. The source is renamed, never deleted.
      def self.adopt!(root, universe, fallback_root, path, confirm:, partial: false, by: nil, fsync: true)
        pv = adoption_preview(root, universe, fallback_root, path)
        raise StorageError, "refused: #{pv[:refusal]}. Nothing was changed." if pv[:refusal]
        unless confirm.to_s.length >= 12 && pv[:digest].start_with?(confirm.to_s.downcase)
          raise StorageError, "confirmation needed: #{pv[:transactions]} transaction(s) in #{pv[:path]} (digest #{short(pv[:digest])}). " \
                              "Inspect them with --fallback-status, then re-run with --confirm #{short(pv[:digest])}. Nothing was changed."
        end
        if pv[:problems].any? && !partial
          raise StorageError, "refused: #{pv[:path]} is damaged (#{pv[:problems].first(2).join('; ')}). Only its intact committed " \
                              "transactions can be adopted: re-run with --partial to do that (the file is kept whole). Nothing was changed."
        end

        dir = universe_dir(fallback_root, universe)
        FileUtils.mkdir_p(dir, mode: 0o700)
        write_owner(dir, root, universe) unless read_owner(dir)[:status] == :ok
        finish_adoptions!(root, universe, fallback_root)
        adopted_tx = ledger_entries(dir).select { |e| e["state"] == "done" }.flat_map { |e| Array(e["transactions"]) }
        id = "adopt-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}-#{SecureRandom.hex(3)}"
        fresh = pv[:ops].reject { |ops| adopted_tx.include?(tx_digest(ops)) }
        kept = "#{pv[:path]}.adopted-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}-by-#{universe['id']}"
        record = { "id" => id, "source" => pv[:path], "source_sha256" => pv[:digest], "kept" => kept,
                   "transactions" => fresh.map { |ops| tx_digest(ops) }, "skipped_duplicates" => pv[:ops].size - fresh.size,
                   "problems" => pv[:problems], "by" => by || ENV["USER"] || "unknown", "universe" => universe["id"],
                   "epoch" => universe["epoch"].to_i, "generation" => universe["generation"] }.compact
        ledger_append(dir, record.merge("state" => "started"))
        target = Journal.new(File.join(dir, JOURNAL_FILE), fsync: fsync)
        fresh.each_with_index do |ops, i|
          tx = "#{id}-#{i}"
          gen = universe["generation"] ? { "generation" => universe["generation"] } : {}
          tagged = ops.map { |o| o.merge("tx" => tx, "universe" => universe["id"], "epoch" => universe["epoch"].to_i, "adoption" => id, "adopted_from" => pv[:path]).merge(gen) }
          target.append([{ "op" => "begin", "tx" => tx, "universe" => universe["id"], "epoch" => universe["epoch"].to_i, "adoption" => id }.merge(gen),
                         *tagged, { "op" => "commit", "tx" => tx }])
        end
        Faults.check!(:adoption_rename, path: pv[:path])
        File.rename(pv[:path], kept)
        ledger_append(dir, { "id" => id, "state" => "done", "source_sha256" => pv[:digest], "transactions" => record["transactions"] })
        Log.warn("fallback adoption #{id}: #{fresh.size} transaction(s) from #{pv[:path]} adopted into universe #{universe['id']} by #{record['by']}") rescue nil
        { adopted: fresh.size, duplicates: pv[:ops].size - fresh.size, problems: pv[:problems], kept: kept, journal: target.path, id: id }
      end

      # Completes or abandons adoptions cut off part-way (a crash between
      # recording, journalling and renaming). Returns what was done.
      def self.finish_adoptions!(_root, universe, fallback_root)
        dir = universe_dir(fallback_root, universe)
        entries = ledger_entries(dir)
        open = entries.select { |e| e["state"] == "started" }.reject { |s| entries.any? { |e| e["id"] == s["id"] && e["state"] != "started" } }
        return [] if open.empty?

        journal = File.join(dir, JOURNAL_FILE)
        journalled = File.file?(journal) ? Journal.new(journal, fsync: false, create: false).records.map { |r| r["adoption"] }.compact.uniq : []
        open.map do |s|
          wanted = Array(s["transactions"])
          if wanted.empty? || journalled.include?(s["id"])
            File.rename(s["source"], s["kept"]) if File.exist?(s["source"]) && !File.exist?(s["kept"])
            ledger_append(dir, { "id" => s["id"], "state" => "done", "source_sha256" => s["source_sha256"], "transactions" => wanted, "resumed" => true })
            Log.warn("fallback adoption #{s['id']} was interrupted after journalling; completed") rescue nil
            [s["id"], :completed]
          else
            ledger_append(dir, { "id" => s["id"], "state" => "abandoned", "source_sha256" => s["source_sha256"] })
            Log.warn("fallback adoption #{s['id']} was interrupted before journalling; abandoned (the source is untouched)") rescue nil
            [s["id"], :abandoned]
          end
        end
      end

      # Administrator decision: keep a journal out of every universe's
      # recovery (renamed, never deleted; recorded in this universe's ledger).
      def self.set_aside!(root, universe, fallback_root, path, by: nil)
        path = File.expand_path(path)
        raise StorageError, "#{path} does not exist" unless File.file?(path)

        digest = OpenSSL::Digest::SHA256.file(path).hexdigest
        kept = "#{path}.set-aside-#{Time.now.utc.strftime('%Y%m%d%H%M%S')}"
        File.rename(path, kept)
        dir = universe_dir(fallback_root, universe)
        FileUtils.mkdir_p(dir, mode: 0o700)
        ledger_append(dir, { "id" => "aside-#{SecureRandom.hex(3)}", "state" => "set_aside", "source" => path, "kept" => kept,
                             "source_sha256" => digest, "by" => by || ENV["USER"] || "unknown", "universe" => universe["id"] })
        Log.warn("fallback journal #{path} set aside as #{kept} by #{by || ENV['USER']}") rescue nil
        { kept: kept, digest: digest, root: root }
      end

      # Tries to replay the fallback journal into primary storage (in order
      # with other writes, on the writer thread). Block receives true when the
      # fallback is empty again.
      def drain_fallback!(&done)
        return done&.call(true) unless @fallback_active

        job = -> { @mutex.synchronize { drain_fallback_locked } }
        return done&.call(job.call) unless @writer

        result = nil
        @writer.enqueue(label: "fallback drain", callback: ->(_e) { done&.call(result) }) { result = job.call }
      end

      private

      def setup_fallback(fallback_dir, legacy_dirs = [])
        @overlay = {} # path => [_, data or :deleted], durable in the fallback only
        @fallback_active = false
        @fallback_blocked = nil
        @fallback_survey = []
        return unless fallback_dir

        if @read_only
          @universe = FallbackJournal.read_universe(@root)
          @fallback_survey = FallbackJournal.survey(@root, @universe, fallback_dir, legacy_dirs)
          bad = FallbackJournal.blocking(@fallback_survey)
          @fallback_blocked = FallbackJournal.blocked_message(@root, bad) unless bad.empty?
          return
        end

        @universe = FallbackJournal.universe_of(@root)
        case FallbackJournal.relocation(@root, @universe)
        when :cloned
          Log.warn("#{@root} is a copy of universe #{@universe['id']} (still at #{@universe['data_dir']}); it becomes a universe of its own")
          @universe = FallbackJournal.split_clone!(@root, @universe)
        when :unknown
          # the original place can't be examined: only with nothing of this
          # id pending anywhere is it safe to become a universe of its own
          held = FallbackJournal.survey(@root, @universe, fallback_dir, legacy_dirs).select { |e| e[:status] == :relocated && e[:pending].positive? }
          unless held.empty?
            @fallback_survey = held
            @fallback_blocked = FallbackJournal.blocked_message(@root, held)
            @fallback = Journal.new(File.join(FallbackJournal.universe_dir(fallback_dir, @universe), JOURNAL_FILE), fsync: @fsync, create: false)
            return
          end
          Log.warn("#{@root} was opened at #{@universe['data_dir']} before, which can't be examined; it becomes a universe of its own")
          @universe = FallbackJournal.split_clone!(@root, @universe)
        end
        FallbackJournal.rename_legacy_dir!(@root, @universe, fallback_dir)
        FallbackJournal.finish_adoptions!(@root, @universe, fallback_dir)
        @fallback_survey = FallbackJournal.survey(@root, @universe, fallback_dir, legacy_dirs)
        bad = FallbackJournal.blocking(@fallback_survey)
        if FallbackJournal.relocation(@root, @universe) == :moved
          if bad.empty? && @fallback_survey.none? { |e| e[:status] == :relocated && e[:pending].positive? }
            from = @universe["data_dir"]
            @universe["data_dir"] = @root
            FallbackJournal.note!(@root, @universe, { "event" => "moved", "from" => from })
            Log.warn("universe #{@universe['id']} moved from #{from} to #{@root} (no pending fallback transactions)")
          else
            bad |= @fallback_survey.select { |e| e[:status] == :relocated && e[:pending].positive? }
          end
        end
        @fallback_blocked = FallbackJournal.blocked_message(@root, bad) unless bad.empty?
        dir = FallbackJournal.universe_dir(fallback_dir, @universe)
        begin
          FileUtils.mkdir_p(dir, mode: 0o700)
          o = FallbackJournal.read_owner(dir)
          own = o[:status] == :ok && o[:owner]["universe"] == @universe["id"] && o[:owner]["data_dir"] == @root &&
                FallbackJournal.current_generation?(@universe, o[:owner]["epoch"], o[:owner]["generation"])
          # an empty directory is (re)owned; one holding anything else is
          # left exactly as it is for the administrator
          FallbackJournal.write_owner(dir, @root, @universe) if !own && @fallback_survey.none? { |e| e[:dir] == dir && (e[:pending].positive? || e[:problems].any?) }
          if @fallback_blocked.nil? && File.expand_path(@universe["fallback_dir"].to_s) != File.expand_path(fallback_dir)
            @universe["fallback_dir"] = File.expand_path(fallback_dir)
            FallbackJournal.write_universe(@root, @universe)
          end
        rescue SystemCallError => e
          Log.warn("fallback journal directory #{dir} unavailable: #{e.message}")
        end
        @fallback = Journal.new(File.join(dir, JOURNAL_FILE), fsync: @fsync)
      end

      def fallback_commit_locked(ops)
        raise StorageError, "storage is read-only here" if @read_only

        id = "fb-#{Process.pid}-#{Time.now.to_i}-#{@tx_seq += 1}"
        u = @universe["id"]
        ep = @universe["epoch"].to_i
        gen = @universe["generation"] ? { "generation" => @universe["generation"] } : {}
        journalled = ops.map do |o|
          tagged = o.merge("tx" => id, "universe" => u, "epoch" => ep).merge(gen)
          o["op"] == "write" ? tagged.merge("sha" => Journal.digest(o["data"])) : tagged
        end
        begin
          @fallback.append([{ "op" => "begin", "tx" => id, "universe" => u, "epoch" => ep }.merge(gen), *journalled, { "op" => "commit", "tx" => id }])
        rescue StandardError => e
          fail_with(StorageError.new("primary and fallback storage both failed: #{e.message}"))
        end
        stage_overlay(ops)
        @fallback_active = true
        @last_error = nil
        @metrics.increment("storage.fallback_commits")
        ops.size
      end

      # Applies every fallback transaction to the primary, in order. Returns
      # true when the fallback is empty again. Damage or anything not tagged
      # with this universe and epoch stops it (and is never truncated away).
      def drain_fallback_locked
        pending, problems = @fallback.pending_with_report
        foreign = pending.flatten.any? { |o| o["universe"] != @universe["id"] || !FallbackJournal.current_generation?(@universe, o["epoch"], o["generation"]) }
        if foreign || problems.any?
          @fallback_blocked ||= "the fallback journal #{@fallback.path} holds #{foreign ? 'operations of another universe or epoch' : "damage (#{problems.first})"}; " \
                                "it is kept as it is for the administrator (--fallback-status)"
          return false
        end
        pending.each { |ops| primary_commit_locked(ops) }
        @fallback.truncate!
        @overlay.clear
        @fallback_active = false
        Log.warn("primary storage recovered; #{pending.size} fallback transaction(s) replayed") unless pending.empty?
        true
      rescue StorageError, SystemCallError, IOError
        false
      end

      def stage_overlay(ops)
        ops.each { |o| @overlay[o["path"]] = [0, o["op"] == "write" ? o["data"] : :deleted] }
      end
    end
  end
end
