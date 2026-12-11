# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Changes and persistence: an item's and an entity's own effect state,
    # temporary entries and their timers.
    # (part of Appearance::Effects; see appearance/effects.rb)
    module Effects
      # -- changing effects ----------------------------------------------------------------------------

      # An item's own effect state ({"add", "off", "temp", "custom",
      # "hidden"}) changed in the block; put back if the economy unit fails.
      def change_item_fx(item, event: nil, **info)
        eco = @engine.economy
        old = item["appearance"]
        eco.on_rollback { old.nil? ? item.delete_prop("appearance") : item["appearance"] = old; item.gear_changed! } if eco.in_unit?
        look = old.is_a?(Hash) ? Gear.deep_copy(old) : {}
        fx = (look["fx"] ||= {})
        yield fx
        fx.delete_if { |_, v| v.respond_to?(:empty?) && v.empty? }
        look.delete("fx") if fx.empty?
        look.empty? ? item.delete_prop("appearance") : item["appearance"] = look
        item.gear_changed! if item.respond_to?(:gear_changed!)
        item.world&.mark_dirty(item)
        emit(event, item: item, **info) if event
        holder = @engine.gear.carrier_of(item)
        if holder
          bump(holder)
          fx_check(holder)
        end
        fx_timer_sync(item)
        item
      end

      def effect!(id)
        @defs.effect(id.to_s) || @defs.find(:effect, id.to_s) or raise ValidationError, "There is no appearance effect #{id}."
      end

      # Staff, scripts, services, consumables: give an item an effect, for
      # good or for `duration` seconds.
      def apply_effect(item, id, duration: nil, by: nil, source: "admin")
        d = effect!(id)
        raise ValidationError, "#{d.name} is an entity's own effect." if Effects.entity_scope?(d)

        dur = duration || d["duration"]
        change_item_fx(item, event: :equipment_effect_applied, effect: d.id, duration: dur, by: by, source: source) do |fx|
          if dur.to_f.positive?
            until_t = (wall_now + dur.to_f).round(3)
            fx["temp"] = Array(fx["temp"]).reject { |t| t["id"] == d.id } + [{ "id" => d.id, "until" => until_t }]
          else
            fx["add"] = (Array(fx["add"]) | [d.id])
          end
          fx["off"] = Array(fx["off"]) - [d.id]
        end
        Log.audit("EFFECT apply #{d.id} to #{item.id}#{" for #{dur}s" if dur} by #{by}") if by
        d
      end

      def remove_effect(item, id, by: nil)
        d = effect!(id)
        change_item_fx(item, event: :equipment_effect_removed, effect: d.id, by: by) do |fx|
          had = Array(fx["add"]).include?(d.id) || Array(fx["temp"]).any? { |t| t["id"] == d.id }
          fx["add"] = Array(fx["add"]) - [d.id]
          fx["temp"] = Array(fx["temp"]).reject { |t| t["id"] == d.id }
          fx["off"] = (Array(fx["off"]) | [d.id]) unless had # (a prototype's or an automatic one: switched off on this item)
        end
        Log.audit("EFFECT remove #{d.id} from #{item.id} by #{by}") if by
        d
      end

      # A wearer's own temporary effect (a potion's aura).
      def apply_wearer_effect(e, id, duration:, by: nil)
        d = effect!(id)
        raise ValidationError, "#{d.name} is an item's effect." unless Effects.entity_scope?(d)

        until_t = (wall_now + duration.to_f).round(3)
        change(e, event: :equipment_effect_applied, effect: d.id, duration: duration, by: by) do |data|
          fx = (data["fx"] ||= {})
          fx["temp"] = Array(fx["temp"]).reject { |t| t["id"] == d.id || t["until"].to_f <= wall_now } + [{ "id" => d.id, "until" => until_t }]
        end
        fx_timer_sync(e)
        fx_check(e)
        d
      end

      # An entity's own effect (0.25.0): a character, NPC, mount,
      # companion or vehicle given an effect for good (or, with a duration,
      # for a while), or one of its effects switched off on it alone.
      def apply_entity_effect(e, id, duration: nil, by: nil, source: "admin")
        d = effect!(id)
        return apply_wearer_effect(e, d.id, duration: duration, by: by) if duration.to_f.positive?
        raise ValidationError, "#{d.name} is an item's effect." unless Effects.entity_scope?(d)
        raise ValidationError, "#{d.name} doesn't suit #{e.name}." unless eligible?(d, e)

        change(e, event: :equipment_effect_applied, effect: d.id, by: by, source: source) do |data|
          fx = (data["fx"] ||= {})
          fx["add"] = Array(fx["add"]) | [d.id]
          fx["off"] = Array(fx["off"]) - [d.id]
          fx.delete("off") if fx["off"].empty?
        end
        Log.audit("EFFECT apply #{d.id} to #{e.id} by #{by}") if by
        d
      end

      def remove_entity_effect(e, id, by: nil)
        d = effect!(id)
        change(e, event: :equipment_effect_removed, effect: d.id, by: by) do |data|
          fx = (data["fx"] ||= {})
          had = Array(fx["add"]).include?(d.id) || Array(fx["temp"]).any? { |t| t["id"] == d.id }
          fx["add"] = Array(fx["add"]) - [d.id]
          fx["temp"] = Array(fx["temp"]).reject { |t| t["id"] == d.id }
          fx["off"] = Array(fx["off"]) | [d.id] unless had # (from its species, prototype or conditions: off on this one alone)
          %w[add temp].each { |k| fx.delete(k) if fx[k].empty? }
        end
        fx_timer_sync(e)
        Log.audit("EFFECT remove #{d.id} from #{e.id} by #{by}") if by
        d
      end

      # A thing's temporary effect entries: an item's own, or a wearer's.
      def fx_temps(thing)
        if thing.is_a?(Item) then Array(item_fx(thing)["temp"])
        elsif thing.respond_to?(:appearance_data?) && thing.appearance_data? then Array(thing.appearance_data.dig("fx", "temp"))
        else []
        end
      end

      # One timer per item or wearer, for its next temporary effect's end
      # (0.24.1): set again whenever its entries change (applied, extended,
      # removed, expired, copied by a split), cancelled when none are left
      # or the thing is destroyed. Inside an economy unit it is set when the
      # unit commits, so a failed unit leaves none.
      def fx_timer_sync(thing)
        eco = @engine.economy
        return eco.after_commit { fx_timer_sync(thing) } if eco.in_unit?

        t = thing.instance_variable_get(:@fx_timer)
        nxt = thing.world ? fx_temps(thing).map { |x| x["until"].to_f }.min : nil
        return if t && t[1].live? && nxt && t[0] == nxt

        fx_timer_cancel(thing)
        return unless nxt

        delay = [nxt - wall_now, 0.0].max
        task = @engine.scheduler.after(delay + 0.05, owner: :appearance_fx, name: "fx expiry") { fx_expire(thing) }
        thing.instance_variable_set(:@fx_timer, [nxt, task])
      end

      def fx_timer_cancel(thing)
        t = thing.instance_variable_get(:@fx_timer) or return
        @engine.scheduler.cancel(t[1]) if t[1].live?
        thing.remove_instance_variable(:@fx_timer)
      end

      # A timer ran: the ended entries are removed (the item's or wearer's
      # change announces each deactivation once), and the next is set.
      def fx_expire(thing)
        thing.remove_instance_variable(:@fx_timer) if thing.instance_variable_defined?(:@fx_timer)
        return unless thing.world

        now = wall_now
        ended = fx_temps(thing).any? { |x| x["until"].to_f <= now }
        if thing.is_a?(Item)
          change_item_fx(thing) { |fx| fx["temp"] = Array(fx["temp"]).select { |x| x["until"].to_f > now } } if ended
          holder = @engine.gear.enabled? ? @engine.gear.carrier_of(thing) : nil
        else
          if ended
            change(thing, quiet: true) do |data|
              fx = (data["fx"] ||= {})
              fx["temp"] = Array(fx["temp"]).select { |x| x["until"].to_f > now }
              fx.delete("temp") if fx["temp"].empty?
              data.delete("fx") if fx.empty?
            end
          end
          holder = thing
        end
        fx_check(holder) if holder
        fx_timer_sync(thing)
      end

      # Temporary-effect entries on an item that just changed (a split's
      # copy carries its stack's): its own timer.
      def fx_item_changed(item)
        fx_timer_sync(item) if item.is_a?(Item) && (item.instance_variable_defined?(:@fx_timer) || !fx_temps(item).empty?)
      end

      # After a restart (and when a character logs in): each holder's
      # effects are taken as they are, silently, so what ends later is
      # announced; every temporary entry gets its timer (ended ones are
      # removed at once).
      def schedule_all_fx_expiries(roots = nil)
        return unless world && effects_on?

        things = []
        if roots
          walk = lambda do |e|
            things << e
            e.contents.each { |c| walk.(c) } if e.respond_to?(:contents)
          end
          roots.each { |r| walk.(r) }
        else
          world.each_entity { |e| things << e }
        end
        timed = things.reject { |e| fx_temps(e).empty? }
        holders = (timed.map { |e| e.is_a?(Item) ? (@engine.gear.enabled? ? @engine.gear.carrier_of(e) : nil) : e } +
                   things.select { |e| (e.is_a?(Actor) || e.is_a?(Vehicle)) && e.appearance_data? && e.appearance_data["tf"] }).compact.uniq
        holders.each { |h| fx_check(h) if Gear.holder?(h) || h.is_a?(Actor) }
        timed.each { |e| fx_timer_sync(e) }
      end
    end
  end
end
