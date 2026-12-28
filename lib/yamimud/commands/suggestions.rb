# frozen_string_literal: true

module YamiMUD
  module Commands
    # (1.0.26) What a mistyped line probably meant: near spellings of the
    # commands, techniques, exits, help topics, items and people the player
    # could have named (docs/HELP.md#mistyped-commands-1026). Only ever
    # words: nothing suggested is run. Candidates come from the same
    # tables the commands use, asked as the player: commands their role may
    # use, techniques they know, what they carry or can see here, exits
    # they can see, help they may read. So nothing hidden is named.
    #
    # Switched off with game.suggestions: false.
    class Suggestions
      MAX = 3
      # A command that found nothing by the name it was given.
      NOT_FOUND = /you don't see|you don't have|you have no\b|aren't here|isn't here|there is no\b|there's no\b|no such\b|nothing called|you aren't carrying|attack whom/i
      PLACEHOLDER = /<([^>]+)>/
      PEOPLE = /player|someone|person|who\b|target|foe|npc|character|companion/i

      def initialize(engine)
        @engine = engine
      end

      def enabled? = @engine.config["game.suggestions"] != false

      # For a line no command, exit or technique answered: "Unknown
      # command. Did you mean 'equipment'?" or nil.
      def unknown(actor, role, line)
        return nil unless enabled?

        verb = line.to_s.split(/\s+/, 2).first.to_s.downcase
        return nil unless verb.match?(/\A[a-z][a-z' -]{1,30}\z/)

        words = near(verb, commands(role) + exits(actor))
        words = near(line.to_s.downcase, techniques(actor)) if words.empty?
        return "Unknown command. Did you mean #{list(words)}?" unless words.empty?

        topic = near(line.to_s.downcase, topics(role)).first
        topic && "Unknown command. There is help on '#{topic}': type 'help #{topic}'."
      end

      # What to add to a command's refusal: a near name of something the
      # player could have meant, or nil. `message` is what they are told.
      def for_failure(ctx, message)
        return nil unless enabled? && ctx.actor.is_a?(Character) && !ctx.args.empty? && NOT_FOUND.match?(message.to_s)

        pool = things(ctx.actor)
        pool += techniques(ctx.actor) if %w[use techniques learn autotech attack].include?(ctx.command.name)
        phrase = ctx.args.downcase
        [phrase, *phrase.split(/\s+/)].uniq.each do |w|
          next if w.size < 3 || pool.include?(w)

          words = near(w, pool)
          return "Did you mean #{list(words)}?" unless words.empty?
        end
        nil
      end

      # "Inspect what?" before a usage line, when nothing was given.
      def self.question(command)
        want = command.usage.to_s[PLACEHOLDER, 1] or return nil
        return nil if command.usage.to_s.strip.start_with?("#{command.name} [")

        "#{command.name.capitalize} #{want.match?(PEOPLE) && !want.match?(/item/i) ? 'whom' : 'what'}?"
      end

      # -- candidates --------------------------------------------------------------------------------

      def commands(role) = @engine.commands.available_to(role).select { |c| c.name.size > 1 }.map(&:name)

      def exits(actor)
        room = actor.respond_to?(:room) ? actor.room : nil
        return [] unless room

        room.exits.values.select { |ex| @engine.world.exit_visible?(room, ex, actor) }.map(&:direction)
      end

      # Techniques the character knows, by name, and their own shortcuts.
      def techniques(actor)
        return [] unless actor.is_a?(Character) && @engine.rpg.enabled? && @engine.rpg.skills?

        names = @engine.rpg.techniques_at_hand(actor).map { |t| t.name.downcase }
        names += @engine.shortcuts.own(actor).keys if @engine.respond_to?(:shortcuts)
        names
      rescue StandardError
        []
      end

      # Words for what is carried or can be seen here.
      def things(actor)
        room = actor.room
        seen = room ? room.contents.select { |e| !e.equal?(actor) && visible?(e, actor) } : []
        (actor.contents + seen).flat_map do |e|
          next [] if e.is_a?(Character) && !named?(e, actor)

          e.is_a?(Character) ? [e.name.downcase] : e.keywords.map { |k| k.to_s.downcase }
        end.uniq
      end

      def topics(role)
        @engine.presentation.help.topic_names(role)
      rescue StandardError
        []
      end

      # -- matching -----------------------------------------------------------------------------------

      # The nearest words by edit distance (a swap of two letters counts
      # once): at most one change for short words, two for longer ones,
      # three for long phrases. Nearest first, then the same first letter.
      def near(word, pool)
        w = word.to_s.downcase
        limit = w.size <= 5 ? 1 : (w.size <= 9 ? 2 : 3)
        pool.uniq.filter_map do |c|
          next if (c.size - w.size).abs > limit

          d = self.class.distance(w, c, limit)
          [d, c[0] == w[0] ? 0 : 1, c] if d && d.positive?
        end.sort.then { |r| r.empty? ? [] : r.select { |x| x[0] == r[0][0] } }.first(MAX).map(&:last)
      end

      # Optimal string alignment distance, or nil when more than `limit`.
      # (1.0.31: over arrays of letters, without blocks: this runs for
      # every name there is, at every typing mistake.)
      def self.distance(a, b, limit = 3)
        a = a.chars
        b = b.chars
        n = b.size
        prev2 = nil
        prev = (0..n).to_a
        i = 0
        while i < a.size
          ca = a[i]
          cur = [least = i + 1]
          j = 0
          while j < n
            v = prev[j]
            v += 1 unless ca == b[j]
            x = prev[j + 1] + 1
            v = x if x < v
            x = cur[j] + 1
            v = x if x < v
            if prev2 && j.positive? && ca == b[j - 1] && a[i - 1] == b[j]
              x = prev2[j - 1] + 1
              v = x if x < v
            end
            cur << v
            least = v if v < least
            j += 1
          end
          return nil if least > limit

          prev2 = prev
          prev = cur
          i += 1
        end
        prev[n] <= limit ? prev[n] : nil
      end

      private

      def visible?(e, actor)
        return false if e.respond_to?(:flag?) && (e.flag?("hidden") || e.flag?("invisible"))

        Targeting.visible?(e, actor)
      end

      # A player only by a name this one knows them by.
      def named?(e, actor) = Targeting.match?(e, e.name.downcase, actor)

      def list(words)
        q = words.map { |w| "'#{w}'" }
        q.size > 1 ? "#{q[0..-2].join(', ')} or #{q.last}" : q.first
      end
    end
  end
end
