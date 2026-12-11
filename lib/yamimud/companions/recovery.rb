# frozen_string_literal: true

module YamiMUD
  module Companions
    # Defeat and recovery (mixed into Companions::System). A defeated
    # companion is the combat system's to defeat but this system's to
    # dispose of (the combat extension's `defeated` hook): its recovery
    # policy (template, then category, then the first defined) decides:
    #
    #   incapacitate  out of action where it fell, back after `delay`
    #   injury        the same, taken out of the world while it heals
    #   retreat       runs back to its storage/limbo, back after `delay`
    #   recall        straight back to its owner at `health`%
    #   dismiss       stowed: called again when wanted (summons end)
    #   reconstruct   wrecked: rebuilt by `npcs` here, with `items`, for `costs`
    #   death         dead: revived like reconstruct, or (permanent) gone
    #   terminate     gone
    #
    # A defeated companion gives no combat rewards (nothing to farm).
    module Recovery
      def recovery_def(c)
        id = template_of(c)&.[]("recovery") || category_of(c)&.[]("recovery")
        @defs.recovery(id) || @defs.all(:recovery).values.first
      end

      def companion_defeated(c, by)
        d = recovery_def(c)
        outcome = d ? d["outcome"] : "incapacitate"
        owner = owner_of(c)
        end_sync_quietly(c)
        cancel_timer(c, :patrol)
        cancel_timer(c, :scout)
        lose_bond(c, :defeat)
        change_bond(c, -d["bond_loss"].to_f, :defeat) if d && d["bond_loss"]
        @stats[:defeated] += 1
        emit(:companion_defeated, companion: c, owner: owner, by: by, outcome: outcome)
        tell(owner, "#{c.name} has been defeated!") if owner
        return dismiss_summon!(c, reason: :defeated) if temporary?(c)

        delay = d ? d["delay"].to_f : 60.0
        case outcome
        when "terminate"
          finish!(c, owner, "terminated")
        when "death"
          return finish!(c, owner, "died") if d && d["permanent"]

          laid_up!(c, owner, "dead", needs: true)
        when "reconstruct"
          laid_up!(c, owner, "recovering", needs: true)
        when "dismiss"
          restore_health(c, d&.[]("health") || 100)
          stow!(c)
          tell(owner, "#{c.name} withdraws; you can call it again.") if owner
        when "recall"
          restore_health(c, d&.[]("health") || 25)
          clear_defeat(c)
          unstow!(c, owner) if owner
        when "retreat", "injury"
          laid_up!(c, owner, "recovering", delay: delay, away: true)
        else # incapacitate
          laid_up!(c, owner, "recovering", delay: delay, away: false)
        end
        dirty(c)
        protocol_dirty(owner)
      end

      # Out of action: away (limbo) or where it fell; back by itself after
      # `delay`, or when someone restores it (needs: true).
      def laid_up!(c, _owner, st, delay: nil, away: true, needs: false)
        cd(c)["s"] = st
        rec = { "at" => wall_now.round }
        rec["until"] = (wall_now + delay).round if delay && !needs
        rec["needs"] = true if needs
        cd(c)["rec"] = rec
        cd(c)["f"] = false
        move_to_limbo(c) if away || needs
        timer(c, :recover, delay) { recover!(c) } if rec["until"]
      end

      def clear_defeat(c)
        c.combat_data.delete("def") if c.respond_to?(:combat_data)
        c.fighter.defeated = nil if c.respond_to?(:fighter) && c.fighter
      end

      def restore_health(c, pct)
        return unless combat.enabled? && rpg.enabled?

        vid = combat.vital_id(c) or return
        max = rpg.resource_max(c, vid).to_f
        YamiMUD.best_effort("companions: health") { rpg.set_resource(c, vid, (max * pct.to_f / 100.0).round(2)) }
      end

      # Back in service: health restored, beside its owner if they are
      # here, else stowed until they return.
      def recover!(c, by: nil)
        return unless companion?(c) && %w[recovering dead].include?(status(c))

        d = recovery_def(c)
        cd(c).delete("rec")
        # (not active until there is room for it: unstow! asks, counting it
        # as joining its owner, not as already there)
        cd(c)["s"] = "stowed"
        clear_defeat(c)
        restore_health(c, d&.[]("health") || 100)
        owner = owner_of(c)
        if owner&.room
          move_to_limbo(c) unless c.room.equal?(owner.room)
          tell(owner, "#{c.name} has recovered.") if unstow!(c, owner)
        else
          cd(c)["away"] = true # (back when its owner is)
          move_to_limbo(c)
        end
        refresh(c)
        dirty(c)
        emit(:companion_recovered, companion: c, owner: owner, by: by)
        protocol_dirty(owner)
        c
      end

      # Someone here restores a wrecked or dead companion, for a price.
      def restore!(owner, c)
        require_owner!(owner, c)
        raise ValidationError, "#{c.name} doesn't need that." unless %w[recovering dead].include?(status(c))

        d = recovery_def(c)
        unless cd(c).dig("rec", "needs")
          left = cd(c).dig("rec", "until").to_f - wall_now
          raise ValidationError, "#{c.name} is recovering by itself (#{left.ceil}s)." if left.positive?
        end
        # (checked before anything changes; a dead companion already holds
        # its place, so this refuses only what would make things worse)
        check_capacity!(owner, change: { c => { active: false } })
        npc = d && npc_here(owner, d["npcs"])
        raise ValidationError, "Nobody here can restore #{c.name}." if d && Array(d["npcs"]).any? && !npc
        raise ValidationError, "You must find someone who can restore #{c.name}." if d && Array(d["npcs"]).empty? && d["station"] && !owner.room.flag?(d["station"])

        eco.atomic do
          guard(c)
          pay!(owner, d["costs"], payee: payee_for(npc), sink: "companion recovery") if d
          Array(d&.[]("items")).each { |p| consume_items!(owner, p, 1) }
          stop_timers(c)
          eco.after_commit { recover!(c, by: owner) }
        end
        c
      end

      # It is gone for good.
      def finish!(c, owner, why)
        end_sync_quietly(c)
        stop_timers(c)
        unindex(c)
        history!(c, why, nil)
        emit(:companion_released, companion: c, owner: owner, reason: why)
        tell(owner, "#{c.name} is gone.") if owner
        world.destroy(c) if c.world
        protocol_dirty(owner)
      end

      def recovered_in_combat(entity)
        return unless companion?(entity) && status(entity) == "recovering" && !cd(entity).dig("rec", "needs")

        recover!(entity)
      end
    end
  end
end
