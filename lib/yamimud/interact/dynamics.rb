# frozen_string_literal: true

module YamiMUD
  module Interact
    # Environmental simulation on top of persistent conditions: intensity,
    # propagation, decay, interactions and recovery, driven by condition
    # types (engine.dynamics).
    #
    # A condition's value is its intensity (1-100). Types come from content
    # packs or builder records (type "condition_type"):
    #
    #   condition_type :fire do
    #     interval 20          # seconds between updates
    #     decay 5              # intensity lost per update
    #     spread 0.3           # chance per update to spread through each open exit
    #     spread_loss 25       # intensity lost when spreading
    #     min_spread 30        # weaker conditions do not spread
    #     grows_with %w[wind]  # weather or conditions that add intensity
    #     suppressed_by %w[rain flooded]  # ...or take it away
    #     interaction 15       # how much they add or take per update
    #     blocked_by %w[indoors no_fire]  # room flags it cannot spread into
    #     recovery "scorched"; recovery_seconds 600  # left behind when it ends
    #     danger 3             # NPCs treat it as dangerous (see AI::Brain)
    #   end
    #
    # Only conditions of such a type are simulated, and only while they
    # exist: they sit in a time-ordered queue; one scheduler task processes
    # those due, at most env.max_updates_per_tick each tick. Spreading is
    # limited to room-scoped conditions and capped at env.max_active.
    class Dynamics
      FIELDS = {
        "name" => :string, "interval" => :num, "decay" => :num, "spread" => :num, "spread_loss" => :num,
        "min_spread" => :num, "grows_with" => :list, "suppressed_by" => :list, "interaction" => :num,
        "blocked_by" => :list, "recovery" => :id, "recovery_seconds" => :num, "danger" => :num, "notes" => :text
      }.freeze

      Entry = Struct.new(:due, :scope, :name)

      attr_reader :updates, :spreads

      def initialize(engine)
        @engine = engine
        @world = engine.world
        @queue = World::Spatial::MinHeap.new
        @active = {}
        @types = {}
        @updates = 0
        @spreads = 0
        @rng = Random.new
      end

      def env = @engine.environment
      def cfg(k, d) = @engine.config["env.#{k}"].nil? ? d : @engine.config["env.#{k}"]

      def start
        @tick = cfg("dynamics_tick", 2).to_f.clamp(0.1, 60)
        @max_updates = cfg("max_updates_per_tick", 500).to_i
        @max_active = cfg("max_active", 5000).to_i
        load_types
        @engine.scheduler.cancel_owner(self)
        @engine.events.unsubscribe_owner(self)
        @engine.scheduler.every(@tick, owner: self, name: "env dynamics") { tick }
        @engine.events.subscribe(:condition_changed, owner: self) do |e|
          track(e[:scope], e[:name]) if e[:value] && @types.key?(e[:name])
        end
        @active.clear
        @queue = World::Spatial::MinHeap.new
        env.all_conditions.each { |scope, conds| conds.each_key { |name| track(scope, name) if @types.key?(name) } }
        self
      end

      # Types from content packs, then builder records (global or zone).
      def load_types
        @types = {}
        @engine.content.all(:condition_type).each do |d|
          @types[d.id.to_s] = normalize(d.attributes.transform_keys(&:to_s))
        end
        geo = @world.geography
        ([geo.records] + geo.zones.values.map(&:records)).each do |recs|
          (recs["condition_type"] || {}).each { |id, rec| @types[id] ||= normalize(rec) }
        end
      end

      def normalize(h)
        {
          "interval" => (h["interval"] || 30).to_f.clamp(1, 86_400), "decay" => h["decay"].to_f,
          "spread" => h["spread"].to_f.clamp(0, 1), "spread_loss" => (h["spread_loss"] || 20).to_f,
          "min_spread" => (h["min_spread"] || 1).to_f, "grows_with" => Array(h["grows_with"]).map(&:to_s),
          "suppressed_by" => Array(h["suppressed_by"]).map(&:to_s), "interaction" => (h["interaction"] || 10).to_f,
          "blocked_by" => Array(h["blocked_by"]).map(&:to_s), "recovery" => h["recovery"]&.to_s,
          "recovery_seconds" => (h["recovery_seconds"] || 300).to_f, "danger" => h["danger"]
        }
      end

      def type(name) = @types[name.to_s]
      def types = @types.keys
      def active = @active.size

      def intensity(scope, name)
        c = env.all_conditions.dig(scope, name.to_s) or return 0
        v = c["value"]
        v.is_a?(Numeric) ? v.to_f : 100.0
      end

      def track(scope, name)
        key = [scope, name.to_s]
        return if @active.key?(key)

        t = type(name) or return
        @active[key] = true
        at = now + t["interval"]
        @queue.push(at, Entry.new(at, scope, name.to_s))
      end

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def tick
        current = now
        n = 0
        while n < @max_updates && !@queue.empty? && @queue.peek.due <= current
          e = @queue.pop
          @active.delete([e.scope, e.name])
          update(e.scope, e.name)
          n += 1
        end
        @engine.metrics.observe("env.dynamics_updates", n) if n.positive?
        n
      end

      # One step of a condition: interactions, decay, spreading, recovery.
      def update(scope, name)
        t = type(name) or return
        level = intensity(scope, name)
        return if level <= 0

        room = scope.start_with?("room:") ? @world.room(scope.delete_prefix("room:")) : nil
        present = room ? env.conditions(room).keys : (env.all_conditions[scope] || {}).keys
        present << env.weather(room).to_s if room
        delta = -t["decay"]
        delta += t["interaction"] * (t["grows_with"] & present).size
        delta -= t["interaction"] * (t["suppressed_by"] & present).size
        level = (level + delta).clamp(0, 100).round(1)
        @updates += 1
        if level <= 0
          env.clear_condition(scope, name)
          if t["recovery"]
            env.set_condition(scope, t["recovery"], true, seconds: t["recovery_seconds"])
          end
          @engine.events.publish(:condition_ended, scope: scope, name: name)
          return
        end
        env.update_intensity(scope, name, level)
        spread(room, name, level, t) if room && t["spread"].positive? && level >= t["min_spread"]
        track(scope, name)
      end

      def spread(room, name, level, t)
        room.exits.each_value do |ex|
          break if @active.size >= @max_active
          next if ex.closed? || ex.secret? || @rng.rand >= t["spread"]

          target = @world.room(ex.to) or next
          next if (target.flags.to_a & t["blocked_by"]).any?
          next if t["blocked_by"].include?("indoors") && @world.env(target)["indoors"]

          scope = "room:#{target.id}"
          new_level = (level - t["spread_loss"]).round(1)
          next if new_level <= 0 || intensity(scope, name) >= new_level
          next if t["recovery"] && env.all_conditions.dig(scope, t["recovery"]) # already burnt out

          env.set_condition(scope, name, new_level)
          @spreads += 1
        end
      end

      def stats = { "types" => @types.size, "active" => @active.size, "updates" => @updates, "spreads" => @spreads }
    end
  end
end
