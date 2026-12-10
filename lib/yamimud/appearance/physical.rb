# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Visible physical condition (mixed into Appearance::System): bleeding,
    # bruises, burns, broken limbs, exhaustion, wet clothes, battle damage.
    # Every condition is read from the system that owns the state, at the
    # moment someone looks; nothing is stored here.
    #
    #   source injury     combat injuries (ids: injury types; parts)
    #   source bleeding   an injury still bleeding
    #   source disabled   a part disabled by injuries (ids: parts)
    #   source state      combat states (ids)
    #   source health     the vital resource below `below` percent
    #   source resource   another resource (ids: [resource]) below `below`
    #   source environment the weather where it stands (weather: ids;
    #                     outdoors: true)
    #   source flag/prop  entity flags or properties (ids)
    # One condition per group (the highest priority); content packs add
    # their own with appearance_condition(:id) { |entity, api| text }.
    module Physical
      def physical_conditions(e, look)
        hits = []
        c = @engine.combat
        now = wall_now
        injuries = c.enabled? && e.combat_data? ? c.injuries(e) : []
        @defs.all(:condition).each_value do |d|
          next unless Array(d["applies"]).empty? || d["applies"].include?(kind_of(e))

          vars = condition_match(e, d, c, injuries, now) or next
          hits << [d, vars]
        end
        best = {}
        hits.each do |d, vars|
          g = d["group"] || d.id
          best[g] = [d, vars] if best[g].nil? || (d["priority"] || 0) > (best[g][0]["priority"] || 0)
        end
        out = best.values.sort_by { |d, _| [-(d["priority"] || 0), d["order"] || 0, d.id] }
                  .map { |d, vars| Grammar.fill(d["text"], look.pronoun, vars) }
        @defs.hooks.fetch(:conditions, {}).each_value do |blk|
          t = YamiMUD.best_effort("appearance condition") { blk.call(e, @engine.api) }
          out << Grammar.fill(t.to_s, look.pronoun) if t.is_a?(String) && !t.empty?
        end
        out
      end

      def condition_match(e, d, c, injuries, now)
        ids = Array(d["ids"])
        parts = Array(d["parts"])
        case d["source"]
        when "injury"
          inj = injuries.find { |i| (ids.empty? || ids.include?(i["type"])) && (parts.empty? || parts.include?(i["part"])) }
          inj && { "part" => inj["part"] ? c.part_name(e, inj["part"]) : "body" }
        when "bleeding"
          inj = injuries.find { |i| i["bleed"] && i["at"].to_f + (i["bleed"]["seconds"] || 30).to_f > now }
          inj && { "part" => inj["part"] ? c.part_name(e, inj["part"]) : "body" }
        when "disabled"
          list = c.enabled? && e.combat_data? ? c.disabled_parts(e) : []
          p = list.find { |x| ids.empty? || ids.include?(x) }
          p && { "part" => c.part_name(e, p) }
        when "state"
          c.enabled? && e.combat_data? && ids.any? { |s| c.has_state?(e, s) } ? {} : nil
        when "health"
          pct = vital_pct(e)
          pct && pct < (d["below"] || 50).to_f ? {} : nil
        when "resource"
          rpg = @engine.rpg
          id = ids.first or return nil
          v = YamiMUD.best_effort("appearance: resource") { rpg.resource_value(e, id) }
          m = YamiMUD.best_effort("appearance: resource") { rpg.resource_max(e, id) }
          v && m.to_f.positive? && 100.0 * v.to_f / m.to_f < (d["below"] || 25).to_f ? {} : nil
        when "environment"
          env = world&.environment or return nil
          room = e.room or return nil
          return nil if d["outdoors"] && world.env(room)["indoors"]

          w = YamiMUD.best_effort("appearance: weather") { env.weather(room) }
          Array(d["weather"]).include?(w.to_s) ? {} : nil
        when "flag" then ids.any? { |f| e.flag?(f) } ? {} : nil
        when "prop" then ids.any? { |k| e[k] } ? {} : nil
        end
      end

      def vital_pct(e)
        c = @engine.combat
        return YamiMUD.best_effort("appearance: health") { c.health_pct(e) } if c.enabled?

        rpg = @engine.rpg
        v = YamiMUD.best_effort("appearance: health") { rpg.resource_value(e, "health") }
        m = YamiMUD.best_effort("appearance: health") { rpg.resource_max(e, "health") }
        v && m.to_f.positive? ? 100.0 * v.to_f / m.to_f : nil
      end

      # For cache keys: what the conditions depend on, cheaply.
      def condition_signature(e)
        c = @engine.combat
        cs = e.combat_data? ? [Array(e.combat_data["inj"]).size, e.combat_data["st"]&.keys, Array(e.combat_data["disabled"]).size, Array(e.combat_data["lost"]).size] : nil
        pct = vital_pct(e)
        [cs, pct && (pct / 5).floor, e.flags.size]
      end
    end
  end
end
