# frozen_string_literal: true

module YamiMUD
  module Conditions
    # What came of asking: the tree again, each part with whether it holds
    # and what it asks for in words.
    Result = Struct.new(:op, :met, :text, :need, :quiet, :parts, :error, keyword_init: true) do
      def met? = met

      def to_h
        { "op" => op, "met" => met, "text" => text, "need" => need, "quiet" => quiet || nil, "error" => error,
          "parts" => parts&.map(&:to_h) }.compact
      end
    end

    # A condition read from text or data, ready to be asked.
    Compiled = Struct.new(:tree, :source) do
      def to_s = Expression.write(tree)
    end

    # Checks syntax and kinds; returns the compiled condition. `known`: kinds
    # a pack being loaded brings along.
    def self.compile(source, known: nil)
      tree = Expression.parse(source)
      Expression.each_term(tree) { |t| check_term!(t, known) }
      Compiled.new(tree, source)
    end

    def self.check!(source, known: nil) = compile(source, known: known) && source

    def self.check_term!(term, known)
      return unless term[0] == "is"

      _, kind, value = term
      k = Kinds::BY_ID[kind] || pack_kinds[kind]
      unless k
        return if known&.include?(kind)

        near = (Kinds::BY_ID.keys + pack_kinds.keys).filter_map { |id| (d = Commands::Suggestions.distance(kind, id, 2)) && [d, id] }.min&.last
        raise ValidationError, "there is no condition '#{kind}'#{" (did you mean #{near}?)" if near}; 'condition kinds' lists them"
      end
      raise ValidationError, "write #{k.usage}" if value.empty? && !k.usage.match?(/\A[a-z_]+(\[|\z)/) && k.usage != kind

      k.check&.call(value)
    end

    # What a pack's definition says, as the data a builder's record holds.
    def self.data_of(defn)
      JSON.parse(JSON.generate(defn.attributes.transform_keys(&:to_s)))
    rescue JSON::GeneratorError => e
      raise ValidationError, "#{defn.kind} #{defn.id}: #{e.message}"
    end

    class << self
      # Kinds content packs add (`condition_kind`), by id.
      def pack_kinds = @pack_kinds || {}
      attr_writer :pack_kinds

      def kind(id) = Kinds::BY_ID[id] || pack_kinds[id]
      def all_kinds = Kinds::LIST + pack_kinds.values
    end

    # engine.conditions: asks compiled conditions about someone somewhere,
    # says in words what is missing, and keeps the named ones. It only ever
    # reads: asking changes nothing in the game.
    class System
      MAX_NESTED = 8
      CACHE = 2000

      attr_reader :engine

      def initialize(engine)
        @engine = engine
        @cache = {}
        @named = {}
        @depth = 0
        @rng = Random.new
      end

      attr_writer :rng

      def roll = @fixed_roll || (@rng.rand * 100.0)

      # (Tests and previews: what chance:<n> throws.)
      def with_roll(value)
        was = @fixed_roll
        @fixed_roll = value
        yield
      ensure
        @fixed_roll = was
      end

      # -- named conditions -------------------------------------------------------------------------

      Named = Struct.new(:id, :where, :data, :compiled, :error, keyword_init: true) do
        def name = data["name"] || id.tr("_", " ")
        def message = data["message"].to_s.empty? ? nil : data["message"]
        def hidden? = data["hidden"] == true
      end

      # Rebuilt when packs or records change. A builder's record replaces a
      # pack's condition of the same name.
      def rebuild!
        @cache = {}
        Conditions.pack_kinds = @engine.content.all(:condition_kind).to_h do |d|
          [d.id.to_s, Kind.new(id: d.id.to_s, usage: (d[:usage] || d.id).to_s, help: d[:help].to_s, quiet: d[:quiet] == true,
                               check: d.hook(:check), test: ->(c, v) { d.hook(:met)&.call(c, v) }, pack: d.pack).freeze]
        end
        out = {}
        short = {}
        @engine.content.all(:condition).each { |d| out[d.id.to_s] = build(d.id.to_s, "pack #{d.pack}", Conditions.data_of(d)) }
        index&.all("condition")&.each do |r|
          n = build(r.key, r.where, r.data)
          out[r.key] = n
          (short[r.id] ||= []) << n unless r.key == r.id
        end
        # a plain name finds an area's condition when only one area has it
        short.each { |id, list| out[id] ||= list.first if list.size == 1 }
        @named = out
        cycles.each { |id| out[id].error = "it asks for itself, through condition:#{id}" }
        out.each_value.uniq.each { |n| Log.warn("condition #{n.id} (#{n.where}): #{n.error}") if n.error }
        self
      end

      def index = @engine.presentation&.records

      def build(id, where, data)
        Named.new(id: id, where: where, data: data, compiled: Conditions.compile(data["when"].to_s))
      rescue ValidationError => e
        Named.new(id: id, where: where, data: data, error: e.message)
      end

      def all_named = @named.values.uniq
      # near: a room; the condition of its own area comes first.
      def find(id, near: nil) = (near&.area && @named["#{near.area.key}:#{id}"]) || @named[id.to_s]

      def uses(tree)
        out = []
        Expression.each_term(tree) { |t| out << t[2] if t[0] == "is" && t[1] == "condition" }
        out
      end

      # Names that lead back to themselves.
      def cycles
        @named.keys.select do |id|
          seen = {}
          todo = @named[id].compiled ? uses(@named[id].compiled.tree) : []
          until todo.empty? || seen[id]
            n = todo.shift
            next if seen[n]

            seen[n] = true
            todo.concat(uses(@named[n].compiled.tree)) if @named[n]&.compiled
          end
          seen[id]
        end
      end

      # condition:<name>, as the kind asks it: [met, words]. Content packs'
      # older conditions of that name (exits, equipment, statistics) count.
      def named(c, id)
        if (n = find(id, near: c.place))
          return [false, n.name] if n.error || @depth >= MAX_NESTED

          @depth += 1
          begin
            r = evaluate(n.compiled, c)
          ensure
            @depth -= 1
          end
          return [r.met, n.message ? n.message : (n.hidden? ? nil : r.need || n.name), n.hidden?]
        end
        if (d = @engine.content.get(:exit_condition, id)) && d.hook?(:check)
          ok = @engine.rpg.guarded("exit_condition #{id}") { d.hook(:check).call(c.actor, c.exit, c.place, @engine.api) }
          return [ok ? true : false, d[:message]&.then { |m| m }, d[:message].nil?]
        end
        hook = @engine.gear.conditions[id] || @engine.rpg.conditions[id] or return [false, id.tr("_", " "), true]
        [@engine.rpg.guarded("condition #{id}") { hook.call(c.actor, @engine.api) } ? true : false, id.tr("_", " ")]
      end

      # -- asking --------------------------------------------------------------------------------------

      def compile(source)
        return source if source.is_a?(Compiled)

        key = source.is_a?(String) ? source : source.hash
        @cache[key] ||= begin
          @cache.clear if @cache.size >= CACHE
          Conditions.compile(source)
        end
      end

      def context(actor: nil, **rest) = Context.new(engine: @engine, actor: actor, **rest)

      def met?(source, **ctx) = ask(source, **ctx).met

      # Asks everything, also what the answer no longer depends on, so that
      # what is missing can be told in full. Never raises: what cannot be
      # asked does not hold, and says why to staff.
      def ask(source, **ctx)
        evaluate(compile(source), ctx[:context] || context(**ctx))
      rescue ValidationError => e
        Result.new(op: "is", met: false, text: source.to_s[0, 200], error: e.message, quiet: true)
      end

      def evaluate(compiled, c) = node(compiled.tree, c)

      def node(tree, c)
        case tree[0]
        when "and", "or"
          parts = tree[1].map { |t| node(t, c) }
          met = tree[0] == "and" ? parts.all?(&:met) : parts.any?(&:met)
          Result.new(op: tree[0], met: met, text: Expression.write(tree), parts: parts, need: met ? nil : need_of(tree[0], parts))
        when "not"
          part = node(tree[1], c)
          Result.new(op: "not", met: !part.met && part.error.nil?, text: Expression.write(tree), parts: [part],
                     need: part.met ? not_words(part) : nil, quiet: part.quiet)
        when "data"
          ok, why = Gear::Conditions.check(@engine, c.actor, tree[1], room: c.place)
          Result.new(op: "is", met: ok, text: Expression.write(tree), need: ok ? nil : why)
        else term(tree, c)
        end
      end

      def term(tree, c)
        _, kind, value = tree
        k = Conditions.kind(kind) or return Result.new(op: "is", met: false, text: Expression.term(tree), quiet: true, error: "no condition '#{kind}'")
        ok, need, hidden = Security::Guard.section("condition #{kind}") { k.test.call(c, value) }
        # what it asks is kept when it holds, too: a "not" before it needs the words
        Result.new(op: "is", met: ok ? true : false, text: Expression.term(tree), need: need, quiet: k.quiet || hidden || false)
      rescue StandardError, ScriptError, ScriptTimeout => e
        Log.exception(e, "condition #{Expression.term(tree)}")
        Result.new(op: "is", met: false, text: Expression.term(tree), quiet: true, error: "#{e.class}: #{e.message}"[0, 200])
      end

      # -- in words ------------------------------------------------------------------------------------

      # What a group lacks. Parts a player may not be told about are left
      # out; if one way of an "or" cannot be told, the others still are.
      def need_of(op, parts)
        missing = parts.reject(&:met)
        told = missing.reject { |p| p.quiet || p.need.to_s.empty? }.map { |p| p.op == "or" && op == "and" && p.need.include?(", or ") ? "either #{p.need}" : p.need }
        return nil if told.empty?

        # a named condition's own sentence cannot be joined to other words
        whole, words = told.partition { |w| sentence?(w) }
        return whole.first if words.empty? || (op == "and" && !whole.empty?)

        join(words, op)
      end

      def sentence?(text) = text.match?(/\A[A-Z].*[.!?]\z/m)

      def join(list, word)
        list = list.uniq
        return list.first if list.size == 1
        return list.join(" #{word} ") if list.size == 2 && list.none? { |x| x.match?(/ (?:and|or) /) }

        "#{list[0..-2].join(', ')}, #{word} #{list.last}"
      end

      def not_words(part)
        w = part.need.to_s.sub(/ \((?:you have|yours is)[^)]*\)/, "")
        w.empty? || part.op != "is" ? nil : "not #{w}"
      end

      # What a player is told: "You need an access card and Hacking 40 (you
      # have 12)." nil when nothing may be told.
      def refusal(result)
        return nil if result.met
        return nil if result.quiet || result.need.to_s.empty?

        need = result.need.strip
        # a named condition's own sentence stands as it is
        return need if sentence?(need)

        "You need #{need}."
      end

      # For builders: every part with whether it holds ("yes", "no"), with
      # what was found. Lines, indented as the brackets go.
      def preview(result, depth = 0)
        pad = "  " * depth
        mark = result.error ? "{red}error{x}" : (result.met ? "{green}yes{x}" : "{red}no{x} ")
        case result.op
        when "and", "or"
          ["#{pad}#{mark} #{result.op == 'and' ? 'all of these' : 'any of these'}:"] + result.parts.flat_map { |p| preview(p, depth + 1) }
        when "not" then ["#{pad}#{mark} not:"] + preview(result.parts.first, depth + 1)
        else
          extra = result.error || (result.need unless result.need.to_s.empty?)
          ["#{pad}#{mark} #{ANSI.escape(result.text)}#{" {dim}(#{ANSI.escape(extra)}#{'; not told to players' if result.quiet}){x}" if extra || result.quiet}".sub("(; ", "(")]
        end
      end
    end
  end
end
