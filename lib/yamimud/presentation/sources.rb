# frozen_string_literal: true

module YamiMUD
  module Presentation
    # (1.0.11) What a modifier, an effect or a skill's access comes from,
    # in words a player knows: "the Kharn Greatblade", "the Bastion
    # Warplate set", "your weapon rank", "Second Heart", never
    # "item:i-mxsgj19k0272f" or "ad_passive". Used by every command that
    # shows sources to players (stats, resources, skills, effects).
    #
    # Built in: item:<id>, ascension:<id>, set:<id>, technique:<id> and
    # tech:<id>, rank:<kind>, resonance:<id>, state:<id>, injury:<id>,
    # spell:<id>, modification:<id>, encumbrance. A content pack names its
    # own sources:
    #
    #   modifier_source_label(:ad_passive) { |source, modifier_id, entity, api| "Second Heart" }
    #
    # (the hook answers nil to fall back). Anything else is shown with its
    # words: "spell:slow" as "slow", "admin" as "admin".
    module Sources
      module_function

      def label(engine, source, entity: nil, modifier_id: nil)
        src = source.to_s
        return "" if src.empty?

        kind, id = src.split(":", 2)
        if (hook = engine.respond_to?(:rpg) && engine.rpg&.defs&.hooks&.dig(:source_labels, kind))
          text = YamiMUD.best_effort("modifier source #{kind}") { hook.call(src, modifier_id.to_s, entity, engine.api) }
          return text.to_s unless text.to_s.empty?
        end
        builtin(engine, kind, id, entity) || words(id || kind)
      end

      def builtin(engine, kind, id, entity)
        case kind
        when "item", "ascension"
          item = engine.world.find(id.to_s) || entity.respond_to?(:items) && entity.items.find { |i| i.id == id }
          name = item&.name || "equipment"
          kind == "ascension" ? "the ascension of #{name}" : name
        when "set" then (n = defn(engine.gear, :set, id)) && "the #{n} set"
        when "technique", "tech" then engine.rpg.defs.technique(id.to_s.split(":").first)&.name
        when "rank" then "your #{words(id)} rank"
        when "resonance" then (n = defn(engine.gear, :resonance, id)) ? "#{n} resonance" : "resonance"
        when "state" then defn(engine.combat, :state, id)
        when "injury" then (n = defn(engine.combat, :injury, id)) && "an injury (#{n.downcase})"
        when "modification" then defn(engine.appearance, :modification, id)
        when "encumbrance" then "what you carry"
        # (1.0.12) appearance effects' own sources, in words
        when "entity" then id ? words(id) : "your choice"
        when "auto" then "your equipment"
        when "condition" then "something you earned"
        when "admin", "staff" then "the staff"
        end
      end

      def defn(system, kind, id)
        defs = system.respond_to?(:defs) ? system.defs : nil
        d = defs.respond_to?(:get) ? defs.get(kind, id.to_s) : nil
        d&.name
      rescue KeyError
        nil
      end

      # "spell:slow" -> "slow"; "first_aid" -> "first aid".
      def words(s) = s.to_s.split(":").last.to_s.tr("_", " ")
    end
  end
end
