# frozen_string_literal: true

module YamiMUD
  module Combat
    # Equipment integration (mixed into Combat::System): attack profiles
    # from wielded weapons, natural weapons and unarmed fighting; shields,
    # parrying weapons and armor by body part; ammunition and reloading.
    # Everything is read from Gear views, so quality, condition, materials,
    # enhancements and broken items count as the equipment system says.
    module Weapons
      # The frozen offensive properties of an attack, decided when the action
      # is declared and kept by the action (and its projectile) whatever
      # happens to the attacker's equipment afterwards.
      def attack_profile(actor, d, item = nil)
        uses = d["uses"] || "weapon"
        prof = chosen_weapon_profile(actor, d, item, uses) if item && %w[weapon ranged].include?(uses)
        prof ||= case uses
               when "none" then { "source" => "action" }
               when "unarmed" then unarmed_profile(actor)
               when "natural" then natural_profile(actor, d) || raise(ValidationError, "You have no natural weapons.")
               when "ranged" then ranged_profile(actor, d)
               when "throw" then throw_profile(actor, d, item)
               else melee_profile(actor, d)
               end
        prof = prof.merge("components" => components(d, prof))
        if d["range"] || prof["range"] || prof["rooms"]
          base = prof["range"].is_a?(Hash) ? prof["range"] : {}
          prof["range"] = normalize_range(base.merge(d["range"] || {}), prof)
        end
        prof["reach"] = d["reach"] || prof["reach_band"] || reach_band(prof["reach_m"])
        # (what a bow or a cannon shoots is the weapon's, or its ammunition's:
        # Projectiles#projectile_def)
        prof["projectile"] = d["projectile"] || prof["projectile"] unless uses == "ranged"
        prof["pattern"] = d["pattern"] || prof["pattern"]
        Gear.deep_freeze(prof.compact)
      end

      # Equipment is a capability: entities the equipment system can dress
      # (actors). Other combatants (machines) fight with their actions'
      # own damage, their natural weapons, or what a future vehicle system
      # gives them.
      def equips?(e) = gear.enabled? && e.respond_to?(:gear_state)

      def hand_items(actor)
        return [] unless equips?(actor)

        hands = hand_slots
        worn = gear.worn_items(actor)
        return [] if worn.empty?

        list = worn.select { |_, keys| keys.any? { |k| hands.key?(k) || hands.key?(k.split(".").first) } }.keys
        list.size > 1 ? list.sort_by { |i| worn[i].include?("primary_hand") ? 0 : 1 } : list
      end

      # The slots that are hands (kept per definitions version).
      def hand_slots
        v = gear.defs.version
        return @hand_slots[1] if @hand_slots && @hand_slots[0] == v

        @hand_slots = [v, gear.defs.all(:slot).values.select { |s| s["hand"] }.to_h { |s| [s.id, true] }.freeze]
        @hand_slots[1]
      end

      def wielded_weapons(actor)
        unless @extensions.empty?
          list = ext_value(:weapon_items, actor)
          return list if list
        end
        hand_items(actor).select { |i| (v = gear.view(i)).weapon && v.functional }
      end

      # A weapon named for the action (a vehicle's turret on its channel):
      # its profile for this kind of attack, if it has one.
      def chosen_weapon_profile(actor, d, item, uses)
        return nil unless gear.enabled? && gear.carrier_of(item).equal?(actor)

        v = gear.view(item)
        return nil unless v.weapon && v.functional

        name, p = pick_profile(v.weapon["profiles"], d["profile"]) do |x|
          uses == "ranged" ? (x["range"] || x["ammo"] || x["rooms"]) && !x["throwable"] : !x["throwable"] && !x["ammo"] && !x["range"]
        end
        p ? weapon_profile(item, v, name, p) : nil
      end

      def melee_profile(actor, d)
        weapons = wielded_weapons(actor).reject { |i| ranged_only?(gear.view(i)) }
        f = fighter(actor)
        if weapons.size > 1 && gear.policy("dual_wield") != false
          f.data_hand = (f.data_hand.to_i + 1) % weapons.size
          w = weapons[f.data_hand]
        else
          w = weapons.first
        end
        melee = ->(x) { !x["throwable"] && !x["ammo"] && !x["range"] }
        # The chosen hand first, then any other weapon with a melee profile.
        ([w] + weapons).compact.uniq.each do |item|
          v = gear.view(item)
          name, p = pick_profile(v.weapon["profiles"], d["profile"], &melee)
          return weapon_profile(item, v, name, p) if p
        end
        natural_profile(actor, d) || unarmed_profile(actor)
      end

      def ranged_profile(actor, d)
        wielded_weapons(actor).each do |w|
          v = gear.view(w)
          name, p = pick_profile(v.weapon["profiles"], d["profile"]) { |x| (x["range"] || x["ammo"] || x["rooms"]) && !x["throwable"] }
          return weapon_profile(w, v, name, p) if p
        end
        if (n = natural_profile(actor, d)) && n["range"]
          return n
        end
        raise ValidationError, "You have no ranged weapon ready."
      end

      def throw_profile(actor, d, item)
        item ||= wielded_weapons(actor).find { |w| gear.view(w).weapon["profiles"].any? { |_, p| p["throwable"] } }
        raise ValidationError, "Throw what?" unless item
        raise ValidationError, "You aren't holding #{item.name}." unless gear.carrier_of(item).equal?(actor)

        v = gear.view(item)
        raise ValidationError, "#{item.name} is being used for crafting." if Gear::ItemData.reserved(item)

        name, p = v.weapon ? pick_profile(v.weapon["profiles"], d["profile"]) { |x| x["throwable"] } : nil
        p ||= { "damage" => [1, 2], "types" => [throw_type], "range" => [1, 10], "throwable" => true }
        weapon_profile(item, v, name || "throw", p).merge("thrown" => true)
      end

      def throw_type = @engine.gear.defs.ids(:damage).include?("blunt") ? "blunt" : @engine.gear.defs.ids(:damage).first.to_s

      def ranged_only?(v) = v.weapon["profiles"].values.all? { |p| p["range"] || p["ammo"] || p["rooms"] }

      def pick_profile(profiles, wanted, &ok)
        profiles ||= {}
        return [wanted, profiles[wanted]] if wanted && profiles[wanted]

        profiles.find { |_, p| ok.call(p) } || [nil, nil]
      end

      def weapon_profile(item, view, name, p)
        p.merge("source" => "weapon", "item" => item.id, "item_name" => item.name, "class" => view.weapon["class"],
                "profile" => name, "reach_m" => p["reach"], "hands" => view.weapon["hands"],
                "block" => p["block"], "parry" => p["parry"], "quality" => view.quality_rank)
         .except("reach", "mods", "effects", "notes")
      end

      # "fist:punch" style references to a weapon class profile.
      def class_profile(ref)
        cls, prof = ref.to_s.split(":", 2)
        wc = gear.enabled? ? gear.defs.weapon_class(cls) : nil
        return nil unless wc

        profiles = wc["profiles"] || {}
        name, p = prof ? [prof, profiles[prof]] : profiles.first
        return nil unless p

        p = p.dup
        p["types"] ||= wc["damage"]
        p.merge("source" => "natural", "class" => cls, "profile" => name, "reach_m" => p["reach"]).except("reach", "mods", "effects", "notes")
      end

      def natural_profile(actor, d)
        ref = proto_combat(actor)["natural"] or return nil
        p = class_profile(ref) or return nil
        if d["profile"] && (alt = class_profile("#{ref.split(':').first}:#{d['profile']}"))
          p = alt
        end
        p
      end

      def unarmed_profile(_actor)
        p = class_profile(policy("unarmed"))
        p || { "source" => "unarmed", "damage" => policy("damage")["unarmed"], "types" => [throw_type], "reach_m" => 0.5 }
      end

      # Damage components: the action's own list, else the profile's damage
      # and types (a {type => share} object splits the damage).
      def components(d, prof)
        list = Array(d["damage"])
        unless list.empty?
          return list.map { |c| c.merge("pen" => (c["pen"] || 0).to_f + prof["penetration"].to_f) }
        end
        base = prof["damage"] || policy("damage")["unarmed"]
        types = prof["types"] || [throw_type]
        if types.is_a?(Hash)
          total = types.values.sum(&:to_f)
          total = 1.0 unless total.positive?
          return types.map { |t, share| { "type" => t, "base" => base.map { |x| x.to_f * share.to_f / total }, "pen" => prof["penetration"].to_f, **grows_with(prof) } }
        end
        [{ "type" => Array(types).first.to_s, "base" => base, "pen" => prof["penetration"].to_f, **grows_with(prof) }]
      end

      # (1.0.39) A weapon profile's own `stats:` (a rifle's damage grows
      # with Perception, whatever its bullets do); without them, the
      # statistics of the damage's category (policy damage_stats).
      def grows_with(prof) = prof["stats"].is_a?(Hash) && !prof["stats"].empty? ? { "stat" => prof["stats"] } : {}

      # The statistics that matter to how hard a weapon profile hits, the
      # first first (those with a small say, half of the first's or less,
      # left out): for its description.
      def weapon_stats(prof)
        type = prof["types"].is_a?(Hash) ? prof["types"].keys.first : Array(prof["types"]).first
        w = grows_with(prof)["stat"] || Hash(policy("damage_stats"))[damage_category(type || throw_type)] || {}
        top = w.values.map(&:to_f).max.to_f
        w.select { |_, n| n.to_f.positive? && n.to_f > top / 2 }.sort_by { |_, n| -n.to_f }.map { |k, _| k.to_s.split(".").last }
      end

      def normalize_range(r, prof)
        r = r.dup
        if prof["range"].is_a?(Array) # a weapon profile's [min, max] in meters
          r["min_m"] ||= prof["range"][0].to_f
          r["max_m"] ||= prof["range"][1].to_f
        end
        r["rooms"] ||= prof["rooms"] if prof["rooms"]
        r["effective"] ||= prof["effective"] if prof["effective"]
        r["falloff"] ||= prof["falloff"] if prof["falloff"]
        r["damage_falloff"] ||= prof["damage_falloff"] if prof["damage_falloff"]
        r
      end

      # -- defenses from equipment ----------------------------------------------------------

      def shields(actor)
        return [] unless equips?(actor)

        hand_items(actor).filter_map do |i|
          v = gear.view(i)
          next unless v.shield && v.functional

          v.shield.merge("item" => i, "factor" => v.factor)
        end
      end

      # The best parry value of a wielded weapon (its profiles' parry).
      def parry_weapon(actor)
        wielded_weapons(actor).filter_map do |w|
          v = gear.view(w)
          best = v.weapon["profiles"].values.map { |p| p["parry"].to_f }.max.to_f
          [w, best] if best.positive?
        end.max_by { |_, n| n }
      end

      # Armor protecting a body part: [[protection, item], ...] best first,
      # and the summed resistances by damage type of what covers it.
      def armor_at(actor, covers)
        return [[], {}] unless equips?(actor)

        prot = []
        resist = Hash.new(0.0)
        gear.worn_items(actor).each do |item, keys|
          v = gear.view(item)
          next unless v.armor && v.functional

          parts = (Array(v.covers) + keys.map { |k| k.split(".").first } + keys.filter_map { |k| gear.defs.slot(k.split(".").first)&.[]("part") }).uniq
          hit = covers.nil? ? parts : (parts & covers)
          next if hit.empty?

          p = (v.armor["protection"] || {})
          val = hit.map { |part| p[part].to_f }.max.to_f
          val = p.values.map(&:to_f).max.to_f if covers.nil?
          prot << [val, item] if val.positive?
          (v.armor["resist"] || {}).each { |t, x| resist[t] += x.to_f }
        end
        [prot.sort_by { |x, _| -x }, resist]
      end

      # -- ammunition ---------------------------------------------------------------------

      def ammo_type(prof) = prof["ammo"].is_a?(Hash) ? prof["ammo"]["type"] : nil

      def ammo_items(actor, type)
        return [] unless equips?(actor)

        out = []
        walk = lambda do |holder|
          holder.items.each do |i|
            v = gear.view(i)
            out << i if v.ammo && v.ammo["type"] == type && !Gear::ItemData.reserved(i) && !Gear::ItemData.worn?(i)
            walk.call(i) if i.container? && !i.closed?
          end
        end
        walk.call(actor)
        out
      end

      # What a shot will use: rounds loaded in the weapon, or ammunition
      # carried. Checked before anything is spent.
      def ammo_plan(a)
        p = a.profile || {}
        type = ammo_type(p) or return nil
        per = (p["ammo"]["per_shot"] || 1).to_i
        weapon = p["item"] && @engine.world.find(p["item"])
        if ammo_supplied?(a.actor) && !(p["capacity"] && weapon && Gear::ItemData.get(weapon)["ld"]) && ammo_items(a.actor, type).empty?
          return { supplied: true, units: per }
        end
        if p["capacity"]
          ld = weapon && Gear::ItemData.get(weapon)["ld"]
          raise ValidationError, "#{weapon&.name || 'Your weapon'} isn't loaded." unless ld && ld[1].to_i >= per

          return { loaded: true, weapon: weapon, proto: ld[0], units: per }
        end
        src = ammo_items(a.actor, type).first or raise ValidationError, "You have no #{ammo_words(type)}." # (1.0.13: words, not the type's id)
        raise ValidationError, "You have too few #{ammo_words(type)}." if ammo_items(a.actor, type).sum { |i| Gear::ItemData.qty(i) } < per

        { loaded: false, item: src, proto: src.proto_id, units: per, ammo: gear.view(src).ammo }
      end

      # (1.0.38) policy npc_ammo: "carried" (creatures need rounds in their
      # packs, as players do) or "supplied" (with none of their own,
      # they still have what their weapon fires, and leave none behind). A player's own companion is
      # its keeper's to feed.
      def ammo_supplied?(actor)
        policy("npc_ammo").to_s == "supplied" && actor.is_a?(Mobile) &&
          !(actor.respond_to?(:companion_data?) && actor.companion_data?)
      end

      # An ammunition type in words: "rifle_round" is "rifle rounds".
      def ammo_words(type) = "#{type.to_s.tr('_', ' ')}s"

      def consume_ammo!(a, plan)
        return if plan[:supplied]

        if plan[:loaded]
          w = plan[:weapon]
          gear.change_item(w) do |g|
            n = g["ld"][1].to_i - plan[:units]
            n.positive? ? g["ld"] = [g["ld"][0], n] : g.delete("ld")
          end
        else
          left = plan[:units]
          ammo_items(a.actor, ammo_type(a.profile)).each do |i|
            break unless left.positive?

            left -= gear.take_units(i, left)
          end
        end
        a.data[:ammo] = { "proto" => plan[:proto], "units" => plan[:units], "ammo" => plan[:ammo] }
        @stats[:ammo_used] += plan[:units]
      end

      # Why a reload can't happen, said when it is asked for rather
      # than lost when it would have finished: nothing in hand that loads,
      # a weapon fed straight from what is carried (no magazine), already
      # full, or nothing to load it with. nil when it can. Given the weapon a
      # reload began on, only that one counts: one put away meanwhile is
      # never swapped for another.
      def reload_problem(actor, weapon = nil)
        held = wielded_weapons(actor)
        if weapon
          return "You stop reloading: #{YamiMUD::ANSI.strip(weapon.name)} is no longer in your hand." unless held.include?(weapon)
        end
        w = weapon || held.find { |i| loadable?(i) }
        unless w
          fed = held.find { |i| gear.view(i).weapon["profiles"].any? { |_, p| ammo_type(p) } } or return "You have nothing to reload."
          type = ammo_type(gear.view(fed).weapon["profiles"].values.find { |p| ammo_type(p) })
          n = ammo_items(actor, type).sum { |i| Gear::ItemData.qty(i) }
          return "#{YamiMUD::ANSI.strip(fed.name).sub(/\A./, &:upcase)} has no magazine: it fires straight from the #{ammo_words(type)} you carry " \
                 "(#{n.zero? ? 'you have none' : "#{n} left"}). There is nothing to load."
        end
        p = gear.view(w).weapon["profiles"].values.find { |x| x["capacity"] && x["ammo"] }
        type = p["ammo"]["type"]
        cap = p["capacity"].to_i
        ld = Gear::ItemData.get(w)["ld"]
        have = ld ? ld[1].to_i : 0
        return "#{YamiMUD::ANSI.strip(w.name).sub(/\A./, &:upcase)} is already loaded (#{have}/#{cap})." if have >= cap

        src = ammo_items(actor, type)
        src = src.select { |i| i.proto_id == ld[0] } if ld && have.positive?
        return "You have no #{ammo_words(type)} to load." if src.empty?

        nil
      end

      def loadable?(i) = gear.view(i).weapon["profiles"].any? { |_, p| p["capacity"] && p["ammo"] }

      # Reload: rounds move from ammunition carried into the weapon the
      # reload began on. (1.0.23) Returns nil when done, or why it could not
      # be (the action is then cancelled, not performed).
      def reload!(a)
        actor = a.actor
        w = a.data[:reload_weapon]
        why = reload_problem(actor, w)
        return why if why

        w ||= wielded_weapons(actor).find { |i| loadable?(i) }
        p = gear.view(w).weapon["profiles"].values.find { |x| x["capacity"] && x["ammo"] }
        type = p["ammo"]["type"]
        cap = p["capacity"].to_i
        ld = Gear::ItemData.get(w)["ld"]
        have = ld ? ld[1].to_i : 0
        need = cap - have
        src = ammo_items(actor, type)
        src = src.select { |i| i.proto_id == ld[0] } if ld && have.positive?

        proto = src.first.proto_id
        got = 0
        src.each do |i|
          break if got >= need
          next unless i.proto_id == proto

          got += gear.take_units(i, need - got)
        end
        gear.change_item(w) { |g| g["ld"] = [proto, have + got] }
        tell(actor, "You load #{got} into #{w.name} (#{have + got}/#{cap}).")
        tell_room(actor.room, "#{actor.pn} reloads #{w.name}.", except: [actor])
        publish(:combat_reloaded, actor: actor, item: w, count: got)
        nil
      end

      def loaded(actor)
        wielded_weapons(actor).filter_map do |w|
          ld = Gear::ItemData.get(w)["ld"]
          p = gear.view(w).weapon["profiles"].values.find { |x| x["capacity"] }
          p && [w, ld ? ld[1].to_i : 0, p["capacity"].to_i]
        end
      end
    end
  end
end
