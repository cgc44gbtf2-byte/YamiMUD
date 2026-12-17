# frozen_string_literal: true

module YamiMUD
  module Deployment
    # The durable half of a content transaction (Content::Transaction is the
    # in-process half). Everything needed to put the content back exactly as
    # it was is on disk before the first change, and stays there until the
    # deployment has passed its whole health verification window:
    #
    #   deployment/engine/content_tx.json      the record (below)
    #   deployment/engine/content_tx/<dep>/    the previous content.lock
    #   <content_dir>/<pack>.deploy-prev       previous pack files (copy mode)
    #
    # (1.0.3) A commit keeps that material as the deployment's undo record
    # (content_tx/<dep>/content.lock.prev, <content_dir>/.yamimud-undo/<dep>/
    # <pack>), so a later rollback past a completed deployment can put its
    # content and pins back too (ContentUndo). The newest UNDO_KEEP are kept.
    #
    # Record states:
    #   preparing   nothing changed yet (a crash here changes nothing)
    #   applied     pins written and, in copy mode, packs swapped
    #   committing  verification passed; removing the rollback material
    #               (never reverted from here: only finished)
    #   committed   verification passed: the rollback material is removed
    #   reverted    files and pins are back as they were
    #   revert_failed  something couldn't be put back: an administrator must
    #               look (the server is not started with mixed content)
    #
    # revert! and commit! need no engine (the supervisor and the server's
    # pre-boot recovery both use them) and are idempotent: running them
    # again after an interruption finishes the job.
    module ContentState
      SUFFIX_NEXT = ".deploy-next"
      SUFFIX_PREV = ".deploy-prev"
      OPEN = %w[preparing applied].freeze
      UNDO_DIR = ".yamimud-undo"
      UNDO_KEEP = 5

      module_function

      def read(layout)
        doc = JSON.parse(File.read(layout.content_tx_path))
        doc.is_a?(Hash) ? doc : nil
      rescue Errno::ENOENT, JSON::ParserError
        nil
      end

      def open?(layout) = OPEN.include?(read(layout)&.dig("state"))

      def write!(layout, doc)
        layout.ensure_engine_directories!
        doc["updated_at"] = Time.now.utc.iso8601
        AtomicFile.write(layout.content_tx_path, JSON.pretty_generate(doc), fsync: true)
        doc
      end

      # Starts a transaction: records the previous pins (copied aside) and
      # the plan, before anything changes.
      def begin!(layout, id:, mode:, content_dir:, lock_path:, packs:, release_id:, digest:, pins:, previous_release: nil, kind: "deployment")
        if (cur = read(layout)) && OPEN.include?(cur["state"]) && cur["id"] != id
          raise Error, "content transaction #{cur['id']} is still #{cur['state']}; it must be reverted or committed first"
        end

        dir = layout.safe_join!(layout.content_tx_dir, id)
        FileUtils.mkdir_p(dir, mode: 0o700)
        had = File.file?(lock_path)
        backup = File.join(dir, "content.lock.prev")
        FileUtils.cp(lock_path, backup, preserve: true) if had && !File.file?(backup)
        write!(layout, { "id" => id, "state" => "preparing", "mode" => mode, "content_dir" => content_dir,
                         "lock_path" => lock_path, "had_lock" => had, "pins_backup" => had ? backup : nil,
                         "packs" => packs, "swapped" => [], "release_id" => release_id, "digest" => digest,
                         "pins" => pins, "previous_release" => previous_release, "kind" => kind,
                         "created_at" => Time.now.utc.iso8601 })
      end

      def note!(layout, changes)
        doc = read(layout) or return nil
        write!(layout, doc.merge(changes))
      end

      # Puts files and pins back. Returns [ok, detail].
      def revert!(layout, reason: nil)
        doc = read(layout)
        return [true, "no content transaction"] unless doc
        # committing: verification passed and its rollback material is
        # being removed; the new content is the content now (finish it)
        if doc["state"] == "committing"
          commit!(layout)
          return [true, "already verified and committed"]
        end
        return [true, "already #{doc['state']}"] unless OPEN.include?(doc["state"]) || doc["state"] == "revert_failed"

        problems = []
        if doc["mode"] == "copy"
          cd = doc["content_dir"].to_s
          Array(doc["packs"]).each do |name|
            next unless Content::Loader::NAME_PATTERN.match?(name.to_s)

            dst = File.join(cd, name)
            prev = File.join(cd, "#{name}#{SUFFIX_PREV}")
            begin
              if File.directory?(prev)
                Manifest.remove_tree!(dst) if File.exist?(dst)
                File.rename(prev, dst)
              elsif Array(doc["swapped"]).include?(name) && !Array(doc["restored"]).include?(name)
                # swapped in, and its previous files are gone: can't be put back
                problems << "#{name}: its previous files (#{File.basename(prev)}) are missing"
                next
              end
              doc["restored"] = (Array(doc["restored"]) | [name]) if Array(doc["swapped"]).include?(name)
              write!(layout, doc)
              Manifest.remove_tree!(File.join(cd, "#{name}#{SUFFIX_NEXT}")) if File.exist?(File.join(cd, "#{name}#{SUFFIX_NEXT}"))
            rescue SystemCallError => e
              problems << "#{name}: #{e.message}"
            end
          end
        end
        begin
          if doc["had_lock"] && doc["pins_backup"] && File.file?(doc["pins_backup"])
            AtomicFile.write(doc["lock_path"], File.read(doc["pins_backup"]), fsync: true)
          elsif !doc["had_lock"]
            FileUtils.rm_f(doc["lock_path"])
          else
            problems << "the previous content.lock copy is missing"
          end
        rescue SystemCallError => e
          problems << "content.lock: #{e.message}"
        end
        state = problems.empty? ? "reverted" : "revert_failed"
        write!(layout, doc.merge("state" => state, "reverted_at" => Time.now.utc.iso8601, "reason" => reason,
                                 "problems" => problems))
        archive!(layout) if state == "reverted"
        [problems.empty?, problems.empty? ? "content and pins restored (#{Array(doc['packs']).join(', ')})" : problems.join("; ")]
      end

      # Verification passed: the previous files and pins are no longer
      # needed. Only an applied transaction is committed.
      # Crash-safe: "committing" is recorded first (from then on it is never
      # reverted, only finished), then the rollback material is removed.
      # remove: how to delete the previous trees (a background thread on the
      # server; inline elsewhere).
      def commit!(layout, remove: nil, keep: UNDO_KEEP)
        doc = read(layout)
        return false unless doc && %w[applied committing].include?(doc["state"])

        doc = write!(layout, doc.merge("state" => "committing")) if doc["state"] == "applied"
        undo = retain_undo!(doc)
        write!(layout, doc.merge("state" => "committed", "committed_at" => Time.now.utc.iso8601, "undo" => undo))
        archive!(layout)
        prune_undo!(layout, keep: keep, remove: remove)
        true
      end

      # The previous pack files (copy mode), moved out of the way into the
      # content directory's undo area (a rename: same filesystem), and the
      # previous pins (already in content_tx/<dep>/). Idempotent.
      def retain_undo!(doc)
        packs = {}
        problems = []
        if doc["mode"] == "copy"
          cd = doc["content_dir"].to_s
          dir = File.join(cd, UNDO_DIR, doc["id"].to_s)
          Array(doc["swapped"]).each do |n|
            next unless Content::Loader::NAME_PATTERN.match?(n.to_s)

            prev = File.join(cd, "#{n}#{SUFFIX_PREV}")
            dst = File.join(dir, n)
            begin
              if File.directory?(prev)
                FileUtils.mkdir_p(dir, mode: 0o700)
                Manifest.remove_tree!(dst) if File.exist?(dst)
                File.rename(prev, dst)
              end
              packs[n] = dst if File.directory?(dst)
            rescue SystemCallError => e
              problems << "#{n}: #{e.message}"
              Manifest.remove_tree!(prev) if File.exist?(prev) # (never left where the next deployment would trip on it)
            end
          end
        end
        { "packs" => packs, "pins" => doc["had_lock"] ? doc["pins_backup"] : nil, "had_lock" => doc["had_lock"] ? true : false,
          "problems" => problems, "kept_at" => Time.now.utc.iso8601 }
      end

      # Committed records with undo material, newest first.
      def committed_records(layout)
        Dir.glob(File.join(layout.content_tx_dir, "*", "record.json")).filter_map do |f|
          d = JSON.parse(File.read(f))
          d.merge("_path" => f) if d.is_a?(Hash) && d["state"] == "committed"
        rescue JSON::ParserError, SystemCallError
          nil
        end.sort_by { |d| d["committed_at"].to_s }.reverse
      end

      # Keeps the undo material of the newest `keep` committed transactions.
      def prune_undo!(layout, keep: UNDO_KEEP, remove: nil)
        old = committed_records(layout).select { |d| d["undo"] && !d.dig("undo", "pruned_at") }.drop(keep.to_i.clamp(1, 100))
        return if old.empty?

        dels = []
        old.each do |d|
          dels.concat(d.dig("undo", "packs").to_h.values)
          dels << File.join(d["content_dir"].to_s, UNDO_DIR, d["id"].to_s) if d["mode"] == "copy"
          FileUtils.rm_f(d.dig("undo", "pins").to_s) if d.dig("undo", "pins")
          AtomicFile.write(d["_path"], JSON.pretty_generate(d.except("_path").merge("undo" => d["undo"].merge("pruned_at" => Time.now.utc.iso8601))),
                           fsync: true)
        end
        del = -> { dels.uniq.each { |p| Manifest.remove_tree!(p) if File.exist?(p) } }
        remove ? remove.call(del) : del.call
      rescue SystemCallError => e
        Log.warn("content undo retention: #{e.message}")
      end

      # Moves a finished record (and its backup) out of the way, into
      # content_tx/<dep>/record.json.
      def archive!(layout)
        doc = read(layout) or return
        dir = layout.safe_join!(layout.content_tx_dir, doc["id"].to_s)
        FileUtils.mkdir_p(dir, mode: 0o700)
        AtomicFile.write(File.join(dir, "record.json"), JSON.pretty_generate(doc), fsync: true)
        FileUtils.rm_f(layout.content_tx_path)
      end
    end
  end
end
