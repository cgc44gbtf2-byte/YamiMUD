# frozen_string_literal: true

module YamiMUD
  module Companions
    # Synchronization (mixed into Companions::System): owner and companion
    # joined for a while. Declared modifiers on both (RPG transactions, under
    # one source each, removed when it ends), shared senses (flags on the
    # owner), and part of the harm done to the owner taken by the companion.
    # It ends on expiry, separation by defeat, dismissal, storage or logout,
    # and everything it gave goes with it.
    #
    # The synchronization records whom it joined ("o"), so it is always
    # undone on that character, whoever owns the companion afterwards.
    # end_sync! is the one place it ends: release, transfer, fusion,
    # storage, dismissal, defeat, destruction, logout and expiry all go
    # through it, and inside an economy unit it is put back if the unit
    # fails.
    module Synchronization
      SYNC_SOURCE = "companion_sync"

      def sync_defs_for(c) = @defs.all(:sync).values.select { |s| Array(s["templates"]).empty? || Array(s["templates"]).include?(cd(c)["t"]) }
      def synced?(c) = c.respond_to?(:companion_data?) && c.companion_data? && !cd(c)["sync"].nil?

      # The character a synchronization joined (online), else its owner.
      def sync_partner(c)
        id = cd(c)["sync"]&.[]("o") || owner_id(c)
        id && world.players.find { |p| p.id == id }
      end

      def synchronize!(owner, c, word = nil)
        require_owner!(owner, c)
        raise ValidationError, "#{c.name} must be with you." unless c.room&.equal?(owner.room)
        raise ValidationError, "You are already synchronized with #{c.name}." if synced?(c)
        raise ValidationError, "You can be synchronized with one companion at a time." if companions_of(owner).any? { |x| synced?(x) }

        list = sync_defs_for(c)
        d = (word && list.find { |s| s.id == word || s.name.to_s.downcase.start_with?(word.to_s.downcase) }) || list.first
        raise ValidationError, "You can't synchronize with #{c.name}." unless d
        raise ValidationError, "Your bond with #{c.name} isn't strong enough (#{d['bond']})." if d["bond"] && bond(c) < d["bond"].to_f
        raise ValidationError, "Your bond hasn't opened that to you." if (bond_def(c)&.[]("milestones") || {}).any? { |_, m| m.dig("unlocks", "sync") } && !unlocked?(c, "sync")

        wait = cd(c)["syc"].to_f - wall_now
        raise ValidationError, "You must wait before synchronizing again (#{wait.ceil}s)." if wait.positive?

        ok, why = check_req(d["requires"], owner, actor: owner, companion: c)
        raise ValidationError, "You can't: #{why}." unless ok

        eco.atomic do
          guard(c)
          pay!(owner, d["costs"], sink: "synchronization")
          cd(c)["sync"] = { "id" => d.id, "o" => owner.id, "until" => (wall_now + d["duration"].to_f).round(1) }
          cd(c)["syc"] = (wall_now + d["duration"].to_f + d["cooldown"].to_f).round(1)
          apply_sync(owner, c, d)
          snapshot = cd(c)["sync"].dup
          eco.on_rollback { remove_sync_effects(owner, c, snapshot) }
          dirty(c)
          emit(:companion_synchronized, companion: c, owner: owner, sync: d.id, until: cd(c)["sync"]["until"])
        end
        timer(c, :sync, d["duration"].to_f) { end_sync!(c, reason: :expired) }
        Array(d["fx"]).each { |fx| YamiMUD.best_effort("companions: fx") { @engine.appearance.apply_entity_effect(c, fx) } }
        @stats[:synced] += 1
        d
      end

      def apply_sync(owner, c, d)
        if rpg.enabled?
          [[owner, d["owner_mods"]], [c, d["companion_mods"]]].each do |e, mods|
            next unless rpg.block(e)

            list = Array(mods).each_with_index.map { |m, i| mod_spec(m, SYNC_SOURCE, "#{SYNC_SOURCE}:#{c.id}:#{i}") }
            valid = list.select { |s| s["stat"] ? rpg.defs.stats.key?(s["stat"]) : rpg.defs.resources.key?(s["resource"]) }
            have = rpg.block(e).modifiers.map(&:id)
            valid.reject! { |s| have.include?(s["id"]) } # (applied once, whatever calls this again)
            next if valid.empty?

            begin
              rpg.transaction(e, reason: :companion_sync) { |tx| valid.each { |s| tx.apply(s) } }
            rescue ValidationError => x
              Log.warn("companions: synchronization modifiers: #{x.message}")
            end
          end
        end
        # senses: flags on the owner for its duration (observer flags such as
        # sense_magic, or any a pack's conditions read); only those the
        # owner did not have are taken away again
        added = Array(d["senses"]).reject { |s| owner.flag?(s) }
        added.each { |s| owner.set_flag(s) }
        cd(c)["sync"]["flags"] = Array(cd(c)["sync"]["flags"]) | added if cd(c)["sync"]
        owner.instance_variable_set(:@companion_sync, c.id)
      end

      # Takes away what a synchronization gave: modifiers on both, the
      # senses (flags) it added, the partner's reference.
      def remove_sync_effects(partner, c, sync)
        [partner, c].compact.each do |e|
          next unless rpg.enabled? && (b = rpg.block(e))

          ids = b.modifiers.select { |m| m.source == SYNC_SOURCE && m.id.start_with?("#{SYNC_SOURCE}:#{c.id}:") }.map(&:id)
          next if ids.empty?

          YamiMUD.best_effort("companions: sync end") { rpg.transaction(e, reason: :companion_sync) { |tx| ids.each { |id| tx.remove(id) } } }
        end
        return unless partner

        Array(sync&.[]("flags")).each { |f| partner.clear_flag(f) }
        partner.instance_variable_set(:@companion_sync, nil) if partner.instance_variable_get(:@companion_sync) == c.id
      end

      # The one way a synchronization ends. Inside an economy unit it comes
      # back (effects, flags, timer) if the unit fails.
      def end_sync!(c, reason: :ended)
        return unless synced?(c)

        partner = sync_partner(c)
        was = Gear.deep_copy(cd(c)["sync"])
        remove_sync_effects(partner, c, was)
        cd(c)["sync"] = nil
        cancel_timer(c, :sync)
        dirty(c)
        if eco.in_unit?
          eco.on_rollback do
            d = @defs.sync(was["id"])
            if c.world && partner&.world && d && was["until"].to_f > wall_now
              c.companion_data["sync"] = Gear.deep_copy(was)
              apply_sync(partner, c, d)
              timer(c, :sync, was["until"].to_f - wall_now) { end_sync!(c, reason: :expired) }
            end
          end
        end
        tell(partner, "Your synchronization with #{c.name} ends.") if partner && reason != :quiet
        emit(:companion_synchronization_ended, companion: c, owner: partner, sync: was["id"], reason: reason.to_s)
      end

      def end_sync_quietly(c)
        end_sync!(c, reason: :quiet) if synced?(c)
      end

      # The combat extension's share_damage: the part of a blow on a
      # synchronized character its companion takes, no more than the
      # companion can lose ([[companion, resource, amount]]). Combat takes it
      # from the companion and the rest from the character in one
      # transaction, and defeats the companion through its own rules.
      def damage_shares(target, total)
        return nil unless target.is_a?(Character) && (cid = target.instance_variable_get(:@companion_sync)) && total.to_f.positive?

        c = world.find(cid)
        return nil unless c && synced?(c) && cd(c)["sync"]["o"] == target.id && owner_id(c) == target.id
        return nil unless status(c) == "active" && (d = @defs.sync(cd(c)["sync"]["id"]))

        f = d["share_damage"].to_f
        cv = combat.vital_id(c)
        return nil unless f.positive? && cv && rpg.block(c)&.has_resource?(cv)

        n = [total.to_f * f, rpg.resource_value(c, cv).to_f].min.round(4)
        return nil unless n.positive?

        @stats[:shared] += 1
        [[c, cv, n]]
      end
    end
  end
end
