# frozen_string_literal: true

module YamiMUD
  # Synchronous publish/subscribe hub.
  #
  # Handlers run in priority order (high first). Each handler is isolated: an
  # exception is logged and the remaining handlers still run. A handler may
  # cancel an event (e.g. veto a movement) which stops propagation; the
  # publisher inspects `event.cancelled?`.
  class EventBus
    # A published event with a mutable payload.
    class Event
      attr_reader :name, :data, :cancel_reason

      def initialize(name, data)
        @name = name
        @data = data
        @cancelled = false
      end

      def [](key) = @data[key]

      def []=(key, value)
        @data[key] = value
      end

      def cancel!(reason = nil)
        @cancelled = true
        @cancel_reason = reason
      end

      def cancelled? = @cancelled
    end

    Subscription = Struct.new(:event, :priority, :seq, :owner, :callable, :failures, :label, :transactional)

    # Item events that a transaction (an economy unit) can undo: a
    # transactional subscriber (content packs' hooks) hears them only once
    # the transaction succeeds, and not at all if it fails. Engine
    # subscribers (stacking, reservations, indexes) always hear them at once.
    HOLDABLE = %i[transferred entity_spawned entity_destroying entity_destroyed].freeze

    # Nested publish limits: total depth, and re-entry of the same event
    # (a handler that publishes the event it handles would otherwise recurse
    # until the stack overflows).
    MAX_DEPTH = 32
    MAX_REENTRY = 8
    # Consecutive failures after which a subscription is disabled.
    BREAKER = 10

    attr_reader :error_count, :suppressed_count
    attr_accessor :metrics
    # -> nil, or a callable taking a block to run once the open transaction
    # succeeds (set by the economy).
    attr_accessor :hold

    def initialize
      @subs = {}
      @seq = 0
      @error_count = 0
      @suppressed_count = 0
      @depth = 0
      @active = Hash.new(0)
      @metrics = nil
    end

    def subscribe(event, priority: 0, owner: nil, transactional: false, &block)
      raise ArgumentError, "subscribe requires a block" unless block

      sub = Subscription.new(event.to_sym, priority, @seq += 1, owner, block, 0,
                             "event #{event} (#{owner || 'core'})".freeze, transactional)
      # Lists are replaced, never changed in place, so publishing can walk
      # them without copying (an event a second per moving NPC adds up).
      @subs[sub.event] = ((@subs[sub.event] || []) + [sub]).sort_by { |s| [-s.priority, s.seq] }.freeze
      sub
    end

    def unsubscribe(sub)
      @subs[sub.event] = (@subs[sub.event] - [sub]).freeze if @subs[sub.event]&.include?(sub)
    end

    def unsubscribe_owner(owner)
      @subs.transform_values! { |list| list.any? { |s| s.owner == owner } ? list.reject { |s| s.owner == owner }.freeze : list }
    end

    def subscribers(event) = (@subs[event.to_sym] || []).dup
    def all_subscriptions = @subs.values.flatten # (diagnostics)
    def subscribed?(event) = !(@subs[event.to_sym] || EMPTY).empty?
    EMPTY = [].freeze

    def publish(name, data = {})
      event = Event.new(name.to_sym, data)
      list = @subs[event.name]
      return event if list.nil? || list.empty?

      if @depth >= MAX_DEPTH || @active[event.name] >= MAX_REENTRY
        @suppressed_count += 1
        @metrics&.increment("events.recursion_blocked")
        Log.warn("event #{event.name} suppressed: recursion limit (depth #{@depth})") if (@suppressed_count % 100) == 1
        return event
      end
      @depth += 1
      @active[event.name] += 1
      held = HOLDABLE.include?(event.name) && @hold&.call
      begin
        list.each do |sub|
          break if event.cancelled?

          if held && sub.transactional
            held.call { deliver(sub, event) if @subs[event.name]&.include?(sub) }
          else
            deliver(sub, event)
          end
        end
      ensure
        @depth -= 1
        @active[event.name] -= 1
      end
      event
    end

    private

    def deliver(sub, event)
      Security::Guard.section(sub.label) { sub.callable.call(event) }
      sub.failures = 0
    rescue StandardError, ScriptError, SystemStackError, SystemExit, ScriptTimeout => e
      @error_count += 1
      @metrics&.increment("scripts.errors")
      sub.failures += 1
      Log.exception(e, "event handler for #{event.name} (owner #{sub.owner.inspect})")
      return if sub.failures < BREAKER

      Log.error("disabling event handler for #{event.name} (owner #{sub.owner.inspect}) after #{BREAKER} consecutive failures")
      unsubscribe(sub)
    end

    public
  end
end
