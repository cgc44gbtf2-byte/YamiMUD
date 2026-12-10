# frozen_string_literal: true

module YamiMUD
  module Appearance
    # Disguises (mixed into Appearance::System). A disguise changes how
    # someone looks, never who they are: the character underneath is
    # untouched, and taking it off puts everything back.
    #
    # Two sources:
    #   * worn items whose look names a disguise template (masks, helmets,
    #     hoods, wigs, voice modulators): in force while worn, nothing
    #     stored (the equipment system knows what is worn);
    #   * applied disguises (makeup, prosthetics, illusions, abilities,
    #     devices): entity data "dg", with an optional expiry.
    #
    # Seeing through one: a sense the disguise names in "defeated_by" (or
    # one the policy lets see illusions or know people by other means)
    # always does; otherwise one check per observer and disguise, from the
    # policy's "detect" weights against its difficulty. A failed check
    # reveals nothing: the observer simply sees the disguise. Successes
    # are remembered (the observer's "dt"); `recognize` tries again,
    # deliberately, after a cooldown.
    module Disguise
      def disguises(e)
        out = []
        g = @engine.gear
        if g.enabled? && Gear.holder?(e)
          g.worn_items(e).each_key do |item|
            id = item_look(item)["disguise"] or next
            d = @defs.disguise(id) or next
            out << { id: item.id, def: d, src: "item", item: item }
          end
        end
        live_list(e, "dg").each do |x|
          d = @defs.disguise(x["dg"]) or next
          out << { id: x["id"], def: d, src: x["src"] || "applied", as: x["as"] }
        end
        out
      end

      def disguised?(e) = !persona(e).instance.nil?

      # Puts on a disguise. `as` changes attributes the disguise lets the
      # wearer choose (a wig's colour: any attribute the disguise
      # overrides or conceals). Requirements and a required item (kept or
      # used up) come from the template.
      def apply_disguise(e, id, as: nil, by: nil, source: "applied", duration: nil, force: false)
        d = @defs.disguise(id) || @defs.find(:disguise, id) or raise ValidationError, "There is no such disguise."
        kit = nil
        if d["item"] && !force && source == "applied"
          kit = e.items.find { |i| i.proto_id == d["item"] } or
            raise ValidationError, "You need #{world&.prototype(d['item'])&.name || 'the right kit'} for that."
        end
        unless force
          ok, why = Gear::Conditions.check(@engine, e, d["requires"])
          raise ValidationError, "You can't do that: it needs #{why}." unless ok
        end
        choices = {}
        if as
          allowed = (d["overrides"] || {}).keys + Array(d["conceals"])
          tmpl = base_template(e) or raise ValidationError, "There is no appearance template for this."
          as.each do |aid, v|
            raise ValidationError, "That disguise can't change #{aid.to_s.tr('_', ' ')}." unless allowed.include?(aid.to_s)

            spec = tmpl["attrs"][aid.to_s] or raise ValidationError, "#{aid.to_s.tr('_', ' ').capitalize} doesn't apply here."
            choices[aid.to_s] = coerce(spec, aid.to_s, v)
          end
        end
        dur = duration || d["duration"]
        watching = witnesses(e)
        inst = "d#{(@seq += 1).to_s(36)}#{(wall_now * 1000).to_i.to_s(36)[-4..]}"
        change(e, event: nil) do |data|
          (data["dg"] ||= []).reject! { |x| x["dg"] == d.id }
          data["dg"] << { "id" => inst, "dg" => d.id, "at" => wall_now.round, "until" => dur ? (wall_now + dur.to_f).round(1) : nil,
                          "src" => source, "as" => choices.empty? ? nil : choices }.compact
        end
        world.destroy(kit) if kit && d["consumes"]
        schedule_expiry(e, wall_now + dur.to_f) if dur
        emit(:disguise_applied, entity: e, disguise: d.id, source: source, by: by)
        witnessed(e, watching) # (those who watched it go on know who is underneath)
        inst
      end

      # Takes off applied disguises (all, or one template). Worn ones come
      # off with the item.
      def remove_disguise(e, id = nil, by: nil, reason: :removed)
        list = data_of(e)["dg"]
        return [] unless list.is_a?(Array) && !list.empty?

        gone = list.select { |x| id.nil? || x["dg"] == id.to_s }
        return [] if gone.empty?

        change(e, event: nil) do |data|
          data["dg"] -= gone
          data.delete("dg") if data["dg"].empty?
        end
        gone.each { |x| emit(:disguise_removed, entity: e, disguise: x["dg"], by: by, reason: reason) }
        gone.map { |x| x["dg"] }
      end

      # Those watching when someone changes how they look (puts on a mask in
      # front of them) know who is underneath.
      def witnesses(e)
        room = e.room or return []
        room.characters.reject { |c| c.equal?(e) || perception(c, e) != :full }
      end

      def witnessed(e, list)
        p = persona(e)
        return if p.instance.nil?

        list.each { |w| note_detected(w, e, p, "witnessed") unless w.appearance_data? && w.appearance_data.dig("dt", p.key) }
      end

      # -- seeing through -------------------------------------------------------------------------

      def sees_through?(observer, e, p)
        return true if observer.equal?(e)

        seen = observer.appearance_data? && observer.appearance_data.dig("dt", p.key)
        return true if seen
        return false if p.difficulty == Float::INFINITY && !sense_beats?(observer, p)

        if sense_beats?(observer, p)
          note_detected(observer, e, p, "sense")
          return true
        end
        return false unless observer.is_a?(Character) # (NPCs take people as they find them)

        key = [observer.id, p.key, :persona]
        hit = @detections[key]
        return hit unless hit.nil?

        hit = roll_detect(observer, e, p.difficulty, kind: p.kind || "disguise", info: p.def)
        @detections[key] = hit
        @detections.shift while @detections.size > 50_000
        note_detected(observer, e, p, "noticed") if hit
        hit
      end

      def sense_beats?(observer, p)
        senses = senses_of(observer)
        return false if senses.empty?
        return true if p.def && !(Array(p.def["defeated_by"]) & senses).empty?

        caps = senses.map { |s| policy("senses")[s] || {} }
        return true if p.kind == "illusion" && caps.any? { |c| c["illusion"] }
        return true if p.kind != "illusion" && p.difficulty != Float::INFINITY && caps.any? { |c| c["identity"] }

        false
      end

      def note_detected(observer, e, p, how)
        if observer.is_a?(Character)
          change(observer, event: nil) do |d|
            t = (d["dt"] ||= {})
            t[p.key] = wall_now.round
            t.shift while t.size > policy("max_known").to_i
          end
        end
        emit(:disguise_detected, observer: observer, entity: e, disguise: p.def&.id, kind: p.kind, how: how)
      end

      # A deliberate look: another check, once per cooldown.
      def recognize(observer, e)
        raise ValidationError, "You can't make them out well enough." unless perception(observer, e) == :full

        p = persona(e)
        if p.instance.nil? || sees_through?(observer, e, p)
          rec = record(observer, persona_for(observer, e).key)
          return [:known, rec ? rec["n"] : nil]
        end
        cd = (@recognize_at ||= {})
        k = [observer.id, p.key]
        if cd[k] && wall_now - cd[k] < policy("recognize_cooldown").to_f
          return [:wait, (policy("recognize_cooldown").to_f - (wall_now - cd[k])).ceil]
        end

        cd[k] = wall_now
        cd.shift while cd.size > 50_000
        @detections.delete([observer.id, p.key, :persona])
        hit = p.difficulty != Float::INFINITY && roll_detect(observer, e, p.difficulty, kind: p.kind, info: p.def, bonus: 0.1)
        @detections[[observer.id, p.key, :persona]] = hit
        return [:failed, nil] unless hit

        note_detected(observer, e, p, "recognized")
        rec = record(observer, e.id)
        emit(:identity_recognized, observer: observer, target: e, name: rec&.[]("n"), how: "detected")
        [:detected, rec ? rec["n"] : nil]
      end

      # The chance (policy "detect"): base + (observer's weighted statistics
      # - target's - difficulty) / scale, kept within min..max, then any
      # content pack's detection_rule. `rng` is replaceable for tests.
      def roll_detect(observer, target, difficulty, kind:, info: nil, bonus: 0.0)
        pol = policy("detect")
        obs = weighted(observer, pol["observer"])
        tgt = weighted(target, pol["target"])
        chance = pol["base"].to_f + bonus + (obs - tgt - difficulty.to_f) / [pol["scale"].to_f, 1.0].max
        chance = chance.clamp(pol["min"].to_f, pol["max"].to_f)
        @defs.hooks.fetch(:detection, []).each do |blk|
          v = YamiMUD.best_effort("appearance detection rule") { blk.call(observer, target, chance, { "kind" => kind, "disguise" => info&.id }, @engine.api) }
          chance = v.to_f.clamp(0.0, 1.0) if v.is_a?(Numeric)
        end
        @stats[:detect_rolls] += 1
        rng.rand < chance
      end

      def weighted(e, weights)
        rpg = @engine.rpg
        return 0.0 unless rpg.enabled? && rpg.block(e)

        (weights || {}).sum do |stat, w|
          v = YamiMUD.best_effort("appearance: stat") { rpg.value(e, stat) }
          v.to_f * w.to_f
        end
      end
    end
  end
end
