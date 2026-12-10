# frozen_string_literal: true

module YamiMUD
  module Economy
    # Production facilities (engine.economy.production): workshops, mills,
    # farms, mines, foundries, shipyards that make things on a schedule.
    #
    # There is no second crafting system: a facility's operator (an NPC
    # made from its "operator" prototype, standing in its room, or a
    # business's hired NPC at its premises) runs the Equipment System's
    # recipes as ordinary crafting jobs (materials reserved, stations,
    # durations, quality, outcomes), or builds a vehicle blueprint through
    # vehicle construction. The facility decides when, from what and where
    # the products go:
    #
    #   room, operator          where, and who works it
    #   recipes / blueprint     what it makes (recipes in turn, one run at a time)
    #   every, count, hours     a run every so many seconds, of count, within hours ("6-18")
    #   storage                 its stock room holds at most this many units (inputs and outputs)
    #   sources                 shops whose stock supplies missing inputs
    #   supplies                shops whose stock takes the outputs (up to their max_stock);
    #                           what doesn't fit stays in storage
    #   cost, payer             {amount:, currency:} per run, from "shop:<key>", "treasury:<id>"
    #                           (or the business): no money, no run
    #   requires                classless requirements the operator must meet
    #
    # Raw extraction and farming are recipes without inputs: they draw on
    # the region's "resources" ({item: units per hour}), so a mine runs
    # dry for a while when worked too hard. A player business adds
    # facilities of its own ('business facility'): its stockroom is the
    # storage, its account pays, its stock gets the products.
    #
    # Policies (economy_policy production:): tick, pay_costs,
    # respect_storage, respect_materials (pull from sources at all).
    # economy_formula(:production) changes how many a run makes (skills,
    # expertise: later milestones).
    class Production
      FILE = "economy/production.json"
      Facility = Struct.new(:id, :name, :room_id, :operator, :recipes, :blueprint, :every, :count, :hours, :storage,
                            :sources, :supplies, :cost, :payer, :requires, :business, keyword_init: true)

      attr_reader :state

      def initialize(system)
        @s = system
        @state = {}     # facility id => { "last", "job", "next", "runs", "made", "skipped", "why", "log" }
        @extracted = {} # "region|proto" => { "f" => units available, "at" => t }
        @loaded = false
      end

      def world = @s.world
      def gear = @s.gear
      def settings = @s.policy("production") || DEFAULT_POLICY["production"]
      def now = @s.wall_now

      def load!
        return if @loaded

        doc = world.pending_document(FILE)
        doc = nil if doc == :deleted
        doc ||= @s.engine.store.read_json(FILE) || {}
        @state = (doc["facilities"] || {}).select { |_, v| v.is_a?(Hash) }
        @extracted = (doc["extracted"] || {}).select { |_, v| v.is_a?(Hash) }
        @loaded = true
      end

      def save! = world.queue_write(FILE, -> { { "format" => 1, "facilities" => @state, "extracted" => @extracted } })

      def start
        load!
        ev = @s.engine.events
        ev.unsubscribe_owner(:economy_production)
        ev.subscribe(:item_crafted, owner: :economy_production) { |e| YamiMUD.best_effort("production: output") { crafted(e) } }
        ev.subscribe(:craft_cancelled, owner: :economy_production) { |e| cancelled(e[:job]) }
        ev.subscribe(:vehicle_constructed, owner: :economy_production) { |e| YamiMUD.best_effort("production: vehicle") { constructed(e) } }
        tick = settings["tick"].to_i.clamp(5, 3600)
        @s.engine.scheduler.every(tick, owner: :economy, name: "production") { YamiMUD.best_effort("production: tick") { tick! } }
      end

      # -- facilities -------------------------------------------------------------------------------

      def defined
        @s.defs.all(:facility).values.map do |d|
          Facility.new(id: d.id, name: d.name, room_id: d["room"], operator: d["operator"], recipes: Array(d["recipes"]),
                       blueprint: d["blueprint"], every: (d["every"] || 600).to_i, count: (d["count"] || 1).to_i, hours: d["hours"],
                       storage: d["storage"], sources: Array(d["sources"]), supplies: Array(d["supplies"]), cost: d["cost"] || {},
                       payer: d["payer"], requires: Array(d["requires"]), business: nil)
        end
      end

      def of_businesses
        @s.businesses.all.flat_map do |b|
          (b["facilities"] || {}).map do |fid, f|
            Facility.new(id: "#{b['id']}-#{fid}", name: "#{b['name']}: #{f['name'] || f['recipe']}", room_id: b["room"], operator: nil,
                         recipes: [f["recipe"]].compact, blueprint: f["blueprint"], every: f["every"].to_i.clamp(60, 86_400 * 30),
                         count: f["count"].to_i.clamp(1, 100), hours: f["hours"], storage: f["storage"], sources: [], supplies: [],
                         cost: {}, payer: nil, requires: [], business: b["id"])
          end
        end
      end

      def all = defined + of_businesses
      def get(id) = all.find { |f| f.id == id.to_s }
      def st(f) = (@state[f.id] ||= { "last" => 0, "runs" => 0, "made" => 0, "skipped" => 0, "next" => 0 })

      def room(f) = world.room(f.room_id)

      # Where a facility keeps inputs and outputs.
      def storage_room(f)
        if f.business && (b = @s.businesses.get(f.business))
          return @s.engine.gameplay.commerce.stockroom(@s.businesses.storefront(b))
        end

        key = f.id.to_s.downcase.gsub(/[^a-z0-9_]/, "_")[0, 40]
        id = "storage:#{key}"
        r = world.room(id)
        return r if r

        area = world.areas["storage"] || world.create_area("storage", "Storerooms")
        area.flags << "system" if area.flags.respond_to?(:<<) && !area.flags.include?("system")
        r = world.create_room(area, key, "#{f.name} (storeroom)", description: "Where #{f.name} keeps its materials and products.")
        r.set_flag("storeroom")
        r.set_attr("indoors", true)
        r
      end

      def stored(f) = storage_room(f).items
      def stored_units(f) = stored(f).sum { |i| Gear::ItemData.qty(i) }

      def operator(f)
        r = room(f) or return nil
        if f.business
          b = @s.businesses.get(f.business) or return nil
          return r.actors.find { |a| b["npcs"].include?(a.id) }
        end
        r.actors.find { |a| a.is_a?(Mobile) && a.proto_id == f.operator }
      end

      def busy?(f)
        job = st(f)["job"] or return false
        alive = gear.respond_to?(:job_alive?) && gear.job_alive?(job)
        alive ||= job.to_s.start_with?("vp") && (op = operator(f)) && @s.engine.vehicles.active_project(op)
        st(f).delete("job") unless alive
        alive
      end

      # -- running ----------------------------------------------------------------------------------

      def tick!
        load!
        t = now
        all.each do |f|
          s = st(f)
          next if t - s["last"].to_f < f.every
          next if busy?(f)

          s["last"] = t.round
          why = YamiMUD.best_effort("production: #{f.id}") { run(f) }
          skip(f, why) if why.is_a?(String)
        end
        save!
      end

      def skip(f, why)
        s = st(f)
        s["skipped"] += 1
        s["why"] = why
        log(f, "skipped: #{why}")
      end

      def log(f, text)
        l = (st(f)["log"] ||= [])
        l << [now.round, text]
        l.shift while l.size > settings["history"].to_i
      end

      # Starts one run. Returns nil when it started, else why not.
      def run(f)
        r = room(f) or return "its room is gone"
        op = operator(f) or return "nobody is there to work it"
        if f.hours && @s.engine.environment && !@s.engine.environment.time_matches?(r, f.hours)
          return "closed (works #{f.hours})"
        end
        if (why = f.requires.empty? ? nil : @s.unmet_requirement(op, f.requires))
          return "#{op.name} can't (#{why})"
        end
        if settings["respect_storage"] && f.storage && stored_units(f) >= f.storage
          return "the storeroom is full"
        end
        return run_blueprint(f, op) if f.blueprint

        s = st(f)
        recipe_id = f.recipes[s["next"].to_i % f.recipes.size]
        s["next"] = s["next"].to_i + 1
        rec = gear.defs.recipe(recipe_id) or return "no recipe #{recipe_id}"
        count = @s.formula(:production, f.count, f.id, recipe_id).to_i.clamp(1, 100)
        inputs = Array(rec["inputs"]).select { |i| i["item"] }
        drawn = nil
        if inputs.empty?
          drawn = extraction(f, rec, count)
          return drawn if drawn.is_a?(String)
        elsif settings["respect_materials"] != false
          pull_inputs(f, inputs, count) # (what comes stays in storage for the next run, whatever happens)
        end
        pl = gear.plan(op, rec, count: count, inventory: stored(f))
        return pl.problems.first unless pl.problems.empty?

        # Costs, the operator's money and the job start together or not at
        # all; the region's resources are drawn only once the job started.
        job = @s.atomic do
          pay_cost!(f) or raise ValidationError, "can't pay its running costs"
          fund_operator(f, op, pl.money)
          gear.craft(op, rec.id, count: count, inventory: stored(f), by: "facility:#{f.id}")
        end
        drawn&.each { |k, v| @extracted[k] = v }
        s["job"] = job["id"] unless job["result"] || Array(op.craft_data["done"]).include?(job["id"])
        s["runs"] += 1
        s.delete("why")
        log(f, "started #{rec.id} x#{count}")
        nil
      rescue ValidationError => e
        e.message
      end

      # Missing inputs come from the source shops' stock (spawned into storage).
      def pull_inputs(f, inputs, count)
        room = storage_room(f)
        inputs.each do |inp|
          need = (inp["qty"] || 1).to_i * count
          have = stored(f).select { |i| i.proto_id == inp["item"] && !Gear::ItemData.reserved(i) }.sum { |i| Gear::ItemData.qty(i) }
          short = need - have
          next unless short.positive?

          f.sources.each do |key|
            break unless short.positive?

            shop = @s.engine.gameplay&.index&.get("shop", key) or next
            n = [@s.engine.gameplay.economy.stock(shop, inp["item"]).to_i, short].min
            next unless n.positive? && @s.engine.gameplay.economy.consume_stock!(shop, inp["item"], n)

            spawn_into(room, inp["item"], n, "facility:#{f.id}")
            short -= n
          end
        end
      end

      def spawn_into(room, proto, n, by)
        p = world.prototype(proto) or return []
        if p["gear"].is_a?(Hash) && p["gear"]["stackable"]
          [world.spawn(proto, into: room, spawned_by: by) { |i| Gear::ItemData.change(i) { |g| g["n"] = n } if n > 1 }]
        else
          Array.new(n) { world.spawn(proto, into: room, spawned_by: by) }
        end
      end

      # Extraction: outputs drawn from the region's resources per hour.
      # Returns why not, or what the resources become once the run starts.
      def extraction(f, rec, count)
        region = @s.defs.region_of(room(f))
        res = region && region["resources"]
        return {} unless res.is_a?(Hash) # (no resource limits here)

        after = {}
        Array(rec["outputs"]).each do |o|
          proto = o["item"] or next
          per_hour = res[proto] or next
          k = "#{region.id}|#{proto}"
          e = after[k] || @extracted[k] || { "f" => per_hour.to_s, "at" => now.round }
          rate = Economy.rational(per_hour.to_s, "resources", max: 1_000_000)
          avail = [Rational(e["f"]) + (rate * Rational((now - e["at"].to_f).round) / 3600), rate].min # (at most an hour's worth banked)
          need = (o["qty"].is_a?(Integer) ? o["qty"] : 1) * count
          return "#{world.prototype(proto)&.name || proto} is exhausted here for now" if avail < need

          after[k] = { "f" => (avail - need).to_s, "at" => now.round }
        end
        after
      end

      def payer_account(f)
        return @s.businesses.account(@s.businesses.get(f.business)) if f.business
        return nil unless f.payer

        kind, id = f.payer.split(":", 2)
        case kind
        when "shop" then (shop = @s.engine.gameplay&.index&.get("shop", id)) && @s.merchant_account(shop)
        when "treasury" then @s.treasury!(@s.treasury_id(id))
        end
      end

      def pay_cost!(f)
        amount = f.cost["amount"].to_i
        return true unless amount.positive? && settings["pay_costs"] != false

        acct = payer_account(f) or return true # (nobody pays: the policy allows it)
        cur = f.cost["currency"] || @s.default_currency(room(f))
        return false if @s.ledger.available(acct, cur) < amount

        @s.destroy(from: acct, cur: cur, amount: amount, sink: "operating_cost", meta: { "facility" => f.id })
        true
      end

      # A recipe with a money cost: the payer gives the operator what it needs.
      def fund_operator(f, op, money)
        acct = payer_account(f) or return
        (money || {}).each do |cur, n|
          short = n - @s.carried(op, cur)
          @s.pay(from: acct, to: op, cur: cur, amount: short, type: "payment", fee: false, meta: { "facility" => f.id }) if short.positive?
        end
      end

      def run_blueprint(f, op)
        vs = @s.engine.vehicles
        bp = vs.blueprint(f.blueprint) or return "no blueprint #{f.blueprint}"
        return "#{op.name} is already building" if vs.active_project(op)

        payer = payer_account(f)
        if f.cost["amount"].to_i.positive? && payer && @s.ledger.available(payer, f.cost["currency"] || @s.default_currency(room(f))) < f.cost["amount"].to_i
          return "can't pay its running costs"
        end
        # the materials it needs go to the operator (construction reserves them)
        Array(bp["stages"]).each do |stage|
          (stage["materials"] || {}).each do |proto, n|
            have = op.items.select { |i| i.proto_id == proto }.sum { |i| Gear::ItemData.qty(i) }
            stored(f).select { |i| i.proto_id == proto && !Gear::ItemData.reserved(i) }.each do |i|
              break if have >= n

              world.transfer(i, op, reason: :admin)
              have += Gear::ItemData.qty(i)
            end
          end
        end
        proj = @s.atomic do
          pay_cost!(f) or raise ValidationError, "can't pay its running costs"
          vs.start_project(op, bp.id)
        end
        st(f)["job"] = proj["id"] if proj.is_a?(Hash)
        st(f)["runs"] += 1
        log(f, "started building #{bp.id}")
        nil
      rescue ValidationError => e
        e.message
      end

      # -- products ---------------------------------------------------------------------------------

      def by_job(job) = all.find { |f| st(f)["job"] == job }

      def crafted(e)
        f = by_job(e[:job]) or return
        s = st(f)
        s.delete("job")
        items = Array(e[:items]).select(&:world)
        n = items.sum { |i| Gear::ItemData.qty(i) }
        s["made"] += n
        distribute(f, items)
        log(f, "made #{n} x #{items.first&.name}")
        save!
        @s.events.publish(:economy_produced, facility: f.id, recipe: e[:recipe], items: items)
      end

      # Products into supplied shops' stock (as far as they take them), the rest to storage.
      def distribute(f, items)
        gp = @s.engine.gameplay
        room = storage_room(f)
        items.each do |i|
          f.supplies.each do |key|
            break unless i.world

            shop = gp&.index&.get("shop", key) or next
            q = Gear::ItemData.qty(i)
            took = gp.economy.produced!(shop, i.proto_id, q)
            next unless took.positive?

            took >= q ? world.destroy(i) : gear.take_units(i, took)
          end
          next unless i.world

          world.transfer(i, room, reason: :admin)
          gear.merge_stack(room, i) if gear.enabled? && gear.gear?(i) && gear.view(i).stackable
        end
      end

      def cancelled(job)
        f = by_job(job) or return
        st(f).delete("job")
        log(f, "run cancelled")
      end

      def constructed(e)
        op = e[:actor]
        f = all.find { |x| x.blueprint && st(x)["job"] && operator(x).equal?(op) } or return
        st(f).delete("job")
        st(f)["made"] += 1
        v = e[:vehicle]
        if f.business && (b = @s.businesses.get(f.business)) && (owner_id = b["owners"].max_by { |_, sh| sh }&.first)
          owner = @s.online(owner_id)
          @s.engine.vehicles.set_owner(v, owner || "c:#{b['names'][owner_id].to_s.downcase}") if v
        end
        log(f, "built #{v&.name}")
        save!
        @s.events.publish(:economy_produced, facility: f.id, vehicle: v)
      end

      def status(f)
        s = st(f)
        { "id" => f.id, "name" => f.name, "room" => f.room_id, "makes" => f.blueprint ? ["blueprint:#{f.blueprint}"] : f.recipes,
          "every" => f.every, "runs" => s["runs"], "made" => s["made"], "skipped" => s["skipped"], "why" => s["why"],
          "busy" => !s["job"].nil?, "stored" => stored_units(f), "storage" => f.storage, "log" => Array(s["log"]).last(5) }
      end
    end
  end
end
