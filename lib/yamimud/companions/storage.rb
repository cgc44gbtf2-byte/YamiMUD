# frozen_string_literal: true

module YamiMUD
  module Companions
    # Where companions are when they are not at their owner's side
    # (mixed into Companions::System):
    #
    #   stowed  while the owner is away (logged out) or a familiar is
    #           dismissed: kept in the limbo room, back on login or call
    #   stored  in a stable, kennel or hangar (storage definitions): left
    #           there by the owner, taken out there (any of its locations)
    #           for its fee; care is slower there
    #
    # Nothing teleports: storing needs the companion beside its owner at the
    # storage, and taking out puts it beside them there.
    module Storage
      def limbo
        id = policy("limbo") || config("limbo")
        (id && world.room(id)) || world.room("companions:limbo")
      end

      def move_to_limbo(c)
        room = limbo
        unless room
          Log.warn("companions: no limbo room (companion_policy limbo); #{c.name} stays where it is")
          return
        end
        combat.leave(c, reason: :left) if combat.enabled? && combat.engaged?(c)
        world.move_actor(c, room, silent: true) unless c.room.equal?(room)
      end

      def stow!(c, quietly: false)
        end_sync_quietly(c)
        cancel_timer(c, :patrol)
        cancel_timer(c, :scout)
        c.room&.broadcast("#{c.name} departs.", except: nil) if !quietly && c.room.respond_to?(:broadcast) && !c.room.equal?(limbo)
        cd(c)["s"] = "stowed" if status(c) == "active"
        move_to_limbo(c)
        dirty(c)
      end

      # Back at its owner's side, if there is room for it (capacity): else
      # it waits (stowed) until called ('companion active <name>').
      def unstow!(c, owner)
        unless room_for?(owner, c)
          cd(c)["s"] = "stowed"
          cd(c)["waiting"] = true
          cd(c).delete("away")
          move_to_limbo(c)
          tell(owner, "#{c.name} waits for you: you have as many companions with you as you can. ('companion active #{c.name.split.last}' when there is room.)")
          dirty(c)
          return false
        end
        cd(c)["s"] = "active"
        cd(c).delete("waiting")
        cd(c)["f"] = true
        cd(c).delete("away")
        cd(c)["tb"] = wall_now.round
        place_with(c, owner)
        refresh(c)
        dirty(c)
        protocol_dirty(owner)
        true
      end

      def room_for?(owner, c)
        return true if temporary?(c)

        capacity_after(owner, change: { c => { active: true } })[0]
      end

      # The owner logs out: companions with them are stowed (summons end,
      # persistent ones are stowed too), synchronization ends.
      def owner_leaving(owner)
        interrupt(owner, :move)
        @offers.delete_if { |_, o| o[:to].equal?(owner) || o[:from].equal?(owner) } unless @offers.empty?
        return unless @by_owner.key?(owner.id)

        companions_of(owner).each do |c|
          settle_care(c)
          settle_time_bond(c)
          end_sync_quietly(c)
          if temporary?(c) && !@defs.summon(cd(c)["tmp"]["id"])&.[]("persistent")
            dismiss_summon!(c, reason: :quiet)
          elsif status(c) == "active" && !c.is_a?(Vehicle) && (cd(c)["f"] || c.room.equal?(owner.room))
            cd(c)["away"] = true
            stow!(c, quietly: true)
          end
        end
        @protocol_dirty&.delete(owner.id)
        @protocol_sent&.delete(owner.id)
      end

      # The owner returns: companions stowed by their leaving come back.
      def owner_arrived(owner)
        return unless @by_owner.key?(owner.id)

        companions_of(owner).each do |c|
          next unless cd(c)["away"]

          if status(c) == "stowed"
            unstow!(c, owner)
          else
            cd(c).delete("away")
          end
          settle_care(c)
        end
        protocol_dirty(owner)
      end

      # -- stables -------------------------------------------------------------------------------------------

      def storage_here(owner, c = nil)
        @defs.all(:storage).values.find do |s|
          here = Array(s["rooms"]).include?(owner.room&.id) || npc_here(owner, s["npcs"])
          here && (c.nil? || Array(s["categories"]).empty? || Array(s["categories"]).include?(template_of(c)&.[]("category")))
        end
      end

      # How many a storage keeps (counted where it keeps them).
      def stored_in(sd)
        hold = (sd["hold"] && world.room(sd["hold"])) || limbo or return 0
        hold.contents.count { |e| companion?(e) && status(e) == "stored" && cd(e).dig("store", "id") == sd.id }
      end

      def store!(owner, c)
        require_owner!(owner, c)
        raise ValidationError, "#{c.name} must be here with you." unless c.room&.equal?(owner.room)
        raise ValidationError, "Summoned beings can't be stabled." if temporary?(c)
        raise ValidationError, "#{c.name} is fighting." if combat.enabled? && combat.engaged?(c)

        sd = storage_here(owner, c) or raise ValidationError, "#{c.name} can't be left here."
        raise ValidationError, "There is no room for #{c.name} here." if sd["capacity"] && stored_in(sd) >= sd["capacity"].to_i

        hold = (sd["hold"] && world.room(sd["hold"])) || limbo
        raise ValidationError, "There is nowhere to keep #{c.name}." unless hold

        settle_care(c)
        end_sync_quietly(c)
        cancel_timer(c, :patrol)
        cd(c)["s"] = "stored"
        cd(c)["store"] = { "id" => sd.id, "since" => wall_now.round }
        cd(c)["f"] = false
        combat.leave(c, reason: :left) if combat.enabled? && combat.engaged?(c)
        world.move_actor(c, hold, silent: true, leave_msg: "#{c.name} is led away.")
        dirty(c)
        protocol_dirty(owner)
        @stats[:stored] += 1
        sd
      end

      def storage_fee(c)
        st = cd(c)["store"] or return {}
        sd = @defs.storage(st["id"]) or return {}
        days = [((wall_now - st["since"].to_f) / 86_400.0).ceil, 1].max
        (sd["fee"] || {}).transform_values { |n| (n.to_f * days).ceil }
      end

      # Taken out where it was stored (any location of that storage), fee
      # paid for the days (started) it was kept, in one unit.
      def retrieve!(owner, c)
        require_owner!(owner, c)
        raise ValidationError, "#{c.name} isn't stabled." unless status(c) == "stored"

        sd = @defs.storage(cd(c)["store"]["id"])
        here = sd && (Array(sd["rooms"]).include?(owner.room&.id) || npc_here(owner, sd["npcs"]))
        raise ValidationError, "#{c.name} is kept at #{sd&.name || 'another place'}." unless here

        check_capacity!(owner, change: { c => { active: true } }) # (already owned: only its being with them counts)

        npc = npc_here(owner, sd["npcs"])
        eco.atomic do
          guard(c)
          storage_fee(c).each { |cur, n| eco.charge(owner, cur, n, to: payee_for(npc), sink: "stabling", meta: { "companion" => c.id }) if n.positive? }
          settle_care(c)
          cd(c).delete("store")
          eco.after_commit { unstow!(c, owner) }
        end
        @stats[:retrieved] += 1
        c
      end

      # -- the world -------------------------------------------------------------------------------------------

      def destroyed(e)
        @attempts.delete(e) unless @attempts.empty?
        @offers.delete_if { |_, o| o[:companion].equal?(e) || o[:to].equal?(e) || o[:from].equal?(e) } unless @offers.empty?
        return unless e.respond_to?(:companion_data?) && e.companion_data?

        end_sync!(e, reason: :quiet) if synced?(e)
        stop_timers(e)
        unindex(e)
      end

      # A companion's pending timers (all but synchronization's), from its
      # data: at boot, and after a failed unit put the data back.
      def resume_timers(c)
        schedule_summon(c) if temporary?(c)
        if (r = cd(c)["rec"]) && r["until"]
          timer(c, :recover, r["until"].to_f - wall_now) { recover!(c) }
        end
        schedule_wage(c)
        schedule_patrol(c)
      end

      # Timers that were running when the world was saved: started again
      # for what is left of them (each once: a timer replaces its kind).
      def restore_timers!
        @timers = {}
        each_companion do |c|
          if (s = cd(c)["sync"])
            partner = sync_partner(c)
            if s["until"].to_f > wall_now && partner && (s["o"].nil? || owner_id(c) == partner.id) && (d = @defs.sync(s["id"]))
              if s["o"].nil? # (saved by 0.26.0: the partner recorded now, and saved)
                s["o"] = partner.id
                dirty(c)
              end
              apply_sync(partner, c, d)
              timer(c, :sync, s["until"].to_f - wall_now) { end_sync!(c, reason: :expired) }
            else
              end_sync!(c, reason: :quiet)
            end
          end
          resume_timers(c)
          return_from_scout(c) if cd(c)["scout"]
          # An owner who is not here (the world stopped without a logout):
          # their companions wait in limbo.
          if status(c) == "active" && !owner_of(c) && cd(c)["f"] && !c.is_a?(Vehicle) && limbo && !c.room.equal?(limbo)
            cd(c)["away"] = true
            stow!(c, quietly: true)
          end
        end
      end
    end
  end
end
