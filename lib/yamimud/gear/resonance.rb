# frozen_string_literal: true

module YamiMUD
  module Gear
    # Cumulative equipment resonance (0.23.0, docs/ADVANCEMENT.md), mixed
    # into Gear::System and computed by Equipment#refresh beside item sets.
    #
    # Each resonance_category adds up points from the active items an actor
    # (or a vehicle) wears: advancement levels and tiers, quality, rarity,
    # category, material, tags, an item's own "resonance" points, or a
    # pack's formula. Each item counts once, times its slot weight (the
    # weights of the slots it occupies, summed or the highest: a two-handed
    # weapon can count for both hands). The total unlocks thresholds
    # (cumulative or the highest only) and progressive steps: statistic and
    # resource modifiers sourced "resonance:<id>", per-item modifiers,
    # effects (passive and triggered) and unlocks (abilities).
    #
    # Like set bonuses these are derived, never saved: Equipment#refresh
    # compares what should apply with what does. Points come from item
    # views, and bonuses are character modifiers only, so resonance can
    # never feed itself.
    module Resonance
      MOD_PREFIX = "resonance:"

      # [{category => info}, {mod id => spec}, unlocks, effects]
      def compute_resonance(actor, active)
        cats = @defs.all(:resonance)
        return [{}, {}, [], []] if cats.empty? || active.empty? || !policy("resonance")

        worn = worn_items(actor)
        views = active.to_h { |i| [i, view(i)] }
        info = {}
        mods = {}
        unlocks = []
        effects = []
        cats.each_value do |c|
          contrib = []
          total = 0.0
          views.each do |item, v|
            next unless v.functional
            next if c["applies"] && (c["applies"] & v.categories).empty?

            pts = item_points(c, item, v, actor)
            next unless pts.positive?

            w = slot_weight(c, worn[item] || [])
            contrib << [item, pts, w]
            total += pts * w
          end
          next if contrib.empty?

          total = [total, c["max_points"].to_f].min if c["max_points"]
          total = total.round(4)
          met, why = Conditions.check(@engine, actor, c["requires"])
          enough = contrib.size >= (c["min_items"] || 1)
          on = met && enough
          keys = c["thresholds"].keys
          reached = on ? keys.select { |k| k.to_f <= total + 1e-9 } : []
          reached = [reached.max_by(&:to_f)].compact if c["mode"] == "replace"
          reached = reached.select { |k| Conditions.met?(@engine, actor, c["thresholds"][k]["requires"]) }
          nxt = keys.find { |k| k.to_f > total }
          reached.each do |k|
            b = c["thresholds"][k]
            Array(b["mods"]).each_with_index do |m, n|
              next if m["when"] && !Conditions.met?(@engine, actor, m["when"])

              m = m.merge("stacking" => "highest") if c["stacking"] == "highest" && !m["stacking"]
              id = "res:#{c.id}:#{k}:#{n}"
              mods[id] = mod_spec(m, "#{MOD_PREFIX}#{c.id}", id)
            end
            if (pi = b["per_item"])
              contrib.each do |item, _, _|
                next unless filter_match?(pi["if"], views[item], worn[item])

                Array(pi["mods"]).each_with_index do |m, n|
                  next if m["when"] && !Conditions.met?(@engine, actor, m["when"])

                  id = "res:#{c.id}:#{k}:i:#{item.id}:#{n}"
                  mods[id] = mod_spec(m, "#{MOD_PREFIX}#{c.id}", id)
                end
              end
            end
            unlocks.concat(Array(b["unlocks"]))
            effects.concat(Array(b["effects"]).map { |e| e.merge("source" => "#{MOD_PREFIX}#{c.id}") })
          end
          steps = 0
          if on && (pr = c["progressive"])
            steps = (total / pr["every"].to_f).floor
            steps = [steps, pr["max_steps"].to_i].min if pr["max_steps"]
            if steps.positive?
              Array(pr["mods"]).each_with_index do |m, n|
                next if m["when"] && !Conditions.met?(@engine, actor, m["when"])

                id = "res:#{c.id}:p:#{n}"
                mods[id] = mod_spec(m.merge("value" => (m["value"].to_f * steps).round(4)), "#{MOD_PREFIX}#{c.id}", id)
              end
            end
          end
          info[c.id] = { "points" => total, "active" => on, "thresholds" => reached, "next" => nxt, "steps" => steps,
                         "items" => contrib.map { |i, p, w| { "item" => i.id, "name" => i.name, "points" => p.round(4), "weight" => w.round(4) } },
                         "why" => on ? nil : (met ? "needs #{c['min_items']} items" : why) }
        end
        [info, mods, unlocks.uniq, effects]
      end

      # (views are immutable and cached, so an item's points for a category
      # are remembered with its view; a pack's rule sees the wearer and is
      # asked every time)
      def item_points(c, item, v, actor)
        return compute_points(c, item, v, actor) if (c["points"] || {})["rule"]

        memo = ((@points_memo ||= ObjectSpace::WeakMap.new)[v] ||= {})
        key = [@defs.version, c.id]
        memo.key?(key) ? memo[key] : (memo[key] = compute_points(c, item, v, actor))
      end

      def compute_points(c, item, v, actor)
        p = c["points"] || {}
        enh = v.enhancements || {}
        # (1.0.0) with "ascension" points, ascension tracks count only there
        # (never also as levels and tiers): no tier is counted twice
        if p.key?("ascension") || p.key?("specializations")
          asc = enh.select { |tid, _| Gear.ascension_track?(@defs.enhancement(tid)) }
          enh = enh.reject { |tid, _| asc.key?(tid) && !(p["tracks"] || {}).key?(tid) } if p.key?("ascension")
        end
        pts = p["base"].to_f
        pts += p["per_level"].to_f * enh.values.sum
        (p["tracks"] || {}).each { |t, n| pts += n.to_f * enh[t].to_i }
        if p["per_tier"]
          tiers = enh.sum { |tid, l| (t = @defs.enhancement(tid)) && (tr = tier_for(t, l)) ? tr["index"] : 0 }
          pts += p["per_tier"].to_f * tiers
        end
        pts += (p["quality"] || {})[v.quality&.id].to_f
        pts += (p["rarity"] || {})[v.rarity&.id].to_f
        pts += v.categories.sum { |cat| (p["categories"] || {})[cat].to_f }
        pts += v.materials.values.uniq.sum { |m| (p["materials"] || {})[m].to_f }
        pts += v.tags.sum { |t| (p["tags"] || {})[t].to_f }
        pts += (((v.gear_data["advancement"] || {})["resonance"] || {})[c.id]).to_f # (an item's special property)
        pts += ascension_points(p, v) if p.key?("ascension") || p.key?("specializations")
        if p["rule"]
          vars = { "points" => pts, "level" => enh.values.sum, "current" => enh.values.sum, "tier" => 0, "tier_level" => 0,
                   "quality" => v.quality_rank, "rarity" => v.rarity ? (v.rarity["rank"] || 0) : 0 }
          pts = YamiMUD.best_effort("resonance: points rule") do
            formula({ "type" => "custom", "rule" => p["rule"] }, vars, { item: item, actor: actor, category: c.id })
          end || pts
        end
        [pts.to_f, 0.0].max
      end

      # An item's weight from the slots it occupies ("finger.2" is a
      # finger): summed (a two-handed weapon counts both hands) or the
      # highest. An item counts once however many slots it takes.
      def slot_weight(c, keys)
        default = (c["default_weight"] || 1.0).to_f
        return default if keys.empty?

        w = c["slot_weights"] || {}
        vals = keys.map { |k| (w[k.split(".").first] || default).to_f }
        c["combine"] == "max" ? vals.max : vals.sum
      end

      # (1.0.0) points for ascension: per ascension tier reached (every
      # ascension track), and per specialization rank ({id or "*" => n}).
      def ascension_points(p, v)
        a = v.ascension or return 0.0
        pts = p["ascension"].to_f * (a["tracks"] || {}).values.sum { |x| x["tier"].to_i }
        sp = p["specializations"] || {}
        v.specializations.each { |sid, r| pts += (sp[sid] || sp["*"]).to_f * r.to_i }
        pts
      end

      # Whether a category counts ascension (its threshold events say so).
      def ascension_category?(c)
        p = c["points"] || {}
        p.key?("ascension") || p.key?("specializations") || (p["tracks"] || {}).keys.any? { |t| Gear.ascension_track?(@defs.enhancement(t)) }
      end

      def resonance(actor) = state(actor).resonance || {}

      # Resonance events go out once the change is final: inside an economy
      # unit (an advancement), when it commits; never for a unit that
      # failed. What is published is compared with what was published last,
      # so a rollback that restores the old state announces nothing.
      def resonance_changes(actor)
        st = state(actor)
        return if (st.resonance_pub || {}) == (st.resonance_sig || {})

        eco = @engine.economy
        return if eco.rolling_back? # (the state it ends in is the one last published)

        eco.in_unit? ? eco.after_commit { publish_resonance(actor) } : publish_resonance(actor)
      end

      def publish_resonance(actor)
        st = state(actor)
        now = st.resonance_sig || {}
        was = st.resonance_pub || {}
        return if now == was

        st.resonance_pub = now
        (was.keys | now.keys).each do |cid|
          a = was[cid]
          b = now[cid]
          next if a == b

          c = @defs.resonance(cid)
          name = c ? c.name : cid
          gained = (b ? b[1] : []) - (a ? a[1] : [])
          lost = (a ? a[1] : []) - (b ? b[1] : [])
          gained.each { |k| actor.send_text("{cyan}#{name}: resonance #{k} reached.{x}") }
          lost.each { |k| actor.send_text("{cyan}#{name}: resonance #{k} lost.{x}") }
          events.publish(:resonance_changed, actor: actor, category: cid, points: b ? b[0] : 0, was: a ? a[0] : 0,
                                             thresholds: b ? b[1] : [], gained: gained, lost: lost)
          gained.each { |k| events.publish(:resonance_threshold_reached, actor: actor, category: cid, threshold: k, points: b[0]) }
          if c && ascension_category?(c)
            gained.each { |k| events.publish(:ascension_resonance_threshold_reached, actor: actor, category: cid, threshold: k, points: b[0]) }
          end
        end
      end
    end
  end
end
