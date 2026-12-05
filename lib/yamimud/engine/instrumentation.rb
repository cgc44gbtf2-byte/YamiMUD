# frozen_string_literal: true

module YamiMUD
  class Engine
    # Metrics registration, snapshots and periodic dumps.
    module Instrumentation
      def metrics_snapshot(window: nil) = @metrics.snapshot(window: window)

      private

      def register_metrics
        m = @metrics
        m.gauge("connections") { @server ? @server.connections.size : 0 }
        m.gauge("connections_by_listener") { @server ? @server.connections.values.group_by(&:listener).transform_values(&:size) : {} }
        m.gauge("sessions_by_state") { @sessions.values.group_by(&:state_name).transform_values(&:size) }
        m.gauge("queued_input_lines") { @sessions.values.sum { |s| s.connection.queued_lines } }
        m.gauge("characters_in_world") { @world.players.size }
        m.gauge("characters_online") { @world.players.count(&:online?) }
        m.gauge("entities") { @world.entity_count }
        m.gauge("npcs") { @world.npcs.size }
        m.gauge("scheduled_tasks") { @scheduler.size }
        m.gauge("writer_queue") { @writer&.queue_depth || 0 }
        m.gauge("hash_queue") { @hash_pool&.queue_depth || 0 }
        m.gauge("journal_bytes") { @store.journal.size }
        m.gauge("storage_degraded") { @store.degraded? }
        m.gauge("storage_fallback_active") { @store.fallback_active? }
        m.gauge("sandbox_active") { @sandbox&.dig("active") == true }
        m.gauge("tls_front") { tls_front_health }
        m.gauge("held_output_bytes") { @server ? @server.connections.values.sum(&:held_bytes) : 0 }
        m.gauge("dirty_characters") { @world.dirty_characters.size }
        m.gauge("dirty_area_states") { @world.dirty_states.size }
        m.gauge("duplicates_suppressed") { @world.duplicates_suppressed }
        m.gauge("events_recursion_blocked") { @events.suppressed_count }
        m.gauge("memory_rss_kb") { Metrics.rss_kb }
        m.gauge("gc") { GC.stat.slice(:count, :major_gc_count, :heap_live_slots) }
      end

      def dump_metrics
        path = config.path_for("metrics.file") or return
        data = JSON.pretty_generate(@metrics.snapshot.merge("at" => Time.now.utc.iso8601))
        @writer.enqueue(label: "metrics dump") { AtomicFile.write(path, data, fsync: false, keep_previous: false) }
      end

      def dump_metrics_now
        path = config.path_for("metrics.file") or return
        AtomicFile.write(path, JSON.pretty_generate(@metrics.snapshot.merge("at" => Time.now.utc.iso8601)),
                         fsync: false, keep_previous: false)
      rescue StandardError => e
        Log.warn("metrics dump failed: #{e.message}")
      end
    end
  end
end
