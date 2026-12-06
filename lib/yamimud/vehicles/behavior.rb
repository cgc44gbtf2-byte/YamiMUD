# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Living mounts (mixed into System). A mount stays an NPC: its needs,
    # mind and routines are the NPC systems', and when nobody rides it, it
    # does as it pleases. Its mount behaviour (mount_behavior) adds:
    #
    #   "mount": {"trust": 0-100, "loyalty": 0-100, "fear": 0-100,
    #             "tamed": ref, "fed": wall time, "train": 0-100, "tt": last taming try}
    #
    # Taming makes it the tamer's (an ownership, like any vehicle's).
    # Feeding and riding build trust and loyalty; hunger (its "hunger"
    # resource low), fatigue (its "fatigue" resource low), fear and a
    # rider's lack of riding proficiency make it refuse orders; enough fear
    # makes it panic and throw an unrestrained rider. Cooperation is a
    # chance from these, its temperament and training; the rider's
    # statistics count only through the control policy's "cooperation"
    # weights. They never become the mount's.
    module Behavior
      TEMPERAMENT = { "calm" => 0.5, "steady" => 0.75, "nervous" => 1.25, "wild" => 1.6, "aggressive" => 1.4 }.freeze

      def behavior_def(v) = @defs.behavior(spec(v)&.[]("behavior"))

      def mount_state(v)
        h = vd(v)["mount"]
        return h if h

        d = behavior_def(v)
        vd(v)["mount"] = { "trust" => (d&.dig("trust", "start") || 20).to_f, "loyalty" => (d&.dig("loyalty", "start") || 0).to_f,
                           "fear" => 0.0, "train" => (d&.dig("training", "start") || 0).to_f }
      end

      # Ridden, driven, crewing, or held at the controls: the NPC systems
      # leave it to its rider (Brain, routines).
      def held?(npc)
        return false unless enabled?
        return true if @aboard[npc]
        return false unless npc.vehicle_data?

        !vd(npc)["ctl"].nil? || !(vd(npc)["occ"] || {}).empty? || !vd(npc)["dock"].nil?
      end

      def adjust_mount(v, key, delta)
        st = mount_state(v)
        st[key] = (st[key].to_f + delta).clamp(0.0, 100.0).round(2)
        dirty(v, soft: true)
        st[key]
      end

      # Chance that the mount does what it is asked.
      def cooperation(v, rider)
        d = behavior_def(v)
        st = mount_state(v)
        refuse = (d&.[]("refuse") || 0.1).to_f * TEMPERAMENT.fetch(d&.[]("temperament").to_s, 1.0)
        refuse *= 1.0 - (st["trust"].to_f / 100.0 * 0.6)
        refuse *= 1.0 - (st["train"].to_f / 100.0 * 0.5)
        refuse *= 1.0 - (st["loyalty"].to_f / 100.0 * 0.3) if st["tamed"] == ref(rider)
        refuse += st["fear"].to_f / 200.0
        refuse += 0.3 if needs_low?(v, d&.[]("hunger"))
        refuse += 0.3 if needs_low?(v, d&.[]("fatigue"))
        w = control_policy(v)&.[]("cooperation")
        if w
          skill = w.except("base").sum { |k, x| stat(rider, k.to_s.delete_prefix("controller.")) * x.to_f }
          refuse *= 1.0 - (0.5 * skill / (skill + 50.0))
        end
        formula(:cooperation, (1.0 - refuse).clamp(0.02, 1.0), v, rider).to_f.clamp(0.0, 1.0)
      end

      def needs_low?(v, res)
        return false unless res && rpg.resources? && rpg.block(v)&.has_resource?(res)

        m = rpg.resource_max(v, res).to_f
        m.positive? && rpg.resource_value(v, res).to_f < m * 0.15
      end

      def rng = (@rng ||= Random.new)
      attr_writer :rng

      # Boarding a living mount: an untamed one has to be tamed first; a
      # tamed one may still refuse (and then trust drops a little).
      def cooperate!(actor, v, controlling)
        return unless biological?(v)
        return if staff?(actor) && !actor.is_a?(Mobile)

        d = behavior_def(v)
        st = mount_state(v)
        if own(v)["o"].nil? && d && d["tame"].to_f.positive? && st["tamed"].nil?
          raise ValidationError, "#{v.name} shies away from you. It would have to be tamed first."
        end
        return unless controlling

        chance = cooperation(v, actor)
        return if rng.rand < chance

        adjust_mount(v, "trust", -1)
        raise ValidationError, "#{v.name} sidesteps and won't let you up."
      end

      # Each step a rider asks of a mount.
      def mount_step!(v, rider)
        return unless biological?(v) && rider
        return if rng.rand < cooperation(v, rider)

        adjust_mount(v, "trust", -0.5)
        raise ValidationError, "#{v.name} balks and won't go on."
      end

      # A taming attempt (a tamed mount becomes the tamer's).
      def tame(actor, v)
        raise ValidationError, "#{v.name} isn't an animal you can tame." unless biological?(v) && controllable?(v)
        raise ValidationError, "#{v.name} already belongs to #{owner_name(v)}." if own(v)["o"]
        raise ValidationError, "#{v.name} isn't here." unless v.room.equal?(actor.room)

        d = behavior_def(v)
        st = mount_state(v)
        last = st["tt"].to_f
        raise ValidationError, "#{v.name} is still wary of you; give it time." if wall_now - last < 10

        st["tt"] = wall_now.round
        difficulty = (d&.[]("tame") || 0.5).to_f
        w = control_policy(v)&.[]("cooperation") || {}
        skill = w.except("base").sum { |k, x| stat(actor, k.to_s.delete_prefix("controller.")) * x.to_f }
        chance = ((1.0 - difficulty) + (st["trust"].to_f / 200.0) + (0.3 * skill / (skill + 50.0))).clamp(0.02, 0.95)
        if rng.rand < chance
          st["tamed"] = ref(actor)
          adjust_mount(v, "trust", (d&.dig("trust", "gain") || 10).to_f)
          set_owner(v, actor, by: actor)
          publish(:tamed, vehicle: v, actor: actor)
          true
        else
          adjust_mount(v, "fear", 10)
          adjust_mount(v, "trust", -2)
          false
        end
      end

      # Feeding: food the mount likes (its behaviour's "foods": item
      # prototype ids, categories or flags) raises trust and loyalty and
      # restores its hunger resource.
      def feed(actor, v, item)
        raise ValidationError, "#{v.name} doesn't eat." unless biological?(v) && controllable?(v)
        raise ValidationError, "#{v.name} isn't here." unless v.room.equal?(actor.room)

        d = behavior_def(v)
        foods = Array(d&.[]("foods"))
        cats = gear.enabled? ? gear.view(item).categories : []
        likes = foods.empty? || foods.include?(item.proto_id) || foods.any? { |f| item.flag?(f) || cats.include?(f) || Array(gear.view(item).tags).include?(f) }
        raise ValidationError, "#{v.name} sniffs #{item.name} and turns away." unless likes

        world.destroy(item)
        st = mount_state(v)
        st["fed"] = wall_now.round
        adjust_mount(v, "trust", (d&.dig("trust", "feed") || 3).to_f)
        adjust_mount(v, "loyalty", (d&.dig("loyalty", "feed") || 1).to_f) if st["tamed"] == ref(actor)
        adjust_mount(v, "fear", -10)
        if (h = d&.[]("hunger")) && rpg.block(v)&.has_resource?(h)
          rpg.restore(v, h, rpg.resource_max(v, h).to_f * 0.3, reason: :fed)
        end
        publish(:fed, vehicle: v, actor: actor, item: item.proto_id)
        mark(v)
        true
      end

      # Training a mount (with a trainer, or by riding): its own training
      # level, never its rider's.
      def train_mount(v, amount)
        adjust_mount(v, "train", amount.to_f)
      end

      # Hurt, a mount grows afraid; afraid enough it panics: it throws an
      # unrestrained rider and bolts.
      def mount_frightened(v, amount)
        d = behavior_def(v) or return
        vid = combat.enabled? ? combat.vital_id(v) : "health"
        maxh = rpg.resource_max(v, vid).to_f
        rise = maxh.positive? ? amount / maxh * 100.0 * TEMPERAMENT.fetch(d["temperament"].to_s, 1.0) : 0.0
        fear = adjust_mount(v, "fear", rise)
        panic = (d.dig("fear", "panic_at") || 70).to_f
        return unless fear >= panic

        occupants_of(v).each do |o|
          next if position(v, position_of(o).to_s)&.[]("restraint")

          eject(o, reason: :thrown) rescue leave(o, reason: :thrown) # rubocop:disable Style/RescueModifier
        end
        adjust_mount(v, "fear", -30)
        publish(:panicked, vehicle: v)
      end
    end
  end
end
