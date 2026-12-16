# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Condition evaluation: item, entity, environment and logic keys.
    # (part of Appearance::Effects; see appearance/effects.rb)
    module Effects
      # -- conditions -----------------------------------------------------------------------------

      def cond_met?(c, item, view, wearer, deps)
        return true if c.nil? || c.empty?

        c.all? do |k, v|
          case k
          when "all" then Array(v).all? { |x| cond_met?(x, item, view, wearer, deps) }
          when "any" then Array(v).any? { |x| cond_met?(x, item, view, wearer, deps) }
          when "not" then !cond_met?(v, item, view, wearer, deps)
          when "predicate"
            deps[:wearer] = true
            blk = @defs.hooks.fetch(:effect_conditions, {})[v.to_s] or next false
            YamiMUD.best_effort("effects: predicate") { blk.call(item, wearer, @engine.api) } ? true : false
          when *ITEM_CONDS then item_cond?(k, v, item, view, wearer, deps)
          when *WEARER_CONDS
            deps[:wearer] = true
            wearer_cond?(k, v, item, wearer)
          when *ENTITY_CONDS
            deps[:wearer] = true
            entity_cond?(k, v, wearer || item)
          when *ENV_CONDS
            deps[:env] = true
            env_cond?(k, v, wearer || (item && @engine.gear.carrier_of(item)) || item)
          when *GEAR_CONDS
            deps[:wearer] = true
            deps[:env] = true if %w[terrain indoors room_flag time].include?(k)
            next false unless wearer.is_a?(Actor)

            Gear::Conditions.met?(@engine, wearer, { k => v }.merge(c.slice("min", "max", "of", "state")))
          when "min", "max", "of", "state", "eq", "id", "pieces", "threshold", "path", "type", "proto", "key", "track", "in", "attribute",
               "part" then true
          else false
          end
        end
      end

      # About an entity itself (0.25.0): what it is, its species and traits,
      # its condition, its own props (a companion's stage, a bond level),
      # its states. Read from the systems that own them, never stored here.
      def entity_cond?(k, v, e)
        return false unless e

        case k
        when "role" then !(entity_roles(e) & Array(v).map(&:to_s)).empty?
        when "template" then Array(v).map(&:to_s).include?(template_of(e).to_s)
        when "trait"
          h = v.is_a?(Hash) ? v : {}
          x = (e.is_a?(Actor) || e.is_a?(Vehicle)) ? (cached_look(e).attrs || {})[h["attribute"].to_s] : nil
          value_match?(x, h)
        when "feature"
          feats = (e.is_a?(Actor) || e.is_a?(Vehicle)) ? (cached_look(e).features || {}) : {}
          ids = feats.transform_values { |f| f.respond_to?(:id) ? f.id : f.to_s }
          if v.is_a?(Hash) then ids[v["part"].to_s] == v["id"].to_s
          else Array(v).any? { |x| ids.value?(x.to_s) }
          end
        when "status"
          c = @engine.combat
          vs = @engine.vehicles
          Array(v).any? do |s|
            s = s.to_s
            e.flag?(s) || (c.enabled? && e.combat_data? && YamiMUD.best_effort("effects: status") { c.has_state?(e, s) }) ||
              (vs.enabled? && vs.controllable?(e) && YamiMUD.best_effort("effects: status") { vs.states(e).key?(s) })
          end
        when "powered"
          vs = @engine.vehicles
          on = vs.enabled? && vs.controllable?(e) && YamiMUD.best_effort("effects: power") { vs.powered?(e) }
          on ? v == true : v == false
        when "occupied"
          vs = @engine.vehicles
          n = vs.enabled? && vs.controllable?(e) ? (YamiMUD.best_effort("effects: riders") { vs.occupants_of(e).size } || 0) : 0
          n.positive? == (v == true)
        when "entity_prop" then value_match?(e[v["key"].to_s], v)
        when "vital"
          pct = YamiMUD.best_effort("effects: vital") { vital_pct(e) }
          pct && (v["min"].nil? || pct >= v["min"].to_f) && (v["max"].nil? || pct <= v["max"].to_f)
        when "motion" then !(entity_states(e) & Array(v).map(&:to_s)).empty?
        else false
        end
      end

      # eq / in / min / max against a value.
      def value_match?(x, h)
        return false if x.nil?
        return x.to_s == h["eq"].to_s if h.key?("eq")
        return Array(h["in"]).map(&:to_s).include?(x.to_s) if h.key?("in")
        return false unless x.is_a?(Numeric)

        (h["min"].nil? || x >= h["min"].to_f) && (h["max"].nil? || x <= h["max"].to_f)
      end

      def item_cond?(k, v, item, view, wearer, deps)
        return false unless item

        g = @engine.gear
        rank = ->(kind, id) { (d = kind == :quality ? g.defs.quality(id) : g.defs.rarity(id)) ? (d["rank"] || 0) : nil }
        case k
        when "proto" then Array(v).include?(item.proto_id)
        when "rarity" then view && Array(v).include?(view.rarity&.id)
        when "min_rarity" then view && view.rarity && (r = rank.(:rarity, v)) && (view.rarity["rank"] || 0) >= r
        when "quality" then view && Array(v).include?(view.quality&.id)
        when "min_quality" then view && (r = rank.(:quality, v)) && view.quality_rank >= r
        when "category" then view && !(Array(v) & view.categories).empty?
        when "tag" then view && !(Array(v) & view.tags).empty?
        when "material" then view && !(Array(v) & view.materials.values).empty?
        when "track"
          h = v.is_a?(Hash) ? v : { "id" => v, "min" => 1 }
          l = g.enhancement_level(item, h["id"])
          l >= (h["min"] || 1).to_i && (h["max"].nil? || l <= h["max"].to_i)
        when "tier"
          t = g.defs.enhancement(v["track"]) or return false
          tr = g.tier_for(t, g.enhancement_level(item, t.id))
          tr && tr["index"] >= (v["min"] || 1).to_i && (v["max"].nil? || tr["index"] <= v["max"].to_i)
        when "enhanced" then Array(v).any? { |t| g.enhancement_level(item, t).positive? }
        when "ascension" # (1.0.0) {"min": 2} any ascension track's tier, {"track": "ascension", "min": 2}
          h = v.is_a?(Hash) ? v : { "min" => v }
          tier = g.ascension_level(item, h["track"])
          tier >= (h["min"] || 1).to_i && (h["max"].nil? || tier <= h["max"].to_i)
        when "specialization" then view && Array(v).map(&:to_s).any? { |s| view.specializations.key?(s) }
        when "level"
          total = (Gear::ItemData.get(item)["enh"] || {}).values.sum
          total >= (v["min"] || 0).to_i && (v["max"].nil? || total <= v["max"].to_i)
        when "attribute"
          val = view && attribute_value(view, v["path"].to_s)
          val && (v["min"].nil? || val >= v["min"].to_f) && (v["max"].nil? || val <= v["max"].to_f)
        when "socketed"
          socks = view ? view.socketed : []
          h = v.is_a?(Hash) ? v : { "type" => v }
          socks.any? { |s| (h["type"].nil? || Array(h["type"]).include?(s["type"])) && (h["proto"].nil? || Array(h["proto"]).include?(s["proto"])) }
        when "item_condition" then view && Array(v).include?(view.condition&.id)
        when "durability"
          view&.max_durability && view.durability_pct >= (v["min"] || 0).to_f && view.durability_pct <= (v["max"] || 100).to_f
        when "broken" then view && view.broken? == (v == true)
        when "item_prop"
          x = (view&.props || {})[v["key"].to_s]
          x = item[v["key"].to_s] if x.nil?
          if v.key?("eq") then x == v["eq"]
          else x.is_a?(Numeric) && (v["min"].nil? || x >= v["min"].to_f) && (v["max"].nil? || x <= v["max"].to_f)
          end
        when "item_flag" then item.flag?(v.to_s)
        when "score"
          deps[:wearer] = true # (a score may count the wearer's resonance)
          info = item_scores(item, view, wearer, deps)[v["id"].to_s]
          info && info["points"] >= v["min"].to_f
        when "worn" then Gear::ItemData.worn?(item) == (v == true)
        when "slot" then (w = Gear::ItemData.worn(item)) && !(Array(v) & w.map { |s| s.split(".").first }).empty?
        else false
        end
      end

      # The ids of the transformations in force on an entity (several at
      # once; an ended one is gone even before its timer runs).
      def live_transformations(e)
        return [] unless e.respond_to?(:appearance_data?) && e.appearance_data?

        now = wall_now
        Array(e.appearance_data["tf"]).filter_map { |t| t["tf"].to_s if t["until"].nil? || t["until"].to_f > now }
      end

      def attribute_value(view, path)
        tree = { "durability" => view.max_durability, "value" => view.value, "weight" => view.weight, "capacity" => view.capacity,
                 "weapon" => view.weapon, "armor" => view.armor, "shield" => view.shield, "props" => view.props,
                 "vehicle" => view.gear_data["vehicle"] }
        p = Gear::Advancement.expand(tree, path, false).first or return nil
        x = Gear::Advancement.dig(tree, p)
        x.is_a?(Array) ? x.max.to_f : (x.is_a?(Numeric) ? x.to_f : nil)
      end

      def wearer_cond?(k, v, item, wearer)
        return false unless wearer

        g = @engine.gear
        st = g.enabled? && Gear.holder?(wearer) ? g.state(wearer) : nil
        case k
        when "set"
          i = st && (st.sets || {})[v.is_a?(Hash) ? v["id"].to_s : v.to_s] or return false
          return i["active"] && !i["thresholds"].empty? unless v.is_a?(Hash)

          i["active"] && i["count"] >= (v["pieces"] || 0).to_i && (v["threshold"].nil? || i["thresholds"].include?(v["threshold"].to_i))
        when "resonance"
          h = v.is_a?(Hash) ? v : { "id" => v }
          i = st && (st.resonance || {})[h["id"].to_s] or return false
          i["active"] && i["points"] >= h["min"].to_f && (h["threshold"].nil? || i["thresholds"].include?(h["threshold"].to_s))
        when "equipment_rank" # (1.0.0) {"track": "armor", "min": "gold"} or {"track": "armor", "score": 80}
          h = v.is_a?(Hash) ? v : { "track" => v }
          i = st && g.ranks(wearer)[h["track"].to_s] or return false # (nothing while ranks are off)
          t = g.defs.rank(h["track"].to_s) or return false
          ids = t["ranks"].map { |r| r["id"] }
          at = ids.index(i["rank"])
          ok = h["min"].nil? ? !at.nil? : (at && ids.index(h["min"].to_s) && at >= ids.index(h["min"].to_s))
          ok && (h["max"].nil? || (at && ids.index(h["max"].to_s) && at <= ids.index(h["max"].to_s))) && i["score"].to_f >= h["score"].to_f
        when "ability" then st && Array(st.unlocks).include?(v.to_s)
        when "transformation" # (the transformation's id, "tf"; "id" is the instance's)
          !(live_transformations(wearer) & Array(v).map(&:to_s)).empty?
        when "unlocked" then fx_unlocked?(wearer, v.to_s)
        when "equipped"
          next_items = g.enabled? && Gear.holder?(wearer) ? g.worn_items(wearer).keys.reject { |i| i.equal?(item) } : []
          n = next_items.count do |i|
            vi = g.view(i)
            (v["proto"].nil? || Array(v["proto"]).include?(i.proto_id)) && (v["tag"].nil? || !(Array(v["tag"]) & vi.tags).empty?) &&
              (v["category"].nil? || !(Array(v["category"]) & vi.categories).empty?)
          end
          n >= (v["min"] || 1).to_i
        else false
        end
      end

      def env_cond?(k, v, where)
        env = world&.environment
        room = where.respond_to?(:room) ? where.room : nil
        room ||= where.location if where.respond_to?(:location) && where.location.is_a?(Room)
        return false unless env && room

        case k
        when "light"
          l = env_of(room)[0].to_i
          l >= (v["min"] || 0).to_i && l <= (v["max"] || 100).to_i
        when "weather" then Array(v).include?(env_of(room)[1].to_s)
        when "outdoors" then (!world.env(room)["indoors"]) == (v == true)
        else false
        end
      end
    end
  end
end
