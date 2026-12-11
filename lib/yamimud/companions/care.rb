# frozen_string_literal: true

module YamiMUD
  module Companions
    # Care (mixed into Companions::System): optional needs (hunger,
    # energy, maintenance, morale...) that fall with time. Nothing ticks:
    # a need is a value and the time it was set, worked out when read
    # (slower while the owner is away, or as a stable keeps it). Neglect
    # costs obedience and, while a need stays low, bond.
    module Care
      def care_defs(c) = Array(template_of(c)&.[]("care")).filter_map { |id| @defs.care(id) }

      def start_care!(c)
        cr = (cd(c)["cr"] ||= {})
        care_defs(c).each { |d| cr[d.id] ||= [d["max"].to_f, wall_now.round] }
      end

      # How much time has counted for care since `from`: a stored companion
      # or an absent owner's counts for less.
      def care_factor(c, d)
        case status(c)
        when "stored"
          sd = cd(c)["store"] && @defs.storage(cd(c)["store"]["id"])
          sd ? sd["care"].to_f : 0.0
        when "stowed", "dead" then d["offline"].nil? ? 0.0 : d["offline"].to_f
        else 1.0
        end
      end

      def need(c, id)
        d = @defs.care(id) or return nil
        v, at = (cd(c)["cr"] || {})[id] || [d["max"].to_f, wall_now]
        hours = [(wall_now - at.to_f) / 3600.0, 0.0].max
        (v.to_f - d["decay"].to_f * hours * care_factor(c, d)).clamp(0.0, d["max"].to_f)
      end

      def needs(c) = care_defs(c).to_h { |d| [d.id, need(c, d.id).round(1)] }

      def low_needs(c) = care_defs(c).select { |d| d["low"] && need(c, d.id) < d["low"].to_f }

      # Settles needs to now (values saved as they are; low ones cost bond
      # for the hours they were low).
      def settle_care(c)
        cr = (cd(c)["cr"] ||= {})
        changed = false
        care_defs(c).each do |d|
          cur = need(c, d.id)
          _, at = cr[d.id] || [nil, wall_now]
          hours = [(wall_now - at.to_f) / 3600.0, 0.0].max
          if d["low"] && d["bond_loss"].to_f.positive? && cur < d["low"].to_f && hours.positive?
            change_bond(c, -d["bond_loss"].to_f * hours, :neglect, quiet: true)
          end
          cr[d.id] = [cur.round(3), wall_now.round]
          changed = true
        end
        dirty(c) if changed
      end

      # Feeding (or repair, fuel, maintenance): the item must suit one of
      # the companion's needs (by prototype or tag) or its personality.
      def feed!(owner, c, item)
        raise ValidationError, "You must be carrying it." unless item.location.equal?(owner)
        raise ValidationError, "#{c.name} isn't here." unless c.room.equal?(owner.room)

        d = care_defs(c).find { |x| food_for?(x, item) } or raise ValidationError, "#{c.name} has no use for #{item.name}."
        favorite = Array(@defs.personality(cd(c)["p"])&.[]("foods")).include?(item.proto_id)
        settle_care(c)
        eco.atomic do
          guard(c)
          eco.set_aside(item, 1)
          pay!(owner, d["costs"]) if d["costs"]
          cr = cd(c)["cr"] ||= {}
          v = cr.dig(d.id, 0).to_f + (item["nourish"] || d["restore"] || d["max"]).to_f
          cr[d.id] = [[v, d["max"].to_f].min.round(3), wall_now.round]
          gain_bond(c, favorite ? :favorite : :feed)
          dirty(c)
          emit(:companion_fed, companion: c, owner: owner, need: d.id, item: item.proto_id)
        end
        @stats[:fed] += 1
        d
      end

      def food_for?(d, item)
        return true if Array(d["foods"]).include?(item.proto_id)

        tags = Array(d["tags"])
        return false if tags.empty?

        pd = world.prototype(item.proto_id)&.data || {}
        it = Array(item["tags"]) | Array(pd["tags"]) | Array(pd.dig("gear", "tags"))
        it.intersect?(tags)
      end

      # Care by an NPC here (a farrier, mechanic): restores what it can,
      # for its price.
      def tend!(owner, c)
        list = care_defs(c).select { |d| npc_here(owner, d["npcs"]) }
        raise ValidationError, "Nobody here can look after #{c.name}." if list.empty?

        eco.atomic do
          guard(c)
          list.each do |d|
            pay!(owner, d["costs"], payee: payee_for(npc_here(owner, d["npcs"])), sink: "companion care")
            (cd(c)["cr"] ||= {})[d.id] = [d["max"].to_f, wall_now.round]
          end
          dirty(c)
          emit(:companion_fed, companion: c, owner: owner, need: list.map(&:id).join(","), item: nil)
        end
        list
      end

      # Obedience lost to neglect (negative).
      def care_obey(c) = low_needs(c).sum { |d| d["obey"].to_f }
    end
  end
end
