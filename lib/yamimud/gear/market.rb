# frozen_string_literal: true

module YamiMUD
  module Gear
    # Appraisal and the merchants' side (mixed into Gear::System).
    #
    # Shop records gain: "repairs" (yes: the merchant repairs items),
    # "repair_markup" (price factor), "appraises" (yes: appraisal is
    # exact; otherwise players see an estimate), "crafts" (recipe ids the
    # merchant's station may be used for, for "craft_fee").
    module Market
      # An item's worth (per unit and in all), from its base value,
      # materials, quality, rarity, condition, enhancements, attachments
      # and components.
      def appraise(item)
        v = view(item)
        { "unit" => v.value.round(2), "total" => v.total_value.round(2), "base" => v.base_value, "qty" => v.qty,
          "quality" => v.quality&.name, "rarity" => v.rarity&.name, "condition" => v.condition&.name,
          "enhancements" => v.enhancements, "attachments" => v.socketed.size }
      end

      # What a shop pays for an item (Commerce#sell_price asks this for
      # equipment): appraised value instead of the prototype's flat value.
      def sell_value(item)
        return nil unless enabled? && gear?(item)

        v = view(item)
        return 0 if v.no_trade && !policy("sell_bound")
        return 0 if ItemData.bound(item) && !policy("sell_bound")

        v.total_value
      end

      def sellable?(item)
        return true unless enabled? && gear?(item)
        return false if ItemData.worn?(item) || ItemData.reserved(item)

        v = view(item)
        !v.no_destroy && (policy("sell_bound") || (!v.no_trade && !ItemData.bound(item)))
      end

      def repair_price(shop, item)
        _, price = repair_quote(item)
        (price * (shop["repair_markup"] || 1).to_f).ceil
      end
    end

    # GMCP and MSDP (mixed into Gear::System): Char.Equipment,
    # Char.Inventory and Char.Crafting to the player's own client, only
    # when something changed (coalesced every gear.protocol_interval).
    module Protocols
      def init_protocols
        @changed_eq = {}.compare_by_identity
        @changed_inv = {}.compare_by_identity
        @changed_craft = {}.compare_by_identity
        @sent_gear = {}.compare_by_identity
      end

      def equipment_changed(actor) = (@changed_eq[actor] = true if actor.is_a?(Character) && actor.session)
      def mark_inventory(actor) = (@changed_inv[actor] = true if actor.is_a?(Character) && actor.session)
      def mark_crafting(actor) = (@changed_craft[actor] = true if actor.is_a?(Character) && actor.session)

      # An item's name as the game's own text shows it: its custom or
      # generated name ("the Ring of Hollow Stars") when it has one.
      def shown_name(item) = gear?(item) ? view(item).name : item.name

      def equipment_payload(char)
        layout = slot_keys(char)
        worn = worn_items(char)
        st = state(char)
        { "slots" => layout.map do |k, _|
          items = worn.select { |_, ks| ks.include?(k) }.keys
          { "slot" => k, "name" => slot_name(k), "items" => items.map { |i| { "id" => i.id, "name" => shown_name(i), "active" => st.active.include?(i), "effects" => own_effects_payload(i), "ascension" => ascension_payload(i) }.compact } }
        end,
          "sets" => (st.sets || {}).map { |sid, i| { "id" => sid, "name" => @defs.set(sid)&.name, "count" => i["count"], "max" => i["max"], "active" => i["active"], "bonuses" => i["thresholds"], "next" => i["next"], "ascension" => i["ascension"]&.slice("pieces", "points", "thresholds") }.compact },
          "unlocks" => st.unlocks || [] }.merge(ranks_payload(char))
      end

      # (1.0.0) {"ranks": {track: {name, measures, score, rank, rank_name, next, next_name, next_at, weapons}}}:
      # nothing when the game has no equipment ranks
      def ranks_payload(actor)
        info = ranks(actor)
        return {} if info.empty?

        { "ranks" => info.filter_map do |tid, i|
          t = @defs.rank(tid) or next
          [tid, { "name" => t.name, "measures" => t["measures"] || "armor", "score" => i["score"], "rank" => i["rank"],
                  "rank_name" => i["rank"] ? rank_name(t, i["rank"]) : nil, "next" => i["next"],
                  "next_name" => i["next"] ? rank_name(t, i["next"]) : nil, "next_at" => i["next_at"],
                  "weapons" => i["weapons"]&.map { |w| w.merge("rank_name" => w["rank"] ? rank_name(t, w["rank"]) : nil) } }.compact]
        end.to_h }
      end

      # (1.0.0) An item's ascension for Char.Equipment: {"tier", "name",
      # "track", "specializations", "capacity", "used"}; nil when it has none.
      def ascension_payload(item)
        a = gear?(item) ? view(item).ascension : nil
        return nil unless a

        best = (a["tracks"] || {}).max_by { |_, x| x["tier"] }
        return nil unless best && best[1]["tier"].positive?

        { "tier" => best[1]["tier"], "name" => best[1]["name"], "track" => best[0],
          "specializations" => view(item).specializations, "capacity" => a["capacity"], "used" => a["used"] }.compact
      end

      # The wearer's own items' appearance effects (Appearance: the owner
      # sees all of them, hidden ones marked; scores too).
      def own_effects_payload(item)
        app = @engine.appearance
        return nil unless app&.effects_on?

        list = app.known_item_effects(item, carrier_of(item) || item).map do |a|
          names, = app.colors_of(a)
          { "id" => a.id, "name" => a.defn.name, "category" => a.defn["category"], "colors" => names, "hidden" => a.hidden || nil,
            "until" => a.until&.round, "text" => ANSI.strip(app.fx_text(a, "short", mode: "text") || app.fx_text(a, "text", mode: "text").to_s) }.compact
        end
        v = gear?(item) ? view(item) : nil
        scores = app.item_scores(item, v, carrier_of(item), { wearer: false, env: false }).select { |sid, i| app.defs.score(sid)&.[]("visible") != false && i["points"].positive? }
        out = {}
        out["active"] = list unless list.empty?
        out["scores"] = scores.transform_values { |i| i.slice("points", "thresholds") } unless scores.empty?
        out.empty? ? nil : out
      end

      def inventory_payload(char)
        enc = encumbrance(char)
        { "items" => char.items.reject { |i| ItemData.worn?(i) }.first(200).map do |i|
          v = gear?(i) ? view(i) : nil
          { "id" => i.id, "name" => v ? v.name : i.name, "qty" => ItemData.qty(i), "weight" => v ? v.total_weight.round(2) : 0,
            "category" => v&.category, "condition" => v&.condition&.name, "reserved" => !ItemData.reserved(i).nil? }.compact
        end, "encumbrance" => enc }
      end

      def crafting_payload(char) = { "jobs" => jobs_of(char) }

      def send_all(session, force: false)
        return unless session&.character && enabled?

        c = session.character
        send_pkg(session, "Char.Equipment", equipment_payload(c), force)
        send_pkg(session, "Char.Inventory", inventory_payload(c), force)
        send_pkg(session, "Char.Crafting", crafting_payload(c), force)
      end

      def send_pkg(session, pkg, data, force)
        sent = (@sent_gear[session] ||= {})
        return if !force && sent[pkg] == data

        sent[pkg] = data
        session.gmcp(pkg, data) if config("gmcp", true)
      end

      def flush_protocols
        return unless enabled?

        save_rank_board if @rank_board_dirty
        @sent_gear.delete_if { |s, _| s.closed? }
        [[@changed_eq, "Char.Equipment", :equipment_payload], [@changed_inv, "Char.Inventory", :inventory_payload],
         [@changed_craft, "Char.Crafting", :crafting_payload]].each do |set, pkg, m|
          next if set.empty?

          list = set.keys
          set.clear
          list.each do |c|
            s = c.session or next
            send_pkg(s, pkg, send(m, c), false)
            s.protocols&.msdp_update! if config("msdp", true)
          end
        end
        # Crafting progress for players with running jobs.
        @job_index.each_value { |(a, _)| @changed_craft[a] = true if a.is_a?(Character) && a.session }
      end

      def register_gmcp
        %w[Char.Equipment Char.Inventory Char.Crafting].each { |n| @engine.register_gmcp_package(n, owner: :gear) { enabled? && config("gmcp", true) } }
      end

      def register_msdp
        return unless @engine.respond_to?(:register_msdp_variable)

        @engine.unregister_msdp_owner(:gear)
        return unless enabled? && config("msdp", true)

        enc = ->(s, k) { (c = s.character) ? encumbrance(c)[k] : "" }
        @engine.register_msdp_variable("CARRY_WEIGHT", owner: :gear) { |s| enc.(s, "weight").to_s }
        @engine.register_msdp_variable("CARRY_CAPACITY", owner: :gear) { |s| enc.(s, "capacity").to_s }
        @engine.register_msdp_variable("ENCUMBRANCE", owner: :gear) { |s| enc.(s, "state_name").to_s }
        @engine.register_msdp_variable("EQUIPMENT", owner: :gear) do |s|
          c = s.character or next({})
          worn_items(c).to_h { |i, ks| [ks.join("+").upcase, i.name] }
        end
        @engine.register_msdp_variable("CRAFTING", owner: :gear) do |s|
          c = s.character or next({})
          jobs_of(c).to_h { |j| [j["id"], { "NAME" => j["name"], "PROGRESS" => j["progress"].to_s }] }
        end
      rescue ContentError => e
        Log.warn("gear: MSDP: #{e.message}")
      end
    end
  end
end
