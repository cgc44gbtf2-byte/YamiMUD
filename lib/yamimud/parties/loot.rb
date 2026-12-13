# frozen_string_literal: true

module YamiMUD
  module Parties
    # Loot (mixed into Parties::System). When everyone combat rewards for
    # a defeat is in one party, the party's loot method places the drops
    # (Combat extension distribute_loot):
    #
    #   free_for_all  combat's own way: the body is reserved for those who
    #                 earned it, and any of them takes anything
    #   round_robin   each item to the next eligible member in turn
    #   need_greed    items of the chosen quality or better are rolled for
    #                 (need, greed or pass; members who can't use or carry
    #                 an item pass automatically); the rest are free
    #   master        everything waits for the master looter to hand out
    #   individual    each eligible member gets loot rolled for them alone
    #                 (instead of the shared drops, never as well)
    #   contribution  each item to a member drawn by their share
    #   custom        a pack's party_loot_rule
    #
    # A reserved item (item["party_loot"]) can be taken only by the member
    # it is for, until loot.lock_seconds pass; then by anyone eligible, and
    # once the corpse's own lock ends, by anyone. With loot.deliver, an
    # assigned item moves into the member's inventory at once when they are
    # there and can take it, through every inventory rule (capacity,
    # binding, unique items); otherwise it waits for them. Nothing is ever
    # created twice: the items are combat's drops (individual loot replaces
    # them), and a transfer either happens whole or not at all.
    module Loot
      KEY = "party_loot"

      def lp = policy("loot") || {}
      def loot_method(p) = p.loot || lp["method"] || "free_for_all"

      # Combat extension: true when the party placed the loot itself.
      def distribute_loot(victim, drops, into, weights, defeat)
        chars = weights.keys.grep(Character)
        return nil if chars.empty?

        ps = chars.map { |c| party_of(c) }.uniq
        return nil unless ps.size == 1 && ps.first

        p = ps.first
        method = loot_method(p)
        return nil if method == "free_for_all"

        g = @engine.gear
        src = "loot:#{defeat}"
        items = if method == "individual"
                  chars.flat_map do |c|
                    d = g.loot_for(victim, seed: Zlib.crc32("#{defeat}:#{c.id}"))
                    g.spawn_loot(d, into: into, source: "#{src}:#{c.id}").each { |i| reserve(i, p, c, chars) }
                  end
                else
                  return true if drops.empty?

                  g.spawn_loot(drops, into: into, source: src)
                end
        return true if items.empty?

        case method
        when "individual" then nil
        when "round_robin"
          order = p.members.keys.select { |id| chars.any? { |c| c.id == id } }
          items.each do |i|
            c = chars.find { |x| x.id == order[p.rr % order.size] }
            p.rr += 1
            reserve(i, p, c, chars)
          end
        when "master"
          items.each { |i| reserve(i, p, nil, chars, master: true) }
          ml = master_of(p)
          tell(char_of(ml), "{yellow}[Party] #{items.size} item#{'s' unless items.size == 1} wait for you to hand out ('#{cmd('loot')} give <item> <member>').{x}") if ml
        when "need_greed"
          items.each do |i|
            if rollable?(i)
              start_roll(p, i, chars)
            else
              reserve(i, p, nil, chars)
            end
          end
        when "contribution"
          rng = Random.new(Zlib.crc32(defeat.to_s))
          items.each { |i| reserve(i, p, weighted_pick(weights.slice(*chars), rng), chars) }
        when "custom"
          custom_loot(p, items, chars, victim)
        end
        publish(:party_loot_distributed, party: p, victim: victim, defeat: defeat, method: method, items: items)
        dirty!(p)
        true
      end

      LOOT_WORDS = { "free_for_all" => "free for all", "round_robin" => "round robin", "need_greed" => "need before greed",
                     "master" => "master looter", "individual" => "individual", "contribution" => "by contribution", "custom" => "the game's own rule" }.freeze
      def loot_words(m) = LOOT_WORDS[m.to_s] || m.to_s.tr("_", " ")

      def master_of(p) = (p.master && p.member(p.master)) || p.leader

      def weighted_pick(weights, rng)
        total = weights.values.sum
        return weights.keys.first if total <= 0

        x = rng.rand * total
        weights.each do |c, w|
          x -= w
          return c if x <= 0
        end
        weights.keys.last
      end

      def custom_loot(p, items, chars, victim)
        hook = @defs.hooks[:loot_rules][lp["rule"].to_s]
        out = hook && guarded("party loot rule #{lp['rule']}") { hook.call(items, chars, { party: p, victim: victim }, @engine.api) }
        out = {} unless out.is_a?(Hash)
        items.each do |i|
          c = out[i]
          reserve(i, p, chars.find { |x| x.equal?(c) || x.id == c.to_s || x.name == c.to_s }, chars)
        end
      end

      # -- reservations --------------------------------------------------------------------------

      def reserve(item, p, char, eligible, master: false, roll: nil)
        item[KEY] = { "party" => p.id, "for" => char&.id, "eligible" => eligible.map(&:id), "master" => master || nil,
                      "roll" => roll, "until" => (now + lp["lock_seconds"].to_f).round(1) }.compact
        if char
          publish(:party_loot_assigned, party: p, item: item, character: char, via: master ? "master" : "policy")
          deliver(item, char)
        end
        item
      end

      # The item's reservation in force, or nil. Orphans are no
      # reservation: a roll that no longer exists (a cold start of
      # temporary parties, persistence none, a disbanded party, a roll
      # discarded) or a master looter's hold for a party that is gone.
      def reservation(item)
        r = item.is_a?(Item) && item[KEY]
        return nil unless r.is_a?(Hash)
        return nil if r["roll"] && !@rolls.key?(r["roll"])
        return nil if r["master"] && !@parties.key?(r["party"].to_s)
        return nil if r["until"].to_f <= now && !r["roll"]

        r
      end

      # Where a roll's item was when the roll began (a corpse or a room):
      # moved since (taken while the party system was off), the roll is moot.
      def roll_item_in_place?(r, item) = r["from"].nil? || item.location&.id == r["from"]

      # Why `actor` may not take `item` (nil: they may).
      def loot_restriction(actor, item)
        r = reservation(item) or return nil
        return "That is being rolled for (#{cmd('loot')})." if r["roll"]
        return nil if actor.respond_to?(:id) && r["for"] == actor.id

        if r["for"]
          who = @parties[r["party"]]&.member(r["for"])&.name || "someone else"
          return "That is reserved for #{who}."
        end
        return "That waits for the master looter." if r["master"]
        return "That is reserved for those who won it." unless Array(r["eligible"]).include?(actor.respond_to?(:id) ? actor.id : nil)

        nil
      end

      def taken(e)
        item = e[:entity]
        return unless item.is_a?(Item) && item[KEY].is_a?(Hash) && e[:to].is_a?(Character)

        item.delete_prop(KEY)
      end

      # Into the member's inventory now, if they are there and may carry
      # it (every inventory rule: capacity, binding, unique items).
      def deliver(item, char)
        return false unless lp["deliver"] != false && char.respond_to?(:online?) && char.online?
        return false unless item.world && char.room && same_spot?(item, char)

        if (why = carry_restriction(char, item))
          tell(char, "{yellow}#{item.name} is yours, waiting where it fell (#{why}).{x}")
          return false
        end
        world.transfer(item, char, actor: char, reason: :loot)
        tell(char, "{green}You receive #{item.name}.{x}")
        true
      rescue ValidationError => e
        tell(char, "{yellow}#{item.name} is yours, waiting where it fell (#{e.message.sub(/\.\z/, '')}).{x}")
        false
      end

      def same_spot?(item, char)
        loc = item.location
        loc = loc.location while loc.is_a?(Item) && loc.location
        loc.equal?(char.room)
      end

      # Weight past what the character can carry (the inventory's own
      # checks run on the transfer itself).
      def carry_restriction(char, item)
        g = @engine.gear
        return nil unless g.enabled? && g.respond_to?(:carry_capacity)

        cap = YamiMUD.best_effort("parties: capacity") { g.carry_capacity(char) }.to_f
        return nil unless cap.positive?

        w, = g.carried(char)
        w.to_f + g.weight_of(item).to_f > cap + 1e-9 ? "you can't carry that much" : nil
      end

      # -- need before greed ---------------------------------------------------------------------

      def rollable?(item)
        q = lp["roll_quality"] or return true
        g = @engine.gear
        return true unless g.enabled? && g.gear?(item)

        want = g.defs.all(:quality)[q.to_s] or return true
        g.view(item).quality_rank >= (want["rank"] || 0)
      end

      def start_roll(p, item, chars)
        id = ID.generate("lr")
        n = (@roll_seq += 1)
        r = { "id" => id, "n" => n, "party" => p.id, "item" => item.id, "name" => item.name, "eligible" => chars.map(&:id),
              "answers" => {}, "until" => now + lp["roll_seconds"].to_f, "seed" => Zlib.crc32("#{id}:#{item.id}"),
              "from" => item.location&.id }.compact
        @rolls[id] = r
        reserve(item, p, nil, chars, roll: id)
        chars.each do |c|
          if (why = auto_pass(c, item))
            r["answers"][c.id] = "pass"
            tell(c, "{bblack}[Party] You pass on #{item.name} (#{why}).{x}")
          else
            tell(c, "{yellow}[Party] Roll ##{n} for #{item.name}: '#{cmd('loot')} need #{n}', 'greed #{n}' or 'pass #{n}'.{x}")
          end
        end
        publish(:party_loot_roll_started, party: p, roll: r, item: item)
        schedule_deadlines
        resolve_roll(r) if r["answers"].size >= r["eligible"].size
        r
      end

      # Why a member passes without being asked: offline, or they could
      # never have it (bound to someone else, a unique item they own).
      def auto_pass(c, item)
        return "offline" unless c.online?

        g = @engine.gear
        return nil unless g.enabled? && g.gear?(item)
        return "it is bound to someone else" unless g.bound_ok?(c, item)
        return "you already have one" if g.view(item).unique == "owner" && g.owns_proto?(c, item)

        nil
      end

      # Whether `c` could use it (what "need" means): the item's own requirements.
      def usable?(c, item)
        g = @engine.gear
        return true unless g.enabled? && g.gear?(item)

        req = g.view(item).requires or return true
        ok, = Gear::Conditions.check(@engine, c, req)
        ok
      end

      def rolls_for(p) = @rolls.values.select { |r| r["party"] == p.id }.sort_by { |r| r["n"] }

      def find_roll(p, word)
        list = rolls_for(p)
        raise ValidationError, "Nothing is being rolled for." if list.empty?
        return list.first if word.to_s.strip.empty?

        w = word.to_s.delete_prefix("#").strip.downcase
        list.find { |r| r["n"].to_s == w } || list.find { |r| r["name"].downcase.include?(w) } or
          raise ValidationError, "There is no roll #{word}."
      end

      def answer_roll(char, word, choice)
        p = require_party!(char)
        r = find_roll(p, word)
        raise ValidationError, "That roll isn't yours." unless r["eligible"].include?(char.id)
        raise ValidationError, "You have already chosen (#{r['answers'][char.id]})." if r["answers"].key?(char.id)

        choice = choice.to_s
        raise ValidationError, "Need, greed or pass." unless %w[need greed pass].include?(choice)

        item = world.find(r["item"])
        if choice == "need" && item && !usable?(char, item)
          raise ValidationError, "You can't use #{r['name']}: greed or pass."
        end
        r["answers"][char.id] = choice
        tell(char, "You #{choice == 'pass' ? 'pass on' : "roll #{choice} for"} #{r['name']}.")
        publish(:party_loot_roll_answered, party: p, roll: r, character: char, choice: choice)
        dirty!(p, protocol: false) # (saved: a restart keeps the answer)
        resolve_roll(r) if r["answers"].size >= r["eligible"].size
        r
      end

      def resolve_roll(r)
        return unless @rolls.delete(r["id"])

        p = @parties[r["party"]]
        item = world&.find(r["item"])
        rng = Random.new(r["seed"])
        results = r["eligible"].to_h { |id| [id, { "choice" => r["answers"][id] || "pass", "roll" => rng.rand(1..100) }] }
        winner_id = %w[need greed].each do |kind|
          best = results.select { |_, x| x["choice"] == kind }.max_by { |id, x| [x["roll"], id] }
          break best.first if best
        end
        winner_id = nil unless winner_id.is_a?(String)
        publish(:party_loot_rolled, party: p, roll: r, item: item, results: results, winner_id: winner_id)
        return unless p && item&.world
        unless roll_item_in_place?(r, item)
          item.delete_prop(KEY) if item[KEY]
          return
        end

        winner = winner_id && present_char(p.member(winner_id) || Member.new(id: "", name: ""))
        eligible = r["eligible"].filter_map { |id| (m = p.member(id)) && present_char(m) }
        name = winner_id && p.member(winner_id)&.name
        words = results.map { |id, x| "#{p.member(id)&.name || '?'} #{x['choice']}#{" #{x['roll']}" unless x['choice'] == 'pass'}" }.join(", ")
        notify(p, "#{r['name']}: #{name ? "#{name} wins" : 'everyone passed'} (#{words}).")
        if winner
          reserve(item, p, winner, eligible)
        elsif winner_id
          item[KEY] = item[KEY].except("roll").merge("for" => winner_id)
        else
          reserve(item, p, nil, eligible)
        end
        dirty!(p)
      end

      def release_roll_items(r)
        item = world&.find(r["item"])
        item.delete_prop(KEY) if item&.[](KEY)
        false
      end

      # -- master looter -------------------------------------------------------------------------

      def set_master(actor, word)
        p = require_party!(actor)
        require!(p, actor, "loot")
        m = find_member(p, word) or raise ValidationError, "No one called #{word} is in your party."
        p.master = m.id
        notify(p, "#{m.name} is the master looter.")
        publish(:party_policy_changed, party: p, setting: "master", value: m.id, by: actor)
        dirty!(p)
        m
      end

      # The master looter hands an item to an eligible member.
      def give_loot(actor, item, word)
        p = require_party!(actor)
        ml = master_of(p)
        raise ValidationError, "Only the master looter hands out loot." unless ml && ml.id == actor.id

        r = reservation(item)
        raise ValidationError, "#{item.name} isn't waiting to be handed out." unless r && r["master"] && r["party"] == p.id
        raise ValidationError, "#{item.name} isn't here." unless same_spot?(item, actor)

        m = find_member(p, word) or raise ValidationError, "No one called #{word} is in your party."
        raise ValidationError, "#{m.name} didn't earn a share of that." unless Array(r["eligible"]).include?(m.id)

        c = present_char(m) or raise ValidationError, "#{m.name} isn't in the game."
        eligible = Array(r["eligible"]).filter_map { |id| (x = p.member(id)) && present_char(x) }
        reserve(item, p, c, eligible, master: true)
        notify(p, "#{actor.name} gives #{item.name} to #{m.name}.")
        dirty!(p)
        c
      end

      # -- choosing methods ----------------------------------------------------------------------

      def set_loot_method(actor, method)
        p = require_party!(actor)
        require!(p, actor, "loot")
        m = method.to_s.downcase.tr("-", "_").then { |x| { "ffa" => "free_for_all", "need" => "need_greed", "rr" => "round_robin" }[x] || x }
        allowed = Array(lp["methods"]).map(&:to_s)
        raise ValidationError, "Loot methods: #{allowed.join(', ')}." unless allowed.include?(m) && LOOT_METHODS.include?(m)
        raise ValidationError, "This game has no custom loot rule." if m == "custom" && lp["rule"].nil?

        p.loot = m
        notify(p, "Loot is now #{loot_words(m)}.")
        publish(:party_policy_changed, party: p, setting: "loot", value: m, by: actor)
        dirty!(p)
        m
      end

      def set_reward_method(actor, method)
        p = require_party!(actor)
        require!(p, actor, "rewards")
        m = method.to_s.downcase
        allowed = Array(rp["methods"]).map(&:to_s)
        raise ValidationError, "Reward methods: #{allowed.join(', ')}." unless allowed.include?(m) && REWARD_METHODS.include?(m)
        raise ValidationError, "This game has no custom distribution." if m == "custom" && rp["rule"].nil?
        raise ValidationError, "This game has no levels to share by." if m == "level" && policy("level_stat").nil?

        p.rewards = m
        notify(p, "Rewards are now shared by #{m == 'level' ? 'level' : m}#{' contribution' if %w[individual weighted].include?(m)}.")
        publish(:party_policy_changed, party: p, setting: "rewards", value: m, by: actor)
        dirty!(p)
        m
      end
    end
  end
end
