# frozen_string_literal: true

module YamiMUD
  module Companions
    # How companions are gained (mixed into Companions::System): taming
    # (trust built over attempts that take time and can be interrupted),
    # capture, hatching eggs, buying, recruiting, contracts with wages,
    # rescue, crafting and manufacture, quests and staff grants. Every
    # acquisition is one economy unit: costs, consumed items and the new
    # companion stand or fall together, and its events follow the commit.
    module Acquisition
      INTERRUPTS = %w[move combat damage].freeze

      def acquisitions(method) = @defs.all(:acquisition).values.select { |a| a["method"] == method.to_s }

      # The acquisition a method offers for this target or template.
      def acquisition_for(method, target: nil, template: nil)
        acquisitions(method).find do |a|
          next Array(a["templates"]).include?(template.to_s) if template

          protos = Array(a["targets"])
          protos.empty? ? template_for_target(a, target) : protos.include?(target.proto_id.to_s)
        end
      end

      def template_for_target(acq, target)
        list = Array(acq["templates"]).filter_map { |id| @defs.template(id) }
        return list.first unless target

        list.find { |t| Array(t["species"]).include?(target.proto_id.to_s) } ||
          (Array(acq["targets"]).include?(target.proto_id.to_s) ? list.first : nil)
      end

      def trust_of(target, actor) = (@attempts[target] || {}).dig(:trust, actor.id).to_f

      def check_acquire!(actor, acq, template, target: nil)
        raise ValidationError, "Companions are not available here." unless active?
        raise ValidationError, "Companions can't keep companions of their own." if companion?(actor)

        ok, why = check_req(acq["requires"], actor, actor: actor, target: target)
        raise ValidationError, "You can't: #{why}." unless ok
        ok, why = check_req(template["acquire"], actor, actor: actor, target: target)
        raise ValidationError, "You can't: #{why}." unless ok
        Array(acq["tools"]).each do |proto|
          raise ValidationError, "You need #{world.prototype(proto)&.data&.[]('name') || proto}." if carried_qty(actor, proto) < 1
        end
        if target
          ok, why = check_req(acq["target_requires"], target, actor: actor, target: target)
          raise ValidationError, "Not yet: #{why}." unless ok
        end
        if acq["environment"]
          ok, why = check_req(acq["environment"], actor, actor: actor)
          raise ValidationError, "Not here: #{why}." unless ok
        end
        ok, why = may_own?(actor, template)
        raise ValidationError, why unless ok
      end

      # -- taming and capture -----------------------------------------------------------------------

      # One taming attempt: it takes `duration` seconds (interrupted by
      # moving, fighting or harm); success adds trust, and when trust is
      # enough the creature is the actor's. Bait is offered (consumed) with
      # each attempt.
      def tame!(actor, target, method: "tame")
        raise ValidationError, "You don't see that here." unless target&.room.equal?(actor.room)
        raise ValidationError, "#{target.name} already has an owner." if companion?(target)
        raise ValidationError, "You are already trying." if attempt_of(actor)

        acq = acquisition_for(method, target: target) or raise ValidationError, "#{target.name} can't be #{method == 'capture' ? 'captured' : 'tamed'}."
        template = template_for_target(acq, target) or raise ValidationError, "#{target.name} can't be #{method}d."
        check_acquire!(actor, acq, template, target: target)
        if (bait = Array(acq["bait"])).any? && bait.none? { |p| carried_qty(actor, p).positive? }
          raise ValidationError, "You need something to offer: #{bait.map { |p| world.prototype(p)&.data&.[]('name') || p }.join(' or ')}."
        end
        dur = acq["duration"].to_f
        a = { actor: actor, target: target, acq: acq, template: template, method: method, room: actor.room }
        (@attempts[target] ||= { trust: {} })[:by] ||= {}
        @attempts[target][:by][actor.id] = a
        @stats[:attempts] += 1
        if dur.positive?
          tell(actor, method == "capture" ? "You close in on #{target.name}..." : "You slowly approach #{target.name}, hand outstretched...")
          a[:task] = @engine.scheduler.after(dur, owner: :companions, name: "companion.#{method}") { finish_attempt(a) }
        else
          finish_attempt(a)
        end
        a
      end

      def attempt_of(actor)
        @attempts.each_value { |h| (a = h[:by]&.[](actor.id)) && (return a) }
        nil
      end

      # The attempt stops (moved, fought, hurt) without a result.
      def interrupt(actor_or_target, why)
        if (h = @attempts[actor_or_target]) && h[:by]
          h[:by].values.dup.each { |a| interrupted!(a, why) }
        end
        if (a = attempt_of(actor_or_target))
          interrupted!(a, why)
        end
      end

      def interrupted!(a, why)
        kinds = Array(a[:acq]["interrupt"]).then { |l| l.empty? ? INTERRUPTS : l }
        return unless kinds.include?(why.to_s)

        a[:task]&.cancel!
        @attempts[a[:target]]&.[](:by)&.delete(a[:actor].id)
        @stats[:interrupted] += 1
        tell(a[:actor], "Your attempt on #{a[:target].name} is interrupted.")
      end

      def finish_attempt(a)
        actor = a[:actor]
        target = a[:target]
        acq = a[:acq]
        h = @attempts[target]
        h&.[](:by)&.delete(actor.id)
        return unless actor.world && target.world && target.room.equal?(actor.room) && !companion?(target)

        begin
          check_acquire!(actor, acq, a[:template], target: target)
        rescue ValidationError => e
          return tell(actor, e.message)
        end
        chance = acq["chance"].nil? ? 1.0 : acq["chance"].to_f
        (acq["skill"] || {}).each { |stat, k| chance += rpg.value(actor, stat).to_f * k.to_f if rpg.enabled? }
        chance += personality_bias(target)
        chance = chance.clamp(0.0, 1.0)
        success = rng.rand < chance
        done = nil
        eco.atomic do
          if (bait = Array(acq["bait"]).find { |p| carried_qty(actor, p).positive? })
            consume_items!(actor, bait, 1)
          end
          Array(acq["tools"]).each { |p| consume_items!(actor, p, 1) } if a[:method] == "capture" && acq["retain"] != true
          pay!(actor, acq["costs"], meta: { "companion" => target.id })
          next unless success

          need = acq.dig("trust", "needed")
          if need
            trust = (h ||= (@attempts[target] = { trust: {} }))[:trust]
            was = trust[actor.id].to_f
            trust[actor.id] = was + (acq.dig("trust", "gain") || 1).to_f
            eco.on_rollback { trust[actor.id] = was }
            next if trust[actor.id] < need.to_f
          end
          done = make_companion!(target, actor, a[:template], source: a[:method] == "capture" ? "captured" : "tamed")
          emit(:companion_tamed, companion: target, owner: actor, method: a[:method])
        end
        if done
          @attempts.delete(target)
          @stats[:tamed] += 1
          tell(actor, a[:method] == "capture" ? "You have captured #{target.name}!" : "#{target.name} accepts you. It is yours now.")
          actor.room.broadcast("#{actor.name} has won over #{target.name}.", except: actor) if actor.room.respond_to?(:broadcast)
        elsif success
          tell(actor, "#{target.name} trusts you a little more.")
        else
          attempt_failed(a)
        end
      rescue ValidationError => e
        tell(actor, e.message)
      end

      def personality_bias(target) = target["tame_bias"].to_f

      def attempt_failed(a)
        f = a[:acq]["failure"] || {}
        actor = a[:actor]
        target = a[:target]
        @stats[:failed] += 1
        if (n = f["trust_loss"]) && (t = @attempts[target]&.[](:trust))
          t[actor.id] = [t[actor.id].to_f - n.to_f, 0.0].max
        end
        tell(actor, f["message"] || "#{target.name} shies away from you.")
        if f["hostile"] && combat.enabled?
          YamiMUD.best_effort("companions: hostile") do
            combat.engage(target, actor)
            combat.fighter(target).auto = true
            combat.kick_auto(target)
          end
        end
      end

      # -- eggs ----------------------------------------------------------------------------------------

      # An egg's acquisition (by its prototype), or the breeding data an
      # egg carries (item["egg"]).
      def egg_info(item)
        if (d = item["egg"]).is_a?(Hash) && @defs.template(d["template"])
          return [d, @defs.template(d["template"]), d["incubation"].to_f]
        end
        acq = acquisitions("hatch").find { |a| a["egg"] == item.proto_id } or return nil
        t = @defs.template(Array(acq["templates"]).first) or return nil
        [acq, t, acq["incubation"].to_f]
      end

      def egg?(item) = !egg_info(item).nil?

      # Starts incubating (the egg is warmed by whoever carries it), or
      # hatches it when the time has come: the egg is consumed and the
      # companion born in one unit, so an egg hatches exactly once.
      def hatch!(actor, item)
        info = egg_info(item) or raise ValidationError, "That isn't an egg that will hatch."
        raise ValidationError, "You must be carrying it." unless item.location.equal?(actor)

        src, template, incubation = info
        acq = src.is_a?(Gear::Def) ? src : nil
        if item["hatch_at"].nil?
          incubating = actor.items.count { |i| i["hatch_at"] && i["hatch_by"] == actor.id }
          raise ValidationError, "You can't keep more than #{policy('max_eggs')} eggs warm." if incubating >= policy("max_eggs").to_i
          check_acquire!(actor, acq, template) if acq

          item["hatch_at"] = (wall_now + incubation).round
          item["hatch_by"] = actor.id
          dirty(item)
          return [:incubating, incubation]
        end
        left = item["hatch_at"].to_f - wall_now
        return [:waiting, left] if left.positive?

        check_acquire!(actor, acq, template) if acq
        ok, why = may_own?(actor, template)
        raise ValidationError, why unless ok

        born = nil
        eco.atomic do
          raise ValidationError, "That egg has already hatched." unless item.world && item.location.equal?(actor)

          eco.set_aside(item, 1)
          pay!(actor, acq["costs"]) if acq
          proto = template["proto"] or raise ValidationError, "Nothing can hatch from this (no prototype)."
          born = spawn_entity(proto, actor.room)
          d = item["egg"].is_a?(Hash) ? item["egg"] : {}
          born = make_companion!(born, actor, template, source: "hatched", stats: d["stats"],
                                                        extra: { "gen" => d["gen"].to_i.clamp(0, 1000), "parents" => d["parents"] }.compact)
          Array(d["abilities"]).each { |ab| learn_quietly(born, ab) }
          emit(:companion_hatched, companion: born, owner: actor, egg: item.proto_id)
        end
        @stats[:hatched] += 1
        [:hatched, born]
      end

      # -- buying, recruiting, contracts, rescue, building ----------------------------------------------

      def buy!(actor, word)
        acq, t = offer_here(actor, %w[purchase craft manufacture], word)
        raise ValidationError, "Nobody here offers that." unless acq

        seller = npc_here(actor, acq["npcs"])
        if %w[craft manufacture].include?(acq["method"]) && acq["station"] && !actor.room.flag?(acq["station"])
          raise ValidationError, "You need a proper place to build that (#{acq['station']})."
        end
        check_acquire!(actor, acq, t)
        made = nil
        eco.atomic do
          pay!(actor, acq["costs"], payee: payee_for(seller), sink: "companion #{acq['method']}", meta: { "template" => t.id })
          proto = t["proto"] or raise ValidationError, "#{t.name} has no prototype to make."
          made = make_companion!(spawn_entity(proto, actor.room), actor, t, source: acq["method"] == "purchase" ? "bought" : acq["method"])
        end
        @stats[:bought] += 1
        made
      end

      # Offers here (by sellers present, or stations) for a word.
      def offer_here(actor, methods, word = nil)
        list = methods.flat_map { |m| acquisitions(m) }.select do |a|
          Array(a["npcs"]).empty? ? %w[craft manufacture].include?(a["method"]) : npc_here(actor, a["npcs"])
        end
        pairs = list.flat_map { |a| Array(a["templates"]).filter_map { |id| (t = @defs.template(id)) && [a, t] } }
        return pairs if word.nil?

        w = word.to_s.downcase.strip
        pairs.find { |_, t| t.id == w || t.name.to_s.downcase == w } || pairs.find { |_, t| t.name.to_s.downcase.include?(w) || t.id.start_with?(w) }
      end

      # Recruits an NPC here (recruit, contract, rescue): it joins as it is.
      def recruit!(actor, target)
        raise ValidationError, "You don't see that here." unless target&.room.equal?(actor.room)
        raise ValidationError, "#{target.name} already serves someone." if companion?(target)

        acq = %w[recruit contract rescue].lazy.map { |m| acquisition_for(m, target: target) }.find(&:itself)
        raise ValidationError, "#{target.name} won't join you." unless acq

        t = template_for_target(acq, target) or raise ValidationError, "#{target.name} won't join you."
        check_acquire!(actor, acq, t, target: target)
        joined = nil
        eco.atomic do
          pay!(actor, acq["costs"], meta: { "companion" => target.id })
          extra = {}
          if (w = acq["wage"])
            extra["wage"] = { "cur" => w["currency"], "n" => w["amount"].to_f, "every" => (w["every"] || 3600).to_f,
                              "next" => (wall_now + (w["every"] || 3600).to_f).round }
          end
          joined = make_companion!(target, actor, t, source: acq["method"] == "contract" ? "hired" : acq["method"] + "d", extra: extra)
        end
        schedule_wage(joined)
        @stats[:recruited] += 1
        joined
      end

      # A companion from anywhere (quest rewards, scripts, staff): spawned
      # with its owner. Raises if the owner can't take it.
      def grant!(owner, template_id, source: "quest", room: owner.room)
        t = @defs.template(template_id) or raise ValidationError, "No such companion template: #{template_id}"
        ok, why = may_own?(owner, t)
        raise ValidationError, why unless ok
        raise ValidationError, "#{t.name} has no prototype." unless t["proto"]

        made = nil
        eco.atomic { made = make_companion!(spawn_entity(t["proto"], room), owner, t, source: source) }
        made
      end

      # -- wages -----------------------------------------------------------------------------------------

      def schedule_wage(c)
        w = c && cd(c)["wage"] or return
        timer(c, :wage, [w["next"].to_f - wall_now, 1.0].max) { pay_wage(c) }
      end

      # A hireling is paid each period from its owner's purse; unpaid, it leaves.
      def pay_wage(c)
        w = cd(c)["wage"] or return
        owner = owner_of(c)
        paid = owner && YamiMUD.best_effort("companions: wage") do
          eco.atomic { eco.charge(owner, w["cur"], w["n"].ceil, sink: "companion wages", meta: { "companion" => c.id }) }
          true
        end
        if paid
          w["next"] = (wall_now + w["every"].to_f).round
          dirty(c)
          schedule_wage(c)
        elsif owner
          tell(owner, "#{c.name} has not been paid and leaves your service.")
          release!(owner, c)
        else
          w["next"] = (wall_now + w["every"].to_f).round # (owners away owe nothing while away)
          schedule_wage(c)
        end
      rescue ValidationError
        owner && release!(owner, c)
      end
    end
  end
end
