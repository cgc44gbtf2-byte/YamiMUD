# frozen_string_literal: true

module YamiMUD
  module Parties
    # Encounters and rewards (mixed into Parties::System).
    #
    # While party members fight, what each does in the encounter (an
    # engagement) is noted from combat's own events: damage taken and
    # prevented, healing given to others (a resource change made `by` the
    # healer), support actions, actions at all. When something is defeated,
    # combat works out its rewards (docs/COMBAT.md) and asks the party
    # system how a party shares its part (Combat extension
    # reward_weights): the party's members who are eligible (present, near
    # enough, not idle, in the same instance) share it by the party's
    # method. Party reward types (party_reward) are then granted on those
    # shares, once per defeat (operation ids make a retry a no-op).
    #
    # Safeguards: only damage to the defeated counts as damage dealt;
    # healing counts only for others, only while they are in the fight and
    # never more than the party lost (heal_cap); support is capped; idle,
    # absent, disconnected or far-away members get nothing (but, with the
    # policy's `fallen`, whoever fell in this very fight keeps the share
    # they had earned, 1.0.40); a companion's part is its owner's (never a
    # share of its own); a defeat is shared once; members far below the
    # party's highest level get a reduced share.
    module Rewards
      ENC_MAX = 2000

      def stat_zero = { "taken" => 0.0, "prevented" => 0.0, "healing" => 0.0, "support" => 0, "actions" => 0, "last" => nil }

      # -- tracking ------------------------------------------------------------------------------

      def enc_for(eng)
        return nil unless eng.respond_to?(:id)

        e = (@enc[eng.id] ||= { "t" => now, "c" => {} })
        @enc.shift while @enc.size > ENC_MAX
        e
      end

      def recipient(e)
        cs = @engine.combat
        r = cs.enabled? ? (YamiMUD.best_effort("parties: recipient") { cs.reward_recipient(e) } || e) : e
        owner_or_self(r)
      end

      def entry(eng, char)
        e = enc_for(eng) or return nil
        e["c"][char.id] ||= stat_zero
      end

      # Credit someone with a contribution (packs may call it too:
      # api.parties.credit(healer, :healing, 25, target: tank)). Only party
      # members are tracked; the encounter is the target's (a healer
      # standing back still heals into the tank's fight), else theirs, or
      # the one given.
      def credit(who, kind, amount, eng: nil, target: nil)
        c = recipient(who)
        return false unless c.is_a?(Character) && in_party?(c)

        cs = @engine.combat
        eng ||= target && YamiMUD.best_effort("parties: engagement") { cs.engagement_of(target) }
        eng ||= YamiMUD.best_effort("parties: engagement") { cs.engagement_of(c) }
        st = eng && entry(eng, c) or return false
        k = kind.to_s
        case k
        when "healing", "prevented", "taken" then st[k] += amount.to_f.clamp(0, 1e9)
        when "support", "actions" then st[k] += amount.to_i.clamp(0, 1000)
        else return false
        end
        st["last"] = now
        true
      end

      def track_damage(e)
        o = e[:outcome]
        target = e[:target]
        return unless target && e[:amount].to_f.positive?

        c = recipient(target)
        return unless c.is_a?(Character) && in_party?(c)

        eng = @engine.combat.engagement_of(target) || @engine.combat.engagement_of(c)
        (st = eng && entry(eng, c)) && (st["taken"] += e[:amount].to_f)
        _ = o
      end

      def track_mitigation(e)
        o = e[:outcome] or return
        n = o.prevented.to_f
        return unless n.positive? && o.defender

        credit(o.defender, :prevented, n, eng: @engine.combat.engagement_of(o.defender))
      end

      def track_intercept(e) = credit(e[:interceptor], :support, 1)

      # Healing given to another member in a fight (a change made `by` a
      # healer); restoring something else is support.
      def track_resource(e)
        by = e[:by]
        ent = e[:entity]
        return unless by.is_a?(Actor) && ent && !by.equal?(ent) && e[:value].to_f > e[:was].to_f
        return unless same_party?(by, ent)

        cs = @engine.combat
        eng = cs.enabled? && cs.engagement_of(ent) or return
        vital = YamiMUD.best_effort("parties: vital") { cs.vital_id(ent) }
        if e[:resource].to_s == vital.to_s
          credit(by, :healing, e[:value].to_f - e[:was].to_f, eng: eng)
        else
          credit(by, :support, 1, eng: eng)
        end
      end

      def track_action(e)
        a = e[:act] or return
        actor = e[:actor] || a.actor
        c = recipient(actor)
        return unless c.is_a?(Character) && in_party?(c)

        eng = @engine.combat.engagement_of(actor) or return
        st = entry(eng, c) or return
        st["actions"] += 1
        st["last"] = now
        return unless a.kind == "utility" && Array(a.targets).any? { |t| !t.equal?(actor) && same_party?(c, t) }

        st["support"] += 1
      end

      def track_joined(e)
        c = recipient(e[:actor])
        return unless c.is_a?(Character) && in_party?(c) && e[:engagement]

        (st = entry(e[:engagement], c)) && (st["last"] ||= now)
      end

      def encounter_ended(e)
        eng = e[:engagement] or return
        id = eng.id
        @engine.scheduler.after(60, owner: :parties, name: "parties.encounter") { @enc.delete(id) }
      end

      # -- eligibility ---------------------------------------------------------------------------

      def rp = policy("rewards") || {}

      def level_of(c)
        st = policy("level_stat") or return nil
        rpg = @engine.rpg
        rpg.enabled? ? YamiMUD.best_effort("parties: level") { rpg.value(c, st) }&.to_f : nil
      end

      def idle_seconds(c)
        s = c.respond_to?(:session) ? c.session : nil
        s.respond_to?(:idle_seconds) ? s.idle_seconds.to_f : 0.0
      end

      # (1.0.40) A member was defeated: whom they were fighting is noted, so
      # that when one of those falls to the others they can be paid (policy
      # rewards.fallen). Ids only: nobody is kept in memory by it.
      FALLEN_SECONDS = 900.0

      def track_fallen(e)
        c = e[:entity]
        return unless rp["fallen"] && c.is_a?(Character) && in_party?(c)

        eng = @engine.combat.engagement_of(c)
        foes = (eng ? eng.actors : []).push(e[:by]).compact.reject { |x| x.equal?(c) || same_party?(c, recipient(x)) }
        @fallen.delete_if { |_, f| now - f["at"] > FALLEN_SECONDS }
        return if foes.empty?

        was = @fallen[c.id]
        @fallen[c.id] = { "at" => now, "foes" => ((was ? was["foes"] : []) | foes.map(&:id)).last(50) }
      end

      # Did they fall fighting this one, a little while ago?
      def fell_to?(c, victim)
        f = @fallen[c.id]
        f && now - f["at"] <= FALLEN_SECONDS && f["foes"].include?(victim.id) ? true : false
      end

      # They fell, and their party is still fighting the same enemies.
      def fight_goes_on?(c)
        f = @fallen[c.id]
        return false unless f && rp["fallen"] && now - f["at"] <= FALLEN_SECONDS && (p = party_of(c))

        online_chars(p).any? do |m|
          eng = !m.equal?(c) && @engine.combat.engagement_of(m)
          eng && eng.actors.any? { |x| f["foes"].include?(x.id) }
        end
      end

      # Why a member gets nothing of a defeat at `room` (nil: eligible).
      # fallen: they fell in this fight, having earned a share of it.
      def ineligible(c, room, contributed:, fallen: false)
        return "offline" unless c.world && c.room
        return "disconnected" if !c.online? && !rp["offline"]
        return nil if fallen
        return "another instance" if instance_of(c.room) != instance_of(room)

        case rp["proximity"].to_s
        when "room" then return "too far" unless c.room.equal?(room)
        when "rooms" then return "too far" unless rooms_within?(c.room, room, rp["rooms"].to_i)
        when "area" then return "too far" unless c.room.area.equal?(room.area)
        when "universe" then return "too far" unless universe_of(c.room) == universe_of(room)
        end
        idle = rp["idle_seconds"].to_f
        return "idle" if !contributed && idle.positive? && idle_seconds(c) > idle

        nil
      end

      # Within n steps of exits (a bounded search).
      def rooms_within?(a, b, n)
        return true if a.equal?(b)

        seen = { a => true }
        frontier = [a]
        n.clamp(0, 10).times do
          nxt = []
          frontier.each do |r|
            r.exits.each_value do |ex|
              to = world.room(ex.to) or next
              return true if to.equal?(b)
              next if seen[to]

              seen[to] = true
              nxt << to
            end
          end
          frontier = nxt
        end
        false
      end

      # -- sharing a defeat ----------------------------------------------------------------------

      # Shares are kept for the last thousands of defeats (the same one is
      # asked about again for its loot): not with everyone who ever had one.
      def forget_shares(char)
        @weighted.each_value { |shares| shares.delete(char) } # (an empty one stays: it says that nobody gets anything)
        true
      end

      # Combat extension: the shares of a defeat's rewards, with each
      # party's part (the sum of its members' shares as combat worked them
      # out) shared among its eligible members by the party's method.
      def reward_weights(victim, weights, info)
        defeat = info[:defeat]
        return @weighted[defeat] if defeat && @weighted.key?(defeat)

        room = info[:room] || victim.room
        by_party = {}
        weights.each_key do |r|
          next unless r.is_a?(Character) && (p = party_of(r))

          (by_party[p] ||= []) << r
        end
        return nil if by_party.empty?

        out = {}.compare_by_identity
        weights.each { |r, w| out[r] = w unless r.is_a?(Character) && by_party.key?(party_of(r)) }
        dmg = Hash.new(0.0).compare_by_identity
        (info[:damage] || {}).each { |att, n| dmg[recipient(att)] += n.to_f }
        by_party.each do |p, recs|
          # (nowhere known: no member can be shown to be there)
          next unless room

          pool = recs.sum { |r| weights[r].to_f }
          shares, report = share_party(p, victim, room, recs, dmg, info[:engagement])
          sum = shares.values.sum
          # (the report goes out even when no one is eligible: it says why)
          publish(:party_encounter_participation, party: p, victim: victim, defeat: defeat, contributions: report)
          next if sum <= 0

          shares.each { |c, w| out[c] = pool * w / sum }
          publish(:party_rewards_distributed, party: p, victim: victim, defeat: defeat, method: report_method(p),
                                              shares: shares.to_h { |c, w| [c.id, (w / sum).round(4)] })
          @stats[:shared] += 1
        end
        # (empty when no one is eligible: then no one is rewarded, never
        # combat's original recipients instead)
        if defeat
          @weighted[defeat] = out
          @weighted.shift while @weighted.size > 5000
        end
        out
      end

      def report_method(p) = p.rewards || rp["method"] || "weighted"

      # [{char => weight}, {id => report}] for one party's eligible members.
      def share_party(p, victim, room, recs, dmg, eng)
        e = eng && @enc[eng.id]
        taken = e ? e["c"].values.sum { |s| s["taken"].to_f } : 0.0
        cap = rp["heal_cap"].to_f * taken
        rows = {}
        present_chars(p).each do |c|
          st = (e && e["c"][c.id]) || stat_zero
          heal = [st["healing"].to_f, cap].min
          support = [st["support"].to_i, rp["support_cap"].to_i].min
          score = dmg[c] + st["prevented"].to_f + heal + support * rp["support_value"].to_f
          contributed = score.positive? || recs.include?(c)
          # (a share of combat's own reckoning, or what only a party counts:
          # a scratch before falling is not enough)
          fell = rp["fallen"] && (recs.include?(c) || score > dmg[c]) && fell_to?(c, victim)
          why = ineligible(c, room, contributed: contributed, fallen: fell)
          rows[c] = { "damage" => dmg[c].round(2), "prevented" => st["prevented"].to_f.round(2), "healing" => heal.round(2),
                      "support" => support, "score" => score.round(2), "level" => level_of(c), "excluded" => why, "fell" => fell || nil }.compact
        end
        elig = rows.reject { |_, r| r["excluded"] }
        shares = shares_for(report_method(p), elig, party: p, victim: victim)
        rows.each { |c, r| r["share"] = shares[c] ? (shares[c] / [shares.values.sum, 1e-9].max).round(4) : 0.0 }
        [shares, rows.to_h { |c, r| [c.id, r.merge("name" => c.name)] }]
      end

      # Weights by method for eligible rows ({key => {"score", "level"}});
      # the Studio's simulator uses the same function.
      def shares_for(method, elig, party: nil, victim: nil)
        total = elig.values.sum { |r| r["score"].to_f }
        min = rp["min_contribution"].to_f
        shares = case method
                 when "equal" then elig.transform_values { 1.0 }
                 when "individual" then elig.transform_values { |r| contributor?(r, total, min) ? r["score"].to_f : 0.0 }
                 when "level" then elig.transform_values { |r| [r["level"] || 1.0, 0.1].max }
                 when "custom" then party ? custom_shares(party, victim, elig) : elig.transform_values { 1.0 }
                 else
                   base = rp["base"].to_f.clamp(0, 1)
                   elig.transform_values do |r|
                     c = contributor?(r, total, min) ? r["score"].to_f : 0.0
                     total.positive? ? base + (1 - base) * c / total : 1.0
                   end
                 end
        level_penalty!(shares, elig)
        shares.reject { |_, w| !w.is_a?(Numeric) || w <= 0 }
      end

      def contributor?(r, total, min) = r["score"].positive? && (min.zero? || (total.positive? && r["score"] / total >= min))

      # Power-levelling: a member more than level_gap below the highest
      # eligible level gets level_penalty of their share.
      def level_penalty!(shares, elig)
        gap = rp["level_gap"].to_i
        return if gap <= 0 || policy("level_stat").nil?

        top = elig.values.filter_map { |r| r["level"] }.max or return
        shares.each_key do |c|
          lv = elig.dig(c, "level") or next
          shares[c] *= rp["level_penalty"].to_f if top - lv > gap
        end
      end

      def custom_shares(p, victim, elig)
        hook = @defs.hooks[:distributions][rp["rule"].to_s] or return elig.transform_values { 1.0 }
        info = elig.to_h { |c, r| [c.id, r.merge("name" => c.name)] }
        out = guarded("party distribution #{rp['rule']}") { hook.call(info, { party: p, victim: victim }, @engine.api) }
        return elig.transform_values { 1.0 } unless out.is_a?(Hash)

        elig.keys.to_h { |c| [c, (out[c.id] || out[c.name] || 0).to_f.clamp(0, 1e9)] }
      end

      # -- reward types --------------------------------------------------------------------------

      # After combat paid a defeat's rewards: the game's party reward types
      # on the same shares (once per defeat).
      def defeat_rewards(e)
        defeat = e[:defeat] or return
        return if @granted.key?(defeat)

        @granted[defeat] = true
        @granted.shift while @granted.size > 5000
        victim = e[:victim]
        shares = (e[:shares] || {}).filter_map do |id, w|
          c = world&.players&.find { |x| x.id == id.to_s } or next
          [c, w.to_f]
        end.to_h
        grant(:defeat, shares, victim: victim, key: "d:#{defeat_op(defeat)}", defeat: defeat)
      end

      # A defeat's operation name, unique across restarts (combat's per-boot
      # prefix): the same one combat credits quest kills under.
      def defeat_op(defeat)
        cs = @engine.combat
        "#{cs.respond_to?(:op_prefix) ? cs.op_prefix : 'x'}:#{defeat}"
      end

      # Grants every reward of `per` (defeat or completion) on `shares`
      # ({character => weight}). key: what makes it once-only.
      def grant(per, shares, victim: nil, key:, only: nil, defeat: nil)
        list = @defs.all(:reward).values.select { |r| (r["per"] || "defeat") == per.to_s }
        list = list.select { |r| Array(only).map(&:to_s).include?(r.id) } if only
        return {} if list.empty? || shares.empty?

        given = Hash.new { |h, k| h[k] = {} }
        list.each do |r|
          next if r["applies"] && victim && !Array(r["applies"]).include?(victim.respond_to?(:proto_id) ? victim.proto_id : nil)

          rec = r["solo"] == false ? shares.select { |c, _| in_party?(c) } : shares
          next if rec.empty?

          amount = reward_amount(r, victim, rec)
          amount = 1.0 if r["kind"] == "quest" && !r.data.key?("amount") && !r["rule"] # (a kill credit needs no amount)
          next unless amount.positive?

          sum = rec.values.sum
          rec.each do |c, w|
            n = r["split"] == false || sum <= 0 ? amount : amount * w / sum
            n = r["kind"] == "currency" || r["kind"] == "reputation" ? n.floor : n.round(2)
            next unless n.positive? || r["kind"] == "quest"

            got = give_reward(r, c, n, victim, "#{key}:#{r.id}:#{c.id}", defeat: defeat)
            given[c.id][r.id] = got if got
          end
        end
        given.each do |cid, got|
          c = shares.keys.find { |x| x.id == cid }
          words = got.filter_map { |rid, n| n.is_a?(Numeric) ? "#{fmt_n(n)} #{@defs.reward(rid).name}" : nil }
          tell(c, "{green}You receive #{words.join(', ')}.{x}") if c && !words.empty?
        end
        publish(:party_rewards_granted, per: per.to_s, key: key, victim: victim, defeat: defeat, given: given) unless given.empty?
        given
      end

      def fmt_n(n) = n == n.round ? n.round.to_s : n.round(2).to_s

      def reward_amount(r, victim, rec)
        if r["rule"] && (hook = @defs.hooks[:formulas][r["rule"]])
          v = guarded("party formula #{r['rule']}") { hook.call(victim, rec.keys, { reward: r.id, base: r["amount"] }, @engine.api) }
          return v.to_f.clamp(0, 1_000_000_000) if v.is_a?(Numeric)
        end
        r["amount"].to_f
      end

      def op_token(s) = "pt#{Digest::SHA256.hexdigest(s)[0, 20]}"

      def give_reward(r, c, n, victim, key, defeat: nil)
        t = r["target"]
        case r["kind"]
        when "currency"
          eco = @engine.economy
          got = eco.issue(to: c, cur: t, amount: n.to_i, source: "party", op: "party:#{key}", meta: { "reward" => r.id })
          got.to_i.positive? ? got : nil
        when "stat"
          @engine.rpg.progress(c, t, n, via: :party, op_id: op_token(key))
          n
        when "resource"
          @engine.rpg.restore(c, t, n, op_id: op_token(key))
          n
        when "reputation"
          f = @engine.gameplay&.factions or return nil
          RewardLedger.once(c, "party:#{key}") { f.adjust(c, t, n.to_i, reason: :party) } ? n : nil
        when "quest"
          q = @engine.gameplay&.quests or return nil
          vp = victim.respond_to?(:proto_id) ? victim.proto_id : nil
          proto = t || vp or return nil
          # The defeated's own kill: the same operation combat credits it
          # under (one defeat, one credit). Anything else: once per reward.
          op = defeat && proto == vp ? defeat_op(defeat) : "party:#{key}"
          q.note_kill(c, proto, op: op).empty? ? nil : :quest
        when "custom"
          hook = @defs.hooks[:formulas][r["rule"]] or return nil
          ran = RewardLedger.once(c, "party:#{key}") do
            guarded("party reward #{r.id}") { hook.call(victim, [c], { reward: r.id, give: n, key: key }, @engine.api) }
          end
          ran ? n : nil
        end
      rescue ValidationError => e # (a duplicate operation is one: already given)
        Log.debug("parties: reward #{r.id} to #{c.name}: #{e.message}")
        nil
      end
    end
  end
end
