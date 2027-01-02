# frozen_string_literal: true

module YamiMUD
  module Property
    # How properties reach the other systems (mixed into Property::System).
    #
    #   movement     walking in by any way (enter; mounts and companions
    #                also need mounts), driving or riding in (enter and
    #                park); every other arrival (teleports, scripts,
    #                vehicles' interiors, companions following) is checked
    #                when it happens and turned back unless the type or the
    #                policy allows teleporting in
    #   items        dropping (deposit, within the storage capacity),
    #                putting into containers (deposit), taking (withdraw;
    #                what is held for someone is theirs alone), furniture
    #   doors        opening and closing (doors), locking and unlocking: a
    #                valid key of the property, or doors, counts as the key
    #   crafting     craft; extraction: extract (by hand), install (machines)
    #   businesses   premises for a business: business
    #   rooms        a line under the room's title; Property.Here (GMCP)
    #
    # Territories come first: their own movement and policies run before
    # these (and each permission asks them too: Access#outer_refusal).
    module Integration
      def subscribe!
        ev = @engine.events
        o = :property
        ev.subscribe(:character_logout, owner: o) { |e| cleared.delete(e[:character]) }
        ev.subscribe(:before_move, owner: o, priority: -60) { |e| guarded("property move") { on_move(e) } }
        ev.subscribe(:vehicle_departing, owner: o, priority: -60) { |e| guarded("property vehicle") { on_vehicle(e) } }
        ev.subscribe(:actor_entered, owner: o) { |e| guarded("property entered") { on_entered(e) } }
        ev.subscribe(:before_drop, owner: o, priority: -60) { |e| guarded("property drop") { on_drop(e) } }
        ev.subscribe(:before_put, owner: o, priority: -60) { |e| guarded("property put") { on_put(e) } }
        ev.subscribe(:before_get, owner: o, priority: -60) { |e| guarded("property get") { on_get(e) } }
        ev.subscribe(:before_door, owner: o, priority: -60) { |e| guarded("property door") { on_door(e) } }
        ev.subscribe(:before_craft, owner: o, priority: -60) { |e| guarded("property craft") { veto(e, e[:actor], "craft") } }
        ev.subscribe(:before_harvest, owner: o, priority: -60) { |e| guarded("property harvest") { veto(e, e[:actor], "extract") } }
        ev.subscribe(:before_extract, owner: o, priority: 5) { |e| guarded("property extraction") { on_extract(e) } }
        ev.subscribe(:entity_destroyed, owner: o) { |e| cleared.delete(e[:entity]) || guarded("property destroyed") { forget_furniture(e[:entity]) if e[:entity].is_a?(Item) } }
        biz = YamiMUD.best_effort("property: businesses") { @engine.economy.businesses }
        biz&.register_premises_check { |actor, room| premises_refusal(actor, room) } if biz.respond_to?(:register_premises_check)
        world.room_annotators << self unless world.room_annotators.include?(self)
      end

      # Belongings held for their owners stay protected whatever happens
      # to the property system: these handlers read only the items' own
      # marks, and stay subscribed while properties are switched off,
      # dormant or removed. Marks keep stacks apart (gear's stack_apart),
      # so merging can't move units between owners.
      def subscribe_held!
        ev = @engine.events
        ev.unsubscribe_owner(:property_held)
        ev.subscribe(:before_get, owner: :property_held, priority: -70) { |e| guarded("property held") { on_get_held(e) } }
        ev.subscribe(:before_put, owner: :property_held, priority: -70) { |e| guarded("property held") { on_put_held(e) } }
        ev.subscribe(:transferred, owner: :property_held) { |e| guarded("property moved") { on_transferred(e) } }
        g = YamiMUD.best_effort("property: gear") { @engine.gear }
        g.stack_apart.concat(%w[p_hold p_dep] - g.stack_apart) if g.respond_to?(:stack_apart)
      end

      # Someone else's held item, a container holding one, or anything in a
      # held container: only its owner (or staff) takes it.
      def on_get_held(e)
        item = e[:item]
        return if e.cancelled? || !item.is_a?(Item)

        c = e[:actor]
        mine = c.respond_to?(:id) ? c.id : nil
        return if c.is_a?(Character) && YamiMUD.best_effort("property: staff") { staff?(c) }

        chain = []
        i = item
        while i.is_a?(Item)
          chain << i
          i = i.location
        end
        held = chain.any? { |x| x["p_hold"] && x["p_hold"] != mine } || each_item(item).any? { |x| x["p_hold"] && x["p_hold"] != mine }
        e.cancel!("That is held for its owner.") if held
      end

      # Nothing goes into a container held for someone else (it would be
      # theirs when they took it back).
      def on_put_held(e)
        box = e[:container]
        return if e.cancelled? || !box.is_a?(Item)

        c = e[:actor]
        return if c.is_a?(Character) && YamiMUD.best_effort("property: staff") { staff?(c) }

        mine = c.respond_to?(:id) ? c.id : nil
        held = [box, *ancestors(box)].any? { |x| x["p_hold"] && x["p_hold"] != mine }
        e.cancel!("That is held for its owner.") if held
      end

      # Who left something in a property is noted when it actually moves
      # there (a dropped or stowed item, at any depth); what leaves a
      # property for someone's hands is no longer anyone's deposit, and
      # what was held for them is theirs again.
      def on_transferred(e)
        item = e[:entity]
        return unless item.is_a?(Item)

        actor = e[:actor]
        case e[:reason]
        when :drop, :put
          return unless actor.is_a?(Character) && active?

          spot = e[:to]
          spot = spot.location while spot.is_a?(Item)
          return unless spot.is_a?(Room) && at(spot)

          item["p_dep"] = actor.id unless item["p_hold"]
        when :get, :reclaim, :unfurnish
          return unless e[:to].is_a?(Character)

          who = e[:to].id
          each_item(item) do |i|
            i["p_dep"] = nil
            next unless i["p_hold"] == who

            i["p_hold"] = nil
            forget_held!(who, i.id)
          end
        end
      end

      def forget_held!(who, item_id)
        list = (@global ||= {}).dig("held", who) or return
        list.reject! { |_, iid| iid == item_id }
        @global["held"].delete(who) if list.empty?
        dirty_global! if @loaded
      end

      def unsubscribe!
        @engine.events.unsubscribe_owner(:property)
        world&.room_annotators&.delete(self)
      end

      def premises_refusal(actor, room)
        return nil unless active?

        ok, why, = permit(actor, "business", room)
        ok ? nil : why
      end

      def veto(e, actor, perm, room = nil)
        return unless actor.is_a?(Character) && !e.cancelled?

        ok, why, = permit(actor, perm, room || actor.room)
        e.cancel!(why) unless ok
      end

      # Whose permission a moving actor needs: a character's own, a
      # companion's owner's (with mounts).
      def mover(actor)
        return [actor, nil] if actor.is_a?(Character)

        if actor.respond_to?(:companion_data?) && actor.companion_data?
          owner = YamiMUD.best_effort("property: companion owner") { @engine.companions.owner_of(actor) }
          return [owner, "mounts"] if owner.is_a?(Character)
        end
        [nil, nil]
      end

      def cleared = (@cleared ||= {}.compare_by_identity)

      # Why c may not come into `to` (nil: it may), with what else it needs.
      def entry_refusal(c, from, to, extra = [])
        p = at(to) or return nil
        return nil if from && at(from).equal?(p) && extra.empty? # (moving about inside)

        (["enter"] + extra).each do |perm|
          next if from && at(from).equal?(p) && perm == "enter"

          ok, why, = permit(c, perm, to)
          return why unless ok
        end
        nil
      end

      def on_move(e)
        return if e.cancelled?

        who, extra = mover(e[:actor])
        return unless who && at(e[:to])

        if (why = entry_refusal(who, e[:from], e[:to], Array(extra)))
          e.cancel!(why)
        else
          cleared[e[:actor]] = [e[:to].id, now]
        end
      end

      def on_vehicle(e)
        return if e.cancelled?

        plan = e[:plan]
        by = e[:by]
        return unless by.is_a?(Character) && plan && at(plan.to)

        v = e[:vehicle]
        mount = YamiMUD.best_effort("property: mount") { @engine.vehicles.biological?(v) }
        if (why = entry_refusal(by, plan.from, plan.to, [mount ? "mounts" : "park"]))
          e.cancel!(why)
        else
          cleared[by] = [plan.to.id, now]
        end
      end

      def teleport_allowed?(p) = policy("teleport") || p.type["teleport"] == true || p.defn["teleport"] == true

      def on_entered(e)
        actor = e[:actor]
        to = e[:room]
        mark = cleared.delete(actor)
        p = at(to)
        from = e[:from]
        came_from_outside = p && !(from && at(from).equal?(p))
        if p && came_from_outside
          who, extra = mover(actor)
          checked = mark && mark[0] == to.id && now - mark[1].to_f < 5
          if who && !checked && !teleport_allowed?(p) && (why = entry_refusal(who, nil, to, Array(extra)))
            back = from && !at(from) ? from : exterior(p)
            back ||= recovery_room || world.room(@engine.config["game.start_room"].to_s)
            if back && !back.equal?(to)
              world.move_actor(actor, back, silent: true)
              actor.send_text("#{why} You are turned back.") if actor.respond_to?(:send_text)
              publish(:property_access_denied, property: p.id, actor: who, permission: "enter", room: to.id, turned_back: true)
              return
            end
          end
          publish(:property_entered, property: p.id, actor: actor, room: to.id)
          if actor.is_a?(Character) && policy("announce") && actor.respond_to?(:send_text)
            actor.send_text("{dim}You enter #{p.name}#{p.owned? ? ", owned by #{owners_text(p)}" : ''}.{x}")
          end
        end
        protocol(actor) if actor.is_a?(Character)
      end

      # -- items ------------------------------------------------------------------------------------

      def on_drop(e)
        c = e[:actor]
        room = e[:room]
        return unless c.is_a?(Character) && (p = at(room)) && !e.cancelled?

        ok, why, = permit(c, "deposit", room)
        return e.cancel!(why) unless ok

        why = storage_refusal(p, e[:item])
        e.cancel!(why) if why
      end

      # Whether there is room for an item (and what it holds) in a property.
      def storage_refusal(p, item)
        cap = capacity(p, "storage")
        n = item.is_a?(Item) ? each_item(item).count : 1
        loose_items(p) + n > cap ? "#{p.name} has no room for more (#{cap} things)." : nil
      end

      # The property room a container stands in (nil when someone carries it).
      def standing_room(container)
        spot = container
        spot = spot.location while spot.is_a?(Item)
        spot.is_a?(Room) ? spot : nil
      end

      # Putting something in a container that stands in a property: its
      # storage, deposit, and the room it takes. (A bag someone carries is
      # theirs.)
      def on_put(e)
        c = e[:actor]
        return unless c.is_a?(Character) && !e.cancelled?

        room = standing_room(e[:container])
        return unless room && (p = at(room))

        %w[deposit storage].each do |perm|
          ok, why, = permit(c, perm, room)
          return e.cancel!(why) unless ok
        end
        why = storage_refusal(p, e[:item])
        e.cancel!(why) if why
      end

      def on_get(e)
        c = e[:actor]
        room = e[:room]
        item = e[:item]
        return unless c.is_a?(Character) && at(room) && !e.cancelled?

        # (what is held is the held guard's: its owner takes it back freely)
        return if [item, *ancestors(item)].any? { |x| x["p_hold"] == c.id }

        top = ancestors(item).last || item
        return unless top.location.is_a?(Room) # (out of a bag someone carries: theirs)

        # (out of a container: its storage, and taking out is withdrawing)
        perms = e[:container] || !top.equal?(item) ? %w[storage withdraw] : %w[withdraw]
        perms.each do |perm|
          ok, why, = permit(c, perm, room)
          return e.cancel!(why) unless ok
        end
      end

      def ancestors(item)
        out = []
        i = item.location
        while i.is_a?(Item)
          out << i
          i = i.location
        end
        out
      end

      def on_door(e)
        c = e[:actor]
        ex = e[:exit]
        room = e[:room]
        return unless c.is_a?(Character) && ex && !e.cancelled?

        p = at(room) || at(world.room(ex.to.to_s)) or return
        if %i[lock unlock].include?(e[:action].to_sym)
          e[:has_key] = true if valid_key?(c, p) || allowed?(c, p, "doors")
          return
        end
        return if allowed?(c, p, "doors") || allowed?(c, p, "enter")

        e.cancel!(format(DENIED["doors"], p.name))
      end

      def on_extract(e)
        return if e.cancelled?

        c = e[:character]
        return unless c.is_a?(Character)

        room = e[:room] ? world.room(e[:room].to_s) : c.room
        room ||= e[:machine]&.location
        return unless room.is_a?(Room) && at(room)

        ok, why, = permit(c, e[:machine] ? "install" : "extract", room, quiet: !e[:machine].nil?)
        e.cancel!(why) unless ok
      end

      # -- what players see -------------------------------------------------------------------------

      def room_annotation(room, _viewer)
        return nil unless active? && policy("show_in_room")

        p = at(room) or return nil
        bits = [p.name]
        bits << "owned by #{owners_text(p)}" if p.owned?
        bits << "leased" if p.leased?
        if (price, cur = asking(p)) && price && !p.st["auction"]
          bits << "for sale, #{money(currency(p, cur), price)}"
        end
        bits << "at auction" if p.st["auction"]
        "{dim}#{bits.join(' · ')}{x}"
      end

      def register_gmcp
        %w[Property.Here].each { |n| @engine.register_gmcp_package(n, owner: :property) { active? && policy("protocol") } }
      end

      def protocol(c)
        return unless policy("protocol") && c.respond_to?(:session) && (s = c.session) && s.respond_to?(:gmcp)

        p = c.room && at(c.room)
        data = p ? { "id" => p.id, "name" => p.name, "type" => p.type.id, "state" => p.state, "owners" => p.owners.keys,
                     "roles" => roles_of(c, p), "permissions" => perms_for(c, p) } : nil
        YamiMUD.best_effort("property: gmcp") { s.gmcp("Property.Here", { "room" => c.room&.id, "property" => data }) }
      end
    end
  end
end
