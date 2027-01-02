# frozen_string_literal: true

module YamiMUD
  module Gear
    # Requirements and conditions as data (never Ruby from builders):
    #
    #   {"stat": "strength", "min": 20}                      effective value (of: natural)
    #   {"rank": "strength", "min": "Adept"}                 a rank or a rank index
    #   {"resource": "energy", "max_at_least": 50}           resource capacity (or min: current value)
    #   {"flag": "veteran"}  {"prop": {"title": "knight"}}   entity flags and properties
    #   {"faction": "guild", "min": 100}                     reputation (standing)
    #   {"quest": "dragon", "state": "completed"}            completed | active
    #   {"permission": "build"}                              the player's role allows it
    #   {"terrain": "forest"} {"indoors": true} {"room_flag": "forge"} {"time": "8-18"}
    #   {"condition": "blessed"}                             a content pack's regen/requirement condition, or a named one
    #   {"when": "item:a:card and skill:b>=20 or flag:c"}    docs/CONDITIONS.md
    #   {"all": [...]} {"any": [...]} {"not": {...}}
    #
    # Any other key is an extension point: a content pack's
    # requirement_type(:race) { |entity, value, spec, api| ... } decides it
    # (races, classes, traits, skills, levels, transformations, later). With
    # no handler the condition is not met, and says so.
    module Conditions
      MAX_DEPTH = 8

      module_function

      # [met, reason] for an entity (or nil entity: only place conditions).
      def check(engine, entity, cond, depth = 0, room: nil)
        return [true, nil] if cond.nil? || (cond.respond_to?(:empty?) && cond.empty?)
        return [false, "conditions nested too deeply"] if depth > MAX_DEPTH
        return check(engine, entity, { "all" => cond }, depth, room: room) if cond.is_a?(Array)
        return [false, "bad condition"] unless cond.is_a?(Hash)

        room ||= entity.respond_to?(:room) ? entity.room : nil
        cond.each do |key, val|
          ok, why = one(engine, entity, key.to_s, val, cond, depth, room)
          return [false, why] unless ok
        end
        [true, nil]
      end

      def met?(engine, entity, cond, room: nil) = check(engine, entity, cond, room: room)[0]

      # A faction by its name, never its id: the faction's own name
      # where the engine knows it, else the id in words ("iron league").
      def faction_name(engine, id)
        f = engine&.gameplay&.factions&.get(id.to_s) rescue nil # rubocop:disable Style/RescueModifier
        name = f.respond_to?(:name) ? f.name : (f.is_a?(Hash) ? f["name"] : nil)
        name.to_s.empty? ? id.to_s.tr("_", " ") : name.to_s
      end

      MODIFIER_KEYS = %w[min max of max_at_least state].freeze

      def one(engine, entity, key, val, cond, depth, room)
        rpg = engine.rpg
        case key
        when *MODIFIER_KEYS then [true, nil] # qualifiers of the main key
        when "all"
          Array(val).each do |c|
            ok, why = check(engine, entity, c, depth + 1, room: room)
            return [false, why] unless ok
          end
          [true, nil]
        when "any"
          reasons = Array(val).map do |c|
            ok, why = check(engine, entity, c, depth + 1, room: room)
            return [true, nil] if ok

            why
          end
          [false, "one of: #{reasons.compact.join('; or ')}"]
        when "not"
          ok, = check(engine, entity, val, depth + 1, room: room)
          ok ? [false, "not #{describe(val)}"] : [true, nil]
        when "stat"
          return [false, "statistics are not enabled"] unless rpg.enabled?

          kind = cond["of"].to_s == "natural" ? :natural : :effective
          stat = rpg.defs.find(val) # (remembered: no search, and no exception for an unknown one)
          v = stat && YamiMUD.best_effort("condition: stat") { rpg.value(entity, stat.id, kind) }
          name = stat&.name || val
          return [false, "#{name}: none"] if v.nil?
          return [false, "#{name} #{cond['min']} (you have #{fmt(v)})"] if cond["min"] && v < cond["min"].to_f
          return [false, "#{name} at most #{cond['max']} (you have #{fmt(v)})"] if cond["max"] && v > cond["max"].to_f

          [true, nil]
        when "rank"
          return [false, "statistics are not enabled"] unless rpg.enabled?

          stat = rpg.defs.find(val) or return [false, "unknown statistic #{val}"]
          r = rpg.rank(entity, stat.id, cond["of"].to_s == "natural" ? :natural : :effective)
          have = rpg.rank_index(stat.id, r)
          want = cond["min"].is_a?(Integer) ? cond["min"] : rpg.rank_index(stat.id, cond["min"].to_s)
          have >= want ? [true, nil] : [false, "#{stat.name} rank #{cond['min']} (you are #{r || 'unranked'})"]
        when "resource"
          return [false, "resources are not enabled"] unless rpg.resources?

          if cond["max_at_least"]
            m = YamiMUD.best_effort("condition: resource capacity") { rpg.resource_max(entity, val) }
            return [false, "#{val} capacity #{cond['max_at_least']}"] unless m && m >= cond["max_at_least"].to_f
          end
          if cond["min"]
            v = YamiMUD.best_effort("condition: resource") { rpg.resource_value(entity, val) }
            return [false, "#{val} #{cond['min']}"] unless v && v >= cond["min"].to_f
          end
          [true, nil]
        when "flag"
          entity&.flag?(val.to_s) ? [true, nil] : [false, "being #{val.to_s.tr('_', ' ')}"]
        when "prop"
          return [false, "bad prop condition"] unless val.is_a?(Hash)

          val.all? { |k, v| entity && entity[k.to_s] == v } ? [true, nil] : [false, "#{val.keys.join(', ')}"]
        when "faction", "reputation"
          s = entity.respond_to?(:standing) ? entity.standing(val) : 0
          min = (cond["min"] || 1).to_i
          s >= min ? [true, nil] : [false, "standing #{min} with #{faction_name(engine, val)}"]
        when "quest"
          log = entity.respond_to?(:quest_log) ? entity.quest_log : { "active" => {}, "completed" => {} }
          state = (cond["state"] || "completed").to_s
          (log[state] || {}).key?(val.to_s) ? [true, nil] : [false, "quest #{val} #{state}"]
        when "skill" # {"skill": "swordsmanship", "min": 300} | {"skill": {"swordsmanship": 300, "archery": "Adept"}}
          return [false, "skills are not enabled"] unless rpg.enabled? && rpg.respond_to?(:skills?) && rpg.skills?

          want = val.is_a?(Hash) ? val : { val.to_s => cond["min"] || 0 }
          want.each do |sid, min|
            st = rpg.defs.find_skill(sid) or return [false, "#{sid} (no such skill)"]
            v = rpg.skill_value(entity, st.id)
            need = rpg.skill_at(st, min || 0)
            return [false, v ? "#{st.name} #{min} (you have #{fmt(v)})" : st.name] if v.nil? || v + 1e-9 < need
          end
          [true, nil]
        when "knows" # a technique learned: {"knows": "quick_slash"} or a list (all of them)
          return [false, "skills are not enabled"] unless rpg.enabled? && rpg.respond_to?(:skills?) && rpg.skills?

          missing = Array(val).map(&:to_s).reject { |t| rpg.technique_known?(entity, t) }
          missing.empty? ? [true, nil] : [false, missing.map { |t| rpg.defs.technique(t)&.name || t }.join(", ")]
        when "wielding" # worn, working equipment of a weapon class, category or tag: {"wielding": "sword"} or a list (any)
          g = engine.gear
          return [false, "equipment is not enabled"] unless g.enabled? && Gear.holder?(entity)

          want = Array(val).map(&:to_s)
          ok = (g.state(entity).active || []).any? do |i|
            v = g.view(i)
            want.include?(v.weapon&.[]("class").to_s) || !(want & v.categories).empty? || !(want & v.tags).empty?
          end
          ok ? [true, nil] : [false, "#{want.join(' or ')} in hand"]
        when "achievement" # {"achievement": "dragonslayer"}
          ach = engine.respond_to?(:achievements) ? engine.achievements : nil
          ok = ach&.enabled? && YamiMUD.best_effort("condition: achievement") { ach.earned?(entity, val.to_s) }
          ok ? [true, nil] : [false, "the achievement #{ach&.defs&.achievement(val.to_s)&.name || val}"]
        when "when" then combined(engine, entity, val, room) # (1.3.0) text, docs/CONDITIONS.md
        when "permission"
          role = entity.is_a?(Character) && engine.world.role_of ? engine.world.role_of.call(entity) : nil
          Permissions.allowed?(role || "player", val) ? [true, nil] : [false, "permission to #{val}"]
        when "terrain"
          t = room && engine.world.terrain_of(room)&.id
          Array(val).map(&:to_s).include?(t.to_s) ? [true, nil] : [false, "#{Array(val).join(' or ')} terrain"]
        when "indoors"
          ind = room ? engine.world.env(room)["indoors"] == true : false
          ind == (val != false) ? [true, nil] : [false, val == false ? "outdoors" : "indoors"]
        when "room_flag"
          room&.flag?(val.to_s) ? [true, nil] : [false, "a place that is #{val}"]
        when "time"
          env = engine.environment
          !env || !room || env.time_matches?(room, val.to_s) ? [true, nil] : [false, "the time #{val}"]
        when "condition"
          hook = engine.gear.conditions[val.to_s] || engine.rpg.conditions[val.to_s]
          return combined(engine, entity, "condition:#{val}", room) if hook.nil? && engine.conditions.find(val, near: room)
          return [false, "#{val} (no such condition)"] unless hook

          ok = engine.rpg.guarded("condition #{val}") { hook.call(entity, engine.api) }
          ok ? [true, nil] : [false, val.to_s.tr("_", " ")]
        else
          # (where one is and what one can do there: Environs::Links)
          known = engine.respond_to?(:environs) && engine.environs.condition(entity, key, val, room)
          return known if known

          hook = engine.gear.requirement_types[key]
          return [false, "#{key} #{val} (not available in this game yet)"] unless hook

          r = engine.rpg.guarded("requirement #{key}") { hook.call(entity, val, cond, engine.api) }
          case r
          when true then [true, nil]
          when String then [false, r]
          else [false, "#{key} #{val}"]
          end
        end
      end

      # A condition of docs/CONDITIONS.md: [met, what is missing].
      def combined(engine, entity, source, room)
        r = engine.conditions.ask(source, actor: entity, room: room)
        [r.met, r.met ? nil : (r.quiet || r.need.to_s.empty? ? "something is missing" : r.need)]
      end

      def fmt(v) = v.to_f == v.to_f.round ? v.to_f.round.to_s : v.to_f.round(2).to_s

      # Words for a condition (players see these as requirements).
      def describe(cond)
        case cond
        when nil then "nothing"
        when Array then cond.map { |c| describe(c) }.join(", ")
        when Hash
          cond.map do |k, v|
            case k
            when "all" then Array(v).map { |c| describe(c) }.join(" and ")
            when "any" then "(#{Array(v).map { |c| describe(c) }.join(' or ')})"
            when "not" then "not #{describe(v)}"
            when "stat" then "#{v} #{"#{cond['of']} " if cond['of']}#{cond['min'] ? "#{cond['min']}+" : ''}#{cond['max'] ? " at most #{cond['max']}" : ''}".strip
            when "rank" then "#{v} rank #{cond['min']}"
            when "resource" then "#{v}#{" capacity #{cond['max_at_least']}" if cond['max_at_least']}#{" #{cond['min']}" if cond['min']}"
            when "faction", "reputation" then "standing #{cond['min'] || 1} with #{faction_name(nil, v)}"
            when "quest" then "quest #{v} #{cond['state'] || 'completed'}"
            when "achievement" then "the achievement #{v}"
            when "skill" then v.is_a?(Hash) ? v.map { |a, b| "#{a} #{b}" }.join(", ") : "#{v}#{" #{cond['min']}" if cond['min']}"
            when "when" then v.to_s
            when "knows" then "knowing #{Array(v).join(', ')}"
            when "wielding" then "#{Array(v).join(' or ')} in hand"
            when *MODIFIER_KEYS then nil
            else "#{k} #{v.is_a?(Hash) ? v.map { |a, b| "#{a}=#{b}" }.join(',') : v}"
            end
          end.compact.join(", ")
        else cond.to_s
        end
      end
    end
  end
end
