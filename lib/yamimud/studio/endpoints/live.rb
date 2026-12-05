# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      WB = Commands::Builtin::WorldBuilding unless const_defined?(:WB, false)
      # The running world: NPC inspection, the economy (shops, stock,
      # money, resource nodes, recent trades) and the environment
      # (calendars, weather, conditions, simulation, world events).
      # Changes here are live actions on running state, like their
      # commands (restock, condition, weather, fire an event), with the
      # same permissions.
      module Live
        ROUTES = [
          ["GET", "/api/npcs", :npcs], ["GET", "/api/npc", :npc_info], ["POST", "/api/npc/think", :npc_think, true],
          ["GET", "/api/economy", :economy], ["GET", "/api/economy/activity", :economy_activity],
          ["POST", "/api/economy/restock", :economy_restock, true], ["POST", "/api/resource/set", :resource_set, true],
          ["GET", "/api/environment", :environment], ["POST", "/api/environment/condition", :env_condition, true],
          ["POST", "/api/environment/weather", :env_weather, true], ["POST", "/api/environment/time", :env_time, true],
          ["POST", "/api/environment/event", :env_event, true]
        ].freeze

        def live_area!(ctx, key)
          area = world.areas[key] or raise NotFound, "no live area #{key}"
          raise PermissionDenied, "area #{key}" unless area_visible?(ctx, area)

          area
        end

        # -- NPCs ---------------------------------------------------------------------------

        def npcs(ctx, p)
          area = live_area!(ctx, key!(p))
          q = p["q"].to_s.downcase
          brain = @engine.brain
          list = []
          area.rooms.each_value do |r|
            r.contents.each do |e|
              next unless e.is_a?(Mobile)
              next if p["minds"] && !brain&.mind?(e)
              next unless q.empty? || e.name.downcase.include?(q) || e.proto_id.to_s.include?(q)

              list << { "id" => e.id, "name" => e.name, "proto" => e.proto_id, "room" => r.id,
                        "mind" => brain&.mind?(e) ? true : false, "activity" => brain&.mind(e)&.activity }
            end
          end
          page(p, list)
        end

        def npc!(ctx, p)
          npc = world.find(str(p, "id")) or raise NotFound, "no NPC #{p['id']}"
          raise NotFound, "no NPC #{p['id']}" unless npc.is_a?(Mobile)

          area = npc.room&.area
          raise PermissionDenied, "that NPC's area" unless area && area_visible?(ctx, area)

          npc
        end

        def npc_info(ctx, p)
          npc = npc!(ctx, p)
          brain = @engine.brain
          mind = brain&.mind(npc)
          out = { "id" => npc.id, "name" => npc.name, "proto" => npc.proto_id, "room" => npc.room&.id,
                  "flags" => npc.flags.to_a, "wallet" => npc.wallet, "inventory" => npc.items.map { |i| { "id" => i.id, "name" => i.name, "proto" => i.proto_id } },
                  "routine_state" => npc["routine_state"], "mind" => !mind.nil? }
          return out unless mind

          out.merge("explain" => brain.explain(npc), "memory" => mind.recall.sort_by { |m| -m["t"].to_f },
                    "relations" => mind.state["rel"], "knowledge" => mind.state["know"],
                    "traits" => (AI::BUILTIN_TRAITS | mind.spec.fetch("traits", {}).keys).to_h { |t| [t, mind.trait(t).round(2)] },
                    "spec" => mind.spec)
        end

        def npc_think(ctx, p)
          npc = npc!(ctx, p)
          @engine.brain&.poke(npc, 0)
          { "queued" => npc.id }
        end

        # -- economy -------------------------------------------------------------------------

        # Shops the builder may manage: records in visible areas, zones
        # they own, and (admins) global ones.
        def managed_shops(ctx)
          gp = @engine.gameplay or raise ValidationError, "gameplay is off (world.gameplay)"
          gp.index.all("shop").select { |s| shop_permitted?(ctx, s) }
        end

        def shop_permitted?(ctx, shop)
          return true if ctx.can?("admin")
          return false if shop.where == "global"

          if shop.where.start_with?("zone:")
            z = world.geography[shop.where.delete_prefix("zone:")]
            return z && world.can_build_zone?(ctx.account, z)
          end
          (a = world.areas[shop.where]) && world.can_build?(ctx.account, a)
        end

        def economy(ctx, p)
          gp = @engine.gameplay or raise ValidationError, "gameplay is off (world.gameplay)"
          eco = gp.economy
          shops = managed_shops(ctx).sort_by(&:key).map do |s|
            st = eco.tracked?(s) ? eco.state(s) : nil
            { "key" => s.key, "name" => s.name, "where" => s.where, "room" => s["room"], "keeper" => s["keeper"],
              "currency" => gp.commerce.currency(s), "limited" => eco.limited?(s), "own_money" => eco.own_money?(s),
              "wallet" => st&.dig("wallet"), "spent" => st&.dig("spent"), "budget" => s["budget"],
              "restock_every" => s["restock_every"], "restocked" => st&.dig("restocked"), "dynamic" => s["dynamic"] ? true : false,
              "items" => Array(s["sells"]).map do |ref|
                pr = world.prototype(ref)
                { "proto" => ref, "name" => pr&.name, "value" => pr&.[]("value"), "stock" => eco.stock(s, ref),
                  "max" => eco.limited?(s) ? eco.max_stock(s, ref) : nil,
                  "supply" => eco.supply_factor(s, ref).round(2) }
              end }
          end
          shops.each do |row|
            shop = gp.index.get("shop", row["key"])
            row["items"].each do |it|
              pr = world.prototype(it["proto"])
              # The price a customer with no faction standing pays.
              it["price"] = pr ? (pr["value"].to_i * (shop["markup"] || 1).to_f * eco.supply_factor(shop, pr.id)).ceil : nil
            end
          end
          currencies = ([gp.default_currency] + shops.map { |s| s["currency"] }).uniq
          nodes = resource_summary(ctx, p["area"]&.downcase)
          out = page(p, shops, default: 100)
          out.merge("currencies" => currencies, "resources" => nodes, "economy" => eco.stats)
        end

        def resource_summary(ctx, only)
          inter = @engine.interactions
          groups = Hash.new { |h, k| h[k] = { "nodes" => 0, "quantity" => 0, "max" => 0, "empty" => 0 } }
          scanned = 0
          inter.instance_variable_get(:@nodes).each do |yields, set|
            set.each_key do |node|
              area = node.room&.area or next
              next if only && area.key != only
              next unless area_visible?(ctx, area)

              scanned += 1
              break if scanned > 50_000

              g = groups["#{area.key}|#{yields}"]
              q = inter.quantity(node)
              g["nodes"] += 1
              g["quantity"] += q
              g["max"] += inter.res_spec(node)["max"]
              g["empty"] += 1 if q.zero?
            end
          end
          groups.map { |k, v| v.merge("area" => k.split("|").first, "yields" => k.split("|").last) }.first(500)
        end

        def economy_activity(ctx, p)
          visible = ->(e) { ctx.can?("admin") || e["area"].nil? || ((a = world.areas[e["area"]]) && area_visible?(ctx, a)) }
          list = @activity.select(&visible).last((p["limit"] || 100).to_i.clamp(1, 500)).reverse
          { "events" => list }
        end

        def economy_restock(ctx, p)
          gp = @engine.gameplay or raise ValidationError, "gameplay is off"
          shop = gp.index.get("shop", str(p, "shop")) or raise NotFound, "no shop #{p['shop']}"
          raise PermissionDenied, "shop #{shop.key}" unless shop_permitted?(ctx, shop)
          raise ValidationError, "#{shop.name} has unlimited stock and money" unless gp.economy.tracked?(shop)

          gp.economy.restock(shop)
          { "restocked" => shop.key, "state" => gp.economy.state(shop) }
        end

        def resource_set(ctx, p)
          node = world.find(str(p, "id")) or raise NotFound, "no object #{p['id']}"
          spec = node.is_a?(Item) && @engine.interactions.res_spec(node) or raise ValidationError, "not a resource node"
          area = node.room&.area
          raise PermissionDenied, "that area" unless area && area_visible?(ctx, area)

          q = Integer(p["quantity"].to_s).clamp(0, spec["max"])
          node["res"] = { "q" => q, "t" => Time.now.to_f.round(1) }
          @engine.interactions.schedule_regen(node, spec)
          { "id" => node.id, "quantity" => q }
        end

        # -- environment -----------------------------------------------------------------------

        def environment(ctx, p)
          env = @engine.environment
          cals = env.calendars.values.map do |c|
            clock = env.clock(c.id)
            { "id" => c.id, "time_scale" => c.time_scale, "time" => clock.time_string, "date" => clock.date_string,
              "season" => clock.season, "phase" => clock.phase }
          end
          weather = env.weather_regions.select { |s| scope_visible?(ctx, s) }.map { |s| env.weather_entry(s).merge("region" => s) }
          conditions = env.all_conditions.select { |s, _| scope_visible?(ctx, s) }.flat_map do |scope, h|
            h.map { |name, c| { "scope" => scope, "name" => name, "value" => c["value"], "until" => c["until"], "simulated" => !@engine.dynamics.type(name).nil? } }
          end
          events = @engine.world_events.entries.map do |e|
            { "id" => e.id, "scope" => e.scope, "schedule" => e.record["schedule"], "action" => e.record["action"],
              "enabled" => e.record["enabled"] != false, "fired" => @engine.world_events.fired[e.id] }
          end
          { "calendars" => cals, "weather" => weather.first(500), "conditions" => page(p, conditions, default: 200),
            "condition_types" => @engine.dynamics.types.to_h { |t| [t, @engine.dynamics.type(t)] }, "dynamics" => @engine.dynamics.stats,
            "events" => events.first(500), "regenerating" => @engine.interactions.regenerating,
            "weather_states" => Environment::SKY.keys }
        end

        def scope_visible?(ctx, scope)
          return true if ctx.can?("admin")

          kind, key = scope.to_s.split(":", 2)
          case kind
          when "room" then (r = world.room(key)) && area_visible?(ctx, r.area)
          when "area" then (a = world.areas[key]) && area_visible?(ctx, a)
          when "zone" then (z = world.geography[key]) && world.can_build_zone?(ctx.account, z)
          else false
          end
        end

        def env_condition(ctx, p)
          scope = str(p, "scope")
          raise PermissionDenied, scope unless scope_visible?(ctx, scope)

          name = str(p, "name").downcase
          env = @engine.environment
          if p["clear"]
            { "cleared" => env.clear_condition(scope, name) }
          else
            v = p["intensity"].nil? ? true : Float(p["intensity"].to_s).clamp(1, 100).round(1)
            env.set_condition(scope, name, v, seconds: p["seconds"] && p["seconds"].to_f)
            { "scope" => scope, "name" => name, "value" => v }
          end
        end

        def env_weather(ctx, p)
          ctx.require!("admin")
          @engine.environment.set_weather(str(p, "region"), str(p, "state").downcase)
          { "region" => p["region"], "state" => p["state"] }
        end

        def env_time(ctx, p)
          ctx.require!("admin")
          @engine.environment.set_time(str(p, "calendar"), hour: p["hour"]&.to_i, day: p["day"]&.to_i, month: p["month"]&.to_i,
                                                           year: p["year"]&.to_i)
          { "calendar" => p["calendar"], "time" => @engine.environment.clock(p["calendar"]).time_string }
        end

        def env_event(ctx, p)
          ctx.require!("admin")
          @engine.world_events.fire(str(p, "id"))
          { "fired" => p["id"] }
        end
      end
    end
  end
end
