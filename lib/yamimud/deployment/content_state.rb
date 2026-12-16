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
      def begin!(layout, id:, mode:, content_dir:, lock_path:, packs:, release_id:, digest:, pins:)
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
                         "pins" => pins, "created_at" => Time.now.utc.iso8601 })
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
      def commit!(layout, remove: nil)
        doc = read(layout)
        return false unless doc && %w[applied committing].include?(doc["state"])

        doc = write!(layout, doc.merge("state" => "committing")) if doc["state"] == "applied"
        prevs = doc["mode"] == "copy" ? Array(doc["swapped"]).map { |n| File.join(doc["content_dir"].to_s, "#{n}#{SUFFIX_PREV}") } : []
        write!(layout, doc.merge("state" => "committed", "committed_at" => Time.now.utc.iso8601))
        archive!(layout)
        del = -> { prevs.each { |d| Manifest.remove_tree!(d) if File.exist?(d) } }
        remove ? remove.call(del) : del.call
        true
      end

      # Moves a finished record (and its backup) out of the way, into
      # content_tx/<dep>/record.json.
      def archive!(layout)
        doc = read(layout) or return
        dir = layout.safe_join!(layout.content_tx_dir, doc["id"].to_s)
        FileUtils.mkdir_p(dir, mode: 0o700)
        AtomicFile.write(File.join(dir, "record.json"), JSON.pretty_generate(doc), fsync: true)
        FileUtils.rm_f(File.join(dir, "content.lock.prev")) if doc["state"] == "committed"
        FileUtils.rm_f(layout.content_tx_path)
      end
    end
  end
end
