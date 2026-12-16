# frozen_string_literal: true

module YamiMUD
  module Gear
    # Slots, wearing and removing, requirements, equipment modifiers, item
    # sets and their bonuses (mixed into Gear::System).
    #
    # Nothing about equipment is kept as bonuses: what an actor wears is
    # saved on the items (their "worn" slots), and the modifiers it gives
    # (sources "item:<id>", "set:<id>", "encumbrance") are derived from it
    # by #refresh, which compares what should apply with what does and
    # changes only the difference, in one statistics transaction. So a
    # removed, destroyed, broken or invalid item can never leave a bonus
    # behind, and wearing the same thing twice gives nothing twice.
    module Equipment
      State = Struct.new(:worn, :active, :inactive, :sets, :unlocks, :effects, :encumbrance, :weight, :volume,
                         :equipped_weight, :signature, :conditional, :requirements, :blocked, :fresh,
                         :resonance, :resonance_sig, :resonance_pub, :sets_sig, :sets_pub,
                         :ranks, :ranks_sig, :ranks_pub, keyword_init: true)

      MOD_CATEGORY = "equipment"

      def state(actor)
        settle(actor) if actor.instance_variable_get(:@gear_pending)
        actor.gear_state ||= State.new(worn: nil, active: [], inactive: {}, sets: {}, unlocks: [], effects: [])
      end

      # -- layouts ------------------------------------------------------------------------

      # {slot key => slot id}: "head", "finger", "finger.2", ... for an
      # actor's body layout (prototype or prop "layout", else the policy
      # default), plus its "extra_slots" and minus its "disabled_slots".
      def slot_keys(actor)
        lid = actor["layout"] || (actor.respond_to?(:proto_id) && actor.proto_id && world.prototype(actor.proto_id)&.[]("layout")) ||
              policy("default_layout")
        extra = actor["extra_slots"]
        disabled = actor["disabled_slots"]
        key = [@defs.version, lid, extra, disabled]
        @slot_cache ||= {}
        hit = @slot_cache[key]
        return hit if hit

        @slot_cache.clear if @slot_cache.size > 1000
        @slot_cache[key] = build_slot_keys(lid, extra, disabled).freeze
      end

      def build_slot_keys(lid, extra, disabled)
        actor = nil
        counts = @defs.layout_slots(lid).dup
        extra.each { |s, n| counts[s.to_s] = counts[s.to_s].to_i + n.to_i if @defs.slot(s) } if extra.is_a?(Hash)
        Array(disabled).each { |s| counts.delete(s.to_s) }
        _ = actor
        out = {}
        counts.sort_by { |s, _| [@defs.slot(s)&.[]("order") || 0, s] }.each do |s, n|
          (1..n.to_i).each { |i| out[i == 1 ? s : "#{s}.#{i}"] = s }
        end
        out
      end

      def slot_name(key)
        sid, n = key.split(".", 2)
        name = @defs.slot(sid)&.name || sid.tr("_", " ")
        n ? "#{name} #{n}" : name
      end

      # The items an actor wears: {item => [slot keys]} (cached per actor).
      def worn_items(actor)
        st = state(actor)
        st.worn ||= actor.items.each_with_object({}.compare_by_identity) { |i, h| (w = ItemData.worn(i)) && h[i] = w }
      end

      def worn_in(actor, key) = worn_items(actor).select { |_, keys| keys.include?(key) }.keys

      # Items carried but not worn (what drop, put and give work on).
      def loose_items(actor) = actor.items.reject { |i| ItemData.worn?(i) }

      # -- wearing --------------------------------------------------------------------------

      # Wears an item from the actor's inventory. `at` picks a slot ("finger",
      # "finger.2", "secondary_hand"). force: (staff, NPC spawning) skips
      # requirements. Returns the slot keys. Raises ValidationError with a
      # reason players can read.
      def equip(actor, item, at: nil, force: false, by: nil)
        raise ValidationError, "Equipment is not enabled." unless enabled?
        raise ValidationError, "You aren't carrying #{item.name}." unless item.location.equal?(actor)
        raise ValidationError, "You are already using #{item.name}." if ItemData.worn?(item)
        raise ValidationError, "#{item.name} is being used for crafting." if ItemData.reserved(item)

        v = view(item)
        raise ValidationError, "You can't wear or wield #{item.name}." unless v.equippable?
        raise ValidationError, "#{item.name} is broken." unless v.functional || force
        raise ValidationError, "#{item.name} is bound to someone else." unless bound_ok?(actor, item, v)

        unless force
          ok, why = Conditions.check(@engine, actor, v.requires)
          raise ValidationError, "You can't use #{item.name} yet: it needs #{why}." unless ok
        end
        keys = find_slots(actor, item, v, at)
        # (1.0.0: specializations that no longer suit it, under a "remove" policy)
        prune_specializations!(actor, item, reason: "incompatible") unless incompatible_specializations(item).empty?
        ev = events.publish(:before_equip, actor: actor, item: item, slots: keys)
        raise ValidationError, (ev.cancel_reason || "You can't use #{item.name}.") if ev.cancelled?

        ItemData.change(item, history: ["equipped", actor.name]) do |g|
          g["worn"] = keys
          bind!(actor, item, v, g) if v.bind && v.bind["on"] == "equip"
        end
        inventory_changed(actor)
        refresh(actor)
        Log.audit("GEAR #{actor.name} equipped #{item.id} by #{by}") if by
        @stats[:equips] += 1
        events.publish(:item_equipped, actor: actor, item: item, slots: keys)
        keys
      end

      def unequip(actor, item, by: nil, reason: :removed)
        keys = ItemData.worn(item) or raise ValidationError, "You aren't using #{item.name}."
        ev = events.publish(:before_unequip, actor: actor, item: item, reason: reason)
        raise ValidationError, (ev.cancel_reason || "You can't remove #{item.name}.") if ev.cancelled? && reason == :removed

        ItemData.change(item, history: ["removed", actor.name]) { |g| g.delete("worn") }
        inventory_changed(actor)
        refresh(actor)
        Log.audit("GEAR #{actor.name} unequipped #{item.id} by #{by}") if by
        @stats[:unequips] += 1
        events.publish(:item_unequipped, actor: actor, item: item, slots: keys, reason: reason)
        keys
      end

      # Chooses slot keys for an item: the first of its slot alternatives
      # that fits (free slot instances, layers, coverage, exclusions, hands).
      def find_slots(actor, item, v, at)
        layout = slot_keys(actor)
        raise ValidationError, "You have nowhere to wear that." if layout.empty?

        alts = v.slots
        if at
          want = at.to_s.downcase.tr(" ", "_")
          alts = alts.select { |alt| alt.include?(want) || alt.include?(want.split(".").first) }
          raise ValidationError, "#{item.name} doesn't go there (#{v.slots.map { |a| a.map { |s| slot_name(s) }.join(' + ') }.join(', or ')})." if alts.empty?
        end
        worn = worn_items(actor)
        reasons = []
        alts.each do |alt|
          keys = []
          ok = alt.all? do |sid|
            candidates = layout.select { |k, s| s == sid && !keys.include?(k) }.keys
            if at&.include?(".")
              want_key = at.end_with?(".1") ? at.chomp(".1") : at
              candidates = candidates.select { |k| k == want_key }
            end
            if candidates.empty?
              reasons << "you have no #{slot_name(sid).downcase}"
              next false
            end
            free = candidates.find { |k| slot_free?(worn, k, v, reasons) }
            free ? keys << free : false
          end
          next unless ok
          next unless compatible?(actor, worn, item, v, keys, reasons)

          return keys
        end
        raise ValidationError, "You can't use #{item.name}: #{reasons.uniq.first(2).join('; ')}."
      end

      def slot_free?(worn, key, v, reasons)
        sid = key.split(".").first
        layers = @defs.slot(sid)&.[]("layers") || 1
        here = worn.select { |_, keys| keys.include?(key) }.keys
        if here.size >= layers
          reasons << "your #{slot_name(key).downcase} is taken by #{here.map(&:name).join(', ')}"
          return false
        end
        clash = here.find { |o| view(o).layer == v.layer }
        if clash
          reasons << "#{clash.name} is already worn at that layer"
          return false
        end
        true
      end

      def compatible?(_actor, worn, item, v, keys, reasons)
        worn.each_key do |o|
          next if o.equal?(item)

          ov = view(o)
          if !(ov.excludes & v.tags).empty? || !(v.excludes & ov.tags).empty?
            reasons << "it can't be worn with #{o.name}"
            return false
          end
          if !v.covers.empty? && ov.layer == v.layer && !(ov.covers & v.covers).empty?
            reasons << "#{o.name} already covers #{(ov.covers & v.covers).join(', ')} at that layer"
            return false
          end
        end
        unless policy("dual_wield")
          hand_keys = keys.select { |k| @defs.slot(k.split(".").first)&.[]("hand") }
          if v.weapon && !hand_keys.empty? && worn.any? { |o, ks| !o.equal?(item) && view(o).weapon && ks.any? { |k| @defs.slot(k.split(".").first)&.[]("hand") } }
            reasons << "you can only wield one weapon at a time"
            return false
          end
        end
        true
      end

      # -- what equipment gives -------------------------------------------------------------

      # Re-derives an actor's equipment modifiers, set bonuses and
      # encumbrance, and applies only the difference.
      def refresh(actor)
        return unless enabled? && actor&.world

        actor.instance_variable_set(:@gear_pending, false) if actor.instance_variable_get(:@gear_pending)
        st = state(actor)
        st.worn = nil
        st.fresh = true
        worn = worn_items(actor)
        layout = worn.empty? ? {} : slot_keys(actor)
        active = []
        inactive = {}
        blocked = []
        conditional = false
        requirements = false
        unequip_list = []
        worn.each do |item, keys|
          v = view(item)
          requirements ||= !v.requires.nil?
          if !v.functional
            inactive[item] = "broken"
          elsif keys.any? { |k| !layout.key?(k) }
            inactive[item] = "no #{keys.reject { |k| layout.key?(k) }.map { |k| slot_name(k).downcase }.join(', ')}"
          elsif !v.requires.nil? && !Conditions.met?(@engine, actor, v.requires)
            case v.on_unmet
            when "unequip" then unequip_list << item
            when "block"
              blocked << item
              active << item
            else inactive[item] = "requirements not met"
            end
          else
            active << item
          end
        end
        unless unequip_list.empty?
          unequip_list.each do |i|
            ItemData.change(i, history: ["removed", "requirements"]) { |g| g.delete("worn") }
            actor.send_text("You can no longer use #{i.name}; you take it off.")
            events.publish(:item_unequipped, actor: actor, item: i, slots: worn[i], reason: :requirements)
          end
          st.worn = nil
        end
        desired = {}
        effects = []
        active.each do |item|
          v = view(item)
          v.mods.each do |m|
            if m["when"]
              conditional = true
              next unless Conditions.met?(@engine, actor, m["when"])
            end
            desired["eq:#{item.id}:#{m['n']}"] = mod_spec(m, "item:#{item.id}", "eq:#{item.id}:#{m['n']}")
          end
          effects.concat(v.effects.map { |e| e.merge("source" => "item:#{item.id}") })
        end
        item_unlocks = active.flat_map { |i| view(i).unlocks } # (1.0.0: ascended items' own)
        sets, set_mods, unlocks, set_effects = compute_sets(actor, active)
        unlocks |= item_unlocks unless item_unlocks.empty?
        desired.merge!(set_mods)
        effects.concat(set_effects)
        res, res_mods, res_unlocks, res_effects = compute_resonance(actor, active)
        desired.merge!(res_mods)
        effects.concat(res_effects)
        unlocks = (unlocks | res_unlocks)
        ranks, rank_mods = compute_ranks(actor, active) # (1.0.0: no mods unless rank_bonuses)
        desired.merge!(rank_mods)
        enc, enc_mods = encumbrance_state(actor)
        desired.merge!(enc_mods)
        old_sets = st.sets
        st.active = active
        st.inactive = inactive
        st.blocked = blocked
        st.effects = effects
        st.unlocks = unlocks
        st.sets = sets
        st.conditional = conditional
        # Statistics changes matter to this actor's equipment only if an
        # item or a set bonus has requirements.
        st.requirements = requirements || sets.any? { |sid, _| (s = @defs.set(sid)) && (s["requires"] || s["bonuses"].any? { |_, b| b["requires"] }) } ||
                          res.any? { |cid, _| (c = @defs.resonance(cid)) && (c["requires"] || c["thresholds"].any? { |_, b| b["requires"] }) }
        st.resonance = res
        st.resonance_sig = res.transform_values { |i| [i["points"], i["thresholds"]] }
        st.ranks = ranks
        st.ranks_sig = ranks.transform_values { |i| [i["score"], i["rank"], Array(i["weapons"]).map { |w| [w["item"], w["rank"]] }] }
        st.encumbrance = enc
        @applying = actor
        begin
          apply_modifiers(actor, desired)
        ensure
          @applying = nil
        end
        equipment_changed(actor)
        set_changes(actor, old_sets, sets)
        resonance_changes(actor)
        rank_changes(actor)
        appearance_effects_check(actor)
        # (1.0.0) skills that worn items, sets and ascension give access to
        rpg.refresh_skill_sources(actor) if rpg.enabled? && rpg.skills?
        @stats[:refreshes] += 1
        st
      end

      def mod_spec(m, source, id)
        s = { "id" => id, "source" => source, "category" => MOD_CATEGORY, "op" => m["op"] || "add", "value" => m["value"],
              "persistence" => "transient" }
        if m["resource"]
          s["resource"] = m["resource"]
          s["target"] = m["target"] || "max"
        else
          s["stat"] = m["stat"]
          s["target"] = m["target"] if m["target"] && m["target"] != "stat"
        end
        s["stacking"] = m["stacking"] if m["stacking"]
        s["priority"] = m["priority"] if m["priority"]
        s
      end

      # Applies the difference between what equipment should give and what
      # the actor has, as one transaction (nothing when nothing differs).
      def apply_modifiers(actor, desired)
        return unless rpg.enabled?

        sig = desired.hash
        st = state(actor)
        return if st.signature == sig

        b = rpg.block(actor)
        have = b ? b.modifiers.select { |m| m.category == MOD_CATEGORY && m.source.start_with?("item:", "set:", "encumbrance", Resonance::MOD_PREFIX, Ranks::MOD_PREFIX) } : []
        return st.signature = sig if have.empty? && desired.empty?

        keep = {}
        remove = []
        have.each do |m|
          d = desired[m.id]
          if d && same_mod?(m, d)
            keep[m.id] = true
          else
            remove << m.id
          end
        end
        add = desired.reject { |id, _| keep.key?(id) }
        if remove.empty? && add.empty?
          st.signature = sig
          return
        end
        rpg.transaction(actor, reason: :equipment) do |tx|
          remove.each { |id| tx.remove(id) }
          add.each_value do |spec|
            tx.apply(spec)
          rescue ValidationError => e
            # A statistic or resource this game does not have: skipped.
            @unknown_mods ||= {}
            Log.warn("gear: modifier #{spec['id']} skipped: #{e.message}") unless @unknown_mods[e.message]
            @unknown_mods[e.message] = true
          end
        end
        st.signature = sig
        @stats[:modifier_changes] += remove.size + add.size
      end

      def same_mod?(m, d)
        m.op == d["op"] && (m.value - d["value"].to_f).abs < 1e-9 && m.source == d["source"] &&
          m.stat == (d["stat"] || d["resource"]).to_s && m.target == (d["target"] || "stat") &&
          (d["stacking"].nil? || m.stacking == d["stacking"])
      end

      # -- sets --------------------------------------------------------------------------------

      # [{set id => info}, {mod id => spec}, unlocks, effects]
      def compute_sets(actor, active)
        return [{}, {}, [], []] if active.empty? || @defs.all(:set).empty?

        candidates = {}
        views = active.to_h { |i| [i, view(i)] }
        views.each_value do |v|
          v.sets.each { |s| candidates[s] = true }
        end
        @defs.tag_sets.each { |sid| candidates[sid] = true }
        info = {}
        functional = views.select { |_, v| v.functional }
        worn = worn_items(actor)
        candidates.each_key do |sid|
          s = @defs.set(sid) or next
          count, pieces = count_pieces(s, functional, worn)
          next if count.zero?

          max = s["max"] || s["pieces"].size
          count = [count, max].min
          met, why = Conditions.check(@engine, actor, s["requires"])
          active_set = count >= (s["min"] || 1) && met
          thresholds = s["bonuses"].keys.map(&:to_i).select { |c| c <= count }
          thresholds = [thresholds.max].compact if s["mode"] == "replace"
          thresholds = thresholds.select { |c| Conditions.met?(@engine, actor, s["bonuses"][c.to_s]["requires"]) }
          nxt = s["bonuses"].keys.map(&:to_i).find { |c| c > count }
          info[sid] = { "count" => count, "max" => max, "pieces" => pieces, "active" => active_set,
                        "thresholds" => active_set ? thresholds : [], "next" => nxt, "why" => why }
        end
        # Mixed-set restrictions: of two exclusive sets, the one with more pieces.
        info.each do |sid, i|
          next unless i["active"]

          Array(@defs.set(sid)["exclusive"]).each do |other|
            o = info[other] or next
            next unless o["active"]

            loser = i["count"] > o["count"] || (i["count"] == o["count"] && @defs.ids(:set).index(sid) < @defs.ids(:set).index(other)) ? o : i
            loser["active"] = false
            loser["thresholds"] = []
            loser["why"] = "cannot be combined with #{loser.equal?(o) ? @defs.set(sid).name : @defs.set(other).name}"
          end
        end
        mods = {}
        unlocks = []
        effects = []
        info.each do |sid, i|
          s = @defs.set(sid)
          i["thresholds"].each do |c|
            b = s["bonuses"][c.to_s]
            Array(b["mods"]).each_with_index do |m, n|
              m = m.merge("stacking" => "highest") if s["stacking"] == "highest" && !m["stacking"]
              next if m["when"] && !Conditions.met?(@engine, actor, m["when"])

              id = "set:#{sid}:#{c}:#{n}"
              mods[id] = mod_spec(m, "set:#{sid}", id)
            end
            unlocks.concat(Array(b["unlocks"]))
            effects.concat(Array(b["effects"]).map { |e| e.merge("source" => "set:#{sid}") })
          end
          # (1.0.0) bonuses for its ascended pieces (docs/ASCENSION.md)
          next unless (sa = s["ascension"]) && i["active"]

          ai = ascended_set_info(actor, s, sa, i, views)
          i["ascension"] = ai
          ai["thresholds"].each do |k|
            th = sa["thresholds"].find { |x| x["key"] == k }
            Array(th["mods"]).each_with_index do |m, n|
              m = m.merge("stacking" => "highest") if s["stacking"] == "highest" && !m["stacking"]
              next if m["when"] && !Conditions.met?(@engine, actor, m["when"])

              id = "set:#{sid}:asc:#{k}:#{n}"
              mods[id] = mod_spec(m, "set:#{sid}", id)
            end
            unlocks.concat(Array(th["unlocks"]))
            effects.concat(Array(th["effects"]).map { |e| e.merge("source" => "set:#{sid}") })
          end
        end
        [info, mods, unlocks.uniq, effects]
      end

      # An active set's ascended pieces: {"pieces", "points", "tier"
      # (lowest), "thresholds" reached, "next"}. A piece counts when it
      # has reached the set's (or the threshold's) minimum tier on the set's
      # track (any ascension track if it names none).
      def ascended_set_info(actor, s, sa, info, views)
        by_id = views.keys.to_h { |it| [it.id, it] }
        worn = info["pieces"].values.flat_map { |x| Array(x) }.filter_map { |id| by_id[id] }
        tier_of = lambda do |it|
          a = views[it].ascension or next 0
          tr = a["tracks"] || {}
          sa["track"] ? tr.dig(sa["track"], "tier").to_i : (tr.values.map { |x| x["tier"] }.max || 0)
        end
        tiers = worn.to_h { |it| [it, tier_of.(it)] }
        base_min = (sa["min_tier"] || 1).to_i
        max = s["max"] || s["pieces"].size
        met = sa["thresholds"].select do |th|
          min = (th["min_tier"] || base_min).to_i
          up = tiers.select { |_, t| t >= [min, 1].max }
          ok = true
          ok &&= up.size >= th["pieces"].to_i if th["pieces"] && !th["specialization"]
          ok &&= up.values.sum >= th["points"].to_i if th["points"]
          if th["specialization"]
            with = up.keys.count { |it| views[it].specializations.key?(th["specialization"].to_s) }
            ok &&= with >= [th["pieces"].to_i, 1].max
          end
          ok &&= info["count"] >= max && worn.size >= max && worn.all? { |it| tiers[it] >= [min, 1].max } if th["complete"]
          ok &&= Conditions.met?(@engine, actor, th["requires"]) if th["requires"]
          ok
        end.map { |th| th["key"] }
        met = [met.last].compact if sa["mode"] == "replace"
        up = tiers.select { |_, t| t >= base_min }
        nxt = sa["thresholds"].find { |th| !met.include?(th["key"]) && th["pieces"] && !th["specialization"] }
        { "pieces" => up.size, "points" => up.values.sum, "tier" => up.values.min || 0, "thresholds" => met,
          "next" => nxt&.[]("key") }
      end

      # [pieces counted, {piece key => item id}] for one set.
      def count_pieces(s, views, worn)
        minq = s["min_quality"] && @defs.quality(s["min_quality"])&.[]("rank")
        minc = s["min_condition"]
        eligible = minq.nil? && minc.nil? ? views : views.select do |_, v|
          (minq.nil? || v.quality_rank >= minq) && (minc.nil? || v.durability_pct >= minc)
        end
        used = {}.compare_by_identity
        pieces = {}
        count = 0
        s["pieces"].each do |p|
          matches = eligible.select do |item, v|
            (p["protos"].include?(v.proto_id) || !(p["tags"] & v.tags).empty?) &&
              (p["slot"].nil? || worn[item]&.any? { |k| k.split(".").first == p["slot"] })
          end.keys
          if s["duplicates"] == "count"
            fresh = matches.reject { |m| used[m] }
            fresh.each { |m| used[m] = true }
            next if fresh.empty?

            pieces[p["key"]] = fresh.map(&:id)
            count += fresh.size
          else
            m = matches.find { |x| !used[x] } or next
            used[m] = true
            pieces[p["key"]] = m.id
            count += 1
          end
        end
        [count, pieces]
      end

      # Appearance effects that depend on equipment (Appearance::Effects):
      # re-checked when it changes.
      def appearance_effects_check(holder)
        app = @engine.appearance
        app.fx_check(holder) if app&.respond_to?(:effects_on?) && app.effects_on?
      end

      # Set bonus changes are announced once they are final (0.23.1): at
      # once outside an economy unit, when one commits, never while one is
      # rolled back; compared with what was last announced, so a state that
      # was undone is never told about, and nothing twice.
      def set_changes(actor, _old, now)
        st = state(actor)
        st.sets_sig = now.to_h { |sid, i| [sid, [i["thresholds"] || [], i["count"] || 0, Array(i.dig("ascension", "thresholds"))]] }
        return if (st.sets_pub || {}) == st.sets_sig

        eco = @engine.economy
        return if eco.rolling_back?

        eco.in_unit? ? eco.after_commit { publish_sets(actor) } : publish_sets(actor)
      end

      def publish_sets(actor)
        st = state(actor)
        now = st.sets_sig || {}
        was = st.sets_pub || {}
        return if now == was

        st.sets_pub = now
        (was.keys | now.keys).each do |sid|
          s0 = @defs.set(sid)
          asc_gained = Array(now[sid]&.[](2)) - Array(was[sid]&.[](2))
          asc_gained.each do |k|
            th = s0&.dig("ascension", "thresholds")&.find { |x| x["key"] == k } or next
            actor.send_text("{cyan}#{s0.name}: #{th['name'] || 'ascended bonus'} active.{x}")
            events.publish(:ascension_set_threshold_reached, actor: actor, set: sid, threshold: k, name: th["name"],
                                                             pieces: state(actor).sets.dig(sid, "ascension", "pieces"),
                                                             points: state(actor).sets.dig(sid, "ascension", "points"))
          end
          (Array(was[sid]&.[](2)) - Array(now[sid]&.[](2))).each do |k|
            th = s0&.dig("ascension", "thresholds")&.find { |x| x["key"] == k } or next
            actor.send_text("{cyan}#{s0.name}: #{th['name'] || 'ascended bonus'} lost.{x}")
          end
          a = was[sid]&.first || []
          b = now[sid]&.first || []
          next if a == b

          gained = b - a
          lost = a - b
          s = @defs.set(sid) or next
          gained.each { |c| actor.send_text("{cyan}#{s.name}: #{c}-piece bonus active.{x}") }
          lost.each { |c| actor.send_text("{cyan}#{s.name}: #{c}-piece bonus lost.{x}") }
          events.publish(:set_bonus_changed, actor: actor, set: sid, thresholds: b, gained: gained, lost: lost,
                                             count: now[sid]&.last || 0)
        end
      end

      # -- requirements over time -----------------------------------------------------------

      def requirements_may_have_changed(entity)
        return if @applying.equal?(entity) # its own equipment changed it
        st = entity.gear_state if entity.respond_to?(:gear_state)
        return unless st&.requirements
        return if @refreshing&.[](entity)

        (@refreshing ||= {}.compare_by_identity)[entity] = true
        begin
          refresh(entity)
        ensure
          @refreshing.delete(entity)
        end
      end

      # Can the actor use this item now (worn, functional, requirements met)?
      def usable?(actor, item)
        st = state(actor)
        worn_items(actor).key?(item) && st.active.include?(item) && !Array(st.blocked).include?(item)
      end

      # Effects active on an actor from equipment and sets, optionally only
      # those triggered by an event ("attack", "defense", "damage",
      # "healing", "resource"): data for future systems, not resolved here.
      def effects_for(actor, trigger = nil)
        list = state(actor).effects || []
        trigger ? list.select { |e| e["on"] == trigger.to_s } : list
      end

      def unlocks(actor) = state(actor).unlocks || []
      def active_sets(actor) = (state(actor).sets || {}).select { |_, i| i["active"] }

      def moved(actor)
        st = actor.gear_state
        refresh(actor) if st&.conditional
        interrupt_on_move(actor)
      end
    end
  end
end
