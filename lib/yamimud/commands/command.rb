# frozen_string_literal: true

module YamiMUD
  module Commands
    # A registered command. The handler receives a CommandContext; a handler
    # block with no parameters is evaluated with the context as `self`.
    class Command
      attr_reader :name, :aliases, :capability, :category, :usage, :help, :owner, :priority, :seq, :handler

      def initialize(name:, handler:, seq:, aliases: [], capability: "play", category: "general", usage: nil,
                     help: nil, owner: :core, priority: 0, abbrev: true, hidden: false)
        @name = name
        @handler = handler
        @seq = seq
        @aliases = Array(aliases).map { |a| a.to_s.downcase }
        @capability = capability&.to_s
        @category = category.to_s
        @usage = usage || name
        @help = help || "No help available."
        @owner = owner
        @priority = priority
        @abbrev = abbrev
        @hidden = hidden
      end

      def abbrev? = @abbrev
      def hidden? = @hidden
      def allowed?(role) = Permissions.allowed?(role, capability)

      def call(ctx)
        if handler.arity.zero?
          ctx.instance_exec(&handler)
        else
          handler.call(ctx)
        end
      end
    end

    # Central command table with exact/alias/abbreviation lookup, permission
    # filtering, and per-owner registration so content packs can be unloaded.
    # A pack may shadow an existing command with `override: true`; unloading
    # the pack restores the original.
    class Registry
      NAME_PATTERN = /\A[a-z][a-z0-9_-]{0,23}\z/

      def initialize
        @stacks = {}
        @seq = 0
      end

      def register(name, override: false, **opts, &block)
        name = name.to_s.downcase
        raise ContentError, "invalid command name '#{name}'" unless NAME_PATTERN.match?(name)
        raise ContentError, "command '#{name}' needs a handler block" unless block

        stack = (@stacks[name] ||= [])
        if !stack.empty? && !override && stack.last.owner != opts.fetch(:owner, :core)
          raise ContentError, "command '#{name}' already registered by #{stack.last.owner} (use override: true)"
        end

        cmd = Command.new(name: name, handler: block, seq: @seq += 1, **opts)
        stack.reject! { |c| c.owner == cmd.owner }
        stack << cmd
        cmd
      end

      def unregister_owner(owner)
        @stacks.each_value { |s| s.reject! { |c| c.owner == owner } }
        @stacks.delete_if { |_, s| s.empty? }
      end

      def find(name) = @stacks[name.to_s.downcase]&.last

      def all = @stacks.values.map(&:last).sort_by(&:name)

      def available_to(role) = all.select { |c| c.allowed?(role) && !c.hidden? }

      def lookup(word, role)
        w = word.to_s.downcase
        return nil if w.empty?

        candidates = @stacks.values.map(&:last).select { |c| c.allowed?(role) }
        exact = candidates.find { |c| c.name == w } || candidates.find { |c| c.aliases.include?(w) }
        return exact if exact

        candidates.select { |c| c.abbrev? && c.name.start_with?(w) }.min_by { |c| [-c.priority, c.seq] }
      end
    end
  end
end
