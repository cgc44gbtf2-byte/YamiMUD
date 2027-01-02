# frozen_string_literal: true

module YamiMUD
  module Combat
    # Defeat, death and rewards (mixed into Combat::System). What happens
    # is a death_policy chosen by who was beaten and how (players, NPCs,
    # duels, sparring): surrender, incapacitation, unconsciousness or
    # death, a corpse or none, items kept, left in the corpse or dropped,
    # respawning, penalties and recovery. Permanent death is never the
    # default. Each defeat has one id: it happens, and pays out, once.
    module Defeat
      def alive?(entity)
        return false unless entity&.world
        return false if entity.fighter&.defeated || entity.combat_data["def"]

        lib = rpg
        vid = vital_id(entity)
        if lib.resources? && (b = lib.block(entity)) && b.has_resource?(vid) && b.surely_positive?(vid)
          return true
        end

        v = vital_value(entity)
        v.nil? || v.positive?
      end

      # The resource whose exhaustion is defeat: the policy's (Health), or
      # what an extension says for this entity (a vehicle's Hull).
      def vital_id(entity = nil)
        return policy("vital") || "health" unless entity && !@extensions.empty?

        ext_value(:vital_for, entity) || policy("vital") || "health"
      end

      # Read often (every validation and strike asks whether both sides
      # still stand): kept per entity while the block's change counter,
      # the definitions and the clock are what they were.
      def vital_value(entity)
        lib = rpg
        vid = vital_id(entity)
        return nil unless lib.resources? && lib.defs.resources.key?(vid)

        b = lib.block(entity) or return nil
        gen = b.generation
        ver = lib.defs.version
        now = lib.now
        c = @vital_cache[entity]
        return c[3] if c && c[0] == gen && c[1] == ver && c[2] == now && c[4].equal?(b)

        @vital_cache.clear if @vital_cache.size > 50_000
        v = lib.resource_value(entity, vid)
        @vital_cache[entity] = [gen, ver, now, v, b]
        v
      end

      # Health ran out: defeat now, or (simultaneous resolution) at the end
      # of this instant, so blows landing at the same moment all land and
      # both fighters can fall.
      def check_defeat(entity, by:, act:)
        v = vital_value(entity)
        return unless v && v <= 0 && !entity.combat_data["def"] && !entity.fighter&.defeated

        if @in_batch && policy("simultaneous")
          (@batch_dying ||= {}.compare_by_identity)[entity] ||= [by, act]
        else
          defeat!(entity, by: by, act: act)
        end
      end

      # The timeline calls this after each instant's events.
      def resolve_batch(_t)
        dying = @batch_dying
        return if dying.nil? || dying.empty?

        @batch_dying = nil
        @stats[:simultaneous] += 1 if dying.size > 1
        dying.each { |e, (by, act)| defeat!(e, by: by, act: act) }
      end

      def death_policy_for(entity)
        eng = engagement_of(entity)
        map = policy("death")
        key = case eng&.kind
              when "duel" then "duel"
              when "spar" then "spar"
              else Combatant.player?(entity) ? "player" : "npc"
              end
        id = (key == "npc" && proto_combat(entity)["death"]) || map[key]
        @defs.death(id) || @defs.death(map["npc"])
      end

      def defeat!(entity, by: nil, act: nil)
        return if entity.fighter&.defeated || entity.combat_data["def"]
        # A vehicle (an extension's entity) is wrecked its own way.
        if !@extensions.empty? && ext_value(:defeated, entity, by, act)
          leave(entity, reason: :defeated) if engaged?(entity)
          return
        end

        pol = death_policy_for(entity)
        outcome = pol&.[]("outcome") || "incapacitate"
        id = "d#{@death_seq += 1}#{(wall_now * 1000).to_i % 1_000_000}"
        f = fighter(entity)
        f.defeated = id
        eng = engagement_of(entity)
        @stats[:"defeat_#{outcome}"] += 1
        record = { "id" => id, "policy" => pol&.id, "outcome" => outcome, "at" => wall_now.round(1), "by" => by&.id }
        killer = by && controller_of(by)
        room = entity.room
        publish(:combat_character_defeated, entity: entity, by: by, controller: killer, outcome: outcome, policy: pol&.id, defeat: id)
        case outcome
        when "surrender"
          surrender!(entity)
          f.defeated = nil
          return
        when "death"
          died!(entity, pol, record, by)
        else
          incapacitated!(entity, pol, record, outcome)
        end
        # (1.0.12: a boss or an elite; told in the room, and to everyone who fought it wherever they are now)
        announce_victory(entity, room, eng ? fought(eng, entity) : []) unless Combatant.player?(entity)
        # After the corpse exists (loot goes into it, reserved for the eligible).
        rewards!(entity, eng, by, pol, id) if eng && pol&.[]("rewards") != false
        leave(entity, reason: :defeated) if engagement_of(entity)
      end

      def died!(entity, pol, record, by)
        tell(entity, "{red}#{pol['message'] || 'You have been slain!'}{x}")
        tell_room(entity.room, "{!defeat} {@defeat}#{entity.pn} is slain!{x}", except: listeners(entity))
        publish(:combat_character_died, entity: entity, by: by, defeat: record["id"])
        corpse = make_corpse(entity, pol, record) if pol["corpse"] != false
        if Combatant.player?(entity)
          record["until"] = (wall_now + pol["delay"].to_f).round(1)
          entity.combat_data["def"] = record
          dirty(entity)
          return permanent_death!(entity, record) if pol["permanent"]

          schedule_respawn(entity, record, pol)
        else
          cancel_all(entity, reason: :defeated)
          @ai_minds&.delete(entity)
          @engine.world.destroy(entity) if entity.world && !Combatant.player?(entity)
        end
        corpse
      end

      def incapacitated!(entity, pol, record, outcome)
        state = outcome == "unconscious" ? "unconscious" : "incapacitated"
        set_state(entity, state, source: "defeat:#{record['id']}", duration: pol["recovery"].to_f) if @defs.state(state)
        tell(entity, "{red}#{pol['message'] || (outcome == 'unconscious' ? 'You lose consciousness.' : 'You collapse, unable to fight on.')}{x}")
        tell_room(entity.room, "{!defeat} {@defeat}#{entity.pn} #{outcome == 'unconscious' ? 'falls unconscious' : 'collapses'}.{x}", except: listeners(entity))
        publish(:combat_character_incapacitated, entity: entity, defeat: record["id"], outcome: outcome)
        record["until"] = (wall_now + pol["recovery"].to_f).round(1)
        entity.combat_data["def"] = record
        dirty(entity)
        schedule_respawn(entity, record, pol)
      end

      def permanent_death!(entity, record)
        entity.set_flag("dead") if entity.respond_to?(:set_flag)
        record["permanent"] = true
        dirty(entity)
      end

      # Recovery (incapacitation) or respawning (death), after the policy's
      # delay. Saved in combat_data["def"], so a restart or a logout does
      # not skip it: logging in finishes what is due.
      def schedule_respawn(entity, record, pol)
        delay = [record["until"].to_f - wall_now, 0.0].max
        @timeline.after(delay, order: 8, key: skey(entity), label: "recover #{record['id']}") do
          finish_defeat(entity) if entity.world && entity.combat_data.dig("def", "id") == record["id"]
        end
        pol
      end

      def finish_defeat(entity)
        record = entity.combat_data["def"] or return
        return if record["permanent"]

        pol = @defs.death(record["policy"])
        entity.combat_data.delete("def")
        entity.fighter.defeated = nil if entity.fighter
        if record["outcome"] == "death" && pol
          room = respawn_room(entity, pol)
          if room && !room.equal?(entity.room)
            entity.is_a?(Actor) ? @engine.world.move_actor(entity, room, silent: true) : entity.move_to(room)
          end
          penalty!(entity, pol)
        end
        clear_state_from(entity, "defeat:#{record['id']}")
        if rpg.resources? && rpg.block(entity) && (v = vital_id(entity))
          m = rpg.resource_max(entity, v).to_f
          want = [(m * (pol&.[]("health") || 25).to_f / 100.0).ceil, 1].max
          rpg.set_resource(entity, v, [want, m].min, reason: :recovered) if rpg.resource_value(entity, v).to_f < want
        end
        dirty(entity)
        tell(entity, record["outcome"] == "death" ? "{green}You return to life.{x}" : "{green}You come to.{x}")
        publish(:combat_character_recovered, entity: entity, defeat: record["id"])
      end

      def respawn_room(entity, pol)
        w = @engine.world
        case pol["respawn"]
        when "room" then w.room(pol["room"]) || w.room(@engine.config["game.start_room"])
        when "home" then (entity["home"] && w.room(entity["home"])) || w.room(@engine.config["game.start_room"])
        when "none" then entity.room
        else w.room(@engine.config["game.start_room"])
        end
      end

      def penalty!(entity, pol)
        (pol["penalty"] || {}).each do |res, pct|
          next unless rpg.resources? && rpg.defs.resources.key?(res) && rpg.block(entity)

          m = rpg.resource_max(entity, res).to_f
          rpg.consume(entity, res, m * pct.to_f / 100.0, partial: true, reason: :penalty)
        end
        mods = Array(pol["mods"])
        return if mods.empty? || !rpg.block(entity)

        rpg.transaction(entity, reason: :penalty) do |tx|
          mods.each_with_index do |m, i|
            spec = m.merge("source" => "death_penalty", "id" => "dp:#{i}", "category" => "penalty")
            spec["duration"] ||= pol["recovery"] if pol["recovery"].to_f.positive?
            tx.apply(spec)
          end
        end
      rescue ValidationError => e
        Log.warn("combat penalty: #{e.message}")
      end

      # A corpse: a container where the body fell, holding what the policy
      # leaves in it. Made once per defeat id; decays after the policy's
      # time; loot in it may be reserved for those who earned it.
      def make_corpse(entity, pol, record)
        if (made = @corpses[record["id"]]) && made.world
          return made
        end

        room = entity.room or return nil
        info = { "of" => entity.id, "name" => entity.name, "defeat" => record["id"], "at" => wall_now.round(1),
                 "decay" => (wall_now + (pol["decay"] || 600).to_f).round(1), "owners" => [], "lock" => 0 }
        corpse = Item.new(id: YamiMUD::ID.generate("i"), name: "the corpse of #{entity.name}",
                          keywords: ["corpse", *entity.name.downcase.split.reject { |w| %w[a an the].include?(w) }].uniq,
                          description: "The body of #{entity.name}.", flags: %w[container corpse], props: { "corpse" => info })
        @engine.world.register(corpse)
        corpse.move_to(room)
        @engine.world.mark_dirty(corpse)
        move_belongings(entity, corpse, room, pol)
        @corpses[record["id"]] = corpse
        schedule_decay(corpse)
        @stats[:corpses] += 1
        publish(:combat_corpse_created, corpse: corpse, entity: entity, defeat: record["id"])
        corpse
      end

      def move_belongings(entity, corpse, room, pol)
        mode = pol["items"] || (Combatant.player?(entity) ? "keep" : "corpse")
        return if mode == "keep" || !entity.respond_to?(:items)

        entity.items.dup.each do |i|
          YamiMUD.best_effort("combat: unequip on defeat") { gear.unequip(entity, i, reason: :defeat) } if gear.enabled? && Gear::ItemData.worn?(i)
          dest = mode == "drop" ? room : corpse
          begin
            @engine.world.transfer(i, dest, reason: :admin)
          rescue ValidationError
            i.move_to(dest)
            @engine.world.mark_dirty(i)
          end
        end
      end

      def schedule_decay(corpse)
        at = corpse["corpse"]["decay"].to_f
        @timeline.after([at - wall_now, 0.0].max, order: 9, key: corpse.id, label: "decay #{corpse.id}") do
          next unless corpse.world

          tell_room(corpse.room, "#{corpse.name.sub(/\Athe /, 'The ')} crumbles to dust.") if corpse.room
          @engine.world.destroy(corpse)
          publish(:combat_corpse_decayed, corpse: corpse)
        end
      end

      # Corpses saved in the world are found once after a boot (only items
      # flagged as corpses are looked at) and their decay rescheduled.
      def reschedule_corpses
        @engine.world.each_entity do |e|
          next unless e.is_a?(Item) && e.flag?("corpse") && e["corpse"].is_a?(Hash)

          @corpses[e["corpse"]["defeat"]] = e
          schedule_decay(e)
        end
      end

      # Loot in a corpse can be reserved for those who earned it for a while.
      def loot_allowed?(actor, container)
        c = container.is_a?(Item) && container["corpse"]
        return true unless c.is_a?(Hash)
        return true if c["lock"].to_f <= wall_now || Array(c["owners"]).empty?

        Array(c["owners"]).include?(side_of(actor))
      end

      # -- surrender ---------------------------------------------------------------------

      def surrender!(entity)
        eng = engagement_of(entity) or return
        foes = eng.hostiles_of(entity)
        foes.each { |b| eng.calm(entity, b) }
        tell(entity, "You surrender.")
        tell_room(entity.room, "#{entity.pn} surrenders.", except: listeners(entity))
        publish(:combat_surrendered, entity: entity, to: foes)
        set_state(entity, "surrendered", source: "surrender") if @defs.state("surrendered")
        f = fighter(entity)
        cancel_all(entity, reason: :ended)
        foes.each { |b| (fb = b.fighter) && fb.target.equal?(entity) && retarget(b) }
        f.target = nil
        check_end(eng)
      end

      # -- rewards -------------------------------------------------------------------------

      # Once per defeat: shares by contribution (damage done), the victim's
      # own money split (never created unless the policy mints some), loot
      # into the corpse reserved for the eligible for a while, faction
      # standing, quest progress, and an event for future experience and
      # progression systems. Rewards go to controllers (players), not to
      # the combatants they operate.
      def rewards!(victim, eng, by, _pol, defeat_id)
        return if @rewarded.key?(defeat_id)

        @rewarded[defeat_id] = true
        @rewarded.shift while @rewarded.size > 10_000
        rp = @defs.reward(proto_combat(victim)["reward"] || policy("reward")) or return
        dmg = eng.damage[victim] || {}
        cw = Hash(rp["contribution"]).transform_keys(&:to_s)
        w_dmg = cw.key?("damage") ? cw["damage"].to_f : 1.0
        w_taken = cw["taken"].to_f
        w_support = cw["support"].to_f
        shares = {}.compare_by_identity
        parts = {}.compare_by_identity # recipient => {"damage", "taken", "support"} (the event reports it)
        add = lambda do |who, kind, n, w|
          return unless n.to_f.positive? || kind == "damage"

          c = reward_recipient(who)
          (parts[c] ||= Hash.new(0.0))[kind] += n.to_f
          shares[c] = (shares[c] || 0.0) + n.to_f * w if w.positive?
          shares[c] ||= 0.0
        end
        dmg.each { |att, n| add.(att, "damage", n, w_dmg) }
        if w_taken.positive?
          eng.damage.each { |hurt, by_whom| add.(hurt, "taken", by_whom[victim], w_taken) if by_whom.key?(victim) }
        end
        if w_support.positive?
          support_for(victim, eng, dmg).each { |who, n| add.(who, "support", n, w_support) }
        end
        total = shares.values.sum
        by = reward_recipient(by) if by
        shares[by] ||= 0.0 if by
        min = rp["min_share"].to_f
        eligible = shares.select { |c, n| c.world && (total.zero? || 100.0 * n / total >= min || (by && c.equal?(by))) }
        eligible = eligible.select { |c, _| Combatant.player?(c) } if rp["players_only"]
        return if eligible.empty?

        weights = case rp["distribution"]
                  when "equal" then eligible.transform_values { 1.0 }
                  when "killer" then eligible.select { |c, _| by && c.equal?(by) }.transform_values { 1.0 }
                  else eligible.transform_values { |n| [n, 0.0001].max }
                  end
        weights = eligible.transform_values { 1.0 } if weights.empty?
        # a party shares its members' part as it has chosen
        unless @extensions.empty?
          body = @corpses.values.find { |x| x.world && x["corpse"]&.[]("defeat") == defeat_id }
          where = victim.room || body&.room || (body&.location.is_a?(Room) ? body.location : nil)
          w2 = ext_value(:reward_weights, victim, weights, { by: by, policy: rp, defeat: defeat_id, damage: dmg, engagement: eng, room: where })
          # (an empty answer is an answer: none of them may have it)
          weights = w2.compare_by_identity if w2.is_a?(Hash)
          return if weights.empty?
        end
        given = {}
        eco = @engine.economy
        if rp["purse"] != false && victim.respond_to?(:wallet)
          # The purse (coins are items: they fall with the body as loot);
          # digital money is not carried and can't be taken.
          eco.ledger.balances(eco.wallet_id(victim)).each do |cur, amount|
            next if eco.currency(cur).digital?

            amount -= eco.ledger.held(eco.wallet_id(victim), cur)
            split_money(weights, amount) { |c, n| move_money(victim, c, cur, n, given, defeat_id) }
          end
        end
        (rp["mint"] || {}).each do |cur, range|
          lo, hi = Array(range).map(&:to_i)
          hi ||= lo
          amount = lo + Random.new(stable_hash(defeat_id)).rand((hi - lo).abs + 1)
          split_money(weights, amount) do |c, n|
            next unless c.respond_to?(:adjust_balance)

            n = eco.issue(to: c, cur: cur, amount: n, source: "combat", op: "defeat:#{defeat_id}:mint:#{c.id}:#{cur}",
                          meta: { "victim" => victim.name })
            (given[c] ||= {})[cur] = given.dig(c, cur).to_i + n if n.positive?
          end
        end
        corpse = @corpses.values.find { |x| x.world && x["corpse"]&.[]("defeat") == defeat_id }
        if rp["loot"] != false && gear.enabled? && (corpse || victim.room)
          drops = gear.loot_for(victim, seed: stable_hash(defeat_id))
          placed = !@extensions.empty? && ext_value(:distribute_loot, victim, drops, corpse || victim.room, weights, defeat_id)
          gear.spawn_loot(drops, into: corpse || victim.room, source: "loot:#{defeat_id}") unless drops.empty? || placed
        end
        if corpse && rp["lock"].to_f.positive?
          corpse["corpse"] = corpse["corpse"].merge("owners" => weights.keys.map { |x| side_of(x) },
                                                    "lock" => (wall_now + rp["lock"].to_f).round(1))
          @engine.world.mark_dirty(corpse)
        end
        weights.each_key do |c|
          (rp["faction"] || {}).each do |fid, n|
            @engine.gameplay&.factions&.adjust(c, fid, n.to_i, reason: :combat) if Combatant.player?(c)
          end
          if rp["quest"] != false && Combatant.player?(c) && victim.respond_to?(:proto_id) && victim.proto_id
            @engine.gameplay&.quests&.note_kill(c, victim.proto_id, op: "#{@op_prefix}:#{defeat_id}")
          end
          got = given[c] || {}
          ::YamiMUD::Presentation::Categories.about("loot") { tell(c, "{green}You receive #{got.map { |cur, n| eco.fmt(cur, n) }.join(', ')}.{x}") } unless got.empty?
        end
        @stats[:rewards] += 1
        publish(:combat_reward_distributed, victim: victim, defeat: defeat_id, shares: weights.transform_keys(&:id),
                                            given: given.transform_keys(&:id), damage: dmg.transform_keys(&:id),
                                            contribution: parts.to_h { |c, h| [c.id, h.to_h] })
        # for encounter summaries: read after the rewards were given, never before
        tally_reward(victim: victim, defeat: defeat_id, shares: weights.transform_keys(&:id), given: given.transform_keys(&:id),
                     contribution: parts.to_h { |c, h| [c.id, h.to_h] })
      end

      # Who is rewarded for a combatant's share: its controller, or whom an
      # extension names (a companion's owner); nobody is rewarded twice.
      # The support that counts towards this victim's defeat:
      # given to those who fought it (struck it or were struck by it), by
      # someone who isn't on its side; healing counted up to the harm the
      # ally suffered in the fight (healing what was never lost, or a fight
      # drawn out to heal more, adds nothing); and all support together no
      # more than the damage the victim received. {supporter => points}
      def support_for(victim, eng, dmg)
        fought = eng.participants_against(victim)
        out = {}.compare_by_identity
        eng.support.each do |who, allies|
          next if who.equal?(victim) || ally?(who, victim) # (the victim's own side helps it, not its defeat)
          next if fought.empty? || allies.none? { |ally, _| fought.key?(ally) }

          pts = allies.sum do |ally, kinds|
            next 0.0 unless fought.key?(ally) && !eng.hostile?(who, ally)

            [kinds["heal"].to_f, eng.harm_to(ally)].min + kinds["aid"].to_f
          end
          out[who] = pts if pts.positive?
        end
        cap = dmg.values.sum.to_f
        total = out.values.sum
        out.transform_values! { |n| n * cap / total } if total > cap && total.positive?
        out
      end

      def reward_recipient(att)
        c = controller_of(att)
        @extensions.empty? ? c : (ext_value(:reward_to, c) || c)
      end

      def split_money(weights, amount)
        sum = weights.values.sum
        return if amount.to_i <= 0 || sum <= 0

        left = amount.to_i
        list = weights.to_a
        list.each_with_index do |(c, w), i|
          n = i == list.size - 1 ? left : (amount * w / sum).floor
          n = [n, left].min
          left -= n
          yield c, n if n.positive?
        end
      end

      def move_money(from, to, cur, n, given, defeat_id)
        return unless to.respond_to?(:adjust_balance)

        eco = @engine.economy
        n = [n, eco.ledger.available(eco.wallet_id(from), cur)].min
        return unless n.positive?

        eco.pay(from: eco.wallet_id(from), to: to, cur: cur, amount: n, type: "loot", fee: false,
                op: "defeat:#{defeat_id}:purse:#{to.id}:#{cur}", meta: { "victim" => from.name })
        (given[to] ||= {})[cur] = given.dig(to, cur).to_i + n
      end
    end
  end
end
