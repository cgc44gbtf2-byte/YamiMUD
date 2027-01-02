# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # A machine's energy shield (mixed into System): a resource of the machine
    # that takes the damage of attacks before its hull does. It holds while the
    # machine's power feeds it: a share of power below the default lets part of
    # each blow through, none lets everything through. Nothing hits the
    # components or the people behind what it took. It fills again with the
    # power tick, some time after the last hit, for energy.
    #
    # Policy "shield": resource (its id; false: no shields), share (0..1 of a blow
    # it can take at full power), regen (share of its maximum per second),
    # wait (seconds without a hit before it fills), energy (per point filled).
    module Shields
      def shield_of(v)
        return nil unless controllable?(v)

        id = policy("shield")["resource"] or return nil
        rpg.resources? && rpg.block(v)&.has_resource?(id.to_s) ? id.to_s : nil
      end

      # 0..1: how well its power keeps the shield up.
      def shield_strength(v) = biological?(v) ? 1.0 : channel_factor(v, "shields").clamp(0.0, 1.0)

      # Combat asks how a blow is split: [[entity, resource, amount]].
      def share_damage(defender, total, _act)
        @shielded = nil
        return nil unless defender.is_a?(Vehicle) && (id = shield_of(defender))

        pol = policy("shield")
        vd(defender)["sh_at"] = wall_now.round(1)
        n = [total.to_f * pol["share"].to_f.clamp(0.0, 1.0) * shield_strength(defender), rpg.resource_value(defender, id).to_f].min.round(4)
        return nil unless n.positive?

        @shielded = [defender, n]
        [[defender, id, n]]
      end

      # What of the blow just struck stayed in the shield; told to the crew.
      def shield_took(v)
        held, n = @shielded
        @shielded = nil
        return 0.0 unless held.equal?(v)

        id = shield_of(v)
        left = id ? rpg.resource_value(v, id).to_f : 0.0
        text = left < 0.5 ? "{!vehicle}{@warn}The shield of #{v.name} takes #{n.round} damage and fails!{x}" : "{!vehicle}{@absorb}The shield of #{v.name} takes #{n.round} damage (#{left.round} left).{x}"
        to = audience(v)
        c = controller(v)
        to << c if c.is_a?(Character) && !to.include?(c)
        to.each { |p| styled(p, text) }
        publish(:shield_hit, vehicle: v, amount: n, left: left)
        n
      end

      # With each power tick (inside its transaction): on, the machine's changes.
      def recharge_shield(v, on, seconds)
        id = shield_of(v) or return
        room = rpg.resource_max(v, id).to_f - rpg.resource_value(v, id).to_f
        return unless room.positive?

        pol = policy("shield")
        at = vd(v)["sh_at"]
        return if at && wall_now - at.to_f < pol["wait"].to_f

        n = [rpg.resource_max(v, id).to_f * pol["regen"].to_f * shield_strength(v) * seconds, room].min
        return unless n.positive?

        res = power_def(v)&.[]("resource")
        if res && rpg.block(v).has_resource?(res) && (each = pol["energy"].to_f).positive?
          have = rpg.resource_value(v, res).to_f - 1.0 # never its last energy
          n = [n, have / each].min
          return unless n.positive?

          on.consume(res, n * each, partial: true)
        end
        on.restore(id, n)
      end
    end
  end
end
