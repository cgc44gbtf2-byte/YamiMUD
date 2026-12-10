# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Components, hardpoints, engineering and cargo (mixed into System).
    #
    # A vehicle's component layout is an equipment layout (the prototype's
    # "layout"): its slots are component bays and hardpoints (slots with
    # hardpoint, size, accepts and channel). Components are items installed
    # in them through the Equipment System, so they have their own
    # durability, materials, quality, rarity, modifiers, enhancements and
    # requirements, and their modifiers apply to the vehicle that holds them
    # (item sources on the vehicle's statistics), never to its pilot. An
    # item's "vehicle" gear data says what it does for the vehicle:
    #
    #   {"kind": "reactor", "mass": 800, "power": 120, "draw": 0, "heat": 8, "cooling": 0,
    #    "cargo": 0, "thrust": 0, "size": "medium", "fits": ["mech"], "channel": "weapons",
    #    "sensor": {"type": "radar", "range": 6}, "capabilities": ["eject"], "movement": "flying",
    #    "protection": 0.1, "shield": 50, "countermeasure": 0.2, "life_support": 4}
    #
    # Cargo is what the vehicle holds and does not wear.
    module Components
      def installed(v) = gear.enabled? ? gear.worn_items(v) : {}
      def cargo_items(v) = gear.enabled? ? gear.loose_items(v) : v.items

      def component_data(item)
        return {} unless gear.enabled?

        gear.view(item).gear_data&.[]("vehicle") || {}
      end

      # Each installed component: [item, slot keys, data, condition factor (0 broken .. 1)].
      def components(v)
        installed(v).map do |item, keys|
          view = gear.view(item)
          f = view.functional ? view.factor.to_f : 0.0
          [item, keys, component_data(item), f]
        end
      end

      def installed_capability?(v, cap)
        components(v).any? { |_, _, d, f| f.positive? && Array(d["capabilities"]).include?(cap.to_s) }
      end

      # -- engineering -------------------------------------------------------------------------

      # Totals that limit what a vehicle can carry and run. `with`/`without`
      # preview an installation or removal.
      def engineering(v, with: nil, without: nil)
        list = components(v).reject { |i, *| without&.equal?(i) }
        list << [with, [], component_data(with), 1.0] if with
        sp = spec(v)
        base_mass = sp["mass"].to_f
        mass = base_mass + list.sum { |_, _, d, _| d["mass"].to_f }
        power_sys = power_def(v)
        gen = power_sys&.[]("base").to_f + list.sum { |_, _, d, f| d["power"].to_f * f }
        draw = Hash.new(0.0)
        list.each { |_, keys, d, _| draw[d["channel"] || slot_channel(keys) || "systems"] += d["draw"].to_f }
        heat = list.sum { |_, _, d, _| d["heat"].to_f }
        cooling = list.sum { |_, _, d, f| d["cooling"].to_f * f }
        cargo_cap = sp["cargo"].to_f + list.sum { |_, _, d, f| d["cargo"].to_f * f }
        cargo_w = gear.enabled? ? cargo_items(v).sum { |i| gear.weight_of(i).to_f } : 0.0
        crew_w = occupants_of(v).sum { |o| (o.is_a?(Vehicle) ? 0 : 80.0) }
        max_mass = stat(v, "payload_capacity").positive? ? base_mass + stat(v, "payload_capacity") : nil
        { "mass" => (mass + cargo_w + crew_w).round(2), "empty_mass" => mass.round(2), "max_mass" => max_mass&.round(2),
          "power" => gen.round(2), "draw" => draw.transform_values { |x| x.round(2) }, "total_draw" => draw.values.sum.round(2),
          "heat" => heat.round(2), "cooling" => cooling.round(2), "cargo_capacity" => cargo_cap.round(2),
          "cargo" => cargo_w.round(2), "thrust" => list.sum { |_, _, d, f| d["thrust"].to_f * f }.round(2),
          "protection" => list.sum { |_, _, d, f| d["protection"].to_f * f }.round(3),
          "components" => list.size, "broken" => list.count { |*, f| f.zero? } }
      end

      def slot_channel(keys)
        Array(keys).each do |k|
          ch = gear.defs.slot(k.split(".").first)&.[]("channel")
          return ch if ch
        end
        nil
      end

      # A statistic of the vehicle; one the game doesn't define (a pack
      # without payload_capacity, say) is 0, without a search or an
      # exception on every step.
      def stat(e, id)
        return 0.0 unless rpg.enabled? && rpg.defs.stat(id)

        (rpg.value(e, id) || 0).to_f
      rescue ValidationError
        0.0
      end

      # Problems that keep `item` from going into `v` at `at` (nil: fits).
      def install_problem(v, item, at: nil)
        part_fit_problem(v, item, at: at) || load_problem(v, item)
      end

      # Whether the part physically fits: a component, of the right kind,
      # and a free slot that takes it.
      def part_fit_problem(v, item, at: nil)
        return "#{item.name} isn't a vehicle component or weapon." unless gear.view(item).equippable?

        d = component_data(item)
        cat = spec(v)["category"]
        return "#{item.name} doesn't fit #{v.name}." if d["fits"] && !Array(d["fits"]).include?(cat) && !Array(d["fits"]).include?(spec(v)["scale"])

        slots = gear.slot_keys(v)
        return "#{v.name} has no place for components." if slots.empty?

        wanted = at ? [at.to_s] : nil
        candidates = gear.view(item).slots.flatten.uniq
        ok_slot = slots.find do |key, sid|
          next false if wanted && !wanted.include?(key) && !wanted.include?(sid)
          next false unless candidates.include?(sid)

          slot_accepts?(sid, item, d)
        end
        return "#{item.name} can't go #{at ? "in #{at}" : "anywhere on #{v.name}"}." unless ok_slot

        nil
      end

      # Whether the vehicle can carry and power it.
      def load_problem(v, item)
        d = component_data(item)
        e = engineering(v, with: item)
        return "#{v.name} would be too heavy (#{e['mass']} of #{e['max_mass']})." if e["max_mass"] && e["empty_mass"] > e["max_mass"]
        if d["draw"].to_f.positive? && e["total_draw"] > e["power"]
          return "#{v.name}'s power (#{e['power']}) can't feed it (#{e['total_draw']} needed)."
        end

        nil
      end

      def slot_accepts?(sid, item, d)
        s = gear.defs.slot(sid) or return true
        acc = Array(s["accepts"])
        unless acc.empty?
          cats = gear.view(item).categories
          return false unless acc.include?(d["kind"].to_s) || cats.any? { |c| acc.include?(c) }
        end
        return true unless s["size"] && d["size"]

        SIZES.index(d["size"].to_s).to_i <= SIZES.index(s["size"].to_s).to_i
      end

      # Installs a component or weapon the actor carries (or that is in the
      # vehicle's cargo). The vehicle wears it; its modifiers are the
      # vehicle's. Raises ValidationError.
      def install(actor, v, item, at: nil, force: false)
        check_access!(actor, v, "modify") unless force
        raise ValidationError, "#{v.name} is moving." if moving?(v)
        raise ValidationError, "You don't have #{item.name}." unless item.location.equal?(actor) || item.location.equal?(v)
        raise ValidationError, "#{item.name} is in use." if Gear::ItemData.worn?(item)

        if (why = install_problem(v, item, at: at))
          raise ValidationError, why
        end
        from = item.location
        item.move_to(v) unless from.equal?(v)
        begin
          gear.inventory_changed(v) if gear.respond_to?(:inventory_changed)
          gear.equip(v, item, at: at, force: force)
        rescue ValidationError
          item.move_to(from) unless from.equal?(v)
          raise
        end
        history!(v, actor, "installed #{item.name} (#{item.id})")
        Log.audit("VEHICLE install #{item.id} into #{v.id} by #{actor.name}")
        publish(:component_installed, vehicle: v, item: item, actor: actor)
        components_changed(v)
        item
      end

      # Removes a component into the actor's hands (or the vehicle's cargo
      # when it cannot carry it). Raises ValidationError.
      def uninstall(actor, v, item, force: false)
        check_access!(actor, v, "modify") unless force
        raise ValidationError, "#{v.name} is moving." if moving?(v)
        raise ValidationError, "#{item.name} isn't installed in #{v.name}." unless installed(v).key?(item)

        gear.unequip(v, item)
        dest = actor
        begin
          item.move_to(actor)
          gear.inventory_changed(actor) if gear.respond_to?(:inventory_changed)
        rescue ValidationError
          dest = v
        end
        history!(v, actor, "removed #{item.name} (#{item.id})")
        Log.audit("VEHICLE uninstall #{item.id} from #{v.id} by #{actor.name}")
        publish(:component_removed, vehicle: v, item: item, actor: actor)
        components_changed(v)
        [item, dest]
      end

      def component_change(e)
        v = e[:actor]
        return unless v && controllable?(v) && moving?(v) && e[:reason] != :destroyed

        e.cancel!("#{v.name} is moving.")
      end

      # Something about a vehicle's components changed (installed, removed,
      # broken, repaired): what depends on them is recomputed once, and the
      # damage effects re-evaluated.
      def components_changed(v)
        return unless v && controllable?(v)

        @eng_cache&.delete(v)
        evaluate_damage(v) if respond_to?(:evaluate_damage)
        mark(v)
      end

      # -- condition and repair -----------------------------------------------------------------

      # 0..1: the vital resource's share and the components' mean condition.
      def condition_factor(v)
        hull = vital_share(v)
        comps = components(v)
        avg = comps.empty? ? 1.0 : comps.sum { |*, f| f } / comps.size
        (hull * 0.5) + (avg * 0.5)
      end

      def vital_share(v)
        vid = vital_for(v) or return 1.0
        return 1.0 unless rpg.resources? && rpg.block(v)&.has_resource?(vid)

        m = rpg.resource_max(v, vid).to_f
        m.positive? ? (rpg.resource_value(v, vid).to_f / m).clamp(0.0, 1.0) : 1.0
      end

      # A repair facility (room flagged "repair", or "stable" for living
      # mounts) restores the vital resource for a fee per point; components
      # are repaired through the Equipment System (paid like a merchant).
      def repair_facility?(room, v)
        return false unless room

        biological?(v) ? (room.flag?("stable") || room.flag?("infirmary")) : (room.flag?("repair") || room.flag?("shipyard"))
      end

      def repair(actor, v, item: nil)
        check_access!(actor, v, "modify")
        raise ValidationError, "There is no #{biological?(v) ? 'stable' : 'repair facility'} here." unless repair_facility?(actor.room, v)

        cur = currency
        if item
          raise ValidationError, "#{item.name} isn't part of #{v.name}." unless item.location.equal?(v)

          shop = { "currency" => cur }
          points, paid = gear.repair(actor, item, shop: shop)
          history!(v, actor, "repaired #{item.name} (#{paid})")
          components_changed(v)
          return [points.round(1), paid]
        end
        vid = vital_for(v)
        raise ValidationError, "#{v.name} has nothing to repair." unless vid && rpg.block(v)&.has_resource?(vid)

        missing = rpg.resource_max(v, vid).to_f - rpg.resource_value(v, vid).to_f
        raise ValidationError, "#{v.name} doesn't need repairing." if missing < 0.5

        per = (actor.room["repair_price"] || 1).to_f
        cost = (missing * per).ceil
        raise ValidationError, "That costs #{cost} #{cur}; you have #{actor.balance(cur)}." if actor.balance(cur) < cost

        @engine.economy.destroy(from: actor, cur: cur, amount: cost, sink: "vehicle_repair", by: actor, meta: { "vehicle" => v.id })
        rpg.set_resource(v, vid, rpg.resource_max(v, vid), reason: :repaired)
        clear_state(v, "disabled") if respond_to?(:clear_state)
        history!(v, actor, "hull repaired (#{missing.round} points, #{cost} #{cur})")
        publish(:repaired, vehicle: v, actor: actor, points: missing, price: cost)
        components_changed(v)
        [missing.round(1), "#{cost} #{cur}"]
      end

      # -- cargo ---------------------------------------------------------------------------------

      def cargo_put(actor, v, item)
        check_access!(actor, v, "cargo")
        raise ValidationError, "#{v.name} isn't here." unless v.room.equal?(actor.room) || inside?(actor, v)
        raise ValidationError, "You don't have #{item.name}." unless item.location.equal?(actor)
        raise ValidationError, "You are using #{item.name}." if Gear::ItemData.worn?(item)

        e = engineering(v)
        w = gear.enabled? ? gear.weight_of(item).to_f : 0.0
        if e["cargo_capacity"].positive? && e["cargo"] + w > e["cargo_capacity"]
          raise ValidationError, "#{v.name}'s hold is full (#{e['cargo'].round(1)}/#{e['cargo_capacity'].round(1)})."
        end
        raise ValidationError, "#{v.name} has no room for cargo." if e["cargo_capacity"].zero?

        item.move_to(v)
        gear.inventory_changed(actor) if gear.enabled?
        gear.inventory_changed(v) if gear.enabled?
        publish(:cargo_loaded, vehicle: v, item: item, actor: actor)
        mark(v)
        item
      end

      def cargo_get(actor, v, item)
        check_access!(actor, v, "cargo")
        raise ValidationError, "#{v.name} isn't here." unless v.room.equal?(actor.room) || inside?(actor, v)
        raise ValidationError, "#{item.name} isn't in #{v.name}'s hold." unless item.location.equal?(v) && !Gear::ItemData.worn?(item)

        item.move_to(actor)
        gear.inventory_changed(actor) if gear.enabled?
        gear.inventory_changed(v) if gear.enabled?
        publish(:cargo_unloaded, vehicle: v, item: item, actor: actor)
        mark(v)
        item
      end

      # Salvage a wreck: its components go to the salvager (each through
      # the Equipment System's salvage when asked), the hull is removed.
      def salvage(actor, v)
        raise ValidationError, "#{v.name} isn't a wreck." unless destroyed?(v)
        raise ValidationError, "#{v.name} isn't here." unless v.room.equal?(actor.room)

        check_access!(actor, v, "transfer") unless own(v)["o"].nil? || own(v)["abandoned"]
        got = []
        v.items.dup.each do |i|
          gear.unequip(v, i, reason: :salvaged) if Gear::ItemData.worn?(i)
          i.move_to(actor.room)
          got << i
        end
        Log.audit("VEHICLE salvaged #{v.id} by #{actor.name}: #{got.size} parts")
        publish(:salvaged, vehicle: v, actor: actor, items: got)
        world.destroy(v)
        got
      end
    end
  end
end
