# frozen_string_literal: true

module YamiMUD
  module Commands
    # Parses a line of player input and executes the matching command inside
    # an isolation boundary. Whatever a command does wrong, only that player
    # sees an error message; the server and every other player carry on.
    class Dispatcher
      # (1.1.2) A failure that names what was typed, when nothing was: "There is
      # no contract ." asks "Which contract?" instead.
      NAMELESS = /\A(?:There is no|No|You aren't carrying)(?: (?<what>[a-z][a-z ]*?))?(?: called)? \.\z/

      def self.whole(message)
        m = NAMELESS.match(message.to_s) or return message
        return "Who?" if m[:what] == "one"

        "Which #{m[:what] || 'item'}?"
      end

      SHORTCUTS = { "'" => "say", '"' => "say", ":" => "emote" }.freeze

      def initialize(engine)
        @engine = engine
        @suggest = Suggestions.new(engine)
      end

      def dispatch(session, line)
        actor = session.character
        line = line.to_s.strip
        return if line.empty? || actor.nil?

        verb, args = split(line)
        role = session.account&.role || "player"
        # a command's name or alias; else a technique's shortcut
        # (the player's own, then a default); else a command's
        # abbreviation, an exit, a technique's name
        cmd = @engine.commands.lookup_exact(verb, role)
        if cmd.nil? && @engine.respond_to?(:shortcuts)
          hit = YamiMUD.best_effort("shortcut") { @engine.shortcuts.expand(session, actor, verb, args) }
          return if hit == true

          cmd, args = hit if hit
        end
        cmd ||= @engine.commands.lookup(verb, role)
        if cmd.nil? && actor.room&.get_exit(Directions.normalize(verb))
          cmd = @engine.commands.find("go")
          args = verb
        end
        if cmd.nil? && @engine.respond_to?(:shortcuts)
          hit = YamiMUD.best_effort("technique name") { @engine.shortcuts.by_name(session, actor, line) }
          return if hit == true

          cmd, args = hit if hit
        end
        unless cmd
          # a near spelling is named (never run)
          hint = YamiMUD.best_effort("command suggestion") { @suggest.unknown(actor, role, line) }
          session.send_line(hint || "Huh? (Type 'help' for a list of commands.)")
          return
        end

        ctx = Context.new(engine: @engine, session: session, actor: actor, command: cmd, verb: verb, args: args)
        event = @engine.events.publish(:command, ctx: ctx, actor: actor, command: cmd.name, args: ctx.args)
        if event.cancelled?
          session.send_line(event.cancel_reason) if event.cancel_reason
          return
        end
        execute(ctx)
      end

      def execute(ctx)
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        @engine.metrics&.increment("commands.executed")
        # names of content definitions resolve in the pack of the place the actor is in
        area = ctx.actor.respond_to?(:room) ? ctx.actor.room&.area : nil
        pack = area && @engine.respond_to?(:loader) ? @engine.loader&.area_pack(area.key) : nil
        Content::Names.with_context(pack) do
          run = -> { Targeting.as(ctx.actor) { Security::Guard.section("command #{ctx.command.name}") { ctx.command.call(ctx) } } }
          # (what staff commands say is marked: a web client keeps it out of logs)
          staff = ctx.command.capability.to_s != "play" && ctx.actor.respond_to?(:tagged)
          about = staff ? nil : Presentation::Categories.of_command(ctx.command)
          if staff then ctx.actor.tagged({ "c" => "staff" }, &run)
          elsif about then Presentation::Categories.about(about, reply_to: ctx.actor, &run)
          else run.call
          end
        end
        # it did what was asked (:command comes before it runs)
        after(:command_completed, ctx)
      rescue ScriptTimeout => e
        incident = Log.exception(e, "command '#{ctx.command.name}' timed out")
        ctx.reply("{red}That command took too long and was stopped (incident #{incident}).{x}")
      rescue CommandError, ValidationError => e
        @engine.metrics&.increment("commands.failed")
        hint = YamiMUD.best_effort("name suggestion") { @suggest.for_failure(ctx, e.message) }
        ctx.reply("{yellow}#{self.class.whole(e.message.gsub(WebUI::Reference::IN_TEXT, 'that'))}#{hint ? "\n#{hint}" : ''}{x}")
        after(:command_failed, ctx, message: e.message)
      rescue PermissionDenied
        ctx.reply("{yellow}You are not permitted to do that.{x}")
      rescue StandardError, ScriptError, SystemStackError, SystemExit, SecurityError => e
        incident = Log.exception(e, "command '#{ctx.command.name}' (#{ctx.args.inspect}) by #{ctx.actor&.name}")
        @engine.metrics&.increment("commands.errors")
        ctx.reply("{red}Something went wrong running that command. It has been logged (incident #{incident}).{x}")
      ensure
        @engine.metrics&.observe("command_ms", (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0) if t0
      end

      private

      # command_completed (actor, command, args) and command_failed
      # (also message: the refusal the player read), for guidance and the
      # like. A listener's error never reaches the player.
      def after(event, ctx, **more)
        return unless @engine.events.subscribed?(event)

        @engine.events.publish(event, ctx: ctx, actor: ctx.actor, command: ctx.command.name, args: ctx.args, **more)
      end

      def split(line)
        if (target = SHORTCUTS[line[0]])
          [target, line[1..].to_s.strip]
        else
          verb, args = line.split(/\s+/, 2)
          [verb.downcase, args.to_s]
        end
      end
    end
  end
end
