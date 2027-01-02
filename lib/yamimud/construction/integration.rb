# frozen_string_literal: true

module YamiMUD
  module Construction
    # How construction reaches the other systems (mixed into
    # Construction::System).
    #
    #   movement   barriers (a wall or a closed gate on a way), private
    #              structures on open land (enter), rooms kept for a role;
    #              a structure on a property is the property's to guard
    #   doors      locking and unlocking: a key of the structure, or
    #              `manage`, counts as the key
    #   items      a warehouse on open land: its capacity, and `storage`
    #              to leave or take things there
    #   warfare    a military structure of a faction is an objective
    #              (Warfare#register_structure!): siege damage, repairs and
    #              captures flow both ways; a conquest changes who holds
    #              the objective, never who owns the structure, unless the
    #              blueprint or the policy says so
    #   sessions   an owner's login counts as being there (abandonment)
    #   rooms      a line under the room's title; Construction.* (GMCP)
    module Integration
      def subscribe!
        ev = @engine.events
        o = :construction
        ev.subscribe(:character_logout, owner: o) { |e| @cleared&.delete(e[:character]) }
        ev.subscribe(:before_move, owner: o, priority: -55) { |e| guarded("construction move") { on_move(e) } }
        ev.subscribe(:actor_entered, owner: o) { |e| guarded("construction entered") { on_entered(e) } }
        ev.subscribe(:before_door, owner: o, priority: -55) { |e| guarded("construction door") { on_door(e) } }
        ev.subscribe(:before_drop, owner: o, priority: -55) { |e| guarded("construction drop") { on_drop(e) } }
        ev.subscribe(:before_get, owner: o, priority: -55) { |e| guarded("construction get") { on_get(e) } }
        ev.subscribe(:character_login, owner: o) { |e| guarded("construction login") { on_login(e[:character]) } }
        ev.subscribe(:entity_destroyed, owner: o) { |e| guarded("construction destroyed") { on_destroyed(e[:entity]) } }
        %i[war_objective_damaged war_objective_repaired war_objective_fortified war_objective_state_changed].each do |name|
          ev.subscribe(name, owner: o) { |e| guarded("construction objective") { on_war_objective(e) } }
        end
        ev.subscribe(:war_objective_captured, owner: o) do |e|
          guarded("construction capture") do
            on_war_objective(e)
            on_war_capture(e)
          end
        end
        world.room_annotators << self unless world.room_annotators.include?(self)
      end

      def unsubscribe!
        @engine.events.unsubscribe_owner(:construction)
        world&.room_annotators&.delete(self)
      end

      # -- movement --------------------------------------------------------------------------------

      def barrier_refusal(c, from, dir)
        structures_on(from).each do |st|
          next unless st["work"] == "barrier" && barrier_exit?(st, from, dir)
          next if !operational?(st) || abandoned?(st)

          ex = from.exits[dir]
          # (only the way it was built on: one that leads to its other side)
          next unless ex && ex.to.to_s == (st["site"] == from.id ? st["target"] : st["site"]).to_s
          next if ex.door? # (a gate: its door decides, open or shut)
          next if can?(c, st, "enter")

          return "#{st['name']} bars the way."
        end
        nil
      end

      def entry_refusal(c, from, to)
        st = structure_at(to) or return nil
        inside = from && structure_at(from)&.[]("id") == st["id"]
        unless inside || property_of(st) || can?(c, st, "enter")
          publish(:construction_access_denied, structure: st["id"], actor: c, permission: "enter", room: to.id)
          return format(Access::DENIED["enter"], st["name"])
        end
        restricted_refusal(c, st, to)
      end

      def on_move(e)
        return if e.cancelled?

        c = e[:actor]
        return unless c.is_a?(Character)

        dir = e[:exit].respond_to?(:direction) ? e[:exit].direction.to_s : nil
        why = (dir && e[:from] && barrier_refusal(c, e[:from], dir)) || (e[:to] && entry_refusal(c, e[:from], e[:to]))
        if why
          e.cancel!(why)
        elsif e[:to] && structure_at(e[:to])
          (@cleared ||= {}.compare_by_identity)[c] = [e[:to].id, now]
        end
      end

      # An arrival nobody checked (a teleport, a summons) into a private
      # structure on open land is turned back to its site.
      def on_entered(e)
        c = e[:actor]
        room = e[:room]
        return unless c.is_a?(Character)

        mark = @cleared&.delete(c)
        st = structure_at(room)
        from = e[:from]
        if st && !property_of(st) && !(from && structure_at(from)&.[]("id") == st["id"])
          checked = mark && mark[0] == room.id && now - mark[1].to_f < 5
          if !checked && !can?(c, st, "enter") && (back = site_of(st)) && !back.equal?(room)
            world.move_actor(c, back, silent: true)
            tell(c, "#{format(Access::DENIED['enter'], st['name'])} You are turned back.")
            return
          end
          touch_structure!(c, st)
        end
        refresh_protocol(c)
      end

      def on_door(e)
        c = e[:actor]
        ex = e[:exit]
        room = e[:room]
        return unless c.is_a?(Character) && ex && room && !e.cancelled?

        st = structure(@door_idx["#{room.id}|#{ex.direction}"]) or return
        return if property_of(st)

        if %i[lock unlock].include?(e[:action].to_sym)
          e[:has_key] = true if valid_key?(c, st) || can?(c, st, "manage")
          return
        end
        return if st["work"] == "barrier" ? can?(c, st, "enter") || !ex.locked? : can?(c, st, "enter")

        e.cancel!("#{st['name']}'s #{ex.name} isn't yours to work.")
      end

      # -- items -----------------------------------------------------------------------------------

      def storehouse(room)
        st = structure_at(room) or return nil
        return nil if property_of(st) || st["fn_storage"].to_i.zero?

        st
      end

      def on_drop(e)
        c = e[:actor]
        return unless c.is_a?(Character) && !e.cancelled? && (st = storehouse(e[:room]))
        return e.cancel!(format(Access::DENIED["storage"], st["name"])) unless can?(c, st, "storage")

        e.cancel!("#{st['name']} has no room for more (#{st['fn_storage']} things).") if storage_used(st) + 1 > st["fn_storage"].to_i
      end

      def on_get(e)
        c = e[:actor]
        return unless c.is_a?(Character) && !e.cancelled? && (st = storehouse(e[:room]))

        top = e[:item]
        top = top.location while top.respond_to?(:location) && top.location.is_a?(Item)
        return unless top.respond_to?(:location) && top.location.is_a?(Room)

        e.cancel!(format(Access::DENIED["storage"], st["name"])) unless can?(c, st, "storage")
      end

      def on_login(c)
        return unless c.is_a?(Character)

        owned_by("c:#{c.id}").each { |st| touch_structure!(c, st) }
        refresh_own_protocol(c)
        waiting = YamiMUD.best_effort("construction: pending") { vault.pending(c)["construction"] }
        tell(c, "{yellow}Materials from a cancelled project are waiting for you ('build reclaim').{x}") if waiting && !waiting[:items].empty?
      end

      def on_destroyed(entity)
        return unless entity.respond_to?(:[]) && (sid = entity["structure"]) && (st = structure(sid))

        if Array(st["fixtures"]).delete(entity.id) || Array(st["personnel"]).delete(entity.id)
          structure_dirty!(st)
        end
      end

      # -- warfare ---------------------------------------------------------------------------------

      def objective_id(st) = "st_#{st['id']}"
      def structure_for_objective(oid) = structure(@objective_idx[oid.to_s])

      def objective_fought?(st)
        oid = st["objective"] or return false
        return false unless warfare.active?

        w = warfare.war_for_objective(oid)
        w ? warfare.fighting?(w) : false
      end

      # A military structure owned by a faction is an objective of the
      # warfare system for as long as it stands. One that is registered
      # already is updated in place (an upgrade, a reinforcement, a new
      # name or owner): it stays in its war, with its holder, its capture
      # progress and its cooldowns.
      #
      # The objective's `durability` is the structure's design (its
      # blueprint at its quality): `war fortify` and `build reinforce` both
      # raise the one maximum above it, each up to its own limit.
      def register_objective!(st)
        bp = blueprint_for(st)
        w = bp&.[]("warfare")
        fid = faction_owner(st)
        return unregister_objective!(st) unless w && fid && warfare.active? && structure(st["id"])

        room = st["work"] == "building" ? (rooms_of(st).first || site_of(st)) : site_of(st)
        return unless room

        oid = st["objective"] || objective_id(st)
        old = warfare.structure_def(oid)
        kind = w["kind"] || (st["work"] == "barrier" ? (bp["door"] ? "gate" : "wall") : "fortification")
        terr = territories.active? ? territories.at(room).last&.id : nil
        attrs = { "name" => st["name"][0, 40], "kind" => kind, "room" => room.id, "durability" => max_for(bp, st["quality"]), "owner" => fid,
                  "territory" => terr, "exit" => st["work"] == "barrier" ? st["dir"] : nil,
                  "holds_territory" => w.fetch("holds_territory", false) }
        %w[points value capture_seconds requires garrison repair cooldown_seconds recover_seconds depot supplies].each { |k| attrs[k] = w[k] unless w[k].nil? }
        if old
          warfare.update_structure!(oid, attrs.compact, by: "construction")
          os = warfare.objective_state(oid)
          # (held by its owner until someone takes it: a new owner holds it too)
          os["owner"] = fid if os["owner"] == old["owner"] && old["owner"] != fid
        else
          warfare.register_structure!(oid, attrs.compact, by: "construction")
          os = warfare.objective_state(oid)
        end
        st["objective"] = oid
        @objective_idx[oid] = st["id"]
        push_objective!(st, os)
        structure_dirty!(st)
        oid
      end

      def unregister_objective!(st)
        oid = st["objective"] or return nil
        YamiMUD.best_effort("construction: unregister") { warfare.unregister_structure!(oid, by: "construction") }
        @objective_idx.delete(oid)
        st.delete("objective")
        structure_dirty!(st) if structure(st["id"])
        nil
      end

      # The structure's durability and maximum, written to its objective;
      # an objective whose structure has fallen is disabled, and one whose
      # structure stands again is back in its holder's hands.
      def push_objective!(st, os = nil)
        oid = st["objective"] or return
        d = warfare.structure_def(oid) or return
        os ||= warfare.objective_state(oid)
        absorb_objective!(st, os)
        os["max"] = st["max"].to_i
        os["durability"] = st["durability"].to_i.clamp(0, st["max"].to_i)
        w = warfare.war_for_objective(oid)
        if os["durability"].zero? && %w[controlled neutral contested capturing].include?(os["state"])
          warfare.set_objective_state!(w, d, os, "disabled")
        elsif os["durability"].positive? && os["state"] == "disabled"
          os.delete("recover_until")
          warfare.set_objective_state!(w, d, os, os["owner"] ? "controlled" : "neutral")
        end
        st["synced"] = [os["durability"], os["max"]]
        warfare.state_dirty!
      end

      # Whatever warfare did to the objective since the two last agreed
      # (a fortification, a repair, damage) is added to the structure
      # before the structure's own change is written: neither side's work
      # overwrites the other's, whichever came first.
      def absorb_objective!(st, os)
        sy = st["synced"]
        return unless sy.is_a?(Array) && sy.size == 2

        ddur = os["durability"].to_i - sy[0].to_i
        dmax = os["max"].to_i - sy[1].to_i
        return if ddur.zero? && dmax.zero?

        st["max"] = [st["max"].to_i + dmax, 1].max
        st["durability"] = (st["durability"].to_i + ddur).clamp(0, st["max"])
        st["synced"] = [os["durability"].to_i, os["max"].to_i]
        update_state!(st)
      end

      # Construction changed the structure: its objective follows.
      def sync_objective!(st, register: false)
        return unless warfare.active?
        return register_objective!(st) if register || (st["objective"].nil? && blueprint_for(st)&.[]("warfare"))

        push_objective!(st)
      end

      # Warfare changed the objective (a siege, `war repair`, `war
      # fortify`, a capture or a recovery that puts it back at a quarter):
      # the structure follows, both its durability and its maximum.
      def pull_objective!(st, by: nil)
        oid = st["objective"] or return
        return unless warfare.active? && warfare.structure_def(oid)

        os = warfare.objective_state(oid)
        max = os["max"].to_i
        dur = os["durability"].to_i.clamp(0, [max, 0].max)
        return if max <= 0 || (st["max"].to_i == max && st["durability"].to_i == dur)

        was = st["durability"].to_i
        st["max"] = max
        st["synced"] = [dur, max]
        if dur < was
          damage!(st, was - dur, type: "siege", by: by, source: "war", from_war: true)
          # (a ruin's maximum falls with its quality: the objective takes the structure's)
          push_objective!(st, os) if st["max"].to_i != max
        else
          st["durability"] = dur
          if dur.positive? && st["state"] == "ruined"
            st.delete("ruined_at")
            history!(st, "raised", by: "war")
          end
          update_state!(st)
          apply_functions!(st) if working?(st) && !st["functions_on"]
          publish(:construction_repaired, structure: st["id"], amount: dur - was, durability: dur, by: by, source: "war") if dur > was
        end
        st["synced"] = [st["durability"].to_i, st["max"].to_i]
        structure_dirty!(st)
        refresh_site_protocols(st["site"])
      end

      # After a restart: whichever side changed since the two last agreed
      # is the one that is right (the structure, if it can't be told).
      def reconcile_objective!(st)
        oid = st["objective"]
        return sync_objective!(st) unless oid && warfare.structure_def(oid)

        @objective_idx[oid] = st["id"]
        mine = [st["durability"].to_i, st["max"].to_i]
        st["synced"] == mine ? pull_objective!(st) : push_objective!(st)
      end

      def on_war_objective(e)
        st = structure_for_objective(e[:objective]) or return
        pull_objective!(st, by: e[:by])
      end

      # A safety net for changes that publish nothing (`war fortify`).
      def objectives_tick!
        return if @objective_idx.empty? || !warfare.active?

        @objective_idx.each_value do |sid|
          st = structure(sid) or next
          guarded("construction objective #{sid}") { pull_objective!(st) }
        end
      end

      # What a conquest does to a military structure: nothing, unless its
      # blueprint (warfare.capture) or the policy (war.transfer,
      # war.destroy, by category or "military") says otherwise. A structure
      # on a property is never touched.
      def on_war_capture(e)
        st = structure_for_objective(e[:objective]) or return
        return if property_of(st)

        bp = blueprint_for(st)
        mode = bp&.dig("warfare", "capture").to_s
        if mode.empty?
          cat = bp&.[]("category").to_s
          military = @defs.category(cat)&.[]("military")
          hit = ->(list) { l = Array(list).map(&:to_s); l.include?(cat) || (military && l.include?("military")) }
          mode = if hit.call(policy("war")["destroy"]) then "destroy"
                 elsif hit.call(policy("war")["transfer"]) then "transfer"
                 else "none"
                 end
        end
        case mode
        when "transfer"
          change_owner!(st, "faction:#{e[:faction]}", by: "war", how: "conquest")
        when "destroy"
          damage!(st, st["durability"].to_i, type: "siege", source: "conquest", from_war: true)
          sync_objective!(st)
        end
      end

      # -- what players see -----------------------------------------------------------------------

      def room_annotation(room, _viewer)
        return nil unless active?

        bits = []
        if (st = structure_at(room))
          bits << "#{st['name']}#{state_of(st) == 'standing' ? '' : " (#{state_of(st)})"}"
        end
        structures_on(room).each do |s|
          next if s["work"] == "building"

          bits << "#{s['name']}#{state_of(s) == 'standing' ? '' : " (#{state_of(s)})"}"
        end
        projects_at(room.id).each { |p| bits << "#{p['name']} (#{p['status'] == 'planned' ? 'planned' : "#{(progress_of(p) * 100).floor}% built"})" }
        bits.empty? ? nil : "{dim}#{bits.join(' · ')}{x}"
      end

      def register_gmcp
        %w[Construction.Here Construction.Projects Construction.Structures].each { |n| @engine.register_gmcp_package(n, owner: :construction) { active? && policy("protocol") != false } }
      end

      # GMCP: Construction.Here (the structures and projects where you
      # are), Construction.Projects (yours), Construction.Structures (yours).
      def gmcp(c, pkg, data)
        return unless policy("protocol") != false && c.respond_to?(:session) && (s = c.session) && s.respond_to?(:gmcp)

        YamiMUD.best_effort("construction: gmcp") { s.gmcp(pkg, data) }
      end

      def refresh_protocol(c)
        return unless c.is_a?(Character) && active? && policy("protocol") != false

        room = c.room
        here = room ? structures_near(room).map { |st| structure_brief(st).merge("permissions" => property_of(st) ? nil : perms_for(c, st)).compact } : []
        projs = room ? projects_at(room.id).map { |p| project_brief(p) } : []
        gmcp(c, "Construction.Here", { "room" => room&.id, "structures" => here, "projects" => projs })
      end

      # (sent at login and when they change, not on every step)
      def refresh_own_protocol(c)
        return unless c.is_a?(Character) && active? && policy("protocol") != false

        gmcp(c, "Construction.Projects", { "projects" => live_projects.select { |p| manages_project?(c, p) || p["contrib"].key?(c.id) }.map { |p| project_brief(p) } })
        gmcp(c, "Construction.Structures", { "structures" => owned_by("c:#{c.id}").map { |st| structure_brief(st) } })
      end

      def refresh_site_protocols(room_id)
        room = world&.room(room_id.to_s) or return
        room.characters.each do |c|
          refresh_protocol(c)
          refresh_own_protocol(c)
        end
      end
    end
  end
end
