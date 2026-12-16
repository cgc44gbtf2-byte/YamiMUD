# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Effect sources: what an item, and an entity, has in force: prototypes,
    # the instance, automatic definitions, score thresholds, temporary
    # entries; cached per item and memoized per entity.
    # (part of Appearance::Effects; see appearance/effects.rb)
    module Effects
      # -- the effects of an item ---------------------------------------------------------------

      def effects_on? = active? && policy("effects") != false && !@defs.all(:effect).empty?

      def item_fx(item)
        a = item["appearance"]
        a.is_a?(Hash) && a["fx"].is_a?(Hash) ? a["fx"] : EMPTY
      end

      def proto_effects(item)
        p = item.proto_id && world&.prototype(item.proto_id)&.data&.[]("appearance")
        p.is_a?(Hash) ? Array(p["effects"]) : []
      end

      # The effects an item has now, resolved (stacking, groups,
      # replacements, the most per item), cached until anything they
      # depend on changes.
      def item_effects(item)
        return [] unless effects_on? && item.is_a?(Item)

        holder = @engine.gear.enabled? ? @engine.gear.carrier_of(item) : nil
        c = item.instance_variable_get(:@fx_cache)
        if c && c[0] == item_fx_key(item, holder, c[2])
          @stats[:fx_hits] += 1
          return c[1]
        end
        @stats[:fx_builds] += 1
        deps = { wearer: false, env: false, until: nil }
        list = build_item_effects(item, holder, deps)
        item.instance_variable_set(:@fx_cache, [item_fx_key(item, holder, deps), list.freeze, deps, deps.delete(:scores) || {}])
        list
      end

      # An item's appearance scores, from the same cache as its effects.
      def cached_item_scores(item)
        item_effects(item)
        c = item.instance_variable_get(:@fx_cache)
        c ? c[3] : {}
      end

      def item_fx_key(item, holder, deps)
        temp = deps && deps[:until] && wall_now >= deps[:until] ? :expired : nil
        [@defs.version, @engine.gear.enabled? ? @engine.gear.defs.version : 0, item.gear_gen, item["appearance"].object_id,
         item.proto_id && world&.prototype(item.proto_id)&.data&.[]("appearance").object_id, Gear::ItemData.worn?(item),
         holder&.object_id, deps && deps[:wearer] && holder ? [wearer_sig(holder), entity_sig(holder)] : nil,
         deps && deps[:env] ? env_sig(item) : nil, temp] # (where the item is: carried, worn, on the ground, in a box)
      end

      # What a wearer's conditions read (sets, resonance, unlocks, what is
      # worn, transformations, unlocked effects).
      def wearer_sig(holder)
        g = @engine.gear
        st = g.enabled? && Gear.holder?(holder) ? g.state(holder) : nil
        [st&.sets_sig.hash, st&.resonance_sig.hash, (g.ranks_on? ? st&.ranks_sig : nil).hash, st&.unlocks.hash, g.enabled? && Gear.holder?(holder) ? g.worn_items(holder).keys.map(&:object_id).hash : nil, # (what is worn, not the table: a refresh rebuilds that)
         appearance_gen(holder), holder.appearance_data? ? holder.appearance_data.dig("fx", "unlocked")&.size : nil,
         live_transformations(holder)]
      end

      def env_sig(holder)
        room = holder.respond_to?(:room) ? holder.room : nil
        room && world&.environment ? env_of(room) : nil
      end

      # [light, weather, phase, room id], memoized with the light (per
      # second, and whenever the room's darkness or contents change).
      def env_of(room)
        now = [Process.clock_gettime(Process::CLOCK_MONOTONIC).floor, room.flag?("dark"), room.contents.size]
        m = (@light_memo ||= {})
        k = "fx:#{room.id}"
        hit = m[k]
        return hit[1] if hit && hit[0] == now

        env = world.environment
        v = [light_of(room), YamiMUD.best_effort("effects: weather") { env.weather(room) }, YamiMUD.best_effort("effects: phase") { env.phase(room) }, room.id]
        m[k] = [now, v]
        v
      end

      def build_item_effects(item, holder, deps)
        g = @engine.gear
        view = g.enabled? && g.gear?(item) ? g.view(item) : nil
        fx = item_fx(item)
        now = wall_now
        cands = {} # id => [def, sources]
        add = lambda do |id, source, when_c = nil|
          d = @defs.effect(id.to_s) or return
          return unless (d["scope"] || "item") == "item"
          return if when_c && !cond_met?(when_c, item, view, holder, deps)

          (cands[d.id] ||= [d, []])[1] << source
        end
        proto_effects(item).each do |e|
          e.is_a?(Hash) ? add.(e["id"], "prototype", e["when"]) : add.(e, "prototype")
        end
        Array(fx["add"]).each { |id| add.(id, "item") }
        view&.looks&.each { |id| add.(id, "ascension") } # (1.0.0: an ascended item's own looks)
        @defs.all(:effect).each_value { |d| add.(d.id, "auto") if d["auto"] && (d["scope"] || "item") == "item" }
        deps[:scores] = item_scores(item, view, holder, deps)
        deps[:scores].each { |sid, info| info["effects"].each { |id| add.(id, "score:#{sid}") } }
        temps = {}
        Array(fx["temp"]).each do |t|
          u = t["until"].to_f
          next if u <= now

          deps[:until] = [deps[:until], u].compact.min
          temps[t["id"].to_s] = u
          add.(t["id"], "temporary")
        end
        off = Array(fx["off"]).map(&:to_s)
        list = cands.values.filter_map do |d, sources|
          next if off.include?(d.id) && !sources.include?("temporary")
          next if d["applies"] && view && (Array(d["applies"]) & view.categories).empty?
          next if d["applies"] && view.nil?
          next if d["when"] && !cond_met?(d["when"], item, view, holder, deps)
          next if d["off_when"] && cond_met?(d["off_when"], item, view, holder, deps)

          custom = (fx["custom"] || {})[d.id]
          deps[:wearer] = true if d["intensity_from"] && %w[resource].include?(d["intensity_from"]["from"])
          Active.new(defn: d, item: item, sources: sources.uniq, custom: custom, until: temps[d.id],
                     hidden: Array(fx["hidden"]).include?(d.id) && d["suppressible"] != false,
                     intensity: effect_intensity(d, holder, item, custom, deps[:scores]), part_state: :ok)
        end
        resolve_stack(list, policy("max_item_effects").to_i)
      end

      # -- a wearer's effects: their equipment's and their own ------------------------------------

      # Memoized per wearer until an item's effects, the wearer's sets,
      # resonance or own effect state, the environment (when any effect
      # reads it) or a temporary effect's end changes.
      def wearer_effects(e)
        return [] unless effects_on?

        g = @engine.gear
        items = g.enabled? && Gear.holder?(e) ? g.worn_items(e).keys : []
        per = items.map { |i| item_effects(i) }
        fx = e.appearance_data? ? e.appearance_data["fx"] : nil
        temp = fx && Array(fx["temp"]).map { |t| t["until"].to_f }.select { |u| u > wall_now }.min
        m = e.instance_variable_get(:@fx_wearer)
        # (0.28.0) where the entity is counts only if the last build read it
        # (deps[:env]), as for items: everything else a build reads is in
        # the key, so a build that read no condition of the room, hour or
        # weather can't change with them. Before, every move of everyone
        # rebuilt every entity's effects whenever any effect anywhere used
        # the environment.
        env = env_dependent? && (m.nil? || m[3]) ? env_sig(e) : nil
        key = [@defs.version, per.map(&:object_id), wearer_sig(e), env, fx.hash, temp, entity_sig(e)]
        return m[1] if m && m[0] == key

        deps = { wearer: true, env: false, until: nil }
        list = build_wearer_effects(e, per.flatten, deps).freeze
        key[3] = env_dependent? && deps[:env] ? (env || env_sig(e)) : nil
        e.instance_variable_set(:@fx_wearer, [key, list, deps[:entity_scores] || {}, deps[:env]])
        list
      end

      # The entity's own scores, from the same memo as its effects.
      def wearer_scores(e)
        wearer_effects(e)
        (e.instance_variable_get(:@fx_wearer) || [])[2] || {}
      end

      def build_wearer_effects(e, list, deps = { wearer: true, env: false, until: nil })
        list = list.map(&:dup) # (the merge below records sources on its own copies)
        list.concat(own_effects(e, deps))
        # one of each "unique" effect however many items have it (shown
        # once, over all its items); "stack" effects show per item
        merged = []
        uniq = {}
        list.each do |a|
          if (a.defn["stacking"] || "unique") == "unique" && a.item
            if (first = uniq[a.id])
              first.sources = (first.sources + ["item:#{a.item.id}"]).uniq
              next
            end
            uniq[a.id] = a
          end
          merged << a
        end
        # (each item already keeps to max_item_effects; the wearer's own
        # effects resolve among themselves, at most max_wearer_effects)
        merged.select(&:item) + resolve_stack(merged.reject(&:item), policy("max_wearer_effects").to_i)
      end

      # Effects of an entity as a whole (scope entity, or wearer as before
      # 0.25.0): a character's glowing eyes, a mount's flaming hooves, a
      # companion's shadows, a mech's reactor glow, a set's aura. From:
      #
      #   automatic definitions whose roles and conditions match;
      #   the entity's prototype appearance "effects" (ids, or {id, when});
      #   its template's (species') and its transformations' "fx";
      #   its own state: added, switched off, temporary (appearance "fx");
      #   entity score thresholds.
      #
      # Each is placed on an attachment point when it names some (hidden,
      # or a missing/damaged text, when the point is gone or hurt) and given
      # an intensity. (Its states decide only when it shows: visibility.)
      def own_effects(e, deps)
        fx = e.appearance_data? ? (e.appearance_data["fx"] || {}) : {}
        now = wall_now
        out = []
        temps = Array(fx["temp"]).select { |t| t["until"].to_f > now }.to_h { |t| [t["id"].to_s, t["until"].to_f] }
        sources = Hash.new { |h, k| h[k] = [] }
        @defs.all(:effect).each_value { |d| sources[d.id] << "auto" if d["auto"] && Effects.entity_scope?(d) }
        temps.each_key { |id| sources[id] << "temporary" }
        Array(fx["add"]).each { |id| sources[id.to_s] << "entity" }
        entity_proto_effects(e).each do |x|
          id, cond = x.is_a?(Hash) ? [x["id"].to_s, x["when"]] : [x.to_s, nil]
          sources[id] << "prototype" if cond.nil? || cond_met?(cond, nil, nil, e, deps)
        end
        if e.is_a?(Actor) || e.is_a?(Vehicle)
          tv = cached_look(e).template
          Array(tv.is_a?(Hash) ? tv["fx"] : nil).each { |id| sources[id.to_s] << "template:#{tv['id']}" }
          live_transformations(e).each { |tid| Array(@defs.transformation(tid)&.[]("fx")).each { |id| sources[id.to_s] << "transformation:#{tid}" } }
        end
        # (1.0.0) equipment ranks name effects for their holder
        g = @engine.gear
        g.rank_effects(e).each { |id, tid| sources[id.to_s] << "#{Gear::Ranks::MOD_PREFIX}#{tid}" } if g.enabled? && Gear.holder?(e)
        # (1.0.0) ascended sets' and resonance thresholds' looks
        g.ascension_wearer_looks(e).each { |id, src| sources[id.to_s] << src } if g.enabled? && Gear.holder?(e)
        scores = fx_uses[:scores] ? entity_scores(e, deps) : {}
        deps[:entity_scores] = scores
        scores.each { |sid, info| info["effects"].each { |id| sources[id.to_s] << "score:#{sid}" } }
        off = Array(fx["off"]).map(&:to_s)
        pts = nil
        sources.each do |id, src|
          d = @defs.effect(id) or next
          next unless Effects.entity_scope?(d) && eligible?(d, e)

          temp = temps.key?(d.id)
          next if off.include?(d.id) && !temp
          next if d["when"] && !temp && !cond_met?(d["when"], nil, nil, e, deps)
          next if d["off_when"] && cond_met?(d["off_when"], nil, nil, e, deps)

          custom = (fx["custom"] || {})[d.id]
          part, pstate = [nil, :ok]
          if d["attach"] || custom&.[]("attach")
            pts ||= attachment_points(e)
            part, pstate = resolve_attach(d, e, pts, custom)
            next if pstate == :missing && (d["when_missing"] || "hide") == "hide"
            next if pstate == :damaged && d["when_damaged"] == "hide"
            pstate = :ok if pstate == :damaged && d["when_damaged"] != "text"
          end
          out << Active.new(defn: d, item: nil, sources: src.uniq, custom: custom, until: temps[d.id],
                            hidden: Array(fx["hidden"]).include?(d.id) && d["suppressible"] != false,
                            intensity: effect_intensity(d, e, nil, custom, scores), part: part, part_state: pstate)
        end
        out
      end

      # A non-item entity prototype's appearance "effects".
      def entity_proto_effects(e)
        return [] if e.is_a?(Item) || !e.respond_to?(:proto_id) || !e.proto_id

        Array(proto_look(e)["effects"])
      end
    end
  end
end
