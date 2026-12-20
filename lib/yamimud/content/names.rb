# frozen_string_literal: true

module YamiMUD
  module Content
    # (1.0.11) Resolving the names players and builders type for content
    # definitions (blueprints, recipes, items' sets and enhancements,
    # skills and techniques, companions, vehicles, and every other kind a
    # registry's `find` looks up), when several content packs define the
    # same name.
    #
    # Before 1.0.11 a name was matched against every definition and the
    # first one found was used: in the Ashen Dominion, "build plan watch
    # tower" planned the bundled construction pack's tower (built of
    # timber nobody there can get) instead of the game's own.
    #
    # Resolution, in order:
    #   1. an exact id ("ad_watch_tower"), or an explicit namespaced one:
    #      "<pack>:<id or name>" ("ashen_dominion:watch tower",
    #      "construction:watch_tower"), looked up in that pack's definitions;
    #   2. exact names, else names and ids beginning with the words;
    #   3. matches all from one pack: as before (the first, in that pack's
    #      order);
    #   4. matches from several packs: the one from the pack the player is
    #      in (the pack that owns the current room's area), if exactly one
    #      pack's matches remain;
    #   5. otherwise nothing is chosen: Ambiguous (a ValidationError) lists
    #      every match with its namespaced id, so the player can name it.
    #
    # The context is set per command (Commands::Dispatcher) from the
    # actor's room; scripts and the Studio have none unless they set it.
    # Content validation (--check-content, the Studio's Validation view)
    # lists every name defined by more than one pack: a warning where the
    # context can't tell them apart (one of the packs owns no areas), a
    # note where it can.
    module Names
      class Ambiguous < ValidationError
        attr_reader :choices

        def initialize(message, choices)
          super(message)
          @choices = choices
        end
      end

      module_function

      # The pack of the place a command runs in (nil: none, or no command).
      def context = Thread.current[:yamimud_names_context]&.last
      # Whether a player's or builder's typed words are being resolved (a
      # command): outside one (scripts, data), an exact id is always that id.
      def typed? = !Thread.current[:yamimud_names_context].nil?

      def with_context(pack)
        prev = Thread.current[:yamimud_names_context]
        Thread.current[:yamimud_names_context] = [true, pack]
        yield
      ensure
        Thread.current[:yamimud_names_context] = prev
      end

      def display_name(d) = (d.respond_to?(:name) ? d.name : d["name"]).to_s
      def def_id(d) = (d.respond_to?(:id) ? d.id : d["id"]).to_s

      # defs: {id => definition}; origins: {id => pack} (nil: unknown).
      # also: further exact-name matchers (a party role's abbreviation).
      # loose: a last resort matcher (achievements match inside a name).
      def pick(defs, word, origins: {}, what: "definition", also: nil, loose: nil)
        w = word.to_s.downcase.strip
        return nil if w.empty?

        list = defs.values
        if (m = w.match(/\A([a-z0-9_]+):(.+)\z/)) && origins.value?(m[1])
          list = list.select { |d| origins[def_id(d)] == m[1] }
          w = m[2].strip
          own = list.find { |d| [w, w.tr(" ", "_")].include?(def_id(d)) }
          return own if own
        else
          # an id, unless it is also a name other packs use ("watch tower"
          # is the bundled tower's id and the Ashen Dominion's tower's name)
          return defs[w] if defs[w] && !typed? # (an id given by code, exactly)

          exact = defs[w] || defs[w.tr(" ", "_")]
          if exact
            spoken = w.tr("_", " ")
            same = list.select { |d| display_name(d).downcase == spoken }
            return exact if (same.map { |d| origins[def_id(d)] } + [origins[def_id(exact)]]).uniq.size <= 1
          end
        end
        spoken = w.tr("_", " ")
        named = list.select { |d| display_name(d).downcase == w || display_name(d).downcase == spoken || also&.call(d, w) }
        cands = if named.empty?
                  wid = w.tr(" ", "_")
                  list.select { |d| def_id(d).start_with?(w) || def_id(d).start_with?(wid) || display_name(d).downcase.start_with?(w) }
                else named
                end
        cands = list.select { |d| loose.call(d, w) } if cands.empty? && loose
        return nil if cands.empty?

        packs = cands.map { |d| origins[def_id(d)] }.uniq
        return cands.first if packs.size <= 1

        if (ctx = context) && (mine = cands.select { |d| origins[def_id(d)] == ctx }).any?
          return mine.first
        end

        choices = cands.map { |d| { "id" => def_id(d), "name" => display_name(d), "pack" => origins[def_id(d)] } }
        listed = choices.map { |c| "#{c['name']} (#{[c['pack'], c['id']].compact.join(':')})" }
        raise Ambiguous.new("\"#{word.to_s.strip}\" could be #{listed[0..-2].join(', ')} or #{listed.last}: " \
                            "say which (e.g. #{[choices.first['pack'], choices.first['id']].compact.join(':')}).", choices)
      end

      SYSTEMS = %i[combat gear economy appearance vehicles companions parties notes extraction territories properties
                   construction warfare achievements].freeze

      # Every name several packs define, in a running engine (content
      # validation and the Studio).
      def ambiguities(engine)
        kinds = {}
        SYSTEMS.each do |name|
          sys = engine.respond_to?(name) ? engine.public_send(name) : nil
          defs = sys.respond_to?(:defs) ? sys.defs : nil
          next unless defs.respond_to?(:named_kinds)

          defs.named_kinds.each { |k, v| kinds["#{name}.#{k}"] = v }
        end
        if engine.respond_to?(:rpg) && (r = engine.rpg&.defs).respond_to?(:origin_table)
          kinds["rpg.skill"] = [r.skills, r.origin_table(:skill, r.skills)]
          kinds["rpg.technique"] = [r.techniques, r.origin_table(:technique, r.techniques)]
        end
        packs = engine.respond_to?(:loader) && engine.loader.respond_to?(:area_packs) ? engine.loader.area_packs : {}
        collisions(kinds, packs)
      end

      def describe(c)
        listed = c[:entries].map { |p, id| "#{p}:#{id}" }.join(", ")
        if c[:contextual]
          "\"#{c[:name]}\" (#{c[:kind]}) is defined by more than one pack (#{listed}): in each pack's areas its own is used; " \
            "elsewhere players are asked which (or name it, e.g. #{c[:entries].first.join(':')})"
        else
          "\"#{c[:name]}\" (#{c[:kind]}) is defined by more than one pack (#{listed}) and no place tells them apart: " \
            "players must name it (e.g. #{c[:entries].first.join(':')}); rename one of them"
        end
      end

      # Names (and ids) several packs define within one kind:
      # [{kind, name, entries: [[pack, id], ...], contextual}]. contextual:
      # every one of those packs owns world areas, so in each pack's areas
      # its own is chosen; elsewhere players are offered the choices.
      def collisions(kinds, area_packs)
        owning = area_packs.values.uniq
        out = []
        kinds.each do |kind, (defs, origins)|
          defs.values.group_by { |d| display_name(d).downcase }.each do |name, ds|
            packs = ds.map { |d| origins[def_id(d)] }
            next if ds.size < 2 || packs.uniq.size < 2

            out << { kind: kind.to_s, name: name, entries: ds.map { |d| [origins[def_id(d)], def_id(d)] },
                     contextual: packs.compact.uniq.size == packs.size && packs.all? { |p| owning.include?(p) } }
          end
        end
        out
      end
    end
  end
end
