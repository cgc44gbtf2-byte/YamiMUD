# frozen_string_literal: true

module YamiMUD
  module Construction
    # What structures do (mixed into Construction::System). Docs:
    # docs/CONSTRUCTION.md#functions, #utilities.
    #
    # A blueprint's `functions` give its structure work to do. The engine
    # carries out the built-in ones (BUILTIN_FUNCTIONS) through the systems
    # that already exist: room flags and properties are what crafting,
    # businesses, vehicles and the rest read, so a workshop is a crafting
    # station and a market hall is business premises; storage is the
    # property's own on a property. Any other name is a pack's
    # construction_function hook. Functions stop while a structure is in
    # ruins or lacks a utility it needs, and start again when it doesn't.
    #
    # Utilities (optional): structures produce, consume and store named
    # utilities; those of one owner in one network share them. A world
    # that declares none has none.
    module Functions
      def functions_of(st) = blueprint_for(st)&.[]("functions") || {}
      def structure_flags(st) = Array(functions_of(st)["flags"]).map(&:to_s)
      def powered?(st) = Array(st["unpowered"]).empty?
      def working?(st) = operational?(st) && powered?(st)

      # Puts a structure's standing functions in place (flags, properties,
      # storage, headquarters). Only what it sets itself is remembered, so
      # a flag a builder gave the room is never taken away.
      def apply_functions!(st, bp = blueprint_for(st))
        return unless bp && working?(st)

        fns = bp["functions"] || {}
        rooms = working_rooms(st)
        set = (st["fn_flags"] ||= {})
        Array(fns["flags"]).map(&:to_s).each do |f|
          rooms.each do |r|
            next if r.flag?(f)

            guard_room!(r)
            r.set_flag(f)
            (set[r.id] ||= []) << f
            r.area&.room_changed(r)
          end
        end
        pset = (st["fn_props"] ||= {})
        (fns["props"] || {}).each do |k, v|
          rooms.each do |r|
            next unless r[k.to_s].nil?

            r[k.to_s] = v
            (pset[r.id] ||= []) << k.to_s
            r.area&.room_changed(r)
          end
        end
        if (cap = fns.dig("storage", "capacity").to_i).positive? && st["fn_storage"].to_i.zero?
          if (p = property_of(st))
            props.guard_estate!(p)
            p.st["storage_bonus"] = p.st["storage_bonus"].to_i + cap
            props.dirty!(p)
          end
          st["fn_storage"] = cap
        end
        if fns["headquarters"] && (fid = faction_owner(st)) && (f = warfare.faction(fid)) && (r = rooms.first)
          st["hq_was"] = f["hq"] unless st.key?("hq_was")
          f["hq"] = r.id
          warfare.faction_dirty!(f)
        end
        st["functions_on"] = true
        structure_dirty!(st)
      end

      def faction_owner(st)
        return nil unless warfare.active?

        ref = owners_of(st).find { |r| r.start_with?("faction:") }
        ref&.delete_prefix("faction:")
      end

      # Takes them away again (ruin, no power, an upgrade, removal).
      # `forget`: for good (personnel go too).
      def suspend_functions!(st, forget: false)
        (st["fn_flags"] || {}).each do |rid, flags|
          r = world.room(rid) or next
          guard_room!(r)
          flags.each { |f| r.clear_flag(f) }
          r.area&.room_changed(r)
        end
        st["fn_flags"] = {}
        (st["fn_props"] || {}).each do |rid, keys|
          r = world.room(rid) or next
          keys.each { |k| r[k] = nil }
          r.area&.room_changed(r)
        end
        st["fn_props"] = {}
        if (cap = st["fn_storage"].to_i).positive?
          if (p = property_of(st))
            props.guard_estate!(p)
            p.st["storage_bonus"] = [p.st["storage_bonus"].to_i - cap, 0].max
            props.dirty!(p)
          end
          st["fn_storage"] = 0
        end
        if st.key?("hq_was") && (fid = faction_owner(st)) && (f = warfare.faction(fid))
          f["hq"] = st["hq_was"] if working_rooms(st).any? { |r| r.id == f["hq"] }
          f.delete("hq") if f["hq"].nil?
          warfare.faction_dirty!(f)
          st.delete("hq_was")
        end
        st["functions_on"] = false
        remove_personnel!(st) if forget
        structure_dirty!(st)
      end

      # A pack's functions hear what happens to their structures.
      def function_event(st, event, data)
        hooks = @defs.hooks[:functions]
        return if hooks.empty?

        functions_of(st).each do |name, cfg|
          hook = hooks[name] or next
          guarded("construction_function #{name}") { hook.call(structure_view(st), event, data.merge("config" => cfg), api) }
        end
      end

      # A named facility level at a room (research, or any `facility`
      # kind): the highest among the working structures there.
      def facility_level(room, kind)
        structures_near(room).filter_map do |st|
          next unless working?(st)

          fns = functions_of(st)
          kind.to_s == "research" && fns["research"] ? fns.dig("research", "level").to_f : fns.dig("facility", kind.to_s)&.to_f
        end.max || 0.0
      end

      # -- what runs with time -------------------------------------------------------------------

      def functions_tick!(st, bp, dt)
        fns = bp["functions"] or return
        on = working?(st)
        if on && !st["functions_on"]
          apply_functions!(st, bp)
        elsif !on && st["functions_on"]
          suspend_functions!(st)
        end
        return unless on

        healing_tick!(st, fns["healing"]) if fns["healing"]
        production_tick!(st, fns["production"]) if fns["production"]
        personnel_tick!(st, fns["housing"]) if fns["housing"]
        function_event(st, "tick", { "dt" => dt })
      end

      def healing_tick!(st, cfg)
        every = (cfg["every"] || policy("tick")).to_f
        return if st["heal_at"].to_f > now

        st["heal_at"] = (now + every).round(3)
        rpg = @engine.rpg
        working_rooms(st).each do |room|
          room.characters.each do |c|
            next unless can?(c, st, "use")

            res = (cfg["resource"] || YamiMUD.best_effort("construction: vital") { @engine.combat.vital_id(c) }).to_s
            next if res.empty?

            YamiMUD.best_effort("construction: healing") { rpg.restore(c, res, cfg["amount"].to_f, reason: :structure) }
          end
        end
      end

      # Goods made over time, kept for collection (up to `max`); inputs
      # come from the structure's stock.
      def production_tick!(st, cfg)
        every = cfg["every"].to_f
        st["prod_at"] ||= (now + every).round
        n = 0
        item = cfg["item"].to_s
        max = (cfg["max"] || 1).to_i
        while st["prod_at"].to_f <= now && n < policy("max_catchup").to_i
          st["prod_at"] = (st["prod_at"].to_f + every).round
          n += 1
          out = (st["output"] ||= {})
          next if out[item].to_i >= max

          inputs = (cfg["inputs"] || {}).to_h { |ref, q| [ref.to_s, q.to_i] }
          if inputs.any? { |ref, q| (st["stock"] || {})[ref].to_i < q }
            st["starved"] = true
            next
          end
          inputs.each { |ref, q| st["stock"][ref] -= q }
          st.delete("starved")
          made = [(cfg["count"] || 1).to_i, max - out[item].to_i].min
          out[item] = out[item].to_i + made
          publish(:construction_produced, structure: st["id"], item: item, count: made, stored: out[item])
        end
        st["prod_at"] = (now + every).round if st["prod_at"].to_f <= now
        structure_dirty!(st) if n.positive?
      end

      # Hands a structure's produce to c.
      def collect!(c, st)
        active!
        at_structure!(c, st)
        require!(c, st, "collect")
        out = (st["output"] || {}).select { |_, n| n.to_i.positive? }
        raise ValidationError, "#{st['name']} has nothing to collect." if out.empty?

        take = out.transform_values { |n| [n.to_i, 200].min }
        take.each { |ref, n| world.spawn_allowed!(ref, n) }
        unit(st) do
          take.each { |ref, n| st["output"][ref] = st["output"][ref].to_i - n }
          after_commit { take.each { |ref, n| n.times { world.spawn(ref, into: c, spawned_by: "construction_produce") } } }
          publish(:construction_collected, structure: st["id"], by: c, items: take)
        end
        touch_structure!(c, st)
        take
      end

      # NPC personnel housed by a structure: kept at their number.
      def personnel_tick!(st, cfg)
        ids = Array(st["personnel"]).select { |id| world.find(id) }
        want = (cfg["count"] || 1).to_i
        if ids.size < want && st["personnel_at"].to_f <= now && world.prototype(cfg["proto"].to_s)
          room = (cfg["room"] && world.room((st["room_keys"] || {})[cfg["room"].to_s].to_s)) || working_rooms(st).first
          if room && world.spawn_allowed?(cfg["proto"].to_s)
            npc = world.spawn(cfg["proto"].to_s, into: room, spawned_by: "construction")
            npc["structure"] = st["id"]
            ids << npc.id
            st["personnel_at"] = (now + (cfg["respawn_seconds"] || 300).to_f).round
          end
        end
        return if ids == Array(st["personnel"])

        st["personnel"] = ids
        structure_dirty!(st)
      end

      def remove_personnel!(st)
        ids = Array(st["personnel"])
        st["personnel"] = []
        after_commit { ids.each { |id| (e = world.find(id)) && !e.is_a?(Character) && world.destroy(e) } }
      end

      # Storage of a structure that is not on a property: how many items
      # may lie in its rooms.
      def storage_used(st)
        rooms_of(st).sum { |r| r.items.count { |i| !i.flag?("no_take") } }
      end

      # -- utilities -------------------------------------------------------------------------------

      def utilities_of(st) = blueprint_for(st)&.[]("utilities")

      def network_key(st)
        case policy("utility_scope").to_s
        when "owner" then "o|#{st['owner']}"
        when "property" then st["property"] ? "p|#{st['property']}" : "s|#{st['site']}|#{st['owner']}"
        else "a|#{st['site'].to_s.split(':').first}|#{st['owner']}"
        end
      end

      def networks
        @networks ||= structures.select { |st| utilities_of(st) }.group_by { |st| network_key(st) }
      end

      # Each network shares what its structures make: consumers are served
      # in priority order from production, then from what is stored; the
      # rest go without until there is enough.
      def utilities_tick!(dt)
        return if @defs.all(:utility).empty?

        hours = dt / 3600.0
        stores = (@state["utilities"] ||= {})
        networks.each do |key, list|
          bank = (stores[key] ||= {})
          short = Hash.new { |h, k| h[k] = [] }
          @defs.ids(:utility).each do |u|
            makers = list.select { |st| operational?(st) && powered?(st) }
            rate = makers.sum { |st| utilities_of(st).dig("produces", u).to_f }
            cap = list.sum { |st| operational?(st) ? utilities_of(st).dig("stores", u).to_f : 0.0 }
            users = list.select { |st| operational?(st) && utilities_of(st).dig("consumes", u).to_f.positive? }
                        .sort_by { |st| [-utilities_of(st)["priority"].to_i, st["id"]] }
            stored = [bank[u].to_f, cap].min
            left = rate
            users.each do |st|
              need = utilities_of(st).dig("consumes", u).to_f
              if left >= need
                left -= need
              elsif hours.positive? && stored >= (need - left) * hours
                stored -= (need - left) * hours
                left = 0.0
              else
                short[st["id"]] << u
              end
            end
            stored = [stored + (left * hours), cap].min
            stored.positive? ? bank[u] = stored.round(4) : bank.delete(u)
          end
          list.each do |st|
            now_short = short[st["id"]]
            next if Array(st["unpowered"]) == now_short

            st["unpowered"] = now_short
            structure_dirty!(st)
            publish(:construction_utility_changed, structure: st["id"], short: now_short)
          end
        end
        stores.delete_if { |k, v| v.empty? || !networks.key?(k) }
        state_dirty!
      end

      def network_status(st)
        key = network_key(st)
        list = networks[key] || []
        @defs.ids(:utility).filter_map do |u|
          made = list.sum { |x| operational?(x) && powered?(x) ? utilities_of(x).dig("produces", u).to_f : 0.0 }
          used = list.sum { |x| operational?(x) ? utilities_of(x).dig("consumes", u).to_f : 0.0 }
          cap = list.sum { |x| operational?(x) ? utilities_of(x).dig("stores", u).to_f : 0.0 }
          next if made.zero? && used.zero? && cap.zero?

          { "utility" => u, "name" => @defs.utility(u).name, "unit" => @defs.utility(u)["unit"], "produced" => made, "consumed" => used,
            "stored" => (@state.dig("utilities", key, u) || 0).to_f.round(2), "capacity" => cap }
        end
      end
    end
  end
end
