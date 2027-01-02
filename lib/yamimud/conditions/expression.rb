# frozen_string_literal: true

module YamiMUD
  # Conditions that can be combined (docs/CONDITIONS.md): one small language
  # for exits, mechanisms, dialogue, quests, equipment, crafting, triggers
  # and timers.
  #
  #   item:bunker:card and skill:hacking>=40 or faction:steam_union>=200
  #
  # It is data. A condition is read into a tree of known kinds and is never
  # evaluated as Ruby, whoever wrote it.
  module Conditions
    # Reading and writing the language. Precedence, strongest first: not,
    # and, or. Brackets group. The tree:
    #
    #   ["and", [tree, ...]]  ["or", [tree, ...]]  ["not", tree]
    #   ["is", kind, value]   ["data", {...}]      (a Gear::Conditions object)
    module Expression
      MAX_LENGTH = 1000
      MAX_TERMS = 48
      MAX_DEPTH = 10

      TOKEN = /\G\s*(?:
        (?<open>\() | (?<close>\)) |
        (?<and>&&?|and\b) | (?<or>\|\|?|or\b) | (?<not>not\b|!) |
        (?<atom>[a-z_][a-z0-9_]*(?::!?[a-z0-9_:.%*\/+-]*)?(?:(?:>=|<=|!=|=|>|<)-?[a-z0-9_:.%]+)?)
      )/x

      # Does this text need the language (as opposed to one plain
      # kind:value as exits have always had)?
      def self.compound?(text) = text.to_s.match?(/[()&|]|\A\s*(?:!|not\b)|\s(?:and|or|not)\b/i)

      # Text, a list (all of them) or an object ({"all"|"any"|"not"} or a
      # single equipment-style condition) -> tree. Raises ValidationError.
      def self.parse(source)
        tree = read(source, 0)
        n = count(tree)
        raise ValidationError, "the condition is empty" if n.zero?
        raise ValidationError, "the condition has more than #{MAX_TERMS} parts" if n > MAX_TERMS

        tree
      end

      def self.read(source, depth)
        raise ValidationError, "the condition is nested more than #{MAX_DEPTH} deep" if depth > MAX_DEPTH

        case source
        when String then read_text(source)
        when Array then group("and", source.map { |s| read(s, depth + 1) })
        when Hash then read_hash(source.transform_keys(&:to_s), depth)
        else raise ValidationError, "a condition is text, a list or an object"
        end
      end

      def self.read_hash(h, depth)
        parts = h.map do |k, v|
          case k
          when "all" then group("and", Array(v).map { |s| read(s, depth + 1) })
          when "any" then group("or", Array(v).map { |s| read(s, depth + 1) })
          when "not" then ["not", read(v, depth + 1)]
          end
        end
        rest = h.except("all", "any", "not")
        parts.compact!
        parts << ["data", Props.check!(rest)] unless rest.empty?
        group("and", parts)
      end

      def self.group(op, list)
        raise ValidationError, "an empty #{op == 'and' ? '"all"' : '"any"'} says nothing" if list.empty?

        list.size == 1 ? list.first : [op, list]
      end

      def self.read_text(text)
        raise ValidationError, "the condition is longer than #{MAX_LENGTH} characters" if text.length > MAX_LENGTH

        t = text.strip
        if t.start_with?("{", "[")
          begin
            return read(JSON.parse(t, max_nesting: MAX_DEPTH + 2), 0)
          rescue JSON::ParserError
            raise ValidationError, "the condition is not valid JSON"
          end
        end
        # "skill:hacking >= 40" is one thing, however it is spaced
        t = t.downcase.gsub(/\s*(>=|<=|!=|=|>|<)\s*/, '\1')
        list = tokens(t)
        tree, rest = or_part(list, 0)
        unless rest == list.size
          kind, word = list[rest]
          raise ValidationError, kind == :close ? "a ')' too many" : "join '#{word}' with 'and' or 'or'"
        end
        tree
      end

      def self.tokens(text)
        out = []
        pos = 0
        while pos < text.length && text[pos..].match?(/\S/)
          m = TOKEN.match(text, pos)
          raise ValidationError, "'#{text[pos..].strip[0, 24]}': write kind:value, joined with and, or, not and brackets" unless m && m.end(0) > pos

          kind = %i[open close and or not atom].find { |k| m[k] }
          out << [kind, m[kind]]
          pos = m.end(0)
        end
        raise ValidationError, "the condition is empty" if out.empty?
        raise ValidationError, "the condition is too long" if out.size > MAX_TERMS * 4

        out
      end

      def self.or_part(list, i, depth = 0)
        parts = []
        loop do
          t, i = and_part(list, i, depth)
          parts << t
          break unless list[i]&.first == :or

          i += 1
        end
        [group("or", parts), i]
      end

      def self.and_part(list, i, depth)
        parts = []
        loop do
          t, i = one(list, i, depth)
          parts << t
          break unless list[i]&.first == :and

          i += 1
        end
        [group("and", parts), i]
      end

      def self.one(list, i, depth)
        raise ValidationError, "the condition is nested more than #{MAX_DEPTH} deep" if depth > MAX_DEPTH

        kind, word = list[i]
        case kind
        when :not
          t, i = one(list, i + 1, depth + 1)
          [["not", t], i]
        when :open
          t, i = or_part(list, i + 1, depth + 1)
          raise ValidationError, "a ')' is missing" unless list[i]&.first == :close

          [t, i + 1]
        when :atom then [atom(word), i + 1]
        when nil then raise ValidationError, "the condition ends too soon"
        else raise ValidationError, "something is missing before '#{word}'"
        end
      end

      # "skill:hacking>=40" -> ["is", "skill", "hacking>=40"]; the older
      # "flag:!x" of exits is the same as "not flag:x", and "x!=5" is "not x=5".
      def self.atom(word)
        return ["not", atom(word.sub("!=", "="))] if word.include?("!=")

        kind, value = word.split(":", 2)
        kind, op, n = kind.partition(/>=|<=|=|>|</) if value.nil?
        value = "#{op}#{n}" if op && !op.empty?
        value = value.to_s
        return ["not", ["is", kind, value.delete_prefix("!")]] if value.start_with?("!")

        ["is", kind, value]
      end

      def self.count(tree)
        case tree[0]
        when "and", "or" then tree[1].sum { |t| count(t) }
        when "not" then count(tree[1])
        else 1
        end
      end

      def self.each_term(tree, &blk)
        case tree[0]
        when "and", "or" then tree[1].each { |t| each_term(t, &blk) }
        when "not" then each_term(tree[1], &blk)
        else blk.call(tree)
        end
      end

      # The tree as text, with brackets wherever and and or meet, so that
      # what binds to what is never left to the reader.
      def self.write(tree, inside: nil)
        case tree[0]
        when "and", "or"
          s = tree[1].map { |t| write(t, inside: tree[0]) }.join(" #{tree[0]} ")
          inside ? "(#{s})" : s
        when "not" then "not #{write(tree[1], inside: 'not')}"
        when "data" then JSON.generate(tree[1])
        else term(tree)
        end
      end

      def self.term(tree)
        _, kind, value = tree
        value.empty? || value.match?(/\A[<>=]/) ? "#{kind}#{value}" : "#{kind}:#{value}"
      end
    end
  end
end
