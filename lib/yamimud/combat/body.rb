# frozen_string_literal: true

module YamiMUD
  module Combat
    # Body-part targeting and injuries (mixed into Combat::System). Both
    # are optional: without an anatomy, combat is plain health; with
    # injuries off (policy), hits never wound beyond health.
    #
    # Anatomy parts (hit_anatomy) map to equipment parts ("covers"), so the
    # armor that covers a part is the armor that protects it. Parts can be
    # missing (combat_data "lost"), disabled by injuries, or added (prop
    # "extra_parts"); a vehicle's anatomy could name components the same way.
    module Body
      SEVERITY = { "minor" => 1, "moderate" => 2, "severe" => 3, "critical" => 4 }.freeze

      def anatomy_of(entity)
        id = proto_combat(entity)["anatomy"] || entity["anatomy"] || policy("anatomy")
        @defs.anatomy(id)
      end

      def parts_of(entity)
        an = anatomy_of(entity) or return {}
        parts = an["parts"].dup
        extra = entity["extra_parts"]
        parts = parts.merge(extra) if extra.is_a?(Hash)
        lost = Array(entity.combat_data["lost"])
        parts.reject { |id, _| lost.include?(id) }
      end

      # Where a hit lands: the aimed part (a called shot), else by part
      # weights. nil without an anatomy.
      def hit_part(defender, a, rng)
        parts = parts_of(defender)
        return nil if parts.empty?

        aimed = a.data[:part]
        return aimed if aimed && parts.key?(aimed)

        total = parts.sum { |_, p| (p["weight"] || 1).to_f }
        r = rng.rand * total
        parts.each do |id, p|
          r -= (p["weight"] || 1).to_f
          return id if r <= 0
        end
        parts.keys.last
      end

      # Aiming at a small part is harder: the smaller its share of the body.
      def part_penalty(a, defender)
        aimed = a.data[:part] or return 0.0
        parts = parts_of(defender)
        p = parts[aimed] or return 0.0
        share = (p["weight"] || 1).to_f / parts.sum { |_, x| (x["weight"] || 1).to_f }
        -(1.0 - share) * 0.3
      end

      def part_covers(defender, part)
        p = parts_of(defender)[part] or return [part]
        list = Array(p["covers"])
        list.empty? ? [part] : list
      end

      def part_name(defender, part) = parts_of(defender).dig(part, "name") || part.to_s.tr("_", " ")

      # -- injuries ---------------------------------------------------------------------------

      def injuries_enabled? = policy("injuries") != false && !@defs.all(:injury).empty?

      def injuries(entity)
        now = wall_now
        list = Array(entity.combat_data["inj"])
        live = list.select { |i| i["heal"].nil? || i["heal"].to_f > now }
        if live.size != list.size
          live.empty? ? entity.combat_data.delete("inj") : entity.combat_data["inj"] = live
          dirty(entity)
        end
        live
      end

      # A hit wounds when a component's damage is large enough (as a share
      # of the target's maximum health) for an injury type that matches its
      # damage type and the part hit; the most severe match applies.
      def injure!(defender, o, comps)
        maxh = rpg.resource_max(defender, vital_id(defender)).to_f
        return nil unless maxh.positive?

        best = nil
        comps.each do |c|
          next unless c["final"].to_f.positive?

          pct = 100.0 * c["final"] / maxh
          @defs.all(:injury).each_value do |inj|
            next if inj["threshold"].to_f > pct
            next unless Array(inj["types"]).empty? || inj["types"].include?(c["type"])
            next unless Array(inj["categories"]).empty? || inj["categories"].include?(c["category"])
            next unless Array(inj["parts"]).empty? || (o.part && inj["parts"].include?(o.part))

            rank = [SEVERITY[inj["severity"]] || 1, inj["threshold"].to_f]
            best = [inj, c] if best.nil? || (rank <=> [SEVERITY[best[0]["severity"]] || 1, best[0]["threshold"].to_f]).positive?
          end
        end
        return nil unless best

        apply_injury(defender, best[0], part: o.part, type: best[1]["type"], by: o.attacker)
      end

      def apply_injury(entity, inj, part: nil, type: nil, by: nil)
        now = wall_now
        id = "i#{@injury_seq += 1}#{(now * 1000).to_i % 100_000}"
        rec = { "id" => id, "type" => inj.id, "part" => part, "dmg" => type, "sev" => inj["severity"] || "minor",
                "at" => now.round(1), "heal" => inj["heal"] ? (now + inj["heal"].to_f).round(1) : nil }.compact
        rec["bleed"] = inj["bleed"] if inj["bleed"]
        (entity.combat_data["inj"] ||= []) << rec
        entity.combat_data["inj"].shift while entity.combat_data["inj"].size > 32
        apply_injury_mods(entity, inj, rec)
        set_state(entity, inj["state"], source: "injury:#{id}") if inj["state"]
        if inj["disable"] && part
          (entity.combat_data["disabled"] ||= []) << part unless Array(entity.combat_data["disabled"]).include?(part)
          disabled_part!(entity, part)
        end
        schedule_bleed(entity, rec) if rec["bleed"]
        schedule_worsen(entity, rec, inj) if inj["worsens"]
        dirty(entity)
        @stats[:injuries] += 1
        where = part ? " to your #{part_name(entity, part)}" : ""
        # (a rider or owner hears it of their mount or companion, by name)
        theirs = part ? " to its #{part_name(entity, part)}" : ""
        tell(entity, { "standard" => "{@hit_you}#{inj['message'] || "You suffer #{a_word(inj.name.downcase)}#{where}."}{x}",
                       proxy: { "standard" => "{@hit_you}#{cap(entity.pn)} suffers #{a_word(inj.name.downcase)}#{theirs}.{x}" } })
        publish(:combat_injury_applied, entity: entity, injury: rec, by: by)
        rec
      end

      def a_word(s) = "#{%w[a e i o u].include?(s[0]) ? 'an' : 'a'} #{s}"

      def apply_injury_mods(entity, inj, rec)
        mods = Array(inj["mods"])
        return if mods.empty? || !rpg.enabled? || !rpg.block(entity)

        dur = rec["heal"] ? rec["heal"] - rec["at"] : nil
        rpg.transaction(entity, reason: :injury) do |tx|
          mods.each_with_index do |m, i|
            spec = m.merge("source" => "injury:#{rec['id']}", "id" => "inj:#{rec['id']}:#{i}", "category" => "injury")
            spec["duration"] = dur if dur
            tx.apply(spec)
          end
        end
      rescue ValidationError => e
        Log.warn("combat injury mods: #{e.message}")
      end

      # Treatment (future medical skills, potions, rest): ends an injury
      # and what it does.
      def treat(entity, injury_id, by: nil)
        list = Array(entity.combat_data["inj"])
        rec = list.find { |i| i["id"] == injury_id } or raise ValidationError, "No such injury."
        list.delete(rec)
        entity.combat_data.delete("inj") if list.empty?
        rpg.remove_modifiers(entity, source: "injury:#{rec['id']}") if rpg.enabled? && rpg.block(entity)
        clear_state_from(entity, "injury:#{rec['id']}")
        if rec["part"] && list.none? { |i| i["part"] == rec["part"] && @defs.injury(i["type"])&.[]("disable") }
          Array(entity.combat_data["disabled"]).delete(rec["part"])
          entity.combat_data.delete("disabled") if Array(entity.combat_data["disabled"]).empty?
        end
        dirty(entity)
        publish(:combat_injury_treated, entity: entity, injury: rec, by: by)
        rec
      end

      # (1.0.42) A wound stops bleeding, and stays a wound: what else it does
      # lasts as long as it would have.
      def staunch(entity, injury_id)
        rec = Array(entity.combat_data["inj"]).find { |i| i["id"] == injury_id } or raise ValidationError, "No such injury."
        return false unless rec.delete("bleed")

        dirty(entity)
        true
      end

      # A disabled part: what it holds can no longer be used (the item is
      # taken off and kept), and actions needing it are refused.
      def disabled_part!(entity, part)
        p = parts_of(entity)[part] or return
        return unless p["grip"] && gear.enabled?

        hand_items(entity).each do |i|
          keys = gear.worn_items(entity)[i] || []
          next unless keys.any? { |k| Array(p["covers"]).include?(k.split(".").first) || Array(p["covers"]).include?(gear.defs.slot(k.split(".").first)&.[]("part")) }

          YamiMUD.best_effort("combat: unequip on injury") { gear.unequip(entity, i, reason: :injury) }
          tell(entity, "{red}You can no longer hold #{i.name}!{x}")
        end
      end

      def disabled_parts(entity) = Array(entity.combat_data["disabled"])

      def part_restriction(entity, d)
        disabled = disabled_parts(entity)
        return nil if disabled.empty?

        parts = parts_of(entity)
        disabled.each do |pid|
          req = Array(parts.dig(pid, "required_for"))
          return "your #{part_name(entity, pid)} is useless" if req.include?(d["category"]) || req.include?(d.id) || req.include?(d["kind"])
        end
        nil
      end

      def injury_restriction(entity, d)
        injuries(entity).each do |rec|
          inj = @defs.injury(rec["type"]) or next
          r = Array(inj["restrict"])
          return "#{inj.name.downcase}" if r.include?(d["category"]) || r.include?(d.id) || r.include?(d["kind"]) || r.include?("all")
        end
        nil
      end

      # Bleeding: health lost at intervals until it stops (each tick is one
      # transaction with an op id).
      def schedule_bleed(entity, rec)
        b = rec["bleed"]
        interval = [(b["interval"] || 3).to_f, 0.5].max
        until_t = rec["at"].to_f + (b["seconds"] || 30).to_f
        tick = lambda do
          next unless entity.world && alive?(entity) && wall_now < until_t
          next unless Array(entity.combat_data["inj"]).any? { |i| i["id"] == rec["id"] && i["bleed"] }

          # The tick's number comes from the time since the injury, so a
          # restart resumes the count (a counter restarting at 1 would
          # repeat operation ids the entity remembers, and bleed nothing).
          n = ((wall_now - rec["at"].to_f) / interval).floor
          amount = (b["rate"] || 1).to_f
          begin
            rpg.atomic(reason: :damage, op_id: "bld#{rec['id']}#{n}") { |x| x.on(entity).consume(vital_id(entity), amount, partial: true) }
          rescue ValidationError
            next # this interval's blood is already spilt
          end
          # (1.0.12) damage over time: a line players may filter (combat_ticks); the amount to those who bleed
          # (1.0.13) an injury's bleed may say what it is ("text": "You burn.",
          # "short": "burn", "proxy": "%s burns."); bleeding by default
          you = b["text"] || "You bleed."
          short = b["short"] || "bleed"
          them = (b["proxy"] || "%s bleeds.").to_s.sub("%s") { cap(entity.pn) } # (a plain substitution: never a format string)
          tell(entity, { "standard" => "{!dot} {@hit_you}#{you}{x} {@dmg_in}(#{amount.to_f.round}){x}", "compact" => "{!dot} {@dmg_in}#{short} -#{amount.to_f.round}{x}",
                         cat: :ticks, proxy: { "standard" => "{@hit_you}#{them}{x}", cat: :ticks } })
          publish(:combat_bleed, entity: entity, injury: rec, amount: amount)
          check_defeat(entity, by: nil, act: nil)
          @timeline.after(interval, order: 7, key: skey(entity), label: "bleed") { tick.call }
        end
        @timeline.after(interval, order: 7, key: skey(entity), label: "bleed") { tick.call }
      end

      def schedule_worsen(entity, rec, inj)
        w = inj["worsens"]
        @timeline.after(w["seconds"].to_f, order: 8, key: skey(entity), label: "worsen") do
          live = Array(entity.combat_data["inj"]).find { |i| i["id"] == rec["id"] }
          nxt = @defs.injury(w["into"])
          if live && nxt && entity.world
            treat(entity, rec["id"], by: "worsened")
            apply_injury(entity, nxt, part: rec["part"], type: rec["dmg"])
          end
        end
      end

      # After a login or restart: bleeding that was still going resumes.
      def resume_injuries(entity)
        injuries(entity).each { |rec| schedule_bleed(entity, rec) if rec["bleed"] }
      end
    end
  end
end
