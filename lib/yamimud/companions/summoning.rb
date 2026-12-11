# frozen_string_literal: true

module YamiMUD
  module Companions
    # Summoning (mixed into Companions::System): temporary companions
    # called for a while (duration), kept by upkeep paid from the summoner's
    # resources, ended by expiry, unpaid upkeep, dismissal, defeat or the
    # summoner leaving. Summoned companions can't summon (no recursion), and
    # one summoner has at most `max_summons`. Non-persistent summons are
    # ephemeral: they are never saved, so a restart can't duplicate them or
    # their timers.
    #
    # Owned companions that live elsewhere (stowed with a telepathic
    # category: familiars, spirits) are summoned to their owner and
    # dismissed back the same way.
    module Summoning
      def summons_of(owner) = companions_of(owner).select { |c| temporary?(c) }

      def summon_defs = @defs.all(:summon).values

      def summon!(owner, word)
        raise ValidationError, "Summoned beings can't summon." if companion?(owner)

        d = @defs.find(:summon, word) || summon_defs.find { |s| (t = @defs.template(s["template"])) && t.name.to_s.downcase.start_with?(word.to_s.downcase) }
        return call_back!(owner, word) unless d

        t = @defs.template(d["template"]) or raise ValidationError, "That summon has no form."
        raise ValidationError, "#{t.name} needs a prototype." unless t["proto"]

        ok, why = check_req(d["requires"], owner, actor: owner)
        raise ValidationError, "You can't: #{why}." unless ok
        if d["environment"]
          ok, why = check_req(d["environment"], owner, actor: owner)
          raise ValidationError, "Not here: #{why}." unless ok
        end
        mine = summons_of(owner)
        raise ValidationError, "You can't hold more summons (#{policy('max_summons')})." if mine.size >= policy("max_summons").to_i
        raise ValidationError, "You already hold #{d['max']} of those." if d["max"] && mine.count { |c| cd(c)["tmp"]["id"] == d.id } >= d["max"].to_i

        ok, why = may_own?(owner, t)
        raise ValidationError, why unless ok

        made = nil
        eco.atomic do
          pay!(owner, d["costs"], sink: "summoning")
          e = spawn_entity(t["proto"], owner.room)
          e.set_flag("ephemeral") unless d["persistent"]
          e.set_flag("summoned")
          dur = d["duration"].to_f
          tmp = { "id" => d.id }
          tmp["until"] = (wall_now + dur).round(1) if dur.positive?
          made = make_companion!(e, owner, t, source: "summoned", extra: { "tmp" => tmp })
          eco.after_commit { @engine.events.publish(:entity_summoned, entity: made, by: owner) }
          emit(:companion_summoned, companion: made, owner: owner, summon: d.id)
        end
        schedule_summon(made)
        @stats[:summoned] += 1
        made
      end

      def schedule_summon(c)
        tmp = cd(c)["tmp"] or return
        d = @defs.summon(tmp["id"])
        if tmp["until"]
          timer(c, :expire, tmp["until"].to_f - wall_now) { dismiss_summon!(c, reason: :expired) }
        end
        return unless d && (u = d["upkeep"])

        every = (u["every"] || 10).to_f
        timer(c, :upkeep, every) { upkeep(c, d) }
      end

      # The summoner pays to keep it; when they can't, it goes.
      def upkeep(c, d)
        return unless companion?(c)

        u = d["upkeep"]
        owner = owner_of(c)
        paid = owner && rpg.enabled? && rpg.resource_value(owner, u["resource"]).to_f >= u["amount"].to_f
        if paid
          rpg.consume(owner, u["resource"], u["amount"].to_f)
          timer(c, :upkeep, (u["every"] || 10).to_f) { upkeep(c, d) }
        else
          tell(owner, "You can no longer sustain #{c.name}.") if owner
          dismiss_summon!(c, reason: :upkeep)
        end
      end

      # A summon ends: it leaves the world, its timers and modifiers go.
      def dismiss_summon!(c, reason: :dismissed)
        return unless c.world && companion?(c)

        owner = owner_of(c)
        stop_timers(c)
        end_sync_quietly(c)
        unindex(c)
        c.room&.broadcast("#{c.name} fades away.") if c.room.respond_to?(:broadcast) && reason != :quiet
        @engine.events.publish(:entity_dismissed, entity: c, by: owner)
        emit(:companion_dismissed, companion: c, owner: owner, reason: reason.to_s, temporary: true)
        world.destroy(c)
        @stats[:dismissed] += 1
        protocol_dirty(owner)
      end

      # A companion of one's own, kept away, called to one's side (it must
      # be stowed, and able to come: telepathic, or in reach).
      def call_back!(owner, word)
        c = find_companion(owner, word, %w[stowed]) or raise ValidationError, "You have no such companion to summon."
        raise ValidationError, "#{c.name} can't be called from afar." unless telepathic?(c) || cd(c)["waiting"]
        raise ValidationError, "You have as many companions with you as you can." unless room_for?(owner, c)

        unstow!(c, owner)
        @engine.events.publish(:entity_summoned, entity: c, by: owner)
        emit(:companion_summoned, companion: c, owner: owner, summon: nil)
        c
      end

      # Sends a companion away: summons end; others are stowed (familiars
      # go wherever they go; beasts need a stable, see Storage).
      def dismiss!(owner, c)
        require_owner!(owner, c)
        return dismiss_summon!(c) if temporary?(c)
        raise ValidationError, "#{c.name} can't simply vanish; take it to a stable." unless telepathic?(c)
        raise ValidationError, "#{c.name} is fighting." if combat.enabled? && combat.engaged?(c)

        @engine.events.publish(:entity_dismissed, entity: c, by: owner)
        stow!(c)
        emit(:companion_dismissed, companion: c, owner: owner, reason: "dismissed", temporary: false)
        c
      end
    end
  end
end
