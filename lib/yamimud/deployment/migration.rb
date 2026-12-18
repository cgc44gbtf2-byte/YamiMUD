# frozen_string_literal: true

module YamiMUD
  module Deployment
    # The durable state machine of a data migration (a release that changes
    # the data schema). Every state is written (fsynced) before the step it
    # names begins, so an interruption at any point (a crash, a power loss,
    # a killed supervisor) is found and either resumed safely or stopped
    # for an administrator:
    #
    #   engine (deployment/engine/migration.json), the old release running:
    #     pending        approved (bound to the validated digest) and accepted
    #     preparing      maintenance announced, new logins refused, countdown
    #     quiescing      everything saved, the server stops; the request goes
    #                    to the supervisor
    #   supervisor (deployment/supervisor/migration.json), server stopped:
    #     backing_up     a backup of the final data (nothing can change it any
    #                    more: no progress made before the stop is outside it),
    #                    checked (fsck) and recorded as verified. Always:
    #                    migrations need it whatever deployment.require_backup
    #                    says. No verified backup, no migration.
    #     activating     the release becomes `current` (idempotent)
    #     migrating      the candidate's own bin/yamimud --migrate; each schema
    #                    step is one journalled transaction, so running it
    #                    again continues where it stopped (skipped when the
    #                    schema doesn't change)
    #     expanding      (1.0.10) the candidate's own bin/yamimud --expand-seeds
    #                    --apply for the approved world expansions: validated
    #                    (a copy booted), backed up and verified, applied in
    #                    one transaction; running it again is a no-op
    #     validating     the migrated data is checked (fsck, schema; with
    #                    expansions, --expand-seeds --verify: nothing pending
    #                    and a copy of the world boots cleanly) before anyone
    #                    can connect
    #     starting       the migrated release is started
    #     verifying      its health verification window
    #     completed      verified: last known good
    #     failed         stopped before the data changed: the previous
    #                    release runs again on unchanged data
    #     intervention_required  the data may have changed and safe automatic
    #                    recovery can't be guaranteed: nothing starts until an
    #                    administrator decides (never an automatic downgrade or
    #                    restore of a backup, never discarded progress)
    #
    # (Backing up comes after quiescing on purpose: a backup taken while
    # players still play would leave out what they did before the stop.)
    module Migration
      ENGINE_STATES = %w[pending preparing quiescing].freeze
      SUPERVISOR_STATES = %w[backing_up activating migrating expanding validating starting verifying].freeze
      FINAL = %w[completed failed intervention_required].freeze
      STATES = (ENGINE_STATES + SUPERVISOR_STATES + FINAL).freeze
      # The data may differ from what the previous release expects.
      DATA_TOUCHED = %w[migrating expanding validating starting verifying].freeze

      class Blocked < Error; end

      module_function

      def read(path)
        doc = JSON.parse(File.read(path))
        doc.is_a?(Hash) ? doc : nil
      rescue Errno::ENOENT, JSON::ParserError
        nil
      end

      # The migration as it stands: the supervisor's record supersedes the
      # engine's for the same migration.
      def current(layout)
        sup = read(layout.supervisor_migration_path)
        eng = read(layout.engine_migration_path)
        return eng if sup.nil?
        return sup if eng.nil? || eng["id"] == sup["id"]

        # different migrations: the newer one
        Time.parse(eng["updated_at"].to_s) > Time.parse(sup["updated_at"].to_s) ? eng : sup
      rescue ArgumentError
        sup || eng
      end

      def incomplete?(doc) = doc && !FINAL.include?(doc["state"])

      # Records a state (before the step it names). path: which side writes.
      def transition!(path, doc, state, detail = nil, extra = {})
        raise ValidationError, "unknown migration state #{state}" unless STATES.include?(state)

        now = Time.now.utc.iso8601
        doc = doc.merge(extra.transform_keys(&:to_s)).merge("state" => state, "updated_at" => now)
        doc["seq"] = doc["seq"].to_i + 1
        doc["history"] = (Array(doc["history"]) + [{ "state" => state, "at" => now, "detail" => detail }.compact]).last(60)
        FileUtils.mkdir_p(File.dirname(path), mode: 0o700)
        AtomicFile.write(path, JSON.pretty_generate(doc), fsync: true)
        Faults.check!(:migration_state, state: state, doc: doc)
        Faults.crash_point!("migration:#{state}")
        doc
      end

      def start!(layout, id:, release_id:, digest:, from_schema:, to_schema:, by:, previous_release:, expansions: [])
        cur = current(layout)
        raise Error, "migration #{cur['id']} is still #{cur['state']}" if incomplete?(cur)

        transition!(layout.engine_migration_path,
                    { "id" => id, "release_id" => release_id, "digest" => digest, "from_schema" => from_schema,
                      "to_schema" => to_schema, "by" => by, "previous_release" => previous_release, "expansions" => Array(expansions),
                      "started_at" => Time.now.utc.iso8601 }, "pending", "approved by #{by}")
      end

      # Raises Blocked when a process must not start (or open the data)
      # because of a migration that isn't finished. allow: what this
      # process is (:server with its running release id, :migrate for the
      # supervisor's own --migrate run).
      def gate!(layout, running_release:, role: :server, env: ENV)
        doc = current(layout)
        return nil unless doc && !%w[completed failed].include?(doc["state"])

        id = doc["id"]
        st = doc["state"]
        if st == "intervention_required"
          raise Blocked, "migration #{id} needs an administrator: #{doc.dig('history', -1, 'detail') || 'see the supervisor status'}. " \
                         "Nothing may start until it is resolved (bin/yamimud-supervisor --status; then --clear-intervention)."
        end
        if role == :migrate
          return doc if %w[activating migrating expanding validating].include?(st) && env["YAMIMUD_MIGRATION_ID"] == id

          raise Blocked, "migration #{id} is #{st}; only the supervisor's migration step may run now"
        end
        if ENGINE_STATES.include?(st)
          # interrupted before the server stopped: the data is unchanged
          # and the previous release may run; the new one may not
          return doc unless running_release == doc["release_id"]

          raise Blocked, "migration #{id} to #{doc['release_id']} was interrupted (#{st}) before the data was migrated; " \
                         "#{doc['release_id']} can't start on unmigrated data"
        end
        if %w[starting verifying].include?(st)
          return doc if running_release == doc["release_id"]

          raise Blocked, "the data was migrated for #{doc['release_id']} (migration #{id} #{st}); #{running_release || 'this release'} can't start on it"
        end
        raise Blocked, "migration #{id} is in progress (#{st}); the server can't start until the supervisor finishes it " \
                       "(bin/yamimud-supervisor resumes it)"
      end
    end
  end
end
