# frozen_string_literal: true

module YamiMUD
  module Companions
    # Progression (mixed into Companions::System), all optional: levels on
    # an experience curve (a formula), growth on levelling (fixed or
    # rolled, by profile, with affinities and caps), training (limited and
    # diminishing), learned abilities in limited slots, mastery by use. And
    # the modifiers it all adds up to, applied as one RPG transaction.
    module Progression
      PASSIVE_SOURCE = "companion"

      def levels_spec(c) = (policy("levels") || {}).merge(template_of(c)&.[]("levels") || {})
      def level(c) = cd(c)["lvl"].to_i.clamp(1, 1_000_000)
      def level_cap(c) = (levels_spec(c)["max"] || 50).to_i

      # Experience from one level to the next.
      def xp_needed(c, lvl = level(c))
        Gear::Formula.eval(levels_spec(c)["curve"] || 100, { "level" => lvl }, rules: @defs.hooks.fetch(:growth_rules, {})).to_f
      rescue StandardError
        100.0 * lvl
      end

      def growth_def(c) = @defs.growth(template_of(c)&.[]("growth"))

      # Experience is gained (fights, training, quests); levels follow.
      def add_xp!(c, n, why: :combat)
        return 0 unless companion?(c) && n.to_f.positive? && status(c) != "dead"
        return 0 if level(c) >= level_cap(c)

        cd(c)["xp"] = (cd(c)["xp"].to_f + n.to_f).round(2)
        gained = 0
        while level(c) < level_cap(c) && cd(c)["xp"].to_f >= (need = xp_needed(c))
          cd(c)["xp"] = (cd(c)["xp"].to_f - need).round(2)
          cd(c)["lvl"] = level(c) + 1
          gained += 1
          grow!(c)
          auto_learn(c)
        end
        cd(c)["xp"] = 0 if level(c) >= level_cap(c)
        if gained.positive?
          owner = owner_of(c)
          tell(owner, "#{c.name} has reached level #{level(c)}!") if owner
          emit(:companion_leveled, companion: c, owner: owner, level: level(c), why: why.to_s)
        end
        dirty(c)
        protocol_dirty(owner_of(c))
        gained
      end

      # One level's growth: every stat the profile names grows by its
      # amount (or a roll in its range), times its affinity and the rebirth
      # bonus, up to the profile's cap.
      def grow!(c, levels: 1)
        g = growth_def(c) or return {}
        return {} unless rpg.enabled? && rpg.block(c)

        gained = {}
        levels.times do
          (g["per_level"] || {}).each do |stat, spec|
            next unless rpg.defs.stats.key?(stat)

            n = spec.is_a?(Array) && g["mode"] != "fixed" ? spec[0].to_f + rng.rand * (spec[1].to_f - spec[0].to_f) : Array(spec).sum.to_f / Array(spec).size
            n *= (g["affinity"] || {}).fetch(stat, 1.0).to_f
            n *= 1.0 + cd(c)["gbm"].to_f
            gained[stat] = (gained[stat] || 0.0) + raise_base!(c, stat, n, g)
          end
        end
        gained
      end

      # Base stat up by n (within the profile's cap); the gain is
      # remembered (rebirth takes part of it back).
      def raise_base!(c, stat, n, g = growth_def(c))
        b = rpg.block(c) or return 0.0
        cur = b.base(stat).to_f
        cap = g && (g["cap"] || {})[stat]
        n = [n, cap.to_f - cur].min if cap
        return 0.0 unless n.positive?

        set_base!(c, stat, (cur + n).round(3))
        gl = (cd(c)["gl"] ||= {})
        gl[stat] = (gl[stat].to_f + n).round(3)
        n.round(3)
      end

      # A training session: the stat rises by the profile's amount, less
      # past `diminish.above` sessions, never past `train_limit`.
      def train!(owner, c, stat)
        require_owner!(owner, c)
        g = growth_def(c) or raise ValidationError, "#{c.name} can't be trained."
        stat = rpg.stat_id(stat) if rpg.enabled?
        amount = (g["training"] || {})[stat.to_s] or raise ValidationError, "#{c.name} can't be trained in #{stat}."
        raise ValidationError, "#{c.name} isn't here." unless c.room.equal?(owner.room)

        tr = (cd(c)["tr"] ||= {})
        count = tr[stat.to_s].to_i
        raise ValidationError, "#{c.name} has learned all it can of #{stat} by training." if g["train_limit"] && count >= g["train_limit"].to_i

        wait = cd(c)["tl"].to_f + 60.0 - wall_now
        raise ValidationError, "#{c.name} needs to rest first (#{wait.ceil}s)." if wait.positive?

        low = low_needs(c)
        raise ValidationError, "#{c.name} is in no state to train (#{low.map(&:name).join(', ')})." unless low.empty?

        n = amount.to_f
        if (dm = g["diminish"]) && count >= dm["above"].to_i
          n *= dm["factor"].to_f**(count - dm["above"].to_i + 1)
        end
        got = 0.0
        eco.atomic do
          guard(c)
          got = raise_base!(c, stat.to_s, n, g)
          tr[stat.to_s] = count + 1
          cd(c)["tl"] = wall_now.round
          gain_bond(c, :train)
          emit(:companion_trained, companion: c, owner: owner, stat: stat.to_s, gain: got)
        end
        add_xp!(c, policy("kill_xp").to_f / 5, why: :training)
        @stats[:trained] += 1
        got
      end

      # -- abilities ----------------------------------------------------------------------------------

      def abilities(c) = Array(cd(c)["ab"]).filter_map { |id| @defs.ability(id) }

      def learnable(c)
        t = template_of(c) or return []
        ids = Array(t["abilities"]) | unlocked(c, "abilities")
        ids.filter_map { |id| @defs.ability(id) }
      end

      def slots_used(c) = abilities(c).sum { |a| (a["slots"] || 1).to_i }
      def slots_max(c) = template_of(c)&.[]("ability_slots")

      def can_learn?(c, a)
        return [false, "#{c.name} already knows #{a.name}."] if Array(cd(c)["ab"]).include?(a.id)
        return [false, "#{c.name} can't learn #{a.name}."] unless learnable(c).any? { |x| x.id == a.id }

        l = a["learn"] || {}
        return [false, "#{c.name} must reach level #{l['level']}."] if l["level"] && level(c) < l["level"].to_i
        return [false, "#{c.name} must trust you more (bond #{l['bond']})."] if l["bond"] && bond(c) < l["bond"].to_f

        ok, why = check_req(template_of(c)["learn"], c, companion: c)
        return [false, why] unless ok

        ok, why = check_req(a["requires"], c, companion: c)
        return [false, why] unless ok

        max = slots_max(c)
        return [false, "#{c.name} can't hold another ability (#{max} slots)."] if max && slots_used(c) + (a["slots"] || 1).to_i > max

        [true, nil]
      end

      def learn!(c, ability_id)
        a = @defs.find(:ability, ability_id) or raise ValidationError, "No such ability."
        ok, why = can_learn?(c, a)
        raise ValidationError, why unless ok

        learn_quietly(c, a.id)
        a
      end

      # Learns without checks (starting abilities, milestones, evolution).
      def learn_quietly(c, id)
        return if Array(cd(c)["ab"]).include?(id.to_s) || !@defs.ability(id)

        (cd(c)["ab"] ||= []) << id.to_s
        apply_passives(c)
        dirty(c)
        emit(:companion_ability_learned, companion: c, owner: owner_of(c), ability: id.to_s)
      end

      def forget!(c, id)
        raise ValidationError, "#{c.name} doesn't know that." unless Array(cd(c)["ab"]).delete(id.to_s)

        apply_passives(c)
        dirty(c)
      end

      def auto_learn(c)
        learnable(c).each do |a|
          next unless (a["learn"] || {})["auto"]

          ok, = can_learn?(c, a)
          learn_quietly(c, a.id) if ok
        end
      end

      # Combat actions a companion's active abilities give it (cooperative
      # ones only with its owner beside it).
      def ability_actions(c)
        owner = nil
        abilities(c).filter_map do |a|
          next nil unless a["action"] && a["kind"] != "passive"
          next nil if a["kind"] == "cooperative" && !((owner ||= owner_of(c)) && owner.room.equal?(c.room))

          ok, = check_req(a["requires"], c, companion: c)
          ok ? a["action"] : nil
        end
      end

      # Using an ability counts toward its mastery.
      def practiced(actor, act)
        return unless companion?(actor)
        return if act.respond_to?(:targets) && Array(act.targets).any? { |t| combat.practice_withholds?(t, "skills") } # (1.0.26)

        action = act.respond_to?(:action) ? act.action : act
        aid = action.respond_to?(:id) ? action.id : action.to_s
        a = abilities(actor).find { |x| x["action"] == aid } or return
        mu = (cd(actor)["mu"] ||= {})
        was = tier(a, mu[a.id].to_i)
        mu[a.id] = mu[a.id].to_i + 1
        now = tier(a, mu[a.id])
        gain_bond(actor, :battle, 0.1) unless act.respond_to?(:targets) && Array(act.targets).any? { |t| combat.practice_withholds?(t, "bond") } # (1.0.32)
        return if now == was

        apply_passives(actor)
        owner = owner_of(actor)
        tell(owner, "#{actor.name} has mastered #{a.name} further#{now['name'] ? " (#{now['name']})" : ''}.") if owner
        dirty(actor)
      end

      def tier(a, uses) = Array(a["mastery"]).select { |m| uses >= m["uses"].to_i }.max_by { |m| m["uses"].to_i }

      # -- modifiers ------------------------------------------------------------------------------------

      # The modifiers everything earned adds up to: passive abilities,
      # mastery, bond milestones, evolutions, rebirths, ascension,
      # augmentations. Applied as the difference from what it has.
      def desired_mods(c)
        out = {}
        add = lambda do |key, list, times = 1|
          Array(list).each_with_index do |m, i|
            next unless m.is_a?(Hash) && (m["stat"] || m["resource"])

            id = "#{PASSIVE_SOURCE}:#{key}:#{i}"
            out[id] = mod_spec(m, "#{PASSIVE_SOURCE}:#{key}", id, times)
          end
        end
        abilities(c).each do |a|
          add.("ab:#{a.id}", a["mods"]) if a["kind"] == "passive"
          (t = tier(a, cd(c)["mu"]&.[](a.id).to_i)) && add.("mu:#{a.id}", t["mods"])
        end
        ms = (bond_def(c) || {})["milestones"] || {}
        Array(cd(c)["bm"]).each { |k| add.("bm:#{k}", ms.dig(k, "unlocks", "mods")) }
        Array(cd(c)["ev"]).uniq.each { |eid| (e = @defs.evolution(eid)) && add.("ev:#{eid}", hash_mods(e["mods"])) }
        if (rb = @defs.rebirth(template_of(c)&.[]("rebirth"))) && cd(c)["rb"].to_i.positive?
          add.("rb", hash_mods(rb["mods"]), cd(c)["rb"].to_i)
        end
        if (as = @defs.rebirth(template_of(c)&.[]("ascension"))) && cd(c)["as"].to_i.positive?
          add.("as", hash_mods(as["mods"]), cd(c)["as"].to_i)
        end
        Array(cd(c)["aug"]).each_with_index { |fid, i| (f = @defs.fusion(fid)) && add.("aug:#{i}", hash_mods(f["mods"])) }
        out
      end

      def hash_mods(h) = (h || {}).map { |stat, n| { "stat" => stat, "op" => "add", "value" => n } }

      def mod_spec(m, source, id, times = 1)
        v = m["value"].is_a?(Numeric) ? m["value"] * times : m["value"]
        s = { "id" => id, "source" => source, "category" => "companion", "op" => m["op"] || "add", "value" => v, "persistence" => "transient" }
        if m["resource"]
          s["resource"] = m["resource"]
          s["target"] = m["target"] || "max"
        else
          s["stat"] = m["stat"]
        end
        s
      end

      def apply_passives(c)
        return unless rpg.enabled? && (b = rpg.block(c))

        desired = companion?(c) ? desired_mods(c) : {}
        sig = desired.hash
        return if c.instance_variable_get(:@companion_mod_sig) == sig

        have = b.modifiers.select { |m| m.source.to_s.start_with?("#{PASSIVE_SOURCE}:") }
        valid = desired.select { |_, s| s["stat"] ? rpg.defs.stats.key?(s["stat"]) : rpg.defs.resources.key?(s["resource"]) }
        begin
          rpg.transaction(c, reason: :companion) do |tx|
            have.each { |m| tx.remove(m.id) }
            valid.each_value { |s| tx.apply(s) }
          end
        rescue ValidationError => e
          Log.warn("companions: modifiers for #{c.id}: #{e.message}")
        end
        c.instance_variable_set(:@companion_mod_sig, sig)
      end
    end
  end
end
