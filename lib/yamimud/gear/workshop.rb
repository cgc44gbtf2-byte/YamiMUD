# frozen_string_literal: true

module YamiMUD
  module Gear
    # Durability and repair, enhancements, sockets and attachments,
    # components, salvage (mixed into Gear::System). All of it is exposed
    # for later systems (combat wears equipment down through #degrade).
    module Workshop
      # -- durability -------------------------------------------------------------------

      # Wears an item down (combat, use, time). Applies the broken policy at
      # zero: disabled (default), partially functional, or destroyed.
      # Returns the new durability (nil for items without durability).
      def degrade(item, amount, permanent: 0.0, by: nil)
        v = view(item)
        return nil unless v.max_durability

        amt = Gear.number(amount, "amount")
        raise ValidationError, "amount cannot be negative" if amt.negative?

        was_functional = v.functional
        cur = [v.durability - amt, 0].max
        ItemData.change(item, history: (by ? ["worn down", "#{amt} by #{by}"] : nil)) do |g|
          g["dur"] = cur.round(3)
          g["dloss"] = (g["dloss"].to_f + permanent.to_f).round(3) if permanent.to_f.positive?
        end
        nv = view(item)
        # What it gives changes with its condition state, not every point.
        item_changed(item) if !nv.condition.equal?(v.condition) || nv.functional != was_functional || permanent.to_f.positive?
        holder = carrier_of(item)
        if cur <= 0 && v.broken == "destroy" && !v.no_destroy
          holder&.send_text("{red}#{item.name} breaks apart.{x}")
          events.publish(:item_broken, item: item, actor: holder, destroyed: true)
          world.destroy(item)
          return 0.0
        end
        if was_functional && !nv.functional
          holder&.send_text("{red}#{item.name} is broken.{x}")
          events.publish(:item_broken, item: item, actor: holder, destroyed: false)
          advancement_broke(item) # (each track's lifecycle on_break rule)
        elsif v.condition&.id != nv.condition&.id && nv.condition
          holder&.send_text("#{item.name} is now #{nv.condition.name.downcase}.") if nv.condition["message"].nil?
          holder&.send_text(nv.condition["message"]) if nv.condition["message"]
        end
        @stats[:degraded] += 1
        cur
      end

      # What repairing costs: [points, price in the policy currency].
      def repair_quote(item)
        v = view(item)
        raise ValidationError, "#{item.name} can't be repaired." unless v.max_durability
        missing = v.max_durability - v.durability
        raise ValidationError, "#{item.name} doesn't need repairing." if missing <= 0.0001

        price = (missing / [v.max_durability, 1].max * v.base_value * policy("repair_price").to_f * 10).ceil
        [missing, price]
      end

      # Repairs an item: with a repair recipe's materials and tools
      # (`with: :materials`), or paid at a merchant offering repairs. Each
      # repair may permanently lower the maximum (policy repair_max_loss).
      def repair(actor, item, shop: nil, by: nil)
        missing, price = repair_quote(item)
        v = view(item)
        if shop
          cur = shop["currency"] || policy("currency") || @engine.gameplay&.default_currency
          eco = @engine.economy
          raise ValidationError, "That costs #{eco.fmt(cur, price)}; you have #{eco.fmt(cur, actor.balance(cur))}." if actor.balance(cur) < price

          eco.charge(actor, cur, price, to: eco.merchant_account(shop), sink: "repair", meta: { "item" => item.proto_id })
          paid = eco.fmt(cur, price)
        else
          r = repair_recipe(item) or raise ValidationError, "You don't know how to repair #{item.name}; find someone who repairs things."
          pl = plan(actor, r)
          raise ValidationError, pl.problems.first unless pl.problems.empty?

          pl.takes.each { |_, ch| ch.each { |i, n, _| take_units(i, n) } }
          pl.costs.each { |res, n| rpg.consume(actor, res, n) }
          pl.tools.each_value { |t| degrade(t, (view(t).tool["wear"] || 1).to_f) if t && view(t).max_durability }
          paid = r.name
        end
        loss = v.max_durability * policy("repair_max_loss").to_f
        change_item(item, history: ["repaired", "#{actor.name} (#{paid})#{" by #{by}" if by}"]) do |g|
          g.delete("dur")
          g["dloss"] = (g["dloss"].to_f + loss).round(3) if loss.positive?
        end
        @stats[:repairs] += 1
        events.publish(:item_repaired, actor: actor, item: item, points: missing, paid: paid)
        [missing, paid]
      end

      def repair_recipe(item)
        v = view(item)
        @defs.all(:recipe).values.find { |r| r["repair"] && !(r["repair"] & v.categories).empty? }
      end

      # -- enhancements -------------------------------------------------------------------

      def enhancement_level(item, id) = (ItemData.get(item)["enh"] || {})[id.to_s].to_i

      def enhance_check(actor, item, e)
        raise ValidationError, "Enhancing is not possible in this game." unless policy("enhancement")

        v = view(item)
        raise ValidationError, "#{item.name} can't be enhanced." if v.gear_data["enhance"] == false
        if e["applies"] && (e["applies"] & v.categories).empty?
          raise ValidationError, "#{e.name} works on #{e['applies'].join(', ')}, not #{item.name}."
        end
        lvl = enhancement_level(item, e.id)
        max = e["max_level"] || 1
        raise ValidationError, "#{item.name} is already at #{e.name} #{lvl} (the most)." if lvl >= max
        if Gear.capacity_track?(e) && v.used_capacity >= v.capacity
          raise ValidationError, "#{item.name} can take no more enhancements (#{v.used_capacity}/#{v.capacity})."
        end
        ok, why = Conditions.check(@engine, actor, e["requires"])
        raise ValidationError, "You need #{why}." unless ok

        lvl
      end

      # Enhances an item one level (Gear::Advancement#advance: immediately,
      # in one economy unit; or as a timed crafting job when the enhancement
      # has a duration). Success follows the quote's chance (seeded);
      # failure has its configured consequence.
      def enhance(actor, item, enhancement_id, seed: nil, by: nil, service: nil)
        advance(actor, item, enhancement_id, service: service, seed: seed, by: by)
      end

      # The 0.13 timed path: a crafting job holding the materials, the fee
      # in escrow; the quote's formulas give its fixed costs.
      def enhance_job(actor, item, e, seed: nil, by: nil)
        q = advancement_quote(actor, item, e)
        r = Def.new(:recipe, "enh_#{e.id}", { "name" => e.name, "inputs" => q["materials"], "tools" => e["tools"],
                                              "station" => e["station"], "costs" => e["costs"], "money" => q["money"],
                                              "duration" => e["duration"], "outputs" => [] }, "enhancement")
        pl = plan(actor, r, inventory: actor.items.reject { |i| i.equal?(item) })
        raise ValidationError, pl.problems.first unless pl.problems.empty?

        job = { "id" => YamiMUD::ID.generate("cj"), "kind" => "enhance", "recipe" => "enh_#{e.id}", "enh" => e.id,
                "target" => item.id, "count" => 1, "station" => pl.station&.id, "room" => actor.room&.id,
                "started" => now.round(3), "seed" => (seed || job_seed).to_i, "items" => {}, "money" => pl.money,
                "tools" => pl.tools.compact.transform_values(&:id), "by" => by }
        begin_job(actor, job, pl)
        change_item(item) { |g| g["rsv"] = job["id"] }
        if e["duration"].to_f.positive?
          job["ends"] = (now + e["duration"].to_f).round(3)
          schedule_job(actor, job)
          actor.send_text("You begin working on #{item.name}.")
          job
        else
          complete_job(actor, job["id"])
        end
      end

      def finish_enhancement(actor, job, reserved)
        e = @defs.enhancement(job["enh"])
        item = world.find(job["target"])
        end_job(actor, job, done: true)
        if item && ItemData.reserved(item) == job["id"]
          ItemData.change(item) { |g| g.delete("rsv") }
        end
        unless e && item
          reserved.each { |i, _| change_item(i) { |g| g.delete("rsv") } }
          return nil
        end
        rng = Random.new(job["seed"])
        lvl = enhancement_level(item, e.id)
        q = advancement_quote(actor, item, e)
        chance = q["chance"]
        success = rng.rand < chance
        consume_materials = success || q["on_failure"] != "none"
        reserved.each do |i, n|
          ItemData.change(i) { |g| g.delete("rsv") }
          consume_materials ? take_units(i, n) : item_changed(i)
        end
        (job["tokens"] || {}).each { |res, tok| YamiMUD.best_effort("crafting: commit reservation") { rpg.commit_reservation(actor, res, tok) } }
        outcome = if success
                    change_item(item, history: ["enhanced", "#{e.id} #{lvl + 1} by #{actor.name}"]) do |g|
                      (g["enh"] ||= {})[e.id] = lvl + 1
                      (g["o"] ||= {})["rarity"] = e["rarity"] if e["rarity"]
                    end
                    actor.send_text("{green}#{item.name}: #{e.name} #{lvl + 1}.{x}")
                    "success"
                  else
                    failure_consequence(actor, item, e, lvl, q["on_failure"])
                  end
        events.publish(:item_enhanced, actor: actor, item: item, enhancement: e.id, level: enhancement_level(item, e.id),
                                       success: success, outcome: outcome)
        if success
          events.publish(:equipment_advanced, actor: actor, item: item, track: e.id, level: lvl + 1, tier: tier_for(e, lvl + 1)&.[]("index"),
                                              service: nil, provider: nil, quote: q)
          a = tier_for(e, lvl)
          b = tier_for(e, lvl + 1)
          if b && a && a["index"] != b["index"]
            events.publish(:advancement_tier_reached, actor: actor, item: item, track: e.id, tier: b["index"], name: b["name"], level: lvl + 1)
          end
        else
          events.publish(:advancement_failed, actor: actor, item: item, track: e.id, level: item.world ? enhancement_level(item, e.id) : 0,
                                              outcome: outcome, quote: q)
        end
        Log.audit("GEAR enhance #{item.id} #{e.id} #{outcome} by #{job['by']}") if job["by"]
        @stats[:"enhance_#{success ? 'success' : 'failure'}"] += 1
        job["result"] = { "outcome" => outcome, "level" => item.world ? enhancement_level(item, e.id) : 0 }
      end

      def failure_consequence(actor, item, e, lvl, rule = nil)
        case rule || e["on_failure"]
        when "durability"
          degrade(item, (view(item).max_durability || 0) * (e["durability_loss"] || 10).to_f / 100.0)
          actor.send_text("{yellow}The work goes wrong and #{item.name} is damaged.{x}")
          "damaged"
        when "level_down"
          change_item(item, history: ["enhancement lost", "#{e.id} #{lvl}"]) do |g|
            lvl > 1 ? g["enh"][e.id] = lvl - 1 : g["enh"]&.delete(e.id)
          end
          actor.send_text("{yellow}The work goes wrong: #{item.name} loses some of its #{e.name.downcase}.{x}")
          "level_down"
        when "destroy"
          if view(item).no_destroy
            actor.send_text("{yellow}The work fails.{x}")
            "failed"
          else
            actor.send_text("{red}#{item.name} is destroyed!{x}")
            world.destroy(item)
            "destroyed"
          end
        else
          actor.send_text("{yellow}The work fails#{e['on_failure'] == 'materials' ? ', and the materials are lost' : ''}.{x}")
          "failed"
        end
      end

      # Undoes the last level of a reversible enhancement.
      def revert_enhancement(actor, item, enhancement_id, by: nil)
        e = @defs.enhancement(enhancement_id) or raise ValidationError, "There is no enhancement #{enhancement_id}."
        raise ValidationError, "#{e.name} is undone with 'revert' (docs/ASCENSION.md)." if Gear.ascension_track?(e)
        raise ValidationError, "#{e.name} can't be undone." unless e["reversible"]

        lvl = enhancement_level(item, e.id)
        raise ValidationError, "#{item.name} has no #{e.name}." if lvl.zero?

        change_item(item, history: ["enhancement removed", "#{e.id} #{lvl} by #{by || actor.name}"]) do |g|
          lvl > 1 ? g["enh"][e.id] = lvl - 1 : g["enh"].delete(e.id)
        end
        lvl - 1
      end

      # -- sockets and attachments --------------------------------------------------------

      def free_sockets(item)
        v = view(item)
        used = v.socketed.group_by { |s| s["type"] }.transform_values(&:size)
        v.sockets.to_h { |t, n| [t, n - used[t].to_i] }
      end

      # Puts an attachment item into a socket of another item. The
      # attachment leaves the world and lives inside the host (it cannot be
      # in two places, so it cannot be duplicated).
      def attach(actor, host, attachment, by: nil)
        [host, attachment].each do |i|
          raise ValidationError, "You aren't carrying #{i.name}." unless carrier_of(i).equal?(actor)
          raise ValidationError, "#{i.name} is being used for crafting." if ItemData.reserved(i)
        end
        av = view(attachment)
        a = av.attachment or raise ValidationError, "#{attachment.name} can't be attached to anything."
        type = a["type"].to_s
        atype = @defs.attachment(type)
        hv = view(host)
        if atype&.[]("applies") && (atype["applies"] & hv.categories).empty?
          raise ValidationError, "#{attachment.name} doesn't fit #{host.name}."
        end
        raise ValidationError, "#{host.name} has no free #{type} socket." unless free_sockets(host)[type].to_i.positive?
        raise ValidationError, "#{host.name} can take nothing more (#{hv.used_capacity}/#{hv.capacity})." if hv.capacity.positive? && hv.used_capacity >= hv.capacity
        if (why = attach_capacity_problem(host, attachment)) # (1.0.0: an ascended item's capacities)
          raise ValidationError, why
        end

        attachment = split_stack(attachment, 1) if ItemData.qty(attachment) > 1
        h = embed(attachment)
        change_item(host, history: ["attached", "#{h['name']} by #{by || actor.name}"]) do |g|
          (g["sock"] ||= []) << { "type" => type, "item" => h }
        end
        @stats[:attached] += 1
        events.publish(:item_attached, actor: actor, item: host, attachment: h["id"])
        host
      end

      # Takes an attachment out (by index or name). Depending on its type's
      # removal policy it comes back, is destroyed, or survives by chance.
      def detach(actor, host, which, seed: nil, by: nil)
        raise ValidationError, "You aren't carrying #{host.name}." unless carrier_of(host).equal?(actor)

        list = ItemData.get(host)["sock"] || []
        idx = which.is_a?(Integer) ? which : list.index { |s| s["item"]["name"].to_s.downcase.include?(which.to_s.downcase) }
        raise ValidationError, "#{host.name} has nothing like that attached." unless idx && list[idx]

        entry = list[idx]
        atype = @defs.attachment(entry["type"])
        keep = case atype&.[]("removal")
               when "destroy" then false
               when "chance" then Random.new(seed || job_seed).rand < (atype["keep_chance"] || 0.5).to_f
               else true
               end
        change_item(host, history: ["detached", "#{entry['item']['name']} by #{by || actor.name}#{' (destroyed)' unless keep}"]) do |g|
          g["sock"].delete_at(idx)
        end
        back = nil
        each_unique_hash(entry["item"]) { |pr, id| release_unique(pr, id) } unless keep
        if keep
          back = materialize(entry["item"], into: actor)
          inventory_changed(actor)
        end
        events.publish(:item_detached, actor: actor, item: host, attachment: back, destroyed: !keep)
        back
      end

      # -- components ---------------------------------------------------------------------

      # Replaces one component of a built item; the old one comes back.
      def replace_component(actor, item, part, component, by: nil)
        comps = ItemData.get(item)["comp"] || {}
        raise ValidationError, "#{item.name} has no #{part}." unless comps.key?(part.to_s)

        cv = view(component)
        raise ValidationError, "#{component.name} is not a component." unless cv.component
        old_type = Item.from_h(comps[part.to_s]).then { |o| view_of_hash(o).component&.[]("type") }
        raise ValidationError, "#{component.name} is not a #{old_type}." if old_type && cv.component["type"] != old_type
        raise ValidationError, "You aren't carrying #{component.name}." unless carrier_of(component).equal?(actor)

        component = split_stack(component, 1) if ItemData.qty(component) > 1
        old_h = comps[part.to_s]
        h = embed(component)
        change_item(item, history: ["component replaced", "#{part} by #{by || actor.name}"]) { |g| g["comp"][part.to_s] = h }
        old = materialize(old_h, into: actor)
        inventory_changed(actor)
        old
      end

      def view_of_hash(item) = (@builder ||= ViewBuilder.new(self, @defs)).build(item)

      # -- salvage -------------------------------------------------------------------------

      # What salvaging would give: [[proto id, qty], ...] plus recovered
      # components and attachments. Never more than salvage_ratio of what
      # went in (and never everything, unless the policy allows profit).
      def salvage_yield(item)
        v = view(item)
        raise ValidationError, "#{item.name} can't be salvaged." if v.categories.any? { |c| @defs.category(c)&.[]("salvage") == false }
        raise ValidationError, "#{item.name} can't be salvaged." if v.no_destroy

        ratio = policy("salvage_ratio").to_f
        ratio = [ratio, 0.99].min unless policy("allow_salvage_profit")
        cond = v.max_durability ? (v.durability_pct / 100.0) : 1.0
        base = if v.salvage
                 v.salvage.map { |o| [o["item"], Gear.range!(o["qty"] || 1, "qty")[1]] }
               elsif (c = ItemData.get(item)["crafted"]) && c["inputs"]
                 c["inputs"]
               else
                 v.materials.values.uniq.filter_map do |m|
                   md = @defs.material(m)
                   md && md["item"] ? [md["item"], [v.weight.round, 1].max] : nil
                 end
               end
        qty = ItemData.qty(item)
        base.filter_map do |proto, n|
          k = (n.to_f * qty * ratio * cond).floor
          k.positive? ? [proto, k] : nil
        end
      end

      def salvage(actor, item, by: nil)
        raise ValidationError, "You aren't carrying #{item.name}." unless carrier_of(item).equal?(actor)
        raise ValidationError, "Remove #{item.name} first." if ItemData.worn?(item)
        raise ValidationError, "#{item.name} is being used for crafting." if ItemData.reserved(item)

        out = salvage_yield(item)
        g = ItemData.get(item)
        recovered = []
        (g["comp"] || {}).each_value { |h| recovered << h }
        (g["sock"] || []).each { |s| recovered << s["item"] }
        made = []
        name = item.name
        salvage_advancement(actor, item) # (stored resources, and refunds the tracks allow)
        world.destroy(item)
        out.each do |proto, n|
          next unless world.prototype(proto)

          stack = world.prototype(proto)["gear"].is_a?(Hash) && world.prototype(proto)["gear"]["stackable"]
          if stack
            i = world.spawn(proto, into: actor, spawned_by: "salvage")
            ItemData.change(i) { |gg| gg["n"] = n } if n > 1
            item_changed(i)
            merge_stack(actor, i)
            made << i
          else
            n.times { made << world.spawn(proto, into: actor, spawned_by: "salvage") }
          end
        end
        recovered.each { |h| made << materialize(h, into: actor) }
        inventory_changed(actor)
        Log.audit("GEAR salvage #{name} by #{by}") if by
        @stats[:salvaged] += 1
        events.publish(:item_salvaged, actor: actor, name: name, items: made)
        made
      end
    end
  end
end
