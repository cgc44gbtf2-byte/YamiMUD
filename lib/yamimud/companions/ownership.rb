# frozen_string_literal: true

module YamiMUD
  module Companions
    # Owners, limits, binding, transfers, release and temporary control
    # (mixed into Companions::System). A companion has one owner (or none);
    # nothing here ever copies a companion.
    module Ownership
      def capacity_group(c_or_template)
        t = c_or_template.is_a?(Gear::Def) ? c_or_template : template_of(c_or_template)
        cat = t && @defs.category(t["category"])
        (cat && (cat["capacity"] || cat.id)) || "default"
      end

      def max_active(group)
        m = policy("max_active") || {}
        return m[group].to_i if m.key?(group)

        cat = @defs.all(:category).values.find { |x| (x["capacity"] || x.id) == group && x["max_active"] }
        cat ? cat["max_active"].to_i : m.fetch("default", 2).to_i
      end

      # Whether an owner may take another of this template ([ok, why]).
      def may_own?(owner, template, active: true) = capacity_after(owner, gain: [[template, active]])

      # The one capacity check: what the owner would hold after an
      # operation. `gain`: new companions ([template, active]); `lose`:
      # companions that go; `change`: companions that stay but change
      # ({companion => {template:, active:}}). A limit is broken only if the
      # final state is over it *and* worse than now, so an owner already
      # over a limit (the policy changed) can still do what doesn't add to
      # it. Summoned (temporary) companions have their own limits and are
      # not counted. [ok, why]
      def capacity_after(owner, gain: [], lose: [], change: {})
        now = holdings(owner)
        after = now.reject { |_, _, c| lose.any? { |x| x.equal?(c) } }.map do |t, act, c|
          ch = change.find { |k, _| k.equal?(c) }&.last
          ch ? [ch[:template] || t, ch.key?(:active) ? ch[:active] : act, c] : [t, act, c]
        end
        after += gain.map { |t, act| [t, act, nil] }
        now, after = [now, after].map { |l| l.reject { |t, _, _| t.nil? || template_temporary?(t) } }
        worse = ->(a, b, limit) { a > limit && a > b }
        max = policy("max_owned").to_i
        return [false, "You can't keep more than #{max} companions."] if worse.(after.size, now.size, max)

        @defs.all(:category).each_value do |cat|
          next unless cat["max_owned"]

          a = after.count { |t, _, _| t["category"] == cat.id }
          b = now.count { |t, _, _| t["category"] == cat.id }
          return [false, "You can't keep more than #{cat['max_owned']} #{cat.name.to_s.downcase}."] if worse.(a, b, cat["max_owned"].to_i)
        end
        groups = (after + now).select { |_, act, _| act }.map { |t, _, _| capacity_group(t) }.uniq
        groups.each do |g|
          a = after.count { |t, act, _| act && capacity_group(t) == g }
          b = now.count { |t, act, _| act && capacity_group(t) == g }
          return [false, "You already have as many #{g} companions with you as you can (#{max_active(g)})."] if worse.(a, b, max_active(g))
        end
        [true, nil]
      end

      def check_capacity!(owner, **change)
        ok, why = capacity_after(owner, **change)
        raise ValidationError, why unless ok
      end

      # What an owner holds, for capacity: [template, active, companion].
      # A dead companion that can be brought back is still held: it keeps
      # its place (permanent death destroys the companion, so every dead
      # one here can return), and resurrecting it adds nothing.
      def holdings(owner)
        companions_of(owner).map { |c| [template_of(c), status(c) == "active", c] }
      end

      def template_temporary?(t) = @defs.category(t["category"])&.[]("temporary") == true

      # Makes an entity someone's companion (new or adopted), in the current
      # economy unit. `source` says how (tamed, hatched, quest:...).
      def make_companion!(e, owner, template, source:, personality: nil, stats: nil, status: "active", extra: {})
        raise ValidationError, "#{e.name} already belongs to someone." if companion?(e) && owner_id(e) && owner_id(e) != owner&.id

        guard(e)
        was_flag = e.flag?("companion")
        eco.on_rollback { e.clear_flag("companion") unless was_flag } if eco.in_unit?
        fresh = !companion?(e)
        data = fresh ? {} : cd(e)
        data["t"] = template.id
        data["o"] = owner&.id
        data["on"] = owner&.name
        data["s"] = status
        data["m"] ||= template["behavior"] || "defensive"
        data["p"] ||= personality || pick_personality(template)
        data["f"] = @defs.personality(data["p"])&.[]("follow") != false if data["f"].nil?
        data["lvl"] ||= 1
        data["xp"] ||= 0
        data["bd"] ||= 0.0
        data["born"] ||= wall_now.round
        data["ab"] = (Array(data["ab"]) | Array(template["starting"]))
        data["bound"] = true if template["bind"]
        data.merge!(extra)
        e.companion_data = data
        history!(e, source, owner)
        # (no longer a reset's: its reset may make another, and won't reclaim it)
        if e.respond_to?(:spawned_by) && e.spawned_by
          eco.in_unit? ? eco.after_commit { release_from_reset(e) } : release_from_reset(e)
        end
        rpg.ensure_stats(e) if rpg.enabled?
        apply_template_stats!(e, template, stats) if fresh
        index(e)
        start_care!(e) if fresh
        refresh(e)
        template_fx(e, nil, template) if fresh
        dirty(e)
        emit(:companion_acquired, companion: e, owner: owner, template: template.id, source: source.to_s)
        e
      end

      def release_from_reset(e)
        world.release_spawn(e)
        e.spawned_by = nil
        dirty(e)
      end

      def pick_personality(template)
        list = Array(template["personalities"])
        list.empty? ? nil : list[rng.rand(list.size)]
      end

      # Base statistics from the template: fixed, or rolled in a range.
      def apply_template_stats!(e, template, given = nil)
        return unless rpg.enabled? && rpg.block(e)

        (template["stats"] || {}).each do |stat, spec|
          next unless rpg.defs.stats.key?(stat.to_s)

          v = given&.[](stat.to_s) || (spec.is_a?(Array) ? spec[0].to_f + rng.rand * (spec[1].to_f - spec[0].to_f) : spec.to_f)
          set_base!(e, stat, v.round(2))
        end
      end

      # -- transfers -------------------------------------------------------------------------------

      def transferable?(c)
        t = template_of(c)
        return [false, "#{c.name} is bound to you."] if cd(c)["bound"]
        return [false, "#{c.name} can't change hands."] if t && t["transferable"] == false
        return [false, "#{c.name} can't change hands."] if category_of(c)&.[]("transferable") == false
        return [false, "A summoned companion belongs to its summoner alone."] if temporary?(c)
        return [false, "#{c.name} is fighting."] if combat.enabled? && combat.engaged?(c)

        [true, nil]
      end

      # Everything a change of hands needs, checked when it is offered and
      # again, inside the unit, when it is accepted: the giver still owns
      # it, both are in the world and together, it can still change hands
      # (not bound, summoned, fighting or untransferable), and the taker
      # has room for it.
      def transfer_check!(from, c, to)
        raise ValidationError, "The offer has lapsed." unless c.world && companion?(c) && owner_id(c) == from.id
        raise ValidationError, "You can't give a companion to yourself." if to.equal?(from)
        raise ValidationError, "#{from.name} isn't here." unless from.world && to.world && from.room && to.room.equal?(from.room)

        ok, why = transferable?(c)
        raise ValidationError, why unless ok

        ok, why = capacity_after(to, gain: [[template_of(c), status(c) == "active"]])
        raise ValidationError, why unless ok
      end

      # Offers a companion to someone here (for a price, or none); they
      # accept with accept_offer.
      def offer!(owner, c, to, price: nil, currency: nil)
        require_owner!(owner, c)
        transfer_check!(owner, c, to)

        @offers.delete_if { |_, o| o[:until] < wall_now }
        id = "o#{@stats[:offers] += 1}"
        @offers[id] = { companion: c, from: owner, to: to, price: price.to_f, cur: currency, until: wall_now + policy("offer_seconds").to_f }
        id
      end

      def offer_for(to) = @offers.find { |_, o| o[:to].equal?(to) && o[:until] >= wall_now }

      # Takes the offered companion: one unit (price paid, owner changed),
      # all or nothing.
      def accept_offer!(to, id = nil)
        id, o = id ? [id, @offers[id]] : offer_for(to)
        raise ValidationError, "Nobody is offering you a companion." unless o && o[:to].equal?(to) && o[:until] >= wall_now

        c = o[:companion]
        from = o[:from]
        @offers.delete(id)
        eco.atomic do
          transfer_check!(from, c, to) # (anything may have changed since it was offered)
          eco.charge(to, o[:cur], o[:price].ceil, to: from, sink: "companion trade", meta: { "companion" => c.id }) if o[:price].positive? && o[:cur]
          transfer!(c, to, how: o[:price].positive? ? "bought" : "given")
        end
        c
      end

      # The owner changes (guarded): the old owner's index loses it, the
      # new one's gains it; status and following settle where it is.
      def transfer!(c, to, how: "transferred")
        from = owner_id(c)
        guard_with_effects(c)
        end_sync!(c, reason: :transferred) # (on its old owner, before anything else changes)
        cancel_timer(c, :patrol)
        cancel_timer(c, :scout)
        unindex(c, from)
        cd(c)["o"] = to&.id
        cd(c)["on"] = to&.name
        cd(c)["f"] = false
        cd(c).delete("ctl")
        history!(c, how, to)
        index(c)
        refresh(c)
        dirty(c)
        emit(:companion_transferred, companion: c, from: from, owner: to, how: how)
      end

      # Lets a companion go: it becomes an ordinary creature again (or, a
      # summon, ends). Irreversible: commands ask for confirmation.
      def release!(owner, c)
        require_owner!(owner, c)
        raise ValidationError, "#{c.name} is bound to you and won't leave." if cd(c)["bound"] && template_of(c)&.[]("bind")

        if temporary?(c)
          dismiss_summon!(c, reason: :released)
          return c
        end
        guard_with_effects(c)
        end_sync!(c, reason: :released)
        stop_timers(c)
        unindex(c, owner.id)
        # (out of limbo or a stable's pens: released where its owner is, never left where nobody goes)
        away = c.room.nil? || c.room.equal?(limbo) || %w[stored stowed recovering dead].include?(status(c))
        if away && owner.room
          was_room = c.room
          place_with(c, owner)
          eco.on_rollback { world.move_actor(c, was_room, silent: true) if was_room && !c.room.equal?(was_room) } if eco.in_unit?
        end
        history!(c, "released", nil)
        c.companion_data = nil
        c.clear_flag("companion")
        %w[owner bond stage combat_behavior].each { |k| c[k] = nil }
        apply_passives(c) # (no longer a companion: its companion modifiers go; the guard's refresh puts them back if the unit fails)
        enable_npc_ai(c)
        mount_rights(c)
        dirty(c)
        emit(:companion_released, companion: c, owner: owner)
        c
      end

      # Someone else commands a companion for a while (a charm, a loan);
      # 0 seconds (or the owner) ends it. Its owner stays its owner.
      def control!(c, actor, seconds)
        guard(c)
        if seconds.to_f <= 0 || actor.id == owner_id(c)
          cd(c).delete("ctl")
        else
          cd(c)["ctl"] = { "id" => actor.id, "until" => (wall_now + seconds.to_f).round(1) }
          index(c)
        end
        dirty(c)
      end

      # A guard for operations that also stop timers or end effects: when
      # the unit fails, the data comes back (guard) and then its timers are
      # started again from it. (Undo runs newest first: this is registered
      # before the guard so it runs after it.)
      def guard_with_effects(c)
        return unless eco.in_unit?

        eco.on_rollback { resume_timers(c) if c.world && companion?(c) }
        guard(c)
      end

      def bind!(c)
        guard(c)
        cd(c)["bound"] = true
        dirty(c)
      end
    end
  end
end
