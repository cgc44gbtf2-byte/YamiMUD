# frozen_string_literal: true

module YamiMUD
  module Gear
    # Equipment advancement (0.23.0, docs/ADVANCEMENT.md), mixed into
    # Gear::System. It extends the 0.13 enhancements rather than replacing
    # them: an `enhancement` definition is an advancement track, and an
    # item's levels stay where they always were (its state's "enh"). New:
    #
    # - tiers (inline, or a reusable advancement_schema) with their own
    #   materials, formulas, costs, scaling, prerequisites and services;
    # - formulas (Gear::Formula) for costs, chances and quantities;
    # - progression resources (advancement_resource) held by characters,
    #   stored in items and containers, granted by consumables;
    # - equipment attribute scaling (protection, damage, durability, props,
    #   vehicle data), applied by the item view, never to character
    #   statistics;
    # - services (advancement_service): NPCs, stations, qualified players;
    # - transfer between items, and lifecycle rules (break, salvage,
    #   transform).
    #
    # Every advancement, transfer and resource movement runs inside one
    # economy unit (Economy::System#atomic): materials set aside and spent
    # only on success, money through the ledger, resources and item state
    # guarded, and events published only after the outermost unit commits.
    # A nested unit is a savepoint.
    module Advancement
      ATTR_OPS = %w[add percent mult derive].freeze
      ATTR_KEYS = %w[path op value total create if from factor label].freeze
      ATTR_ROOTS = %w[durability value weight volume capacity weapon armor shield props vehicle].freeze
      PATH = /\A[a-z_][a-z0-9_]*(\.([a-z0-9_]+|\*))*\z/
      TIER_KEYS = %w[key name description min max materials material_qty resources money chance scale attributes requires
                     prereq services service_required on_failure].freeze
      ELIGIBLE_KEYS = %w[categories tags slots materials min_quality max_quality rarities vehicle props].freeze
      TRANSFER_KEYS = %w[allowed compatible fee max_levels level_loss resources resource_loss destroy_source bound ownership].freeze
      LIFECYCLE_KEYS = %w[on_break on_transform salvage_refund].freeze
      ITEM_KEYS = %w[store grants tracks exclude resonance transfer].freeze
      POINT_KEYS = %w[base per_level tracks per_tier quality rarity categories materials tags rule ascension specializations].freeze
      THRESHOLD_KEYS = %w[name description mods effects unlocks requires per_item looks].freeze
      EVENTS = %i[equipment_advanced advancement_failed advancement_transferred advancement_resource_stored
                  advancement_resource_consumed advancement_tier_reached resonance_changed resonance_threshold_reached].freeze

      # -- validation (Registry) -----------------------------------------------------------

      def self.check_attrs!(list, what)
        raise ValidationError, "#{what} must be a list" unless list.is_a?(Array)
        raise ValidationError, "#{what}: at most 64" if list.size > 64

        list.each_with_index do |a, i|
          w = "#{what}[#{i}]"
          raise ValidationError, "#{w} must be an object" unless a.is_a?(Hash)

          bad = a.keys - ATTR_KEYS
          raise ValidationError, "#{w}: unknown fields #{bad.join(', ')}" unless bad.empty?

          path = a["path"].to_s
          raise ValidationError, "#{w}.path like \"armor.protection.*\" or \"durability\"" unless PATH.match?(path)
          raise ValidationError, "#{w}.path must start with one of #{ATTR_ROOTS.join(', ')}" unless ATTR_ROOTS.include?(path.split(".").first)

          op = (a["op"] || "percent").to_s
          raise ValidationError, "#{w}.op must be one of #{ATTR_OPS.join(', ')}" unless ATTR_OPS.include?(op)

          if op == "derive"
            from = a["from"].to_s
            raise ValidationError, "#{w}: derive needs from: (a path)" unless PATH.match?(from) && ATTR_ROOTS.include?(from.split(".").first)
            raise ValidationError, "#{w}: derive from and to the same path" if from == path

            Gear.number(a["factor"] || 1, "#{w}.factor")
          else
            Formula.check!(a["value"], "#{w}.value")
          end
          check_filter!(a["if"], "#{w}.if") if a["if"]
        end
        list
      end

      def self.check_filter!(f, what)
        raise ValidationError, "#{what} must be an object" unless f.is_a?(Hash)

        bad = f.keys - ELIGIBLE_KEYS
        raise ValidationError, "#{what}: unknown fields #{bad.join(', ')} (fields: #{ELIGIBLE_KEYS.join(', ')})" unless bad.empty?

        %w[categories tags slots materials rarities].each { |k| Array(f[k]).each { |x| Gear.id!(x, "#{what}.#{k}") } }
        %w[min_quality max_quality].each { |k| Gear.id!(f[k], "#{what}.#{k}") if f[k] }
        raise ValidationError, "#{what}.props must be an object" if f["props"] && !f["props"].is_a?(Hash)
      end

      def self.check_costs!(h, what, defs)
        raise ValidationError, "#{what} must be an object" unless h.is_a?(Hash)

        h.each do |id, f|
          Gear.id!(id, "#{what} id")
          raise ValidationError, "#{what}: unknown advancement_resource #{id}" if defs && defs[:adv_resource] && !defs[:adv_resource].key?(id)

          Formula.check!(f, "#{what}.#{id}")
        end
      end

      def self.check_money!(h, what)
        raise ValidationError, "#{what} must be an object" unless h.is_a?(Hash)

        h.each { |cur, f| Gear.id!(cur, "#{what} currency") && Formula.check!(f, "#{what}.#{cur}") }
      end

      def self.check_tiers!(tiers, what, defs)
        raise ValidationError, "#{what} must be a list" unless tiers.is_a?(Array)
        raise ValidationError, "#{what}: at most 64 tiers" if tiers.size > 64

        tiers.each_with_index do |t, i|
          w = "#{what}[#{i}]"
          raise ValidationError, "#{w} must be an object" unless t.is_a?(Hash)

          bad = t.keys - TIER_KEYS
          raise ValidationError, "#{w}: unknown fields #{bad.join(', ')}" unless bad.empty?

          %w[min max].each do |k|
            next unless t[k]

            n = Gear.number(t[k], "#{w}.#{k}")
            raise ValidationError, "#{w}.#{k} must be a whole level from 1" unless n == n.round && n >= 1
          end
          raise ValidationError, "#{w}: min above max" if t["min"] && t["max"] && t["min"].to_i > t["max"].to_i

          Gear.check_inputs!(t["materials"], "#{w}.materials") if t["materials"]
          Formula.check!(t["material_qty"], "#{w}.material_qty") if t["material_qty"]
          check_costs!(t["resources"], "#{w}.resources", defs) if t["resources"]
          check_money!(t["money"], "#{w}.money") if t["money"]
          Formula.check!(t["chance"], "#{w}.chance") if t["chance"]
          Gear.number(t["scale"], "#{w}.scale") if t["scale"]
          check_attrs!(t["attributes"], "#{w}.attributes") if t["attributes"]
          Array(t["services"]).each { |s| Gear.id!(s, "#{w}.services") }
          (t["prereq"] || {}).each { |k, v| Gear.id!(k, "#{w}.prereq") && Gear.number(v, "#{w}.prereq.#{k}") }
          if t["on_failure"] && !%w[none materials durability level_down destroy].include?(t["on_failure"].to_s)
            raise ValidationError, "#{w}.on_failure: none, materials, durability, level_down or destroy"
          end
        end
        # explicit ranges must not overlap
        ranges = tiers.filter_map { |t| t["min"] && t["max"] ? (t["min"].to_i..t["max"].to_i) : nil }.sort_by(&:first)
        ranges.each_cons(2) { |a, b| raise ValidationError, "#{what}: tiers overlap (levels #{b.first}-#{[a.last, b.last].min})" if b.first <= a.last }
      end

      def self.check_track!(data, defs)
        check_tiers!(data["tiers"], "tiers", defs) if data["tiers"]
        if data["duration"].to_f.positive?
          tiers = Array(data["tiers"]) + Array(data["schema"] && defs[:adv_schema]&.[](data["schema"])&.[]("tiers"))
          if data["resources"] || data["services"] || data["service_required"] || tiers.any? { |x| x["resources"] || x["services"] || x["service_required"] }
            raise ValidationError, "a track with a duration (a crafting job) can't use progression resources or services; make it immediate"
          end
        end
        raise ValidationError, "tiers or schema, not both" if data["tiers"] && data["schema"]

        check_attrs!(data["attributes"], "attributes") if data["attributes"]
        check_costs!(data["resources"], "resources", defs) if data["resources"]
        Formula.check!(data["material_qty"], "material_qty") if data["material_qty"]
        Formula.check!(data["chance_formula"], "chance_formula") if data["chance_formula"]
        check_money!(data["money"], "money") if data["money"]
        check_filter!(data["eligible"], "eligible") if data["eligible"]
        (data["prereq"] || {}).each { |k, v| Gear.id!(k, "prereq") && Gear.number(v, "prereq.#{k}") }
        if (t = data["transfer"])
          bad = t.keys - TRANSFER_KEYS
          raise ValidationError, "transfer: unknown fields #{bad.join(', ')} (fields: #{TRANSFER_KEYS.join(', ')})" unless bad.empty?

          c = t["compatible"]
          unless c.nil? || %w[same_category same_proto any].include?(c) || c.is_a?(Hash)
            raise ValidationError, "transfer.compatible: same_category, same_proto, any or {\"categories\": [...]}"
          end
          check_filter!(c, "transfer.compatible") if c.is_a?(Hash)
          check_money!(t["fee"], "transfer.fee") if t["fee"]
          %w[max_levels level_loss].each { |k| Gear.number(t[k], "transfer.#{k}").negative? && raise(ValidationError, "transfer.#{k} cannot be negative") if t[k] }
          rl = t["resource_loss"] && Gear.number(t["resource_loss"], "transfer.resource_loss")
          raise ValidationError, "transfer.resource_loss is 0-1 (the share lost)" if rl && !rl.between?(0, 1)
          raise ValidationError, "transfer.bound: refuse, same_owner or allow" if t["bound"] && !%w[refuse same_owner allow].include?(t["bound"])
          raise ValidationError, "transfer.ownership: carried or owner" if t["ownership"] && !%w[carried owner].include?(t["ownership"])
        end
        if (l = data["lifecycle"])
          bad = l.keys - LIFECYCLE_KEYS
          raise ValidationError, "lifecycle: unknown fields #{bad.join(', ')}" unless bad.empty?
          raise ValidationError, "lifecycle.on_break: keep, level_down or reset" if l["on_break"] && !%w[keep level_down reset].include?(l["on_break"])
          raise ValidationError, "lifecycle.on_transform: keep or reset" if l["on_transform"] && !%w[keep reset].include?(l["on_transform"])

          r = l["salvage_refund"] && Gear.number(l["salvage_refund"], "lifecycle.salvage_refund")
          raise ValidationError, "lifecycle.salvage_refund is 0-1" if r && !r.between?(0, 1)
        end
        data
      end

      def self.check_resource!(id, data)
        (data["conversions"] || {}).each do |to, rate|
          Gear.id!(to, "conversions")
          raise ValidationError, "conversions: #{id} into itself" if to == id
          raise ValidationError, "conversions.#{to} must be above 0" unless Gear.number(rate, "conversions.#{to}").positive?
        end
        raise ValidationError, "overflow convert needs overflow_to" if data["overflow"] == "convert" && !data["overflow_to"]
        raise ValidationError, "overflow_to: not into itself" if data["overflow_to"] == id
        if (x = data["experience"])
          bad = x.keys - %w[resource rate min]
          raise ValidationError, "experience: unknown fields #{bad.join(', ')} (resource, rate, min)" unless bad.empty?

          Gear.id!(x["resource"], "experience.resource")
          raise ValidationError, "experience.rate must be above 0" unless Gear.number(x["rate"], "experience.rate").positive?
        end
      end

      def self.check_service!(data)
        check_money!(data["fee"], "fee") if data["fee"]
        Gear.check_inputs!(data["materials"], "materials") if data["materials"]
        Array(data["npcs"]).each { |r| Gear.field("npcs", { type: :ref }, r) }
        raise ValidationError, "needs tracks or specializations" if Array(data["tracks"]).empty? && Array(data["specializations"]).empty?
        raise ValidationError, "needs a provider: npcs, stations or performer" if Array(data["npcs"]).empty? && Array(data["stations"]).empty? && data["performer"].nil?
      end

      def self.check_resonance!(data, defs)
        pts = data["points"] || {}
        bad = pts.keys - POINT_KEYS
        raise ValidationError, "points: unknown fields #{bad.join(', ')} (fields: #{POINT_KEYS.join(', ')})" unless bad.empty?

        %w[base per_level per_tier ascension].each { |k| Gear.number(pts[k], "points.#{k}") if pts[k] }
        %w[tracks quality rarity categories materials tags specializations].each do |k|
          next unless pts[k]
          raise ValidationError, "points.#{k} must be an object" unless pts[k].is_a?(Hash)

          pts[k].each { |id, n| (id == "*" || Gear.id!(id, "points.#{k}")) && Gear.number(n, "points.#{k}.#{id}") }
        end
        pts["tracks"]&.each_key { |t| defs[:enhancement]&.key?(t) || raise(ValidationError, "points.tracks: unknown enhancement #{t}") }
        Gear.id!(pts["rule"], "points.rule") if pts["rule"]
        (data["slot_weights"] || {}).each { |s, w| Gear.id!(s, "slot_weights") && Gear.number(w, "slot_weights.#{s}").negative? && raise(ValidationError, "slot_weights.#{s} cannot be negative") }
        th = data["thresholds"] || {}
        raise ValidationError, "needs thresholds or progressive" if th.empty? && data["progressive"].nil?

        data["thresholds"] = th.to_h do |points, b|
          n = Gear.number(points, "thresholds key")
          raise ValidationError, "thresholds: #{points} is not a number of points above 0" unless n.positive?
          raise ValidationError, "thresholds.#{points} must be an object" unless b.is_a?(Hash)

          bad = b.keys - THRESHOLD_KEYS
          raise ValidationError, "thresholds.#{points}: unknown fields #{bad.join(', ')}" unless bad.empty?

          Gear.check_mods!(b["mods"] || [], "thresholds.#{points}.mods")
          Gear.check_effects!(b["effects"], "thresholds.#{points}.effects") if b["effects"]
          Array(b["unlocks"]).each { |u| Gear.id!(u, "unlock") }
          Array(b["looks"]).each { |u| Gear.id!(u, "look") }
          if (pi = b["per_item"])
            raise ValidationError, "thresholds.#{points}.per_item must be an object" unless pi.is_a?(Hash)

            Gear.check_mods!(pi["mods"] || [], "thresholds.#{points}.per_item.mods")
            check_filter!(pi["if"], "thresholds.#{points}.per_item.if") if pi["if"]
          end
          [n == n.round ? n.to_i.to_s : n.to_s, b]
        end.sort_by { |k, _| k.to_f }.to_h
        if (pr = data["progressive"])
          bad = pr.keys - %w[every mods max_steps]
          raise ValidationError, "progressive: unknown fields #{bad.join(', ')}" unless bad.empty?
          raise ValidationError, "progressive.every must be above 0" unless Gear.number(pr["every"], "progressive.every").positive?

          Gear.check_mods!(pr["mods"] || [], "progressive.mods")
        end
      end

      def self.check_item_field!(h, what)
        bad = h.keys - ITEM_KEYS
        raise ValidationError, "#{what}: unknown fields #{bad.join(', ')} (fields: #{ITEM_KEYS.join(', ')})" unless bad.empty?

        %w[store grants resonance].each do |k|
          next unless h[k]
          raise ValidationError, "#{what}.#{k} must be an object" unless h[k].is_a?(Hash)

          h[k].each do |id, n|
            Gear.id!(id == "*" ? "any" : id, "#{what}.#{k}")
            raise ValidationError, "#{what}.#{k}.#{id} cannot be negative" if Gear.number(n, "#{what}.#{k}.#{id}").negative?
          end
        end
        %w[tracks exclude].each { |k| Array(h[k]).each { |t| Gear.id!(t, "#{what}.#{k}") } }
      end

      # References across kinds built later (services named by tracks, a
      # resource's conversions): reported, not dropped.
      def self.cross_check(defs)
        out = []
        defs[:enhancement]&.each_value do |t|
          (Array(t["services"]) + Array(t["tiers"]).flat_map { |x| Array(x["services"]) }).uniq.each do |s|
            out << "enhancement #{t.id}: unknown advancement_service #{s}" unless defs[:adv_service]&.key?(s)
          end
          (t["prereq"] || {}).each_key { |p| out << "enhancement #{t.id}: prereq names unknown enhancement #{p}" unless defs[:enhancement].key?(p) }
        end
        defs[:adv_resource]&.each_value do |r|
          (r["conversions"] || {}).each_key { |to| out << "advancement_resource #{r.id}: conversions names unknown #{to}" unless defs[:adv_resource].key?(to) }
          if r["overflow_to"] && !defs[:adv_resource].key?(r["overflow_to"])
            out << "advancement_resource #{r.id}: overflow_to names unknown #{r['overflow_to']}"
          end
        end
        out
      end

      # -- tiers and formulas ----------------------------------------------------------------

      # The tiers of a track with their level ranges: inline tiers or the
      # schema's; levels_per_tier fills ranges left open.
      def track_tiers(t)
        @tier_cache ||= {}
        key = [@defs.version, t.id]
        return @tier_cache[key] if @tier_cache.key?(key)

        @tier_cache.clear if @tier_cache.size > 2000
        schema = t["schema"] && @defs.adv_schema(t["schema"])
        raw = Array(t["tiers"] || schema&.[]("tiers"))
        per = (t["levels_per_tier"] || schema&.[]("levels_per_tier")).to_i
        nxt = 1
        tiers = raw.each_with_index.map do |tier, i|
          lo = (tier["min"] || nxt).to_i
          hi = (tier["max"] || (per.positive? ? lo + per - 1 : (raw[i + 1] && raw[i + 1]["min"] ? raw[i + 1]["min"].to_i - 1 : 1_000_000))).to_i
          nxt = hi + 1
          tier.merge("index" => i + 1, "min" => lo, "max" => hi, "name" => tier["name"] || "Tier #{i + 1}")
        end
        @tier_cache[key] = tiers.freeze
      end

      def track_max(t)
        schema = t["schema"] && @defs.adv_schema(t["schema"])
        m = t["max_level"] || schema&.[]("max_level")
        return m.to_i if m

        tiers = track_tiers(t)
        tiers.empty? || tiers.last["max"] >= 1_000_000 ? 1 : tiers.last["max"]
      end

      def tier_for(t, level) = track_tiers(t).find { |x| level.between?(x["min"], x["max"]) }

      def new_style?(t) = Gear.new_style_track?(t)

      def formula_vars(t, item, level, current = nil)
        tier = tier_for(t, level)
        v = item && view(item)
        { "level" => level, "current" => current || [level - 1, 0].max, "tier" => tier ? tier["index"] : 0,
          "tier_level" => tier ? level - tier["min"] + 1 : level, "quality" => v ? v.quality_rank : 0,
          "rarity" => v && v.rarity ? (v.rarity["rank"] || 0) : 0, "points" => 0 }
      end

      def formula(f, vars, ctx = {}) = Formula.eval(f, vars, rules: formula_rules, ctx: ctx.merge(api: api))

      # -- equipment attribute scaling -----------------------------------------------------------

      # The attribute modifiers an item's levels give: [{path:, op:, value:,
      # create:}] (derive: from:, factor:). A value is per level, summed
      # over the levels reached (multipliers multiplied), each level's
      # contribution times its tier's "scale"; with "total": true the
      # formula is the total at the item's level. A tier's own attributes
      # count only the levels inside that tier. `fv` is the view being
      # built (for "if" filters); nothing here reads a finished view.
      def attribute_mods(enh, fv, item)
        # (depends on the definitions, the item's prototype and overrides —
        # what the "if" filters and formulas read — and its levels: the same
        # answer for every rebuild until one of those changes)
        # (a copy, never the item's own hashes: they change in place)
        key = [@defs.version, item.proto_id, ItemData.get(item)["o"]&.hash, enh.to_a]
        m = (@attr_memo ||= {})
        hit = m[key]
        return hit if hit

        m.clear if m.size > 5000
        m[key] = build_attribute_mods(enh, fv, item).freeze
      end

      def build_attribute_mods(enh, fv, item)
        out = []
        enh.each do |tid, lvl|
          t = @defs.enhancement(tid) or next
          lvl = lvl.to_i
          next unless lvl.positive?

          list = Array(t["attributes"]).map { |a| [a, nil] }
          track_tiers(t).each { |tr| Array(tr["attributes"]).each { |a| list << [a, tr] } }
          next if list.empty?

          list.each do |a, tr|
            next if a["if"] && !filter_match?(a["if"], fv)

            levels = tr ? (tr["min"]..[lvl, tr["max"]].min).to_a : (1..lvl).to_a
            next if levels.empty?

            op = (a["op"] || "percent").to_s
            if op == "derive"
              out << { path: a["path"], op: op, from: a["from"], factor: (a["factor"] || 1).to_f, create: a["create"] == true }
              next
            end
            ctx = { item: item, track: tid }
            begin
              val = if a["total"]
                      formula(a["value"], scaling_vars(t, lvl, fv), ctx)
                    else
                      vals = levels.map do |l|
                        x = formula(a["value"], scaling_vars(t, l, fv), ctx)
                        tr ? x : x * (tier_for(t, l)&.[]("scale") || 1.0).to_f
                      end
                      op == "mult" ? vals.reduce(1.0) { |p, x| p * x } : vals.sum
                    end
              raise ValidationError, "gave #{val}" unless val.finite?
            rescue ValidationError => e
              # (a modifier that can't be computed is left out: one bad
              # formula must never stop the item from being looked at)
              warn_formula("#{tid} #{a['path']}", e.message)
              next
            end
            out << { path: a["path"], op: op, value: val, create: a["create"] == true }
          end
        end
        out
      end

      def warn_formula(where, msg)
        w = (@formula_warned ||= {})
        return if w.key?(where)

        w.clear if w.size > 1000
        w[where] = true
        Log.warn("advancement: attribute #{where} left out: #{msg}")
      end

      def scaling_vars(t, level, fv)
        tier = tier_for(t, level)
        { "level" => level, "current" => level, "tier" => tier ? tier["index"] : 0, "tier_level" => tier ? level - tier["min"] + 1 : level,
          "quality" => fv.quality_rank, "rarity" => fv.rarity ? (fv.rarity["rank"] || 0) : 0, "points" => 0 }
      end

      # (base + adds) × (1 + percents / 100) × multipliers, once per
      # attribute: percentages add up with each other rather than
      # compounding, and every modifier applies to the base exactly once.
      def self.combine(base, mods)
        add = 0.0
        pct = 0.0
        mult = 1.0
        mods.each do |m|
          case m[:op]
          when "add" then add += m[:value]
          when "mult" then mult *= m[:value]
          else pct += m[:value]
          end
        end
        f = ->(x) { ((x.to_f + add) * (1 + pct / 100.0) * mult).round(4) }
        base.is_a?(Array) ? base.map { |x| x.is_a?(Numeric) ? f.(x) : x } : f.(base)
      end

      def self.scale_scalar(base, mods, path)
        own = mods.select { |m| m[:path] == path && m[:op] != "derive" }
        own.empty? ? base : combine(base, own)
      end

      # Applies modifiers to {"value", "weight", "weapon", "armor", ...}.
      # Wildcards ("armor.protection.*") reach only what the item already
      # has; a path that doesn't exist is created only by create: true. So
      # a sword never gains protection from a percentage. Derived
      # properties are computed last, from the scaled values (never from
      # other derived ones).
      def self.apply_attributes(tree, mods)
        groups = {}
        derives = []
        mods.each do |m|
          next derives << m if m[:op] == "derive"

          expand(tree, m[:path], m[:create]).each { |p| (groups[p] ||= []) << m }
        end
        groups.each do |p, list|
          cur = dig(tree, p)
          next unless cur.is_a?(Numeric) || (cur.is_a?(Array) && cur.all?(Numeric)) || (cur.nil? && list.any? { |m| m[:create] })

          put(tree, p, combine(cur || 0.0, list))
        end
        return tree if derives.empty?

        frozen = Gear.deep_copy(tree)
        derives.each do |m|
          src = dig(frozen, expand(frozen, m[:from], false).first || [])
          next unless src.is_a?(Numeric)

          expand(tree, m[:path], m[:create]).each do |p|
            cur = dig(tree, p)
            next if cur.nil? && !m[:create]
            next unless cur.nil? || cur.is_a?(Numeric)

            put(tree, p, (cur.to_f + src * m[:factor]).round(4))
          end
        end
        tree
      end

      # "weapon.damage" is every attack profile's damage.
      def self.expand(tree, path, create)
        parts = path.to_s.split(".")
        parts = %w[weapon profiles * damage] if parts == %w[weapon damage]
        parts = ["weapon", "profiles", "*", *parts.drop(1)] if parts.first == "weapon" && parts[1] && !%w[profiles damage].include?(parts[1]) && tree["weapon"].is_a?(Hash) && !tree["weapon"].key?(parts[1])
        out = [[]]
        parts.each do |seg|
          out = out.flat_map do |pre|
            node = pre.empty? ? tree : dig(tree, pre)
            if seg == "*"
              node.is_a?(Hash) ? node.keys.map { |k| pre + [k] } : []
            elsif node.is_a?(Hash) && (node.key?(seg) || create)
              [pre + [seg]]
            elsif node.nil? && create && !pre.empty?
              [pre + [seg]]
            else
              []
            end
          end
        end
        out
      end

      def self.dig(tree, path) = path.empty? ? tree : path.reduce(tree) { |n, k| n.is_a?(Hash) ? n[k] : nil }

      def self.put(tree, path, val)
        node = tree
        path[0..-2].each { |k| node = (node[k] ||= {}) }
        node[path.last] = val
      end

      # -- eligibility and requirements --------------------------------------------------------

      def item_adv(item) = view(item).gear_data&.[]("advancement") || {}

      def filter_match?(f, v, keys = nil)
        return true if f.nil? || f.empty?

        cats = Array(f["categories"])
        return false unless cats.empty? || !(cats & v.categories).empty?
        return false unless Array(f["tags"]).empty? || !(Array(f["tags"]) & v.tags).empty?
        return false unless Array(f["materials"]).empty? || !(Array(f["materials"]) & v.materials.values).empty?
        return false unless Array(f["rarities"]).empty? || Array(f["rarities"]).include?(v.rarity&.id)
        if (s = f["slots"]) && !Array(s).empty?
          ids = keys ? keys.map { |k| k.split(".").first } : v.slots.flatten
          return false if (Array(s) & ids).empty?
        end
        if (q = f["min_quality"] && @defs.quality(f["min_quality"]))
          return false if v.quality_rank < (q["rank"] || 0)
        end
        if (q = f["max_quality"] && @defs.quality(f["max_quality"]))
          return false if v.quality_rank > (q["rank"] || 0)
        end
        return false if f.key?("vehicle") && (f["vehicle"] ? v.gear_data["vehicle"].nil? : !v.gear_data["vehicle"].nil?)
        if (pr = f["props"]) # (1.0.0) {"edged": true} its property set, {"grade": 2} equal
          own = v.gear_data["props"] || {}
          return false unless pr.all? { |k, want| want == true ? ![nil, false].include?(own[k]) : own[k] == want }
        end

        true
      end

      # [ok, reason] for an item and a track (the item's own rules first).
      def eligible?(item, t)
        v = view(item)
        return [false, "#{item.name} can't be enhanced."] if v.gear_data["enhance"] == false

        adv = v.gear_data["advancement"] || {}
        return [false, "#{item.name} can't take #{t.name}."] if adv["tracks"] && !Array(adv["tracks"]).include?(t.id)
        return [false, "#{item.name} can't take #{t.name}."] if Array(adv["exclude"]).include?(t.id)
        if Gear.ascension_track?(t) && (own = v.gear_data["ascension"])
          return [false, "#{item.name} can't take #{t.name}."] if (own["tracks"] && !Array(own["tracks"]).include?(t.id)) || Array(own["exclude"]).include?(t.id)
        end
        if t["applies"] && (t["applies"] & v.categories).empty?
          return [false, "#{t.name} works on #{t['applies'].join(', ')}, not #{item.name}."]
        end
        return [false, "#{t.name} doesn't suit #{item.name}."] unless filter_match?(t["eligible"], v)

        [true, nil]
      end

      def tracks_for(item) = @defs.all(:enhancement).values.select { |t| eligible?(item, t).first }

      # The costs and odds of reaching the next level of a track:
      # {level, tier, materials (inputs), money {cur => n}, resources
      # {res => n}, costs {rpg res => n}, chance, on_failure, service}.
      def advancement_quote(actor, item, t, service: nil, provider: nil)
        cur = enhancement_level(item, t.id)
        lvl = cur + 1
        tier = tier_for(t, lvl)
        vars = formula_vars(t, item, lvl, cur)
        ctx = { item: item, actor: actor, track: t.id }
        # the track's materials by the tier's quantity formula (else the
        # track's), the tier's own by the tier's, a service's as they are
        scale = ->(f) { f ? formula(f, vars, ctx) : 1.0 }
        mult = scale.(tier&.[]("material_qty") || t["material_qty"])
        tmult = scale.(tier&.[]("material_qty"))
        qty = ->(inp, m) { inp.merge("qty" => [(inp["qty"] || 1) * m, 1].max.ceil) }
        materials = Array(t["materials"]).map { |i| qty.(i, mult) } + Array(tier&.[]("materials")).map { |i| qty.(i, tmult) } +
                    Array(service&.[]("materials")).map { |i| qty.(i, 1.0) }
        money = Hash.new(0)
        add_money = lambda do |h|
          (h || {}).each { |c, f| money[c] += formula(f, vars, ctx).ceil }
        end
        add_money.(t["money"])
        add_money.(tier&.[]("money"))
        # (1.0.0) the ascension tier entered at this level: its own costs
        asc = Gear.ascension_track?(t) ? ascension_quote_extra(t, lvl, vars, ctx) : nil
        if asc
          materials += asc["materials"]
          asc["money"].each { |c, n| money[c] += n }
        end
        # (a provider's fee: nobody charges themselves for their own work)
        add_money.(service&.[]("fee")) unless actor && provider.equal?(actor)
        money.delete_if { |_, n| n <= 0 }
        resources = Hash.new(0.0)
        [t["resources"], tier&.[]("resources")].each { |h| (h || {}).each { |r, f| resources[r] += formula(f, vars, ctx) } }
        asc&.[]("resources")&.each { |r, n| resources[r] += n }
        resources = resources.transform_values { |n| n.round(4) }.reject { |_, n| n <= 0 }
        chance = if tier&.[]("chance") then formula(tier["chance"], vars, ctx)
                 elsif t["chance_formula"] then formula(t["chance_formula"], vars, ctx)
                 else (t["chance"] || 1.0) + (t["chance_step"] || 0.0) * cur
                 end
        chance = (chance + service&.[]("chance_bonus").to_f).clamp(0.0, 1.0)
        { "track" => t.id, "level" => lvl, "current" => cur, "max" => track_max(t), "tier" => tier && tier.except("attributes"),
          "materials" => materials, "money" => money.to_h, "resources" => resources, "costs" => (t["costs"] || {}).transform_values(&:to_f),
          "chance" => chance.round(4), "on_failure" => tier&.[]("on_failure") || t["on_failure"] || "materials",
          "service" => service&.id }.merge(asc ? { "ascension" => asc.slice("tier", "name") } : {})
      end

      # What stops an advancement, if anything: [problems, quote, plan].
      def advancement_check(actor, item, t, service: nil, provider: nil)
        problems = []
        problems << "Enhancing is not possible in this game." unless policy("enhancement")
        problems << "You aren't carrying #{item.name}." unless carrier_of(item).equal?(actor)
        problems << "#{item.name} is being used for crafting." if ItemData.reserved(item)
        problems << "#{item.name} is already spoken for." if set_aside?(item)
        ok, why = eligible?(item, t)
        problems << why unless ok
        q = advancement_quote(actor, item, t, service: service, provider: provider)
        lvl = q["level"]
        problems << "#{item.name} is already at #{t.name} #{q['current']} (the most)." if q["current"] >= q["max"]
        if service && service["max_level"] && lvl > service["max_level"]
          problems << "#{service.name} goes no further than #{t.name} #{service['max_level']}."
        end
        v = view(item)
        uses = Gear.capacity_track?(t)
        if uses && v.used_capacity >= v.capacity && q["current"] < q["max"]
          problems << "#{item.name} can take no more enhancements (#{v.used_capacity}/#{v.capacity})."
        end
        tier = tier_for(t, lvl)
        [t["requires"], tier&.[]("requires"), service&.[]("requires")].compact.each do |c|
          met, w = Conditions.check(@engine, actor, c)
          problems << "You need #{w}." unless met
        end
        (t["prereq"] || {}).merge(tier&.[]("prereq") || {}).each do |other, need|
          o = @defs.enhancement(other)
          have = enhancement_level(item, other)
          problems << "#{item.name} needs #{o ? o.name : other} #{need.to_i} first (it has #{have})." if have < need.to_i
        end
        needed = Array(t["services"]) | Array(tier&.[]("services"))
        if (t["service_required"] || tier&.[]("service_required") || !Array(tier&.[]("services")).empty?) && service.nil?
          problems << "#{t.name}#{tier ? " (#{tier['name']})" : ''} needs someone who offers #{needed.empty? ? 'it' : needed.map { |s| @defs.adv_service(s)&.name || s }.join(' or ')}."
        end
        if service && !needed.empty? && !needed.include?(service.id)
          problems << "#{service.name} can't do #{tier ? tier['name'] : t.name}; it needs #{needed.map { |s| @defs.adv_service(s)&.name || s }.join(' or ')}."
        end
        q["resources"].each do |res, n|
          have = resource_available(actor, item, res)
          r = @defs.adv_resource(res)
          problems << "You need #{fmt_res(n)} #{r ? r.name : res} (you have #{fmt_res(have)})." if have + 1e-9 < n
        end
        problems.concat(ascension_problems(actor, item, t, q)) if Gear.ascension_track?(t)
        problems.concat(enchantment_problems(item, t, q))
        r = Def.new(:recipe, "adv_#{t.id}", { "name" => t.name, "inputs" => q["materials"], "tools" => t["tools"],
                                              "station" => provider_station?(provider) ? nil : t["station"], "costs" => q["costs"],
                                              "money" => q["money"], "outputs" => [] }, "advancement")
        pl = plan(actor, r, inventory: actor.items.reject { |i| i.equal?(item) })
        problems.concat(pl.problems)
        [problems.uniq, q, pl]
      end

      def provider_station?(provider) = provider.is_a?(Item)

      # Goods an open economy unit has set aside (to be spent when it commits).
      def set_aside?(item) = item.instance_variable_get(:@value_moved) == true

      def fmt_res(n) = (n.to_f == n.to_f.round ? n.to_i.to_s : n.to_f.round(2).to_s)

      # -- services ------------------------------------------------------------------------------

      # Services here that offer a track: [[service, provider], ...] where
      # the provider is an NPC, a station item, or the actor (qualified).
      def services_for(actor, t)
        out = []
        @defs.all(:adv_service).each_value do |s|
          next unless Array(s["tracks"]).include?(t.id)

          room = actor.room
          if room
            room.contents.each do |e|
              out << [s, e] if e.is_a?(Mobile) && e.proto_id && Array(s["npcs"]).include?(e.proto_id)
            end
            stations = (room.contents.grep(Item) + actor.items).select do |i|
              st = gear?(i) && view(i).station
              st && Array(s["stations"]).include?(st["type"])
            end
            stations.each { |i| out << [s, i] }
          end
          out << [s, actor] if s["performer"] && Conditions.met?(@engine, actor, s["performer"])
        end
        out
      end

      def find_service(actor, t, name = nil)
        list = services_for(actor, t)
        return list.first if name.nil? || name.to_s.strip.empty?

        w = name.to_s.downcase.strip
        list.find { |s, p| s.id == w || s.name.downcase.start_with?(w) || (p.respond_to?(:matches?) && p.matches?(w)) }
      end

      # Where a service's fee goes: the NPC's shop; otherwise (a station)
      # it leaves the economy. A player doing their own work pays none.
      def fee_payee(provider, _actor)
        eco = @engine.economy
        provider.is_a?(Mobile) && (shop = shop_of(provider)) ? eco.merchant_account(shop) : nil
      end

      # -- advancing -------------------------------------------------------------------------------

      # Advances an item one level along a track. Immediate (a track with a
      # duration still runs as a 0.13 crafting job). All of it happens in
      # one economy unit, or none of it. Returns {"outcome", "level", ...}.
      def advance(actor, item, track_id, service: nil, seed: nil, by: nil, op: nil)
        # (an operation id already carried out changes nothing, whatever the
        # item has become since: the shared entry point checks it)
        if op && (prev = operation_result(op, item))
          return prev.merge("duplicate" => true)
        end

        t = track!(track_id)
        service = service.id if service.is_a?(Def)
        svc, provider = service.is_a?(Array) ? service : (service ? find_service(actor, t, service) : nil)
        raise ValidationError, "Nobody here offers #{service} for #{t.name}." if service && !svc
        svc, provider = find_service(actor, t) if svc.nil? && needs_service?(t, enhancement_level(item, t.id) + 1)
        problems, = advancement_check(actor, item, t, service: svc, provider: provider)
        raise ValidationError, problems.first unless problems.empty?
        return legacy_enhance(actor, item, t, seed: seed, by: by) if t["duration"].to_f.positive?

        eco = @engine.economy
        result = nil
        eco.atomic do
          item = split_for_advance(item)
          problems, q, pl = advancement_check(actor, item, t, service: svc, provider: provider)
          raise ValidationError, problems.first unless problems.empty?

          rng = Random.new((seed || job_seed).to_i)
          success = rng.rand < q["chance"]
          consume = success || q["on_failure"] != "none"
          guard_item(item)
          # (what was really used, kept with an ascended item for reversion)
          taken = pl.takes.flat_map { |_, chosen| chosen.map { |i, n, _| [i.proto_id, n] } }.group_by(&:first).map { |p, l| [p, l.sum(&:last)] }
          if consume
            pl.takes.each { |_, chosen| chosen.each { |i, n, _| eco.set_aside(i, n) } }
            spend_resources(actor, item, q["resources"], reason: "#{t.id} #{q['level']}")
            q["costs"].each do |res, n|
              rpg.consume(actor, res, n)
              eco.on_rollback { YamiMUD.best_effort("advancement: rpg refund") { rpg.restore(actor, res, n) } }
            end
          end
          payee = fee_payee(provider, actor)
          q["money"].each do |cur, n|
            eco.charge(actor, cur, n, to: payee, sink: "advancement", by: actor, meta: { "item" => item.proto_id, "track" => t.id })
          end
          pl.tools.each_value { |tool| guard_item(tool) && degrade(tool, (view(tool).tool["wear"] || 1).to_f) if tool && view(tool).max_durability }
          result = success ? level_up(actor, item, t, q, svc, provider, by, taken: taken) : level_failed(actor, item, t, q, by)
          note_operation!(item, op, result.merge("kind" => Gear.ascension_track?(t) ? "ascend" : "advance"))
        end
        @stats[:"advance_#{result['outcome'] == 'success' ? 'success' : 'failure'}"] += 1
        result
      end

      def track!(id)
        @defs.enhancement(id) || @defs.find(:enhancement, id) or raise ValidationError, "There is no enhancement #{id}."
      end

      def needs_service?(t, level)
        tier = tier_for(t, level)
        t["service_required"] || tier&.[]("service_required") || !Array(tier&.[]("services")).empty?
      end

      # One item of a stack is advanced on its own (a different item from
      # then on: different state never stacks).
      # (the stack is guarded before it shrinks, and the part removed if the
      # unit fails: undo runs newest first, so the part goes, then the stack
      # gets its old quantity back)
      def split_for_advance(item)
        return item if ItemData.qty(item) <= 1

        guard_item(item)
        part = split_stack(item, 1)
        @engine.economy.on_rollback { world.destroy(part) if part.world }
        part
      end

      # The item's own state comes back as it was if the unit fails.
      def guard_item(item)
        eco = @engine.economy
        return true unless eco.in_unit? && item

        frame = eco.guard_frame
        return true if frame[:guarded].key?(item)

        frame[:guarded][item] = true
        snap = item.gear ? Gear.deep_copy(item.gear) : nil
        eco.on_rollback do
          next unless item.world || item.location

          item.gear = snap && Gear.deep_copy(snap)
          item.gear_changed!
          item.world&.mark_dirty(item)
          YamiMUD.best_effort("advancement: rollback refresh") { item_changed(item) }
        end
        true
      end

      def level_up(actor, item, t, q, svc, provider, by, taken: [])
        lvl = q["level"]
        tier_before = tier_for(t, q["current"])
        tier_now = tier_for(t, lvl)
        asc = Gear.ascension_track?(t)
        result = { "outcome" => "success", "level" => lvl, "track" => t.id, "item" => item.id, "tier" => tier_now&.[]("index") }
        result["tier"] = ascension_tier_at(t, lvl) if asc
        change_item(item, history: ["enhanced", "#{t.id} #{lvl} by #{actor.name}#{" at #{svc.id}" if svc}"]) do |g|
          (g["enh"] ||= {})[t.id] = lvl
          (g["o"] ||= {})["rarity"] = t["rarity"] if t["rarity"]
          note_ascension_paid(g, t, lvl, q, taken) if asc
        end
        eco = @engine.economy
        new_tier = tier_now && tier_before && tier_before["index"] != tier_now["index"] # (not the first tier, at level 1)
        eco.after_commit do
          actor.send_text("{green}#{item.name}: #{t.name} #{lvl}.{x}")
          actor.send_text("{bgreen}#{item.name} reaches #{tier_now['name']}.{x}") if new_tier
          events.publish(:item_enhanced, actor: actor, item: item, enhancement: t.id, level: lvl, success: true, outcome: "success")
          events.publish(:equipment_advanced, actor: actor, item: item, track: t.id, level: lvl, tier: tier_now&.[]("index"),
                                              service: svc&.id, provider: provider_id(provider), quote: q)
          events.publish(:advancement_tier_reached, actor: actor, item: item, track: t.id, tier: tier_now["index"], name: tier_now["name"], level: lvl) if new_tier
          ascension_events(actor, item, t, q, result, svc, provider) if asc
          Log.audit("GEAR advance #{item.id} #{t.id} #{lvl} by #{by}") if by
        end
        result
      end

      def level_failed(actor, item, t, q, by)
        outcome = failure_consequence_quiet(item, t, q)
        if Gear.ascension_track?(t) && outcome == "level_down"
          ItemData.change(item) { |g| (g.dig("asc", "paid", t.id) || {}).delete_if { |l, _| l.to_i > q["current"] - 1 } }
        end
        eco = @engine.economy
        msg = case outcome
              when "damaged" then "{yellow}The work goes wrong and #{item.name} is damaged.{x}"
              when "level_down" then "{yellow}The work goes wrong: #{item.name} loses some of its #{t.name.downcase}.{x}"
              when "destroyed" then "{red}#{item.name} is destroyed!{x}"
              else "{yellow}The work fails#{q['on_failure'] == 'materials' ? ', and the materials are lost' : ''}.{x}"
              end
        lvl_now = outcome == "destroyed" ? 0 : enhancement_level(item, t.id)
        eco.after_commit do
          actor.send_text(msg)
          events.publish(:item_enhanced, actor: actor, item: item, enhancement: t.id, level: lvl_now, success: false, outcome: outcome)
          events.publish(:advancement_failed, actor: actor, item: item, track: t.id, level: lvl_now, outcome: outcome, quote: q)
          if Gear.ascension_track?(t) && q["ascension"]
            events.publish(:ascension_failed, actor: actor, item: item, track: t.id, tier: q["ascension"]["tier"], name: q["ascension"]["name"],
                                              level: lvl_now, outcome: outcome, quote: q)
          end
          Log.audit("GEAR advance #{item.id} #{t.id} #{outcome} by #{by}") if by
        end
        { "outcome" => outcome, "level" => lvl_now, "track" => t.id, "item" => item.id }
      end

      # The failure's consequence inside the unit (messages come after).
      def failure_consequence_quiet(item, t, q)
        lvl = q["current"]
        case q["on_failure"]
        when "durability"
          degrade(item, (view(item).max_durability || 0) * (t["durability_loss"] || 10).to_f / 100.0)
          "damaged"
        when "level_down"
          return "failed" if lvl.zero?

          change_item(item, history: ["enhancement lost", "#{t.id} #{lvl}"]) do |g|
            lvl > 1 ? g["enh"][t.id] = lvl - 1 : g["enh"]&.delete(t.id)
          end
          "level_down"
        when "destroy"
          return "failed" if view(item).no_destroy

          @engine.economy.set_aside(item, ItemData.qty(item))
          "destroyed"
        else "failed"
        end
      end

      def provider_id(p)
        case p
        when nil then nil
        when Character then p.name
        else p.respond_to?(:id) ? p.id : p.to_s
        end
      end

      # A track with a duration: the 0.13 crafting job (formulas evaluated
      # now into its fixed costs).
      def legacy_enhance(actor, item, t, seed: nil, by: nil)
        enhance_job(actor, item, t, seed: seed, by: by)
      end

      # -- progression resources ------------------------------------------------------------------

      def resource!(id)
        @defs.adv_resource(id) || @defs.find(:adv_resource, id) or raise ValidationError, "There is no #{id} here (no such advancement resource)."
      end

      def resource_holder?(h) = h.is_a?(Item) || Gear.holder?(h)

      def balances(holder)
        holder.is_a?(Item) ? (ItemData.get(holder)["advr"] || {}) : (holder.craft_data["advr"] || {})
      end

      def resource_balance(holder, res) = balances(holder)[res.to_s].to_f

      # How much of a resource a holder can hold (nil: no limit; 0: none).
      def resource_capacity(holder, res)
        r = @defs.adv_resource(res)
        if holder.is_a?(Item)
          store = item_adv(holder)["store"] || {}
          (store[res.to_s] || store["*"] || 0).to_f
        else
          r && r["capacity"] ? r["capacity"].to_f : nil
        end
      end

      # What an advancement can draw on: the item's own store, then the actor's balance.
      def resource_available(actor, item, res) = (item ? resource_balance(item, res) : 0.0) + resource_balance(actor, res)

      def write_balance(holder, res, value)
        guard_holder(holder)
        if holder.is_a?(Item)
          ItemData.change(holder) do |g|
            h = (g["advr"] ||= {})
            value.positive? ? h[res] = value.round(4) : h.delete(res)
          end
          item_changed(holder)
        else
          h = (holder.craft_data["advr"] ||= {})
          value.positive? ? h[res] = value.round(4) : h.delete(res)
          holder.craft_data.delete("advr") if h.empty?
          world.mark_dirty(holder)
        end
      end

      def guard_holder(holder)
        return guard_item(holder) if holder.is_a?(Item)

        eco = @engine.economy
        return unless eco.in_unit?

        frame = eco.guard_frame
        return if frame[:guarded].key?(holder.craft_data)

        frame[:guarded][holder.craft_data] = true
        snap = holder.craft_data["advr"] && Gear.deep_copy(holder.craft_data["advr"])
        eco.on_rollback do
          snap ? holder.craft_data["advr"] = Gear.deep_copy(snap) : holder.craft_data.delete("advr")
          world&.mark_dirty(holder)
        end
      end

      # Adds a resource to a holder, by its capacity and overflow rule.
      # Returns the amount actually stored (the rest is refused or lost by
      # the rule). Inside a unit if one is open; otherwise its own.
      def deposit_resource(holder, res, amount, source: "admin", by: nil, quiet: false, chain: [])
        r = resource!(res)
        amount = amount.to_f
        check_amount!(amount)

        stored = 0.0
        @engine.economy.atomic do
          if r["requires"] && Gear.holder?(holder) && !Conditions.met?(@engine, holder, r["requires"])
            raise ValidationError, "#{holder.name} can't hold #{r.name}."
          end
          cap = resource_capacity(holder, r.id)
          raise ValidationError, "#{holder.name} can't hold #{r.name}." if cap&.zero?

          have = resource_balance(holder, r.id)
          room = cap ? [cap - have, 0.0].max : Float::INFINITY
          fits = [amount, room].min
          over = amount - fits
          if over.positive?
            rule = r["overflow"] || "refuse"
            # (an overflow converts once along a chain: never back into a
            # resource it came from, which could go round for ever)
            rule = "refuse" if rule == "convert" && (chain.include?(r["overflow_to"]) || chain.include?(r.id))
            case rule
            when "refuse" then raise ValidationError, "#{holder.name} can hold only #{fmt_res(room)} more #{r.name}."
            when "convert"
              to = @defs.adv_resource(r["overflow_to"]) or raise ValidationError, "#{r.name} has nowhere to overflow."
              rate = (r["conversions"] || {})[to.id] || 1.0
              if (over * rate).positive?
                stored += deposit_resource(holder, to.id, over * rate, source: "overflow:#{r.id}", by: by, quiet: true, chain: chain + [r.id])
              end
            end
          end
          if fits.positive?
            write_balance(holder, r.id, have + fits)
            stored += fits
            publish_after(:advancement_resource_stored, holder: holder, resource: r.id, amount: fits, source: source.to_s, by: by,
                                                        overflow: over.positive? ? (r["overflow"] || "refuse") : nil)
          end
        end
        stored
      end

      def withdraw_resource(holder, res, amount, reason: "use", by: nil)
        r = resource!(res)
        amount = amount.to_f
        check_amount!(amount)

        @engine.economy.atomic do
          have = resource_balance(holder, r.id)
          raise ValidationError, "#{holder.name} has only #{fmt_res(have)} #{r.name}." if have + 1e-9 < amount

          write_balance(holder, r.id, [have - amount, 0.0].max)
          publish_after(:advancement_resource_consumed, holder: holder, resource: r.id, amount: amount, reason: reason.to_s, by: by)
        end
        amount
      end

      # An advancement's resource costs: the item's own store first, then
      # the actor's balance.
      def spend_resources(actor, item, costs, reason:)
        costs.each do |res, n|
          left = n.to_f
          from_item = [resource_balance(item, res), left].min
          if from_item.positive?
            withdraw_resource(item, res, from_item, reason: reason)
            left -= from_item
          end
          withdraw_resource(actor, res, left, reason: reason) if left > 1e-9
        end
      end

      # Moves a resource between holders (the actor, items they carry).
      def transfer_resource(actor, from, to, res, amount, by: nil)
        r = resource!(res)
        raise ValidationError, "#{r.name} can't be moved." if r["transferable"] == false
        raise ValidationError, "From and to are the same." if from.equal?(to)

        [from, to].each do |h|
          next if h.equal?(actor)
          raise ValidationError, "You aren't carrying #{h.name}." unless h.is_a?(Item) && carrier_of(h).equal?(actor)
          raise ValidationError, "#{h.name} is being used for crafting." if ItemData.reserved(h)
          raise ValidationError, "#{h.name} is already spoken for." if set_aside?(h)
        end
        moved = 0.0
        @engine.economy.atomic do
          withdraw_resource(from, r.id, amount, reason: "transfer", by: by)
          moved = deposit_resource(to, r.id, amount, source: "transfer", by: by)
          raise ValidationError, "#{to.name} can't take that much #{r.name}." if moved + 1e-9 < amount && (r["overflow"] || "refuse") == "refuse"
        end
        moved
      end

      # Turns one resource into another at its conversion rate.
      def convert_resource(holder, from_res, to_res, amount, by: nil)
        a = resource!(from_res)
        b = resource!(to_res)
        rate = (a["conversions"] || {})[b.id] or raise ValidationError, "#{a.name} can't be turned into #{b.name}."
        got = 0.0
        @engine.economy.atomic do
          withdraw_resource(holder, a.id, amount, reason: "conversion", by: by)
          got = deposit_resource(holder, b.id, amount * rate.to_f, source: "conversion:#{a.id}", by: by)
        end
        got
      end

      # Optional: experience (an RPG resource the game names) into a
      # progression resource, at the resource's rate.
      def convert_experience(actor, res, amount, by: nil)
        r = resource!(res)
        x = r["experience"] or raise ValidationError, "Experience can't be turned into #{r.name} in this game."
        amount = amount.to_f
        raise ValidationError, "Convert at least #{x['min']}." if x["min"] && amount < x["min"].to_f
        raise ValidationError, "Amounts must be above 0." unless amount.positive?

        have = rpg.resource_value(actor, x["resource"]).to_f
        raise ValidationError, "You have only #{fmt_res(have)} #{x['resource']}." if have + 1e-9 < amount

        got = 0.0
        @engine.economy.atomic do
          rpg.consume(actor, x["resource"], amount)
          @engine.economy.on_rollback { YamiMUD.best_effort("advancement: xp refund") { rpg.restore(actor, x["resource"], amount) } }
          got = deposit_resource(actor, r.id, amount * x["rate"].to_f, source: "experience", by: by)
        end
        got
      end

      # A consumable that grants resources: one unit used up, its grants
      # stored (in the actor, or an item they carry).
      def absorb(actor, item, into: nil, by: nil)
        grants = item_adv(item)["grants"]
        raise ValidationError, "#{item.name} holds nothing to absorb." if grants.nil? || grants.empty?
        raise ValidationError, "You aren't carrying #{item.name}." unless carrier_of(item).equal?(actor)
        raise ValidationError, "#{item.name} is being used for crafting." if ItemData.reserved(item) || ItemData.worn?(item)
        raise ValidationError, "#{item.name} is already spoken for." if set_aside?(item)

        into ||= actor
        out = {}
        @engine.economy.atomic do
          @engine.economy.set_aside(item, 1)
          grants.each { |res, n| out[res] = deposit_resource(into, res, n.to_f, source: "item:#{item.proto_id}", by: by) }
        end
        out
      end

      # Combat rewards, quests, crafting, salvage, services, the
      # environment: a resource given by the game (API for packs).
      def award_resource(holder, res, amount, source:, by: nil)
        r = resource!(res)
        if r["sources"] && !Array(r["sources"]).include?(source.to_s.split(":").first)
          raise ValidationError, "#{r.name} doesn't come from #{source}."
        end
        deposit_resource(holder, r.id, amount, source: source, by: by)
      end

      MAX_AMOUNT = 1e12

      def check_amount!(amount)
        return if amount.is_a?(Float) && amount.finite? && amount.positive? && amount <= MAX_AMOUNT

        raise ValidationError, "Amounts must be above 0 and at most #{MAX_AMOUNT.to_i}."
      end

      def publish_after(event, **payload)
        @engine.economy.after_commit { events.publish(event, **payload) }
      end

      # -- transfer --------------------------------------------------------------------------------

      def transfer_check(actor, src, dst, t)
        rules = t["transfer"]
        problems = []
        # (1.0.0) ascension is the item's own: what it cost is recorded with it
        problems << "#{t.name} can't be moved to another item." if Gear.ascension_track?(t)
        problems << "#{t.name} can't be transferred." if rules.nil? || rules["allowed"] == false
        rules ||= {}
        problems << "Choose two different items." if src.equal?(dst)
        [src, dst].each do |i|
          problems << "You aren't carrying #{i.name}." unless carrier_of(i).equal?(actor)
          problems << "#{i.name} is being used for crafting." if ItemData.reserved(i)
          problems << "#{i.name} is already spoken for." if set_aside?(i)
          problems << "#{i.name} can't take part in a transfer." if item_adv(i)["transfer"] == false
        end
        have = enhancement_level(src, t.id)
        problems << "#{src.name} has no #{t.name}." if have.zero?
        ok, why = eligible?(dst, t)
        problems << why unless ok
        vs = view(src)
        vd = view(dst)
        compatible = case (c = rules["compatible"] || "same_category")
                     when "any" then true
                     when "same_proto" then src.proto_id == dst.proto_id
                     when "same_category" then vs.category == vd.category
                     when Hash then filter_match?(c, vs) && filter_match?(c, vd)
                     end
        problems << "#{src.name} and #{dst.name} aren't compatible for #{t.name}." unless compatible
        case rules["bound"] || "same_owner"
        when "refuse"
          problems << "Bound items can't transfer #{t.name}." if ItemData.bound(src) || ItemData.bound(dst)
        when "same_owner"
          [src, dst].each do |i|
            b = ItemData.bound(i)
            next unless b

            mine = case b["mode"]
                   when "character" then b["id"].to_s.casecmp?(actor.name)
                   when "account" then actor.respond_to?(:account_name) && b["id"].to_s.casecmp?(actor.account_name.to_s)
                   else false
                   end
            problems << "#{i.name} is bound to someone else." unless mine
          end
        end
        if rules["ownership"] == "owner"
          [src, dst].each { |i| problems << "#{i.name} must be bound to you." unless ItemData.bound(i) }
        end
        problems
      end

      def transfer_quote(src, dst, t)
        rules = t["transfer"] || {}
        have = enhancement_level(src, t.id)
        moved = rules["max_levels"] ? [have, rules["max_levels"].to_i].min : have
        loss = rules["level_loss"].to_f
        loss = (moved * loss).floor if loss.positive? && loss < 1 # (a share)
        gained = [moved - loss.to_i, 0].max
        dst_now = enhancement_level(dst, t.id)
        dst_new = [dst_now + gained, track_max(t)].min
        vars = { "level" => moved, "current" => dst_now, "tier" => tier_for(t, dst_new)&.[]("index") || 0, "tier_level" => moved,
                 "quality" => view(dst).quality_rank, "rarity" => 0, "points" => 0 }
        fee = (rules["fee"] || {}).to_h { |c, f| [c, formula(f, vars, { item: dst, track: t.id }).ceil] }.reject { |_, n| n <= 0 }
        { "track" => t.id, "from" => have, "moved" => moved, "lost" => moved - gained, "to_before" => dst_now, "to_after" => dst_new,
          "wasted" => dst_now + gained - dst_new, "fee" => fee, "resources" => rules["resources"] == true,
          "resource_loss" => rules["resource_loss"].to_f, "destroy_source" => rules["destroy_source"] == true }
      end

      def transfer_advancement(actor, src, dst, track_id, by: nil)
        t = track!(track_id)
        problems = transfer_check(actor, src, dst, t)
        raise ValidationError, problems.first unless problems.empty?

        q = transfer_quote(src, dst, t)
        eco = @engine.economy
        eco.atomic do
          src = split_for_advance(src)
          dst = split_for_advance(dst)
          guard_item(src)
          guard_item(dst)
          q["fee"].each { |cur, n| eco.charge(actor, cur, n, sink: "advancement_transfer", by: actor, meta: { "track" => t.id }) }
          left = q["from"] - q["moved"]
          change_item(src, history: ["advancement transferred", "#{t.id} #{q['moved']} to #{dst.id}"]) do |g|
            left.positive? ? g["enh"][t.id] = left : g["enh"]&.delete(t.id)
          end
          change_item(dst, history: ["advancement received", "#{t.id} #{q['to_after']} from #{src.id}"]) do |g|
            q["to_after"].positive? ? (g["enh"] ||= {})[t.id] = q["to_after"] : g["enh"]&.delete(t.id) # (all of it lost on the way)
          end
          if q["resources"]
            # (into the new item if it can hold them, else to the owner)
            balances(src).dup.each do |res, n|
              withdraw_resource(src, res, n, reason: "transfer", by: by)
              keep = n * (1.0 - q["resource_loss"])
              target = resource_capacity(dst, res).to_f.positive? ? dst : actor
              deposit_resource(target, res, keep, source: "transfer", by: by) if keep.positive?
            end
          end
          eco.set_aside(src, ItemData.qty(src)) if q["destroy_source"]
          eco.after_commit do
            events.publish(:advancement_transferred, actor: actor, from: src, to: dst, track: t.id, quote: q)
            Log.audit("GEAR transfer #{t.id} #{src.id} -> #{dst.id} by #{by}") if by
          end
        end
        q
      end

      # -- lifecycle ---------------------------------------------------------------------------------

      # An item that just broke: each track's on_break rule.
      def advancement_broke(item)
        (ItemData.get(item)["enh"] || {}).each do |tid, lvl|
          t = @defs.enhancement(tid) or next
          rule = (t["lifecycle"] || {})["on_break"] || "keep"
          next if rule == "keep"

          change_item(item, history: ["enhancement lost", "#{tid} broken"]) do |g|
            if rule == "reset" || lvl <= 1 then g["enh"]&.delete(tid)
            else g["enh"][tid] = lvl - 1
            end
          end
        end
      end

      # Before an item is salvaged: its stored resources go to the salvager
      # (times the resource's salvage share), and each track may give back
      # a share of the resources its levels cost.
      def salvage_advancement(actor, item)
        back = Hash.new(0.0)
        balances(item).each do |res, n|
          r = @defs.adv_resource(res) or next
          back[res] += n * (r["salvage"] || 1.0)
        end
        (ItemData.get(item)["enh"] || {}).each do |tid, lvl|
          t = @defs.enhancement(tid) or next
          share = (t["lifecycle"] || {})["salvage_refund"].to_f
          next unless share.positive?

          (1..lvl).each do |l|
            vars = formula_vars(t, item, l, l - 1)
            tier = tier_for(t, l)
            [t["resources"], tier&.[]("resources")].each { |h| (h || {}).each { |r, f| back[r] += formula(f, vars, { item: item, track: tid }) * share } }
          end
        end
        back.each do |res, n|
          next unless n.positive?

          YamiMUD.best_effort("advancement: salvage refund") do
            r = @defs.adv_resource(res)
            cap = resource_capacity(actor, res)
            room = cap ? [cap - resource_balance(actor, res), 0].max : n
            amt = (r && r["overflow"] == "refuse") ? [n, room].min : n
            deposit_resource(actor, res, amt, source: "salvage") if amt.positive?
          end
        end
        back
      end

      # Turns an item into another prototype (reforging into something
      # else, an evolving weapon). Tracks follow on_transform (keep, if the
      # new item can take them; reset); stored resources move if it can
      # store them, else go to the actor.
      def transform_item(actor, item, proto_id, by: nil)
        raise ValidationError, "No such item prototype #{proto_id}." unless world.prototype(proto_id)
        raise ValidationError, "#{item.name} is being used for crafting." if ItemData.reserved(item)
        raise ValidationError, "#{item.name} is worn; remove it first." if ItemData.worn?(item)

        fresh = nil
        eco = @engine.economy
        eco.atomic do
          holder = item.location
          fresh = world.spawn(proto_id, into: holder, spawned_by: "transform")
          eco.on_rollback { world.destroy(fresh) if fresh.world }
          old = ItemData.get(item)
          keep = {}
          (old["enh"] || {}).each do |tid, lvl|
            t = @defs.enhancement(tid) or next
            next if (t["lifecycle"] || {})["on_transform"] == "reset"
            next unless eligible?(fresh, t).first

            keep[tid] = [lvl, track_max(t)].min
          end
          change_item(fresh, history: ["transformed", "from #{item.proto_id} #{item.id}"]) do |g|
            g["enh"] = keep unless keep.empty?
            g["own"] = old["own"] if old["own"]
            # (1.0.0) an ascension kept is kept whole: its record and specializations
            kept_asc = keep.keys.select { |tid| Gear.ascension_track?(@defs.enhancement(tid)) }
            unless kept_asc.empty?
              rec = Gear.deep_copy(old["asc"] || {})
              rec["paid"] = (rec["paid"] || {}).slice(*kept_asc)
              g["asc"] = rec unless rec.compact.empty?
              g["spec"] = Gear.deep_copy(old["spec"]) if old["spec"]
            end
          end
          prune_specializations!(actor, fresh, reason: "transformed") # (what no longer suits the new item)
          balances(item).each do |res, n|
            target = resource_capacity(fresh, res).to_f.positive? ? fresh : actor
            withdraw_resource(item, res, n, reason: "transform", by: by)
            deposit_resource(target, res, n, source: "transform", by: by)
          end
          eco.set_aside(item, ItemData.qty(item))
          eco.after_commit { Log.audit("GEAR transform #{item.id} -> #{fresh.id} (#{proto_id}) by #{by}") if by }
        end
        fresh
      end

      # -- inspection --------------------------------------------------------------------------------

      def advancement_summary(item)
        (ItemData.get(item)["enh"] || {}).filter_map do |tid, lvl|
          t = @defs.enhancement(tid) or next
          tier = tier_for(t, lvl)
          { "track" => tid, "name" => t.name, "level" => lvl, "max" => track_max(t), "tier" => tier&.[]("name"), "tier_index" => tier&.[]("index") }
        end
      end

      # The item as it is and as it would be one level on (attributes,
      # modifiers, value), from a throwaway copy that is never in the world.
      def advancement_preview(item, t, levels: 1)
        before = view(item)
        copy = Item.from_h(item.to_h.merge("id" => "i-adv-preview"))
        ItemData.change(copy) { |g| (g["enh"] ||= {})[t.id] = [enhancement_level(item, t.id) + levels, track_max(t)].min }
        after = (@builder ||= ViewBuilder.new(self, @defs)).build(copy, item.proto_id && world&.prototype(item.proto_id)&.data || {})
        { "before" => preview_attrs(before), "after" => preview_attrs(after) }
      end

      def preview_attrs(v)
        { "level" => v.enhancements, "durability" => v.max_durability, "value" => v.value, "weight" => v.weight, "capacity" => v.capacity,
          "armor" => v.armor && v.armor.slice("protection", "resist"), "weapon" => v.weapon && v.weapon["profiles"]&.transform_values { |p| p.slice("damage", "accuracy", "crit") },
          "shield" => v.shield, "props" => v.props, "vehicle" => v.gear_data["vehicle"], "mods" => v.mods.map { |m| m.slice("stat", "resource", "op", "value", "label") } }
      end
    end
  end
end
