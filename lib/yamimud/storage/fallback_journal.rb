# frozen_string_literal: true

module YamiMUD
  class Store
    # Secondary write-ahead journal in another location (storage.fallback_dir).
    # If the primary data directory cannot be written, committed transactions
    # are made durable there, served to readers from an overlay, and replayed
    # into the primary (in order) once it recovers, or at the next boot.
    module FallbackJournal
      def fallback_active? = @fallback_active

      def fallback_path = @fallback&.path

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

      def setup_fallback(fallback_dir)
        @overlay = {} # path => [_, data or :deleted], durable in the fallback only
        @fallback_active = false
        return unless fallback_dir

        dir = File.expand_path(fallback_dir)
        begin
          FileUtils.mkdir_p(dir, mode: 0o700)
        rescue SystemCallError => e
          Log.warn("fallback journal directory #{dir} unavailable: #{e.message}")
        end
        @fallback = Journal.new(File.join(dir, "wal-fallback.jsonl"), fsync: @fsync)
      end

      def fallback_commit_locked(ops)
        id = "fb-#{Process.pid}-#{Time.now.to_i}-#{@tx_seq += 1}"
        journalled = ops.map { |o| o["op"] == "write" ? o.merge("tx" => id, "sha" => Journal.digest(o["data"])) : o.merge("tx" => id) }
        begin
          @fallback.append([{ "op" => "begin", "tx" => id }, *journalled, { "op" => "commit", "tx" => id }])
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
      # true when the fallback is empty again.
      def drain_fallback_locked
        pending = @fallback.pending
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
