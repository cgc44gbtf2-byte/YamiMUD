# frozen_string_literal: true

module YamiMUD
  module Deployment
    # What a starting server checks before it opens the world (called from
    # Engine#boot! after the storage journal is replayed and before any
    # schema migration or content pack load), when deployments are enabled:
    #
    #   1. migrations: a migration that isn't finished blocks the start
    #      (Migration.gate!); one interrupted before the old server stopped
    #      (the data unchanged) is recorded as failed;
    #   2. a release whose data needs migrating is never migrated by an
    #      ordinary start under deployment management (that is the
    #      supervisor's maintenance; deployment.allow_startup_migration: true
    #      restores the 1.0.0 behaviour);
    #   3. content: an open content transaction is kept only when this
    #      start is the one the deployment asked for (its copyover, or the
    #      restart into the activated release, or the migrated release's
    #      start); otherwise (a crash, a rollback, an interrupted copyover)
    #      the previous pack files and pins are put back before any pack
    #      loads. A transaction that can't be reverted blocks the start: the
    #      server never runs with mixed content.
    #
    # Raises Migration::Blocked (bin/yamimud exits 78; the supervisor stops
    # for an administrator instead of restarting) when the start must not
    # proceed. Returns notes for the log.
    module Recovery
      EXIT_BLOCKED = 78

      module_function

      def pre_boot!(engine)
        config = engine.config
        return [] unless config["deployment.enabled"]

        layout = Layout.new(config)
        layout.ensure_engine_directories!
        notes = []
        running = layout.running_release_id
        doc = Migration.gate!(layout, running_release: running)
        if doc && Migration::ENGINE_STATES.include?(doc["state"]) && running != doc["release_id"]
          Migration.transition!(layout.engine_migration_path, doc, "failed",
                                "interrupted at #{doc['state']} before the server stopped; the data was not migrated")
          notes << "migration #{doc['id']} was interrupted before the data changed; recorded as failed"
        end
        check_schema!(engine, config, doc)
        if (n = interrupted_rollback!(engine, layout))
          notes << n
        end
        notes.concat(content!(engine, layout, running))
        if (n = interrupted_link!(engine, layout, running))
          notes << n
        end
        notes.each { |n| Log.warn("deployment recovery: #{n}") }
        notes
      end

      def check_schema!(engine, config, migration)
        schema = Migrator.new(engine.store).schema
        return if schema >= Migrator::CURRENT || config["deployment.allow_startup_migration"]
        return if migration && %w[starting verifying].include?(migration["state"]) # (already migrated by the supervisor)

        raise Migration::Blocked, "the data is schema #{schema} and this release needs #{Migrator::CURRENT}: under deployment " \
                                  "management a migration runs only through maintenance (update apply --approve-migration), " \
                                  "with a verified backup. (deployment.allow_startup_migration: true migrates at start, as 1.0.0 did.)"
      end

      # (1.0.4) A manual rollback interrupted before it finished: its
      # journal entry (category "rollback") and, past completed
      # deployments, its own content transaction (kind "rollback"). The
      # link decides, never the transaction alone:
      #   - current is the target: the rollback took effect, so its content
      #     and pins stay; it is finished (content committed, records marked
      #     undone, last known good, journal rolled_back);
      #   - current is where it started: it never took effect, so its
      #     content is reverted and it is recorded failed;
      #   - anything else: an administrator decides (the server doesn't
      #     start with content that may not match its code).
      # In-process, a link move the activator began (pointer rolling_back)
      # is completed first; a supervisor does that before it starts the
      # server. A hot-booted rollback continuing in its copyover is left
      # to the deployment checks.
      def interrupted_rollback!(engine, layout)
        j = Journal.new(layout).current
        rb = j if j && j["category"] == "rollback"
        ct = ContentState.read(layout)
        ct = nil unless ct && ct["kind"] == "rollback" && ContentState::OPEN.include?(ct["state"])
        return nil unless rb || ct

        id = (ct || rb)["id"]
        rb = nil if rb && rb["id"] != id
        copy_dep = engine.instance_variable_get(:@copyover_state)&.dig("deployment", "id")
        return nil if rb && ct.nil? && copy_dep == id

        target = ct ? ct["release_id"] : rb.dig("target", "release_id")
        from = ct ? ct["previous_release"] : rb["previous_release"]
        act = Activator.new(engine.config, layout)
        p = act.pointer
        unless ENV["YAMIMUD_SUPERVISOR_PID"].to_i.positive?
          act.recover! if p["state"] == "rolling_back" && p["rollback_to"] == target
        end
        cur = layout.current_release_id
        journal = Journal.new(layout)
        if target && cur == target
          ContentUndo.finish!(layout, id: id, keep: (engine.config["deployment.release_retention"] || ContentState::UNDO_KEEP).to_i.clamp(2, 50)) if ct
          lkg = ContentUndo.record_target!(act, layout, target)
          if rb
            journal.append_log(id, lkg)
            journal.finalize!(outcome: "rolled_back", detail: "Rolled back from #{from || 'unknown'} to #{target}; interrupted after the link " \
                                                              "moved, completed at start#{ct ? ' (content and pins kept with it)' : ''}")
          end
          "rollback #{id} to #{target} was interrupted after the link moved: completed (#{lkg})"
        elsif cur == from
          detail = "no content transaction"
          if ct
            ok, detail = ContentState.revert!(layout, reason: "rollback #{id} interrupted before the link moved")
            raise Migration::Blocked, "rollback #{id} was interrupted and its content could not be put back: #{detail}" unless ok
          end
          journal.finalize!(outcome: "failed", detail: "Rollback to #{target} interrupted before the link moved; nothing changed (content: #{detail})") if rb
          "rollback #{id} to #{target} was interrupted before the link moved: undone (#{detail})"
        else
          raise Migration::Blocked, "rollback #{id} (#{from || '?'} -> #{target || '?'}) was interrupted with current at #{cur || '(none)'}: " \
                                    "an administrator must check the release link, packs and content.lock"
        end
      end

      def content!(engine, layout, running)
        ct = ContentState.read(layout)
        return [] unless ct

        if ct["state"] == "revert_failed"
          raise Migration::Blocked, "content transaction #{ct['id']} could not be put back (#{Array(ct['problems']).join('; ')}); " \
                                    "restore the packs and content.lock by hand, then remove #{layout.content_tx_path}"
        end
        return [] unless ContentState::OPEN.include?(ct["state"])

        if ct["state"] == "applied" && Activator.confirmed?(layout, ct["id"])
          # (1.0.3) verified and recorded as last known good, then
          # interrupted before the commit: finish the commit, never revert
          ContentState.commit!(layout)
          return ["content transaction #{ct['id']} was verified (last known good); its commit was finished"]
        end

        keep, why = keep?(engine, layout, ct, running)
        return ["content transaction #{ct['id']} continues (#{why})"] if keep

        ok, detail = ContentState.revert!(layout, reason: "open at server start: #{why}")
        raise Migration::Blocked, "content transaction #{ct['id']} could not be reverted at start: #{detail}" unless ok

        ["content transaction #{ct['id']} reverted before loading packs (#{why}): #{detail}"]
      end

      # Is this start the one the content transaction's deployment asked for?
      def keep?(engine, layout, ct, running)
        ok, why = continuing?(layout, ct["id"], running, engine.instance_variable_get(:@copyover_state)&.dig("deployment", "id"))
        return [true, why] if ok

        j = Journal.new(layout).current
        [false, j && j["id"] == ct["id"] ? "the deployment #{j['state']} was interrupted" : "no deployment is continuing it"]
      end

      # Is this process the start deployment `dep_id` asked for: its
      # copyover (copyover_dep: the deployment the copyover carried), the
      # restart into the activated release, or the migrated release's
      # start? Anything else that finds the deployment in flight (a crash,
      # a power loss during the verification window) means it was
      # interrupted: it is never verified again as if nothing happened.
      def continuing?(layout, dep_id, running, copyover_dep)
        return [true, "copyover of its deployment"] if copyover_dep && copyover_dep == dep_id

        j = Journal.new(layout).current
        if j && j["id"] == dep_id && j["restart_pending"] && running && running == j.dig("target", "release_id")
          return [true, "the restart into #{running} it asked for"]
        end
        mig = Migration.current(layout)
        if mig && mig["id"] == dep_id && %w[starting verifying].include?(mig["state"]) && running == mig["release_id"]
          return [true, "the migrated release's start"]
        end

        [false, "interrupted"]
      end

      # In-process mode (no supervisor, no sandbox): a deployment found in
      # flight that this start doesn't continue had its link moved: put it
      # back now, before any pack loads (release-mode content follows the
      # link). Under a supervisor, the supervisor does this before it
      # starts the server.
      def interrupted_link!(engine, layout, running)
        return nil if ENV["YAMIMUD_SUPERVISOR_PID"].to_i.positive? || Security::Landlock.active?

        j = Journal.new(layout).current
        return nil unless j && Journal::IN_FLIGHT_STATES.include?(j["state"])
        return nil if Activator.confirmed?(layout, j["id"]) # (1.0.3: verified; only its finalization was interrupted)
        return nil if continuing?(layout, j["id"], running, engine.instance_variable_get(:@copyover_state)&.dig("deployment", "id")).first

        act = Activator.new(engine.config, layout)
        p = act.pointer
        return nil unless %w[activating activated].include?(p["state"]) && p["deployment"] == j["id"]

        res = act.restore!(deployment: j["id"], reason: "interrupted during #{j['state']}")
        "deployment #{j['id']} was interrupted while #{j['state']}: current put back to #{res['release_id'] || '(none)'}"
      end
    end
  end
end
