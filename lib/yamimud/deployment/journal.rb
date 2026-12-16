# frozen_string_literal: true

module YamiMUD
  module Deployment
    # Transaction journal, deployment history, per-deployment logs, and
    # last-known-good release tracking.
    class Journal
      IN_FLIGHT_STATES = %w[preparing backing_up saving activating activated copyover verifying confirming maintenance rolling_back].freeze

      attr_reader :layout

      def initialize(layout)
        @layout = layout
      end

      def current
        return nil unless File.file?(@layout.journal_path)

        data = JSON.parse(File.read(@layout.journal_path))
        data.is_a?(Hash) ? data : nil
      rescue Errno::ENOENT, JSON::ParserError
        nil
      end

      def write_journal!(entry)
        @layout.ensure_engine_directories!
        AtomicFile.write(@layout.journal_path, JSON.pretty_generate(entry), fsync: true)
        entry
      end

      def clear_journal!
        FileUtils.rm_f(@layout.journal_path)
      end

      def last_known_good
        return nil unless File.file?(@layout.last_known_good_path)

        data = JSON.parse(File.read(@layout.last_known_good_path))
        data.is_a?(Hash) ? data : nil
      rescue Errno::ENOENT, JSON::ParserError
        nil
      end

      def record_last_known_good!(release_id:, version:, commit:, schema:, path:)
        doc = {
          "release_id" => release_id,
          "version" => version,
          "commit" => commit,
          "schema" => schema,
          "path" => path,
          "verified_at" => Time.now.utc.iso8601
        }
        AtomicFile.write(@layout.last_known_good_path, JSON.pretty_generate(doc), fsync: true)
        doc
      end

      # The journal holds everything needed to undo or finish a deployment
      # after any interruption: the previous and candidate releases, the
      # configuration and content pins in force, the backup, each step.
      def start_transaction!(id:, target:, previous_release:, by:, category:, backup_name: nil, extra: {})
        entry = {
          "id" => id,
          "state" => "staging",
          "started_at" => Time.now.utc.iso8601,
          "updated_at" => Time.now.utc.iso8601,
          "by" => by,
          "category" => category,
          "target" => target,
          "previous_release" => previous_release,
          "backup" => backup_name,
          "attempts" => 1,
          "steps" => []
        }.merge(extra.transform_keys(&:to_s))
        write_journal!(entry)
        append_log(id, "Deployment #{id} started by #{by} (category=#{category})")
        entry
      end

      def transition!(state, detail: nil, extra: {})
        entry = current or return nil
        entry["state"] = state.to_s
        entry["updated_at"] = Time.now.utc.iso8601
        entry["steps"] ||= []
        entry["steps"] << { "at" => entry["updated_at"], "state" => state.to_s, "detail" => detail }.compact
        entry.merge!(extra.transform_keys(&:to_s)) if extra && !extra.empty?
        write_journal!(entry)
        append_log(entry["id"], "[#{state}] #{detail}") if detail
        entry
      end

      def finalize!(outcome:, detail: nil, extra: {})
        entry = current or return nil
        entry.merge!(extra.transform_keys(&:to_s)) unless extra.empty?
        entry["state"] = outcome.to_s
        entry["finished_at"] = Time.now.utc.iso8601
        entry["updated_at"] = entry["finished_at"]
        entry["steps"] ||= []
        entry["steps"] << { "at" => entry["finished_at"], "state" => outcome.to_s, "detail" => detail }.compact
        append_log(entry["id"], "[#{outcome}] #{detail || 'finalized'}")
        save_history!(entry)
        clear_journal!
        entry
      end

      def save_history!(entry)
        @layout.ensure_engine_directories!
        ts = Time.now.utc.strftime("%Y%m%d-%H%M%S-%L")
        safe_id = entry["id"].to_s.gsub(/[^A-Za-z0-9._-]/, "")[0, 48]
        path = @layout.safe_join!(@layout.history_dir, "#{ts}-#{safe_id}.json")
        AtomicFile.write(path, JSON.pretty_generate(entry), fsync: true)
        path
      end

      def history(limit: 20)
        return [] unless File.directory?(@layout.history_dir)

        files = Dir.glob(File.join(@layout.history_dir, "*.json")).sort.reverse.first(limit.to_i.clamp(1, 200))
        files.filter_map do |f|
          JSON.parse(File.read(f))
        rescue JSON::ParserError, Errno::ENOENT
          nil
        end
      end

      def append_log(deployment_id, message, secrets: [])
        @layout.ensure_engine_directories!
        safe_id = deployment_id.to_s.gsub(/[^A-Za-z0-9._-]/, "")[0, 64]
        safe_id = "general" if safe_id.empty?
        line = "#{Time.now.utc.iso8601} #{ConfigHelpers.redact_text(message, secrets)}\n"
        path = @layout.safe_join!(@layout.logs_dir, "#{safe_id}.log")
        File.open(path, "a", 0o600) { |f| f.write(line) }
        File.open(@layout.safe_join!(@layout.logs_dir, "deployments.log"), "a", 0o600) { |f| f.write("[#{safe_id}] #{line}") }
      end

      def read_logs(deployment_id: nil, limit: 100)
        return [] unless File.directory?(@layout.logs_dir)

        file = if deployment_id && !deployment_id.to_s.empty?
                 safe_id = deployment_id.to_s.gsub(/[^A-Za-z0-9._-]/, "")[0, 64]
                 @layout.safe_join!(@layout.logs_dir, "#{safe_id}.log")
               else
                 @layout.safe_join!(@layout.logs_dir, "deployments.log")
               end
        return [] unless File.file?(file)

        File.readlines(file, chomp: true).last(limit.to_i.clamp(1, 500))
      end

      # Failed deployment attempts (the circuit breaker), kept on disk so a
      # restart, a copyover or a supervisor rollback never resets them.
      def attempts
        doc = JSON.parse(File.read(@layout.attempts_path))
        doc.is_a?(Hash) ? doc : {}
      rescue StandardError
        {}
      end

      def note_failure!(release_id, detail)
        a = attempts
        a["failed"] = a["failed"].to_i + 1
        (a["by_release"] ||= {})[release_id.to_s] = a["by_release"][release_id.to_s].to_i + 1
        a["last_failure"] = { "release_id" => release_id, "detail" => detail.to_s[0, 300], "at" => Time.now.utc.iso8601 }
        @layout.ensure_engine_directories!
        AtomicFile.write(@layout.attempts_path, JSON.generate(a), fsync: true)
        a
      end

      def reset_attempts!
        AtomicFile.write(@layout.attempts_path, JSON.generate({ "failed" => 0, "reset_at" => Time.now.utc.iso8601 }), fsync: true)
      end

      def in_flight?
        j = current
        j && IN_FLIGHT_STATES.include?(j["state"])
      end
    end
  end
end
