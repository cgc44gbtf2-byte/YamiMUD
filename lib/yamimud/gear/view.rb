# frozen_string_literal: true

module YamiMUD
  module Gear
    # Everything an item is, computed from its category chain, weapon class,
    # prototype, its own overrides, materials, quality, rarity, condition,
    # components, enhancements, socketed attachments and affixes. Built
    # once and cached on the item until the item, its prototype or the
    # definitions change (Gear::System#view).
    class View
      ATTRS = %i[item proto_id name category categories subcategory materials material quality rarity weight volume
                 value base_value qty durability max_durability condition functional factor power stackable stack_limit
                 slots layer covers conceal excludes tags requires on_unmet mods effects weapon armor shield container
                 station tool component attachment sockets socketed components enhancements bind no_trade no_drop
                 no_destroy unique sets teaches salvage props broken capacity used_capacity loot damage_props
                 ammo gear_data ascension unlocks looks specializations].freeze
      attr_reader(*ATTRS)
      IVARS = ATTRS.to_h { |a| [a, :"@#{a}"] }.freeze

      def initialize(**kw)
        kw.each { |k, v| instance_variable_set(IVARS[k] || :"@#{k}", v) }
        freeze
      end

      def equippable? = !slots.empty?
      def broken? = !max_durability.nil? && durability <= 0
      def total_weight = weight * qty
      def total_volume = volume * qty
      def total_value = value * qty
      def durability_pct = max_durability.nil? || max_durability.zero? ? 100.0 : (100.0 * durability / max_durability)
      def quality_rank = quality ? (quality["rank"] || 0) : 0
      def to_h = ATTRS.reject { |a| %i[item gear_data quality rarity condition].include?(a) || (a == :ascension && ascension.nil?) }.to_h { |a| [a.to_s, Gear.plain(send(a))] }
                      .merge("quality" => quality&.id, "rarity" => rarity&.id, "condition" => condition&.id)
    end

    module_function

    def plain(v)
      case v
      when Def then v.id
      when Hash then v.to_h { |k, x| [k.to_s, plain(x)] }
      when Array then v.map { |x| plain(x) }
      when Float then v.round(4)
      when Item then v.id
      else v
      end
    end

    # What an attribute modifier's "if" filter reads while the view is
    # still being built (Advancement#filter_match? takes it like a View).
    FilterView = Struct.new(:categories, :tags, :materials, :rarity, :quality_rank, :slots, :gear_data)
    NO_MODS = [].freeze
    NO_LIST = [].freeze
    NO_HASH = {}.freeze

    # Builds the view (no cache: Gear::System#view caches).
    class ViewBuilder
      def initialize(system, defs)
        @system = system
        @defs = defs
        @pol = defs.policy
      end

      def build(item, proto_data = nil, depth = 0, shared: false)
        proto_data ||= item.proto_id && @system.world&.prototype(item.proto_id)&.data || {}
        g = ItemData.get(item)
        base = merged(proto_data["gear"] || {}, g["o"] || {})
        cat_ids = @defs.category_chain(base["category"])
        cats = cat_ids.reverse.filter_map { |c| @defs.category(c) }
        wclass = base.dig("weapon", "class") && @defs.weapon_class(base["weapon"]["class"])

        # category defaults, then the item's own
        d = {}
        cats.each { |c| %w[weight volume stackable stack_limit layer slots broken].each { |k| d[k] = c[k] unless c[k].nil? } }
        d.merge!(base) { |_, a, b| b.nil? ? a : b }
        # A two-handed weapon takes both hands unless the item says otherwise.
        hands = (base.dig("weapon", "hands") || wclass&.[]("hands") || 1).to_i
        d["slots"] = nil if hands >= 2 && base["slots"].nil?

        materials = material_map(base, proto_data)
        mat = material_factors(materials, base["composition"])
        quality = @defs.quality(base["quality"]) || (mat[:quality] && @defs.quality(mat[:quality]))
        rarity = @defs.rarity(base["rarity"]) || (mat[:rarity] && @defs.rarity(mat[:rarity]))
        effects_map = @pol["material_effects"]
        mf = ->(prop) { (src = effects_map[prop]) ? (mat[:f][src] || 1.0) : 1.0 }

        weight = d["weight"].to_f * mf.("weight")
        volume = d["volume"].to_f
        base_value = (d["value"] || proto_data["value"] || 0).to_f

        # components (built from other items)
        comps = {}
        (g["comp"] || {}).each do |part, h|
          next if depth > 3

          ci = Item.from_h(h) rescue next # rubocop:disable Style/RescueModifier
          comps[part] = build(ci, nil, depth + 1)
        end
        comp_mods = []
        comps.each do |part, cv|
          weight += cv.weight
          base_value += cv.base_value
          contrib = cv.component || {}
          (contrib["mods"] || []).each { |m| comp_mods << m.merge("label" => "#{part}") }
        end

        power = (quality ? quality.fetch("power", 1.0) : 1.0) * (rarity ? rarity.fetch("power", 1.0) : 1.0)
        fv = nil
        mkfv = lambda do
          fv ||= FilterView.new(cat_ids, (Array(d["tags"]) + cat_ids).uniq, materials, rarity,
                                quality ? (quality["rank"] || 0) : 0, d["slots"] ? Array(d["slots"]).map { |a| Array(a) } : [], d)
        end
        # (1.0.0) ascension (Gear::Ascension): its tiers' and specializations'
        # bonuses, and the item's capacities; nothing for an item it can't take
        asc = depth.zero? && @system.ascension_relevant?(g) ? @system.ascension_parts(item, g, d, mkfv.()) : nil
        cap = asc && asc[:capacity]
        enh_in = g["enh"] || NO_HASH
        dormant_tracks = []
        if cap && cap["enchantments"] && !enh_in.empty?
          n = 0
          enh_in = enh_in.reject do |tid, lvl|
            next false if Gear.ascension_track?(@defs.enhancement(tid)) || lvl.to_i <= 0

            n += 1
            (n > cap["enchantments"]).tap { |over| dormant_tracks << tid if over }
          end
        end
        # advancement: equipment attribute scaling (Gear::Advancement), from
        # the item's track levels; nothing when it has none
        amods = if !enh_in.empty?
                  @system.attribute_mods(enh_in, mkfv.(), item)
                else
                  NO_MODS
                end
        amods += asc[:amods] if asc && !asc[:amods].empty?
        maxd = d["durability"]&.to_f
        if maxd
          maxd *= mf.("durability") * (quality ? quality.fetch("durability", 1.0) : 1.0)
          maxd = Advancement.scale_scalar(maxd, amods, "durability") unless amods.empty?
          maxd = [maxd - g["dloss"].to_f, 0].max
        end
        cur = maxd && (g["dur"] || maxd).to_f.clamp(0, maxd)
        pct = maxd && maxd.positive? ? 100.0 * cur / maxd : 100.0
        condition = maxd ? condition_for(pct) : nil
        factor = condition ? condition.fetch("factor", 1.0) : 1.0
        functional = condition ? condition.fetch("functional", true) : true
        broken_policy = d["broken"] || @pol["broken"]
        if maxd && cur <= 0
          case broken_policy
          when "partial" then factor = [factor, @pol["broken_factor"]].min
          else functional = false
          end
        end

        # modifiers: the item's, its components', enhancements', sockets', affixes'
        mods = Array(d["mods"]).map(&:dup)
        mods.concat(comp_mods)
        enh = {}
        enh_in.each do |eid, lvl|
          e = @defs.enhancement(eid) or next
          enh[eid] = lvl
          Array(e["levels"]).first(lvl).each { |l| Array(l["mods"]).each { |m| mods << m.merge("label" => e.name) } }
        end
        # (1.0.0) an attribute capacity: attachments and affixes that would
        # bring the item over it give nothing (dormant) until it has room
        attr_cap = cap && cap["attributes"]
        attr_keys = attr_cap ? mods.map { |m| @system.mod_key(m) }.uniq : nil
        admit = lambda do |list|
          next true unless attr_cap

          fresh = list.map { |m| @system.mod_key(m) }.uniq - attr_keys
          next true if fresh.empty?
          next false if attr_keys.size + fresh.size > attr_cap

          attr_keys.concat(fresh)
          true
        end
        sock_cap = cap && cap["sockets"]
        dormant = Hash.new { |h, k| h[k] = [] }
        dormant_sock = []
        dormant_attr_sock = []
        dormant_aff = []
        socketed = []
        (g["sock"] || []).each_with_index do |s, si|
          ai = Item.from_h(s["item"]) rescue next # rubocop:disable Style/RescueModifier
          av = build(ai, nil, depth + 1)
          entry = { "type" => s["type"], "name" => ai.name, "item" => ai.id, "proto" => ai.proto_id, "value" => av.base_value }
          list = Array(av.attachment && av.attachment["mods"])
          if sock_cap && socketed.count { |x| !x["dormant"] } >= sock_cap
            entry["dormant"] = true
            dormant_sock << si
            dormant["sockets"] << ai.name
          elsif !admit.(list)
            entry["dormant"] = true
            dormant_attr_sock << si
            dormant["attributes"] << ai.name
          else
            list.each { |m| mods << m.merge("label" => ai.name) }
          end
          socketed << entry
          base_value += av.base_value
        end
        Array(g["aff"]).each do |aid|
          a = @defs.affix(aid) or next
          unless admit.(Array(a["mods"]))
            dormant_aff << aid
            dormant["attributes"] << (a["label"] || a.name)
            next
          end
          Array(a["mods"]).each { |m| mods << m.merge("label" => a["label"] || a.name) }
        end
        reg_attrs = asc ? (attr_keys ? attr_keys.size : mods.map { |m| @system.mod_key(m) }.uniq.size) : 0
        asc&.[](:mods)&.each { |m| mods << m.except("asc") }
        capacity = (d["capacity"] || 0) + (quality ? quality.fetch("capacity", 0) : 0) + (rarity ? rarity.fetch("capacity", 0) : 0)
        capacity += asc[:enh_capacity] if asc
        mods = mods.each_with_index.map { |m, i| scale_mod(m, power * factor, i) }

        value = base_value * mf.("value") * (quality ? quality.fetch("value", 1.0) : 1.0) *
                (rarity ? rarity.fetch("value", 1.0) : 1.0) * (condition ? condition.fetch("value", 1.0) : 1.0)
        value *= (1 + 0.1 * enh.values.sum)

        weapon = d["weapon"] && weapon_view(d["weapon"], wclass, power * factor)
        armor = d["armor"] && scaled_armor(d["armor"], power * factor, mat)
        sockets = (d["sockets"] || {}).transform_values(&:to_i)
        asc[:sockets].each { |type, n| sockets[type] = sockets[type].to_i + n } if asc && !asc[:sockets].empty?
        effects = Array(d["effects"])
        unlocks = NO_LIST
        asc_info = nil
        if asc
          extra = asc[:effects]
          if (lim = cap && cap["effects"]) && !extra.empty?
            room = [lim - effects.size, 0].max
            extra.drop(room).each { |e| dormant["effects"] << (e["description"] || e["id"] || e["asc"]).to_s }
            extra = extra.first(room)
          end
          effects += extra.map { |e| e.except("asc") } unless extra.empty?
          unlocks = asc[:unlocks]
          if (lim = cap && cap["abilities"]) && unlocks.size > lim
            unlocks.drop(lim).each { |u| dormant["abilities"] << u }
            unlocks = unlocks.first(lim)
          end
          asc[:dormant].each { |k, l| dormant[k].concat(l) }
          dormant_tracks.each { |tid| dormant["enchantments"] << (@defs.enhancement(tid)&.name || tid) }
          used = { "attributes" => reg_attrs,
                   "specialized" => asc[:used_specialized], "sockets" => socketed.count { |x| !x["dormant"] },
                   "enchantments" => enh_in.count { |tid, l| l.to_i.positive? && !Gear.ascension_track?(@defs.enhancement(tid)) },
                   "effects" => effects.size, "abilities" => unlocks.size }
          asc_info = Gear.deep_freeze({ "tracks" => asc[:tracks], "capacity" => cap, "used" => used, "dormant" => {}.merge(dormant),
                                        "specs" => asc[:specs], "attribute_keys" => attr_keys, "dormant_tracks" => dormant_tracks,
                                        "dormant_sockets" => dormant_sock, "dormant_attr_sockets" => dormant_attr_sock,
                                        "dormant_affixes" => dormant_aff }.compact)
        end
        # (an item holding progression resources never stacks: a split would copy them)
        # (1.0.0: nor one with ascension or specializations: they are paid for once, for one item)
        stackable = d["stackable"] == true && maxd.nil? && sockets.empty? && (g["advr"].nil? || g["advr"].empty?) &&
                    g["spec"].nil? && g["asc"].nil? && (asc.nil? || asc[:tracks].values.none? { |x| x["level"].positive? })
        set_ids = (Array(@defs.proto_sets[item.proto_id]) + Array(d["sets"])).uniq

        unless amods.empty?
          tree = { "value" => value, "weight" => weight, "volume" => volume, "capacity" => capacity,
                   "weapon" => weapon && Gear.deep_copy(weapon), "armor" => armor && Gear.deep_copy(armor),
                   "shield" => d["shield"] && Gear.deep_copy(d["shield"]), "props" => Gear.deep_copy(d["props"] || {}),
                   "vehicle" => d["vehicle"] && Gear.deep_copy(d["vehicle"]) }
          Advancement.apply_attributes(tree, amods.reject { |m| m[:path] == "durability" })
          value = tree["value"].to_f
          weight = [tree["weight"].to_f, 0].max
          volume = [tree["volume"].to_f, 0].max
          capacity = tree["capacity"].to_f.round
          weapon = tree["weapon"]
          armor = tree["armor"]
          d = d.merge("shield" => tree["shield"], "props" => tree["props"], "vehicle" => tree["vehicle"]).compact
        end
        v = {
          item: shared ? nil : item, proto_id: item.proto_id, name: g["name"] || item.name, category: base["category"], categories: cat_ids,
          subcategory: d["subcategory"], materials: materials, material: mat[:primary], quality: quality, rarity: rarity,
          weight: weight.round(4), volume: volume, value: value.round(2), base_value: base_value, qty: ItemData.qty(item),
          durability: cur, max_durability: maxd, condition: condition, functional: functional, factor: factor, power: power,
          stackable: stackable, stack_limit: [d["stack_limit"] || @pol["stack_limit"], 1].max,
          slots: d["slots"] ? Array(d["slots"]).map { |alt| Array(alt) } : default_slots(d, wclass),
          layer: (d["layer"] || 1).to_i, covers: Array(d["covers"]), conceal: d["conceal"] == true, excludes: Array(d["excludes"]),
          tags: (Array(d["tags"]) + cat_ids).uniq, requires: d["requires"], on_unmet: d["on_unmet"] || @pol["requirement_failure"],
          mods: mods, effects: effects, weapon: weapon, armor: armor, shield: d["shield"], container: d["container"],
          station: d["station"], tool: d["tool"], component: d["component"], attachment: d["attachment"], sockets: sockets,
          socketed: socketed, components: comps.transform_values { |cv| { "name" => cv.name, "material" => cv.material, "proto" => cv.proto_id } },
          enhancements: enh, bind: d["bind"], no_trade: d["no_trade"] == true, no_drop: d["no_drop"] == true,
          no_destroy: d["no_destroy"] == true, unique: d["unique"], sets: set_ids, teaches: d["teaches"], salvage: d["salvage"],
          props: d["props"] || {}, broken: broken_policy, capacity: capacity,
          used_capacity: enh.sum { |tid, l| Gear.capacity_track?(@defs.enhancement(tid)) ? l : 0 } + socketed.size, loot: d["loot"], damage_props: mat[:damage], ammo: d["ammo"], gear_data: d,
          ascension: asc_info, unlocks: unlocks, looks: asc ? asc[:looks].freeze : NO_LIST,
          specializations: asc ? asc[:specs].select { |_, i| i["active"] }.transform_values { |i| i["rank"] }.freeze : NO_HASH
        }
        out = View.new(**v)
        @system.property_rules.each do |hook|
          r = @system.rpg.guarded("item property rule") { hook.call(out, item, @system.api) }
          out = r if r.is_a?(View)
        end
        out
      end

      def default_slots(d, wclass)
        return [] if wclass.nil? && d["weapon"].nil?

        hands = (d.dig("weapon", "hands") || wclass&.[]("hands") || 1).to_i
        hand_slots = @defs.all(:slot).values.select { |s| s["hand"] }.map(&:id)
        return [] if hand_slots.empty? || wclass&.[]("natural")

        if hands >= 2 && hand_slots.size >= 2
          [hand_slots.first(2)]
        else
          hand_slots.map { |s| [s] }
        end
      end

      def merged(a, b)
        return a if b.empty?

        a.merge(b) { |_, x, y| x.is_a?(Hash) && y.is_a?(Hash) ? merged(x, y) : y }
      end

      def material_map(base, _proto)
        m = base["material"]
        case m
        when String then { "" => m }
        when Hash then m
        else {}
        end
      end

      NUMERIC = %w[weight durability value hardness flexibility density].freeze

      # Weighted factors of the item's materials (by composition, else equal).
      def material_factors(materials, composition)
        defs = materials.filter_map { |part, id| (md = @defs.material(id)) ? [part, md] : nil }
        return { f: {}, damage: {}, primary: nil } if defs.empty?

        weights = defs.map { |part, _| (composition || {})[part].to_f }
        weights = defs.map { 1.0 } if weights.sum <= 0
        total = weights.sum
        f = NUMERIC.to_h do |k|
          [k, defs.each_with_index.sum { |(_, md), i| (md[k].nil? ? (%w[weight durability value].include?(k) ? 1.0 : 0.0) : md[k].to_f) * weights[i] } / total]
        end
        damage = {}
        defs.each_with_index do |(_, md), i|
          (md["damage"] || {}).each do |dt, props|
            dd = (damage[dt] ||= {})
            props.each do |k, v|
              if k == "immune" then dd[k] = (dd[k] || false) || v
              else dd[k] = (dd[k] || 0.0) + v.to_f * weights[i] / total
              end
            end
          end
        end
        primary = defs.max_by.with_index { |(_, _md), i| weights[i] }[1]
        { f: f, damage: damage, primary: primary.id, quality: primary["quality"], rarity: primary["rarity"] }
      end

      def condition_for(pct)
        states = @defs.all(:condition).values.sort_by { |c| c["below"].to_f }
        states.find { |c| pct <= c["below"].to_f }
      end

      # Equipment modifier, scaled by quality power and condition. Overrides
      # are not scaled; multipliers scale their difference from 1.
      def scale_mod(m, k, i)
        m = m.dup
        op = (m["op"] || "add").to_s
        v = m["value"].to_f
        if k != 1.0
          v = case op
              when "override" then v
              when "mult" then 1 + (v - 1) * k
              else v * k
              end
        end
        m["value"] = v.round(4)
        m["op"] = op
        m["n"] = i
        m
      end

      def weapon_view(w, wclass, k)
        profiles = (wclass ? (wclass["profiles"] || {}) : {}).merge(w["profiles"] || {}) { |_, a, b| a.merge(b) }
        profiles = profiles.transform_values do |p|
          p = p.dup
          p["damage"] = p["damage"].map { |x| (x.to_f * k).round(2) } if p["damage"].is_a?(Array)
          p["types"] ||= wclass&.[]("damage")
          p
        end
        { "class" => w["class"] || wclass&.id, "hands" => (w["hands"] || wclass&.[]("hands") || 1).to_i,
          "natural" => w["natural"] == true || wclass&.[]("natural") == true, "profiles" => profiles }
          .merge(w.except("class", "hands", "natural", "profiles"))
      end

      def scaled_armor(a, k, mat)
        out = a.dup
        out["protection"] = (a["protection"] || {}).transform_values { |n| (n.to_f * k).round(2) }
        resist = (mat[:damage] || {}).transform_values { |p| p["resist"].to_f }.reject { |_, x| x.zero? }
        out["resist"] = resist.merge(a["resist"] || {}) { |_, x, y| x + y.to_f } unless resist.empty? && !a["resist"]
        out
      end
    end
  end
end
