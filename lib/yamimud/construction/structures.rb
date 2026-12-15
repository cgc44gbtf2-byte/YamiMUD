# frozen_string_literal: true

module YamiMUD
  module Construction
    # Structures that stand (mixed into Construction::System). Docs:
    # docs/CONSTRUCTION.md#durability, #upgrades, #maintenance-and-abandonment.
    #
    # A structure has durability (up to a maximum set by its blueprint,
    # its quality and its reinforcement), resistances by kind of damage,
    # and a state: standing, damaged (under half), ruined (none: its
    # functions stop and its doors stand open; its rooms remain) or
    # abandoned. It is repaired step by step, reinforced, renovated,
    # upgraded along its blueprint's paths, rebuilt from ruins, or taken
    # down (some of its materials come back).
    #
    # Players can't damage structures directly: wear, weather, hazards and
    # scripts can; a military structure is damaged through the warfare
    # system (its objective), under that system's rules.
    module Structures
      def blueprint_for(st) = @defs.blueprint(st["blueprint"])
      def condition_of(st) = st["max"].to_i.positive? ? (st["durability"].to_f / st["max"].to_i * 100.0).round(1) : 0.0
      def operational?(st) = !%w[ruined].include?(st["state"]) && st["durability"].to_i.positive?
      def site_of(st) = world.room(st["site"].to_s)
      def rooms_of(st) = Array(st["rooms"]).filter_map { |rid| world.room(rid) }
      # Where a structure does its work: its own rooms, or the site it stands at.
      def working_rooms(st) = rooms_of(st).then { |r| r.empty? ? [site_of(st)].compact : r }

      # Abandonment is apart from its condition: a ruin can be abandoned too.
      def abandoned?(st) = !st["abandoned_at"].nil?
      def state_of(st) = abandoned?(st) ? "abandoned" : st["state"].to_s

      def update_state!(st)
        st["state"] = if st["durability"].to_i <= 0 then "ruined"
                      elsif st["durability"].to_i * 2 < st["max"].to_i then "damaged"
                      else "standing"
                      end
        st["state"]
      end

      # Someone who answers for the structure was here: it isn't abandoned.
      def touch_structure!(c, st)
        return unless c.is_a?(Character) && st
        return unless owners_of(st).any? { |ref| acts_for?(c, ref) || member_of?(c, ref) }

        st["active_at"] = now.round
        if abandoned?(st)
          st.delete("abandoned_at")
          history!(st, "reoccupied", by: actor_ref(c))
          publish(:construction_reoccupied, structure: st["id"], by: c)
        end
        structure_dirty!(st)
      end

      # -- damage ----------------------------------------------------------------------------------

      # Damages a structure. `type`: the kind of damage (its blueprint's
      # resistances are percentages by kind; "all" applies to every kind).
      # `from_war`: the warfare system has already counted it. Returns the
      # durability lost.
      def damage!(st, amount, type: "physical", by: nil, source: nil, from_war: false)
        return 0 if st["durability"].to_i <= 0 || st["protected"]

        bp = blueprint_for(st)
        # (damage the warfare system has dealt is already what it is)
        res = bp && !from_war ? (bp.dig("resistances", type.to_s) || bp.dig("resistances", "all") || 0).to_f : 0.0
        lost = (amount.to_f * (1.0 - (res.clamp(-100.0, 100.0) / 100.0))).round
        lost = [lost, st["durability"].to_i].min
        return 0 unless lost.positive?

        st["durability"] = st["durability"].to_i - lost
        was = st["state"]
        update_state!(st)
        structure_dirty!(st)
        fell = st["state"] == "ruined" && was != "ruined"
        if fell
          # (a ruin is never quite what it was: its quality, and the maximum that goes with it, fall)
          extra = bp ? st["max"].to_i - max_for(bp, st["quality"]) : 0
          st["quality"] = [st["quality"].to_f - 10.0, 1.0].max
          st["max"] = max_for(bp, st["quality"]) + [extra, 0].max if bp
        end
        # (its objective is told once the maximum is final: a ruin's lower one, not the one it had)
        sync_objective!(st) unless from_war
        publish(:construction_damaged, structure: st["id"], amount: lost, type: type.to_s, durability: st["durability"], by: by, source: source)
        function_event(st, "damaged", { "amount" => lost, "type" => type.to_s })
        if fell
          st["ruined_at"] = now.round
          open_doors!(st)
          suspend_functions!(st)
          history!(st, "ruined", type: type.to_s)
          audit!(:structure_ruined, by: by, structure: st["id"], type: type.to_s)
          publish(:construction_ruined, structure: st["id"], by: by, type: type.to_s)
          function_event(st, "ruined", {})
          tell_owners(st, "{red}#{st['name']} has fallen into ruin.{x}")
        end
        refresh_site_protocols(st["site"])
        lost
      end

      def open_doors!(st)
        doors_of(st).each do |r, ex|
          ex.clear_flag("locked")
          ex.clear_flag("closed")
          r.area&.room_changed(r)
        end
        st["locked"] = false
      end

      def tell_owners(st, text)
        owners_of(st).each do |ref|
          next unless ref.start_with?("c:")

          (c = world.find(ref.delete_prefix("c:"))).is_a?(Character) && c.online? && tell(c, text)
        end
      end

      # -- repair, reinforcement, renovation -------------------------------------------------------

      # What one step of repair takes: the blueprint's `repair`, else a
      # share of what it took to build.
      def repair_spec(st, factor = 1.0)
        bp = blueprint_for!(st)
        step = policy("repair_step").to_f
        spec = bp["repair"]
        mats = if spec&.[]("materials") then spec["materials"]
               elsif spec then {}
               else
                 all = Hash.new(0)
                 Registry.stages_of(bp).each { |s| (s["materials"] || {}).each { |ref, n| all[ref] += n.to_i } }
                 all.transform_values { |n| (n * step / 200.0).ceil }
               end
        { "materials" => mats.to_h { |ref, n| [ref.to_s, [(n.to_i * factor).ceil, 1].max] },
          "cost" => spec&.[]("cost") ? spec["cost"].merge("amount" => (spec["cost"]["amount"].to_f * factor).ceil) : nil }
      end

      def blueprint_for!(st) = blueprint_for(st) || raise(ValidationError, "#{st['name']}'s blueprint (#{st['blueprint']}) is no longer defined.")

      # Takes what a job on a standing structure costs from c, at once
      # (inside a unit): the very units, used up when the unit commits.
      def take_cost!(c, st, spec, what)
        (spec["materials"] || {}).each do |ref, n|
          have = props.free_materials(c, ref).sum { |i| Gear::ItemData.qty(i) }
          raise ValidationError, "You need #{n} x #{proto_name(ref)}." if have < n
        end
        cost = spec["cost"]
        amount = (cost&.[]("amount") || 0).to_f.ceil
        cur = currency_at(site_of(st), cost&.[]("currency"))
        raise ValidationError, "You need #{money(cur, amount)}." if amount.positive? && !eco.can_pay?(c, cur, amount)

        st["ops"] = st["ops"].to_i + 1
        ref_id = "construction-#{st['id']}-#{what}-#{st['ops']}"
        (spec["materials"] || {}).each do |ref, n|
          left = n
          props.free_materials(c, ref).each do |i|
            break if left <= 0

            q = Gear::ItemData.qty(i)
            part = q > left ? @engine.gear.split_stack(i, left) : i
            vault.put(part, ref: ref_id, owner: c.id)
            left -= Gear::ItemData.qty(part)
            vault.release(part, vault.room)
            eco.after_commit { world.destroy(part) if part.world && !vault.held?(part) }
          end
        end
        return unless amount.positive?

        pay_away!(c, cur, amount, cost["to"], site_of(st), "construction:#{st['id']}:#{what}:#{st['ops']}", "construction_#{what}", st)
        (st["cost"] ||= {})[cur] = st["cost"][cur].to_i + amount
      end

      def at_structure!(c, st)
        near = structures_near(c.room).any? { |s| s["id"] == st["id"] }
        raise ValidationError, "#{st['name']} isn't here." unless near
      end

      # One step of repair (policy repair_step percent of the maximum).
      def repair!(c, st)
        active!
        at_structure!(c, st)
        raise ValidationError, "#{st['name']} isn't yours to repair." unless can?(c, st, "build") || owners_of(st).any? { |ref| member_of?(c, ref) }
        raise ValidationError, "#{st['name']} is in ruins: it has to be rebuilt ('build rebuild')." if st["state"] == "ruined"
        raise ValidationError, "#{st['name']} needs no repair." if st["durability"].to_i >= st["max"].to_i

        gain = 0
        unit(st) do
          take_cost!(c, st, repair_spec(st), "repair")
          gain = [(st["max"].to_i * policy("repair_step").to_f / 100.0).ceil, st["max"].to_i - st["durability"].to_i].min
          st["durability"] = st["durability"].to_i + gain
          update_state!(st)
          history!(st, "repaired", amount: gain, by: actor_ref(c))
          publish(:construction_repaired, structure: st["id"], amount: gain, durability: st["durability"], by: c)
        end
        sync_objective!(st)
        function_event(st, "repaired", { "amount" => gain })
        touch_structure!(c, st)
        refresh_site_protocols(st["site"])
        gain
      end

      # Raises the maximum by a tenth of the design, up to policy
      # reinforce_max times it. Costs two steps of repair.
      def reinforce!(c, st)
        active!
        at_structure!(c, st)
        require!(c, st, "build")
        raise ValidationError, "#{st['name']} is in ruins." if st["state"] == "ruined"

        bp = blueprint_for!(st)
        base = max_for(bp, st["quality"])
        cap = (base * policy("reinforce_max").to_f).round
        raise ValidationError, "#{st['name']} is as strong as it can be made." if st["max"].to_i >= cap

        unit(st) do
          take_cost!(c, st, repair_spec(st, 2.0), "reinforce")
          add = [(base * 0.1).ceil, cap - st["max"].to_i].min
          st["max"] = st["max"].to_i + add
          st["durability"] = st["durability"].to_i + add
          st["reinforced"] = st["reinforced"].to_i + 1
          update_state!(st)
          history!(st, "reinforced", max: st["max"], by: actor_ref(c))
          publish(:construction_reinforced, structure: st["id"], max: st["max"], by: c)
        end
        sync_objective!(st, register: true)
        touch_structure!(c, st)
        st["max"]
      end

      # Restores the quality lost to ruin and wear (and the maximum that goes with it).
      def renovate!(c, st)
        active!
        at_structure!(c, st)
        require!(c, st, "build")
        raise ValidationError, "#{st['name']} is in ruins." if st["state"] == "ruined"
        raise ValidationError, "#{st['name']} is as good as new." if st["quality"].to_f >= 100.0

        bp = blueprint_for!(st)
        unit(st) do
          take_cost!(c, st, repair_spec(st, 3.0), "renovate")
          extra = st["max"].to_i - max_for(bp, st["quality"])
          st["quality"] = 100.0
          st["max"] = max_for(bp, 100.0) + [extra, 0].max
          update_state!(st)
          history!(st, "renovated", by: actor_ref(c))
          publish(:construction_renovated, structure: st["id"], by: c)
        end
        sync_objective!(st, register: true)
        touch_structure!(c, st)
        true
      end

      # -- upgrades and rebuilding (inside the last stage's unit) ---------------------------------

      def apply_upgrade!(st, bp2, p)
        old = blueprint_for(st)
        site = site_of(st)
        suspend_functions!(st, forget: true)
        known = (st["room_keys"] || {}).filter_map { |k, rid| (r = world.room(rid)) && [k, r] }.to_h
        made = make_rooms!(st, bp2, site, nil, nil, known: known)
        have = Array(st["fixtures"]).filter_map { |id| world.find(id) }
        Array(bp2["rooms"]).each do |spec|
          room = known[spec["key"].to_s] or next
          guard_room!(room)
          old_spec = Array(old&.[]("rooms")).find { |r| r["key"] == spec["key"] }
          Array(old_spec&.[]("flags")).each { |f| room.clear_flag(f.to_s) }
          unless (st["custom_text"] || {})[room.id]
            room.name = spec["name"].to_s.strip
            room.description = spec["description"].to_s if spec["description"]
          end
          dress_room!(room, spec.except("function"))
          Array(spec["fixtures"]).each { |proto| place_fixture!(st, proto, room) unless have.any? { |i| i.proto_id == proto.to_s && i.location.equal?(room) } }
        end
        join_property!(st, made.values)
        was_max = st["max"].to_i
        extra = old ? [was_max - max_for(old, st["quality"]), 0].max : 0 # (what reinforcement and fortification added stays)
        st["name"] = bp2.name if old && st["name"] == old.name # (a name its owner gave stays)
        st["blueprint"] = bp2.id
        st["max"] = max_for(bp2, st["quality"]) + extra
        st["durability"] = [st["durability"].to_i + (st["max"] - was_max), 1].max.clamp(1, st["max"])
        st["upgraded"] = now.round
        (st["cost"] ||= {}).merge!(p["spent"]) { |_, a, b| a.to_i + b.to_i }
        update_state!(st)
        reindex!
        apply_functions!(st, bp2)
        init_charges!(st, bp2)
        history!(st, "upgraded", from: old&.id, to: bp2.id)
        after_commit do
          sync_objective!(st, register: true)
          function_event(st, "upgraded", { "from" => old&.id, "to" => bp2.id })
        end
        publish(:construction_upgraded, structure: st["id"], from: old&.id, to: bp2.id, by: p.dig("by", "id"))
        st
      end

      def apply_rebuild!(st, _project)
        st["durability"] = st["max"].to_i
        st["state"] = "standing"
        st.delete("ruined_at")
        st["active_at"] = now.round
        apply_functions!(st, blueprint_for!(st))
        history!(st, "rebuilt")
        after_commit { sync_objective!(st, register: true) }
        publish(:construction_rebuilt, structure: st["id"])
        st
      end

      # -- taking down -----------------------------------------------------------------------------

      # What dismantling gives back: a share (the blueprint's `recover`,
      # else the policy's) of its materials, by its condition.
      def recoverable(st)
        bp = blueprint_for(st) or return {}
        pct = (bp["recover"] || policy("recover_percent")).to_f * (condition_of(st) / 100.0)
        all = Hash.new(0)
        Registry.stages_of(bp).each { |s| (s["materials"] || {}).each { |ref, n| all[ref] += n.to_i } }
        all.transform_values { |n| (n * pct / 100.0).floor }.select { |_, n| n.positive? }
      end

      def dismantle_refusal(st)
        return "#{st['name']} is protected." if st["protected"]

        busy = live_projects.find { |p| p["structure"] == st["id"] || p["host"] == st["id"] }
        return "#{busy['name']} is under way there: cancel it first." if busy
        return "#{st['name']} is being fought over." if objective_fought?(st)

        removal_refusal(st)
      end

      # Takes a structure down. `c` nil: the system (abandonment), which
      # recovers nothing.
      def dismantle!(c, st, why: nil)
        active!
        if c
          at_structure!(c, st)
          require!(c, st, "demolish")
        end
        (r = dismantle_refusal(st)) && raise(ValidationError, r)
        back = c ? recoverable(st) : {}
        back = back.transform_values { |n| [n, 500].min }
        back.each { |ref, n| world.spawn_allowed!(ref, n) }
        unit(st) do
          suspend_functions!(st, forget: true)
          remove_personnel!(st)
          remove_built!(st)
          drop_record!(@structures, st)
          reindex!
          audit!(:structure_dismantled, by: c, structure: st["id"], blueprint: st["blueprint"], owner: st["owner"], site: st["site"], why: why)
          publish(:construction_dismantled, structure: st["id"], blueprint: st["blueprint"], owner: st["owner"], site: st["site"], by: c,
                                            recovered: back, why: why)
          # (what comes back is made once the structure is gone for good)
          after_commit { back.each { |ref, n| n.times { world.spawn(ref, into: c, spawned_by: "construction_recovery") } } }
        end
        unregister_objective!(st)
        function_event(st, "removed", {})
        refresh_site_protocols(st["site"])
        back
      end

      # Gives a structure on open land to another owner.
      def transfer!(c, st, ref)
        own_access!(st)
        raise ValidationError, "Only the owner of #{st['name']} gives it away." unless staff?(c) || roles_of(c, st).include?("owner")

        kind = ref.split(":").first
        bp = blueprint_for(st)
        allowed = Array(bp&.dig("ownership", "owners")).map(&:to_s)
        raise ValidationError, "#{st['name']} can't belong to #{owner_name(ref)}." unless OWNER_KINDS.include?(kind) && (allowed.empty? || allowed.include?(kind))
        raise ValidationError, "#{owner_name(ref)} has as many structures as it may." if !staff?(c) && @owned[ref] >= policy("max_structures_per_owner").to_i

        change_owner!(st, ref, by: c, how: "transfer")
      end

      # A change of owner: the roles, guests, custom permissions and keys
      # of the old owner go with them.
      def change_owner!(st, ref, by: nil, how: "transfer")
        from = st["owner"]
        unit(st) do
          st["owner"] = ref
          st["co_owners"] = []
          st["roles"] = {}
          st["guests"] = {}
          st["perms"] = {}
          st["kv"] = st["kv"].to_i + 1
          st["keys"] = 0
          st["active_at"] = now.round
          st.delete("abandoned_at")
          history!(st, "owner", from: from, to: ref, how: how, by: actor_ref(by))
          audit!(:structure_owner, by: by, structure: st["id"], from: from, to: ref, how: how)
          publish(:construction_owner_changed, structure: st["id"], from: from, to: ref, how: how, by: by)
        end
        reindex!
        after_commit { sync_objective!(st, register: true) }
        st
      end

      # -- abandonment -----------------------------------------------------------------------------

      # Structures on open land whose owners have been away too long are
      # abandoned (anyone may enter; after a time anyone who could have
      # built one may claim it; with demolish_days, it is cleared away), so
      # nobody holds ground for ever by leaving.
      def abandonment_tick!
        days = policy("abandon_days").to_f
        return unless days.positive?

        t = now
        structures.each do |st|
          next if st["property"] || st["public"] || st["protected"] || st["owner"].to_s.start_with?("gov:")

          if abandoned?(st)
            dd = policy("demolish_days").to_f
            next unless dd.positive? && t - st["abandoned_at"].to_f >= dd * 86_400
            next if dismantle_refusal(st)

            guarded("construction demolish #{st['id']}") { dismantle!(nil, st, why: "abandoned") }
          elsif t - st["active_at"].to_f >= days * 86_400 && !live_projects.any? { |p| p["structure"] == st["id"] }
            st["abandoned_at"] = t.round
            open_doors!(st)
            history!(st, "abandoned")
            audit!(:structure_abandoned, by: nil, structure: st["id"], owner: st["owner"])
            publish(:construction_abandoned, structure: st["id"], owner: st["owner"])
          end
        end
      end

      def claim!(c, st)
        active!
        at_structure!(c, st)
        raise ValidationError, "#{st['name']} isn't abandoned." unless abandoned?(st)

        wait = st["abandoned_at"].to_f + (policy("claim_days").to_f * 86_400) - now
        raise ValidationError, "#{st['name']} can be claimed in #{(wait / 3600.0).ceil} hours." if wait.positive? && !staff?(c)

        ref = "c:#{c.id}"
        bp = blueprint_for(st)
        allowed = Array(bp&.dig("ownership", "owners")).map(&:to_s)
        raise ValidationError, "#{st['name']} isn't something you can own yourself." unless allowed.empty? || allowed.include?("c")
        raise ValidationError, "You have as many structures as you may." if !staff?(c) && @owned[ref] >= policy("max_structures_per_owner").to_i

        world_refusal!(c, bp, site_of(st)) if bp && site_of(st)
        change_owner!(st, ref, by: c, how: "claim")
      end

      # -- upkeep ----------------------------------------------------------------------------------

      def init_charges!(st, bp)
        st["charges"] ||= {}
        bp["decay"] ? st["decay_at"] = (now + (bp["decay"].fetch("every", 24).to_f * 3600)).round : st.delete("decay_at")
        %w[maintenance tax].each do |kind|
          spec = bp[kind]
          if spec
            st["charges"][kind] ||= { "due" => (now + (spec.fetch("every", 24).to_f * 3600)).round, "owed" => 0, "missed" => 0 }
          else
            st["charges"].delete(kind)
          end
        end
      end

      # Who pays a structure's upkeep: its property's account, a faction's
      # treasury, else its owner (their purse while they are away).
      def payer_of(st)
        if (p = property_of(st))
          return props.account(p)
        end
        kind, id = st["owner"].to_s.split(":", 2)
        return warfare.treasury_account(id) if kind == "faction" && warfare.active? && warfare.faction(id)

        props.payer_of(st["owner"])
      end

      # Maintenance and tax: each period once (its own operation id). An
      # unpaid charge past its grace costs durability (`decay`); upkeep in
      # materials comes from the structure's stock.
      def charges_tick!(st, bp)
        t = now
        %w[maintenance tax].each do |kind|
          spec = bp[kind] or next
          ch = (st["charges"] ||= {})[kind] ||= { "due" => (t + (spec.fetch("every", 24).to_f * 3600)).round, "owed" => 0, "missed" => 0 }
          every = spec.fetch("every", 24).to_f * 3600
          n = 0
          while ch["due"].to_f <= t && n < policy("max_catchup").to_i
            period = ch["due"].to_i
            charge_once!(st, kind, spec, ch, period)
            ch["due"] = (ch["due"].to_f + every).round
            n += 1
          end
          ch["due"] = (t + every).round if ch["due"].to_f <= t # (downtime beyond the catch-up is not charged)
          structure_dirty!(st) if n.positive?
        end
      end

      def charge_once!(st, kind, spec, ch, period)
        amount = spec["amount"].to_f.ceil
        cur = currency_at(site_of(st), spec["currency"])
        mats = (spec["materials"] || {}).to_h { |ref, q| [ref.to_s, q.to_i] }
        op = "construction:#{st['id']}:#{kind}:#{period}"
        paid = begin
          unit(st) do
            mats.each { |ref, q| raise ValidationError, "no #{ref}" if (st["stock"] || {})[ref].to_i < q }
            payer = payer_of(st)
            raise ValidationError, "unpaid" if amount.positive? && !eco.ledger.op_seen?(op) && !eco.can_pay?(payer, cur, amount)

            pay_away!(payer, cur, amount, spec["to"] || (kind == "tax" ? "territory" : nil), site_of(st), op, "construction_#{kind}", st) if amount.positive? && !eco.ledger.op_seen?(op)
            mats.each { |ref, q| st["stock"][ref] = st["stock"][ref].to_i - q }
          end
          true
        rescue ValidationError
          false
        end
        if paid
          ch["missed"] = 0
          publish(:construction_charge_paid, structure: st["id"], kind: kind, amount: amount)
        else
          ch["missed"] = ch["missed"].to_i + 1
          ch["owed"] = ch["owed"].to_i + amount
          grace = spec["grace"].to_f * 3600
          publish(:construction_charge_missed, structure: st["id"], kind: kind, amount: amount, missed: ch["missed"])
          damage!(st, spec["decay"].to_f, type: "neglect", source: kind) if spec["decay"].to_f.positive? && ch["missed"] * spec.fetch("every", 24).to_f * 3600 > grace
        end
      end

      # Wear, weather and hazards.
      def decay_tick!(st, bp)
        dc = bp["decay"] or return
        every = dc.fetch("every", 24).to_f * 3600
        st["decay_at"] ||= (now + every).round
        return if st["decay_at"].to_f > now

        st["decay_at"] = (now + every).round
        site = site_of(st) or return
        f = 1.0
        env = @engine.respond_to?(:environment) ? @engine.environment : nil
        if env
          w = YamiMUD.best_effort("construction: weather") { env.weather(site) }.to_s
          f *= (dc.dig("weather", w) || 1).to_f
          conds = YamiMUD.best_effort("construction: conditions") { env.conditions(site) } || {}
          conds.each_key { |k| f *= (dc.dig("conditions", k.to_s) || 1).to_f }
        end
        damage!(st, dc["amount"].to_f * f, type: "weather", source: "decay")
        structure_dirty!(st)
      end

      # Puts goods into a structure's stock (what its upkeep and its
      # production draw on). The units are used up.
      def supply!(c, st, proto, qty)
        active!
        at_structure!(c, st)
        require!(c, st, "use")
        bp = blueprint_for!(st)
        wanted = (bp.dig("maintenance", "materials") || {}).keys + (bp.dig("functions", "production", "inputs") || {}).keys
        raise ValidationError, "#{st['name']} has no use for #{proto_name(proto)}." unless wanted.map(&:to_s).include?(proto.to_s)

        have = props.free_materials(c, proto).sum { |i| Gear::ItemData.qty(i) }
        n = [qty.to_i, have].min
        raise ValidationError, "You carry no #{proto_name(proto)}." unless n.positive?

        unit(st) do
          take_cost!(c, st, { "materials" => { proto.to_s => n } }, "supply")
          (st["stock"] ||= {})[proto.to_s] = st["stock"][proto.to_s].to_i + n
        end
        touch_structure!(c, st)
        n
      end
    end
  end
end
