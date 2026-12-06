# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Live previews for the Studio's vehicle and mount designers (mixed into
    # System). Everything is computed from prototype data and definitions:
    # nothing is spawned, registered or saved, so a preview never touches
    # the world (and works on draft prototypes and draft definitions).
    module Designer
      MOD_OPS = %w[add percent multiply].freeze

      # `proto`: a prototype id or a prototype's data (a draft).
      # `components`: {slot => item prototype id} to install (on top of the
      # prototype's own "equip"); `weapons`: item prototype ids to check
      # for compatibility; `controller`: statistics of a would-be pilot
      # ({"reflexes" => 40}) for what the control policy lets through.
      def preview(proto, components: {}, weapons: nil, controller: {}, defs: @defs)
        data = proto.is_a?(Hash) ? proto : world.prototype(proto.to_s)&.data
        raise ValidationError, "There is no prototype #{proto}." unless data

        raw = data["vehicle"] or raise ValidationError, "That prototype is not a mount or vehicle (no \"vehicle\" field)."
        sp = build_spec_with(raw, defs)
        problems = []
        layout = layout_counts(data["layout"])
        installed = []
        free = layout.dup
        Array(data["equip"]).each do |ref|
          d = item_data(ref)
          slot = d && first_fit(d, free)
          next unless slot

          free[slot] -= 1
          installed << [slot, ref, d]
        end
        (components || {}).each do |slot, ref|
          d = item_data(ref)
          unless d
            problems << "#{ref}: no such item prototype"
            next
          end
          sid = slot.to_s.split(".").first
          why = slot_problem(sid, d, free)
          if why
            problems << "#{ref} at #{sid}: #{why}"
            next
          end
          free[sid] -= 1
          installed << [sid, ref, d]
        end

        stats = preview_stats(data, installed)
        resources = preview_resources(data)
        eng = preview_engineering(sp, installed, defs)
        problems << "power: draw #{eng['total_draw']} exceeds output #{eng['power']}" if eng["total_draw"] > eng["power"] + 1e-9
        problems << "heat: #{eng['heat']} per tick against cooling #{eng['cooling']}" if eng["heat"] > eng["cooling"] && sp["power"]
        cat = defs.category(sp["category"])
        problems << "unknown vehicle_category #{sp['category']}" if sp["category"] && !cat
        %w[movement interior sensors power control damage autonomy behavior].each do |k|
          next unless sp[k]

          problems << "unknown #{KINDS[KIND_OF_FIELD[k]][:record]} #{sp[k]}" unless defs.get(KIND_OF_FIELD[k], sp[k])
        end

        {
          "name" => data["name"], "category" => sp["category"], "nature" => sp["nature"], "scale" => sp["scale"],
          "scale_rank" => defs.scale(sp["scale"])&.[]("rank").to_i,
          "statistics" => stats, "resources" => resources,
          "positions" => sp["positions"].to_h do |pid, p|
            role = defs.role(p["role"])
            [pid, { "name" => p["name"] || role&.name || pid, "role" => p["role"], "seats" => p["seats"] || 1,
                    "controls" => role&.[]("controls") == true, "capabilities" => Array(role&.[]("capabilities")) | Array(p["commands"]),
                    "protection" => p["protection"], "room" => p["room"], "weapons" => p["weapons"] }.compact]
          end,
          "components" => installed.map { |slot, ref, d| { "slot" => slot, "item" => ref, "name" => world.prototype(ref)&.name, "kind" => d.dig("vehicle", "kind") } },
          "free_slots" => free.select { |_, n| n.positive? },
          "engineering" => eng,
          "power" => preview_power(sp, defs),
          "movement" => preview_movement(sp, stats, defs),
          "armor" => preview_armor(sp, stats, resources, eng, defs),
          "weapons" => preview_weapons(layout, installed, weapons),
          "control" => preview_control(sp, stats, controller, defs),
          "cargo" => eng["cargo_capacity"],
          "interior" => (int = defs.interior(sp["interior"])) ? { "rooms" => int["rooms"].keys, "bays" => int["bays"] || {} } : nil,
          "problems" => problems
        }.compact
      end

      KIND_OF_FIELD = { "movement" => :movement, "interior" => :interior, "sensors" => :sensors, "power" => :power,
                        "control" => :control, "damage" => :damage, "autonomy" => :autonomy, "behavior" => :behavior }.freeze

      private

      def build_spec_with(raw, defs)
        h = raw.dup
        cat = defs.category(h["category"])
        h["nature"] ||= cat&.[]("nature") || "mechanical"
        h["scale"] ||= cat&.[]("scale") || defs.policy["scale"]["default"]
        h["positions"] = { "rider" => { "role" => "rider" } } if h["positions"].nil? || h["positions"].empty?
        h
      end

      def item_data(ref) = world.prototype(ref.to_s)&.data&.[]("gear")

      def layout_counts(lid)
        return {} unless gear.enabled? && lid

        gear.defs.layout_slots(lid).to_h { |sid, n| [sid.to_s, n.to_i] }
      rescue StandardError
        {}
      end

      def first_fit(d, free) = Array(d["slots"]).flatten.map(&:to_s).find { |sid| slot_problem(sid, d, free).nil? }

      def slot_problem(sid, d, free)
        return "the frame has no #{sid} slot" unless free.key?(sid)
        return "every #{sid} slot is taken" unless free[sid].positive?
        return "it doesn't go in #{sid}" unless Array(d["slots"]).flatten.map(&:to_s).include?(sid)

        s = gear.defs.slot(sid) or return nil
        acc = Array(s["accepts"])
        kind = d.dig("vehicle", "kind").to_s
        return "#{sid} takes #{acc.join(', ')}" unless acc.empty? || acc.include?(kind) || acc.include?(d["category"].to_s)
        if s["size"] && (sz = d.dig("vehicle", "size")) && SIZES.index(sz.to_s).to_i > SIZES.index(s["size"].to_s).to_i
          return "too big for a #{s['size']} hardpoint"
        end

        nil
      end

      def preview_stats(data, installed)
        return {} unless rpg.enabled?

        base = {}
        if (prof = data["stat_profile"] && rpg.defs.profile(data["stat_profile"]))
          prof.stats.each { |sid, start| base[sid] = (start || rpg.defs.stat(sid)&.start).to_f }
        end
        (data["stats"] || {}).each { |sid, n| base[sid.to_s] = n.to_f if rpg.defs.stat(sid) }
        add = Hash.new(0.0)
        pct = Hash.new(0.0)
        mul = Hash.new(1.0)
        installed.each do |_, _, d|
          Array(d["mods"]).each do |m|
            sid = (m["stat"] || m[:stat]).to_s
            next unless base.key?(sid)

            case (m["op"] || m[:op]).to_s
            when "add" then add[sid] += (m["value"] || m[:value]).to_f
            when "percent" then pct[sid] += (m["value"] || m[:value]).to_f
            when "multiply" then mul[sid] *= (m["value"] || m[:value]).to_f
            end
          end
        end
        base.to_h do |sid, n|
          st = rpg.defs.stat(sid)
          eff = ((n + add[sid]) * (1.0 + (pct[sid] / 100.0)) * mul[sid])
          eff = eff.clamp(st.min.to_f, st.max.to_f) if st
          [sid, { "base" => n.round(2), "effective" => eff.round(2), "name" => st&.name }]
        end
      end

      def preview_resources(data)
        return {} unless rpg.resources?

        out = {}
        if (prof = data["stat_profile"] && rpg.defs.profile(data["stat_profile"]))
          prof.resources.each do |rid, v|
            d = rpg.defs.resource(rid) or next
            out[rid] = (v.is_a?(Hash) ? v["max"] : v) || d.max
          end
        end
        (data["resources"] || {}).each { |rid, v| out[rid.to_s] = v.is_a?(Hash) ? v["max"] || out[rid.to_s] : v }
        out.transform_values { |x| x.is_a?(Numeric) ? x.to_f.round(2) : x }
      end

      def preview_engineering(sp, installed, defs)
        list = installed.map { |slot, _, d| [slot, d["vehicle"] || {}] }
        pd = defs.power(sp["power"])
        draw = Hash.new(0.0)
        list.each { |slot, d| draw[d["channel"] || gear.defs.slot(slot)&.[]("channel") || "systems"] += d["draw"].to_f }
        {
          "mass" => (sp["mass"].to_f + list.sum { |_, d| d["mass"].to_f }).round(2),
          "power" => (pd&.[]("base").to_f + list.sum { |_, d| d["power"].to_f }).round(2),
          "draw" => draw.transform_values { |x| x.round(2) }, "total_draw" => draw.values.sum.round(2),
          "heat" => list.sum { |_, d| d["heat"].to_f }.round(2), "cooling" => list.sum { |_, d| d["cooling"].to_f }.round(2),
          "cargo_capacity" => (sp["cargo"].to_f + list.sum { |_, d| d["cargo"].to_f }).round(2),
          "thrust" => list.sum { |_, d| d["thrust"].to_f }.round(2), "protection" => list.sum { |_, d| d["protection"].to_f }.round(3),
          "shield" => list.sum { |_, d| d["shield"].to_f }.round(2)
        }
      end

      def preview_power(sp, defs)
        pd = defs.power(sp["power"]) or return nil
        { "system" => pd.id, "resource" => pd["resource"], "channels" => Array(pd["channels"]), "allocation" => pd["default"] || {},
          "overheat" => pd["overheat"], "shutdown" => pd["shutdown"] }.compact
      end

      def preview_movement(sp, stats, defs)
        md = defs.movement(sp["movement"]) or return {}
        w = md["stats"] || {}
        mob = 1.0
        if !w.empty? && (ws = w.values.sum(&:to_f)).positive?
          total = w.sum { |k, x| stats.dig(k.to_s, "effective").to_f * x.to_f }
          mob = ((total / ws) / 20.0).clamp(0.1, 5.0)
        end
        mp = defs.policy["movement"]
        (md["modes"] || {}).to_h do |mid, m|
          mode = defs.mode(mid)
          full = ((m["time"] || mp["time"]).to_f / [mob * (mode&.[]("speed") || 1).to_f, 0.02].max)
          [mid, { "name" => mode&.name, "medium" => mode&.[]("medium"), "seconds_per_room" => full.clamp(mp["min_seconds"].to_f, mp["max_seconds"].to_f).round(2),
                  "cost_per_room" => m["cost"] || {}, "terrains" => Array(mode&.[]("terrains")), "denied" => Array(mode&.[]("deny")),
                  "indoors" => mode&.[]("indoors") == true, "default" => md["default"] == mid }]
        end
      end

      # Damage from a person-scale weapon, and from one of its own scale:
      # the scale policy's numbers (never immunity unless it says so).
      def preview_armor(sp, stats, resources, eng, defs)
        rank = defs.scale(sp["scale"])&.[]("rank").to_i
        human = defs.scale(defs.policy["scale"]["default"])&.[]("rank").to_i
        pol = defs.policy["scale"]
        diff = rank - human
        f = if diff.positive?
              pol["immune_ranks"].to_i.positive? && diff >= pol["immune_ranks"].to_i ? 0.0 : [pol["down"].to_f**diff, pol["min_factor"].to_f].max
            else
              pol["up"].to_f**(-diff)
            end
        vital = sp["vital"] || (%w[biological hybrid].include?(sp["nature"]) ? "health" : defs.policy["vital"])
        dmg = defs.damage(sp["damage"])
        { "vital" => vital, "vital_max" => resources[vital], "structural_durability" => stats.dig("structural_durability", "effective"),
          "protection" => eng["protection"], "shield" => eng["shield"], "personal_weapon_factor" => f.round(4),
          "parts" => (dmg&.[]("parts") || {}).transform_values { |p| Array(p["effects"]).map { |e| e.slice("below", "disable", "weapons", "mobility", "state", "leak") } } }
      end

      def preview_weapons(layout, installed, weapons)
        refs = weapons || world.prototype_ids.select { |id| (g = item_data(id)) && g["weapon"] && g["vehicle"] }
        free = layout.dup
        installed.each { |slot, *| free[slot] -= 1 if free[slot] }
        Array(refs).first(200).to_h do |ref|
          d = item_data(ref)
          next [ref, { "fits" => [], "why" => "no such item" }] unless d

          fits = layout.keys.select { |sid| slot_problem(sid, d, layout).nil? }
          [ref, { "name" => world.prototype(ref)&.name, "fits" => fits, "free" => fits.select { |s| free[s].to_i.positive? },
                  "size" => d.dig("vehicle", "size"), "draw" => d.dig("vehicle", "draw") }.compact]
        end
      end

      def preview_control(sp, stats, controller, defs)
        cp = defs.control(sp["control"]) or return nil
        (cp["stats"] || {}).to_h do |combat_stat, weights|
          own = 0.0
          pilot = 0.0
          weights.each do |k, w|
            if k.to_s.start_with?("controller.")
              pilot += (controller || {})[k.to_s.delete_prefix("controller.")].to_f * w.to_f
            else
              own += stats.dig(k.to_s, "effective").to_f * w.to_f
            end
          end
          [combat_stat, { "from_vehicle" => own.round(2), "from_controller" => pilot.round(2), "total" => (own + pilot).round(2), "weights" => weights }]
        end
      end
    end
  end
end
