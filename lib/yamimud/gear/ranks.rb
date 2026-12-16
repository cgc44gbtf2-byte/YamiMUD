# frozen_string_literal: true

module YamiMUD
  module Gear
    # Equipment ranks (1.0.0, docs/ADVANCEMENT.md#equipment-ranks), mixed
    # into Gear::System and computed by Equipment#refresh beside sets and
    # resonance, so they follow every change to what is worn: equipping,
    # removing, enhancing, awakening, repairing, wear and tear, sockets.
    #
    # An `equipment_rank` definition (a "rank track") scores equipment and
    # names the rank the score reaches:
    #
    #   measures "armor"   one aggregate score from every equipped item
    #                      that is not a weapon, each times its slot weight
    #                      (summed, or averaged);
    #   measures "weapon"  every wielded weapon scored on its own, with its
    #                      own rank; the holder's weapon rank is their best
    #                      weapon's.
    #
    # Scores come from the item view (factors): a base, advancement levels
    # and tiers, per-track points (refinement, ascension...), quality,
    # rarity, category, material and tag tables, filled sockets, any
    # numeric attribute path (armor protection, weapon damage...), its
    # condition (a worn-out piece scores less until repaired) and a pack's
    # formula. Ranks are thresholds of the score, in order, each with a
    # name, a colour, words for descriptions and appearance effects for the
    # holder (cosmetic, through the appearance framework).
    #
    # Ranks give no statistics by default. A rank's "mods" apply only when
    # the gear policy turns on rank_bonuses. They never replace set bonuses
    # and never restrict who may wear what.
    #
    # Holders: characters, companions and mounts by default ("holders":
    # character, npc, companion, mount, vehicle), each with ranks of their
    # own. Like resonance these are derived, never saved; the leaderboard
    # of players' best scores is (gear/ranks.json), when a track asks for
    # one.
    module Ranks
      MOD_PREFIX = "rank:"
      HOLDERS = %w[character npc companion mount vehicle].freeze
      DEFAULT_HOLDERS = %w[character companion mount].freeze
      FACTOR_KEYS = %w[base per_level tracks per_tier quality rarity categories materials tags sockets attributes condition rule
                       ascension specializations].freeze
      RANK_KEYS = %w[id name min color description look effects mods].freeze
      COLOR = /\A(\{[a-z0-9_#]+\})*\z/
      LEADERBOARD_FILE = "gear/ranks.json"

      # -- validation (Registry) -----------------------------------------------------------------

      def self.check!(data, defs)
        f = data["factors"] || {}
        raise ValidationError, "factors must be an object" unless f.is_a?(Hash)

        bad = f.keys - FACTOR_KEYS
        raise ValidationError, "factors: unknown fields #{bad.join(', ')} (fields: #{FACTOR_KEYS.join(', ')})" unless bad.empty?

        %w[base per_level per_tier sockets ascension].each { |k| Gear.number(f[k], "factors.#{k}") if f[k] }
        %w[tracks quality rarity categories materials tags specializations].each do |k|
          next unless f[k]
          raise ValidationError, "factors.#{k} must be an object" unless f[k].is_a?(Hash)

          f[k].each { |id, n| (id == "*" || Gear.id!(id, "factors.#{k}")) && Gear.number(n, "factors.#{k}.#{id}") }
        end
        f["tracks"]&.each_key { |t| defs[:enhancement]&.key?(t) || raise(ValidationError, "factors.tracks: unknown enhancement #{t}") }
        if (a = f["attributes"])
          raise ValidationError, "factors.attributes must be an object of attribute paths" unless a.is_a?(Hash)

          a.each do |path, n|
            raise ValidationError, "factors.attributes: \"#{path}\" is not a path like \"armor.protection.*\"" unless Advancement::PATH.match?(path)
            raise ValidationError, "factors.attributes: #{path} must start with one of #{Advancement::ATTR_ROOTS.join(', ')}" unless Advancement::ATTR_ROOTS.include?(path.split(".").first)

            Gear.number(n, "factors.attributes.#{path}")
          end
        end
        raise ValidationError, "factors.condition must be true or false" unless [nil, true, false].include?(f["condition"])

        Gear.id!(f["rule"], "factors.rule") if f["rule"]
        bad = Array(data["holders"]) - HOLDERS
        raise ValidationError, "holders: unknown #{bad.join(', ')} (holders: #{HOLDERS.join(', ')})" unless bad.empty?

        (data["slot_weights"] || {}).each { |s, w| Gear.id!(s, "slot_weights") && Gear.number(w, "slot_weights.#{s}").negative? && raise(ValidationError, "slot_weights.#{s} cannot be negative") }
        ranks = data["ranks"]
        raise ValidationError, "needs ranks: a list of {id, name, min}" unless ranks.is_a?(Array) && !ranks.empty?
        raise ValidationError, "ranks: at most 32" if ranks.size > 32

        seen = {}
        last = -1.0
        data["ranks"] = ranks.each_with_index.map do |r, i|
          w = "ranks[#{i}]"
          raise ValidationError, "#{w} must be an object" unless r.is_a?(Hash)

          bad = r.keys - RANK_KEYS
          raise ValidationError, "#{w}: unknown fields #{bad.join(', ')} (fields: #{RANK_KEYS.join(', ')})" unless bad.empty?

          id = Gear.id!(r["id"], "#{w}.id")
          raise ValidationError, "#{w}: rank #{id} twice" if seen[id]

          seen[id] = true
          min = Gear.number(r["min"] || 0, "#{w}.min").to_f
          raise ValidationError, "#{w}.min cannot be negative" if min.negative?
          raise ValidationError, "#{w}.min must be above the rank before (#{last})" unless min > last

          last = min
          raise ValidationError, "#{w}.color: colour tags only, like {byellow}" unless r["color"].nil? || COLOR.match?(r["color"].to_s)

          %w[name description look].each do |k|
            next unless r[k]
            raise ValidationError, "#{w}.#{k}: at most 300 characters" if r[k].to_s.length > 300
            raise ValidationError, "#{w}.#{k}: no {send:} links" if r[k].to_s.match?(/\{(?:send:|\/send)/i)
          end
          Array(r["effects"]).each { |e| Gear.id!(e, "#{w}.effects") }
          Gear.check_mods!(r["mods"] || [], "#{w}.mods")
          r.merge("id" => id, "min" => min)
        end
        data
      end

      # -- scores --------------------------------------------------------------------------------

      # What kind of holder an entity is, for a track's "holders".
      def holder_kinds(e)
        return ["character"] if e.is_a?(Character)
        return ["vehicle"] if e.is_a?(Vehicle)

        cs = @engine.companions
        comp = YamiMUD.best_effort("ranks: companion") { cs.respond_to?(:companion?) && cs.companion?(e) }
        # (a ridden animal, as appearance's roles have it: an NPC the
        # vehicles system can control; a mount is not counted as an NPC)
        vs = @engine.vehicles
        mount = e.is_a?(Mobile) && YamiMUD.best_effort("ranks: mount") { vs.enabled? && vs.controllable?(e) }
        [(comp ? "companion" : (mount ? nil : "npc")), (mount ? "mount" : nil)].compact
      end

      def rank_tracks_for(e)
        kinds = holder_kinds(e)
        @defs.all(:rank).values.reject { |t| (Array(t["holders"] || DEFAULT_HOLDERS) & kinds).empty? }
      end

      # Whether a track counts an item (from its view).
      def rank_item?(t, v)
        return false unless v.functional
        return false if t["applies"] && (t["applies"] & v.categories).empty?
        return false if t["exclude"] && !(t["exclude"] & v.categories).empty?

        weapon = v.weapon.is_a?(Hash) && !v.weapon["natural"]
        t["measures"] == "weapon" ? weapon : !weapon
      end

      # [{track id => info}, {mod id => spec}]
      def compute_ranks(actor, active)
        tracks = @defs.all(:rank)
        return [{}, {}] unless ranks_on?

        kinds = holder_kinds(actor)
        worn = worn_items(actor)
        info = {}
        mods = {}
        tracks.each_value do |t|
          next if (Array(t["holders"] || DEFAULT_HOLDERS) & kinds).empty?

          contrib = active.filter_map do |item|
            v = view(item)
            next unless rank_item?(t, v)

            [item, item_rank_score(t, item, v, actor), slot_weight(t, worn[item] || [])]
          end
          info[t.id] = rank_summary(t, contrib)
          r = rank_def(t, info[t.id]["rank"])
          next unless r && policy("rank_bonuses") # (no bonuses unless the game asks for them)

          Array(r["mods"]).each_with_index do |m, n|
            next if m["when"] && !Conditions.met?(@engine, actor, m["when"])

            id = "rank:#{t.id}:#{r['id']}:#{n}"
            mods[id] = mod_spec(m, "#{MOD_PREFIX}#{t.id}", id)
          end
        end
        [info, mods]
      end

      # One rule for every score shown or compared (1.0.0 review): an item's
      # score is rounded to the policy's rank_precision (1 decimal by
      # default); what it adds is its rounded score × its slot weight,
      # rounded; a track's score is the rounded sum (or mean) of those, or
      # a weapon's rounded score. Ranks, displays, GMCP, leaderboards and
      # the Studio all read these same numbers.
      def rank_precision = (policy("rank_precision") || 1).to_i.clamp(0, 3)
      def rank_round(x) = x.to_f.round(rank_precision).then { |r| r.zero? ? 0.0 : r } # (no -0.0)

      # A track's info from [[item, score, weight], ...] (scores already
      # rounded, as item_rank_score gives them).
      def rank_summary(t, contrib)
        weapons = nil
        items = contrib.map do |i, s, w|
          { "item" => i.id, "name" => i.name, "score" => s, "weight" => w.round(4), "adds" => rank_round(s * w) }
        end
        if t["measures"] == "weapon"
          weapons = contrib.map { |i, s, _| { "item" => i.id, "name" => i.name, "score" => s, "rank" => rank_for(t, s)&.[]("id") } }
                           .sort_by { |w| [-w["score"], w["name"].to_s] }
          score = weapons.first ? weapons.first["score"] : 0.0
        else
          sum = items.sum { |x| x["adds"] }
          score = rank_round(t["aggregate"] == "average" && !items.empty? ? sum / items.size : sum)
        end
        r = rank_for(t, score)
        nxt = t["ranks"].find { |x| x["min"] > score }
        { "score" => score, "rank" => r&.[]("id"), "next" => nxt&.[]("id"), "next_at" => nxt&.[]("min"),
          "items" => items, "weapons" => weapons }.compact
      end

      # The highest rank a score reaches (nil: below the first).
      def rank_for(t, score) = t["ranks"].reverse.find { |r| score + 1e-9 >= r["min"] }

      # An item's score on a track, remembered with its view (a pack's rule
      # sees the wearer and is asked every time).
      def item_rank_score(t, item, v = view(item), actor = nil)
        return rank_round(compute_rank_score(t, item, v, actor)) if (t["factors"] || {})["rule"]

        memo = ((@rank_memo ||= ObjectSpace::WeakMap.new)[v] ||= {})
        key = [@defs.version, t.id]
        memo.key?(key) ? memo[key] : (memo[key] = rank_round(compute_rank_score(t, item, v, actor)))
      end

      def compute_rank_score(t, item, v, actor)
        f = t["factors"] || {}
        enh = v.enhancements || {}
        # (1.0.0) with an "ascension" factor, ascension tracks score only
        # there (and through "tracks" when named): never twice
        enh = enh.reject { |tid, _| Gear.ascension_track?(@defs.enhancement(tid)) && !(f["tracks"] || {}).key?(tid) } if f.key?("ascension")
        s = f["base"].to_f
        s += f["per_level"].to_f * enh.values.sum
        (f["tracks"] || {}).each { |tr, n| s += n.to_f * enh[tr].to_i }
        if f["per_tier"]
          tiers = enh.sum { |tid, l| (d = @defs.enhancement(tid)) && (tr = tier_for(d, l)) ? tr["index"] : 0 }
          s += f["per_tier"].to_f * tiers
        end
        s += (f["quality"] || {})[v.quality&.id].to_f
        s += (f["rarity"] || {})[v.rarity&.id].to_f
        s += v.categories.sum { |c| (f["categories"] || {})[c].to_f }
        s += v.materials.values.uniq.sum { |m| (f["materials"] || {})[m].to_f }
        s += v.tags.sum { |x| (f["tags"] || {})[x].to_f }
        s += f["sockets"].to_f * Array(v.socketed).count { |x| !x["dormant"] }
        s += ascension_points(f, v) if f.key?("ascension") || f.key?("specializations")
        (f["attributes"] || {}).each { |path, n| s += n.to_f * rank_attribute(v, path) }
        s *= (v.durability_pct / 100.0).clamp(0.0, 1.0) if f["condition"]
        if f["rule"]
          vars = { "score" => s, "level" => enh.values.sum, "quality" => v.quality_rank, "rarity" => v.rarity ? (v.rarity["rank"] || 0) : 0,
                   "durability" => v.durability_pct }
          s = YamiMUD.best_effort("ranks: score rule") do
            formula({ "type" => "custom", "rule" => f["rule"] }, vars, { item: item, actor: actor, track: t.id })
          end || s
        end
        [s.to_f, 0.0].max.round(4)
      end

      # The sum of an attribute path's numbers on a view ("weapon.profiles.*.damage":
      # each profile's damage, a [min, max] pair counted as its average; the
      # best profile when several match a weapon's).
      def rank_attribute(v, path)
        tree = { "durability" => v.max_durability, "value" => v.value, "weight" => v.weight, "capacity" => v.capacity,
                 "weapon" => v.weapon, "armor" => v.armor, "shield" => v.shield, "props" => v.props, "vehicle" => v.gear_data["vehicle"] }
        vals = Advancement.expand(tree, path, false).filter_map do |p|
          x = Advancement.dig(tree, p)
          if x.is_a?(Array)
            nums = x.grep(Numeric)
            nums.empty? ? nil : nums.sum.to_f / nums.size
          elsif x.is_a?(Numeric) then x.to_f
          end
        end
        return 0.0 if vals.empty?

        path.start_with?("weapon.profiles") ? vals.max : vals.sum
      end

      def ranks(actor) = ranks_on? && Gear.holder?(actor) ? (state(actor).ranks || {}) : {}

      # Whether the game has equipment ranks at all (definitions, and the
      # gear policy's "ranks" on): every player-facing path asks this.
      def ranks_on? = enabled? && policy("ranks") != false && !@defs.all(:rank).empty?

      # A weapon's own score and rank on every weapon track (inspection: it
      # need not be worn).
      def item_ranks(item)
        return {} unless ranks_on? && gear?(item)

        v = view(item)
        @defs.all(:rank).values.filter_map do |t|
          next unless rank_item?(t, v)

          s = item_rank_score(t, item, v)
          [t.id, { "score" => s, "rank" => t["measures"] == "weapon" ? rank_for(t, s)&.[]("id") : nil }]
        end.to_h
      end

      # -- words ------------------------------------------------------------------------------------

      def rank_def(t, id) = id && t["ranks"].find { |r| r["id"] == id }
      def rank_name(t, id) = (r = rank_def(t, id)) ? (r["name"] || id.tr("_", " ").capitalize) : "Unranked"

      def rank_label(t, id)
        r = rank_def(t, id)
        return "{bblack}Unranked{x}" unless r

        "#{r['color']}#{rank_name(t, id)}{x}"
      end

      # Lines for equipment, score and companion screens.
      def rank_lines(actor, f = nil)
        return [] unless ranks_on?

        refresh(actor) if Gear.holder?(actor) && !state(actor).fresh
        info = ranks(actor)
        return [] if info.empty?

        info.filter_map do |tid, i|
          t = @defs.rank(tid) or next
          # (a companion or mount with nothing a track counts: not shown)
          next if Array(i["items"]).empty? && !actor.is_a?(Character)

          left = "#{t.name}:"
          what = if t["measures"] == "weapon" && (w = Array(i["weapons"]).first)
                   " (#{w['name']})"
                 else
                   ""
                 end
          nxt = i["next"] ? ", #{rank_name(t, i['next'])} at #{fmt_min(i['next_at'])}" : ""
          line = "#{left} #{rank_label(t, i['rank'])}#{what}  {bblack}score #{fmt_score(i['score'])}#{nxt}{x}"
          f ? "  #{line}" : line
        end
      end

      # A threshold as the content wrote it (22.25 stays 22.25).
      def fmt_min(x) = (f = x.to_f) == f.round ? f.round.to_s : f.to_s

      # A score in words, by the same rule (no trailing zeros: 40, 40.5).
      def fmt_score(x)
        r = rank_round(x)
        r == r.round ? r.round.to_s : r.to_s
      end

      # The sentences a description adds (a rank's "look"), strongest first.
      def rank_looks(actor)
        ranks(actor).filter_map do |tid, i|
          t = @defs.rank(tid) or next
          (r = rank_def(t, i["rank"])) && r["look"]
        end
      end

      # The appearance effects an entity's ranks give it: {effect id => track id}.
      def rank_effects(actor)
        return {} unless ranks_on?

        ranks(actor).each_with_object({}) do |(tid, i), out|
          t = @defs.rank(tid) or next
          r = rank_def(t, i["rank"]) or next
          Array(r["effects"]).each { |e| out[e] = tid }
        end
      end

      # -- changes ----------------------------------------------------------------------------------

      # Rank changes are announced once final, like resonance: inside an
      # economy unit (an advancement), when it commits; never for a unit
      # rolled back. What was announced is compared with what is now.
      def rank_changes(actor)
        st = state(actor)
        return if (st.ranks_pub || {}) == (st.ranks_sig || {})

        eco = @engine.economy
        return if eco.rolling_back?

        eco.in_unit? ? eco.after_commit { publish_ranks(actor) } : publish_ranks(actor)
      end

      def publish_ranks(actor)
        st = state(actor)
        now = st.ranks_sig || {}
        was = st.ranks_pub || {}
        return if now == was

        first = st.ranks_pub.nil?
        quiet = first || !ranks_on? # (turned off: they go without a word, and the leaderboard keeps what it had)
        st.ranks_pub = now
        (was.keys | now.keys).each do |tid|
          a = was[tid]
          b = now[tid]
          next if a == b

          t = @defs.rank(tid)
          rank_leaderboard_update(actor, t, b) if t && b && actor.is_a?(Character) && ranks_on?
          old_rank = a && a[1]
          new_rank = b && b[1]
          next if old_rank == new_rank

          events.publish(:equipment_rank_changed, actor: actor, track: tid, rank: new_rank, was: old_rank,
                                                  score: b ? b[0] : 0, was_score: a ? a[0] : 0)
          next if quiet || t.nil? # (logging in, ranks turned off, or a track that is gone: nothing to announce)

          rank_tell(actor, t, old_rank, new_rank)
        end
        st.ranks_pub = nil unless ranks_on? # (turned back on later: as at login, without a word)
      end

      def rank_tell(actor, t, old_rank, new_rank)
        up = (t["ranks"].index { |r| r["id"] == new_rank } || -1) > (t["ranks"].index { |r| r["id"] == old_rank } || -1)
        msg = "#{t.name} #{up ? 'rises' : 'falls'} to #{rank_label(t, new_rank)}#{up ? '{cyan}!' : '.'}{x}"
        if actor.is_a?(Character)
          actor.send_text("{cyan}Your #{msg.sub(/\A./, &:downcase)}")
        elsif (owner = rank_owner(actor))
          owner.send_text("{cyan}#{actor.name.sub(/\A./, &:upcase)}'s #{msg.sub(/\A./, &:downcase)}")
        end
      end

      # Who hears of a companion's or a mount's rank: its owner, when online.
      def rank_owner(e)
        cs = @engine.companions
        o = YamiMUD.best_effort("ranks: owner") { cs.respond_to?(:owner_of) && cs.owner_of(e) }
        return o if o.is_a?(Character)

        vs = @engine.vehicles
        YamiMUD.best_effort("ranks: rider") { vs.enabled? && vs.respond_to?(:controller) ? vs.controller(e) : nil }.then { |x| x.is_a?(Character) ? x : nil }
      end

      # -- leaderboard -------------------------------------------------------------------------------

      def rank_board
        @rank_board ||= begin
          doc = @engine.store.read_json(LEADERBOARD_FILE)
          doc.is_a?(Hash) && doc["tracks"].is_a?(Hash) ? doc["tracks"].select { |_, v| v.is_a?(Hash) } : {}
        rescue StandardError => e
          Log.warn("gear: rank leaderboard: #{e.message}")
          {}
        end
      end

      def rank_leaderboard_update(char, t, sig)
        return unless t["leaderboard"]

        board = (rank_board[t.id] ||= {})
        score = sig ? sig[0] : 0.0
        cur = board[char.id]
        return if cur && cur["score"] >= score && cur["name"] == char.name # (the best a player has reached)

        board[char.id] = { "name" => char.name, "score" => score, "rank" => sig && sig[1], "at" => Time.now.to_i }
        keep = [policy("rank_leaderboard_size").to_i, 1].max * 4 # (room for players who fall back)
        if board.size > keep
          board.sort_by { |_, x| -x["score"].to_f }.drop(keep).each { |id, _| board.delete(id) }
        end
        @rank_board_dirty = true
      end

      # [[name, score, rank], ...], best first.
      def rank_leaderboard(tid, size = policy("rank_leaderboard_size").to_i)
        (rank_board[tid.to_s] || {}).values.map { |x| x.merge("score" => rank_round(x["score"])) } # (as kept, by today's rule)
                                    .sort_by { |x| [-x["score"], x["name"].to_s] }.first(size)
      end

      # At most every 10 seconds from the gear tick; at once (and waited
      # for) when the world is saved.
      def save_rank_board(force: false)
        return unless @rank_board_dirty
        return if !force && @rank_board_saved && Process.clock_gettime(Process::CLOCK_MONOTONIC) - @rank_board_saved < 10

        @rank_board_dirty = false
        @rank_board_saved = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        doc = { "format" => 1, "tracks" => Gear.deep_copy(rank_board) }
        if force
          @engine.store.transaction { |tx| tx.write_json(LEADERBOARD_FILE, doc) }
        else
          @engine.store.transaction_async(label: "rank leaderboard") { |tx| tx.write_json(LEADERBOARD_FILE, doc) }
        end
      end
    end
  end
end
