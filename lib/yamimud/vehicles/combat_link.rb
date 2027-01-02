# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Vehicles in the Universal Combat System (mixed into System, which
    # registers itself as a combat extension). There is no second combat
    # engine: a vehicle is a combatant like any other, with these answers:
    #
    #   vital_for      its vital resource (Hull), not Health
    #   stat_map       what a combat statistic means for it: its control
    #                  policy maps "reflexes" to its Responsiveness (and,
    #                  only if the policy names it, its pilot's Reflexes);
    #                  "strength" to Actuator Strength; a pilot's Strength,
    #                  Speed or Durability never count unless mapped
    #   scale_of       its scale's size
    #   damage_factor  weapon scale against target scale (explicit policy,
    #                  never absolute unless immune_ranks says so), and its
    #                  weapons power channel
    #   hit_bonus      bigger targets are easier to hit, locked ones too
    #   weapon_items   the weapons in its working hardpoints
    #   occupants / listeners, authorize? / max_channels (Occupancy)
    #   defeated       wrecked, not killed: occupants ejected or evacuated,
    #                  cargo kept or spilled by its damage policy
    #
    # Hits on a vehicle damage the components at the part hit (functional
    # degradation by the damage policy's thresholds) and reach occupants
    # only through the damage policy's occupant rules.
    module CombatLink
      def control_policy(v) = @defs.control(spec(v)&.[]("control"))
      def damage_def(v) = @defs.damage(spec(v)&.[]("damage"))

      # -- extension answers --------------------------------------------------------------------

      def vital_for(e)
        return nil unless controllable?(e) && !biological?(e)

        spec(e)["vital"] || policy("vital")
      end

      def stat_map(e)
        return nil unless controllable?(e)

        control_policy(e)&.[]("stats")
      end

      def scale_of(e)
        return nil unless controllable?(e)

        scale_def(e)&.[]("size")
      end

      def rank_of(e)
        if controllable?(e)
          scale_def(e)&.[]("rank").to_i
        else
          @defs.scale(policy("scale")["default"])&.[]("rank").to_i
        end
      end

      def weapon_rank(ctx)
        item = ctx.profile && ctx.profile["item"] && world.find(ctx.profile["item"])
        ws = item && component_data(item)["size"]
        return rank_of(ctx.combatant) unless ws

        # A component size names the scale it is made for (small arms on a mech
        # stay small arms).
        s = @defs.scale(ws) || @defs.scales.find { |x| x.id == ws }
        s ? s["rank"].to_i : rank_of(ctx.combatant)
      end

      def damage_factor(ctx)
        attacker = ctx.combatant
        target = ctx.target
        return nil unless controllable?(attacker) || controllable?(target)

        sp = policy("scale")
        diff = rank_of(target) - weapon_rank(ctx)
        f = 1.0
        if diff.positive?
          immune = sp["immune_ranks"].to_i
          return 0.0 if immune.positive? && diff >= immune

          f = [sp["down"].to_f**diff, sp["min_factor"].to_f].max
        elsif diff.negative?
          f = sp["up"].to_f**(-diff)
        end
        f *= channel_factor(attacker, "weapons") if controllable?(attacker) && !channels(attacker).empty?
        f
      end

      def hit_bonus(ctx)
        return nil unless controllable?(ctx.combatant) || controllable?(ctx.target)

        sp = policy("scale")
        diff = rank_of(ctx.target) - rank_of(ctx.combatant)
        b = (sp["hit_per_rank"].to_f * diff).clamp(-sp["hit_max"].to_f, sp["hit_max"].to_f)
        b += locked_bonus(ctx.combatant, ctx.target) if controllable?(ctx.combatant)
        b
      end

      # The weapons a vehicle can fight with: those in hardpoints that work
      # and are not disabled by damage.
      def weapon_items(e)
        return nil unless controllable?(e) && gear.enabled?

        off = Array(vd(e)["dhp"])
        list = installed(e).select do |item, keys|
          v = gear.view(item)
          v.weapon && v.functional && keys.none? { |k| off.include?(k) || off.include?(k.split(".").first) }
        end.keys
        list.empty? && biological?(e) ? nil : list
      end

      # Machines are not wounded (no bleeding, no broken bones): their
      # damage is component condition. Living mounts are.
      def injuries?(e) = controllable?(e) && !biological?(e) ? false : nil

      # The mount carrying a rider who fights in person: fleeing and
      # pursuing move the mount, with them on it.
      def carrier_of(e)
        v = !controllable?(e) && vehicle_of(e)
        v && combat.controlled(e).equal?(v) ? v : nil
      end

      # A living mount with someone on it fighting in person.
      def carried_rider?(m) = occupants_of(m).any? { |o| combat.controlled(o).equal?(m) && fights_in_person?(o, m) }

      # Combat extension: can this vehicle take that exit (fleeing,
      # pursuing)? The same checks as driving, without the cost.
      def exit_usable?(e, ex)
        e = carrier_of(e) || e
        return nil unless controllable?(e) && (e.is_a?(Vehicle) || carried_rider?(e))

        plan_step(e, ex.direction, check_cost: false, timing: false)
        true
      rescue ValidationError
        false
      end

      # Combat extension: a vehicle flees or pursues with everyone aboard.
      def move_combatant(e, dest, direction)
        e = carrier_of(e) || e
        return nil unless controllable?(e) && (e.is_a?(Vehicle) || carried_rider?(e))

        stop_route(e)
        relocate(e, dest, direction: direction)
        true
      end

      # A vehicle fighting someone in the same room breaks away by fleeing
      # (combat's rules), not by driving off.
      def melee_locked?(v)
        return false unless combat.enabled? && combat.engaged?(v)

        combat.opponents(v).any? { |o| o.room.equal?(v.room) && !combat.helpless?(o) }
      end

      # Combat costs of resources a machine doesn't have (stamina) don't
      # apply to it; nothing is taken from its pilot instead.
      def cost_applies?(e, res)
        return nil unless controllable?(e) && !biological?(e)

        rpg.block(e)&.has_resource?(res) ? nil : false
      end

      def occupants(e)
        return nil unless controllable?(e)

        occupants_of(e)
      end

      # Everyone aboard hears what happens to the vehicle.
      def listeners(e)
        return nil unless controllable?(e)

        occupants_of(e).select { |o| o.is_a?(Character) } + interior_rooms(e).flat_map(&:characters)
      end

      # -- damage --------------------------------------------------------------------------------

      def damage_applied(e)
        v = e[:target]
        return mount_hit(v, e) if v.is_a?(Mobile) && controllable?(v)
        return unless controllable?(v)

        o = e[:outcome]
        amount = e[:amount].to_f - shield_took(v)
        if amount >= 0.05
          damage_components(v, o&.part, amount, e)
          occupant_damage(v, amount, o, e)
        end
        evaluate_damage(v)
        mark(v)
      end

      # Components at the part hit lose condition (gear durability), by the
      # damage policy's share for that part.
      def damage_components(v, part, amount, _e)
        return unless part && gear.enabled?

        share = (damage_def(v)&.dig("parts", part, "share") || 0.5).to_f
        return unless share.positive?

        installed(v).each do |item, keys|
          next unless keys.any? { |k| gear.defs.slot(k.split(".").first)&.[]("part") == part }

          gear.degrade(item, (amount * share).round(3))
        rescue ValidationError
          nil
        end
      end

      # Occupant damage only through explicit rules: a hit on a cockpit
      # part, penetration past the hull, an impact (one hit of at least
      # impact_at of the hull's maximum: shock), less each position's
      # protection and restraints.
      def occupant_damage(v, amount, o, e)
        pol = policy("occupants").merge(damage_def(v)&.[]("occupants") || {})
        list = occupants_by_position(v)
        list = list.merge("__inside" => interior_rooms(v).flat_map(&:actors).reject { |a| @aboard[a] }) if interior_of(v)
        return if list.values.flatten.empty?

        cockpit = Array(pol["cockpit_parts"] || %w[cockpit]).include?(o&.part.to_s)
        maxh = (vid = vital_for(v)) && rpg.resource_max(v, vid).to_f
        impact = maxh && maxh.positive? && amount >= pol["impact_at"].to_f * maxh
        res = pol["resource"].to_s
        list.each do |pos, people|
          p = pos == "__inside" ? {} : (position(v, pos) || {})
          protection = (p["protection"] || pol["protection"]).to_f.clamp(0.0, 1.0)
          share = pol["penetration"].to_f
          share += pol["cockpit"].to_f if cockpit && (p["room"].nil? || pos != "__inside")
          share += pol["impact"].to_f * (p["restraint"] ? 0.5 : 1.0) if impact
          share += pol["decompression"].to_f if pos == "__inside" && o&.part.to_s == "hull"
          base = amount * share * (1.0 - protection)
          people.each do |person|
            next unless rpg.resources? && rpg.block(person)&.has_resource?(res)

            dmg = formula(:occupant_damage, base, v, person, o).to_f
            next unless dmg >= 0.5

            # Once per hit and person; a hit without an act (a collision) is new each time.
            key = e[:act] ? "#{combat.op_prefix}#{e[:act].id}#{e[:hit]}" : YamiMUD::ID.generate("x")
            op = "occ#{key}#{v.id}#{person.id}".gsub(/[^a-zA-Z0-9]/, "")[0, 60]
            rpg.atomic(reason: :damage, op_id: op) { |x| x.on(person).consume(res, dmg.round(1), partial: true) }
            styled(person, "{!vehicle} {@dmg_in}The blow to #{v.name} hurts you (#{dmg.round})!{x}") if person.is_a?(Character)
            @stats[:occupant_hits] += 1
            combat.check_defeat(person, by: e[:act]&.actor, act: e[:act]) if combat.enabled?
          rescue RPG::ResourceService::DuplicateOperation
            nil
          end
          if impact && !p["restraint"] && biological?(v) && pos != "__inside"
            people.each { |person| YamiMUD.best_effort("vehicles: eject on wreck") { eject(person, reason: :thrown) } }
          end
        end
      end

      # A living mount hit hard may panic and throw its rider (Behavior).
      def mount_hit(v, e)
        mount_frightened(v, e[:amount].to_f) if respond_to?(:mount_frightened)
      end

      # Damage policy thresholds by the condition of the components at each
      # part: disabled capabilities and hardpoints, mobility kept, sensor
      # strength, leaks, states. Evaluated when something changes, never
      # per tick.
      def evaluate_damage(v)
        d = damage_def(v) or return
        dis = []
        dhp = []
        mob = 1.0
        sen = 1.0
        leaks = {}
        want = []
        msgs = []
        before = Array(vd(v)["dfx"])
        was_disabled = Array(vd(v)["dis"]) + Array(vd(v)["dhp"]).map { |x| "#{x} weapons" }
        active = []
        (d["parts"] || {}).each do |part, spec|
          pct = part_condition(v, part)
          Array(spec["effects"]).each_with_index do |fx, i|
            next unless pct <= fx["below"].to_f

            key = "#{part}:#{i}"
            active << key
            dis.concat(Array(fx["disable"]))
            dhp.concat(Array(fx["weapons"]))
            mob = [mob, fx["mobility"].to_f].min if fx.key?("mobility")
            sen = [sen, fx["sensors"].to_f].min if fx.key?("sensors")
            (fx["leak"] || {}).each { |r, n| leaks[r] = leaks[r].to_f + n.to_f }
            want << fx["state"] if fx["state"]
            msgs << fx["message"] if fx["message"] && !before.include?(key)
          end
        end
        h = vd(v)
        dis.empty? ? h.delete("dis") : h["dis"] = dis.uniq
        dhp.empty? ? h.delete("dhp") : h["dhp"] = dhp.uniq
        mob >= 1.0 ? h.delete("mob") : h["mob"] = mob.round(3)
        sen >= 1.0 ? h.delete("sen") : h["sen"] = sen.round(3)
        leaks.empty? ? h.delete("leak") : h["leak"] = leaks
        active.empty? ? h.delete("dfx") : h["dfx"] = active
        now_disabled = dis.uniq + dhp.uniq.map { |x| "#{x} weapons" }
        system_notice(v, msgs, now_disabled - was_disabled, was_disabled - now_disabled)
        all_fx_states = (d["parts"] || {}).values.flat_map { |s| Array(s["effects"]).filter_map { |x| x["state"] } }.uniq
        all_fx_states.each do |st|
          if want.include?(st)
            set_state(v, st) unless state?(v, st)
          elsif state?(v, st)
            clear_state(v, st)
          end
        end
        schedule_power_tick(v) if !leaks.empty? && !@powered[v] && !biological?(v)
        dirty(v, soft: true)
      end

      # Damage to a machine's systems, told to its crew as one
      # block: what the damage policy says happened, the systems it took
      # offline (a shield's failure called out), and systems back online.
      # Only what evaluate_damage found: words for its state, never more.
      def system_notice(v, msgs, lost, back)
        return if msgs.empty? && lost.empty? && back.empty?

        lines = []
        unless msgs.empty? && lost.empty?
          lines << "{!vehicle} {@vehicle}SYSTEM DAMAGE — #{ANSI.strip(v.name.to_s).upcase}{x}"
          msgs.each { |m| lines << "  {@dmg_in}#{m}{x}" }
          lines << "  {@warn}Shields have failed!{x}" if lost.any? { |x| x.to_s.match?(/shield/) }
          lines << "  {@bad}Offline: #{lost.map { |x| x.to_s.tr('_', ' ') }.join(', ')}{x}" unless lost.empty?
        end
        lines << "{!vehicle} {@good}Back online: #{back.map { |x| x.to_s.tr('_', ' ') }.join(', ')}{x}" unless back.empty?
        text = lines.join("\n")
        to = audience(v)
        c = controller(v)
        to << c if c.is_a?(Character) && !to.include?(c)
        to.each { |p| styled(p, text) }
      end

      # Combat-styled text for one reader (roles, marks), or plain without combat.
      def styled(person, text)
        cs = @engine.combat
        if cs.respond_to?(:deliver) && cs.enabled?
          cs.deliver(person, text, nil)
        else
          person.send_text(text.gsub(/\{![a-z_]+\} ?/, "").gsub(/\{@[a-z_]+\}/, ""))
        end
      end

      # 0..100: the condition of the components covering a part (the
      # worst one), 100 when none.
      def part_condition(v, part)
        return 100.0 unless gear.enabled?

        worst = 100.0
        installed(v).each do |item, keys|
          next unless keys.any? { |k| gear.defs.slot(k.split(".").first)&.[]("part") == part }

          view = gear.view(item)
          pct = view.functional ? (view.max_durability ? 100.0 * view.durability.to_f / [view.max_durability.to_f, 0.001].max : 100.0) : 0.0
          worst = pct if pct < worst
        end
        worst
      end

      # -- destruction ---------------------------------------------------------------------------

      def destroyed?(v) = vd(v)["wreck"] == true

      # Combat extension: hull at zero. A mechanical vehicle is wrecked (it
      # stays, as a wreck, unless its policy says otherwise); a living
      # mount dies like any NPC (combat's death policy), throwing its
      # riders first.
      def defeated(e, by, act)
        return nil unless controllable?(e)

        if biological?(e)
          occupants_of(e).each { |o| refused_then(-> { eject(o, reason: :thrown) }) { leave(o, reason: :mount_down) } }
          return nil
        end
        wreck!(e, by: by, act: act)
        true
      end

      def wreck!(v, by: nil, act: nil)
        return if destroyed?(v)

        pol = damage_def(v)&.[]("destroy") || {}
        vd(v)["wreck"] = true
        stop_route(v)
        power_off(v, reason: :destroyed, quiet: true) if vd(v)["on"]
        set_state(v, "destroyed", quiet: true) if @defs.state("destroyed")
        v.room&.contents&.each { |p| styled(p, "{!defeat} {@defeat}#{v.name} is wrecked!{x}") if p.is_a?(Character) } # (1.0.12)
        interior_rooms(v).each { |r| r.contents.each { |p| styled(p, "{!defeat} {@defeat}#{v.name} is wrecked!{x}") if p.is_a?(Character) } } if interior_of(v)
        occupants_of(v).each do |o|
          if pol["eject"] != false && position(v, position_of(o).to_s)&.[]("eject")
            refused_then(-> { eject(o) }) { leave(o, reason: :wrecked) }
          else
            leave(o, reason: :wrecked, out: true)
          end
        end
        # Those inside get out (the wreck's interior is unsafe).
        dispose_interior(v) if interior_of(v) && pol["keep_interior"] != true
        case pol["cargo"]
        when "drop" then cargo_items(v).each { |i| i.move_to(v.room) }
        when "destroy" then cargo_items(v).each { |i| world.destroy(i) }
        end
        untow(v) if vd(v)["tow"]
        if (by_id = vd(v)["towed_by"]) && (t = vehicle(by_id))
          untow(t)
        end
        own_h(v)["abandoned"] = true if pol["abandon"] == true
        history!(v, by || "combat", "wrecked")
        Log.audit("VEHICLE wrecked #{v.id} by #{by&.id}")
        @stats[:wrecked] += 1
        publish(:destroyed, vehicle: v, by: by, controller: by && combat.controller_of(by), act: act)
        if pol["remove"] == true
          world.destroy(v)
        else
          dirty(v)
          mark(v)
        end
      end

      # Staff restore: resources full, components mended, wreck cleared.
      def staff_restore(v, by: nil)
        h = vd(v)
        %w[wreck dis dhp mob sen leak dfx].each { |k| h.delete(k) }
        clear_state(v, "destroyed", quiet: true) if state?(v, "destroyed")
        if rpg.resources? && (blk = rpg.block(v))
          blk.resource_ids.each { |r| rpg.restore(v, r, rpg.resource_max(v, r).to_f, reason: :staff) }
        end
        installed(v).each_key do |i|
          view = gear.view(i)
          next unless view.max_durability

          gear.change_item(i) { |g| g.delete("dur") }
        end
        evaluate_damage(v)
        prepare(v) if interior_def(v) && !interior_of(v)
        @engine.environs.refitted(v)
        history!(v, by || "staff", "restored")
        dirty(v)
        mark(v)
        v
      end

      # -- attacks on vehicle terms ---------------------------------------------------------------

      # A gunner (or the pilot) fires a hardpoint weapon at a target. The
      # weapon's channel is its slot: each turret works independently.
      def gun(actor, target, hardpoint: nil, part: nil)
        v = vehicle_of(actor) || vd_remote_of(actor) or raise ValidationError, "You aren't crewing anything."
        raise ValidationError, "Combat is not enabled here." unless combat.enabled?

        weapons = installed(v).select { |i, _| gear.view(i).weapon && gear.view(i).functional }
        raise ValidationError, "#{v.name} has no working weapons." if weapons.empty?

        if (why = restriction(v, "attack") || restriction(v, "gunner"))
          raise ValidationError, "#{v.name} can't fire: #{why}."
        end
        item, keys = if hardpoint
                       weapons.find { |i, ks| ks.any? { |k| k == hardpoint || k.start_with?(hardpoint) } || i.matches?(hardpoint) }
                     else
                       # A free weapon this position works (two gunners: two turrets).
                       mine = weapons.select { |_, ks| authorize?(actor, v, ks.first) }
                       mine.find { |_, ks| !combat.fighter(v).channel_busy?(ks.first) } || mine.first
                     end
        raise ValidationError, "No such weapon on #{v.name}." unless item

        channel = keys.first
        raise ValidationError, "That weapon is disabled." if Array(vd(v)["dhp"]).any? { |h| channel == h || channel.start_with?(h) }
        raise ValidationError, "You can't work that weapon from your position." unless authorize?(actor, v, channel)

        prof = gear.view(item).weapon["profiles"] || {}
        ranged = prof.values.any? { |p| p["range"] || p["ammo"] || p["rooms"] }
        action = ranged ? (combat.defs.actions_in("ranged_attack").first&.id || "shoot") : combat.policy("basic_action")
        combat.engage(v, target) unless combat.hostile?(v, target)
        combat.act(actor, action, target: target, as: v, item: item, data: part ? { part: part } : nil,
                                  channel: controller(v).equal?(actor) && !hardpoint ? nil : channel)
      end

      # Ramming: a collision. Both take damage from the attacker's mass and
      # speed (collision policy), through the normal damage pipeline as a
      # "ram" action when combat defines one, else directly.
      def ram(actor, v, target)
        raise ValidationError, "#{target.respond_to?(:pn) ? target.pn : target.name} isn't here." unless target.room.equal?(v.room)
        raise ValidationError, "#{v.name} can't ram while #{restriction(v, 'move')}." if restriction(v, "move")

        if combat.enabled? && (d = combat.defs.action("ram"))
          combat.engage(v, target) unless combat.hostile?(v, target)
          return combat.act(actor, d, target: target, as: v)
        end
        cp = policy("collision").merge(damage_def(v)&.[]("collision") || {})
        mass = engineering(v)["mass"]
        speed = [(vd(v)["spd"] || 0.3).to_f, 0.3].max
        dmg = (cp["damage"].to_f * speed * Math.sqrt(mass / cp["mass_ref"].to_f) * 10).round(1)
        hit = lambda do |who, n|
          r = controllable?(who) && !biological?(who) ? vital_for(who) : (combat.enabled? ? combat.vital_id(who) : "health")
          next unless rpg.resources? && rpg.block(who)&.has_resource?(r)

          rpg.consume(who, r, n, partial: true, reason: :collision)
        end
        hit.call(target, dmg)
        hit.call(v, (dmg * cp["self"].to_f).round(1))
        tell_room_of(v, "{red}#{v.name} rams #{(target.respond_to?(:pn) ? target.pn : target.name)}!{x}")
        publish(:rammed, vehicle: v, target: target, damage: dmg, actor: actor)
        [combat.check_defeat(target, by: v, act: nil), combat.check_defeat(v, by: target, act: nil)] if combat.enabled?
        dmg
      end

      # Boarding action: from a vehicle docked alongside (same room), into
      # another's interior through its hatch, fighting whoever holds it.
      def board_hostile(actor, target_vehicle)
        raise ValidationError, "#{target_vehicle.name} has no way in." unless hatch_room(target_vehicle)

        mine = vehicle_of_room(actor.room) || vehicle_of(actor)
        near = mine ? mine.room.equal?(target_vehicle.room) : actor.room.equal?(target_vehicle.room)
        raise ValidationError, "#{target_vehicle.name} isn't alongside." unless near

        hatch = hatch_room(target_vehicle)
        leave(actor, reason: :boarding, out: false, silent: true) if @aboard[actor]
        world.move_actor(actor, hatch, silent: true)
        hatch.broadcast("{red}#{actor.pn} forces the hatch and boards!{x}", except: actor)
        actor.send_text(Commands::Views.arrival(hatch, actor, engine: @engine)) if actor.is_a?(Character)
        publish(:boarded_hostile, actor: actor, vehicle: target_vehicle)
        hatch
      end
    end
  end
end
