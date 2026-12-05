# frozen_string_literal: true

module YamiMUD
  module Content
    # Executes named NPC behaviours defined in content packs.
    #
    # * Timers declared with `every` are scheduled per NPC (owner = the NPC,
    #   so they vanish when the NPC is destroyed).
    # * Room events (:actor_entered, :actor_left, :said, :emoted) are
    #   delivered to the hooks of NPCs in the affected room.
    # * Each (NPC, behaviour) pair is isolated: after MAX_ERRORS failures the
    #   behaviour is disabled for that NPC only.
    # * Nested deliveries are capped (MAX_DEPTH) so chatty NPCs reacting to
    #   each other cannot recurse forever.
    class BehaviorRunner
      MAX_ERRORS = 5
      MAX_DEPTH = 4
      ROOM_EVENTS = %i[actor_entered actor_left said emoted].freeze

      def initialize(engine)
        @engine = engine
        @depth = 0
        ROOM_EVENTS.each do |ev|
          engine.events.subscribe(ev, owner: :behavior_runner) { |e| deliver(ev, e) }
        end
      end

      def attach(npc)
        npc.runtime[:behavior_errors] = Hash.new(0)
        npc.runtime[:disabled_behaviors] = Set.new
        npc.behaviors.each do |name|
          defn = @engine.content.get(:behavior, name)
          unless defn
            Log.warn("NPC #{npc.id} (#{npc.name}) references unknown behaviour '#{name}'")
            next
          end
          Array(defn[:timers]).each do |timer|
            delay = timer[:interval] + (rand * timer[:jitter])
            @engine.scheduler.every(timer[:interval], owner: npc, initial_delay: delay,
                                                      name: "behaviour #{name}@#{npc.id}") do
              run(npc, defn, timer[:block], npc, @engine.api)
            end
          end
          if (spawn_hook = defn.hook(:spawn))
            @engine.scheduler.after(0, owner: npc) { run(npc, defn, spawn_hook, npc, @engine.api) }
          end
        end
      end

      def detach(npc) = @engine.scheduler.cancel_owner(npc)

      def reattach_all
        @engine.world.npcs.each do |npc|
          detach(npc)
          attach(npc)
        end
      end

      def deliver(event_name, event)
        room = event[:room] or return
        return if @depth >= MAX_DEPTH

        @depth += 1
        begin
          room.npcs.each do |npc|
            next if npc.equal?(event[:actor])

            npc.behaviors.each do |bname|
              defn = @engine.content.get(:behavior, bname)
              hook = defn&.hook(event_name)
              run(npc, defn, hook, npc, event, @engine.api) if hook
            end
          end
        ensure
          @depth -= 1
        end
      end

      private

      def run(npc, defn, block, *args)
        return if npc.world.nil?

        disabled = npc.runtime[:disabled_behaviors] ||= Set.new
        return if disabled.include?(defn.id)

        Security::Guard.section("behaviour #{defn.id}@#{npc.id}") { block.call(*args) }
      rescue StandardError, ScriptError, SystemStackError, SystemExit, ScriptTimeout => e
        errors = npc.runtime[:behavior_errors] ||= Hash.new(0)
        errors[defn.id] += 1
        Log.exception(e, "behaviour #{defn.id} on NPC #{npc.id}")
        if errors[defn.id] >= MAX_ERRORS
          (npc.runtime[:disabled_behaviors] ||= Set.new) << defn.id
          Log.error("behaviour #{defn.id} disabled on NPC #{npc.id} after #{MAX_ERRORS} errors")
        end
      end
    end
  end
end
