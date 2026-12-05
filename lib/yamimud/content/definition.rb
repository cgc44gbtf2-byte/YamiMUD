# frozen_string_literal: true

module YamiMUD
  module Content
    # A named piece of content (a race, a skill, a behaviour, ...).
    #
    # The engine assigns no meaning to definitions: it only stores attributes
    # and hooks (callables) for content packs and gameplay systems to use.
    class Definition
      attr_reader :kind, :id, :pack, :attributes, :hooks

      def initialize(kind:, id:, pack:)
        @kind = kind.to_sym
        @id = id.to_sym
        @pack = pack
        @attributes = {}
        @hooks = {}
      end

      def [](key) = @attributes[key.to_sym]
      def fetch(key, default = nil) = @attributes.fetch(key.to_sym, default)
      def hook?(name) = @hooks.key?(name.to_sym)
      def hook(name) = @hooks[name.to_sym]

      # Invokes a hook if present; returns nil otherwise.
      def call(name, *args)
        h = @hooks[name.to_sym]
        h&.call(*args)
      end

      def finalize!
        @attributes.freeze
        @hooks.freeze
        freeze
      end

      def to_s = "#{kind}:#{id}"
      def inspect = "#<Definition #{self} (#{pack})>"
    end

    # Open-ended DSL used inside definition blocks:
    #
    #   race :elf do
    #     name "Elf"                       # attribute
    #     traits :night_vision, :keen_ears # array attribute
    #     modifiers dex: 2, con: -2        # hash attribute
    #     on_apply { |character| ... }     # hook (block, no arguments)
    #     on(:level_up) { |c| ... }        # explicitly named hook
    #   end
    class DefinitionBuilder
      def initialize(definition)
        @__definition = definition
      end

      def set(key, value)
        @__definition.attributes[key.to_sym] = value
      end

      def on(name, &block)
        raise ContentError, "on(:#{name}) needs a block" unless block

        @__definition.hooks[name.to_sym] = block
      end

      def method_missing(name, *args, **kw, &block)
        str = name.to_s
        return super if str.end_with?("=", "?", "!")

        defn = @__definition
        if block && args.empty? && kw.empty?
          defn.hooks[name] = block
        elsif block.nil? && args.size == 1 && kw.empty?
          defn.attributes[name] = args.first
        elsif block.nil? && args.empty? && !kw.empty?
          defn.attributes[name] = kw
        elsif block.nil? && args.size > 1 && kw.empty?
          defn.attributes[name] = args
        else
          super
        end
      end

      def respond_to_missing?(_name, _include_private = false) = true
    end

    # Behaviours additionally support timers:
    #
    #   behavior :wanderer do
    #     every 30, jitter: 10 do |npc, api| api.wander(npc) end
    #     on(:actor_entered) { |npc, event, api| ... }
    #   end
    class BehaviorBuilder < DefinitionBuilder
      def every(interval, jitter: 0, &block)
        raise ContentError, "every needs a block" unless block
        raise ContentError, "every interval must be >= 0.1 seconds" unless interval.to_f >= 0.1

        timers = (@__definition.attributes[:timers] ||= [])
        timers << { interval: interval.to_f, jitter: jitter.to_f, block: block }
      end
    end
  end
end
