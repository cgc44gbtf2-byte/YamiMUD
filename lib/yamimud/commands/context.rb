# frozen_string_literal: true

module YamiMUD
  module Commands
    # Everything a command handler needs, plus helpers for argument parsing
    # and user-facing failures (`fail!` raises CommandError, which the
    # dispatcher reports to the player without logging it as a crash).
    class Context
      attr_reader :engine, :session, :actor, :command, :verb, :args, :argv

      def initialize(engine:, session:, actor:, command:, verb:, args:)
        @engine = engine
        @session = session
        @actor = actor
        @command = command
        @verb = verb
        @args = args.to_s.strip
        @argv = @args.split
      end

      def world = engine.world
      def room = actor&.room
      def account = session&.account
      def role = account&.role || "player"
      def api = engine.api

      def reply(message) = session ? session.send_line(message) : actor&.send_text(message)

      def can?(capability) = Permissions.allowed?(role, capability)

      def require!(capability)
        raise PermissionDenied, capability unless can?(capability)
      end

      def fail!(message) = raise(CommandError, message)

      # (1.0.26) with nothing given, asks for it first: "Inspect what?"
      def usage!
        ask = args.empty? ? Suggestions.question(command) : nil
        fail!([ask, "Usage: #{command.usage}"].compact.join("\n"))
      end

      def arg(index) = argv[index]

      # Everything after the first `n` words.
      def rest(n) = args.split(/\s+/, n + 1)[n].to_s

      def require_args!(min = 1)
        usage! if argv.size < min
      end

      def builder? = can?("build")

      # Searches the actor's room and inventory.
      def find_target(spec, where: %i[room inventory])
        lists = []
        lists << room.contents.reject { |e| e.equal?(actor) } if where.include?(:room) && room
        lists << actor.contents if where.include?(:inventory)
        lists.each do |list|
          found = Targeting.find(list, spec)
          return found if found
        end
        nil
      end
    end
  end
end
