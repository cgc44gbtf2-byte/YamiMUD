# frozen_string_literal: true

module YamiMUD
  module Companions
    # Changes of form (mixed into Companions::System): evolution (branching,
    # sometimes reversible), rebirth and ascension, fusion and augmentation,
    # breeding. Each is one economy unit (costs, consumed companions or
    # items, the change itself), irreversible ones confirmed by commands
    # first, events after the commit.
    module Evolution
      # Evolutions this companion could take now ([evolution, met, why]).
      def evolution_options(owner, c)
        @defs.evolutions_from(cd(c)["t"]).map do |e|
          ok, why = evolution_ok?(owner, c, e)
          [e, ok, why]
        end
      end

      def evolution_ok?(owner, c, e)
        return [false, "#{c.name} must be with you."] unless c.room&.equal?(owner.room)
        return [false, "#{c.name} is fighting."] if combat.enabled? && combat.engaged?(c)

        ok, why = check_req(e["requires"], c, companion: c, actor: owner)
        return [false, why] unless ok
        return [false, "You need #{world.prototype(Array(e['npcs']).first)&.data&.[]('name') || 'a specialist'} here."] if Array(e["npcs"]).any? && !npc_here(owner, e["npcs"])

        [true, nil]
      end

      def evolve!(owner, c, word = nil)
        require_owner!(owner, c)
        opts = @defs.evolutions_from(cd(c)["t"])
        raise ValidationError, "#{c.name} can't evolve." if opts.empty?

        if word
          w = word.to_s.strip.downcase
          e = opts.find { |x| x.id == word || x["to"] == word || @defs.template(x["to"])&.name.to_s.downcase == w } ||
              opts.find { |x| x.name.to_s.downcase.include?(w) || @defs.template(x["to"])&.name.to_s.downcase&.include?(w) }
          # (1.0.13) a form it can't take is refused, never swapped for another:
          # evolving is for good
          unless e
            forms = opts.map { |x| @defs.template(x["to"])&.name || x.name }
            raise ValidationError, "#{c.name} can't become that. It could become: #{forms.join(', ')}."
          end
        else
          e = opts.find { |x| evolution_ok?(owner, c, x)[0] } || opts.first
        end
        ok, why = evolution_ok?(owner, c, e)
        raise ValidationError, "#{c.name} can't become that yet: #{why}." unless ok

        to = @defs.template(e["to"]) or raise ValidationError, "Its next form is not defined."
        from = template_of(c)
        check_capacity!(owner, change: { c => { template: to } }) # (the same companion in a new form, not a new one)
        eco.atomic do
          guard(c)
          pay!(owner, e["costs"], payee: payee_for(npc_here(owner, e["npcs"])), sink: "companion evolution")
          change_form!(c, from, to)
          (cd(c)["ev"] ||= []) << e.id
          (cd(c)["evp"] ||= []) << from.id
          Array(e["grants"]).each { |ab| learn_quietly(c, ab) }
          apply_passives(c)
          history!(c, "evolved:#{to.id}", owner)
          emit(:companion_evolved, companion: c, owner: owner, from: from.id, to: to.id, evolution: e.id)
        end
        @stats[:evolved] += 1
        e
      end

      # Back to the form before the last evolution, if it allows that.
      def devolve!(owner, c)
        require_owner!(owner, c)
        last = Array(cd(c)["ev"]).last and (e = @defs.evolution(last)) or raise ValidationError, "#{c.name} has not evolved."
        raise ValidationError, "That change can't be undone." unless e["reversible"]

        back = @defs.template(Array(cd(c)["evp"]).last) or raise ValidationError, "Its earlier form is not defined."
        raise ValidationError, "#{c.name} must be with you." unless c.room&.equal?(owner.room)
        check_capacity!(owner, change: { c => { template: back } })

        eco.atomic do
          guard(c)
          change_form!(c, template_of(c), back)
          cd(c)["ev"].pop
          cd(c)["evp"].pop
          apply_passives(c)
          history!(c, "reverted:#{back.id}", owner)
          emit(:companion_evolved, companion: c, owner: owner, from: e["to"], to: back.id, evolution: e.id, reverted: true)
        end
        back
      end

      # A new template (and with it, perhaps, another body): prototype,
      # name if it was never renamed, layout, appearance template; equipment
      # the new body can't wear comes off into its inventory.
      def change_form!(c, from, to)
        cd(c)["t"] = to.id
        if to["proto"] && c.respond_to?(:proto_id=) && c.proto_id != to["proto"] && (p = world.prototype(to["proto"]))
          was = [c.proto_id, c.name, c.description, c.keywords]
          c.proto_id = to["proto"]
          unless cd(c)["nm"]
            c.name = p["name"] || c.name
            c.description = p["description"] || c.description
            c.keywords = Array(p["keywords"]) unless Array(p["keywords"]).empty?
          end
          eco.on_rollback { c.proto_id, c.name, c.description, c.keywords = was } if eco.in_unit?
        end
        was_layout = c["layout"]
        c["layout"] = to["layout"] if to["layout"]
        eco.on_rollback { c["layout"] = was_layout } if eco.in_unit?
        if (look = to["appearance"]).is_a?(Hash) && look["template"]
          had = c.appearance_data? ? Gear.deep_copy(c.appearance_data) : nil
          c.appearance_data["t"] = look["template"]
          eco.on_rollback { c.appearance_data = had } if eco.in_unit?
        end
        apply_template_stats_delta!(c, from, to)
        template_fx(c, from, to)
        refit_gear(c)
        start_care!(c)
        refresh(c)
        YamiMUD.best_effort("companions: appearance") { @engine.appearance.touched(c) } if @engine.respond_to?(:appearance)
        dirty(c)
      end

      # A template's appearance effects (fx): the old form's go, the new
      # form's come (Appearance effects; nothing without them).
      def template_fx(c, from, to)
        app = @engine.appearance
        return unless app.respond_to?(:apply_entity_effect) && app.respond_to?(:effects_on?) && app.effects_on?

        (Array(from&.[]("fx")) - Array(to&.[]("fx"))).each { |fx| YamiMUD.best_effort("companions: fx") { app.remove_entity_effect(c, fx) } }
        (Array(to&.[]("fx")) - Array(from&.[]("fx"))).each do |fx|
          app.apply_entity_effect(c, fx, source: "companion")
        rescue ValidationError => e
          Log.warn("companions: #{c.id}: effect #{fx}: #{e.message}")
        end
      end

      # The new form's base statistics replace the old form's where it
      # names them (growth earned is kept on top).
      def apply_template_stats_delta!(c, from, to)
        return unless rpg.enabled? && rpg.block(c)

        (to["stats"] || {}).each do |stat, spec|
          next unless rpg.defs.stats.key?(stat)

          old = from && (from["stats"] || {})[stat]
          oldv = old.is_a?(Array) ? old.sum / 2.0 : old.to_f
          newv = spec.is_a?(Array) ? spec.sum / 2.0 : spec.to_f
          set_base!(c, stat, (rpg.block(c).base(stat).to_f + newv - oldv).round(3)) if newv != oldv
        end
      end

      def refit_gear(c)
        return unless gear.enabled?

        keys = gear.slot_keys(c)
        gear.worn_items(c).dup.each do |item, slots|
          next if Array(slots).all? { |k| keys.key?(k) }

          YamiMUD.best_effort("companions: refit") { gear.unequip(c, item, reason: :evolved) }
        end
      end

      # -- rebirth and ascension ----------------------------------------------------------------------

      def rebirth_def(c, kind) = @defs.rebirth(template_of(c)&.[](kind == :ascension ? "ascension" : "rebirth"))

      # Rebirth: back to level 1 with part of the growth kept and growth
      # quicker from now on. Ascension: a tier up, for good.
      def rebirth!(owner, c, kind = :rebirth)
        require_owner!(owner, c)
        d = rebirth_def(c, kind) or raise ValidationError, "#{c.name} can't #{kind == :ascension ? 'ascend' : 'be reborn'}."
        key = kind == :ascension ? "as" : "rb"
        raise ValidationError, "#{c.name} has gone as far as it can." if d["max"] && cd(c)[key].to_i >= d["max"].to_i
        raise ValidationError, "#{c.name} must be with you." unless c.room&.equal?(owner.room)

        ok, why = check_req(d["requires"], c, companion: c, actor: owner)
        raise ValidationError, "Not yet: #{why}." unless ok

        eco.atomic do
          guard(c)
          pay!(owner, d["costs"], sink: "companion #{kind}")
          cd(c)[key] = cd(c)[key].to_i + 1
          if kind == :rebirth
            keep = (d["retain"] || 0).to_f
            (cd(c)["gl"] || {}).each do |stat, n|
              lose = n.to_f * (1.0 - keep)
              next unless lose.positive? && rpg.enabled? && rpg.block(c)

              set_base!(c, stat, (rpg.block(c).base(stat).to_f - lose).round(3))
              cd(c)["gl"][stat] = (n.to_f - lose).round(3)
            end
            cd(c)["lvl"] = 1
            cd(c)["xp"] = 0
            cd(c)["gbm"] = (cd(c)["gbm"].to_f + d["growth_bonus"].to_f).round(4)
            Array(d["resets"]).each { |r| reset_part(c, r) }
          end
          apply_passives(c)
          history!(c, kind.to_s, owner)
          dirty(c)
          emit(kind == :ascension ? :companion_ascended : :companion_reborn, companion: c, owner: owner, count: cd(c)[key])
        end
        Array(d["fx"]).each { |fx| YamiMUD.best_effort("companions: fx") { @engine.appearance.apply_entity_effect(c, fx) } }
        d
      end

      def reset_part(c, what)
        case what
        when "abilities" then cd(c)["ab"] = Array(template_of(c)&.[]("starting")).dup
        when "training" then cd(c).delete("tr")
        when "mastery" then cd(c).delete("mu")
        when "bond" then cd(c)["bd"] = 0.0
        end
      end

      # -- fusion and augmentation --------------------------------------------------------------------

      # Two (or more) companions become one of the result template: they
      # are consumed and the new one inherits what the fusion says, all in
      # one unit. A failed roll costs what `failure` says.
      def fuse!(owner, list, word = nil)
        raise ValidationError, "Fuse which companions?" if list.size < 2
        # (each ingredient a different companion: one can't count twice)
        raise ValidationError, "You can't fuse the same companion with itself." if list.uniq(&:object_id).size < list.size || list.map(&:id).uniq.size < list.size
        raise ValidationError, "Those must all be yours and with you." unless list.all? { |c| owner_id(c) == owner.id && c.room&.equal?(owner.room) }
        raise ValidationError, "Bound companions can't be fused." if list.any? { |c| cd(c)["bound"] }

        tids = list.map { |c| cd(c)["t"] }.sort
        # (sources: the templates that may go into it; `max`: how many at once, 2 by default)
        f = @defs.all(:fusion).values.select { |x| x["kind"] != "augmentation" }.find do |x|
          (word.nil? || x.id == word) && tids.all? { |t| Array(x["sources"]).include?(t) } && list.size <= (x["max"] || 2).to_i
        end
        raise ValidationError, "Those companions can't be fused." unless f

        ok, why = check_req(f["requires"], owner, actor: owner, companion: list.first)
        raise ValidationError, "Not yet: #{why}." unless ok

        result = @defs.template(f["result"]) or raise ValidationError, "The fusion's result is not defined."
        check_capacity!(owner, lose: list, gain: [[result, true]]) # (the sources go, the result comes)
        success = f["chance"].nil? || rng.rand < f["chance"].to_f
        made = nil
        eco.atomic do
          pay!(owner, f["costs"], sink: "companion fusion")
          unless success
            failed_fusion!(owner, list, f)
            next
          end
          inh = f["inherit"] || {}
          stats = inherited_stats(list, inh["stats"].to_f)
          abil = inh["abilities"] ? list.flat_map { |c| Array(cd(c)["ab"]) }.uniq : []
          bond0 = inh["bond"] ? list.sum { |c| bond(c) } / list.size * inh["bond"].to_f : 0.0
          list.each { |c| consume_companion!(owner, c, "fused") }
          made = spawn_entity(result["proto"] || raise(ValidationError, "No prototype."), owner.room)
          made = make_companion!(made, owner, result, source: "fused")
          stats.each { |s, n| raise_base!(made, s, n) }
          abil.each { |ab| learn_quietly(made, ab) if learnable(made).any? { |a| a.id == ab } }
          change_bond(made, bond0, :fusion, quiet: true) if bond0.positive?
          emit(:companion_fused, companion: made, owner: owner, sources: tids, fusion: f.id)
        end
        raise ValidationError, "The fusion fails." unless success

        @stats[:fused] += 1
        made
      end

      def inherited_stats(list, share)
        return {} unless share.positive? && rpg.enabled?

        out = Hash.new(0.0)
        list.each { |c| (cd(c)["gl"] || {}).each { |s, n| out[s] += n.to_f * share } }
        out
      end

      def failed_fusion!(owner, list, f)
        case f["failure"]
        when "lose_one" then consume_companion!(owner, list.last, "lost in fusion")
        when "lose_all" then list.each { |c| consume_companion!(owner, c, "lost in fusion") }
        end
        eco.after_commit { tell(owner, "The fusion fails.") }
      end

      # A companion that stops existing (fusion, breeding failure, a
      # summon's end): its record leaves the index, the entity the world.
      def consume_companion!(owner, c, why)
        guard(c)
        stop_timers(c)
        unindex(c)
        history!(c, why, nil)
        end_sync_quietly(c)
        destroy_later(c)
      end

      # Destroyed when the unit commits (kept if it fails).
      def destroy_later(c)
        if eco.in_unit?
          eco.after_commit { world.destroy(c) if c.world }
        else
          world.destroy(c) if c.world
        end
      end

      # An item makes a companion stronger (mods, up to `max` of a kind).
      def augment!(owner, c, item)
        require_owner!(owner, c)
        raise ValidationError, "You must be carrying it." unless item.location.equal?(owner)
        raise ValidationError, "#{c.name} must be with you." unless c.room&.equal?(owner.room)

        f = @defs.all(:fusion).values.find do |x|
          x["kind"] == "augmentation" && x["item"] == item.proto_id &&
            (Array(x["sources"]).empty? || Array(x["sources"]).include?(cd(c)["t"]))
        end
        raise ValidationError, "#{item.name} can't be used on #{c.name}." unless f

        raise ValidationError, "#{c.name} can take no more of that." if f["max"] && Array(cd(c)["aug"]).count(f.id) >= f["max"].to_i
        ok, why = check_req(f["requires"], c, companion: c, actor: owner)
        raise ValidationError, "Not yet: #{why}." unless ok

        success = f["chance"].nil? || rng.rand < f["chance"].to_f
        eco.atomic do
          guard(c)
          pay!(owner, f["costs"], sink: "companion augmentation")
          eco.set_aside(item, 1) if success || f["failure"] != "keep"
          next unless success

          (cd(c)["aug"] ||= []) << f.id
          apply_passives(c)
          history!(c, "augmented:#{f.id}", owner)
          dirty(c)
          emit(:companion_fused, companion: c, owner: owner, sources: [cd(c)["t"]], fusion: f.id, augmentation: true)
        end
        raise ValidationError, "The augmentation fails." unless success

        Array(f["fx"]).each { |fx| YamiMUD.best_effort("companions: fx") { @engine.appearance.apply_entity_effect(c, fx) } }
        f
      end

      # -- breeding --------------------------------------------------------------------------------------

      def breeding_for(a, b)
        pair = [cd(a)["t"], cd(b)["t"]]
        @defs.all(:breeding).values.find { |x| pair.all? { |t| Array(x["templates"]).include?(t) } }
      end

      # Two companions produce an egg (or young): both must be the owner's,
      # here, breedable, rested; the generation limit holds.
      def breed!(owner, a, b)
        raise ValidationError, "Breed which two?" if a.nil? || b.nil? || a.equal?(b)
        raise ValidationError, "Both must be yours and here." unless [a, b].all? { |c| owner_id(c) == owner.id && c.room&.equal?(owner.room) }

        [a, b].each do |c|
          raise ValidationError, "#{c.name} can't breed." if category_of(c)&.[]("breedable") == false
          left = cd(c)["bc"].to_f - wall_now
          raise ValidationError, "#{c.name} needs more time (#{left.ceil}s)." if left.positive?
        end
        d = breeding_for(a, b) or raise ValidationError, "Those two can't breed."
        gen = [cd(a)["gen"].to_i, cd(b)["gen"].to_i].max + 1
        raise ValidationError, "That line can go no further (generation #{d['max_generation']})." if d["max_generation"] && gen > d["max_generation"].to_i

        ok, why = check_req(d["requires"], a, companion: a, actor: owner)
        raise ValidationError, "Not yet: #{why}." unless ok

        result = @defs.template(d["result"] || cd(a)["t"]) or raise ValidationError, "The offspring is not defined."
        unless d["egg"] # (young are born at once, beside their owner: there must be room for them)
          ok, why = capacity_after(owner, gain: [[result, true]])
          raise ValidationError, "No room for the young: #{why[0].downcase}#{why[1..]}" unless ok
        end
        inh = d["inherit"] || {}
        stats = inherited_stats([a, b], inh["stats"].to_f)
        if (mu = d["mutation"]) && rng.rand < mu["chance"].to_f
          Array(mu["stats"]).each { |s| stats[s] = stats[s].to_f + mu["amount"].to_f }
        end
        abil = inh["abilities"] ? ([a, b].flat_map { |c| Array(cd(c)["ab"]) }.uniq - Array(result["starting"])).sample(inh["abilities"].to_i.clamp(0, 10), random: rng) : []
        out = nil
        eco.atomic do
          pay!(owner, d["costs"], sink: "companion breeding")
          [a, b].each do |c|
            guard(c)
            cd(c)["bc"] = (wall_now + d["cooldown"].to_f).round
            dirty(c)
          end
          base = (result["stats"] || {}).to_h { |s, v| [s, v.is_a?(Array) ? v[0].to_f + rng.rand * (v[1].to_f - v[0].to_f) : v.to_f] }
          stats.each { |s, n| base[s] = base[s].to_f + n }
          egg_data = { "template" => result.id, "gen" => gen, "parents" => [a.id, b.id], "stats" => base.transform_values { |v| v.round(2) },
                       "abilities" => abil, "incubation" => d["incubation"].to_f }
          if d["egg"]
            out = spawn_entity(d["egg"], owner)
            out["egg"] = egg_data
            dirty(out)
          else
            out = make_companion!(spawn_entity(result["proto"], owner.room), owner, result, source: "bred", stats: egg_data["stats"],
                                                                                         extra: { "gen" => gen, "parents" => [a.id, b.id] })
            abil.each { |ab| learn_quietly(out, ab) }
          end
          emit(:companion_bred, companion: out, owner: owner, parents: [a.id, b.id], generation: gen, egg: !d["egg"].nil?)
        end
        @stats[:bred] += 1
        out
      end
    end
  end
end
