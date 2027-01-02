# frozen_string_literal: true

module YamiMUD
  module Triggers
    # What a trigger, a timer or a condition names, and whether it is there
    # (Building::Validator, the content checker, imports).
    module Checks
      # Answers "is there such a ...?". Fields that are nil are not asked.
      Known = Struct.new(:room, :exit, :proto, :timer, :condition, :hook, :territory, :mechanism_state, keyword_init: true)

      module_function

      # The live world (and, for a draft, its own area first; also: areas
      # that come along with it in an import).
      def known_in(engine, area: nil, also: [])
        world = engine.world
        fresh = [area, *also].compact
        room = ->(ref) { fresh.filter_map { |a| a.rooms[ref] }.first || world.room(ref) }
        proto = ->(ref) { fresh.filter_map { |a| a.prototypes[ref] }.first || world.prototype(ref) }
        named = lambda do |type, id|
          short = id.split(":", 2).last
          key = id.include?(":") ? id.split(":", 2).first : area&.key
          fresh.any? { |a| key == a.key && a.records.dig(type, short) } || world.areas[key]&.records&.dig(type, short) || world.geography.records.dig(type, id) ||
            world.geography.zones.each_value.any? { |z| z.records.dig(type, id) } || engine.content.get(type.to_sym, id) || world.areas.each_value.any? { |a| a.records.dig(type, id) }
        end
        Known.new(room: room, proto: proto, exit: ->(ref) { (r = room.(ref.split("/", 2).first)) && r.get_exit(ref.split("/", 2).last) },
                  timer: ->(id) { named.("timer", id) },
                  condition: ->(id) { named.("condition", id) || engine.content.get(:exit_condition, id) || engine.gear.conditions[id] || engine.rpg.conditions[id] },
                  hook: ->(id) { engine.content.get(:world_action, id)&.hook?(:run) },
                  territory: ->(id) { !engine.territories.enabled? || engine.territories.holding(id) })
      end

      # Lines about things that are not there.
      def references(defn, known)
        out = target(defn.target, known)
        out.concat(actions(defn.actions, known))
        [defn.if, (defn.require if defn.respond_to?(:require) && defn.is_a?(Trigger))].compact.each { |c| out.concat(condition(c, known)) }
        out.uniq
      end

      def target(text, known)
        kind, ref = text.to_s.split(":", 2)
        case kind
        when "room" then known.room.(ref) ? [] : ["it is on the room #{ref}, which does not exist"]
        when "exit" then known.exit.(ref) ? [] : ["it is on the exit #{ref}, which does not exist"]
        when "npc", "item", "mount", "vehicle" then known.proto.(ref) ? [] : ["it is on #{ref}, which is no prototype"]
        when "territory" then known.territory.(ref) ? [] : ["it is on the territory #{ref}, which does not exist"]
        else []
        end
      end

      def actions(list, known)
        list.flat_map do |h|
          out = []
          out << "#{h['do']}: no exit #{h['exit']}" if h["exit"] && !known.exit.(h["exit"])
          out << "#{h['do']}: no room #{h['room']}" if h["room"] && !known.room.(h["room"])
          out << "message: no room #{h['to']}" if h["to"].to_s.include?(":") && !known.room.(h["to"])
          ref = h["item"] || h["proto"]
          out << "#{h['do']}: no prototype #{ref}" if ref && ref != "self" && !known.proto.(ref)
          out << "#{h['do']}: no timer #{h['timer']}" if h["timer"] && !known.timer.(h["timer"])
          out << "run: no content pack has a world_action #{h['hook']}" if h["hook"] && !known.hook.(h["hook"])
          out
        end
      end

      def condition(compiled, known)
        out = []
        Conditions::Expression.each_term(compiled.tree) do |t|
          next unless t[0] == "is"

          _, kind, value = t
          ref = value.split(/[<>=]/, 2).first.to_s
          case kind
          when "condition" then out << "condition: nothing is called #{ref}" unless known.condition.(ref)
          when "item", "equipped", "here", "mechanism", "vehicle" then out << "#{kind}: no prototype #{ref}" unless ref.empty? || known.proto.(ref)
          when "room" then out << "room: no room #{ref}" unless known.room.(ref)
          when "timer" then out << "timer: no timer #{ref}" unless known.timer.(ref)
          end
        end
        out
      end
    end
  end
end
