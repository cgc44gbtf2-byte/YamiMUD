# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Equipment tab: definitions (global records in the geography
      # draft: categories, slots, layouts, damage types, materials, quality,
      # rarity, conditions, encumbrance, weapon classes, sets, disciplines,
      # recipes, stations, enhancements, attachments, components, affixes,
      # loot tables, policy), previews that never change the world (item
      # properties, set bonuses, crafting requirements and odds,
      # enhancement levels, loot probabilities), and a live inventory and
      # equipment inspector whose changes are audited transactions.
      module Gear
        ROUTES = [
          ["GET", "/api/gear/defs", :gear_defs], ["POST", "/api/gear/preview/item", :gear_preview_item],
          ["POST", "/api/gear/preview/set", :gear_preview_set], ["POST", "/api/gear/preview/recipe", :gear_preview_recipe],
          ["POST", "/api/gear/preview/loot", :gear_preview_loot], ["POST", "/api/gear/preview/enhancement", :gear_preview_enhancement],
          ["GET", "/api/gear/entity", :gear_entity], ["POST", "/api/gear/entity", :gear_change, true]
        ].freeze

        def gear = @engine.gear

        def gear_registry(p)
          draft = ws.geo_draft
          p["draft"] && draft ? YamiMUD::Gear::Registry.build(gear.flat_ops, draft.geo.records) : gear.defs
        end

        def gear_defs(ctx, _p)
          out = { "enabled" => gear.enabled?, "pack_enabled" => gear.pack_enabled?, "can_edit" => ctx.can?("admin"),
                  "live" => gear.defs.to_h,
                  "record_types" => YamiMUD::Gear::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "kinds" => YamiMUD::Gear::KINDS.to_h { |k, v| [v[:record], { "kind" => k.to_s, "dsl" => v[:dsl]&.to_s }] } }
          if (draft = ws.geo_draft)
            reg = YamiMUD::Gear::Registry.build(gear.flat_ops, draft.geo.records)
            out["draft"] = reg.to_h.merge("new_problems" => gear.check_records(draft.geo.records))
          end
          out
        end

        # A stand-in item (never registered) made from a prototype and
        # options, through the same view builder the game uses.
        def gear_preview_item(_ctx, p)
          proto = world.prototype(str(p, "proto")) or raise NotFound, "no prototype #{p['proto']}"
          raise ValidationError, "#{proto.id} is not an item" unless proto.kind == "item"

          o = {}
          %w[material quality rarity].each { |k| o[k] = p[k] if p[k] && p[k] != "" }
          g = {}
          g["o"] = YamiMUD::Gear.check_item!(o, "preview") unless o.empty?
          g["dur"] = YamiMUD::Gear.number(p["durability"], "durability") if p["durability"]
          g["enh"] = p["enhancements"].to_h { |k, v| [k.to_s, v.to_i] } if p["enhancements"].is_a?(Hash)
          g["aff"] = Array(p["affixes"]).map(&:to_s) if p["affixes"]
          item = Item.new(id: "i-preview", name: proto.name, proto_id: proto.id)
          item.gear = g.empty? ? nil : g
          b = YamiMUD::Gear::ViewBuilder.new(gear, gear_registry(p))
          v = b.build(item, proto.data)
          base = b.build(Item.new(id: "i-preview-base", name: proto.name, proto_id: proto.id), proto.data)
          { "view" => v.to_h, "base" => base.to_h,
            "contributions" => { "materials" => v.materials, "material" => v.material, "quality" => v.quality&.to_h,
                                 "rarity" => v.rarity&.to_h, "condition" => v.condition&.to_h, "power" => v.power, "factor" => v.factor } }
        end

        # Which bonuses a set gives at each piece count (or for a list of
        # prototypes worn together).
        def gear_preview_set(_ctx, p)
          reg = gear_registry(p)
          s = reg.set(str(p, "set")) or raise NotFound, "no item set #{p['set']}"
          max = s["max"] || s["pieces"].size
          counts = if p["protos"].is_a?(Array)
                     have = p["protos"].map(&:to_s)
                     n = s["pieces"].count { |pc| !(pc["protos"] & have).empty? }
                     [n]
                   else
                     (1..max).to_a
                   end
          { "set" => s.to_h, "rows" => counts.map do |n|
            th = s["bonuses"].keys.map(&:to_i).select { |c| c <= n }
            th = [th.max].compact if s["mode"] == "replace"
            active = n >= (s["min"] || 1)
            { "pieces" => n, "active" => active, "thresholds" => active ? th : [],
              "mods" => active ? th.flat_map { |c| Array(s["bonuses"][c.to_s]["mods"]) } : [],
              "unlocks" => active ? th.flat_map { |c| Array(s["bonuses"][c.to_s]["unlocks"]) } : [] }
          end }
        end

        # Requirements (for an entity, if given) and outcome odds.
        def gear_preview_recipe(ctx, p)
          r = gear.defs.recipe(str(p, "recipe")) or raise NotFound, "no recipe #{p['recipe']}"
          out = { "recipe" => r.to_h, "inputs" => Array(r["inputs"]).map { |i| gear.input_label(i) } }
          if p["entity"].to_s != ""
            e, = rpg_target!(ctx, { "id" => p["entity"] })
            raise ValidationError, "the entity must be in the game" unless e
            pl = gear.plan(e, r)
            out["plan"] = { "problems" => pl.problems, "station" => pl.station&.name, "missing" => pl.missing,
                            "tools" => pl.tools.transform_values { |t| t&.name } }
            out["odds"] = gear.outcome_odds(e, r, samples: (p["samples"] || 1000).to_i.clamp(10, 20_000), seed: (p["seed"] || 1).to_i)
          else
            stand = Character.new(id: "c-preview", name: "Preview", account_name: "preview")
            out["odds"] = gear.outcome_odds(stand, r, samples: (p["samples"] || 1000).to_i.clamp(10, 20_000), seed: (p["seed"] || 1).to_i)
            out["odds_note"] = "for someone with no materials, tools or station bonuses"
          end
          out["thresholds"] = gear.defs.policy["outcomes"]
          out
        end

        def gear_preview_loot(_ctx, p)
          t = str(p, "table")
          raise NotFound, "no loot table #{t}" unless gear.defs.loot(t)

          gear.loot_odds(t, samples: (p["samples"] || 2000).to_i.clamp(10, 50_000), seed: (p["seed"] || 1).to_i)
        end

        def gear_preview_enhancement(_ctx, p)
          e = gear_registry(p).enhancement(str(p, "enhancement")) or raise NotFound, "no enhancement #{p['enhancement']}"
          max = e["max_level"] || 1
          { "enhancement" => e.to_h, "levels" => (1..max).map do |l|
            { "level" => l, "chance" => ((e["chance"] || 1.0) + (e["chance_step"] || 0.0) * (l - 1)).clamp(0, 1).round(3),
              "mods" => Array(e["levels"]).first(l).flat_map { |x| Array(x["mods"]) } }
          end }
        end

        def gear_entity(ctx, p)
          raise ValidationError, "the equipment system is not enabled" unless gear.enabled?

          e, offline = rpg_target!(ctx, p)
          raise ValidationError, "#{offline} is not in the game (equipment of players who are away is not edited here)" if offline

          gear_view_of(e)
        end

        def gear_view_of(e)
          st = gear.refresh(e) || gear.state(e)
          worn = gear.worn_items(e)
          { "id" => e.is_a?(Character) ? e.name : e.id, "name" => e.name, "kind" => e.kind,
            "layout" => gear.slot_keys(e).map { |k, s| { "key" => k, "slot" => s, "name" => gear.slot_name(k),
                                                          "items" => worn.select { |_, ks| ks.include?(k) }.keys.map(&:id) } },
            "items" => e.items.map do |i|
              v = gear.gear?(i) ? gear.view(i) : nil
              { "id" => i.id, "name" => i.name, "proto" => i.proto_id, "qty" => YamiMUD::Gear::ItemData.qty(i),
                "worn" => worn[i], "active" => st.active.include?(i), "inactive" => st.inactive[i],
                "reserved" => YamiMUD::Gear::ItemData.reserved(i), "bound" => YamiMUD::Gear::ItemData.bound(i),
                "view" => v&.to_h&.slice("category", "quality", "rarity", "condition", "durability", "max_durability", "weight",
                                         "value", "mods", "materials", "enhancements", "socketed", "sets", "functional") }
            end,
            "sets" => st.sets, "unlocks" => st.unlocks, "encumbrance" => gear.encumbrance(e), "jobs" => gear.jobs_of(e),
            "known" => Array(e.craft_data["known"]),
            "modifiers" => (rpg.block(e)&.modifiers || []).select { |m| m.category == "equipment" }.map { |m| m.describe(rpg.now) } }
        end

        # {"id": "n-1", "changes": [{"op": "give", "proto": "armory:sword", "qty": 1}, {"op": "equip", "item": "i-..."}]}
        # ops: give destroy equip unequip durability repair bind unbind learn forget cancel loot
        def gear_change(ctx, p)
          raise ValidationError, "the equipment system is not enabled" unless gear.enabled?

          e, offline = rpg_target!(ctx, p)
          raise ValidationError, "#{offline} is not in the game" if offline

          changes = p["changes"]
          raise BadRequest, "changes must be a non-empty list" unless changes.is_a?(Array) && !changes.empty?
          raise ValidationError, "at most 20 changes at once" if changes.size > 20

          by = "#{ctx.account.name} (studio)"
          # Checked first (all of them), then applied: one refusal changes nothing.
          plan = changes.each_with_index.map { |c, i| gear_check(e, c, i) }
          plan.each { |c, item| gear_apply(e, c, item, by) }
          gear_view_of(e)
        end

        def gear_check(e, c, i)
          raise BadRequest, "change #{i + 1} must be an object" unless c.is_a?(Hash)

          item = nil
          if %w[destroy equip unequip durability repair bind unbind].include?(c["op"])
            item = e.items.find { |x| x.id == c["item"].to_s } or raise ValidationError, "change #{i + 1}: #{e.name} has no item #{c['item']}"
          end
          case c["op"]
          when "give"
            pr = world.prototype(c["proto"].to_s)
            raise ValidationError, "change #{i + 1}: no item prototype #{c['proto']}" unless pr&.kind == "item"
          when "destroy"
            raise ValidationError, "change #{i + 1}: #{item.name} cannot be destroyed" if gear.gear?(item) && gear.view(item).no_destroy
          when "durability"
            raise ValidationError, "change #{i + 1}: #{item.name} has no durability" unless gear.view(item).max_durability

            YamiMUD::Gear.number(c["value"], "durability")
          when "learn", "forget" then gear.defs.recipe(c["recipe"].to_s) or raise ValidationError, "change #{i + 1}: no recipe #{c['recipe']}"
          when "loot" then gear.defs.loot(c["table"].to_s) or raise ValidationError, "change #{i + 1}: no loot table #{c['table']}"
          when "cancel" then gear.find_job(e, c["job"].to_s) or raise ValidationError, "change #{i + 1}: no job #{c['job']}"
          when "equip"
            raise ValidationError, "change #{i + 1}: #{item.name} is already worn" if YamiMUD::Gear::ItemData.worn?(item)

            gear.find_slots(e, item, gear.view(item), c["at"])
          when "unequip", "repair", "bind", "unbind" then nil
          else raise BadRequest, "change #{i + 1}: unknown op #{c['op'].inspect}"
          end
          [c, item]
        end

        def gear_apply(e, c, item, by)
          case c["op"]
          when "give"
            qty = c["qty"].to_i.clamp(1, 1000)
            stack = world.prototype(c["proto"])["gear"].is_a?(Hash) && world.prototype(c["proto"])["gear"]["stackable"]
            made = (stack ? 1 : qty).times.map { world.spawn(c["proto"], into: e, spawned_by: "studio:#{by}") }
            gear.change_item(made.first) { |g| g["n"] = qty } if stack && qty > 1
            made.each { |m| YamiMUD::Gear::ItemData.note(m, "created", by) }
            Log.audit("GEAR give #{c['proto']} x#{qty} to #{e.name} by #{by}")
          when "destroy"
            Log.audit("GEAR destroy #{item.id} (#{item.name}) of #{e.name} by #{by}")
            world.destroy(item)
          when "equip" then gear.equip(e, item, at: c["at"], force: c["force"] == true, by: by)
          when "unequip" then gear.unequip(e, item, by: by)
          when "durability"
            v = gear.view(item)
            val = YamiMUD::Gear.number(c["value"], "durability").clamp(0, v.max_durability)
            gear.change_item(item, history: ["durability set", "#{val} by #{by}"]) { |g| g["dur"] = val }
            Log.audit("GEAR durability #{item.id}=#{val} by #{by}")
          when "repair"
            gear.change_item(item, history: ["repaired", "by #{by}"]) { |g| g.delete("dur") }
            Log.audit("GEAR repair #{item.id} by #{by}")
          when "bind" then gear.rebind(item, mode: c["mode"], to: c["to"], by: by)
          when "unbind" then gear.rebind(item, by: by)
          when "learn" then gear.learn(e, c["recipe"], by: by)
          when "forget" then gear.forget(e, c["recipe"])
          when "cancel" then gear.cancel_job(e, c["job"], reason: "cancelled in the studio", by: by)
          when "loot"
            gear.generate_loot(c["table"], into: e, seed: c["seed"]&.to_i, source: "studio")
            Log.audit("GEAR loot #{c['table']} into #{e.name} by #{by}")
          end
        end
      end
    end
  end
end
