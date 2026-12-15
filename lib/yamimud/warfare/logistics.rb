# frozen_string_literal: true

module YamiMUD
  module Warfare
    # Supplies (mixed into Warfare::System).
    #
    # A faction's supplies are counts per supply kind (war_supply: food,
    # fuel, ammunition, materials, whatever a pack calls them). They come
    # in as real items handed in at a supply depot the faction holds (or
    # its headquarters) - the items are used up as they are counted, in
    # one change, so nothing is duplicated -, and from territories the
    # faction holds (`generated`, per hour). They go out on reinforcements,
    # repairs, fortifications, deliveries to objectives that need them, and
    # the upkeep of held objectives during a war; a faction that can't pay
    # its upkeep is short, and captures slow down (shortage_factor). A pack
    # turns all of it off with war_policy logistics: { enabled: false }.
    module Logistics
      def logistics(key) = policy("logistics")[key.to_s]
      def logistics_on? = logistics("enabled") != false && !@defs.all(:supply).empty?
      def supply_def(id) = @defs.get(:supply, id)
      def supply_name(id) = supply_def(id)&.name || id.to_s.tr('_', ' ')
      def supplies_of(fid) = faction(fid)&.[]("supplies") || {}
      def supplied?(fid, _d = nil) = !logistics_on? || !faction(fid)&.[]("shortage")
      def logistics_factor(supplied) = supplied ? 1.0 : logistics("shortage_factor").to_f.clamp(0.0, 1.0)

      # Which supply an item counts as, and how many units.
      def supply_for_item(item)
        @defs.all(:supply).each_value do |s|
          per = (s["items"] || {})[item.proto_id.to_s] or next
          return [s, per.to_f * units_of(item)]
        end
        nil
      end

      def depot_for(c, f)
        room = c.room or return nil
        return :hq if f["hq"] && room.id == f["hq"]

        objectives_at(room).find { |d| d["depot"] && objective_state(d.id)["owner"] == f["id"] }
      end

      # Hands in an item (or a stack) at a depot: it becomes supply units.
      def deposit_supplies!(c, f, item)
        active!
        raise ValidationError, "Supplies are not kept in this world." unless logistics_on?
        raise ValidationError, "You don't belong to #{f['name']}." unless member_of?(c, f["id"]) || staff?(c)
        raise ValidationError, "Hand supplies in at a depot #{f['name']} holds, or its headquarters." unless depot_for(c, f)

        s, units = supply_for_item(item)
        raise ValidationError, "#{item.name} isn't counted as any supply." unless s

        units = units.floor
        max = (s["max"] || 1_000_000).to_i
        have = f["supplies"][s.id].to_f
        raise ValidationError, "#{f['name']} can store no more #{s.name}." if have >= max

        world.destroy(item) # (the item goes first: if anything fails after, nothing was made)
        add_supplies!(f, s.id, [units, max - have].min, why: "deposit", by: c)
        w = live_wars.find { |x| side_of(x, f["id"]) }
        contribute!(w, c, "delivery", units) if w
        [s, units]
      end

      def add_supplies!(f, kind, n, why:, by: nil)
        return 0 if n.to_f.zero?

        f["supplies"][kind] = (f["supplies"][kind].to_f + n.to_f).round(3)
        f.delete("shortage") if n.to_f.positive? && f["shortage"]
        faction_dirty!(f)
        publish(:war_supply_changed, faction: f["id"], supply: kind, amount: n.to_f, total: f["supplies"][kind], why: why.to_s, by: by)
        n
      end

      # Takes supplies ({kind: amount}) or raises; all or nothing.
      def spend_supplies!(fid, cost, why)
        return true if cost.nil? || cost.empty?

        f = faction(fid) or raise ValidationError, "No such faction."
        cost = cost.to_h { |k, v| [k.to_s, v.to_f] }
        if (hook = @defs.hooks[:supply_rules].values.first)
          v = guarded("war_supply_rule") { hook.call(f["id"], why.to_s, cost, api) }
          return true if v == false

          cost = v.to_h { |k, n| [k.to_s, n.to_f] } if v.is_a?(Hash)
        end
        short = cost.select { |k, n| f["supplies"][k].to_f < n }
        raise ValidationError, "#{f['name']} lacks #{short.map { |k, n| "#{(n - f['supplies'][k].to_f).ceil} #{supply_name(k)}" }.join(', ')}." unless short.empty?

        cost.each { |k, n| add_supplies!(f, k, -n, why: why) }
        true
      end

      # Delivers supplies to an objective that needs them (from the
      # faction's stock): what a delivery requirement counts.
      def deliver!(c, d, kind, amount)
        w = war_for_objective(d.id) or raise ValidationError, "#{d.name} is not in play in any war."
        raise ValidationError, "You need to be at #{d.name}." unless c.room&.id == d["room"]

        fid = factions_of(c).find { |x| side_of(w, x) } or raise ValidationError, "You don't fight in that war."
        need = (d["supplies"] || {})[kind.to_s] or raise ValidationError, "#{d.name} needs no #{supply_name(kind)}."
        amount = [amount.to_f, need.to_f].min
        raise ValidationError, "Deliver a positive amount." unless amount.positive?

        spend_supplies!(fid, { kind.to_s => amount }, "delivery")
        got = (((objective_state(d.id)["delivered"] ||= {})[fid] ||= {})[kind.to_s] ||= 0.0)
        objective_state(d.id)["delivered"][fid][kind.to_s] = got + amount
        contribute!(w, c, "logistics", amount, target: "#{d.id}:#{kind}")
        state_dirty!
        amount
      end

      # Each tick: territories yield supplies; held objectives cost upkeep
      # during a fought war (short: captures slow down).
      def logistics_tick!(dt)
        return unless logistics_on?

        hours = dt / 3600.0
        @defs.all(:supply).each_value do |s|
          (s["generated"] || {}).each do |key, per_hour|
            territories_generating(key).each do |h|
              fid = managed_ref(h.controller) or next
              f = faction(fid) or next
              acc = ((@gen_acc ||= {})[[fid, s.id]] ||= 0.0) + (per_hour.to_f * hours)
              whole = acc.floor
              @gen_acc[[fid, s.id]] = acc - whole
              next unless whole.positive?

              max = (s["max"] || 1_000_000).to_i
              add_supplies!(f, s.id, [whole, max - f["supplies"][s.id].to_f].min, why: "territory") if f["supplies"][s.id].to_f < max
            end
          end
        end
        up = logistics("objective_upkeep") || {}
        return if up.empty?

        live_wars.select { |w| fighting?(w) }.each do |w|
          objectives_in(w).each do |d|
            fid = objective_state(d.id)["owner"] or next
            f = faction(fid) or next
            next if f["npc"] && f["members"].empty?

            cost = up.to_h { |k, v| [k.to_s, v.to_f * hours] }
            short = cost.any? { |k, n| f["supplies"][k].to_f < n }
            if short
              unless f["shortage"]
                f["shortage"] = now.round
                faction_dirty!(f)
                publish(:war_shortage, faction: fid, objective: d.id, war: w["id"])
                tell_members(f, "{red}#{f['name']} runs short of supplies: captures slow down.{x}")
              end
            else
              cost.each { |k, n| f["supplies"][k] = (f["supplies"][k].to_f - n).round(3) }
              faction_dirty!(f)
            end
          end
        end
      end

      def territories_generating(key)
        return [] unless territories.active?

        h = territories.holding(key.to_s)
        return [h] if h

        territories.holdings.select { |x| Array(x.defn&.[]("tags")).map(&:to_s).include?(key.to_s) }
      end
    end
  end
end
