# frozen_string_literal: true

module YamiMUD
  module Gear
    # Loot tables and item generation (mixed into Gear::System).
    #
    #   loot_table :bandit do
    #     rolls [1, 3]                               # how many weighted picks
    #     rarity common: 80, uncommon: 15, rare: 5   # rarity distribution (times the levels' weights)
    #     quality %w[poor fine]                      # quality range (by rank)
    #     affixes [0, 2]                             # random affixes per item
    #     guaranteed item: "town:copper_coin", qty: [2, 9]
    #     entry item: "gear:dagger", weight: 5, materials: %w[iron steel]
    #     entry table: :trinkets, weight: 2           # nested
    #     entry set: :shadowstalker, weight: 1        # a random piece of a set
    #     entry nothing: true, weight: 10
    #     entry item: "gear:crown", weight: 1, unique: true, when: {quest: "king", state: "completed"}
    #   end
    #
    # Generation only plans ([Drop, ...]) until #spawn_loot makes the items:
    # previews and simulations never touch the world. Seeds make it
    # reproducible. Combat rewards will call this later; nothing here kills
    # or rewards anyone.
    module Loot
      Drop = Struct.new(:proto, :qty, :quality, :rarity, :material, :affixes, keyword_init: true)
      MAX_NEST = 6

      # Plans loot from a table: [Drop, ...].
      def roll_loot(table_id, seed: nil, actor: nil, depth: 0)
        t = @defs.loot(table_id) or raise ValidationError, "There is no loot table #{table_id}."
        rng = seed.is_a?(Random) ? seed : Random.new(seed || job_seed)
        return [] if depth > MAX_NEST

        out = []
        Array(t["guaranteed"]).each { |e| out.concat(resolve_entry(t, e, rng, actor, depth)) }
        lo, hi = t["rolls"] ? Gear.range!(t["rolls"], "rolls") : [1, 1]
        n = lo == hi ? lo.to_i : rng.rand(lo.to_i..hi.to_i)
        entries = Array(t["entries"]).select { |e| e["when"].nil? || (actor && Conditions.met?(@engine, actor, e["when"])) }
        n.times do
          e = weighted(entries, rng) { |x| (x["weight"] || 1).to_f } or break
          out.concat(resolve_entry(t, e, rng, actor, depth))
        end
        out
      end

      def resolve_entry(t, e, rng, actor, depth)
        return [] if e["nothing"]
        return [] if e["chance"] && rng.rand > e["chance"].to_f
        return roll_loot(e["table"], seed: rng, actor: actor, depth: depth + 1) if e["table"]

        proto = e["item"]
        if e["set"]
          s = @defs.set(e["set"]) or return []
          pieces = s["pieces"].flat_map { |p| p["protos"] }
          proto = pieces[rng.rand(pieces.size)] if pieces.any?
        end
        return [] unless proto && world.prototype(proto)
        return [] if unique_world?(proto) ? unique_exists?(proto) : (e["unique"] && loot_unique_exists?(proto))

        lo, hi = e["qty"] ? Gear.range!(e["qty"], "qty") : [1, 1]
        qty = lo == hi ? lo.to_i : rng.rand(lo.to_i..hi.to_i)
        return [] if qty <= 0

        rarity = e["rarity"] || pick_rarity(t, rng)
        quality = e["quality"] || pick_quality(t["quality"], rng)
        mats = Array(e["materials"])
        material = mats.empty? ? nil : mats[rng.rand(mats.size)]
        affixes = pick_affixes(t, e, proto, rarity, rng)
        [Drop.new(proto: proto, qty: qty, quality: quality, rarity: rarity, material: material, affixes: affixes)]
      end

      def weighted(list, rng)
        total = list.sum { |x| yield(x) }
        return nil unless total.positive?

        pick = rng.rand * total
        list.each do |x|
          pick -= yield(x)
          return x if pick < 0
        end
        list.last
      end

      def pick_rarity(t, rng)
        dist = t["rarity"]
        return nil if dist.nil? || dist.empty?

        weighted(dist.to_a, rng) { |(r, w)| w.to_f * (@defs.rarity(r)&.[]("weight") || 1).to_f }&.first
      end

      def pick_quality(spec, rng)
        return nil if spec.nil?
        return spec if spec.is_a?(String)

        levels = @defs.ranked(:quality)
        lo = @defs.quality(spec[0])&.[]("rank") || levels.first&.[]("rank") || 0
        hi = @defs.quality(spec[1])&.[]("rank") || levels.last&.[]("rank") || 0
        pool = levels.select { |q| (q["rank"] || 0).between?(lo, hi) }
        weighted(pool, rng) { |q| (q["weight"] || 1).to_f }&.id
      end

      def pick_affixes(t, e, proto, rarity, rng)
        spec = e["affixes"] || t["affixes"]
        return [] unless spec

        lo, hi = Gear.range!(spec, "affixes")
        n = rng.rand(lo.to_i..hi.to_i)
        return [] if n.zero?

        cats = @defs.category_chain(world.prototype(proto)&.dig("gear", "category"))
        rrank = rarity ? (@defs.rarity(rarity)&.[]("rank") || 0) : 0
        pool = @defs.all(:affix).values.select do |a|
          (a["applies"].nil? || !(a["applies"] & cats).empty?) &&
            (a["min_rarity"].nil? || rrank >= (@defs.rarity(a["min_rarity"])&.[]("rank") || 0))
        end
        out = []
        n.times do
          a = weighted(pool.reject { |x| out.include?(x.id) }, rng) { |x| (x["weight"] || 1).to_f } or break
          out << a.id
        end
        out
      end

      # Entry-level `unique: true` for an item that is not world-unique:
      # one at a time in the loaded world (counted as they spawn and go).
      def loot_unique_exists?(proto)
        return unique_exists?(proto) if unique_world?(proto)

        @loot_unique_index ||= {}
        list = (@loot_unique_index[proto] ||= begin
          found = []
          world.each_entity { |e| found << e if e.is_a?(Item) && e.proto_id == proto }
          found
        end)
        list.select!(&:world)
        !list.empty?
      end

      # Makes the planned items in a container, room or actor.
      def spawn_loot(drops, into:, source: "loot")
        drops.flat_map do |d|
          stack = world.prototype(d.proto)&.dig("gear", "stackable") == true
          (stack ? 1 : d.qty).times.filter_map do
            item = begin
              world.spawn(d.proto, into: into, spawned_by: source)
            rescue ValidationError => e # a world-unique item that now exists
              Log.debug("loot: #{e.message}")
              next
            end
            ItemData.change(item, history: ["generated", source]) do |g|
              g["n"] = d.qty if stack && d.qty > 1
              o = {}
              o["quality"] = d.quality if d.quality
              o["rarity"] = d.rarity if d.rarity
              o["material"] = d.material if d.material
              g["o"] = o unless o.empty?
              g["aff"] = d.affixes unless Array(d.affixes).empty?
            end
            @loot_unique_index[d.proto] << item if @loot_unique_index&.key?(d.proto)
            item_changed(item)
            item
          end
        end
      end

      def generate_loot(table_id, into:, seed: nil, actor: nil, source: nil)
        spawn_loot(roll_loot(table_id, seed: seed, actor: actor), into: into, source: source || "loot:#{table_id}")
      end

      # Loot an NPC would yield (its prototype's "loot" table), planned
      # only: the future combat system decides when (and whether) to spawn it.
      def loot_for(npc, seed: nil)
        t = npc.respond_to?(:proto_id) && npc.proto_id && world.prototype(npc.proto_id)&.[]("loot")
        t ? roll_loot(t, seed: seed) : []
      end

      # Probabilities of each prototype (and of nothing) from a table, by
      # sampling (Studio preview).
      def loot_odds(table_id, samples: 2000, seed: 1)
        rng = Random.new(seed)
        counts = Hash.new(0)
        qty = Hash.new(0)
        rar = Hash.new(0)
        empty = 0
        samples.times do
          drops = roll_loot(table_id, seed: rng)
          empty += 1 if drops.empty?
          drops.map(&:proto).uniq.each { |p| counts[p] += 1 }
          drops.each do |d|
            qty[d.proto] += d.qty
            rar[d.rarity || "none"] += 1
          end
        end
        { "samples" => samples, "nothing" => (100.0 * empty / samples).round(2),
          "items" => counts.sort_by { |_, c| -c }.map { |p, c| { "proto" => p, "name" => world.prototype(p)&.name, "chance" => (100.0 * c / samples).round(2), "average_qty" => (qty[p].to_f / c).round(2) } },
          "rarity" => rar.transform_values { |c| c } }
      end
    end
  end
end
