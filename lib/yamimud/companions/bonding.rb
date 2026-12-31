# frozen_string_literal: true

module YamiMUD
  module Companions
    # Bond (mixed into Companions::System): how close a companion is to its
    # owner, gained by care, training, fighting together and time spent
    # together, lost to neglect, defeat and being left behind. Milestones
    # unlock what the bond profile says: abilities, modes, synchronization,
    # declared modifiers. Bond never turns into statistics by itself.
    module Bonding
      def bond_def(c) = @defs.bond(template_of(c)&.[]("bond")) || @defs.all(:bond).values.first
      def bond_max(c) = (bond_def(c)&.[]("max") || 100).to_f
      def bond(c) = cd(c)["bd"].to_f

      def gain_bond(c, event, mult = 1.0)
        d = bond_def(c) or return
        n = (d["gains"] || {})[event.to_s] or return
        change_bond(c, n.to_f * mult, event)
      end

      def lose_bond(c, event, mult = 1.0)
        d = bond_def(c) or return
        n = (d["losses"] || {})[event.to_s] or return
        change_bond(c, -n.to_f * mult, event)
      end

      # Bond changes (clamped to 0..max); milestones crossed upward are
      # reached once (kept if bond falls back: unlocks are earned), events
      # follow the commit.
      def change_bond(c, delta, why, quiet: false)
        return if delta.zero? || !companion?(c)

        was = bond(c)
        now = (was + delta).clamp(0.0, bond_max(c)).round(3)
        return if now == was

        cd(c)["bd"] = now
        c["bond"] = now.round(2)
        owner = owner_of(c)
        emit(:companion_bond_changed, companion: c, owner: owner, from: was, to: now, reason: why.to_s) unless quiet && delta.abs < 1
        reached = []
        ((bond_def(c) || {})["milestones"] || {}).sort_by { |k, _| k.to_f }.each do |k, m|
          next unless now >= k.to_f && !Array(cd(c)["bm"]).include?(k.to_s)

          (cd(c)["bm"] ||= []) << k.to_s
          reached << [k, m]
        end
        reached.each do |k, m|
          Array(m.dig("unlocks", "abilities")).each { |ab| learn_quietly(c, ab) }
          tell(owner, m["message"] || "Your bond with #{c.name} deepens: #{m['name'] || k}.") if owner
          emit(:companion_bond_threshold_reached, companion: c, owner: owner, milestone: k.to_s, name: m["name"])
        end
        apply_passives(c) unless reached.empty?
        dirty(c)
      end

      # Everything a companion's milestones have unlocked of one kind.
      def unlocked(c, key)
        ms = (bond_def(c) || {})["milestones"] || {}
        Array(cd(c)["bm"]).flat_map { |k| Array(ms.dig(k, "unlocks", key)) }
      end

      def unlocked?(c, key) = Array(cd(c)["bm"]).any? { |k| (bond_def(c) || {}).dig("milestones", k, "unlocks", key) == true }

      def next_milestone(c)
        ((bond_def(c) || {})["milestones"] || {}).sort_by { |k, _| k.to_f }.find { |k, _| !Array(cd(c)["bm"]).include?(k.to_s) }
      end

      # Time together (applied lazily when the owner acts or leaves).
      def settle_time_bond(c)
        last = cd(c)["tb"].to_f
        # (1.0.37) by the minute, and marked: it was written at every act of
        # the owner's without the world knowing it had to save it
        return if last.positive? && (wall_now - last).between?(0, 60)

        cd(c)["tb"] = wall_now.round
        dirty(c)
        return if last.zero? || status(c) != "active"

        hours = [(wall_now - last) / 3600.0, 24.0].min
        gain_bond(c, :time, hours * policy("bond_time").to_f) if hours.positive?
      end
    end
  end
end
