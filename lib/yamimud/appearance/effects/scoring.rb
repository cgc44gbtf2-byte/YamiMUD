# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Appearance scoring: optional points and thresholds.
    # (part of Appearance::Effects; see appearance/effects.rb)
    module Effects
      # -- appearance scores --------------------------------------------------------------------

      # {score id => {"points", "thresholds", "effects"}} for an item.
      def item_scores(item, view, holder, deps)
        out = {}
        @defs.all(:score).each_value do |s|
          next if view.nil? || s["entities"]
          next if s["applies"] && (Array(s["applies"]) & view.categories).empty?

          p = s["points"] || {}
          enh = view.enhancements || {}
          g = @engine.gear
          pts = p["base"].to_f
          pts += (p["quality"] || {})[view.quality&.id].to_f + (p["rarity"] || {})[view.rarity&.id].to_f
          pts += p["per_level"].to_f * enh.values.sum
          (p["tracks"] || {}).each { |t, n| pts += n.to_f * enh[t].to_i }
          pts += p["per_tier"].to_f * enh.sum { |tid, l| (t = g.defs.enhancement(tid)) && (tr = g.tier_for(t, l)) ? tr["index"] : 0 } if p["per_tier"]
          pts += p["sockets"].to_f * view.socketed.size
          view.socketed.each { |sk| pts += (p["socket_types"] || {})[sk["type"]].to_f }
          pts += view.materials.values.uniq.sum { |m| (p["materials"] || {})[m].to_f }
          pts += view.tags.sum { |t| (p["tags"] || {})[t].to_f }
          pts += view.categories.sum { |c| (p["categories"] || {})[c].to_f }
          (p["props"] || {}).each { |k2, f| (x = view.props[k2]).is_a?(Numeric) && pts += x * f.to_f }
          if p["resonance"] && holder && g.enabled? && Gear.holder?(holder) && Gear::ItemData.worn?(item)
            deps[:wearer] = true
            res = g.state(holder).resonance || {}
            p["resonance"].each { |cid, f| pts += (res.dig(cid, "points") || 0).to_f * f.to_f }
          end
          pts = pts.round(4)
          reached = s["thresholds"].keys.select { |k| k.to_f <= pts + 1e-9 }.sort_by(&:to_f)
          reached = [reached.last].compact if s["mode"] == "replace"
          out[s.id] = { "points" => pts, "thresholds" => reached, "effects" => reached.flat_map { |k| Array(s["thresholds"][k]) }.uniq }
        end
        out
      end

      # An entity's own scores (scores with `entities`): a familiar's bond,
      # a mount's evolution, a mech's augmentation. Points from its props,
      # resources, transformations and template, its roles, the item scores
      # of what it wears and its resonance; thresholds turn on its effects.
      # {score id => {"points", "thresholds", "effects"}}.
      def entity_scores(e, deps = {})
        out = {}
        @defs.all(:score).each_value do |s|
          next unless s["entities"] && !(Array(s["entities"]) & entity_roles(e)).empty?

          p = s["points"] || {}
          pts = p["base"].to_f
          (p["entity_props"] || {}).each { |k, f| (x = e[k]).is_a?(Numeric) && pts += x * f.to_f }
          (p["resources"] || {}).each do |r, f|
            x = YamiMUD.best_effort("effects: resource") { @engine.rpg.resource_value(e, r) }
            pts += x.to_f * f.to_f if x
          end
          tfs = live_transformations(e)
          (p["transformations"] || {}).each { |t, n| pts += n.to_f if tfs.include?(t) }
          if p["templates"] && (e.is_a?(Actor) || e.is_a?(Vehicle))
            pts += (p["templates"][template_of(e).to_s] || 0).to_f
          end
          roles = entity_roles(e)
          (p["roles"] || {}).each { |r, n| pts += n.to_f if roles.include?(r) }
          g = @engine.gear
          worn = g.enabled? && Gear.holder?(e) ? g.worn_items(e).keys : []
          (p["item_scores"] || {}).each { |sid, f| worn.each { |i| pts += (cached_item_scores(i)[sid]&.[]("points") || 0).to_f * f.to_f } }
          if p["resonance"] && g.enabled? && Gear.holder?(e)
            res = g.state(e).resonance || {}
            p["resonance"].each { |cid, f| pts += (res.dig(cid, "points") || 0).to_f * f.to_f }
          end
          deps[:wearer] = true if deps
          pts = pts.round(4)
          reached = s["thresholds"].keys.select { |k| k.to_f <= pts + 1e-9 }.sort_by(&:to_f)
          reached = [reached.last].compact if s["mode"] == "replace"
          out[s.id] = { "points" => pts, "thresholds" => reached, "effects" => reached.flat_map { |k| Array(s["thresholds"][k]) }.uniq }
        end
        out
      end
    end
  end
end
