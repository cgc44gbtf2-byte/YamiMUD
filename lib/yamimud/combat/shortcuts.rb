# frozen_string_literal: true

module YamiMUD
  module Combat
    # (1.0.16) Technique shortcuts: type a short word ("tf bandit") or a
    # technique's name ("twin fang bandit") instead of "perform twin fang
    # bandit".
    #
    #   * Default aliases come from content: a combat action's `aliases`
    #     (`combat_action :x, aliases: %w[tf]`, or `configure_combat_action`
    #     from another pack). They are checked when content loads: a word
    #     that is badly formed, a command's name or alias, a direction, a
    #     reserved word, or the default of two actions is a problem (an
    #     error to --check-content) and is not used.
    #   * A player's own aliases are kept on the character by the action's
    #     id (so a renamed technique keeps them): "tech_aliases" => { word
    #     => id, or false for a default they switched off }.
    #
    # A line is read in this order: a command's exact name or alias; the
    # player's own alias; a default alias; a command's abbreviation; an
    # exit; a technique's name (exact, or the start of one name only). Where
    # a word could mean two of the player's techniques they are listed and
    # nothing happens: a shortcut never runs the wrong technique.
    #
    # What it runs is the 'perform' command, with every check, cost,
    # cooldown and timing of a technique used by name.
    class Shortcuts
      WORD = /\A[a-z][a-z0-9]{0,11}\z/
      # never a technique's shortcut, whatever commands a game has
      RESERVED = %w[alias aliases autotech rotation perform quit help look say tell who abilities
                    combat target attack flee kill stop yes no all self me here].freeze

      attr_reader :engine

      def initialize(engine)
        @engine = engine
        @cache_key = nil
      end

      def config(key, default) = @engine.config["combat.aliases.#{key}"].then { |v| v.nil? ? default : v }
      def enabled? = config("enabled", true) && combat&.enabled?
      def combat = @engine.combat
      def defs = combat.defs

      # -- the defaults -------------------------------------------------------------------------------------

      # word => action id, the problems found, rebuilt when combat content
      # or the commands change.
      def table
        key = [defs.version, @engine.commands.version]
        return @table if @cache_key == key

        @problems = []
        seen = {}
        bad = Set.new
        defs.all(:action).each_value do |d|
          next if d["users"].to_s == "npcs"

          Array(d["aliases"]).each do |w|
            word = w.to_s.downcase
            if (why = unusable_word(word))
              @problems << "combat action #{d.id}: alias '#{w}' #{why}"
              next
            end
            if seen.key?(word) && seen[word] != d.id
              @problems << "combat action #{d.id}: alias '#{word}' is also #{seen[word]}'s (an alias belongs to one action)"
              bad << word
              next
            end
            seen[word] = d.id
          end
        end
        bad.each { |w| seen.delete(w) }
        @cache_key = key
        @words_of = seen.keys.group_by { |w| seen[w] }
        @table = seen.freeze
      end

      def problems
        table
        @problems.dup
      end

      # Why a word can't be a shortcut, or nil.
      def unusable_word(word)
        return "must be a letter then up to 11 letters or digits" unless WORD.match?(word)
        return "is reserved" if RESERVED.include?(word)
        return "is a direction" if Directions::ABBREV.key?(word) || Directions::LIST.include?(word)
        return "is a command" if command_words.include?(word)

        nil
      end

      def command_words
        @command_words = nil if @command_words_at != @engine.commands.version
        @command_words_at = @engine.commands.version
        @command_words ||= @engine.commands.all.flat_map { |c| [c.name] + c.aliases }.to_set
      end

      # Default aliases of an action (those that survived the checks).
      def defaults_of(id)
        table
        @words_of[id.to_s] || []
      end

      # -- a player's own -----------------------------------------------------------------------------------

      def own(char) = (char["tech_aliases"].is_a?(Hash) ? char["tech_aliases"] : {})

      def write_own(char, h)
        char["tech_aliases"] = h.empty? ? nil : h
        @engine.world.mark_dirty(char)
      end

      # The action a word means for this character: [definition, nil], or
      # [nil, message] (ambiguous, unusable, gone), or nil (not a shortcut).
      def resolve(char, word)
        w = word.to_s.downcase
        mine = own(char)
        if mine.key?(w)
          return nil if mine[w] == false # a default they switched off

          d = defs.get(:action, mine[w]) or
            return [nil, "'#{w}' was for a technique that no longer exists ('alias remove #{w}')."]
          return check(char, d)
        end
        id = table[w] or return nil
        d = defs.get(:action, id) or return nil
        check(char, d, quiet: true)
      end

      # Usable now? (A default that isn't theirs is not a shortcut at all.)
      def check(char, d, quiet: false)
        why = usable?(char, d)
        return [d, nil] if why.nil?
        return nil if quiet && why == :unknown

        [nil, why == :unknown ? "You don't know #{d.name}." : "You can't use #{d.name} now: #{why}."]
      end

      def usable?(char, d)
        cb = combat.combatant_of(char)
        return :unknown if d["users"].to_s == "npcs"
        return :unknown if d["uses"].to_s == "natural" && char.is_a?(Character) && Array(combat.proto_combat(cb)["natural"]).empty?

        rpg = @engine.rpg
        why = rpg.respond_to?(:technique_check) ? rpg.technique_check(cb, d.id) : nil
        return nil unless why
        return :unknown if why.start_with?("you haven't learned") || !known?(char, d)

        why
      end

      def known?(char, d)
        rpg = @engine.rpg
        return true unless rpg.respond_to?(:technique_actions)

        Array(rpg.technique_actions[d.id]).any? { |t| rpg.technique_known?(char, t.id) }
      end

      # Every action this character might name: what they can use now, and
      # what they know but can't use at the moment (a set's power, say).
      def candidates(char)
        cb = combat.combatant_of(char)
        usable = combat.usable_actions(cb)
        rpg = @engine.rpg
        known = rpg.respond_to?(:technique_actions) ? rpg.technique_actions.filter_map { |aid, ts| ts.any? { |t| rpg.technique_known?(char, t.id) } ? defs.get(:action, aid) : nil } : []
        (usable | known).reject { |d| d["users"].to_s == "npcs" }
      end

      # A technique by words: its name, a word that is one of its
      # shortcuts, its id, or the start of exactly one name. [d, nil] or
      # [nil, message].
      def find(char, phrase, among: nil)
        p = phrase.to_s.downcase.strip
        return [nil, "Which technique?"] if p.empty?

        list = among || candidates(char)
        if (r = resolve(char, p)) && r.first && list.include?(r.first)
          return r
        end

        exact = list.select { |d| d.name.downcase == p || d.id == p.tr(' ', '_') }
        return [exact.first, nil] if exact.size == 1

        starts = list.select { |d| d.name.downcase.start_with?(p) }
        return [starts.first, nil] if starts.size == 1
        return [nil, ambiguous(p, starts)] if starts.size > 1

        [nil, "You know no technique called #{phrase}."]
      end

      def ambiguous(word, list)
        names = list.map(&:name).uniq.sort
        "'#{word}' could be #{names.first(8).join(', ')}#{names.size > 8 ? " and #{names.size - 8} more" : ''}: say more of the name."
      end

      # -- dispatching --------------------------------------------------------------------------------------

      # The shortcut a typed word means: [perform command, args] to run,
      # a message to show (true after showing it), or nil (not ours).
      def expand(session, char, verb, args)
        return nil unless enabled? && char.is_a?(Character)

        r = resolve(char, verb) or return nil
        d, why = r
        unless d
          session.send_line("{yellow}#{why}{x}")
          return true
        end
        perform_with(session, d, args)
      end

      # A line that is no command at all, read as a technique's name ("twin
      # fang bandit"): the longest run of leading words that names one.
      def by_name(session, char, line)
        return nil unless enabled? && config("names", true) && char.is_a?(Character)

        words = line.to_s.strip.split(/\s+/)
        list = candidates(char)
        words.size.downto(1) do |n|
          phrase = words.first(n).join(" ").downcase
          exact = list.select { |d| d.name.downcase == phrase }
          starts = exact.empty? ? list.select { |d| d.name.downcase.start_with?(phrase) } : exact
          next if starts.empty?
          # one word that only starts a name is too loose to act on (a typo
          # of a command must not throw a punch)
          next if exact.empty? && n == 1 && words.first.size < 4

          if starts.size > 1
            session.send_line("{yellow}#{ambiguous(phrase, starts)}{x}")
            return true
          end
          d = starts.first
          why = usable?(char, d)
          if why
            session.send_line("{yellow}You can't use #{d.name} now: #{why}.{x}") unless why == :unknown
            return why == :unknown ? nil : true
          end
          return perform_with(session, d, words.drop(n).join(" "))
        end
        nil
      end

      def perform_with(session, d, args)
        cmd = @engine.commands.find("perform") or return nil
        role = session.account&.role || "player"
        return nil unless cmd.allowed?(role)

        [cmd, "#{d.id} #{args}".strip]
      end

      # -- the alias command --------------------------------------------------------------------------------

      def max_own = config("max_personal", 100).to_i

      # Make, remove, reset. Returns the reply.
      def set(char, word, phrase)
        w = word.to_s.downcase
        if (why = unusable_word(w))
          raise ValidationError, "'#{word}' can't be a shortcut: it #{why}."
        end
        d, msg = find(char, phrase)
        raise ValidationError, msg unless d

        mine = own(char).dup
        raise ValidationError, "You have #{max_own} shortcuts already ('alias remove <word>' frees one)." if !mine.key?(w) && mine.size >= max_own

        before = table[w] && defs.get(:action, table[w])
        mine[w] = d.id
        write_own(char, mine)
        note = before && before.id != d.id ? " (instead of #{before.name}, its default)" : ""
        abbrev = @engine.commands.lookup(w, "player")
        note += " ('#{w}' was short for '#{abbrev.name}': type more of it for that)" if abbrev
        "'#{w}' is now #{d.name}#{note}."
      end

      def remove(char, word)
        w = word.to_s.downcase
        mine = own(char).dup
        if mine.key?(w) && mine[w] != false
          was = defs.get(:action, mine[w])
          if table[w] then mine[w] = false else mine.delete(w) end
          write_own(char, mine)
          return "'#{w}' no longer means #{was ? was.name : 'anything'}#{table[w] ? ' (its default is off too: alias reset ' + w + ' brings it back)' : ''}."
        end
        if (id = table[w]) && mine[w] != false && (d = defs.get(:action, id)) && usable?(char, d) != :unknown
          mine[w] = false
          write_own(char, mine)
          return "'#{w}' no longer means #{d.name} for you ('alias reset #{w}' brings it back)."
        end
        raise ValidationError, "You have no shortcut '#{w}'."
      end

      def reset(char, word)
        mine = own(char).dup
        if word.to_s.downcase == "all"
          n = mine.size
          write_own(char, {})
          return n.zero? ? "You had no shortcuts of your own." : "Your #{n} shortcut#{'s' unless n == 1} are gone; the defaults are back."
        end
        w = word.to_s.downcase
        raise ValidationError, "You have no shortcut '#{w}' of your own." unless mine.key?(w)

        mine.delete(w)
        write_own(char, mine)
        d = table[w] && defs.get(:action, table[w])
        d && usable?(char, d) != :unknown ? "'#{w}' is #{d.name} again (its default)." : "'#{w}' is gone."
      end

      # Your own shortcuts (and defaults you switched off).
      def own_rows(char)
        own(char).sort.map do |w, id|
          if id == false
            d = table[w] && defs.get(:action, table[w])
            [w, d ? "#{d.name} (default, off)" : "(off)"]
          else
            d = defs.get(:action, id)
            [w, d ? d.name : "(a technique that no longer exists)"]
          end
        end
      end

      # Every technique this character has, with the shortcuts that reach it.
      def all_rows(char)
        mine = own(char)
        candidates(char).sort_by { |d| [d["order"].to_i, d.name] }.map do |d|
          words = defaults_of(d.id).reject { |w| mine.key?(w) } + mine.select { |_, v| v == d.id }.keys
          why = usable?(char, d)
          [d, words.sort, why]
        end
      end

      # (GMCP and the web client)
      def payload(char)
        all_rows(char).map do |d, words, why|
          # usable: nothing but a cooldown stands in the way; cooldown: seconds
          # left when sent (a client counts it down; 1.0.18)
          left = combat.cooldown_left(combat.combatant_of(char), d)
          { "name" => d.name, "aliases" => words, "usable" => why.nil?, "ready" => why.nil? && left.zero?, "cooldown" => left.ceil }
        end
      end
    end
  end
end
