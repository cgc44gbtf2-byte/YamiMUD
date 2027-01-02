# frozen_string_literal: true

module YamiMUD
  module Deployment
    # Content for a rollback past completed deployments.
    #
    # A rollback moves `current` back to an older release. The content
    # that goes with it is not only a matter of the link: copy-mode packs
    # live outside the releases, and content.lock (the approved pins) is
    # production data. Before 1.0.3 a rollback after a completed deployment
    # left both as the newer deployment had made them: old code with new
    # content, or packs that no longer matched their pins.
    #
    # ContentUndo traces the completed deployments from the current
    # release back to the target (each committed content transaction
    # records the release it went from and to; deployments without one
    # changed no content), and plans the content and pins as they were
    # before the oldest of them. It refuses, with the reason, when:
    #
    #   - a content transaction on the way can't be followed (recorded
    #     before 1.0.3, without the release it replaced);
    #   - a needed undo record was pruned (ContentState::UNDO_KEEP);
    #   - a pack was changed since its deployment (a builder's edit is
    #     never overwritten silently);
    #   - after the rollback, a pinned pack would not match its pin.
    #
    # The plan is applied as a content transaction of the rollback itself
    # (ContentState), so a rollback that fails puts this back too.
    module ContentUndo
      module_function

      def content_dir(config) = File.expand_path(config.path_for("game.content_dir").to_s)

      # "release" when game.content_dir is inside the `current` link (the
      # content follows the link), else "copy".
      def mode(config, layout)
        cd = content_dir(config)
        link = File.expand_path(layout.current_link)
        cd == link || cd.start_with?("#{link}/") ? "release" : "copy"
      end

      # Configured packs that a release does not have: with them it would not
      # start. (In copy mode packs do not come with the release.) (1.1.5)
      def packs_missing(config, layout, release_id)
        return [] unless mode(config, layout) == "release"

        dir = content_dir(config).sub(File.expand_path(layout.current_link)) { File.expand_path(layout.release_path(release_id)) }
        Array(config["game.content_packs"]).map(&:to_s).reject { |n| File.file?(File.join(dir, n, "pack.rb")) }
      end

      # As Content::Transaction#pins_enforced?: required, or auto with a lock.
      def pinning?(config)
        m = config["game.content_pinning"].to_s
        m == "required" || (m != "off" && File.file?(Content::Pinning.lock_path(config)))
      end

      def read_lock(path)
        doc = JSON.parse(File.read(path))
        doc.is_a?(Hash) ? doc : nil
      rescue Errno::ENOENT, JSON::ParserError
        nil
      end

      # Returns {"ok", "steps" => [records, newest first], "packs" =>
      # {name => {"dir" => undo dir or nil, "pin" => entry or nil}},
      # "problems" => [...], "mode"}.
      def plan(config:, layout:, journal:, from:, to:)
        md = mode(config, layout)
        # (a rollback's own record leads forward again: never followed; the
        # records a committed rollback undid count as undone even if it
        # stopped before marking them)
        all = ContentState.committed_records(layout)
        undone = all.select { |d| d["kind"] == "rollback" }.flat_map { |d| Array(d["undoes"]) }
        records = all.reject { |d| d["undone_by"] || d["kind"] == "rollback" || undone.include?(d["id"]) }
        history = journal.history(limit: 200)
        steps = []
        problems = []
        r = from
        seen = {}
        while r != to
          break problems << "a loop in the deployment history at #{r}" if seen[r]

          seen[r] = true
          rec = records.find { |d| d["release_id"] == r && !steps.include?(d) }
          if rec
            if rec["previous_release"].to_s.empty?
              problems << "content transaction #{rec['id']} (to #{r}) doesn't record the release it replaced (made before 1.0.3)"
              break
            end
            steps << rec
            r = rec["previous_release"]
            next
          end
          dep = history.find do |h|
            h["state"] == "healthy" && h.dig("target", "release_id") == r && h["category"] != "rollback" &&
              !records.any? { |d| d["id"] == h["id"] }
          end
          # no deployment (and no content transaction) brought r here: no
          # evidence that any content changed on the way; what matters then
          # is that every pin matches the content after the rollback
          # (checked below)
          break unless dep && dep["previous_release"]

          r = dep["previous_release"] # (a deployment that changed no content)
        end

        packs = {}
        current_pins = read_lock(Content::Pinning.lock_path(config))
        cd = content_dir(config)
        newest_after = {}
        steps.each do |rec| # newest first: the oldest step's "before" wins
          undo = rec["undo"]
          if undo.nil? || undo["pruned_at"]
            problems << "the undo record of #{rec['id']} was #{undo ? 'pruned' : 'not kept'} (only the newest #{ContentState::UNDO_KEEP} are kept)"
            next
          end
          prev_lock = undo["had_lock"] ? read_lock(undo["pins"].to_s) : { "packs" => {} }
          problems << "the previous content.lock of #{rec['id']} is missing" if prev_lock.nil?
          Array(rec["packs"]).each do |n|
            newest_after[n] ||= rec.dig("pins", n, "sha256")
            dir = undo.dig("packs", n)
            if rec["mode"] == "copy" && Array(rec["swapped"]).include?(n) && !(dir && File.directory?(dir))
              problems << "#{n}: the files #{rec['id']} replaced are missing from its undo record"
            end
            packs[n] = { "dir" => rec["mode"] == "copy" ? dir : nil, "pin" => prev_lock&.dig("packs", n), "from" => rec["id"] }
          end
        end

        # never over a builder's edit: each pack must still be what its
        # newest deployment installed
        if md == "copy"
          newest_after.each do |n, sha|
            have = File.directory?(File.join(cd, n)) ? Content::Pinning.digest(File.join(cd, n)).first : nil
            problems << "#{n} was changed since it was deployed (edited by hand or in the Studio?): not overwritten" if sha && have != sha
          end
        end

        # after the rollback, every pinned pack must match its pin
        if pinning?(config) && problems.empty?
          lock_after = (current_pins || { "packs" => {} })["packs"].dup
          packs.each { |n, p| p["pin"] ? lock_after[n] = p["pin"] : lock_after.delete(n) }
          Array(config["game.content_packs"]).map(&:to_s).each do |n|
            pin = lock_after[n] or next
            dir = if md == "release" then File.join(layout.release_path(to), "content", n)
                  elsif packs.dig(n, "dir") then packs[n]["dir"]
                  else File.join(cd, n)
                  end
            have = File.directory?(dir) ? Content::Pinning.digest(dir).first : nil
            problems << "#{n}: the content #{to} would run doesn't match its pin" if have != pin["sha256"]
          end
        end
        { "ok" => problems.empty?, "steps" => steps.map { |s| s.except("_path") }, "packs" => packs, "problems" => problems,
          "mode" => md, "from" => from, "to" => to }
      end

      # Applies a plan as the rollback's own content transaction. Returns
      # [ok, detail]; on failure everything is already put back.
      def apply!(config:, layout:, plan:, id:)
        return [true, "no content changes to put back"] if plan["packs"].empty?

        cd = content_dir(config)
        lock_path = Content::Pinning.lock_path(config)
        names = plan["packs"].keys.sort
        ContentState.begin!(layout, id: id, mode: plan["mode"], content_dir: cd, lock_path: lock_path, packs: names,
                                    release_id: plan["to"], digest: nil, pins: nil, previous_release: plan["from"], kind: "rollback")
        begin
          if File.file?(lock_path) || plan["packs"].values.any? { |p| p["pin"] }
            lock = read_lock(lock_path) || { "version" => 1, "packs" => {} }
            plan["packs"].each { |n, p| p["pin"] ? lock["packs"][n] = p["pin"] : lock["packs"].delete(n) }
            lock["pinned_at"] = Time.now.utc.iso8601
            AtomicFile.write(lock_path, JSON.pretty_generate(lock), fsync: true)
          end
          swapped = []
          if plan["mode"] == "copy"
            names.each do |n|
              src = plan.dig("packs", n, "dir") or next
              nxt = File.join(cd, "#{n}#{ContentState::SUFFIX_NEXT}")
              Manifest.remove_tree!(nxt) if File.exist?(nxt)
              FileUtils.cp_r(src, nxt)
              Manifest.thaw_tree!(nxt)
            end
            names.each do |n|
              next unless plan.dig("packs", n, "dir")

              dst = File.join(cd, n)
              prev = File.join(cd, "#{n}#{ContentState::SUFFIX_PREV}")
              Manifest.remove_tree!(prev) if File.exist?(prev)
              File.rename(dst, prev) if File.directory?(dst)
              File.rename(File.join(cd, "#{n}#{ContentState::SUFFIX_NEXT}"), dst)
              swapped << n
              ContentState.note!(layout, "swapped" => swapped.dup)
              Faults.crash_point!("rollback:swapped:#{n}")
            end
          end
          ContentState.note!(layout, "state" => "applied", "applied_at" => Time.now.utc.iso8601,
                                     "undoes" => plan["steps"].map { |s| s["id"] })
          [true, "content and pins of #{names.join(', ')} put back as before #{plan['steps'].map { |s| s['id'] }.join(', ')}"]
        rescue StandardError => e
          ok, detail = ContentState.revert!(layout, reason: "rollback content failed: #{e.message}")
          [false, "#{e.message}#{ok ? '' : " (and putting it back failed: #{detail})"}"]
        end
      end

      # After a rollback took effect: last known good follows it when the
      # target was verified before (or is the baseline), so an automatic
      # rollback later never goes "back" to the release rolled away from.
      # Returns a note for the log.
      def record_target!(activator, layout, target)
        reg = activator.registry(target)
        return "#{target} was never verified here: last known good left as #{activator.last_known_good&.dig('release_id') || '-'}" unless reg && (reg["verified"] || reg["baseline"])

        f = Activator.release_facts(layout.release_path(target))
        # (no deployment id: a rollback is not a verified deployment)
        activator.record_last_known_good!(release_id: target, version: f["version"], commit: reg["commit"], schema: f["schema"])
        "last known good is #{target} again (verified before)"
      rescue Errno::EACCES, Errno::EPERM
        # A sandboxed server may not write the supervisor's records;
        # the supervisor recorded it when it moved the link (Activator#handle).
        # Failing here left the rollback unfinished and every later
        # deployment refused.
        "last known good is the supervisor's to record (now #{activator.last_known_good&.dig('release_id') || '-'})"
      end

      # The rollback took effect: its content transaction is committed and
      # the records it undid are marked, so they are never undone twice.
      def finish!(layout, id:, keep: ContentState::UNDO_KEEP)
        doc = ContentState.read(layout)
        return unless doc && doc["id"] == id

        undone = Array(doc["undoes"])
        ContentState.commit!(layout, keep: keep)
        undone.each do |dep|
          path = layout.safe_join!(layout.content_tx_dir, dep, "record.json")
          rec = JSON.parse(File.read(path))
          AtomicFile.write(path, JSON.pretty_generate(rec.merge("undone_by" => id, "undone_at" => Time.now.utc.iso8601)), fsync: true)
        rescue Errno::ENOENT, JSON::ParserError
          nil
        end
      end
    end
  end
end
