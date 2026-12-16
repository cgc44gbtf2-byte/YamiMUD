# frozen_string_literal: true

module YamiMUD
  module Gear
    # Equipment ascension (1.0.0, docs/ASCENSION.md), mixed into
    # Gear::System. It is built on equipment advancement rather than beside
    # it: an ascension track is an advancement track (an `enhancement`
    # definition with an "ascension" field, or of kind "ascension"), its
    # level is kept where every track's is (the item's "enh"), and ascending
    # is Advancement#advance: the same quote, requirements, services,
    # chance, economy unit and events, plus the ascension tier's own costs
    # and requirements. What ascension adds:
    #
    # - ascension tiers with names and bonuses: statistic modifiers,
    #   equipment attribute scaling, effects, unlocks, appearance effects
    #   ("looks"), sockets, enhancement capacity (per category through
    #   "variants", per prototype through the item's "ascension" field);
    # - attribute capacities (attributes, specialized, enchantments,
    #   sockets, effects, abilities), enforced where things are added and
    #   by the item view (anything over a capacity is dormant);
    # - specializations (`specialization` definitions): applied, improved,
    #   replaced and removed, with costs, services and hooks;
    # - reversion: a tier down or all the way, refunding a share of what the
    #   item's own record says was paid (never more), with fees, irreversible
    #   tiers and what is kept or removed, previewed first;
    # - set, resonance and equipment rank contributions (Equipment,
    #   Resonance, Ranks), and appearance through the Appearance effects.
    #
    # An item's ascension record lives in its state ("asc"): what each level
    # cost ("paid"), what each specialization rank cost ("sp"), and the
    # operation ids of requests already carried out ("ops"), so a repeated
    # request changes nothing. Its specializations are "spec": {id => rank}.
    module Ascension
      CAPACITY_KINDS = %w[attributes specialized enchantments sockets effects abilities].freeze
      BONUS_KEYS = %w[mods attributes effects unlocks looks sockets capacity enhancement_capacity skills].freeze
      TIER_KEYS = (%w[name description materials money resources requires item irreversible variants hook] + BONUS_KEYS).freeze
      CONF_KEYS = %w[tiers capacity reversion unascended].freeze
      REVERSION_KEYS = %w[allowed full materials money resources fee keep].freeze
      KEEP_KEYS = %w[specializations attributes sockets enchantments].freeze
      ITEM_REQ_KEYS = %w[min_quality min_rarity rarities min_rank tracks categories tags].freeze
      ITEM_FIELD_KEYS = %w[tracks exclude capacity tiers specializations].freeze
      SPEC_RANK_KEYS = %w[materials money resources requires mods attributes effects unlocks looks].freeze
      SET_KEYS = %w[track min_tier mode thresholds].freeze
      SET_THRESHOLD_KEYS = %w[key name description pieces min_tier points specialization complete mods effects unlocks looks requires].freeze
      EVENTS = %i[ascension_completed ascension_failed specialization_applied specialization_removed equipment_reverted
                  ascension_set_threshold_reached ascension_resonance_threshold_reached].freeze
      MAX_OPS = 32
      ROMAN = [[1000, "M"], [900, "CM"], [500, "D"], [400, "CD"], [100, "C"], [90, "XC"], [50, "L"], [40, "XL"],
               [10, "X"], [9, "IX"], [5, "V"], [4, "IV"], [1, "I"]].freeze

      # -- validation (Registry) -----------------------------------------------------------

      def self.check_capacity!(h, what)
        raise ValidationError, "#{what} must be an object" unless h.is_a?(Hash)

        h.each do |k, n|
          raise ValidationError, "#{what}: unknown capacity #{k} (#{CAPACITY_KINDS.join(', ')})" unless CAPACITY_KINDS.include?(k.to_s)

          c = Integer(n.to_s, exception: false)
          raise ValidationError, "#{what}.#{k}: a whole number 0-64" unless c&.between?(0, 64)
        end
      end

      def self.check_bonus!(b, what)
        Gear.check_mods!(b["mods"], "#{what}.mods") if b["mods"]
        Advancement.check_attrs!(b["attributes"], "#{what}.attributes") if b["attributes"]
        Gear.check_effects!(b["effects"], "#{what}.effects") if b["effects"]
        Array(b["unlocks"]).each { |u| Gear.id!(u, "#{what}.unlocks") }
        Array(b["looks"]).each { |u| Gear.id!(u, "#{what}.looks") }
        if (s = b["sockets"])
          raise ValidationError, "#{what}.sockets must be an object" unless s.is_a?(Hash)

          s.each do |type, n|
            Gear.id!(type, "#{what}.sockets type")
            c = Integer(n.to_s, exception: false)
            raise ValidationError, "#{what}.sockets.#{type}: a count 0-16" unless c&.between?(0, 16)
          end
        end
        check_capacity!(b["capacity"], "#{what}.capacity") if b["capacity"]
        if b["enhancement_capacity"]
          c = Integer(b["enhancement_capacity"].to_s, exception: false)
          raise ValidationError, "#{what}.enhancement_capacity: a whole number 0-64" unless c&.between?(0, 64)
        end
      end

      def self.check_item_req!(h, what)
        raise ValidationError, "#{what} must be an object" unless h.is_a?(Hash)

        bad = h.keys - ITEM_REQ_KEYS
        raise ValidationError, "#{what}: unknown fields #{bad.join(', ')} (fields: #{ITEM_REQ_KEYS.join(', ')})" unless bad.empty?

        %w[min_quality min_rarity].each { |k| Gear.id!(h[k], "#{what}.#{k}") if h[k] }
        %w[rarities categories tags].each { |k| Array(h[k]).each { |x| Gear.id!(x, "#{what}.#{k}") } }
        (h["min_rank"] || {}).each { |t, r| Gear.id!(t, "#{what}.min_rank") && Gear.id!(r, "#{what}.min_rank.#{t}") }
        (h["tracks"] || {}).each { |t, n| Gear.id!(t, "#{what}.tracks") && Gear.number(n, "#{what}.tracks.#{t}") }
      end

      # A track's "ascension" field.
      def self.check_conf!(a, defs)
        raise ValidationError, "ascension must be an object" unless a.is_a?(Hash)

        bad = a.keys - CONF_KEYS
        raise ValidationError, "ascension: unknown fields #{bad.join(', ')} (fields: #{CONF_KEYS.join(', ')})" unless bad.empty?

        check_capacity!(a["capacity"], "ascension.capacity") if a["capacity"]
        tiers = a["tiers"] || []
        raise ValidationError, "ascension.tiers must be a list" unless tiers.is_a?(Array)
        raise ValidationError, "ascension.tiers: at most 64" if tiers.size > 64

        tiers.each_with_index do |t, i|
          w = "ascension.tiers[#{i}]"
          raise ValidationError, "#{w} must be an object" unless t.is_a?(Hash)

          bad = t.keys - TIER_KEYS
          raise ValidationError, "#{w}: unknown fields #{bad.join(', ')} (fields: #{TIER_KEYS.join(', ')})" unless bad.empty?

          check_bonus!(t, w)
          Gear.check_inputs!(t["materials"], "#{w}.materials") if t["materials"]
          Advancement.check_money!(t["money"], "#{w}.money") if t["money"]
          Advancement.check_costs!(t["resources"], "#{w}.resources", defs) if t["resources"]
          check_item_req!(t["item"], "#{w}.item") if t["item"]
          Gear.id!(t["hook"], "#{w}.hook") if t["hook"]
          raise ValidationError, "#{w}.irreversible must be true or false" unless [nil, true, false].include?(t["irreversible"])

          Array(t["variants"]).each_with_index do |v, j|
            raise ValidationError, "#{w}.variants[#{j}] must be an object" unless v.is_a?(Hash)

            bad = v.keys - (BONUS_KEYS + %w[if])
            raise ValidationError, "#{w}.variants[#{j}]: unknown fields #{bad.join(', ')}" unless bad.empty?

            Advancement.check_filter!(v["if"] || {}, "#{w}.variants[#{j}].if")
            check_bonus!(v, "#{w}.variants[#{j}]")
          end
        end
        check_reversion!(a["reversion"]) if a["reversion"]
      end

      def self.check_reversion!(r)
        raise ValidationError, "ascension.reversion must be an object" unless r.is_a?(Hash)

        bad = r.keys - REVERSION_KEYS
        raise ValidationError, "ascension.reversion: unknown fields #{bad.join(', ')} (fields: #{REVERSION_KEYS.join(', ')})" unless bad.empty?

        %w[allowed full].each { |k| raise ValidationError, "ascension.reversion.#{k} must be true or false" unless [nil, true, false].include?(r[k]) }
        %w[materials money resources].each do |k|
          next unless r[k]

          raise ValidationError, "ascension.reversion.#{k} is 0-1 (the share given back)" unless Gear.number(r[k], "ascension.reversion.#{k}").between?(0, 1)
        end
        Advancement.check_money!(r["fee"], "ascension.reversion.fee") if r["fee"]
        if (k = r["keep"])
          raise ValidationError, "ascension.reversion.keep must be an object" unless k.is_a?(Hash)

          bad = k.keys - KEEP_KEYS
          raise ValidationError, "ascension.reversion.keep: unknown fields #{bad.join(', ')} (fields: #{KEEP_KEYS.join(', ')})" unless bad.empty?

          k.each { |x, v| raise ValidationError, "ascension.reversion.keep.#{x} must be true or false" unless [true, false].include?(v) }
        end
      end

      # A track that is an ascension track: its "ascension" field checked,
      # and its most level the number of ascension tiers when it has no
      # other (a track of tiers keeps its own).
      def self.check_track!(data, defs)
        return unless data["ascension"]

        check_conf!(data["ascension"], defs)
        n = Array(data["ascension"]["tiers"]).size
        data["max_level"] ||= n if n.positive? && !data["tiers"] && !data["schema"]
        raise ValidationError, "an ascension track can't be a crafting job (duration)" if data["duration"].to_f.positive?
      end

      def self.check_specialization!(data, defs)
        check_bonus!(data, "specialization")
        Advancement.check_filter!(data["eligible"], "eligible") if data["eligible"]
        check_item_req!(data["item"], "item") if data["item"]
        Gear.check_inputs!(data["materials"], "materials") if data["materials"]
        Advancement.check_money!(data["money"], "money") if data["money"]
        Advancement.check_costs!(data["resources"], "resources", defs) if data["resources"]
        Array(data["conflicts"]).each { |c| Gear.id!(c, "conflicts") }
        Array(data["services"]).each { |s| defs[:adv_service]&.key?(s) || raise(ValidationError, "services: unknown advancement_service #{s}") }
        Array(data["ranks"]).each_with_index do |r, i|
          raise ValidationError, "ranks[#{i}] must be an object" unless r.is_a?(Hash)

          bad = r.keys - SPEC_RANK_KEYS
          raise ValidationError, "ranks[#{i}]: unknown fields #{bad.join(', ')} (fields: #{SPEC_RANK_KEYS.join(', ')})" unless bad.empty?

          check_bonus!(r, "ranks[#{i}]")
          Gear.check_inputs!(r["materials"], "ranks[#{i}].materials") if r["materials"]
          Advancement.check_money!(r["money"], "ranks[#{i}].money") if r["money"]
          Advancement.check_costs!(r["resources"], "ranks[#{i}].resources", defs) if r["resources"]
        end
        Array(data["tracks"]).each do |t|
          raise ValidationError, "tracks: #{t} is not an ascension track" unless Gear.ascension_track?(defs[:enhancement][t])
        end
        %w[remove replace].each do |k|
          next unless (h = data[k])
          raise ValidationError, "#{k} must be an object" unless h.is_a?(Hash)

          bad = h.keys - %w[allowed fee refund]
          raise ValidationError, "#{k}: unknown fields #{bad.join(', ')} (allowed, fee, refund)" unless bad.empty?

          Advancement.check_money!(h["fee"], "#{k}.fee") if h["fee"]
          raise ValidationError, "#{k}.refund is 0-1" if h["refund"] && !Gear.number(h["refund"], "#{k}.refund").between?(0, 1)
        end
        data["max_rank"] ||= [Array(data["ranks"]).size, 1].max
      end

      # An item set's "ascension" field: bonuses for its ascended pieces.
      def self.check_set!(a, defs)
        raise ValidationError, "ascension must be an object" unless a.is_a?(Hash)

        bad = a.keys - SET_KEYS
        raise ValidationError, "ascension: unknown fields #{bad.join(', ')} (fields: #{SET_KEYS.join(', ')})" unless bad.empty?
        raise ValidationError, "ascension.track: #{a['track']} is not an ascension track" if a["track"] && !Gear.ascension_track?(defs[:enhancement]&.[](a["track"]))
        raise ValidationError, "ascension.mode: cumulative or replace" if a["mode"] && !%w[cumulative replace].include?(a["mode"])

        list = a["thresholds"]
        raise ValidationError, "ascension.thresholds must be a non-empty list" unless list.is_a?(Array) && !list.empty?

        keys = {}
        a["thresholds"] = list.each_with_index.map do |t, i|
          w = "ascension.thresholds[#{i}]"
          raise ValidationError, "#{w} must be an object" unless t.is_a?(Hash)

          bad = t.keys - SET_THRESHOLD_KEYS
          raise ValidationError, "#{w}: unknown fields #{bad.join(', ')} (fields: #{SET_THRESHOLD_KEYS.join(', ')})" unless bad.empty?
          raise ValidationError, "#{w} needs pieces, points, specialization or complete" unless t["pieces"] || t["points"] || t["specialization"] || t["complete"]

          %w[pieces min_tier points].each do |k|
            raise ValidationError, "#{w}.#{k} must be a whole number from 0" if t[k] && !(Integer(t[k].to_s, exception: false)&.>= 0)
          end
          raise ValidationError, "#{w}.specialization: unknown #{t['specialization']}" if t["specialization"] && !defs[:specialization]&.key?(t["specialization"].to_s)

          check_bonus!(t.slice("mods", "effects", "unlocks", "looks"), w)
          k = (t["key"] || "a#{i + 1}").to_s
          Gear.id!(k, "#{w}.key")
          raise ValidationError, "#{w}: key #{k} used twice" if keys[k]

          keys[k] = true
          t.merge("key" => k)
        end
      end

      # A prototype's (or an item's) "ascension" field.
      def self.check_item_field!(h, what)
        raise ValidationError, "#{what} must be an object" unless h.is_a?(Hash)

        bad = h.keys - ITEM_FIELD_KEYS
        raise ValidationError, "#{what}: unknown fields #{bad.join(', ')} (fields: #{ITEM_FIELD_KEYS.join(', ')})" unless bad.empty?

        %w[tracks exclude specializations].each { |k| Array(h[k]).each { |t| Gear.id!(t, "#{what}.#{k}") } }
        check_capacity!(h["capacity"], "#{what}.capacity") if h["capacity"]
        (h["tiers"] || {}).each do |n, b|
          c = Integer(n.to_s, exception: false)
          raise ValidationError, "#{what}.tiers: #{n} is not a tier number" unless c&.positive?
          raise ValidationError, "#{what}.tiers.#{n} must be an object" unless b.is_a?(Hash)

          bad = b.keys - BONUS_KEYS
          raise ValidationError, "#{what}.tiers.#{n}: unknown fields #{bad.join(', ')}" unless bad.empty?

          check_bonus!(b, "#{what}.tiers.#{n}")
        end
      end

      # References across kinds (reported, not dropped).
      def self.cross_check(defs)
        out = []
        defs[:enhancement]&.each_value do |t|
          next unless t["ascension"]

          Array(t["ascension"]["tiers"]).each_with_index do |tier, i|
            req = tier["item"] or next
            %w[min_quality].each { |k| out << "enhancement #{t.id}: ascension tier #{i + 1}: unknown quality_level #{req[k]}" if req[k] && !defs[:quality].key?(req[k]) }
            %w[min_rarity].each { |k| out << "enhancement #{t.id}: ascension tier #{i + 1}: unknown rarity_level #{req[k]}" if req[k] && !defs[:rarity].key?(req[k]) }
            (req["tracks"] || {}).each_key { |x| out << "enhancement #{t.id}: ascension tier #{i + 1}: unknown enhancement #{x}" unless defs[:enhancement].key?(x) }
            (req["min_rank"] || {}).each do |rt, r|
              rd = defs[:rank]&.[](rt)
              if rd.nil? then out << "enhancement #{t.id}: ascension tier #{i + 1}: unknown equipment_rank #{rt}"
              elsif rd["ranks"].none? { |x| x["id"] == r } then out << "enhancement #{t.id}: ascension tier #{i + 1}: #{rt} has no rank #{r}"
              end
            end
          end
        end
        defs[:adv_service]&.each_value do |s|
          Array(s["specializations"]).each { |x| out << "advancement_service #{s.id}: unknown specialization #{x}" unless defs[:specialization]&.key?(x) }
        end
        out
      end

      # -- tiers -----------------------------------------------------------------------------

      def ascension_on? = enabled? && policy("ascension") != false
      def ascension_track?(t) = Gear.ascension_track?(t)

      def ascension_tracks
        key = @defs.version
        return @asc_tracks[1] if @asc_tracks && @asc_tracks[0] == key

        @asc_tracks = [key, @defs.all(:enhancement).values.select { |t| Gear.ascension_track?(t) }.freeze]
        @asc_tracks[1]
      end

      def ascension_conf(t) = t["ascension"] || {}
      def tiered_track?(t) = !(t["tiers"] || (t["schema"] && @defs.adv_schema(t["schema"]))).nil?

      def self.roman(n)
        n = n.to_i
        return n.to_s unless n.between?(1, 3999)

        ROMAN.each_with_object(+"") { |(v, s), out| (out << s; n -= v) while n >= v } # rubocop:disable Style/Semicolon
      end

      def ascension_tier_name(i)
        format((policy("ascension_tier_name") || "Ascension %{roman}").to_s, n: i, roman: Ascension.roman(i))
      rescue ArgumentError, KeyError
        "Ascension #{Ascension.roman(i)}"
      end

      def unascended_name(t = nil) = (t && ascension_conf(t)["unascended"]) || policy("unascended_name") || "Unascended"

      # The ascension tiers of a track: [{"index", "name", "level", ...its
      # bonuses and costs}], tier n reached at "level". A track of
      # advancement tiers ascends a tier at a time through them; otherwise
      # each level is a tier.
      def ascension_tiers(t)
        @asc_tier_cache ||= {}
        key = [@defs.version, t.id]
        return @asc_tier_cache[key] if @asc_tier_cache.key?(key)

        @asc_tier_cache.clear if @asc_tier_cache.size > 1000
        conf = Array(ascension_conf(t)["tiers"])
        adv = tiered_track?(t) ? track_tiers(t) : nil
        count = adv ? adv.size : [track_max(t), conf.size].max
        list = (1..count).map do |i|
          own = conf[i - 1] || {}
          own.merge("index" => i, "name" => own["name"] || (adv && adv[i - 1]["name"] != "Tier #{i}" ? adv[i - 1]["name"] : nil) || ascension_tier_name(i),
                    "level" => adv ? adv[i - 1]["min"] : i)
        end
        @asc_tier_cache[key] = Gear.deep_freeze(list)
      end

      # The ascension tier an item at a level of a track has reached (0: none).
      def ascension_tier_at(t, level)
        return 0 unless level.to_i.positive?
        return [level.to_i, ascension_tiers(t).size].min unless tiered_track?(t)

        tier_for(t, level.to_i)&.[]("index") || 0
      end

      def ascension_tier(item, t) = ascension_tier_at(t, enhancement_level(item, t.id))
      def ascension_tier_def(t, i) = i.positive? ? ascension_tiers(t)[i - 1] : nil
      def ascension_tier_label(t, i) = i.positive? ? (ascension_tier_def(t, i)&.[]("name") || ascension_tier_name(i)) : unascended_name(t)

      # The ascension tier entered at a level (its costs apply then), or nil.
      def ascension_step(t, level)
        i = ascension_tier_at(t, level)
        return nil unless i.positive? && ascension_tier_at(t, level - 1) < i

        ascension_tier_def(t, i)
      end

      # {track id => {"tier", "name", "level", "max"}} for the ascension
      # tracks an item has reached a tier on.
      def item_ascension(item)
        enh = ItemData.get(item)["enh"] || {}
        enh.each_with_object({}) do |(tid, lvl), out|
          t = @defs.enhancement(tid)
          next unless t && Gear.ascension_track?(t)

          i = ascension_tier_at(t, lvl)
          next unless i.positive?

          out[tid] = { "tier" => i, "name" => ascension_tier_label(t, i), "level" => lvl, "max" => ascension_tiers(t).size, "track_name" => t.name }
        end
      end

      # The highest ascension tier an item has on any track (or on one).
      def ascension_level(item, track = nil)
        a = item_ascension(item)
        track ? a.dig(track.to_s, "tier").to_i : (a.values.map { |x| x["tier"] }.max || 0)
      end

      # The ascension track an item is on (it has a tier), else the first it can take.
      def ascension_track_for(item)
        on = item_ascension(item).keys.first
        return @defs.enhancement(on) if on

        ascension_tracks.find { |t| eligible?(item, t).first }
      end

      def ascendable?(item) = gear?(item) && ascension_tracks.any? { |t| eligible?(item, t).first }

      # -- what an item's ascension gives (the view builder) -----------------------------------

      # Whether the view builder needs to look at ascension for this item.
      def ascension_relevant?(g) = !ascension_tracks.empty? || g["spec"]

      # The eligibility of an ascension track for a view being built (the
      # same rules as Advancement#eligible?, read from the FilterView).
      def ascension_eligible_fv?(t, fv, d)
        return false if d["enhance"] == false

        adv = d["advancement"] || {}
        return false if adv["tracks"] && !Array(adv["tracks"]).include?(t.id)
        return false if Array(adv["exclude"]).include?(t.id)

        own = d["ascension"] || {}
        return false if own["tracks"] && !Array(own["tracks"]).include?(t.id)
        return false if Array(own["exclude"]).include?(t.id)
        return false if t["applies"] && (t["applies"] & fv.categories).empty?

        filter_match?(t["eligible"], fv)
      end

      # Everything ascension and specializations give an item, for the view
      # builder: {mods:, amods:, effects:, unlocks:, looks:, sockets:,
      # enh_capacity:, capacity:, tracks:, specs:} or nil (nothing at all).
      def ascension_parts(item, g, d, fv)
        tracks = {}
        capacity = nil
        reached = []
        enh = g["enh"] || {}
        own = d["ascension"] || {}
        base_from = nil # (the base capacity: the track climbed highest, else the first that suits it)
        ascension_tracks.each do |t|
          lvl = enh[t.id].to_i
          eligible = ascension_eligible_fv?(t, fv, d)
          next unless lvl.positive? || eligible

          tier = ascension_tier_at(t, lvl)
          tracks[t.id] = { "tier" => tier, "name" => ascension_tier_label(t, tier), "max" => ascension_tiers(t).size, "track_name" => t.name, "level" => lvl }
          base = ascension_conf(t)["capacity"]
          base_from = [t, tier] if base && (base_from.nil? || tier > base_from[1])
          (1..tier).each { |i| reached << [t, ascension_tier_def(t, i)] }
        end
        capacity = ascension_conf(base_from[0])["capacity"].dup if base_from
        specs = g["spec"] || {}
        return nil if tracks.empty? && specs.empty?

        capacity = (capacity || {}).merge(own["capacity"] || {}) if capacity || own["capacity"]
        out = { mods: [], amods: [], effects: [], unlocks: [], looks: [], sockets: Hash.new(0), enh_capacity: 0, tracks: tracks, specs: {},
                dormant: Hash.new { |h, k| h[k] = [] } }
        bonus = lambda do |b, label, vars, ctx|
          Array(b["mods"]).each { |m| out[:mods] << m.merge("label" => label, "asc" => true) }
          Array(b["attributes"]).each do |a|
            next if a["if"] && !filter_match?(a["if"], fv)

            amod = ascension_amod(a, vars, ctx)
            out[:amods] << amod if amod
          end
          Array(b["effects"]).each { |e| out[:effects] << e.merge("asc" => label) }
          out[:unlocks].concat(Array(b["unlocks"]))
          out[:looks].concat(Array(b["looks"]))
          (b["sockets"] || {}).each { |type, n| out[:sockets][type] += n.to_i }
          out[:enh_capacity] += b["enhancement_capacity"].to_i
          (b["capacity"] || {}).each { |k, n| (capacity ||= {})[k] = capacity[k].to_i + n.to_i }
        end
        reached.each do |t, tier|
          vars = { "level" => tier["index"], "tier" => tier["index"], "current" => tier["index"], "tier_level" => 1, "rank" => 0,
                   "quality" => fv.quality_rank, "rarity" => fv.rarity ? (fv.rarity["rank"] || 0) : 0, "points" => 0 }
          ctx = { item: item, track: t.id }
          bonus.(tier, tier["name"], vars, ctx)
          Array(tier["variants"]).each { |v| bonus.(v, tier["name"], vars, ctx) if filter_match?(v["if"], fv) }
          if (pb = (own["tiers"] || {})[tier["index"].to_s])
            bonus.(pb, tier["name"], vars, ctx)
          end
        end
        top = tracks.values.map { |x| x["tier"] }.max || 0
        used_spec = 0
        spec_cap = capacity&.[]("specialized")
        specs.each do |sid, rank|
          s = @defs.specialization(sid)
          info = { "rank" => rank.to_i, "name" => s ? s.name : sid, "active" => false }
          out[:specs][sid] = info
          unless s
            info["why"] = "unknown"
            info["incompatible"] = true
            out[:dormant]["specialized"] << sid
            next
          end
          # (checked again on every view: the item may have been transformed,
          # its prototype or category changed, or the definitions)
          unless specialization_suits_fv?(s, fv, d, tracks)
            info["why"] = "no longer suits it"
            info["incompatible"] = true
            out[:dormant]["specialized"] << s.name
            next
          end
          need = s["min_tier"] || 1
          have = s["tracks"] ? s["tracks"].map { |x| tracks.dig(x, "tier").to_i }.max.to_i : top
          if have < need
            info["why"] = "needs #{ascension_tier_name(need)}"
            out[:dormant]["specialized"] << s.name
            next
          end
          uses = (s["uses"] || 1).to_i
          if spec_cap && used_spec + uses > spec_cap
            info["why"] = "over capacity"
            out[:dormant]["specialized"] << s.name
            next
          end
          used_spec += uses
          info["active"] = true
          r = [rank.to_i, s["max_rank"] || 1].min
          (1..r).each do |k|
            vars = { "level" => k, "rank" => k, "tier" => have, "current" => k, "tier_level" => k,
                     "quality" => fv.quality_rank, "rarity" => fv.rarity ? (fv.rarity["rank"] || 0) : 0, "points" => 0 }
            ctx = { item: item, specialization: sid }
            per = { "mods" => s["mods"], "attributes" => s["attributes"] }
            per = {} if k > 1 && s["ranks"]&.[](k - 1)&.key?("mods") # (a rank's own bonuses replace the base ones)
            bonus.(per, s.name, vars, ctx)
            bonus.(s["ranks"][k - 1].slice(*BONUS_KEYS), s.name, vars, ctx) if s["ranks"]&.[](k - 1)
          end
          bonus.(s.data.slice("effects", "unlocks", "looks"), s.name, {}, {})
        end
        out[:capacity] = capacity
        out[:used_specialized] = used_spec
        out[:unlocks].uniq!
        out[:looks].uniq!
        out
      end

      # A specialization's own rules against a view being built: categories,
      # its filter, the item's allowed list, the tracks it builds on.
      def specialization_suits_fv?(s, fv, d, tracks)
        own = d["ascension"] || {}
        return false if own["specializations"] && !Array(own["specializations"]).include?(s.id)
        return false if s["applies"] && (s["applies"] & fv.categories).empty?
        return false unless filter_match?(s["eligible"], fv)
        return false if s["tracks"] && (s["tracks"] & tracks.keys).empty?

        true
      end

      def ascension_amod(a, vars, ctx)
        op = (a["op"] || "percent").to_s
        return { path: a["path"], op: op, from: a["from"], factor: (a["factor"] || 1).to_f, create: a["create"] == true } if op == "derive"

        val = formula(a["value"], vars, ctx)
        raise ValidationError, "gave #{val}" unless val.finite?

        { path: a["path"], op: op, value: val, create: a["create"] == true }
      rescue ValidationError => e
        warn_formula("ascension #{a['path']}", e.message)
        nil
      end

      # -- requirements and costs ----------------------------------------------------------------

      # What an ascension tier's "item" requirements leave unmet ([] when all are met).
      def item_requirement_problems(item, req)
        return [] unless req

        v = view(item)
        out = []
        if (q = req["min_quality"] && @defs.quality(req["min_quality"])) && v.quality_rank < (q["rank"] || 0)
          out << "#{item.name} must be of #{q.name} quality or better."
        end
        if (r = req["min_rarity"] && @defs.rarity(req["min_rarity"])) && (v.rarity ? v.rarity["rank"].to_i : 0) < r["rank"].to_i
          out << "#{item.name} must be #{r.name} or rarer."
        end
        out << "#{item.name} must be #{Array(req['rarities']).join(' or ')}." if req["rarities"] && !Array(req["rarities"]).include?(v.rarity&.id)
        out << "#{item.name} must be #{Array(req['categories']).join(' or ')}." if req["categories"] && (Array(req["categories"]) & v.categories).empty?
        out << "#{item.name} must be #{Array(req['tags']).join(' or ')}." if req["tags"] && (Array(req["tags"]) & v.tags).empty?
        (req["tracks"] || {}).each do |tid, n|
          have = enhancement_level(item, tid)
          out << "#{item.name} needs #{@defs.enhancement(tid)&.name || tid} #{n.to_i} first (it has #{have})." if have < n.to_i
        end
        (req["min_rank"] || {}).each do |rt, rid|
          t = @defs.rank(rt)
          unless t && ranks_on?
            out << "#{item.name} needs a #{rt} rank, and this game keeps none."
            next
          end
          want = t["ranks"].index { |x| x["id"] == rid.to_s } || 0
          got = rank_for(t, item_rank_score(t, item, v))
          have = got ? t["ranks"].index(got) : -1
          out << "#{item.name} must rank #{rank_name(t, rid)} or better (it is #{got ? rank_name(t, got['id']) : 'unranked'})." if have < want
        end
        out
      end

      # The ascension part of an advancement quote: the tier entered at
      # the level, and its own materials, money and resources.
      def ascension_quote_extra(t, lvl, vars, ctx)
        step = ascension_step(t, lvl) or return nil
        mats = Array(step["materials"]).map { |i| i.merge("qty" => [(i["qty"] || 1), 1].max.ceil) }
        money = (step["money"] || {}).transform_values { |f| formula(f, vars, ctx).ceil }
        res = (step["resources"] || {}).transform_values { |f| formula(f, vars, ctx).to_f }
        { "tier" => step["index"], "name" => step["name"], "materials" => mats, "money" => money, "resources" => res }
      end

      # What stops an ascension, beyond the advancement's own checks.
      def ascension_problems(actor, item, t, q)
        out = []
        out << "Ascension is not possible in this game." unless policy("ascension") != false
        own = (view(item).gear_data["ascension"] || {})
        out << "#{item.name} can't take #{t.name}." if (own["tracks"] && !Array(own["tracks"]).include?(t.id)) || Array(own["exclude"]).include?(t.id)
        step = ascension_step(t, q["level"]) or return out
        if step["requires"] && actor
          met, w = Conditions.check(@engine, actor, step["requires"])
          out << "You need #{w}." unless met
        end
        out.concat(item_requirement_problems(item, step["item"]))
        out
      end

      # Another track started on an item with an enchantment capacity.
      def enchantment_problems(item, t, q)
        return [] if Gear.ascension_track?(t) || q["current"].positive?

        a = view(item).ascension or return []
        cap = a["capacity"]&.[]("enchantments") or return []
        used = a["used"]["enchantments"].to_i
        used >= cap ? ["#{item.name} can hold no more enchantments (#{used}/#{cap}); ascend it to make room."] : []
      end

      # -- ascending ---------------------------------------------------------------------------

      # Ascends an item one tier (Advancement#advance on its ascension
      # track). `op` makes a repeated request change nothing: the result of
      # the first is returned (with "duplicate" => true). Advancement#advance
      # checks it too: every operation's id is in the journal (Operations).
      def ascend(actor, item, track_id = nil, service: nil, seed: nil, by: nil, op: nil)
        if op && (prev = operation_result(op, item))
          return prev.merge("duplicate" => true)
        end

        t = track_id ? track!(track_id) : ascension_track_for(item)
        raise ValidationError, "#{item.name} can't ascend." unless t
        raise ValidationError, "#{t.name} is not an ascension." unless Gear.ascension_track?(t)

        advance(actor, item, t.id, service: service, seed: seed, by: by, op: op)
      end

      def operations = (@operations ||= Operations.new(self))

      # The result an operation id was carried out with, or nil: the
      # journal (never forgets an id), else the item's own list (records
      # from before the journal).
      def operation_result(op, item = nil)
        return nil unless op

        operations.load!
        return operations.result(op) if operations.seen?(op)

        item ? Array((ItemData.get(item)["asc"] || {})["ops"]).find { |o, _| o == op.to_s }&.last : nil
      end

      def ascension_op(item, op) = operation_result(op, item)

      # Records an operation inside its unit: in the journal, and with the
      # item (when it is still there) for its history.
      def note_operation!(item, op, result)
        return unless op

        operations.load!
        operations.note!(op, result)
        return unless item&.world && !set_aside?(item)

        guard_item(item)
        ItemData.change(item) { |g| note_ascension_op(g, op, result) }
      end

      # (the item's own list: its last MAX_OPS operations, for display)
      def note_ascension_op(g, op, result)
        return unless op

        a = (g["asc"] ||= {})
        list = (a["ops"] ||= [])
        return if list.any? { |o, _| o == op.to_s }

        list << [op.to_s, result.slice("outcome", "level", "track", "tier", "specialization", "rank", "to", "kind")]
        list.shift while list.size > MAX_OPS
      end

      # One unit of a stack is worked on alone (ascension state never
      # stacks); an item that already has ascension state and more than one
      # unit (saved so by an older version) is refused rather than split,
      # since a split would copy what was paid for once.
      def one_unit(item)
        return item if ItemData.qty(item) <= 1

        refuse_ascended_stack!(item)
        split_for_advance(item)
      end

      def refuse_ascended_stack!(item)
        g = ItemData.get(item)
        return unless ItemData.qty(item) > 1 && (g["spec"] || g["asc"])

        raise ValidationError, "#{item.name} is a stack with ascension on it; it can't be worked on."
      end

      # What an ascension level cost, kept with the item for reversion:
      # the goods actually used (prototype and count), money and resources.
      def note_ascension_paid(g, t, lvl, q, taken)
        a = (g["asc"] ||= {})
        paid = ((a["paid"] ||= {})[t.id] ||= {})
        paid.delete_if { |l, _| l.to_i >= lvl } # (anything recorded for these levels before is gone)
        paid[lvl.to_s] = { "m" => taken, "$" => q["money"], "r" => q["resources"], "id" => SecureRandom.hex(6) }.reject { |_, v| v.respond_to?(:empty?) && v.empty? }
      end

      def ascension_events(actor, item, t, q, result, svc, provider)
        tier = ascension_tier_at(t, result["level"])
        before = ascension_tier_at(t, q["current"])
        return unless tier > before

        d = ascension_tier_def(t, tier)
        actor.send_text("{bmagenta}#{item.name} ascends: #{d['name']}.{x}")
        events.publish(:ascension_completed, actor: actor, item: item, track: t.id, tier: tier, name: d["name"], level: result["level"],
                                             service: svc&.id, provider: provider_id(provider), quote: q)
        call_ascension_hook(d["hook"], :ascended, actor: actor, item: item, track: t.id, tier: tier)
      end

      def call_ascension_hook(name, kind, **data)
        return unless name

        hook = (@defs.hooks[:ascension] || {})[name.to_s] or return Log.warn("ascension: no hook #{name}")
        guarded("ascension hook #{name}") { hook.call(kind, data, api) }
      end

      # -- capacity ------------------------------------------------------------------------------

      # {"capacity" => {kind => limit}, "used" => {kind => n}} for an item
      # (limits only for the kinds its ascension defines).
      def ascension_capacity(item)
        a = view(item).ascension or return { "capacity" => {}, "used" => {} }
        { "capacity" => a["capacity"] || {}, "used" => a["used"] || {} }
      end

      # Raised when attaching would go over the item's ascension capacity.
      def attach_capacity_problem(host, attachment)
        a = view(host).ascension or return nil
        cap = a["capacity"] || {}
        if (n = cap["sockets"]) && a["used"]["sockets"].to_i >= n
          return "#{host.name} can hold no more attachments (#{a['used']['sockets']}/#{n}); ascend it to make room."
        end
        if (n = cap["attributes"])
          keys = Array(view(attachment).attachment&.[]("mods")).map { |m| mod_key(m) }
          fresh = keys.uniq - Array(a["attribute_keys"])
          if !fresh.empty? && a["used"]["attributes"].to_i + fresh.size > n
            return "#{host.name} can hold no more attributes (#{a['used']['attributes']}/#{n}); ascend it to make room."
          end
        end
        nil
      end

      def mod_key(m) = m["stat"] || "#{m['resource']} #{m['target'] || 'max'}"

      # -- specializations -----------------------------------------------------------------------

      def specialization!(id)
        @defs.specialization(id.to_s) || @defs.find(:specialization, id.to_s) or raise ValidationError, "There is no specialization #{id}."
      end

      def item_specializations(item) = (ItemData.get(item)["spec"] || {}).dup

      # [ok, reason]: whether a specialization suits an item at all (its
      # kind, tags, properties and ascension; not costs or capacity).
      def specialization_compatible?(item, s)
        v = view(item)
        own = v.gear_data["ascension"] || {}
        return [false, "#{item.name} can't take #{s.name}."] if own["specializations"] && !Array(own["specializations"]).include?(s.id)
        return [false, "#{s.name} works on #{s['applies'].join(', ')}, not #{item.name}."] if s["applies"] && (s["applies"] & v.categories).empty?
        return [false, "#{s.name} doesn't suit #{item.name}."] unless filter_match?(s["eligible"], v)

        probs = item_requirement_problems(item, s["item"])
        return [false, probs.first] unless probs.empty?

        a = v.ascension || {}
        tracks = a["tracks"] || {}
        tier = s["tracks"] ? s["tracks"].map { |x| tracks.dig(x, "tier").to_i }.max.to_i : (tracks.values.map { |x| x["tier"] }.max || 0)
        need = s["min_tier"] || 1
        return [false, "#{item.name} must reach #{ascension_tier_name(need)} first."] if tier < need

        [true, nil]
      end

      def specializations_for(item) = @defs.all(:specialization).values.select { |s| specialization_compatible?(item, s).first }

      # The services here that offer a specialization: [[service, provider]].
      def specialization_services(actor, s)
        ids = Array(s["services"]).dup
        @defs.all(:adv_service).each_value { |x| ids << x.id if Array(x["specializations"]).include?(s.id) }
        ids.uniq!
        return [] if ids.empty?

        out = []
        room = actor.room
        ids.each do |sid|
          svc = @defs.adv_service(sid) or next
          if room
            room.contents.each { |e| out << [svc, e] if e.is_a?(Mobile) && e.proto_id && Array(svc["npcs"]).include?(e.proto_id) }
            (room.contents.grep(Item) + actor.items).each do |i|
              st = gear?(i) && view(i).station
              out << [svc, i] if st && Array(svc["stations"]).include?(st["type"])
            end
          end
          out << [svc, actor] if svc["performer"] && Conditions.met?(@engine, actor, svc["performer"])
        end
        out
      end

      def find_specialization_service(actor, s, name = nil)
        list = specialization_services(actor, s)
        return list.first if name.nil? || name.to_s.strip.empty?

        w = name.to_s.downcase.strip
        list.find { |x, p| x.id == w || x.name.downcase.start_with?(w) || (p.respond_to?(:matches?) && p.matches?(w)) }
      end

      # The specializations a new one would push out: those of its group or
      # in conflict, and (when over the "specialized" capacity) the one named.
      def specialization_quote(actor, item, s, replace: nil, service: nil, provider: nil)
        have = item_specializations(item)
        cur = have[s.id].to_i
        rank = cur + 1
        a = view(item).ascension || {}
        cap = (a["capacity"] || {})["specialized"]
        out_list = have.keys.select do |x|
          next false if x == s.id

          o = @defs.specialization(x)
          (s["group"] && o && o["group"] == s["group"]) || Array(s["conflicts"]).include?(x) || (o && Array(o["conflicts"]).include?(s.id))
        end
        if cur.zero? && cap
          used = have.sum { |x, _| out_list.include?(x) ? 0 : (@defs.specialization(x)&.[]("uses") || 1).to_i }
          if used + (s["uses"] || 1).to_i > cap
            out_list |= [replace.to_s] if replace # (never guessed: what goes is named)
          end
        end
        vars = { "rank" => rank, "level" => rank, "current" => cur, "tier" => ascension_level(item), "tier_level" => rank,
                 "quality" => view(item).quality_rank, "rarity" => 0, "points" => 0 }
        ctx = { item: item, actor: actor, specialization: s.id }
        rdef = Array(s["ranks"])[rank - 1] || {}
        mats = Array(rdef["materials"] || s["materials"]).map { |i| i.merge("qty" => [(i["qty"] || 1), 1].max.ceil) } +
               Array(service&.[]("materials")).map { |i| i.merge("qty" => [(i["qty"] || 1), 1].max.ceil) }
        money = Hash.new(0)
        (rdef["money"] || s["money"] || {}).each { |c, f| money[c] += formula(f, vars, ctx).ceil }
        (service&.[]("fee") || {}).each { |c, f| money[c] += formula(f, vars, ctx).ceil } unless actor && provider.equal?(actor)
        unless out_list.empty?
          (s.dig("replace", "fee") || {}).each { |c, f| money[c] += formula(f, vars, ctx).ceil }
        end
        res = (rdef["resources"] || s["resources"] || {}).to_h { |r, f| [r, formula(f, vars, ctx).to_f.round(4)] }.reject { |_, n| n <= 0 }
        refund = refund_plan(actor, out_list.map { |x| [spec_paid(item, x), share_of((@defs.specialization(x)&.dig("replace", "refund") || 0).to_f)] })
        { "specialization" => s.id, "rank" => rank, "current" => cur, "max" => s["max_rank"] || 1, "replaces" => out_list,
          "materials" => mats, "money" => money.reject { |_, n| n <= 0 }, "resources" => res, "requires" => rdef["requires"] || s["requires"],
          "service" => service&.id, "provider" => provider_id(provider), "refund" => refund }
      end

      # [problems, quote, plan]
      def specialize_check(actor, item, s, replace: nil, service: nil, provider: nil)
        problems = []
        problems << "Ascension is not possible in this game." unless policy("ascension") != false
        problems << "You aren't carrying #{item.name}." unless carrier_of(item).equal?(actor)
        problems << "#{item.name} is being used for crafting." if ItemData.reserved(item)
        problems << "#{item.name} is already spoken for." if set_aside?(item)
        ok, why = specialization_compatible?(item, s)
        problems << why unless ok
        q = specialization_quote(actor, item, s, replace: replace, service: service, provider: provider)
        problems << "#{item.name}'s #{s.name} is already at its most (#{q['current']})." if q["current"] >= q["max"]
        if replace && !item_specializations(item).key?(replace.to_s)
          problems << "#{item.name} has no #{@defs.specialization(replace.to_s)&.name || replace}."
        end
        a = view(item).ascension || {}
        cap = (a["capacity"] || {})["specialized"]
        if q["current"].zero? && cap
          have = item_specializations(item)
          used = have.sum { |x, _| q["replaces"].include?(x) ? 0 : (@defs.specialization(x)&.[]("uses") || 1).to_i }
          if used + (s["uses"] || 1).to_i > cap
            names = have.keys.map { |x| @defs.specialization(x)&.name || x }
            problems << "#{item.name} can hold no more specializations (#{used}/#{cap})#{names.empty? ? '' : "; name one to replace: #{names.join(', ')}"}."
          end
        end
        if !q["replaces"].empty? && s.dig("replace", "allowed") == false
          problems << "#{s.name} can't replace another specialization; remove it first."
        end
        if q["requires"]
          met, w = Conditions.check(@engine, actor, q["requires"])
          problems << "You need #{w}." unless met
        end
        if specialization_service_needed?(s) && service.nil?
          names = Array(s["services"]).map { |x| @defs.adv_service(x)&.name || x }
          problems << "#{s.name} needs someone who offers #{names.empty? ? 'it' : names.join(' or ')}."
        end
        q["resources"].each do |res, n|
          have = resource_available(actor, item, res)
          r = @defs.adv_resource(res)
          problems << "You need #{fmt_res(n)} #{r ? r.name : res} (you have #{fmt_res(have)})." if have + 1e-9 < n
        end
        r = Def.new(:recipe, "spec_#{s.id}", { "name" => s.name, "inputs" => q["materials"], "money" => q["money"], "outputs" => [] }, "ascension")
        pl = plan(actor, r, inventory: actor.items.reject { |i| i.equal?(item) })
        problems.concat(pl.problems)
        [problems.uniq, q, pl]
      end

      def specialization_service_needed?(s) = s["service_required"] == true || (!Array(s["services"]).empty? && s["service_required"] != false)

      # Applies (or improves) a specialization: one economy unit. A stack
      # gives up one unit for it (the rest stays as it was).
      def specialize(actor, item, spec_id, replace: nil, service: nil, by: nil, op: nil)
        if op && (prev = operation_result(op, item))
          return prev.merge("duplicate" => true)
        end

        s = specialization!(spec_id)
        refuse_ascended_stack!(item)
        svc, provider = specialization_service_pair(actor, s, service)
        problems, = specialize_check(actor, item, s, replace: replace, service: svc, provider: provider)
        raise ValidationError, problems.first unless problems.empty?

        eco = @engine.economy
        result = nil
        removed = []
        eco.atomic do
          item = one_unit(item)
          prune_specializations!(actor, item)
          problems, q, pl = specialize_check(actor, item, s, replace: replace, service: svc, provider: provider)
          raise ValidationError, problems.first unless problems.empty?

          guard_item(item)
          taken = pl.takes.flat_map { |_, chosen| chosen.map { |i, n, _| [i.proto_id, n] } }.group_by(&:first).map { |p, l| [p, l.sum(&:last)] }
          pl.takes.each { |_, chosen| chosen.each { |i, n, _| eco.set_aside(i, n) } }
          spend_resources(actor, item, q["resources"], reason: "specialization #{s.id} #{q['rank']}")
          payee = fee_payee(provider, actor)
          q["money"].each { |cur, n| eco.charge(actor, cur, n, to: payee, sink: "specialization", by: actor, meta: { "item" => item.proto_id, "specialization" => s.id }) }
          change_item(item, history: ["specialized", "#{s.id} #{q['rank']} by #{actor.name}#{" at #{svc.id}" if svc}"]) do |g|
            q["replaces"].each do |old|
              next unless (g["spec"] || {}).key?(old)

              g["spec"].delete(old)
              ((g["asc"] || {})["sp"] || {}).delete(old)
              removed << old
            end
            (g["spec"] ||= {})[s.id] = q["rank"]
            a = (g["asc"] ||= {})
            ((a["sp"] ||= {})[s.id] ||= []) << { "rank" => q["rank"], "m" => taken, "$" => q["money"], "r" => q["resources"], "id" => SecureRandom.hex(6) }
            result = { "outcome" => "success", "specialization" => s.id, "rank" => q["rank"], "item" => item.id, "replaced" => removed.dup, "kind" => "specialize" }
          end
          refund_execute(actor, item, q["refund"]) # (what the quote said: worked out before anything changed)
          note_operation!(item, op, result)
          eco.after_commit do
            actor.send_text("{bmagenta}#{item.name}: #{s.name}#{q['rank'] > 1 ? " #{Ascension.roman(q['rank'])}" : ''}.{x}")
            removed.each do |old|
              events.publish(:specialization_removed, actor: actor, item: item, specialization: old, reason: "replaced", by: s.id)
              call_ascension_hook(@defs.specialization(old)&.[]("hook"), :removed, actor: actor, item: item, specialization: old)
            end
            events.publish(:specialization_applied, actor: actor, item: item, specialization: s.id, rank: q["rank"], replaced: removed,
                                                    service: svc&.id, provider: provider_id(provider))
            call_ascension_hook(s["hook"], :applied, actor: actor, item: item, specialization: s.id, rank: q["rank"])
            Log.audit("GEAR specialize #{item.id} #{s.id} #{q['rank']} by #{by}") if by
          end
        end
        @stats[:specialized] += 1
        result
      end

      def specialization_service_pair(actor, s, service)
        return service if service.is_a?(Array)

        service = service.id if service.is_a?(Def)
        if service
          pair = find_specialization_service(actor, s, service) or raise ValidationError, "Nobody here offers #{service} for #{s.name}."
          return pair
        end
        specialization_service_needed?(s) ? (find_specialization_service(actor, s) || [nil, nil]) : [nil, nil]
      end

      def spec_paid(item, sid) = Array(((ItemData.get(item)["asc"] || {})["sp"] || {})[sid])

      # What removing a specialization costs and gives back (the refund is
      # the plan reverting carries out: refund_plan).
      def specialization_removal_quote(actor, item, s)
        have = item_specializations(item)
        rank = have[s.id].to_i
        vars = { "rank" => rank, "level" => rank, "current" => rank, "tier" => ascension_level(item), "tier_level" => rank,
                 "quality" => 0, "rarity" => 0, "points" => 0 }
        fee = (s.dig("remove", "fee") || {}).to_h { |c, f| [c, formula(f, vars, { item: item, actor: actor, specialization: s.id }).ceil] }.reject { |_, n| n <= 0 }
        share = (s.dig("remove", "refund") || 0).to_f
        { "specialization" => s.id, "rank" => rank, "fee" => fee, "share" => share,
          "refund" => refund_plan(actor, [[spec_paid(item, s.id), share_of(share)]]) }
      end

      def unspecialize(actor, item, spec_id = nil, by: nil, op: nil)
        if op && (prev = operation_result(op, item))
          return prev.merge("duplicate" => true)
        end

        refuse_ascended_stack!(item)
        have = item_specializations(item)
        raise ValidationError, "#{item.name} has no specialization." if have.empty?

        sid = spec_id ? specialization!(spec_id).id : (have.size == 1 ? have.keys.first : nil)
        raise ValidationError, "Name the specialization to remove: #{have.keys.map { |x| @defs.specialization(x)&.name || x }.join(', ')}." unless sid
        raise ValidationError, "#{item.name} has no #{@defs.specialization(sid)&.name || sid}." unless have.key?(sid)
        raise ValidationError, "You aren't carrying #{item.name}." unless carrier_of(item).equal?(actor)
        raise ValidationError, "#{item.name} is being used for crafting." if ItemData.reserved(item)

        s = @defs.specialization(sid)
        raise ValidationError, "#{s.name} can't be removed." if s && s.dig("remove", "allowed") == false

        eco = @engine.economy
        result = nil
        eco.atomic do
          raise ValidationError, "#{item.name} is already spoken for." if set_aside?(item)

          item = one_unit(item)
          q = s ? specialization_removal_quote(actor, item, s) : { "fee" => {}, "share" => 0.0, "refund" => refund_plan(actor, []) }
          guard_item(item)
          q["fee"].each { |cur, n| eco.charge(actor, cur, n, sink: "specialization", by: actor, meta: { "item" => item.proto_id, "specialization" => sid }) }
          change_item(item, history: ["specialization removed", "#{sid} by #{by || actor.name}"]) do |g|
            g["spec"].delete(sid)
            ((g["asc"] || {})["sp"] || {}).delete(sid)
            result = { "outcome" => "removed", "specialization" => sid, "item" => item.id, "kind" => "unspecialize" }
          end
          refund_execute(actor, item, q["refund"])
          note_operation!(item, op, result)
          eco.after_commit do
            actor.send_text("{bmagenta}#{item.name} loses #{s ? s.name : sid}.{x}")
            events.publish(:specialization_removed, actor: actor, item: item, specialization: sid, reason: "removed", by: nil)
            call_ascension_hook(s&.[]("hook"), :removed, actor: actor, item: item, specialization: sid)
            Log.audit("GEAR unspecialize #{item.id} #{sid} by #{by}") if by
          end
        end
        result
      end

      # -- incompatible specializations ------------------------------------------------------------

      # A specialization no longer suits its item (the item was transformed,
      # its prototype or category changed, or the definitions did): the view
      # leaves it dormant; with the policy "remove" (the gear policy's
      # incompatible_specializations, or the specialization's own
      # "incompatible") it comes off when the item is next equipped,
      # transformed or worked on, refunded by its remove policy.
      def incompatible_specializations(item)
        a = gear?(item) ? view(item).ascension : nil
        return [] unless a

        (a["specs"] || {}).select { |_, i| i["incompatible"] }.keys
      end

      def incompatible_policy(sid)
        s = @defs.specialization(sid)
        (s && s["incompatible"]) || policy("incompatible_specializations") || "dormant"
      end

      def prune_specializations!(actor, item, reason: "incompatible")
        gone = incompatible_specializations(item).select { |sid| incompatible_policy(sid) == "remove" }
        return [] if gone.empty? || ItemData.qty(item) > 1

        eco = @engine.economy
        eco.atomic do
          plan = refund_plan(actor, gone.map { |sid| [spec_paid(item, sid), share_of((@defs.specialization(sid)&.dig("remove", "refund") || 0).to_f)] })
          guard_item(item)
          change_item(item, history: ["specialization removed", "#{gone.join(',')} (#{reason})"]) do |g|
            gone.each do |sid|
              g["spec"]&.delete(sid)
              ((g["asc"] || {})["sp"] || {}).delete(sid)
            end
          end
          refund_execute(actor, item, plan) if actor
          eco.after_commit do
            gone.each { |sid| events.publish(:specialization_removed, actor: actor, item: item, specialization: sid, reason: reason, by: nil) }
            actor&.send_text("{yellow}#{item.name} loses #{gone.map { |x| @defs.specialization(x)&.name || x }.join(', ')}: it no longer suits it.{x}")
          end
        end
        gone
      end

      # -- refunds -------------------------------------------------------------------------------

      def share_of(materials, money = materials, resources = materials) = { "materials" => materials.to_f, "money" => money.to_f, "resources" => resources.to_f }

      # A refund: [[recorded payments, shares], ...] added up, then rounded
      # down once per material and currency (resources to 4 places), so a
      # preview and the refund it promises are the same numbers. Materials
      # whose prototype is gone, and resources the actor has no room for,
      # are listed as lost. {"materials", "money", "resources", "lost",
      # "attachments" (returned whole, filled by the caller), "op"}.
      def refund_plan(actor, parts, attachments: [])
        mats = Hash.new(0.0)
        money = Hash.new(0.0)
        res = Hash.new(0.0)
        ids = []
        parts.each do |entries, sh|
          Array(entries).each do |e|
            ids << e["id"].to_s
            Array(e["m"]).each { |p, n| mats[p] += n.to_f * sh["materials"] }
            (e["$"] || {}).each { |c, n| money[c] += n.to_f * sh["money"] }
            (e["r"] || {}).each { |r, n| res[r] += n.to_f * sh["resources"] }
          end
        end
        materials = mats.filter_map { |p, x| (k = (x + 1e-9).floor).positive? ? [p, k] : nil }.sort
        lost_m = materials.reject { |p, _| world&.prototype(p) }
        materials -= lost_m
        given = {}
        lost_r = {}
        res.sort.each do |r, x|
          n = x.round(4)
          next unless n.positive?

          d = @defs.adv_resource(r)
          cap = actor && resource_capacity(actor, r)
          room = cap && (d.nil? || d["overflow"] != "convert") ? [cap - resource_balance(actor, r), 0].max.round(4) : n
          g = [n, room].min
          given[r] = g if g.positive?
          lost_r[r] = (n - g).round(4) if n - g > 1e-9
        end
        { "materials" => materials, "money" => money.transform_values { |x| (x + 1e-9).floor }.reject { |_, n| n <= 0 }.sort.to_h,
          "resources" => given, "lost" => { "materials" => lost_m, "resources" => lost_r }.reject { |_, v| v.empty? },
          "attachments" => attachments, "op" => Digest::SHA256.hexdigest(ids.sort.join(","))[0, 24] }
      end

      # Carries out a refund plan inside the open unit. Money is issued
      # under one ledger operation per plan and currency, derived from the
      # payments it refunds: the ledger refuses it a second time.
      def refund_execute(actor, item, plan)
        return unless actor && plan

        eco = @engine.economy
        plan["money"].each do |cur, n|
          eco.issue(to: actor, cur: cur, amount: n, source: "ascension_refund", op: "ascref:#{plan['op']}:#{cur}", force: true,
                    meta: { "item" => item&.proto_id })
        end
        plan["materials"].each { |proto, n| give_goods(actor, proto, n) }
        plan["resources"].each { |res, n| deposit_resource(actor, res, n, source: "refund") }
      end

      # New goods into an actor's hands: made inside the unit (gone if it
      # fails), joined to a stack only once it has succeeded (so a failed
      # unit can never leave them merged into goods that were already there).
      def give_goods(actor, proto_id, n)
        proto = world.prototype(proto_id) or return
        eco = @engine.economy
        stack = proto["gear"].is_a?(Hash) && proto["gear"]["stackable"] == true
        (stack ? 1 : n).times do
          item = world.spawn(proto_id, into: actor, spawned_by: "ascension refund") do |fresh|
            fresh.instance_variable_set(:@merge_later, true) if stack && eco.in_unit?
            ItemData.change(fresh) { |g| g["n"] = n } if stack && n > 1
          end
          eco.on_rollback { world.destroy(item) if item.world }
          if stack && eco.in_unit?
            eco.unit_merge(actor, item)
          elsif stack
            merge_stack(actor, item)
          end
        end
        inventory_changed(actor)
      end

      # -- reversion -----------------------------------------------------------------------------

      def reversion_policy(t) = ascension_conf(t)["reversion"] || {}

      # What reverting an item would do: {"track", "from", "to" (tiers),
      # "from_level", "to_level", "tiers" (names lost), "refund" (a
      # refund_plan: the tiers' and any removed specialization's, with the
      # attachments returned), "fee", "removed" and "dormant" ({kind =>
      # [names]}), "problems"}. Reverting carries out exactly this.
      def revert_preview(actor, item, track_id = nil, full: false)
        t = track_id ? track!(track_id) : @defs.enhancement(item_ascension(item).keys.first.to_s)
        problems = []
        problems << "#{item.name} has not ascended." unless t && Gear.ascension_track?(t) && ascension_tier(item, t).positive?
        return { "problems" => problems } unless problems.empty?

        pol = reversion_policy(t)
        from = ascension_tier(item, t)
        lvl = enhancement_level(item, t.id)
        floor = (1..from).select { |i| ascension_tier_def(t, i)["irreversible"] }.max || 0
        to = full ? floor : from - 1
        problems << "#{t.name} can't be undone." unless pol["allowed"]
        problems << "#{t.name} can only be undone a tier at a time." if full && pol["full"] == false && from > 1
        problems << "#{ascension_tier_label(t, from)} can't be undone." if floor >= from
        problems << "#{item.name} is a stack with ascension on it; it can't be worked on." if ItemData.qty(item) > 1
        to = [to, floor].max
        to_level = to.zero? ? 0 : ascension_tier_def(t, to + 1).then { |nx| nx ? nx["level"] - 1 : lvl }
        to_level = [to_level, lvl].min
        paid = (((ItemData.get(item)["asc"] || {})["paid"] || {})[t.id] || {}).select { |l, _| l.to_i > to_level && l.to_i <= lvl }.values
        vars = { "level" => lvl, "tier" => from, "current" => lvl, "tier_level" => from - to, "quality" => view(item).quality_rank,
                 "rarity" => 0, "points" => 0, "target" => to }
        fee = (pol["fee"] || {}).to_h { |c, f| [c, formula(f, vars, { item: item, actor: actor, track: t.id }).ceil] }.reject { |_, n| n <= 0 }
        after = revert_effects(item, t, to_level, pol)
        parts = [[paid, share_of(pol["materials"] || 0, pol["money"] || 0, pol["resources"] || 0)]]
        after[:spec_ids].each do |sid|
          parts << [spec_paid(item, sid), share_of((@defs.specialization(sid)&.dig("remove", "refund") || 0).to_f)]
        end
        refund = refund_plan(actor, parts, attachments: after[:returned].map { |i| socket_name(item, i) })
        { "track" => t.id, "track_name" => t.name, "from" => from, "to" => to, "from_name" => ascension_tier_label(t, from),
          "to_name" => ascension_tier_label(t, to), "from_level" => lvl, "to_level" => to_level,
          "tiers" => ((to + 1)..from).map { |i| ascension_tier_label(t, i) }, "refund" => refund, "fee" => fee,
          "removed" => after[:removed], "dormant" => after[:dormant], "kept" => after[:kept], "problems" => problems,
          "share" => share_of(pol["materials"] || 0, pol["money"] || 0, pol["resources"] || 0),
          "remove_specs" => after[:spec_ids], "remove_sockets" => after[:returned], "remove_tracks" => after[:tracks],
          "remove_affixes" => after[:affixes] }
      end

      def socket_name(item, i) = (Array(ItemData.get(item)["sock"])[i] || {}).dig("item", "name") || "an attachment"

      # What would be removed, left dormant or kept once an item drops to a
      # level: worked out on a throwaway copy through the real view builder.
      def revert_effects(item, t, to_level, pol)
        keep = { "specializations" => true, "attributes" => true, "sockets" => true, "enchantments" => true }.merge(pol["keep"] || {})
        copy = Item.new(id: "#{item.id}-revert", name: item.name, proto_id: item.proto_id)
        copy.gear = Gear.deep_copy(item.gear || {})
        ItemData.change(copy) { |g| to_level.positive? ? (g["enh"] ||= {})[t.id] = to_level : g["enh"]&.delete(t.id) }
        v = (@builder ||= ViewBuilder.new(self, @defs)).build(copy)
        a = v.ascension || {}
        dormant = (a["dormant"] || {}).transform_values(&:dup)
        removed = {}
        kept = {}
        map = { "specialized" => "specializations", "attributes" => "attributes", "sockets" => "sockets", "enchantments" => "enchantments" }
        map.each do |kind, k|
          list = dormant.delete(kind) || []
          next if list.empty?

          (keep[k] ? kept : removed)[k] = list
        end
        spec_ids = keep["specializations"] ? [] : (a["specs"] || {}).reject { |_, i| i["active"] }.keys
        returned = []
        returned |= Array(a["dormant_sockets"]) unless keep["sockets"]
        returned |= Array(a["dormant_attr_sockets"]) unless keep["attributes"]
        { removed: removed, dormant: kept, kept: keep, view: v, copy: copy, spec_ids: spec_ids, returned: returned.sort,
          tracks: keep["enchantments"] ? [] : Array(a["dormant_tracks"]), affixes: keep["attributes"] ? [] : Array(a["dormant_affixes"]) }
      end

      def revert(actor, item, track_id = nil, full: false, by: nil, op: nil)
        if op && (prev = operation_result(op, item))
          return prev.merge("duplicate" => true)
        end

        pv = revert_preview(actor, item, track_id, full: full)
        raise ValidationError, pv["problems"].first unless pv["problems"].empty?
        raise ValidationError, "You aren't carrying #{item.name}." unless carrier_of(item).equal?(actor)
        raise ValidationError, "#{item.name} is being used for crafting." if ItemData.reserved(item)

        t = track!(pv["track"])
        eco = @engine.economy
        result = nil
        eco.atomic do
          raise ValidationError, "#{item.name} is already spoken for." if set_aside?(item)

          prune_specializations!(actor, item)
          pv = revert_preview(actor, item, t.id, full: full) # (inside the unit: what it says is what happens)
          raise ValidationError, pv["problems"].first unless pv["problems"].empty?

          guard_item(item)
          pv["fee"].each { |cur, n| eco.charge(actor, cur, n, sink: "ascension", by: actor, meta: { "item" => item.proto_id, "track" => t.id }) }
          socket_back = []
          change_item(item, history: ["reverted", "#{t.id} #{pv['from_level']} -> #{pv['to_level']} by #{by || actor.name}"]) do |g|
            pv["to_level"].positive? ? (g["enh"] ||= {})[t.id] = pv["to_level"] : g["enh"]&.delete(t.id)
            ((g["asc"] ||= {})["paid"] ||= {})[t.id]&.delete_if { |l, _| l.to_i > pv["to_level"] }
            pv["remove_specs"].each do |sid|
              g["spec"]&.delete(sid)
              ((g["asc"]["sp"] || {})).delete(sid)
            end
            pv["remove_tracks"].each { |tid| g["enh"]&.delete(tid) }
            unless pv["remove_sockets"].empty?
              keep_list = []
              Array(g["sock"]).each_with_index { |sk, i| pv["remove_sockets"].include?(i) ? socket_back << sk : keep_list << sk }
              g["sock"] = keep_list
            end
            g["aff"] = Array(g["aff"]) - pv["remove_affixes"] unless pv["remove_affixes"].empty?
            result = { "outcome" => "reverted", "track" => t.id, "level" => pv["to_level"], "tier" => pv["to"], "to" => pv["to"],
                       "item" => item.id, "kind" => "revert" }
          end
          refund_execute(actor, item, pv["refund"])
          socket_back.each do |sk|
            back = materialize(sk["item"], into: actor)
            eco.on_rollback { world.destroy(back) if back&.world }
            eco.unit_merge(actor, back) if gear?(back) && view(back).stackable
          end
          inventory_changed(actor) unless socket_back.empty?
          note_operation!(item, op, result)
          eco.after_commit do
            actor.send_text("{bmagenta}#{item.name} returns to #{pv['to_name']}.{x}")
            events.publish(:equipment_reverted, actor: actor, item: item, track: t.id, from: pv["from"], to: pv["to"],
                                                level: pv["to_level"], refund: pv["refund"], fee: pv["fee"], removed: pv["removed"])
            pv["remove_specs"].each { |sid| events.publish(:specialization_removed, actor: actor, item: item, specialization: sid, reason: "reverted", by: nil) }
            Log.audit("GEAR revert #{item.id} #{t.id} #{pv['from_level']}->#{pv['to_level']} by #{by}") if by
          end
        end
        @stats[:reverted] += 1
        result
      end

      # Whether an item carries ascension state (it never stacks, splits or merges).
      def ascension_state?(item)
        g = ItemData.get(item)
        return true if g["spec"] || g["asc"]

        (g["enh"] || {}).any? { |tid, l| l.to_i.positive? && Gear.ascension_track?(@defs.enhancement(tid)) }
      end

      # -- summaries -----------------------------------------------------------------------------

      # An item's ascension for commands, GMCP and the Studio.
      def ascension_summary(item)
        v = view(item)
        a = v.ascension or return nil
        { "tracks" => a["tracks"], "capacity" => a["capacity"] || {}, "used" => a["used"] || {}, "dormant" => a["dormant"] || {},
          "specializations" => a["specs"] || {}, "looks" => v.looks, "unlocks" => v.unlocks }
      end

      # The ascension tier of an item for display: "Ascension II" (or nil).
      def ascension_label(item)
        a = gear?(item) ? view(item).ascension : nil
        return nil unless a

        best = (a["tracks"] || {}).values.max_by { |x| x["tier"] }
        best && best["tier"].positive? ? best["name"] : nil
      end

      # Appearance effects the wearer's ascended sets and resonance give
      # (Appearance: wearer-scope effects): {effect id => source}.
      def ascension_wearer_looks(actor)
        return {} unless enabled? && Gear.holder?(actor)

        st = state(actor)
        out = {}
        (st.sets || {}).each do |sid, i|
          s = @defs.set(sid) or next
          list = s.dig("ascension", "thresholds") or next
          Array(i.dig("ascension", "thresholds")).each do |k|
            th = list.find { |x| x["key"] == k } or next
            Array(th["looks"]).each { |e| out[e] = "set:#{sid}" }
          end
        end
        (st.resonance || {}).each do |cid, i|
          c = @defs.resonance(cid) or next
          Array(i["thresholds"]).each { |k| Array(c["thresholds"][k]&.[]("looks")).each { |e| out[e] = "#{Resonance::MOD_PREFIX}#{cid}" } }
        end
        out
      end
    end
  end
end
