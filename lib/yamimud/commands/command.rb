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
      # (1.0.37) changes with every command added or removed: what is worked
      # out from the whole table is kept by it, not by counting the table
      attr_reader :version

      NAME_PATTERN = /\A[a-z][a-z0-9_-]{0,23}\z/
      # Owners whose commands a pack may shadow without `override: true`: names
      # the engine took later than the games that use them (1.1.5: "swim",
      # "wizlist").
      YIELDING = %i[environs about].freeze

      def initialize
        @stacks = {}
        @seq = 0
        @version = 0
      end

      def register(name, override: false, **opts, &block)
        name = name.to_s.downcase
        raise ContentError, "invalid command name '#{name}'" unless NAME_PATTERN.match?(name)
        raise ContentError, "command '#{name}' needs a handler block" unless block

        stack = (@stacks[name] ||= [])
        if !stack.empty? && !override && stack.last.owner != opts.fetch(:owner, :core) && !YIELDING.include?(stack.last.owner)
          raise ContentError, "command '#{name}' already registered by #{stack.last.owner} (use override: true)"
        end

        cmd = Command.new(name: name, handler: block, seq: @seq += 1, **opts)
        stack.reject! { |c| c.owner == cmd.owner }
        stack << cmd
        @index = nil
        @version += 1
        cmd
      end

      def unregister_owner(owner)
        @stacks.each_value { |s| s.reject! { |c| c.owner == owner } }
        @stacks.delete_if { |_, s| s.empty? }
        @index = nil
        @version += 1
      end

      def find(name) = @stacks[name.to_s.downcase]&.last

      def all = @stacks.values.map(&:last).sort_by(&:name)

      def available_to(role) = all.select { |c| c.allowed?(role) && !c.hidden? }

      # The command a word means for a role: its name, else an alias (the
      # first registered), else the best abbreviation (highest priority,
      # then the earliest registered). (0.28.0) Through an index per role,
      # rebuilt when commands change, instead of a scan of every command
      # with a permission check each, on every line typed.
      def lookup(word, role)
        w = word.to_s.downcase
        return nil if w.empty?

        idx = index_for(role.to_s)
        idx[:exact][w] || idx[:alias][w] || idx[:abbrev].find { |c| c.name.start_with?(w) }
      end

      # Only a command's name or alias, never an abbreviation: what
      # a technique's shortcut may not shadow.
      def lookup_exact(word, role)
        w = word.to_s.downcase
        return nil if w.empty?

        idx = index_for(role.to_s)
        idx[:exact][w] || idx[:alias][w]
      end

      private

      def index_for(role)
        (@index ||= {})[role] ||= begin
          candidates = @stacks.values.map(&:last).select { |c| c.allowed?(role) }
          aliases = {}
          candidates.each { |c| c.aliases.each { |a| aliases[a] ||= c } }
          { exact: candidates.to_h { |c| [c.name, c] }, alias: aliases,
            abbrev: candidates.select(&:abbrev?).sort_by { |c| [-c.priority, c.seq] } }
        end
      end

      public
    end
  end
end
