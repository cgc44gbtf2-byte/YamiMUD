# frozen_string_literal: true

module YamiMUD
  module Diagnostics
    # Looking for what stays in memory though it is gone from the game. This
    # walks every object there is, which holds the game up for a moment: it
    # happens only when an administrator asks, and at most once a minute.
    module Leaks
      EVERY = 60
      NAMED = 10 # how many are named

      # -> {"took_ms", "found" => [{"what", "count", "names", "note"}], "objects" => {class => count}}
      def leak_scan
        wait = @last_scan ? EVERY - (clock - @last_scan) : 0
        raise ValidationError, "This looks at every object in memory and holds the game up for a moment: again in #{wait.ceil} seconds." if wait.positive?

        unless searchable?
          raise ValidationError, "Ruby shows this search nothing once a Ractor has run in the server, and passwords are hashed in one here " \
                                 "(security.hash_backend). 'sysdiag snapshot' and 'sysdiag compare' work as ever."
        end

        t0 = clock
        GC.start # what is really gone must not count
        found = [gone_characters, gone_npcs, gone_items, gone_sessions, gone_fights, gone_timers, gone_tasks, gone_subscriptions].compact
        counts = object_counts
        @last_scan = clock
        { "took_ms" => ((clock - t0) * 1000).round, "found" => found, "objects" => counts }
      end

      # Once a Ractor has been used, ObjectSpace.each_object passes over
      # everything that Ractors may not share, which is all of the game.
      # Finding nothing would then mean nothing.
      def searchable?
        ObjectSpace.each_object(World) { return true }
        false
      end

      def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def report(what, list, note = nil)
        list = list.to_a
        return nil if list.empty?

        names = list.first(NAMED).map { |x| block_given? ? yield(x) : x.to_s }
        { "what" => what, "count" => list.size, "names" => names, "note" => note }.compact
      end

      def each(klass)
        out = []
        ObjectSpace.each_object(klass) { |o| out << o }
        out
      end

      # Characters nobody plays any more and the world no longer holds. Those
      # still joined to a login that is being saved are not gone.
      def gone_characters
        held = Set.new.compare_by_identity.merge(@engine.world.players).merge(@engine.sessions.values.filter_map(&:character))
        report("characters that have left the game", each(Character).reject { |c| held.include?(c) || elsewhere?(c) || c.respond_to?(:leaving) && c.leaving }, "a few are normal just after people leave") { |c| c.name.to_s }
      end

      def registered?(e) = @engine.world.find(e.id).equal?(e) || elsewhere?(e)

      # Of another world in the same process (tests and tools start several).
      def elsewhere?(e) = !e.world.nil? && !e.world.equal?(@engine.world)
      def gone_npcs = report("NPCs that no longer exist", each(Mobile).reject { |m| registered?(m) }) { |m| m.proto_id || m.name }
      def gone_items = report("things that no longer exist", each(Item).reject { |i| registered?(i) }) { |i| i.proto_id || i.name }

      def gone_sessions
        live = Set.new.compare_by_identity.merge(@engine.sessions.values)
        report("sessions that are over", each(Session).reject { |s| live.include?(s) }) { |s| "##{s.id}" }
      end

      def gone_fights
        return nil unless defined?(Combat::Engagement)

        live = Set.new.compare_by_identity.merge(@engine.combat.engagements)
        report("fights that are over", each(Combat::Engagement).reject { |e| live.include?(e) }) { |e| e.respond_to?(:id) ? e.id : "a fight" }
      end

      def gone_timers = report("timers on something that is gone", @engine.timers.orphans, "'timer orphans clear' takes them away")

      # Tasks that wait for a thing which is no longer in the world.
      def gone_tasks
        report("waiting tasks of things that are gone", @engine.scheduler.waiting.select { |t| t.owner.is_a?(Entity) && t.owner.world.nil? && !t.owner.is_a?(Character) }, &:label)
      end

      # Listeners of a pack that is not loaded, or of an entity that is gone.
      def gone_subscriptions
        loaded = @engine.loader.loaded.keys.map { |n| "pack:#{n}" }
        report("event listeners nobody is behind", @engine.events.all_subscriptions.select do |s|
          (s.owner.is_a?(String) && s.owner.start_with?("pack:") && !loaded.include?(s.owner)) || (s.owner.is_a?(Entity) && s.owner.world.nil?)
        end, &:label)
      end

      COUNTED = %w[Character Mobile Item Room Exit Prototype Vehicle Session Connection Scheduler::Task EventBus::Subscription Combat::Engagement
                   Storage::Transaction Commands::Context].freeze

      def object_counts
        COUNTED.each_with_object({}) do |name, h|
          k = YamiMUD.const_get(name) rescue next # rubocop:disable Style/RescueModifier
          h[name] = ObjectSpace.each_object(k) { nil }
        end
      end

      # The longest lists the engine's parts keep (asked for explicitly: it
      # looks at their fields, not at every object).
      def largest_tables(top = 20)
        out = []
        systems.each do |name, sys|
          sys.instance_variables.each do |iv|
            v = sys.instance_variable_get(iv)
            n = case v
                when Hash, Array, Set then v.size
                else next
                end
            out << ["#{name}.#{iv.to_s.delete_prefix('@')}", n] if n >= 100
          end
        end
        out.sort_by { |_, n| -n }.first(top)
      end

      def systems
        list = { "world" => @engine.world, "scheduler" => @engine.scheduler, "events" => @engine.events, "content" => @engine.content, "engine" => @engine }
        %i[conditions triggers timers gameplay interactions brain rpg gear combat vehicles economy appearance companions parties notes extraction
           territories properties warfare construction achievements presentation mapping environs webui].each { |n| list[n.to_s] = @engine.public_send(n) }
        list.compact
      end
    end
  end
end
