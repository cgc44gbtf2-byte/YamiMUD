# frozen_string_literal: true

module YamiMUD
  module Extraction
    # Regeneration and environmental effects (mixed into Extraction::System).
    #
    # Nothing ticks per deposit. A deposit's state keeps when it was last
    # worked out (t); whoever looks at it next (a survey, an extraction, a
    # machine, the Studio) settles it: the time since is turned into
    # regrowth by its model, at the factors in force then (season, weather,
    # conditions, a pack's regen_rule), at most up to its capacity and
    # policy max_elapsed_hours. A restart changes nothing: the time is
    # wall-clock, saved, never in the future, and with downtime_regen off
    # the time the game was down doesn't count (Store#load_states!).
    #
    # Models (regen.model):
    #   none          never regrows
    #   continuous    rate units an hour
    #   interval      amount units every `every` seconds
    #   percent       percent of capacity every `every` seconds
    #   seasonal      rate an hour times the season's multiplier (seasons:)
    #   environmental rate an hour times weather and condition multipliers
    #   assisted      only restoring activities (replanting...) add
    #   conditional   rate an hour while requires holds (or a regen_rule says so)
    # Any model also takes seasons:, weather:, conditions: multipliers,
    # delay: (seconds after the last extraction before regrowth starts) and
    # max: (regrows only up to this share of capacity).
    module Regen
      def regen_spec(dep) = dep["regen"] || {}
      def regen_model(dep) = (regen_spec(dep)["model"] || "continuous").to_s

      def regrows?(dep)
        return false unless dep.renewable?
        return false if dep.exhausted?

        !%w[none assisted].include?(regen_model(dep)) && regen_spec(dep).any?
      end

      # Brings a deposit up to now. Returns the units regrown.
      def settle(dep, at: now)
        s = state!(dep)
        start = s.t
        return 0.0 unless at > start

        s.t = at
        return 0.0 unless regrows?(dep)

        r = regen_spec(dep)
        # (regrowth starts `delay` seconds after the last extraction)
        start = [start, s.lx.to_f + r["delay"].to_f].max if r["delay"].to_f.positive?
        dt = [at - start, policy("max_elapsed_hours").to_f * 3600].min
        return 0.0 unless dt.positive?

        factor = regen_factor(dep, r)
        add = case regen_model(dep)
              when "interval", "percent"
                every = r["every"].to_f
                total = s.c + dt
                steps = (total / every).floor
                s.c = total - (steps * every)
                per = regen_model(dep) == "percent" ? dep.capacity * r["percent"].to_f / 100.0 : r["amount"].to_f
                steps * per * factor
              else
                r["rate"].to_f * dt / 3600.0 * factor
              end
        cap = dep.capacity * (r["max"] || 1.0).to_f
        add = [[add, cap - s.q].min, 0.0].max
        add *= (1.0 - (s.deg * 0.5)) if s.deg.positive? && add.positive?
        return 0.0 unless add.positive?

        was = s.q
        s.q += add
        s.in += add
        recover(dep, s, add)
        dirty_deposit!(dep)
        publish(:deposit_regenerated, deposit: dep.id, amount: add, quantity: s.q) if s.q >= dep.capacity && was < dep.capacity
        environment_effects(dep)
        add
      end

      # The multiplier of regrowth now: season, weather, conditions, rule.
      def regen_factor(dep, r = regen_spec(dep))
        room = room_of(dep) || area_room(dep)
        f = 1.0
        env = @engine.environment
        if env && room
          season = YamiMUD.best_effort("extraction: season") { env.season(room) }
          weather = YamiMUD.best_effort("extraction: weather") { env.weather(room) }
          if r["seasons"].is_a?(Hash)
            f *= (r["seasons"][season.to_s] || (regen_model(dep) == "seasonal" ? 0 : 1)).to_f
          end
          f *= (r["weather"][weather.to_s] || (regen_model(dep) == "environmental" && !r["conditions"] ? 0 : 1)).to_f if r["weather"].is_a?(Hash)
          if r["conditions"].is_a?(Hash)
            conds = YamiMUD.best_effort("extraction: conditions") { env.conditions(room) } || {}
            r["conditions"].each { |name, m| f *= m.to_f if conds.key?(name.to_s) }
          end
        end
        if regen_model(dep) == "conditional"
          ok = true
          ok &&= Gear::Conditions.met?(@engine, nil, r["requires"], room: room) if r["requires"] && room
          f *= 0 unless ok
        end
        if (rule = r["rule"]) && (hook = @defs.hooks[:regen_rules][rule.to_s])
          m = guarded("regen_rule #{rule}") { hook.call(dep, room, api) }
          f *= m.to_f if m.is_a?(Numeric) && m.finite? && m >= 0
        end
        f.clamp(0.0, 1000.0)
      end

      # A room to judge an area deposit's surroundings by (its first room).
      def area_room(dep)
        return nil unless dep.area_key

        world.areas[dep.area_key]&.rooms&.values&.first
      end

      # Regrowth heals degradation in proportion (a fully regrown deposit is
      # as good as new).
      def recover(dep, s, add)
        return unless s.deg.positive? && dep.capacity.positive?

        s.deg = [s.deg - (add / dep.capacity), 0.0].max
      end

      # -- environmental effects ----------------------------------------------------------------

      # Effects in force follow the share left: each effect starts when the
      # deposit falls below its `below` and ends above its clear_above
      # (default: twice below, at most 1). An effect sets an environment
      # condition (deforested, polluted, dry...) on the room or the area,
      # which other deposits' regen and environment can react to.
      def environment_effects(dep)
        list = Array(dep["effects"])
        return if list.empty?

        s = state!(dep)
        frac = dep.fraction
        list.each_with_index do |e, i|
          key = e["condition"] ? e["condition"].to_s : "decline:#{i}"
          on = s.fx.include?(key)
          clear_at = (e["clear_above"] || [e["below"].to_f * 2, 1.0].min).to_f
          if !on && frac < e["below"].to_f
            s.fx << key
            apply_effect(dep, e, true)
            dirty_deposit!(dep)
          elsif on && frac >= clear_at
            s.fx.delete(key)
            apply_effect(dep, e, false)
            dirty_deposit!(dep)
          end
        end
      end

      def apply_effect(dep, e, on)
        if e["condition"] && (env = @engine.environment)
          scope = effect_scope(dep, e)
          if scope
            YamiMUD.best_effort("extraction: environment effect") do
              on ? env.set_condition(scope, e["condition"].to_s, (e["intensity"] || 50).to_i) : env.clear_condition(scope, e["condition"].to_s)
            end
          end
        end
        if on && e["message"] && (room = room_of(dep))
          room.broadcast(e["message"].to_s)
        end
        publish(:deposit_environment_changed, deposit: dep.id, effect: e["condition"] || "quality_decline", on: on)
      end

      def effect_scope(dep, e)
        if e["scope"].to_s == "area"
          key = dep.area_key || room_of(dep)&.area&.key
          key && "area:#{key}"
        else
          room = room_of(dep) || area_room(dep)
          room && "room:#{room.id}"
        end
      end

      # How much an effect in force lowers quality (quality_decline steps).
      def decline_steps(dep)
        s = dep.state or return 0.0
        Array(dep["effects"]).each_with_index.sum do |e, i|
          key = e["condition"] ? e["condition"].to_s : "decline:#{i}"
          s.fx.include?(key) ? e["quality_decline"].to_f : 0.0
        end
      end
    end
  end
end
