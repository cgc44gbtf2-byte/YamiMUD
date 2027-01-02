# frozen_string_literal: true

module YamiMUD
  module Territory
    # How territory reaches the other systems (mixed into
    # Territory::System). Each asks the same question, Access#permit:
    #
    #   movement     entry (coming in from outside), passage (within),
    #                mounts and vehicles (driving or riding in), pets
    #                (companions following their owners); entry fees as
    #                economy tolls, paid at the border with the rest
    #   extraction   extraction (machines: machines), quotas, reserved
    #                deposits, re-checked every cycle and every time a
    #                machine is worked out; royalties as extraction fees,
    #                paid in the same transaction as the delivery
    #   combat       combat, pvp (players), hunting (creatures), abilities
    #   commerce     trade (buying and selling); trade taxes as economy
    #                taxes, paid with the sale
    #   resource nodes (0.9.0 gather): harvesting
    #   rooms        a line under the room's title; the %{territory}
    #                prompt token; Territory.Here (GMCP)
    #
    # Later systems (construction, property, parking, sieges) call
    # engine.territories.permit(actor, topic, room) themselves.
    module Integration
      # Combat asks before an attack is declared, when it executes, as a
      # projectile travels and on impact; each time both ends of it are
      # checked: the attacker's room (or its vehicle's) and the target's
      # (or the vehicle it is aboard), so a shot across a border, a
      # ranged attack into a sanctuary or a vehicle's weapon all obey the
      # territories at either end.
      class CombatLink
        def initialize(sys) = @sys = sys

        def attack_restriction(controller, target_controller, combatant, target)
          who = person(controller)
          return nil unless who

          topics = ["combat", target_controller.is_a?(Character) ? "pvp" : "hunting"]
          rooms_of(combatant || controller, controller, target).each do |room|
            topics.each do |t|
              ok, why, = @sys.permit(who, t, room)
              return why unless ok
            end
          end
          nil
        end

        def action_restriction(actor, d, a)
          return nil unless d

          who = person(actor) || person(a.respond_to?(:controller) ? a.controller : nil)
          return nil unless who

          cats = @sys.policy("ability_categories")
          applies = cats ? Array(cats).include?(d["category"].to_s) : !%w[attack move].include?(d["kind"].to_s)
          return nil unless applies

          targets = a.respond_to?(:targets) ? Array(a.targets) : []
          rooms_of(actor, who, *targets).each do |room|
            ok, why, = @sys.permit(who, "abilities", room)
            return why unless ok
          end
          nil
        end

        # The character whose permission counts: a character itself, or
        # whoever controls a combatant (a vehicle's pilot, a companion's owner).
        def person(e)
          return e if e.is_a?(Character)
          return nil unless e

          combat = @sys.engine.combat
          c = YamiMUD.best_effort("territory: combat controller") { combat.controller_of(e, own: false) }
          c ||= YamiMUD.best_effort("territory: combat owner") { combat.ext_value(:owner_of, e) } unless combat.extensions.empty?
          c.is_a?(Character) ? c : nil
        end

        # The rooms an attack touches, each once: where each party is, and
        # for anyone in or on a vehicle (seated aboard it, or inside its
        # interior), the room the vehicle stands in, and so on outwards
        # for a vehicle docked inside another. Vehicles are found through
        # their own system (occupancy and interiors), never from an
        # actor's stored aboard data.
        def rooms_of(*ents)
          ents.compact.flat_map { |e| @sys.exterior_rooms(e) }.uniq
        end
      end

      # The room an entity is in and, if it is in or on a vehicle (or is
      # one), every room outside it up to the open world.
      def exterior_rooms(e)
        out = []
        r = e.respond_to?(:room) ? e.room : nil
        out << r if r.is_a?(Room)
        vs = @engine.respond_to?(:vehicles) ? @engine.vehicles : nil
        return out unless vs.respond_to?(:enabled?) && vs.enabled?

        v = YamiMUD.best_effort("territory: vehicle of") { vs.vehicle_of(e) } if e.is_a?(Actor)
        v ||= YamiMUD.best_effort("territory: vehicle of room") { vs.vehicle_of_room(r) } if r
        seen = {}.compare_by_identity
        while v && !seen[v] && seen.size < 8
          seen[v] = true
          room = v.room
          break unless room.is_a?(Room)

          out << room
          v = YamiMUD.best_effort("territory: vehicle of room") { vs.vehicle_of_room(room) }
        end
        out.uniq
      end

      def subscribe!
        ev = @engine.events
        o = :territory
        # (after the world's own vetoes, before tolls: a border that turns
        # someone back charges nothing)
        ev.subscribe(:before_move, owner: o, priority: -50) { |e| guarded("territory move") { on_move(e) } }
        ev.subscribe(:vehicle_departing, owner: o, priority: -50) { |e| guarded("territory vehicle") { on_vehicle(e) } }
        ev.subscribe(:actor_entered, owner: o) { |e| guarded("territory entered") { on_entered(e) } }
        ev.subscribe(:before_extract, owner: o, priority: 10) { |e| guarded("territory extraction") { on_extract(e) } }
        ev.subscribe(:resource_extracted, owner: o) { |e| guarded("territory quota") { count_quota(e) } }
        ev.subscribe(:before_harvest, owner: o) { |e| guarded("territory harvest") { veto(e, e[:actor], "harvesting") } }
        %i[before_buy before_sell].each { |n| ev.subscribe(n, owner: o) { |e| guarded("territory trade") { veto(e, e[:actor], "trade") } } }
        rule_events.each do |name|
          ev.subscribe(name.to_sym, owner: o) { |e| guarded("territory rules #{name}") { apply_rules(name, e) } }
        end
        @combat_link ||= CombatLink.new(self)
        combat = @engine.respond_to?(:combat) ? @engine.combat : nil
        combat&.extend_with(@combat_link)
        eco = @engine.economy
        eco.tolls.register_toll_source(:territory) { |actor, from, to, how| entry_tolls(actor, from, to, how) }
        eco.register_policy_source(:territory) { |_region, room, actor| trade_policy(room, actor) }
        @engine.extraction.register_fee_source(:territory) { |c, dep, units, room, machine| royalties(c, dep, units, room, machine) }
        world.room_annotators << self unless world.room_annotators.include?(self)
      end

      def unsubscribe!
        @engine.events.unsubscribe_owner(:territory)
        @engine.combat.remove_extension(@combat_link) if @combat_link && @engine.respond_to?(:combat)
        eco = @engine.economy
        eco.tolls.unregister_toll_source(:territory)
        eco.unregister_policy_source(:territory)
        @engine.extraction.unregister_fee_source(:territory)
        world&.room_annotators&.delete(self)
      end

      def veto(e, actor, topic)
        return unless actor.is_a?(Character) && !e.cancelled?

        ok, why, = permit(actor, topic, actor.room)
        e.cancel!(why) unless ok
      end

      # Whose permission a moving actor needs: a character's own, a
      # companion's owner's (pets).
      def mover(actor)
        return [actor, nil] if actor.is_a?(Character)

        if actor.respond_to?(:companion_data?) && actor.companion_data?
          owner = YamiMUD.best_effort("territory: companion owner") { @engine.companions.owner_of(actor) }
          return [owner, "pets"] if owner.is_a?(Character)
        end
        [nil, nil]
      end

      def crossing(from, to)
        before = at(from)
        after = at(to)
        [after - before, after & before]
      end

      def on_move(e)
        return if e.cancelled?

        who, extra = mover(e[:actor])
        return unless who

        entering, within = crossing(e[:from], e[:to])
        return if entering.empty? && within.empty?

        if (why = movement_refusal(who, e[:to], entering, within, extra))
          e.cancel!(why)
        end
      end

      def on_vehicle(e)
        return if e.cancelled?

        plan = e[:plan]
        by = e[:by]
        return unless by.is_a?(Character) && plan

        entering, within = crossing(plan.from, plan.to)
        return if entering.empty? && within.empty?

        v = e[:vehicle]
        kind = YamiMUD.best_effort("territory: mount") { @engine.vehicles.biological?(v) } ? "mounts" : "vehicles"
        why = movement_refusal(by, plan.to, entering, within, kind)
        e.cancel!(why) if why
      end

      # Why a character may not go into `to` (nil: it may).
      def movement_refusal(c, to, entering, within, extra = nil)
        return nil if bypass?(c)

        (entering + within).sort_by { |h| [h.level, h.id] }.each do |h|
          next unless h.governing?

          topics = [entering.include?(h) ? "entry" : "passage"]
          topics << extra if extra && entering.include?(h)
          topics.each do |t|
            next unless decide(c, h, t) == :deny

            rule = rule_for(h, t)
            publish(:territory_permission_denied, territory: h.id, actor: c, topic: t, room: to.id)
            return rule["message"] || format(DENIED[t], h.name)
          end
        end
        nil
      end

      def on_entered(e)
        actor = e[:actor]
        to = e[:room]
        before = e[:from] ? at(e[:from]) : Store::EMPTY # (1.0.6: a login arrives from nowhere)
        after = at(to)
        left = before - after
        came = after - before
        return if left.empty? && came.empty? && !actor.is_a?(Character)

        left.each { |h| publish(:territory_exited, territory: h.id, actor: actor, room: to.id) }
        came.each { |h| publish(:territory_entered, territory: h.id, actor: actor, room: to.id) }
        return unless actor.is_a?(Character)

        after.each do |h|
          next unless h.controller && member?(actor, h.controller)
          next if h.st["seen"].to_i >= now.to_i - 60 # (a member's presence, kept to the minute)

          h.st["seen"] = now.round
          dirty!(h)
        end
        if policy("announce") && !came.empty? && actor.respond_to?(:send_text)
          h = came.last
          Presentation::Categories.about("faction") { actor.send_text("{dim}You enter #{h.name}#{h.controller ? ", held by #{controller_name(h.controller)}" : ''}.{x}") }
        elsif policy("announce") && came.empty? && !left.empty? && after.empty? && actor.respond_to?(:send_text)
          Presentation::Categories.about("faction") { actor.send_text("{dim}You leave #{left.last.name}.{x}") }
        end
        protocol(actor)
      end

      # -- extraction ------------------------------------------------------------------------------

      def extraction_topic(e)
        return "machines" if e[:machine]

        map = policy("activity_topics") || {}
        (map[e[:activity].to_s] || "extraction").to_s
      end

      def on_extract(e)
        return if e.cancelled?

        c = e[:character]
        return unless c.is_a?(Character)

        room = e[:room] ? world.room(e[:room].to_s) : c.room
        room ||= e[:machine]&.location
        return unless room.is_a?(Room)

        topic = extraction_topic(e)
        ok, why, = permit(c, topic, room, quiet: !e[:machine].nil?)
        return e.cancel!(why) unless ok
        return if bypass?(c)

        at(room).each do |h|
          next unless h.governing?

          rule = rule_for(h, topic)
          if (res = Array(rule["reserved"])).include?(e[:deposit].to_s) && !authority?(c, h) &&
             !(h.controller && member?(c, h.controller)) && Array(rule["allow"]).none? { |s| s != "public" && subject?(c, h, s, topic) }
            return e.cancel!("#{h.name} keeps that for its own people.")
          end
          next if e[:machine] || !rule.key?("quota") || authority?(c, h)

          used = quota_used(h, c)
          return e.cancel!("You have taken all #{h.name} allows you for now (#{rule['quota'].to_f.round}).") if used >= rule["quota"].to_f
        end
      end

      def quota_used(h, c)
        q = (h.st["quota"] || {})[c.id] or return 0.0
        now - q[0].to_f >= policy("quota_window").to_f ? 0.0 : q[1].to_f
      end

      def count_quota(e)
        c = e[:character]
        return unless c.is_a?(Character) && c.room

        at(c.room).each do |h|
          next unless h.governing? && rule_for(h, "extraction").key?("quota")

          q = (h.st["quota"] ||= {})
          cur = q[c.id]
          cur = [now.round, 0.0] if cur.nil? || now - cur[0].to_f >= policy("quota_window").to_f
          cur[1] = cur[1].to_f + e[:amount].to_f
          q[c.id] = cur
          dirty!(h)
        end
      end

      # Royalties on what is taken in a governed territory: to its treasury.
      def royalties(c, dep, units, room, machine)
        return [] unless room.is_a?(Room) && c.is_a?(Character)

        topic = machine ? "machines" : "extraction"
        eco = @engine.economy
        at(room).filter_map do |h|
          next unless h.governing?

          rule = rule_for(h, topic)
          r = rule["royalty"] or next
          next if exempt?(c, h, rule, topic)

          amount = (r["amount"].to_f * units).ceil
          next unless amount.positive?

          cur = (r["currency"] || eco.default_currency(room)).to_s
          [amount, cur, eco.treasury!(eco.treasury_id(rule["treasury"] || h.treasury)), "territory_royalty:#{h.id}", "#{h.name}'s royalty"]
        end
      end

      # -- money at borders and in markets ----------------------------------------------------------

      def entry_tolls(actor, from, to, how)
        return [] if to.nil? || at(to).empty? # (most rooms: asked for every way of a route)

        who, = mover(actor)
        return [] unless who && to

        entering, = crossing(from, to)
        topic = how.to_s == "vehicle" ? "vehicles" : "entry"
        entering.filter_map do |h|
          next unless h.governing?

          rule = rule_for(h, topic)
          f = rule["fee"] or next
          next if exempt?(who, h, rule, topic)

          Economy::Tolls::SourceToll.new("territory_#{h.id}", h.name,
                                         { "amount" => f["amount"].to_f.ceil, "currency" => f["currency"], "treasury" => f["to"] || rule["treasury"] || h.treasury,
                                           "per" => how.to_s == "vehicle" ? "vehicle" : "person", "npcs" => false })
        end
      end

      # Each governing territory's trade tax, for its own jurisdiction:
      # paid to the treasury its rule names, else the territory's own (not
      # the tax policy's, nor another territory's). Nested territories
      # that levy taxes each collect their own; the same tax reaching the
      # same treasury twice is collected once (Economy::Taxes#taxes_for).
      def trade_policy(room, actor)
        return nil unless room.is_a?(Room) && active?

        list = at(room).filter_map do |h|
          next unless h.governing?

          rule = rule_for(h, "trade")
          next unless rule["tax"]
          next if actor && exempt?(actor, h, rule, "trade")

          { "taxes" => [rule["tax"].to_s], "treasury" => (rule["treasury"] || h.treasury).to_s, "override" => true,
            "jurisdiction" => h.id }
        end
        list.empty? ? nil : list
      end

      # -- what players see -------------------------------------------------------------------------

      def room_annotation(room, viewer)
        return nil unless active? && policy("show_in_room")

        h = innermost(room) or return nil
        "{dim}#{territory_line(h)}{x}"
      end

      def territory_line(h)
        holder = h.controller ? controller_name(h.controller) : nil
        tag = case h.state
              when "unclaimed" then "unclaimed"
              when "abandoned" then "abandoned"
              when "pending" then "being claimed"
              when "claimed" then nil
              else h.state
              end
        [h.name, holder && "held by #{holder}", tag].compact.join(" · ")
      end

      def prompt_label(c)
        return nil unless active? && c.room

        h = innermost(c.room) or return nil
        h.name
      end

      def register_gmcp
        %w[Territory.Here].each { |n| @engine.register_gmcp_package(n, owner: :territory) { active? && policy("protocol") } }
      end

      def protocol(c)
        return unless policy("protocol") && c.respond_to?(:session) && (s = c.session) && s.respond_to?(:gmcp)

        list = at(c.room).map do |h|
          { "id" => h.id, "name" => h.name, "type" => h.type.id, "level" => h.level, "state" => h.state,
            "controller" => h.controller, "holder" => h.controller ? controller_name(h.controller) : nil }
        end
        YamiMUD.best_effort("territory: gmcp") { s.gmcp("Territory.Here", { "room" => c.room.id, "territories" => list }) }
      end
    end
  end
end
