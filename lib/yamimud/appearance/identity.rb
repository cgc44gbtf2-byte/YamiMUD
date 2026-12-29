# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Who someone is taken for (mixed into Appearance::System).
    #
    # Four things are kept apart:
    #   * the entity's permanent internal id (never shown to players: no
    #     command, room text or client message carries it);
    #   * its actual name (entity.name);
    #   * the persona it presents: its own id, or, behind a disguise or a
    #     transformation that hides who it is, "<id>~<instance>", a
    #     separate identity others can learn without learning the person
    #     behind it;
    #   * what each observer knows: recognition records in the observer's
    #     saved data ("known": {persona => {"n" name, "how", "at"}}), keyed
    #     by persona ids, never by names (names change; ids do not).
    #
    # Recognition modes (policy "recognition"): "names", everyone shown by
    # their name unless disguised (the traditional MUD), or "introductions",
    # strangers shown by what they look like ("a tall, silver-haired man")
    # until introduced or remembered. NPCs follow "npc_names" (and their
    # prototype's appearance "known").
    #
    # Text that names people carries person references (Entity#pn), which
    # each reader's connection resolves to what that reader would call them
    # (#resolve): one message, as many versions as there are readers.
    module Identity
      Persona = Struct.new(:key, :instance, :def, :difficulty, :kind, keyword_init: true)

      # (1.0.12: past an indent too, "  † a scrap vulture is slain!")
      LINE_START = /(?:\A|\n) *(?:\{[@a-z#0-9_]+\})*(?:[^\p{L}\p{N}\s{\[(]\s)?(?:\{[@a-z#0-9_]+\})*\z/

      def ref(e)
        return e.name unless active? && e.is_a?(Actor)

        "#{MARK_OPEN}#{e.id}#{MARK_CLOSE}"
      end

      def ref_possessive(e)
        return possessive_word(e.name) unless active? && e.is_a?(Actor)

        "#{MARK_OPEN}#{e.id}'#{MARK_CLOSE}"
      end

      def possessive_word(name) = name.end_with?("s") ? "#{name}'" : "#{name}'s"

      # Person references in `text`, as `reader` would put them.
      def resolve(text, reader)
        s = text.to_s
        return s unless s.include?(MARK_OPEN)

        s.gsub(MARK_RE) do
          raw = Regexp.last_match(1)
          pos = Regexp.last_match.begin(0)
          poss = raw.end_with?("'")
          id = poss ? raw[0..-2] : raw
          target = world&.find(id)
          word = if target.nil? then "someone"
                 elsif reader.nil? || !active? then target.name
                 else display_name(target, reader)
                 end
          word = possessive_word(word) if poss
          before = s[0, pos]
          # (1.0.12: a line's start counts too, after colour tags and one mark: "\n{yellow}✦ the ...")
          sentence_start = before.match?(/\A(?:\{[a-z#0-9]+\}|\s)*\z/) || (before.match?(/[.!?]["')]?(?:\{[a-z#0-9]+\}|\s)+\z/) && !before.match?(/\bvs\.\s+\z/)) ||
                           before.end_with?("\n") || before.match?(LINE_START)
          sentence_start ? Grammar.cap(word) : word
        end
      end

      # Every string in a client message, resolved for its reader.
      def resolve_data(data, reader)
        case data
        when String then resolve(data, reader)
        when Array then data.map { |x| resolve_data(x, reader) }
        when Hash then data.transform_values { |x| resolve_data(x, reader) }
        else data
        end
      end

      # -- personas ------------------------------------------------------------------------------

      # The identities `e` presents: its own, unless something hides who it
      # is. The strongest concealment wins (a mask over a transformation).
      def persona(e, look = nil, cov = nil)
        return build_persona(e, look, cov) if look # (while building: no memo)

        memo(e, :persona) { build_persona(e, cached_look(e), cached_coverage(e)) }
      end

      def build_persona(e, look, cov)
        cov ||= cached_coverage(e)
        hiding = []
        look.disguises.each do |inst|
          d = inst[:def]
          next unless d["identity"] || Array(d["conceals"]).include?("identity")

          hiding << Persona.new(key: "#{e.id}~#{inst[:id]}", instance: inst[:id], def: d,
                                difficulty: (d["difficulty"] || 50).to_f, kind: d["kind"])
        end
        look.transforms.each do |x, d|
          next unless %w[harder unrecognizable].include?(d["recognition"])

          hiding << Persona.new(key: "#{e.id}~#{x['id']}", instance: x["id"], def: d,
                                difficulty: d["recognition"] == "unrecognizable" ? Float::INFINITY : (d["difficulty"] || 50).to_f,
                                kind: "transformation")
        end
        parts = Array(look.template&.[]("identity_parts") || policy("identity_parts"))
        if hiding.empty? && !parts.empty? && (parts - cov.covered.to_a).empty?
          hiding << Persona.new(key: "#{e.id}~covered", instance: "covered", def: nil,
                                difficulty: policy("cover_difficulty").to_f, kind: "cover")
        end
        return Persona.new(key: e.id, instance: nil, def: nil, difficulty: 0.0, kind: nil) if hiding.empty?

        hiding.max_by(&:difficulty)
      end

      # The persona `observer` takes `e` for: the hiding one, unless the
      # observer has seen through it.
      def persona_for(observer, e)
        p = persona(e)
        return p if p.instance.nil? || observer.nil?
        return Persona.new(key: e.id, instance: nil, def: nil, difficulty: 0.0, kind: nil) if observer.equal?(e) || sees_through?(observer, e, p)

        p
      end

      # -- names -----------------------------------------------------------------------------------

      def record(observer, key) = observer.appearance_data? ? observer.appearance_data.dig("known", key) : nil

      def npc_named?(e)
        return false unless e.is_a?(Mobile)

        known = proto_look(e)["known"]
        return known == true || known.to_s == "true" unless known.nil?

        policy("npc_names") == "visible"
      end

      # What `observer` calls `e`: its name, the name they know it by, or a
      # description ("a tall, silver-haired man"); "someone" if they can't
      # perceive it at all.
      def display_name(e, observer, distance: 0)
        return e.name unless active? || @previewing
        return e.name if observer.nil? || observer.equal?(e)

        level = perception(observer, e, distance: distance)
        return "someone" if level == :none
        return Grammar.with_article(short(e, observer, vague: true)) if level == :vague

        # (remembered with the target's look; the observer's generation moves
        # when they learn a name or see through a disguise)
        memo(e, :name, [observer.id, appearance_gen(observer)]) { name_for(e, observer) }
      end

      def name_for(e, observer)
        return e.name unless e.is_a?(Actor)

        p = persona_for(observer, e)
        rec = record(observer, p.key)
        return rec["n"] if rec
        return e.name if p.instance.nil? && (policy("recognition") == "names" ? true : npc_named?(e)) && !e.is_a?(Vehicle)

        Grammar.with_article(short(e, observer))
      end

      # Does `observer` know who `e` presents itself as (a record, or a
      # visible name)?
      def recognized?(observer, e)
        p = persona_for(observer, e)
        return true if record(observer, p.key)

        p.instance.nil? && (policy("recognition") == "names" || npc_named?(e))
      end

      # Targeting: does `word` name `e` for `observer`? The words of what
      # they see, the name they know; the real name only where it shows.
      #
      # Perception decides what counts: nothing for someone unseen; only the
      # words of the shape for someone seen vaguely (no name, no detail: in
      # dim light Cy is "a very tall figure", not "Cy" or "red-haired");
      # everything visible for someone seen fully (senses that let an
      # observer see in the dark or through walls make it full).
      def matches_for?(e, observer, word)
        return e.matches?(word) unless active? && (e.is_a?(Actor) || e.is_a?(Vehicle)) && observer && !observer.equal?(e)

        level = perception(observer, e)
        return false if level == :none

        w = word.to_s.downcase
        return false if w.empty?
        return words_match?([short(e, observer, vague: true)], w) if level == :vague
        return e.matches?(word) unless e.is_a?(Actor) # (a vehicle seen clearly: its name and keywords)

        p = persona_for(observer, e)
        names = []
        if (rec = record(observer, p.key))
          names << rec["n"]
        elsif p.instance.nil? && (policy("recognition") == "names" || npc_named?(e))
          return true if e.matches?(w)
        end
        names << short(e, observer)
        words_match?(names, w)
      end

      # A word or the whole of a phrase ("a tall man"), against names.
      def words_match?(names, w)
        return true if names.any? { |n| Grammar.with_article(n).downcase == w }

        names.any? { |n| n.downcase == w || n.downcase.scan(/[[:alnum:]][[:alnum:]'-]*/).any? { |k| k.start_with?(w) } }
      end

      # -- introductions and remembering -------------------------------------------------------------

      def known_table(observer) = (observer.appearance_data["known"] ||= {})

      def put_record(observer, key, name, how)
        name = clean_text(name, 40, "Name")
        change(observer, quiet: true) do |d|
          k = (d["known"] ||= {})
          k.delete(key)
          k[key] = { "n" => name, "how" => how, "at" => wall_now.round }
          k.shift while k.size > policy("max_known").to_i
        end
        name
      end

      # `actor` introduces themselves to `to` (one observer or many), by
      # their name or an alias. The record is for the persona they present
      # now: introducing yourself masked teaches the mask's name, not yours.
      def introduce(actor, to, as: nil)
        list = Array(to).reject { |o| o.equal?(actor) || !o.is_a?(Character) && !o.is_a?(Mobile) }
        raise ValidationError, "There's nobody to introduce yourself to." if list.empty?

        name = as ? clean_text(as, 40, "Name") : actor.name
        list.each do |o|
          next unless perceives?(o, actor)

          key = persona_for(o, actor).key
          put_record(o, key, name, "introduced") if o.is_a?(Character)
          emit(:identity_introduced, actor: actor, observer: o, name: name, alias: !as.nil?)
        end
        name
      end

      def remember(observer, target, name)
        raise ValidationError, "You can't make them out well enough to remember them." unless perception(observer, target) == :full

        key = persona_for(observer, target).key
        n = put_record(observer, key, name, "remembered")
        emit(:identity_recognized, observer: observer, target: target, name: n, how: "remembered")
        n
      end

      # Forgets by name (or by someone present).
      def forget(observer, word, room_list = [])
        table = observer.appearance_data? ? observer.appearance_data["known"] || {} : {}
        w = word.to_s.downcase.strip
        key = table.find { |_, r| r["n"].downcase == w }&.first
        if key.nil? && (t = room_list.find { |e| matches_for?(e, observer, w) })
          key = persona_for(observer, t).key
          key = nil unless table.key?(key)
        end
        raise ValidationError, "You don't remember anyone by that name." unless key

        name = table[key]["n"]
        change(observer, quiet: true) { |d| d["known"].delete(key) }
        emit(:identity_forgotten, observer: observer, name: name)
        name
      end

      def identities(observer)
        table = observer.appearance_data? ? observer.appearance_data["known"] || {} : {}
        # (persona keys hold internal ids: never part of what players see)
        table.map { |_key, r| { "name" => r["n"], "how" => r["how"], "at" => r["at"] } }
             .sort_by { |r| r["name"].downcase }
      end
    end
  end
end
