# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Activation: snapshots, announcements, events after commit, and
    # the environment, advancement and combat triggers.
    # (part of Appearance::Effects; see appearance/effects.rb)
    module Effects
      # -- activation, events -------------------------------------------------------------------------

      # What a holder has in force now: {key => effect id} for worn and
      # carried items and the holder's own effects, and item scores.
      def fx_snapshot(holder)
        g = @engine.gear
        items = g.enabled? && Gear.holder?(holder) ? holder.items.select { |i| g.gear?(i) || i["appearance"] } : []
        now = {}
        scores = {}
        items.each do |i|
          item_effects(i).each { |a| now[a.key] = a.id }
          (i.instance_variable_get(:@fx_cache)&.[](3) || {}).each { |sid, info| scores["#{i.id}:#{sid}"] = [info["points"], info["thresholds"]] }
        end
        src = {}
        wearer_effects(holder).each do |a|
          next if a.item

          now[a.key] = a.id
          src[a.key] = a.sources.first
        end
        wearer_scores(holder).each { |sid, info| scores["e:#{sid}"] = [info["points"], info["thresholds"]] } if fx_uses[:scores]
        [now, scores, src]
      end

      # Called whenever what effects depend on may have changed (equipment
      # refreshed, an item changed, the environment, a move, an expiry).
      # Activations are announced once final: at once, or when an economy
      # unit commits; never while one is rolled back.
      def fx_check(holder)
        return unless effects_on? && holder && (Gear.holder?(holder) || holder.is_a?(Actor))
        return if @fx_checking&.include?(holder)

        (@fx_checking ||= {}.compare_by_identity)[holder] = true
        begin
          fx_unlock_check(holder)
          snap = fx_snapshot(holder)
          pub = holder.instance_variable_get(:@fx_pub)
          if pub.nil?
            holder.instance_variable_set(:@fx_pub, snap) # (the first look: what is there is not news)
            return
          end
          holder.instance_variable_set(:@fx_sig, snap)
          return if pub == snap

          eco = @engine.economy
          return if eco.rolling_back?

          eco.in_unit? ? eco.after_commit { publish_fx(holder) } : publish_fx(holder)
        ensure
          @fx_checking.delete(holder)
        end
      end

      def publish_fx(holder)
        now = holder.instance_variable_get(:@fx_sig) or return
        was = holder.instance_variable_get(:@fx_pub) || [{}, {}, {}]
        return if now == was

        holder.instance_variable_set(:@fx_pub, now)
        bump(holder)
        on = now[0].keys - was[0].keys
        off = was[0].keys - now[0].keys
        combined = false
        # (item_id always: an item merged into a stack or destroyed is no
        # longer found, and its effect is still an item's, not the wearer's)
        off.each do |k| # (what ends first: "the glow fades", then "flames kindle")
          iid = k.start_with?("i:") ? k.split(":")[1] : nil
          item = iid && world.find(iid)
          d = @defs.effect(was[0][k])
          combined ||= iid.nil?
          fx_event(:deactivated, holder: holder, item: item, item_id: iid, effect: was[0][k], category: d&.[]("category"),
                                 source: iid ? "item:#{iid}" : (was[2] || {})[k])
          # (said only of what is still theirs: an item given away or gone ends quietly)
          announce(holder, item, d, "deactivate") if d && (iid.nil? || (item && @engine.gear.carrier_of(item).equal?(holder)))
        end
        on.each do |k|
          iid = k.start_with?("i:") ? k.split(":")[1] : nil
          item = iid && world.find(iid)
          d = @defs.effect(now[0][k]) or next
          combined ||= iid.nil?
          fx_event(:activated, holder: holder, item: item, item_id: iid, effect: d.id, category: d["category"],
                               source: iid ? "item:#{iid}" : (now[2] || {})[k])
          live = iid ? nil : wearer_effects(holder).find { |x| x.key == k }
          announce(holder, item, d, "activate", live) if iid.nil? || item
        end
        if combined
          ids = now[0].select { |k2, _| k2.start_with?("w:") }.values
          @engine.events.publish(:combined_equipment_effect_changed, holder: holder, effects: ids)
          @engine.events.publish(:combined_appearance_effect_changed, entity: holder, holder: holder, effects: ids)
        end
        (now[1].keys | was[1].keys).each do |k|
          a = was[1][k]
          b = now[1][k]
          next if a == b

          iid, sid = k.split(":", 2)
          item = iid == "e" ? nil : world.find(iid) # ("e:<score>": the entity's own)
          @engine.events.publish(:appearance_score_changed, holder: holder, entity: holder, item: item, item_id: iid == "e" ? nil : iid,
                                                            score: sid, points: b ? b[0] : 0, was: a ? a[0] : 0)
          ((b ? b[1] : []) - (a ? a[1] : [])).each do |t|
            @engine.events.publish(:appearance_threshold_reached, holder: holder, entity: holder, item: item, item_id: iid == "e" ? nil : iid,
                                                                  score: sid, threshold: t, points: b[0])
          end
        end
        refresh_watchers(holder.room) if holder.respond_to?(:room) && holder.room
      end

      # An activation message: to the holder ("Flames kindle along your
      # sword.") and to those in the room who can see the effect.
      # Both names for each event (0.25.0): equipment_effect_* as before,
      # appearance_effect_* for every entity (with `entity` and `source`).
      def fx_event(kind, **payload)
        @engine.events.publish(:"equipment_effect_#{kind}", **payload)
        @engine.events.publish(:"appearance_effect_#{kind}", entity: payload[:holder], **payload)
      end

      def announce(holder, item, d, key, live = nil)
        return unless d && d[key]

        fx = item ? item_fx(item) : (holder.appearance_data? ? holder.appearance_data["fx"] || {} : {})
        a = live || Active.new(defn: d, item: item, sources: [], custom: (fx["custom"] || {})[d.id], hidden: Array(fx["hidden"]).include?(d.id))
        if holder.respond_to?(:send_text) && fx_mode(holder) != "off" && effect_seen(a, holder, owner: true, level: :full) == :full
          t = fx_text(a, key, mode: fx_mode(holder), pronoun: @defs.pronoun_set("it"), owner_ref: "your")
          holder.send_text(Grammar.cap(t)) if t
        end
        shown = item.nil? || Gear::ItemData.worn?(item) # (others see effects on what is worn, and around the wearer)
        return unless shown && holder.respond_to?(:room) && holder.room && Gear.holder?(holder)

        cov = cached_coverage(holder)
        by_item = cov.items.to_h { |w| [w.item, w] }
        holder.room.contents.each do |o|
          next unless o.is_a?(Character) && !o.equal?(holder)
          next if fx_mode(o) == "off" || a.hidden

          # (seen as the effect would be: lit, uncovered, in sight; a
          # deactivation too, though it is gone from the list)
          seen = effect_seen(a, o, owner: false, level: perception(o, holder), worn: item && (by_item[item] || :missing), cov: cov,
                                   near: same_place?(o, holder), holder: holder)
          next unless seen == :full

          t = fx_text(a, key, mode: fx_mode(o), pronoun: look_pronoun(holder), owner_ref: owner_word(holder, o))
          o.send_text(Grammar.cap(t)) if t
        end
      end

      # Effects whose conditions read the environment: re-checked when the
      # hour, weather or a world condition changes (only for those who have
      # such candidates), and on every move.
      def fx_env_changed
        return unless effects_on? && env_dependent?

        @light_memo&.clear # (the hour or weather just changed: read it afresh)
        # (players: what they wear is announced; anyone's effects are
        # recomputed whenever looked at regardless)
        world.players.each { |c| YamiMUD.best_effort("effects: environment") { fx_check(c) } }
      end

      def env_dependent?
        return @env_dep[1] if @env_dep && @env_dep[0] == @defs.version

        @env_dep = [@defs.version, @defs.all(:effect).values.any? { |d| cond_uses_env?(d["when"]) || cond_uses_env?(d["off_when"]) }]
        @env_dep[1]
      end

      def cond_uses_env?(c)
        case c
        when Hash then c.any? { |k, v| ENV_CONDS.include?(k) || %w[terrain indoors room_flag time].include?(k) || cond_uses_env?(v) }
        when Array then c.any? { |x| cond_uses_env?(x) }
        else false
        end
      end

      # An effect whose unlock names a track and level is unlocked for whoever
      # advances an item that far.
      def fx_advanced(actor, track, level)
        return unless effects_on? && actor.is_a?(Character)

        @defs.all(:effect).each_value do |d|
          u = d["unlock"] or next
          next unless u["track"].to_s == track.to_s && level.to_i >= u["level"].to_i

          YamiMUD.best_effort("effects: unlock") { unlock_effect(actor, d.id, source: "advancement:#{track}") }
        end
      end

      # A strike with a weapon whose effect has a "combat" text: one line,
      # to each who can see the effect, at most once per combat_flourish
      # seconds per weapon (fights stay readable).
      def combat_flourish(attacker, item)
        return unless effects_on? && item.is_a?(Item) && attacker.respond_to?(:room) && attacker.room

        gap = policy("combat_flourish").to_f
        last = item.instance_variable_get(:@fx_flourish)
        return if gap.positive? && last && wall_now - last < gap

        a = item_effects(item).find { |x| x.defn["combat"] && !x.hidden } or return
        item.instance_variable_set(:@fx_flourish, wall_now)
        attacker.room.contents.each do |o|
          next unless o.is_a?(Character)
          next if fx_mode(o) == "off"
          next unless flourish_for?(o, o.equal?(attacker))

          if o.equal?(attacker)
            next unless effect_seen(a, o, owner: true, level: :full) == :full

            t = fx_text(a, "combat", mode: fx_mode(o), pronoun: @defs.pronoun_set("it"), owner_ref: "your")
          else
            seen = visible_effects(attacker, o).find { |x, how| x.id == a.id && how == :full && x.item.equal?(item) } or next
            t = fx_text(seen.first, "combat", mode: fx_mode(o), pronoun: look_pronoun(attacker), owner_ref: owner_word(attacker, o))
          end
          o.send_text(Grammar.cap(t)) if t
        end
      end

      # (1.0.12) Who reads a weapon's flourish, by their combat display:
      # their own weapon's in every mode but compact; others' only in the
      # cinematic mode (a party of seven flaming blades was a line a blow).
      def flourish_for?(reader, own)
        mode = ::YamiMUD::Presentation::Prefs.get(@engine, reader, "combat").to_s
        return false if %w[compact minimal].include?(mode)

        own || mode == "cinematic"
      rescue StandardError
        true
      end

      # Cosmetics an entity earns by reaching something (0.25.0): an
      # effect's unlock `when` (a companion's evolution stage or bond, a
      # character's quest or achievement flag, ...), checked whenever its
      # effects are; unlocked once, on that entity.
      def fx_unlock_check(e)
        list = unlock_whens
        return if list.empty? || @engine.economy.rolling_back?

        list.each do |d|
          next if fx_unlocked?(e, d.id) || !eligible?(d, e)
          next unless cond_met?(d.dig("unlock", "when"), nil, nil, e, {})

          YamiMUD.best_effort("effects: unlock") { unlock_effect(e, d.id, source: "condition") }
        end
      end

      def unlock_whens
        return @unlock_whens[1] if @unlock_whens && @unlock_whens[0] == @defs.version

        @unlock_whens = [@defs.version, @defs.all(:effect).values.select { |d| d.dig("unlock", "when") }]
        @unlock_whens[1]
      end
    end
  end
end
