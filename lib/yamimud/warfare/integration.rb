# frozen_string_literal: true

module YamiMUD
  module Warfare
    # How warfare meets the rest of the engine (mixed into Warfare::System).
    #
    #   territory   membership, ranks, relations and agreements of the
    #               factions it manages (Territory::Relations asks it)
    #   combat      CombatLink: war rules let players at war fight each
    #               other where the server's default forbids it (never in a
    #               nopvp or safe room, never past a territory's policy);
    #               pacts (non-aggression, ceasefire, alliance) stop it;
    #               damage, defeats and support count as contribution;
    #               damage to an objective's structure wears it down
    #   movement    a standing gate holds its exit against its holder's enemies
    #   sessions    rewards waiting for someone, the logout grace, GMCP
    #   NPCs        units engage enemies who come into their room
    module Integration
      class CombatLink
        def initialize(sys) = @sys = sys

        # War between two players' factions lifts the server's default
        # no-PvP rule (only that) inside the war zone.
        def pvp_permitted?(controller, target_controller, _combatant, _target)
          return nil unless controller.is_a?(Character) && target_controller.is_a?(Character)

          @sys.war_pvp?(controller, target_controller) ? true : nil
        end

        # Pacts between factions keep their members from fighting (a duel
        # agreed to is still a duel).
        def attack_restriction(controller, target_controller, _combatant, _target)
          return nil unless controller.is_a?(Character) && target_controller.is_a?(Character)

          @sys.pact_refusal(controller, target_controller)
        end

        def ally?(a, b)
          return nil unless a.is_a?(Character) && b.is_a?(Character)

          @sys.allied_actors?(a, b) ? true : nil
        end
      end

      def subscribe!
        ev = @engine.events
        o = :warfare
        ev.subscribe(:before_move, owner: o, priority: -40) { |e| guarded("warfare gate") { on_move(e) } }
        ev.subscribe(:actor_entered, owner: o) { |e| guarded("warfare entered") { on_entered(e) } }
        ev.subscribe(:character_login, owner: o) { |e| guarded("warfare login") { on_login(e[:character]) } }
        ev.subscribe(:character_logout, owner: o) { |e| guarded("warfare logout") { on_logout(e[:character]) } }
        ev.subscribe(:combat_damage_applied, owner: o) { |e| guarded("warfare damage") { on_damage(e) } }
        ev.subscribe(:combat_character_defeated, owner: o) { |e| guarded("warfare defeat") { on_defeat(e) } }
        ev.subscribe(:combat_action_completed, owner: o) { |e| guarded("warfare support") { on_action(e) } }
        # (a healing ability is "acting" only while its own performed and
        # completed events are dispatched: what it restores then is its own)
        %i[combat_action_performed combat_action_completed].each do |name|
          ev.subscribe(name, owner: o, priority: 1000) { |e| guarded("warfare acting") { begin_act(e) } }
          ev.subscribe(name, owner: o, priority: -1000) { |e| guarded("warfare acting") { end_act(e) } }
        end
        ev.subscribe(:resource_changed, owner: o) { |e| guarded("warfare healing") { on_resource(e) } }
        @combat_link ||= CombatLink.new(self)
        @engine.combat.extend_with(@combat_link)
      end

      def unsubscribe!
        @engine.events.unsubscribe_owner(:warfare)
        @engine.combat.remove_extension(@combat_link) if @combat_link
      end

      def on_move(e)
        return if e.cancelled?

        why = gate_refusal(e[:actor], e[:from], e[:exit])
        e.cancel!(why) if why
      end

      def on_entered(e)
        actor = e[:actor]
        room = e[:room]
        npc_targeting(actor, room) if actor.is_a?(Character) || actor.is_a?(Mobile)
        @proto_dirty << actor.id if actor.is_a?(Character) && !objectives_at(room).empty?
        if actor.is_a?(Character) && (from = e[:from]) && !objectives_at(from).empty?
          @proto_dirty << actor.id
          objectives_at(from).each do |d|
            st = @state["objectives"][d.id]
            st.delete("interacting") if st && st.dig("interacting", "by") == actor.id
          end
        end
      end

      def on_login(c)
        return unless c.is_a?(Character)

        @gone.delete(c.id)
        deliver_pending!(c)
        @factions.each_value do |f|
          m = f.dig("members", c.id) or next
          if m["name"] != c.name
            m["name"] = c.name
            faction_dirty!(f)
          end
        end
        refresh_protocol(c)
      end

      def on_logout(c)
        return unless c.is_a?(Character)

        @gone[c.id] = now
        @gone.shift while @gone.size > 10_000
        @state["objectives"].each_value { |st| st.delete("interacting") if st.dig("interacting", "by") == c.id }
      end

      def on_damage(e)
        o = e[:outcome]
        target = e[:target]
        attacker = o.respond_to?(:attacker) ? o.attacker : nil
        attacker = YamiMUD.best_effort("warfare: controller") { @engine.combat.controller_of(attacker) } || attacker
        if structure_entity?(target) && (d = objective_def(target["war_objective"]))
          damage_objective!(d, e[:amount].to_f, by: attacker.is_a?(Character) ? attacker : nil, how: "combat")
          return
        end
        return unless attacker && target && enemies?(attacker, target)

        w = war_between_actors(attacker, target) or return
        room = target.room
        contribute!(w, attacker, "damage", e[:amount].to_f, target: target.id, room: room) if attacker.is_a?(Character)
        return unless target.is_a?(Character)

        defending = objectives_in(w).any? { |d| d["room"].to_s == room&.id && (o2 = objective_state(d.id)["owner"]) && factions_of(target).include?(o2) }
        contribute!(w, target, "defense_damage", e[:amount].to_f, target: attacker.id, room: room) if defending
      end

      def on_defeat(e)
        victim = e[:entity]
        killer = e[:controller] || e[:by]
        return unless victim && killer && enemies?(killer, victim)

        w = war_between_actors(killer, victim) or return
        contribute!(w, killer, "kill", 1.0, target: victim.id, room: victim.room || killer.room) if killer.is_a?(Character)
        # a strategic NPC down: its objective may fall to the side that felled it
        strategic_defeat!(victim, killer)
      end

      SUPPORT_KINDS = %w[heal healing support buff restore cure].freeze
      HEAL_KINDS = %w[heal healing restore cure].freeze

      # The healing ability being carried out by its actor right now.
      def begin_act(e)
        a = e[:act]
        actor = e[:actor] || a&.actor
        return unless a && actor && a.respond_to?(:defn) && a.defn && HEAL_KINDS.include?(act_kind(a))

        @acting[actor.id] = a
      end

      def end_act(e)
        actor = e[:actor] || e[:act]&.actor
        @acting.delete(actor.id) if actor && @acting[actor.id].equal?(e[:act])
      end

      def act_kind(a) = (a.defn["category"] || a.defn["kind"]).to_s

      # Healing is credited to the one who did it, for what it restored:
      # the change must name its healer (`by`, as for party credit), the
      # healer must be carrying out a healing ability aimed at that ally
      # at that moment, and the ally must not be the healer. Regeneration,
      # potions, self-healing and what others restore name nobody (or
      # someone else) and count for nothing; a companion's healing is its
      # controller's.
      def on_resource(e)
        ent = e[:entity]
        by = e[:by]
        return unless ent.is_a?(Character) && by.respond_to?(:id) && !by.equal?(ent)

        gained = e[:value].to_f - e[:was].to_f
        return unless gained.positive?

        act = @acting[by.id]
        return unless act && act.actor.equal?(by) && Array(act.targets).any? { |t| t.equal?(ent) }

        vital = YamiMUD.best_effort("warfare: vital") { @engine.combat.vital_id(ent) }
        return unless vital && e[:resource].to_s == vital.to_s

        healer = by.is_a?(Character) ? by : YamiMUD.best_effort("warfare: controller") { @engine.combat.controller_of(by) }
        return unless healer.is_a?(Character) && !healer.equal?(ent) && allied_actors?(healer, ent)

        w = shared_war(healer, ent) or return
        contribute!(w, healer, "healing", gained, target: ent.id, room: ent.room)
      end

      # Other support counts only for an ally who is fighting or faces an
      # enemy, in the war the two fight together on its battlefield.
      # (healing is credited as it is restored: on_resource)
      def on_action(e)
        a = e[:act]
        actor = e[:actor]
        return unless a && actor.is_a?(Character) && a.respond_to?(:defn) && a.defn

        kind = act_kind(a)
        return unless SUPPORT_KINDS.include?(kind) && !HEAL_KINDS.include?(kind)

        Array(a.targets).each do |t|
          next unless t.is_a?(Character) && !t.equal?(actor) && allied_actors?(actor, t)
          next unless meaningful_support?(t)

          w = shared_war(actor, t) or next
          contribute!(w, actor, "support", 1.0, target: t.id, room: t.room)
        end
      end

      def meaningful_support?(t)
        return true if YamiMUD.best_effort("warfare: engaged") { @engine.combat.engaged?(t) }

        room = t.room or return false
        room.contents.any? { |x| (x.is_a?(Character) || x.is_a?(Mobile)) && !x.equal?(t) && combatant_alive?(x) && enemies?(t, x) }
      end

      # The war two allies fight on the same side, now, on whose
      # battlefield the second stands. Several such wars: the one whose
      # enemies the ally is fighting, else the one whose enemies are in the
      # room, else the one this room is an objective of; still more than
      # one, none (credit is never guessed, nor counted twice).
      def shared_war(a, b)
        cands = live_wars.select do |w|
          next false unless fighting?(w)

          sa = sides_of_actor(a).filter_map { |fid| side_of(w, fid) }.first
          sb = sides_of_actor(b).filter_map { |fid| side_of(w, fid) }.first
          sa && sa == sb && battlefield?(w, b.room)
        end
        return cands.first if cands.size <= 1

        foes = YamiMUD.best_effort("warfare: opponents") { @engine.combat.opponents(b) } || []
        near = (b.room&.contents || []).select { |x| (x.is_a?(Character) || x.is_a?(Mobile)) && !x.equal?(b) && combatant_alive?(x) }
        [foes, near].each do |pool|
          next if pool.empty?

          hit = cands.select { |w| pool.any? { |x| war_enemy?(w, b, x) } }
          return hit.first if hit.size == 1
          cands = hit if hit.size > 1
        end
        obj = cands.select { |w| objectives_in(w).any? { |d| d["room"].to_s == b.room&.id.to_s } }
        obj.size == 1 ? obj.first : nil
      end

      # Whether x fights on the other side from `ally` in this war.
      def war_enemy?(w, ally, x)
        mine = sides_of_actor(ally).filter_map { |fid| side_of(w, fid) }.first or return false
        theirs = sides_of_actor(x).filter_map { |fid| side_of(w, fid) }.first
        theirs && theirs != mine
      end

      def war_between_actors(a, b)
        sides_of_actor(a).each do |x|
          sides_of_actor(b).each do |y|
            w = live_war_between(x, y)
            return w if w && fighting?(w)
          end
        end
        nil
      end

      def allied_actors?(a, b)
        fa = factions_of(a)
        fb = factions_of(b)
        return false if fa.empty? || fb.empty?

        fa.any? { |x| fb.any? { |y| x == y || state_def(state_between(x, y))["relation"] == "allied" } }
      end

      def in_war_zone?(w, room)
        room && territories.at(room).any? { |h| Array(w["territories"]).include?(h.id) }
      end

      # Whether war rules let these two players fight here (never in a
      # nopvp or safe room).
      def war_pvp?(a, b)
        return false unless active? && policy("war_pvp")

        room = a.room
        return false unless room && b.room
        return false if [room, b.room].any? { |r| r.flag?("nopvp") || r.area&.flags&.include?("nopvp") || r.flag?(protection("safe_flag").to_s) }
        return false if YamiMUD.best_effort("warfare: safe") { @engine.combat.safe_room?(room) }

        w = war_between_actors(a, b) or return false
        pvp = rule_of(w)["pvp"] || {}
        return false if pvp["enabled"] == false

        pvp["zone"].to_s == "everywhere" || (in_war_zone?(w, room) && in_war_zone?(w, b.room))
      end

      def pact_refusal(a, b)
        return nil unless active?
        return nil if YamiMUD.best_effort("warfare: consent") { @engine.combat.consented?(a, b) }

        factions_of(a).each do |x|
          factions_of(b).each do |y|
            next if x == y

            s = state_def(state_between(x, y))
            return "#{faction_name(x)} and #{faction_name(y)} are bound by #{s.name.downcase}." if s["non_aggression"]
          end
        end
        nil
      end

      # -- GMCP: War.Status, War.Objectives, War.Territory, War.Contribution, War.Faction ------

      def protocol_on? = policy("protocol") != false

      def register_gmcp
        %w[War.Status War.Objectives War.Territory War.Contribution War.Faction].each { |n| @engine.register_gmcp_package(n, owner: :warfare) { active? && protocol_on? } }
      end

      def gmcp(c, pkg, data)
        return unless protocol_on? && c.respond_to?(:session) && (s = c.session) && s.respond_to?(:gmcp)

        YamiMUD.best_effort("warfare: gmcp") { s.gmcp(pkg, data) }
      end

      def refresh_protocol(c)
        return unless c.is_a?(Character) && active?

        f = primary_faction(c)
        gmcp(c, "War.Faction", f ? { "id" => f["id"], "name" => f["name"], "rank" => membership(c, f)&.[]("rank"),
                                     "permissions" => rank_def(f, membership(c, f)&.[]("rank"))&.[]("permissions") || [],
                                     "members" => f["members"].size, "supplies" => f["supplies"] } : {})
        gmcp(c, "War.Status", { "wars" => live_wars.select { |w| factions_of(c).any? { |fid| side_of(w, fid) } }.map { |w| war_brief(w, c) } })
        room = c.room
        objs = objectives_at(room).map { |d| objective_brief(d) }
        gmcp(c, "War.Objectives", { "room" => room&.id, "objectives" => objs })
        terr = room ? territories.at(room).map { |h| territory_brief(h) } : []
        gmcp(c, "War.Territory", { "room" => room&.id, "territories" => terr })
        mine = live_wars.filter_map { |w| (r = w["contrib"][c.id]) && { "war" => w["id"], "total" => r["total"].round(1), "by" => r["by"].transform_values { |v| v.round(1) }, "eligible" => eligible?(w, c.id) } }
        gmcp(c, "War.Contribution", { "wars" => mine })
      end

      def refresh_war_protocols(w)
        (side_factions(w, "attackers") + side_factions(w, "defenders")).each { |fid| online_members(fid).each { |c| @proto_dirty << c.id } }
      end

      def refresh_room_protocols(room)
        return unless room

        room.contents.each { |e| @proto_dirty << e.id if e.is_a?(Character) }
      end

      def flush_protocols!
        return if @proto_dirty.empty?

        idx = online_index
        @proto_dirty.each { |cid| (c = idx[cid]) && refresh_protocol(c) }
        @proto_dirty.clear
      end
    end
  end
end
