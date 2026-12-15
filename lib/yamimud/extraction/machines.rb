# frozen_string_literal: true

module YamiMUD
  module Extraction
    # Automated extraction (mixed into Extraction::System): drills, pumps,
    # harvesters, mining machines, anything a pack defines with
    # extraction_machine. Docs: docs/EXTRACTION.md#machines.
    #
    # A machine is an item (one of its definition's prototypes) standing
    # in a room. Installed on a deposit there, it runs while it has fuel,
    # durability, storage room and something to take, and its owner's
    # running cost can be paid. Its state is the item's own "extraction"
    # property, saved with the item:
    #
    #   dep   the deposit       on    running       t   last worked out
    #   fuel  fuel units left   hp    durability    by  who installed it
    #   store {"<prototype>|<quality>|<purity>" => units} waiting to be collected
    #
    # Nothing ticks per machine: one task every policy machine_tick works
    # out the running ones (and only while any runs); a look at a machine
    # works it out too. Production comes out of the deposit as it is stored,
    # in the same snapshot as the machine's own state, never beyond the
    # deposit, the storage or the fuel. Construction and utility systems
    # can drive it all through api.extraction (install_machine,
    # start_machine, stop_machine, machine_status) and its events.
    module Machines
      # State that belongs to the machine itself, not to its installation.
      KEPT = %w[hp fuel owed fee_h cycle out].freeze
      EPS = 1e-9

      def machine_def(item) = item.is_a?(Item) && @defs.machine_for(item.proto_id)
      def machine_state(item) = item["extraction"].is_a?(Hash) ? Gear.deep_copy(item["extraction"]) : {}

      def set_machine_state(item, st)
        item["extraction"] = st
        world.mark_dirty(item) if world.respond_to?(:mark_dirty)
      end

      def machine!(item)
        m = machine_def(item) or raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} isn't an extraction machine."
        m
      end

      def running_machines_on(dep) = @running.count { |id| (it = world.find(id)) && machine_state(it)["dep"] == dep.id }

      def machine_deposit(item)
        id = machine_state(item)["dep"] or return nil
        deposit_by_id(id)
      end

      def machine_owner?(c, item)
        st = machine_state(item)
        st["by"].nil? || st["by"] == c.id || staff?(c)
      end

      def machine_resources(m, dep)
        act = @defs.activity(m["activity"])
        (dep["resources"] || {}).filter_map do |rid, w|
          r = @defs.resource(rid)
          next unless r && w.to_f.positive?
          next if Array(m["resources"]).any? && !Array(m["resources"]).include?(r.id)
          next if Array(m["categories"]).any? && !Array(m["categories"]).include?(r["category"].to_s)
          next if act && !resource_eligible?(act, r)

          [r, w.to_f]
        end
      end

      # -- operating ----------------------------------------------------------------------------

      def install_machine(c, item, words = "")
        active!
        m = machine!(item)
        raise ValidationError, "Set #{item.name} down first." unless item.location.equal?(c.room)
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} is already installed." if machine_state(item)["dep"]

        list = visible_deposits(c).select { |d| d["machines"] != false && !machine_resources(m, d).empty? }
        raise ValidationError, "There is nothing here #{item.name} can work." if list.empty?

        w = words.to_s.strip.downcase
        dep = w.empty? ? list.first : list.find { |d| d.name.downcase.include?(w) || d.id == w || d["type"].to_s == w }
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} can't work that." unless dep

        check_access!(c, dep)
        old = machine_state(item)
        raise ValidationError, "That isn't yours." if old["by"] && old["by"] != c.id && !staff?(c)

        inst = m["install"] || {}
        ok, why = Gear::Conditions.check(@engine, c, inst["requires"])
        raise ValidationError, "You can't install #{item.name}: #{why}." unless ok

        (inst["consumes"] || {}).each do |ref, n|
          have = c.items.select { |i| i.proto_id == ref }.sum { |i| Gear::ItemData.qty(i) }
          raise ValidationError, "You need #{n.to_i} #{world.prototype(ref)&.name || ref} to install it." if have < n.to_i
        end
        spend_costs!(c, { "consumes" => inst["consumes"] || {} }, { resources: [] })
        # (what the machine is keeps: its wear, fuel, unpaid costs and part-made units
        # survive taking it off a deposit and putting it on another; nothing is repaired by it)
        kept = old.slice(*KEPT)
        set_machine_state(item, { "hp" => (m["durability"] || 100).to_f, "fuel" => 0.0 }.merge(kept)
                                  .merge("dep" => dep.id, "on" => false, "t" => now, "by" => old["by"] || c.id,
                                         "bn" => old["bn"] || c.name, "store" => {}))
        publish(:machine_installed, character: c, machine: item, deposit: dep.id)
        dep
      end

      def uninstall_machine(c, item)
        machine!(item)
        raise ValidationError, "That isn't yours." unless machine_owner?(c, item)

        settle_machine(item)
        st = machine_state(item)
        raise ValidationError, "Collect what it holds first." unless (st["store"] || {}).empty?

        @running.delete(item.id)
        set_machine_state(item, st.slice(*KEPT, "by", "bn").merge("t" => now))
        publish(:machine_uninstalled, character: c, machine: item)
      end

      def start_machine(c, item)
        active!
        m = machine!(item)
        raise ValidationError, "That isn't yours." unless machine_owner?(c, item)

        st = machine_state(item)
        dep = machine_deposit(item) or raise ValidationError, "Install #{item.name} on a deposit first."
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} is already running." if st["on"]

        room = item.location.is_a?(Room) ? item.location : nil
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} has to stand by its deposit." unless room && at?(dep, room)
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} is broken; repair it first." if st["hp"].to_f <= 0
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} has no fuel." if m["fuel"] && st["fuel"].to_f <= 0
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} is full; collect its output first." if stored(st) >= m["storage"].to_i && m["storage"]
        why = world_refusal(room)
        raise ValidationError, why if why

        settle(dep)
        raise ValidationError, "#{dep.name.sub(/\A./, &:upcase)} has nothing left to take." if dep.remaining < 1 || dep.exhausted?

        owner = machine_operator(item, st) || c
        ok, why = access_ok(owner, dep)
        raise ValidationError, why unless ok

        # (1.0.0: what would stop it on its first cycle stops it starting: a territory, a claim, a war)
        ev = publish(:before_extract, character: owner, deposit: dep.id, activity: (m["activity"] || "machine").to_s, room: room.id, machine: item)
        raise ValidationError, (ev.cancel_reason || "#{item.name.sub(/\A./, &:upcase)} can't work here now.") if ev.respond_to?(:cancelled?) && ev.cancelled?

        limit = dep["extractors"].to_i
        if limit.positive? && extractors_on(dep) >= limit
          raise ValidationError, "#{dep.name.sub(/\A./, &:upcase)} has as many extractors as it can take."
        end
        set_machine_state(item, st.merge("on" => true, "t" => now))
        @running << item.id
        ensure_machine_tick
        publish(:machine_started, character: c, machine: item, deposit: dep.id)
        true
      end

      def stop_machine(c, item, reason: :stopped)
        machine!(item)
        raise ValidationError, "That isn't yours." if c && !machine_owner?(c, item)

        settle_machine(item)
        halt(item, reason)
      end

      def halt(item, reason)
        st = machine_state(item)
        @running.delete(item.id)
        return false unless st["on"]

        set_machine_state(item, st.merge("on" => false))
        publish(:machine_stopped, machine: item, deposit: st["dep"], reason: reason)
        if reason != :stopped && (room = item.location).is_a?(Room)
          room.broadcast("#{item.name.sub(/\A./, &:upcase)} #{STOP_WORDS[reason] || 'stops'}.")
        end
        true
      end

      STOP_WORDS = { fuel: "sputters and stops: out of fuel", broken: "grinds to a halt, broken", full: "stops: it is full",
                     depleted: "stops: there is nothing left to take", moved: "stops", cost: "stops: its running costs can't be paid",
                     environment: "stops", refused: "stops" }.freeze

      def refuel_machine(c, item)
        m = machine!(item)
        f = m["fuel"] or raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} needs no fuel."
        settle_machine(item)
        st = machine_state(item)
        cap = (f["capacity"] || 10).to_f
        room = (cap - st["fuel"].to_f).floor
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} is full of fuel." if room <= 0

        added = 0
        c.items.select { |i| i.proto_id == f["item"] }.each do |i|
          break if added >= room

          added += @engine.gear.enabled? ? @engine.gear.take_units(i, room - added) : (world.destroy(i) && 1)
        end
        raise ValidationError, "You have no #{world.prototype(f['item'])&.name || f['item']}." if added.zero?

        set_machine_state(item, machine_state(item).merge("fuel" => st["fuel"].to_f + added))
        publish(:machine_refueled, character: c, machine: item, amount: added)
        added
      end

      def repair_machine(c, item)
        m = machine!(item)
        settle_machine(item) # (wear up to now counts before mending)
        st = machine_state(item)
        full = (m["durability"] || 100).to_f
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} needs no repair." if st["hp"].to_f >= full

        need = m["repair"] || {}
        need.each do |ref, n|
          have = c.items.select { |i| i.proto_id == ref }.sum { |i| Gear::ItemData.qty(i) }
          raise ValidationError, "You need #{n.to_i} #{world.prototype(ref)&.name || ref} to repair it." if have < n.to_i
        end
        spend_costs!(c, { "consumes" => need }, { resources: [] })
        set_machine_state(item, st.merge("hp" => full))
        publish(:machine_repaired, character: c, machine: item)
        true
      end

      def stored(st) = (st["store"] || {}).values.sum(&:to_i)

      # Hands over what a machine holds (what doesn't fit stays in it).
      def collect_machine(c, item)
        machine!(item)
        raise ValidationError, "That isn't yours." unless machine_owner?(c, item)
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} has to be here." unless item.location.equal?(c.room) || item.location.equal?(c)

        settle_machine(item)
        st = machine_state(item)
        store = (st["store"] || {}).dup
        raise ValidationError, "#{item.name.sub(/\A./, &:upcase)} holds nothing." if store.empty?

        total = 0
        store.each_key.to_a.each do |key|
          ref, q, purity = key.split("|", 3)
          n = store[key].to_i
          props = { "quality" => q.to_s.empty? ? nil : q, "purity" => purity.to_s.empty? ? nil : purity.to_f,
                    "source" => st["dep"] }.compact
          got = deliver!(c, ref, n, props)
          moved = got[:delivered] + got[:dropped]
          total += moved
          left = n - moved
          left.positive? ? store[key] = left : store.delete(key)
        end
        set_machine_state(item, machine_state(item).merge("store" => store))
        publish(:machine_collected, character: c, machine: item, amount: total)
        total
      end

      # -- running ------------------------------------------------------------------------------

      def ensure_machine_tick
        return if @machine_task&.live? || @running.empty? || !@running_flag

        @machine_task = @engine.scheduler.every(policy("machine_tick").to_f, owner: :extraction, name: "extraction.machines") do
          tick_machines
        end
      end

      def tick_machines
        @running.to_a.each do |id|
          item = world.find(id)
          item ? settle_machine(item) : @running.delete(id)
        end
        return unless @running.empty?

        @machine_task&.cancel!
        @machine_task = nil
      end

      # Who a machine works for: its owner, online or (loaded for the
      # checks) offline. Offline owners are read once a minute at most.
      def machine_operator(item, st = machine_state(item))
        id = st["by"].to_s
        return nil if id.empty?

        online = world.find(id)
        return online if online.is_a?(Character)

        @offline_owners ||= {}
        cached = @offline_owners[id]
        return cached[1] if cached && now - cached[0] < 60

        name = st["bn"].to_s
        loaded = !name.empty? && YamiMUD.best_effort("extraction: owner") { @engine.players.load(name) }
        loaded = nil unless loaded.is_a?(Character) && loaded.id == id
        @offline_owners[id] = [now, loaded]
        loaded
      end

      # Whether a machine may go on taking from its deposit, checked every
      # time it is worked out: its owner's access (public, owners,
      # licences, rules), the world's rules, and any system's
      # :before_extract. nil, or why not.
      def machine_refusal(item, st, dep, room)
        return :refused if world_refusal(room)
        return :depleted if dep.exhausted?

        owner = machine_operator(item, st) or return :refused
        ok, = access_ok(owner, dep)
        return :refused unless ok

        ok, = environment_check(room, dep["environment"])
        return :environment unless ok

        ev = publish(:before_extract, character: owner, deposit: dep.id, activity: (machine_def(item)["activity"] || "machine").to_s,
                                      room: room.id, machine: item)
        return :refused if ev.respond_to?(:cancelled?) && ev.cancelled?

        nil
      end

      def payer_for(owner) = owner&.world ? owner : @engine.economy.wallet_id_for(owner.id)

      # The money due for a stretch of running: the machine's running cost
      # (amount an hour) and the deposit's fee (per unit, or per hour of
      # running for a per-cycle fee), as fractions carried between
      # settlements, so what is paid doesn't depend on how often a machine
      # is looked at. [[currency, whole amount, payee, sink], ...], and the
      # new carried fractions.
      def machine_dues(item, m, st, dep, owner, room, hours, units)
        dues = []
        carry = { "owed" => st["owed"].to_f, "fee_h" => st["fee_h"].to_f }
        if (cost = m["cost"]) && cost["amount"].to_f.positive? && money?
          carry["owed"] += cost["amount"].to_f * hours
          whole = (carry["owed"] + EPS).floor
          cur = cost["currency"] || YamiMUD.best_effort("extraction: currency") { @engine.economy.default_currency(room) }
          if whole.positive? && cur
            dues << [cur.to_s, whole, nil, "machine:#{item.id}"]
            carry["owed"] = [carry["owed"] - whole, 0.0].max
          end
          # (what has run up but isn't a whole coin yet must be there too: nothing on credit)
          dues << [cur.to_s, 0, nil, nil, carry["owed"].positive? ? 1 : 0] if cur
        end
        if (f = dep["fee"]) && money? && !owner_of?(owner, dep) && !staff?(owner) && f["amount"].to_f.positive?
          n = if f["per"].to_s == "cycle"
                carry["fee_h"] += hours
                (carry["fee_h"].floor).tap { |w| carry["fee_h"] -= w }
              else
                units
              end
          _, cur, payee = fee_for(owner, dep, 1)
          dues << [cur, (f["amount"].to_f * n).ceil, payee, "extraction:#{dep.id}"] if cur && n.positive?
        end
        # (other systems' charges on what it takes: a territory's royalties)
        extra_fees(owner, dep, units, room: room, machine: item).each { |amt, cur, payee, sink| dues << [cur, amt, payee, sink] }
        [dues, carry]
      end

      # Works out a running machine up to now. Nothing is rounded between
      # settlements: production, running costs and per-hour fees carry
      # their fractions, fuel and durability are kept exactly, so the
      # outcome is the same whether a machine is worked out every tick,
      # at every status check, or once after a restart.
      def settle_machine(item, at: now)
        m = machine_def(item) or return
        st = machine_state(item)
        return unless st["on"]

        dep = machine_deposit(item)
        room = item.location.is_a?(Room) ? item.location : nil
        return halt(item, :moved) unless dep && room && at?(dep, room)

        hours = (at - st["t"].to_f) / 3600.0
        return unless hours.positive?

        run = hours
        run = [run, st["fuel"].to_f / m["fuel"]["per_hour"].to_f].min if m["fuel"] && m["fuel"]["per_hour"].to_f.positive?
        run = [run, st["hp"].to_f / m["wear"].to_f].min if m["wear"].to_f.positive?
        run = [run, 0.0].max
        settle(dep)
        # (it runs only until its storage fills or the deposit runs out: past
        # that moment it spends no fuel, wear or money, however long ago that was)
        if (rate = m["rate"].to_f).positive?
          room_left = [m["storage"] ? m["storage"].to_i - stored(st) : Float::INFINITY, dep.remaining.floor].min
          run = [run, [room_left - st["cycle"].to_f, 0.0].max / rate].min
        end
        reason = machine_refusal(item, st, dep, room)
        produced = 0
        unless reason
          want = (m["rate"].to_f * run) + st["cycle"].to_f
          whole = (want + EPS).floor # (sums of many small fractions land a hair under a whole)
          space = m["storage"] ? m["storage"].to_i - stored(st) : whole
          n = [[whole, space, dep.remaining.floor].min, 0].max
          owner = machine_operator(item, st)
          dues, carry = machine_dues(item, m, st, dep, owner, room, run, n)
          paid = dues.empty? || begin
            need = Hash.new(0)
            dues.each { |cur, amount, _, _, reserve| need[cur] += amount + reserve.to_i }
            need.each do |cur, n|
              have = YamiMUD.best_effort("extraction: purse") { @engine.economy.carried(owner, cur) }.to_f
              raise ValidationError, "short" if have < n
            end
            @engine.economy.atomic do
              dues.each do |cur, amount, payee, sink|
                @engine.economy.charge(payer_for(owner), cur, amount, to: payee, sink: sink) if amount.positive?
              end
            end
            true
          rescue ValidationError, StorageError
            false
          end
          if paid
            produced = n.positive? ? machine_produce(item, m, dep, st, n) : 0
            st = machine_state(item)
            st.merge!(carry)
            # (a part-made unit carries on, unless the machine was stopped short)
            st["cycle"] = produced == whole ? [want - whole, 0.0].max : 0.0
          else
            reason = :cost
          end
        end
        st = machine_state(item).merge(st.slice("owed", "fee_h", "cycle"))
        unless reason == :cost || reason == :refused || reason == :environment || reason == :depleted
          st["fuel"] = [st["fuel"].to_f - (run * m.dig("fuel", "per_hour").to_f), 0.0].max if m["fuel"]
          st["hp"] = [st["hp"].to_f - (run * m["wear"].to_f), 0.0].max if m["wear"]
        end
        st["t"] = at
        st["out"] = st["out"].to_f + produced
        set_machine_state(item, st)
        reason ||= :fuel if m["fuel"] && st["fuel"].to_f <= 1e-9
        reason ||= :broken if m["wear"] && st["hp"].to_f <= 1e-9
        reason ||= :full if m["storage"] && stored(st) >= m["storage"].to_i
        reason ||= :depleted if dep.remaining < 1 || dep.exhausted?
        halt(item, reason) if reason
        produced
      end

      # Units taken from the deposit into the machine's store, in batches
      # of up to 10 sharing one quality roll.
      def machine_produce(item, m, dep, st, n)
        pairs = machine_resources(m, dep)
        return 0 if pairs.empty?

        act = @defs.activity(m["activity"])
        store = (st["store"] || {}).dup
        made = 0
        while made < n
          batch = [n - made, 10].min
          res = pick_weighted(pairs)
          vals = outcome_values(nil, act, dep, res, nil, 1.0, machine: m)
          got = take(nil, dep, res, batch, vals["quality_shift"], by: "machine:#{item.id}", activity: act, deliver: false)
          break if got[:units].zero?

          key = [got[:ref], got[:quality]&.id, got[:purity]].join("|")
          store[key] = store[key].to_i + got[:units]
          made += got[:units]
        end
        set_machine_state(item, machine_state(item).merge("store" => store))
        made
      end

      def machine_status(item)
        m = machine!(item)
        settle_machine(item)
        st = machine_state(item)
        dep = machine_deposit(item)
        { "machine" => m.id, "name" => item.name, "deposit" => dep&.id, "deposit_name" => dep&.name, "running" => st["on"] == true,
          "fuel" => st["fuel"].to_f.round(2), "fuel_capacity" => m.dig("fuel", "capacity"), "durability" => st["hp"].to_f.round(2),
          "max_durability" => (m["durability"] || 100).to_f, "stored" => stored(st), "storage" => m["storage"], "rate" => m["rate"],
          "produced" => st["out"].to_f.round(2), "owner" => st["by"] }
      end

      # After loading: the machines that were running carry on.
      def find_running_machines!
        @running = Set.new
        return unless world

        world.each_item do |i|
          next unless i["extraction"].is_a?(Hash) && i["extraction"]["on"] && machine_def(i)

          unless policy("downtime_regen")
            st = machine_state(i).merge("t" => now)
            i.set_prop_soft("extraction", st)
          end
          @running << i.id
        end
      end
    end
  end
end
