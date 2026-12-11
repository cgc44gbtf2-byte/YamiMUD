# frozen_string_literal: true

module YamiMUD
  module Studio
    module Endpoints
      # The Economy tab.
      #
      # Designer: currencies and denominations, banks, economic regions
      # (prices, exchange values, resources, demand, taxes), tax policies,
      # marketplaces, production facilities, warehouses, trade routes and
      # the economy policy, as global records edited through the geography
      # draft: drafts, revisions, publishing and rollback are the Drafts
      # tab's. Shops (merchants) are area records, edited with their area.
      #
      # Definitions are kept apart from money: balances, transactions,
      # escrow, listings, businesses, contracts and shipments live in the
      # ledger and the economy's own state, never in records. Publishing or
      # rolling back a draft changes what currencies, taxes or prices are,
      # never what anyone has, and can't duplicate anything.
      #
      # Preview: what a shop would charge and pay for an item (with taxes),
      # and how amounts read in a currency, under the live or the draft
      # definitions. Computed only: nothing is bought, spawned or saved.
      #
      # Live (admins, read-only): money supply, treasuries, escrow, open
      # listings, businesses, facilities, shipments and caravans.
      module Economy
        ROUTES = [
          ["GET", "/api/economy/defs", :economy_defs],
          ["POST", "/api/economy/preview", :economy_preview],
          ["GET", "/api/economy/live", :economy_live]
        ].freeze

        def economy_sys = @engine.economy

        def economy_defs(ctx, _p)
          ctx.require!("build")
          s = economy_sys
          out = { "can_edit" => ctx.can?("admin"), "live" => s.defs.to_h,
                  "record_types" => YamiMUD::Economy::RECORD_TYPES.transform_values { |f| f.transform_values(&:to_s) },
                  "kinds" => YamiMUD::Economy::KINDS.to_h { |k, v| [v[:record], { "kind" => k.to_s, "dsl" => v[:dsl]&.to_s }] },
                  "shops" => (@engine.gameplay&.index&.all("shop") || []).first(500).map do |sh|
                    { "key" => sh.key, "name" => sh.name, "room" => sh["room"], "keeper" => sh["keeper"], "currency" => sh["currency"],
                      "sells" => Array(sh["sells"]).size, "pricing" => sh["pricing"] || "fixed", "instances" => sh["instances"] == true,
                      "consignment" => sh["consignment"], "orders" => sh["orders"] == true }
                  end }
          if (draft = ws.geo_draft)
            reg = YamiMUD::Economy::Registry.build(s.flat_ops, draft.geo.records, hooks: s.merged_hooks)
            out["draft"] = reg.to_h.merge("new_problems" => s.check_records(draft.geo.records))
          end
          out
        end

        def economy_preview(ctx, p)
          ctx.require!("build")
          s = economy_sys
          reg = p["draft"] && ws.geo_draft ? YamiMUD::Economy::Registry.build(s.flat_ops, ws.geo_draft.geo.records, hooks: s.merged_hooks) : s.defs
          s.with_defs(reg) do
            out = {}
            if (cur = p["currency"].to_s).length.positive?
              c = s.currency(cur)
              amounts = Array(p["amounts"]).first(20).map(&:to_i).map { |n| n.clamp(0, YamiMUD::Economy::MAX_AMOUNT) }
              out["currency"] = c.to_h.merge("formatted" => amounts.to_h { |n| [n, c.format(n)] },
                                             "parsed" => (p["text"] ? c.parse(p["text"].to_s[0, 80]) : nil))
            end
            if (key = p["shop"].to_s).length.positive?
              shop = @engine.gameplay&.index&.get("shop", key) or raise NotFound, "no shop #{key}"
              proto = world.prototype(str(p, "prototype")) or raise NotFound, "no prototype #{p['prototype']}"
              room = p["room"] ? world.room(p["room"].to_s) : @engine.gameplay.commerce.home_room(shop)
              qty = int(p, "qty", 0).clamp(1, 100)
              buy = s.quote(shop, room, nil, proto: proto, side: :buy, qty: qty)
              unit_sell = s.unit_price(shop, room, nil, proto: proto, side: :sell).first
              sell = s.quote(shop, room, nil, proto: proto, side: :sell, qty: qty, unit: unit_sell)
              region = s.defs.region_of(room)
              show = ->(q) { { "unit" => q.unit, "subtotal" => q.subtotal, "total" => q.total, "text" => s.fmt(q.cur, q.total), "notes" => q.notes, "taxes" => q.taxes.map(&:to_h) } }
              out["quote"] = { "shop" => shop.name, "region" => region&.id, "currency" => buy.cur, "buy" => show.(buy), "sell" => show.(sell),
                               "region_factor" => s.region_factor(region, proto).to_f, "dynamic_factor" => s.dynamic_factor(shop, proto.id, region).to_f }
            end
            out
          end
        end

        def economy_live(ctx, _p)
          ctx.require!("admin")
          s = economy_sys
          led = s.ledger
          supply = led.currencies_in_use.to_h { |c| [c, led.supply(c).merge("text" => s.fmt(c, led.supply(c)["circulating"]))] }
          { "supply" => supply,
            "treasuries" => led.accounts.values.select { |a| a["kind"] == "treasury" }.map { |a| { "id" => a["id"], "balances" => a["bal"].to_h { |c, n| [c, s.fmt(c, n)] } } },
            "counts" => { "accounts" => led.accounts.size, "escrow_items" => s.vault.records.size, "listings" => s.markets.listings.size,
                          "businesses" => s.businesses.all.size, "contracts" => s.contracts.all_h.values.count { |c| %w[open active].include?(c["state"]) },
                          "shipments" => s.logistics.shipments.values.count { |x| %w[posted accepted transit].include?(x["state"]) },
                          "trades" => s.trades.size, "price_entries" => s.prices.entries.size },
            "listings" => s.markets.listings.values.first(200).map { |l| l.slice("id", "market", "kind", "name", "qty", "price", "bid", "cur", "seller_name", "ends") },
            "businesses" => s.businesses.all.first(200).map { |b| { "id" => b["id"], "name" => b["name"], "kind" => b["kind"], "room" => b["room"],
                                                                    "owners" => b["owners"].map { |id, sh| "#{b['names'][id]} #{sh}%" },
                                                                    "balance" => led.balances(s.businesses.account(b)).map { |c, n| s.fmt(c, n) }.join(", ") } },
            "facilities" => s.production.all.map { |f| s.production.status(f) },
            "shipments" => s.logistics.shipments.values.last(200).map { |x| s.logistics.status(x) },
            "problems" => (led.audit + s.coin_audit + s.orphaned_holds).first(100) }
        end
      end
    end
  end
end
