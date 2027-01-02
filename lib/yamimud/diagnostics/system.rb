# frozen_string_literal: true

module YamiMUD
  # What the server holds and does (docs/DIAGNOSTICS.md): memory, entities,
  # fights, timers, listeners, saving, connections; the same numbers at
  # different times side by side; and a search for what should be gone.
  module Diagnostics
    # engine.diagnostics
    class System
      include Network
      include Leaks

      MAX_SNAPSHOTS = 12
      HISTORY_EVERY = 3600
      HISTORY = 48

      attr_reader :engine, :snapshots, :history

      def initialize(engine)
        @engine = engine
        @snapshots = {}
        @history = []
      end

      # Once an hour the plain numbers are kept (two days of them), so that
      # growth over days can be seen without having asked beforehand.
      def start
        @engine.scheduler.cancel_owner(self)
        @engine.scheduler.every(HISTORY_EVERY, owner: self, name: "diagnostics.history") { remember }
        self
      end

      def remember
        @history << { "at" => Time.now.to_i }.merge(numbers)
        @history.shift while @history.size > HISTORY
      end

      # -- the parts ----------------------------------------------------------------------------------

      def memory
        g = GC.stat
        { "rss_kb" => Metrics.rss_kb(fresh: true), "heap_live" => g[:heap_live_slots], "heap_free" => g[:heap_free_slots],
          "heap_used_percent" => (g[:heap_live_slots] * 100.0 / [g[:heap_available_slots] || (g[:heap_live_slots] + g[:heap_free_slots]), 1].max).round(1),
          "heap_pages" => g[:heap_allocated_pages], "old_objects" => g[:old_objects], "allocated_total" => g[:total_allocated_objects],
          "malloc_kb" => (g[:malloc_increase_bytes].to_i + g[:oldmalloc_increase_bytes].to_i) / 1024 }
      end

      def garbage
        g = GC.stat
        { "runs" => g[:count], "minor" => g[:minor_gc_count], "major" => g[:major_gc_count],
          "time_ms" => GC.respond_to?(:total_time) ? (GC.total_time / 1_000_000.0).round : nil, "compactions" => g[:compact_count] }.compact
      end

      def entities
        w = @engine.world
        out = Hash.new(0)
        w.each_entity do |e|
          kind = case e
                 when Character then "characters"
                 when Vehicle then "vehicles"
                 when Mobile then "npcs"
                 when Item then "items"
                 when Room then "rooms"
                 else "others"
                 end
          out[kind] += 1
        end
        { "total" => w.entity_count, "online" => w.players.count(&:online?), "linkdead" => w.players.count(&:linkdead?) }.merge(out)
      end

      def activity
        cb = @engine.combat
        cs = @engine.companions
        { "fights" => cb.enabled? ? cb.engagements.size : 0, "fighting" => cb.enabled? ? cb.engagements.sum { |e| e.members.size } : 0,
          "companions" => cs.enabled? ? @engine.world.players.sum { |c| cs.active_companions(c).size } : 0,
          "parties" => @engine.parties.enabled? ? @engine.parties.parties.size : 0 }
      end

      # Waiting tasks by what they are for ("timer", "ai", "combat", ...).
      def tasks
        s = @engine.scheduler
        by = s.waiting.each_with_object(Hash.new(0)) { |t, h| h[t.name.to_s[/\A[A-Za-z_]+/] || "unnamed"] += 1 }
        { "waiting" => s.size, "by" => by.sort_by { |_, n| -n }.to_h, "next_in" => s.next_due_in&.round(2), "timers" => @engine.timers.counts }
      end

      def listeners
        subs = @engine.events.all_subscriptions
        by = subs.each_with_object(Hash.new(0)) { |x, h| h[owner_name(x.owner)] += 1 }
        { "count" => subs.size, "events" => subs.map(&:event).uniq.size, "by" => by.sort_by { |_, n| -n }.to_h,
          "errors" => @engine.events.error_count, "suppressed" => @engine.events.suppressed_count, "triggers" => @engine.triggers.counts.except("events") }
      end

      def owner_name(o)
        case o
        when String, Symbol then o.to_s
        when nil then "core"
        when Array then o.first.class.name.to_s.delete_prefix("YamiMUD::")
        else o.class.name.to_s.delete_prefix("YamiMUD::")
        end
      end

      def packs
        by = Hash.new { |h, k| h[k] = Hash.new(0) }
        @engine.content.kinds.each { |k| @engine.content.all(k).each { |d| by[d.pack.to_s][k.to_s] += 1 } }
        loaded = @engine.loader.loaded.keys
        { "loaded" => loaded.size, "definitions" => @engine.content.count, "commands" => @engine.commands.all.size,
          "packs" => loaded.to_h { |n| [n, { "definitions" => by[n.to_s].values.sum, "kinds" => by[n.to_s].to_h }] } }
      end

      def saving
        w = @engine.world
        st = @engine.store
        { "writer_queue" => @engine.writer&.queue_depth || 0, "dirty_characters" => w.dirty_characters.size, "dirty_areas" => w.dirty_states.size,
          "changed_areas" => w.areas.each_value.count(&:dirty), "documents_waiting" => w.pending_writes.size, "journal_bytes" => st.journal.size,
          "degraded" => st.degraded?, "fallback" => st.fallback_active?, "jobs" => @engine.jobs.size }
      end

      def overview
        { "memory" => memory, "garbage" => garbage, "entities" => entities, "activity" => activity, "tasks" => tasks, "listeners" => listeners,
          "packs" => packs, "saving" => saving, "network" => network_summary }
      end

      # -- side by side -----------------------------------------------------------------------------------

      # The plain numbers, one level deep: what snapshots compare.
      def numbers
        o = overview
        { "memory" => o["memory"], "garbage" => o["garbage"], "entities" => o["entities"], "activity" => o["activity"],
          "tasks" => { "waiting" => o["tasks"]["waiting"] }.merge(o["tasks"]["by"].transform_keys { |k| "for #{k}" }),
          "listeners" => o["listeners"].slice("count", "errors", "suppressed").merge(o["listeners"]["by"].transform_keys { |k| "of #{k}" }),
          "packs" => o["packs"].slice("loaded", "definitions", "commands"), "saving" => o["saving"], "network" => o["network"] }
          .each_with_object({}) { |(part, h), out| h.each { |k, v| out["#{part}.#{k}"] = v if v.is_a?(Numeric) } }
      end

      def take_snapshot(name = nil)
        name = name.to_s.downcase[/\A[a-z0-9_-]{1,24}\z/] || "s#{(@snapshot_no = @snapshot_no.to_i + 1)}"
        @snapshots.delete(name)
        @snapshots[name] = { "at" => Time.now.to_i }.merge(numbers)
        @snapshots.shift while @snapshots.size > MAX_SNAPSHOTS
        name
      end

      # What changed from one to the other (nil: now), the largest change for
      # its size first. Numbers that only ever grow (bytes allocated, runs of
      # the collector) are left to the eye.
      def compare(from, to = nil)
        a = snapshot!(from)
        b = to ? snapshot!(to) : { "at" => Time.now.to_i }.merge(numbers)
        rows = (a.keys | b.keys).reject { |k| k == "at" }.filter_map do |k|
          x = a[k] || 0
          y = b[k] || 0
          [k, x, y, y - x] unless x == y
        end
        { "seconds" => b["at"] - a["at"], "rows" => rows.sort_by { |_, x, _, d| -(d.abs.to_f / [x.abs, 1].max) } }
      end

      def snapshot!(name)
        return { "at" => @history.first["at"] }.merge(@history.first) if name == "first" && @history.any? && !@snapshots.key?("first")

        @snapshots[name.to_s.downcase] or raise ValidationError, "There is no snapshot #{name} (#{@snapshots.keys.join(', ').then { |s| s.empty? ? "'sysdiag snapshot' makes one" : s }})."
      end
    end
  end
end
