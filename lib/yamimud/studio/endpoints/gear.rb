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
          ["POST", "/api/gear/preview/advancement", :gear_preview_advancement], ["POST", "/api/gear/preview/resonance", :gear_preview_resonance],
          ["POST", "/api/gear/preview/ranks", :gear_preview_ranks], ["POST", "/api/gear/preview/ascension", :gear_preview_ascension],
          ["GET", "/api/gear/entity", :gear_entity], ["POST", "/api/gear/entity", :gear_change, true]
        ].freeze

        def gear = @engine.gear

        def gear_registry(p)
          draft = ws.geo_draft
          p["draft"] && draft ? YamiMUD::Gear::Registry.build(gear.flat_ops, draft.geo.records, hooks: gear.merged_hooks) : gear.defs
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
          nouns = ((v.weapon || {})["profiles"] || {}).to_h { |n, pr| [n, YamiMUD::Gear.profile_noun(n, pr)] }
          { "view" => v.to_h, "base" => base.to_h, "strike_nouns" => nouns,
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
                     have = Array(p["protos"]).map(&:to_s)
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
            out["odds"] = gear.outcome_odds(e, r, samples: int(p, "samples", 1000).clamp(10, 20_000), seed: int(p, "seed", 1))
          else
            stand = Character.new(id: "c-preview", name: "Preview", account_name: "preview")
            out["odds"] = gear.outcome_odds(stand, r, samples: int(p, "samples", 1000).clamp(10, 20_000), seed: int(p, "seed", 1))
            out["odds_note"] = "for someone with no materials, tools or station bonuses"
          end
          out["thresholds"] = gear.defs.policy["outcomes"]
          out
        end

        def gear_preview_loot(_ctx, p)
          t = str(p, "table")
          raise NotFound, "no loot table #{t}" unless gear.defs.loot(t)

          gear.loot_odds(t, samples: int(p, "samples", 2000).clamp(10, 50_000), seed: int(p, "seed", 1))
        end

        def gear_preview_enhancement(_ctx, p)
          e = gear_registry(p).enhancement(str(p, "enhancement")) or raise NotFound, "no enhancement #{p['enhancement']}"
          max = e["max_level"] || 1
          { "enhancement" => e.to_h, "levels" => (1..max).map do |l|
            { "level" => l, "chance" => ((e["chance"] || 1.0) + (e["chance_step"] || 0.0) * (l - 1)).clamp(0, 1).round(3),
              "mods" => Array(e["levels"]).first(l).flat_map { |x| Array(x["mods"]) } }
          end }
        end

        # Equipment advancement (docs/ADVANCEMENT.md): an item from a
        # prototype taken from one level of a track to another, with what
        # every level costs (materials, money, resources, chance, failure,
        # services) and the item before and after. Throwaway items only,
        # never in the world; draft definitions when asked.
        def gear_preview_advancement(_ctx, p)
          reg = gear_registry(p)
          t = reg.enhancement(str(p, "track")) or raise NotFound, "no enhancement #{p['track']}"
          proto = preview_proto(p)
          gear.with_defs(reg) do
            max = gear.track_max(t)
            from = int(p, "from", 0).clamp(0, max)
            to = (p["to"] || (from + 1)).to_i.clamp(from, max)
            raise ValidationError, "at most 100 levels at a time" if to - from > 100

            item = preview_item(proto, p, { t.id => from })
            ok, why = gear.eligible?(item, t)
            rows = (from + 1..to).map do |l|
              YamiMUD::Gear::ItemData.change(item) { |g| l > 1 ? (g["enh"] ||= {})[t.id] = l - 1 : g["enh"]&.delete(t.id) }
              q = gear.advancement_quote(nil, item, t)
              { "level" => l, "tier" => q["tier"]&.[]("name"), "chance" => q["chance"], "on_failure" => q["on_failure"],
                "materials" => q["materials"].map { |m| gear.input_label(m) }, "money" => q["money"], "resources" => q["resources"],
                "service" => gear.needs_service?(t, l) ? (Array(t["services"]) | Array(gear.tier_for(t, l)&.[]("services"))) : [] }
            end
            before = preview_item(proto, p, { t.id => from })
            after = preview_item(proto, p, { t.id => to })
            totals = { "money" => Hash.new(0), "resources" => Hash.new(0.0) }
            rows.each do |r|
              r["money"].each { |c, n| totals["money"][c] += n }
              r["resources"].each { |c, n| totals["resources"][c] += n }
            end
            { "track" => t.to_h, "max" => max, "from" => from, "to" => to, "eligible" => ok, "why" => why,
              "tiers" => gear.track_tiers(t).map { |x| x.slice("index", "name", "description", "min", "max", "scale", "services") },
              "levels" => rows, "totals" => totals,
              "before" => gear.preview_attrs(gear.view(before)), "after" => gear.preview_attrs(gear.view(after)) }
          end
        end

        # Resonance for a set of items worn together: {"items": [{"proto",
        # "levels": {"refinement": 5}, "slots": ["primary_hand"], "quality"}]}.
        # Points per category, each item's share and weight, thresholds
        # reached and what they give. Requirements on the wearer are listed,
        # not checked (there is no wearer).
        def gear_preview_resonance(_ctx, p)
          reg = gear_registry(p)
          list = Array(p["items"])
          raise ValidationError, "at most 24 items" if list.size > 24

          gear.with_defs(reg) do
            built = list.map do |h|
              raise ValidationError, "each item needs a proto" unless h.is_a?(Hash) && h["proto"]

              proto = preview_proto(h)
              item = preview_item(proto, h, (h["levels"] || {}).to_h { |k, v| [k.to_s, v.to_i.clamp(0, 1000)] })
              v = gear.view(item)
              keys = h["slots"].is_a?(Array) && !h["slots"].empty? ? h["slots"].map(&:to_s) : Array(v.slots.first)
              [item, v, keys]
            end
            reg.all(:resonance).values.map do |c|
              contrib = built.filter_map do |item, v, keys|
                next unless v.functional
                next if c["applies"] && (c["applies"] & v.categories).empty?

                pts = gear.item_points(c, item, v, nil)
                pts.positive? ? { "proto" => item.proto_id, "name" => item.name, "points" => pts.round(4), "weight" => gear.slot_weight(c, keys), "slots" => keys } : nil
              end
              total = contrib.sum { |x| x["points"] * x["weight"] }
              total = [total, c["max_points"].to_f].min if c["max_points"]
              enough = contrib.size >= (c["min_items"] || 1)
              reached = enough ? c["thresholds"].keys.select { |k| k.to_f <= total + 1e-9 } : []
              reached = [reached.max_by(&:to_f)].compact if c["mode"] == "replace"
              steps = enough && c["progressive"] ? (total / c["progressive"]["every"].to_f).floor : 0
              steps = [steps, c["progressive"]["max_steps"].to_i].min if c["progressive"]&.[]("max_steps")
              { "category" => c.to_h, "points" => total.round(4), "items" => contrib, "enough" => enough,
                "thresholds" => reached, "next" => c["thresholds"].keys.find { |k| k.to_f > total },
                "bonuses" => reached.map { |k| c["thresholds"][k].merge("points" => k) }, "steps" => steps,
                "requires" => c["requires"] }
            end
          end.then { |cats| { "categories" => cats } }
        end

        # (1.0.0) Equipment ranks for items worn together ({"items": [...]}, as
        # for resonance), or for a live character or NPC ({"id": ...}), with
        # the live or draft definitions: each track's score, every item's
        # share (armor) or own score and rank (weapons), the rank reached,
        # the next and the appearance effects it would show. Nothing changes.
        def gear_preview_ranks(ctx, p)
          reg = gear_registry(p)
          gear.with_defs(reg) do
            if p["id"].to_s.strip != ""
              e, offline = rpg_target!(ctx, p)
              raise ValidationError, "#{offline} is not in the game" if offline

              st = gear.state(e)
              info, = gear.compute_ranks(e, st.active || [])
              who = { "name" => e.name, "kinds" => gear.holder_kinds(e) }
            else
              list = Array(p["items"])
              raise ValidationError, "at most 24 items" if list.size > 24

              built = list.map do |h|
                raise ValidationError, "each item needs a proto" unless h.is_a?(Hash) && h["proto"]

                proto = preview_proto(h)
                item = preview_item(proto, h, (h["levels"] || {}).to_h { |k, v| [k.to_s, v.to_i.clamp(0, 1000)] })
                v = gear.view(item)
                keys = h["slots"].is_a?(Array) && !h["slots"].empty? ? h["slots"].map(&:to_s) : Array(v.slots.first)
                [item, v, keys]
              end
              # (the game's own summary, so the Studio's numbers are the game's)
              info = reg.all(:rank).values.to_h do |t|
                contrib = built.filter_map do |item, v, keys|
                  next unless gear.rank_item?(t, v)

                  [item, gear.item_rank_score(t, item, v), gear.slot_weight(t, keys), keys]
                end
                sum = gear.rank_summary(t, contrib.map { |x| x.first(3) })
                sum["items"].each_with_index do |x, n|
                  x.merge!("proto" => contrib[n][0].proto_id, "slots" => contrib[n][3])
                  x["rank"] = gear.rank_for(t, x["score"])&.[]("id") if t["measures"] == "weapon"
                end
                [t.id, sum]
              end
              who = nil
            end
            { "who" => who, "enabled" => gear.ranks_on?, "precision" => gear.rank_precision, "tracks" => reg.all(:rank).values.map do |t|
              i = info[t.id] || { "score" => 0.0, "rank" => nil, "items" => [] }
              r = gear.rank_def(t, i["rank"])
              nxt = t["ranks"].find { |x| x["min"] > i["score"].to_f }
              { "track" => t.to_h, "score" => i["score"], "rank" => i["rank"], "rank_name" => r ? gear.rank_name(t, r["id"]) : "Unranked",
                "next" => nxt&.[]("id"), "next_at" => nxt&.[]("min"), "effects" => Array(r&.[]("effects")), "look" => r&.[]("look"),
                "bonuses" => gear.policy("rank_bonuses") ? Array(r&.[]("mods")) : [],
                "items" => Array(i["items"]).map { |x| x.merge("rank" => x["rank"] || Array(i["weapons"]).find { |w| w["item"] == x["item"] }&.[]("rank")) } }
            end }
          end
        end

        # (1.0.0) Equipment ascension (docs/ASCENSION.md): an item from a
        # prototype taken from one ascension tier to another: every tier's
        # costs (each level's quote), requirements, capacities and bonuses;
        # the item before and after (with specializations, if given); which
        # specializations would suit it; and what reverting would give back
        # under the track's reversion policy. Throwaway items only; draft
        # definitions when asked.
        def gear_preview_ascension(_ctx, p)
          reg = gear_registry(p)
          t = reg.enhancement(str(p, "track")) or raise NotFound, "no enhancement #{p['track']}"
          raise ValidationError, "#{t.id} is not an ascension track" unless YamiMUD::Gear.ascension_track?(t)

          proto = preview_proto(p)
          gear.with_defs(reg) do
            tiers = gear.ascension_tiers(t)
            from = int(p, "from", 0).clamp(0, tiers.size)
            to = (p["to"] || (from + 1)).to_i.clamp(from, tiers.size)
            level_of = ->(i) { i.zero? ? 0 : [tiers[i - 1]["level"], gear.track_max(t)].min }
            item = preview_item(proto, p.except("specializations"), { t.id => level_of.(from) })
            ok, why = gear.eligible?(item, t)
            money = Hash.new(0)
            res = Hash.new(0.0)
            rows = (from + 1..to).map do |i|
              tier = tiers[i - 1]
              first = level_of.(i - 1) + 1
              last = i == tiers.size ? gear.track_max(t) : [level_of.(i + 1) - 1, first].max
              last = first unless gear.tiered_track?(t)
              mats = []
              m = Hash.new(0)
              r = Hash.new(0.0)
              chance = 1.0
              (first..last).each do |l|
                YamiMUD::Gear::ItemData.change(item) { |g| l > 1 ? (g["enh"] ||= {})[t.id] = l - 1 : g["enh"]&.delete(t.id) }
                q = gear.advancement_quote(nil, item, t)
                mats.concat(q["materials"].map { |x| gear.input_label(x) })
                q["money"].each { |c, n| m[c] += n }
                q["resources"].each { |c, n| r[c] += n }
                chance = q["chance"] if l == first
              end
              m.each { |c, n| money[c] += n }
              r.each { |c, n| res[c] += n }
              { "tier" => i, "name" => tier["name"], "description" => tier["description"], "levels" => [first, last], "chance" => chance,
                "materials" => mats, "money" => m, "resources" => r.transform_values { |x| x.round(4) }, "requires" => tier["requires"],
                "item" => tier["item"], "irreversible" => tier["irreversible"] == true, "capacity" => tier["capacity"] || {},
                "bonuses" => tier.slice(*YamiMUD::Gear::Ascension::BONUS_KEYS).except("capacity").merge(
                  "variants" => Array(tier["variants"]).size
                ).reject { |_, v| v.nil? || v == 0 || (v.respond_to?(:empty?) && v.empty?) } }
            end
            before = preview_item(proto, p, { t.id => level_of.(from) })
            after = preview_item(proto, p, { t.id => level_of.(to) })
            bv = gear.view(before)
            av = gear.view(after)
            specs = reg.all(:specialization).values.map do |s|
              sok, swhy = gear.specialization_compatible?(after, s)
              { "id" => s.id, "name" => s.name, "suits" => sok, "why" => swhy, "group" => s["group"], "min_tier" => s["min_tier"] || 1 }
            end
            pol = gear.reversion_policy(t)
            share = ->(k) { (pol[k] || 0).to_f }
            { "track" => t.to_h, "eligible" => ok, "why" => why, "from" => from, "to" => to,
              "tiers" => tiers.map { |x| x.slice("index", "name", "description", "level", "irreversible") }.unshift({ "index" => 0, "name" => gear.unascended_name(t) }),
              "rows" => rows, "totals" => { "money" => money, "resources" => res.transform_values { |x| x.round(4) } },
              "before" => gear.preview_attrs(bv).merge("ascension" => bv.ascension&.slice("capacity", "used", "dormant", "specs"), "unlocks" => bv.unlocks, "looks" => bv.looks, "sockets" => bv.sockets),
              "after" => gear.preview_attrs(av).merge("ascension" => av.ascension&.slice("capacity", "used", "dormant", "specs"), "unlocks" => av.unlocks, "looks" => av.looks, "sockets" => av.sockets),
              "specializations" => specs,
              "reversion" => { "policy" => pol, "allowed" => pol["allowed"] == true,
                               "irreversible" => tiers.select { |x| x["irreversible"] }.map { |x| x["name"] },
                               "refund" => { "money" => money.transform_values { |n| (n * share.("money") + 1e-9).floor }.reject { |_, n| n <= 0 },
                                             "resources" => res.transform_values { |n| (n * share.("resources")).round(4) }.reject { |_, n| n <= 0 },
                                             "materials_share" => share.("materials") } } }
          end
        end

        def preview_proto(p)
          proto = world.prototype(str(p, "proto")) or raise NotFound, "no prototype #{p['proto']}"
          raise ValidationError, "#{proto.id} is not an item" unless proto.kind == "item"

          proto
        end

        def preview_item(proto, p, levels)
          o = {}
          %w[material quality rarity].each { |k| o[k] = p[k] if p[k] && p[k] != "" }
          g = {}
          g["o"] = YamiMUD::Gear.check_item!(o, "preview") unless o.empty?
          lv = levels.reject { |_, n| n.to_i <= 0 }
          g["enh"] = lv unless lv.empty?
          if p["specializations"].is_a?(Hash) # (1.0.0) {"brutality": 2}
            sp = p["specializations"].to_h { |k, v| [k.to_s, v.to_i.clamp(0, 100)] }.select { |_, v| v.positive? }
            g["spec"] = sp unless sp.empty?
          end
          item = Item.new(id: "i-preview-#{proto.id}", name: proto.name, proto_id: proto.id)
          item.gear = g.empty? ? nil : g
          item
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
                                         "value", "mods", "materials", "enhancements", "socketed", "sets", "functional",
                                         "ascension", "specializations") }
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
          # (an NPC's item bound to a player, or holding something of one: admins')
          unless ctx.can?("admin")
            plan.each do |_, item|
              c = item && YamiMUD::Ownership.stake(@engine, item) and raise PermissionDenied, "#{item.name}: #{c} (admins)"
            end
          end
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
