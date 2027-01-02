# frozen_string_literal: true

module YamiMUD
  module Gear
    # Carrying: weight, volume, encumbrance, containers, stacks, ownership
    # and transfer restrictions (mixed into Gear::System).
    #
    # Every move of an item goes through World#transfer, which asks
    # #transfer_guard first: reserved items, container limits, bound and
    # restricted items are refused there, for every command and system
    # alike (staff moves with reason :admin are allowed and audited).
    module Inventory
      # -- weight and encumbrance ---------------------------------------------------------

      # Weight of an item with its contents (containers may reduce the
      # weight of what they hold).
      def weight_of(item)
        v = view(item)
        w = v.total_weight
        unless item.contents.empty?
          inner = item.items.sum { |c| weight_of(c) }
          red = v.container && v.container["reduction"].to_f
          w += inner * (1 - (red || 0))
        end
        w
      end

      def carried(actor)
        st = state(actor)
        return [st.weight, st.equipped_weight, st.volume] if st.weight

        w = 0.0
        eq = 0.0
        vol = 0.0
        actor.items.each do |i|
          iw = weight_of(i)
          w += iw
          eq += iw if ItemData.worn?(i)
          vol += view(i).total_volume unless ItemData.worn?(i)
        end
        st.weight = w.round(3)
        st.equipped_weight = eq.round(3)
        st.volume = vol.round(3)
        [st.weight, st.equipped_weight, st.volume]
      end

      def carry_capacity(actor)
        cap = (actor["carry_capacity"] || policy("carry_capacity")).to_f
        capacity_rules.each do |hook|
          r = guarded("carry capacity") { hook.call(actor, cap, api) }
          cap = r.to_f if r.is_a?(Numeric) && r.finite?
        end
        [cap, 0].max
      end

      # Refreshes an actor only if its encumbrance state changed.
      def encumbrance_check(actor)
        return unless encumbrance_relevant? && actor.respond_to?(:gear_state)

        st = state(actor)
        return refresh(actor) unless st.fresh

        now_state, = encumbrance_state(actor)
        refresh(actor) unless now_state.equal?(st.encumbrance)
      end

      def inventory_changed(actor)
        return unless actor.respond_to?(:gear_state)

        st = state(actor)
        st.weight = nil
        st.worn = nil
        mark_inventory(actor)
      end

      # [state Def or nil, {mod id => spec}]
      def encumbrance_state(actor)
        return [nil, {}] unless policy("encumbrance") && !@defs.all(:encumbrance).empty?
        return [nil, {}] if actor.is_a?(Vehicle) && !@engine.vehicles.biological?(actor) # (a machine has its own mass and payload)

        w, = carried(actor)
        w *= @weight_hook.call(actor) if @weight_hook # (what gravity makes of it: Environs)
        cap = carry_capacity(actor)
        pct = cap.positive? ? 100.0 * w / cap : (w.positive? ? Float::INFINITY : 0)
        d = @defs.all(:encumbrance).values.sort_by { |e| e["above"].to_f }.select { |e| pct > e["above"].to_f }.last
        mods = {}
        Array(d&.[]("mods")).each_with_index do |m, n|
          id = "enc:#{d.id}:#{n}"
          mods[id] = mod_spec(m, "encumbrance", id)
        end
        [d, mods]
      end

      def encumbrance(actor)
        w, eq, vol = carried(actor)
        cap = carry_capacity(actor)
        st = state(actor).encumbrance || encumbrance_state(actor)[0]
        { "weight" => w, "equipped" => eq, "volume" => vol, "capacity" => cap,
          "volume_capacity" => policy("carry_volume").to_f, "state" => st&.id, "state_name" => st&.name || "Unencumbered" }
      end

      # Movement: encumbrance may forbid it, or make it cost more.
      def check_move(e)
        return if e.cancelled?

        st = e[:actor].gear_state&.encumbrance or return
        if Array(st["restrict"]).include?("move")
          e.cancel!(st["message"] || "You are carrying too much to move.")
        end
      end

      # Travel time of a move under the actor's encumbrance: its state's
      # move_time multiplies the exit's and terrain's time, move_delay adds
      # seconds to every move.
      def move_time(actor, seconds)
        st = actor.respond_to?(:gear_state) && actor.gear_state&.encumbrance or return seconds

        seconds * (st["move_time"] || 1.0).to_f + st["move_delay"].to_f
      end

      def move_cost_factor(actor)
        st = actor.respond_to?(:gear_state) && actor.gear_state&.encumbrance
        st ? (st["move_cost"] || 1.0).to_f : 1.0
      end

      # -- transfers ---------------------------------------------------------------------

      # Refuses a move that would break a rule (raises ValidationError).
      def transfer_guard(entity, destination, actor, reason)
        return unless entity.is_a?(Item)

        admin = reason == :admin
        if (job = ItemData.reserved(entity)) && !admin
          raise ValidationError, "#{entity.name} is being used for #{job.to_s.start_with?('vp-') ? 'construction' : 'crafting'} (#{job})."
        end
        holder = carrier_of(entity)
        if ItemData.worn?(entity) && !(destination.equal?(holder))
          raise ValidationError, "You must remove #{entity.name} first." unless admin || reason == :system

          unequip(holder, entity, reason: :moved) if holder
          @last_unequipped = entity
        end
        return if admin || !gear?(entity) && !destination.is_a?(Item)

        v = view(entity)
        new_holder = Gear.holder?(destination) ? destination : carrier_of(destination)
        if destination.is_a?(Item)
          dv = view(destination)
          if (c = dv.container)
            if c["accepts"] && (Array(c["accepts"]) & v.categories).empty?
              raise ValidationError, "#{destination.name} only holds #{Array(c['accepts']).join(', ')}."
            end
            if c["volume"]
              used = destination.items.sum { |i| view(i).total_volume }
              raise ValidationError, "#{entity.name} won't fit in #{destination.name}." if used + v.total_volume > c["volume"].to_f + 1e-9
            end
            if c["weight"]
              used = destination.items.sum { |i| weight_of(i) }
              raise ValidationError, "#{destination.name} can't hold that much weight." if used + weight_of(entity) > c["weight"].to_f + 1e-9
            end
            if c["items"] && destination.items.size >= c["items"].to_i
              raise ValidationError, "#{destination.name} is full."
            end
          end
        end
        if destination.is_a?(Room) && v.no_drop
          raise ValidationError, "You can't put #{entity.name} down."
        end
        own = ItemData.bound(entity)
        if own && new_holder && !owner?(new_holder, own) && !destination.is_a?(Room)
          raise ValidationError, "#{entity.name} is bound to #{own['id']}."
        end
        if v.no_trade && new_holder && holder && !new_holder.equal?(holder)
          raise ValidationError, "#{entity.name} cannot be given away."
        end
        if v.unique == "owner" && new_holder && !new_holder.equal?(holder) && owns_proto?(new_holder, entity)
          raise ValidationError, "You can only have one #{entity.name}."
        end
        if (cap_vol = policy("carry_volume").to_f).positive? && destination.is_a?(Actor) && !destination.equal?(holder)
          _, _, vol = carried(destination)
          raise ValidationError, "#{destination.is_a?(Character) ? 'You have' : "#{destination.name} has"} no room for #{entity.name}." if vol + v.total_volume > cap_vol + 1e-9
        end
        _ = actor
      end

      def owns_proto?(actor, item)
        found = false
        actor.each_descendant { |d| found ||= d.is_a?(Item) && !d.equal?(item) && d.proto_id == item.proto_id }
        found
      end

      def owner?(actor, own)
        case own["mode"]
        when "character" then actor.is_a?(Character) && actor.name.casecmp?(own["id"].to_s)
        when "account" then actor.is_a?(Character) && actor.account_name.to_s.casecmp?(own["id"].to_s)
        when "faction" then actor.respond_to?(:standing) && actor.standing(own["id"]).positive? ||
                            actor.respond_to?(:proto_id) && actor.proto_id && world.prototype(actor.proto_id)&.[]("faction") == own["id"]
        when "quest" then actor.respond_to?(:quest_log) && actor.quest_log["active"].key?(own["id"].to_s)
        else true
        end
      end

      def bound_ok?(actor, item, _v = nil)
        own = ItemData.bound(item)
        own.nil? || owner?(actor, own)
      end

      # Binds an item to an actor (in a change_item block).
      def bind!(actor, _item, v, g)
        return if g["own"]

        mode = v.bind["mode"]
        id = case mode
             when "character" then actor.name
             when "account" then actor.is_a?(Character) ? actor.account_name : nil
             when "faction" then actor.respond_to?(:proto_id) && actor.proto_id ? world.prototype(actor.proto_id)&.[]("faction") : actor.reputation.max_by { |_, s| s }&.first
             when "quest" then v.bind["quest"]
             end
        g["own"] = { "mode" => mode, "id" => id } if id
      end

      # Staff: binds, unbinds or rebinds (administrative recovery).
      def rebind(item, mode: nil, to: nil, by:)
        change_item(item, history: ["rebound", "#{mode}:#{to} by #{by}"]) do |g|
          mode ? g["own"] = { "mode" => mode.to_s, "id" => to.to_s } : g.delete("own")
        end
        Log.audit("GEAR rebind #{item.id} #{mode}:#{to} by #{by}")
        item
      end

      def transferred(e)
        ent = e[:entity]
        return unless ent.is_a?(Item)

        from = Gear.holder?(e[:from]) ? e[:from] : (e[:from] && carrier_of_location(e[:from]))
        to = Gear.holder?(e[:to]) ? e[:to] : carrier_of(ent)
        release_moved_reservation(ent, from, to)
        inventory_changed(from) if from
        if to
          inventory_changed(to)
          v = gear?(ent) ? view(ent) : nil
          if v&.bind && v.bind["on"] == "acquire" && !ItemData.bound(ent)
            change_item(ent, history: ["bound", to.name]) { |g| bind!(to, ent, v, g) }
          end
          merge_stack(to, ent) if v&.stackable && e[:to].equal?(to)
        end
        worn_moved = @last_unequipped.equal?(ent)
        @last_unequipped = nil
        if from && !from.equal?(to)
          worn_moved ? refresh(from) : encumbrance_check(from)
        end
        encumbrance_check(to) if to
      end

      # Players can't move a reserved material, but the system can (a body's
      # belongings going into its corpse, staff): the job it was reserved for
      # can't go on without it, so it is cancelled (its other materials
      # come back), and nothing stays reserved for a job nobody has.
      def release_moved_reservation(item, from, to)
        job_id = ItemData.reserved(item) or return
        return if from && from.equal?(to)

        if from && reservation_live?(from, job_id)
          cancel_reservation(from, job_id, reason: "#{item.name} was taken away")
        elsif !(to && reservation_live?(to, job_id))
          change_item(item) { |g| g.delete("rsv") }
        end
      rescue ValidationError => err
        Log.warn("gear: releasing #{item.id} from #{job_id}: #{err.message}")
      end

      # Reservations belong to crafting jobs, or to another system that
      # reserves materials the same way (vehicle construction): such a
      # system registers an owner, answering whether a reservation id is
      # still one of its live jobs on an actor, and cancelling it.
      #   register_reservation_owner(:vehicles, live: ->(actor, id) { ... }, cancel: ->(actor, id, reason) { ... })
      def register_reservation_owner(name, live:, cancel:)
        (@reservation_owners ||= {})[name] = [live, cancel]
      end

      def unregister_reservation_owner(name) = @reservation_owners&.delete(name)

      def reservation_live?(actor, id)
        return true if find_job(actor, id)

        (@reservation_owners || {}).each_value.any? { |live, _| live.call(actor, id) }
      end

      def cancel_reservation(actor, id, reason:)
        return cancel_job(actor, id, reason: reason) if find_job(actor, id)

        (@reservation_owners || {}).each_value do |live, cancel|
          next unless live.call(actor, id)

          return cancel.call(actor, id, reason)
        end
        nil
      end

      # Reserves `units` of a stack (splitting off exactly that many) for
      # `id`. Returns the reserved item.
      def reserve_units(item, units, id)
        raise ValidationError, "#{item.name} is already in use." if ItemData.reserved(item) || ItemData.worn?(item)

        q = ItemData.qty(item)
        raise ValidationError, "#{item.name}: not enough (#{q} of #{units})." if q < units

        part = units < q ? split_stack(item, units) : item
        change_item(part) { |g| g["rsv"] = id }
        part
      end

      # Releases every item reserved for `id` that `actor` carries, joining
      # stacks back up.
      def release_reserved(actor, id, ids = nil)
        list = ids ? ids.filter_map { |i| world.find(i.to_s) } : actor.items.select { |i| ItemData.reserved(i) == id }
        list.each do |i|
          next unless ItemData.reserved(i) == id

          change_item(i) { |g| g.delete("rsv") }
          merge_stack(actor, i) if i.location.equal?(actor) && view(i).stackable
        end
      end

      def carrier_of_location(loc)
        return loc if Gear.holder?(loc)

        node = loc
        while node
          return node if Gear.holder?(node)

          node = node.respond_to?(:location) ? node.location : nil
        end
        nil
      end

      # The world's first resets fill it before this system runs, so
      # whoever stood in it at a start had nothing of what its prototype
      # equips it with, until it was killed and came back. What the block
      # spawns, for outfit_spawned! once every system runs.
      def spawned_during
        out = []
        events.subscribe(:entity_spawned, owner: :gear_first) { |e| out << e[:entity] }
        yield
        out
      ensure
        events.unsubscribe_owner(:gear_first)
      end

      # Those saved bare by an earlier version, and so restored bare, too:
      # whoever should have something and has nothing at all.
      def outfit_spawned!(list)
        return unless enabled?

        (list | world.npcs.to_a).each { |ent| outfit!(ent) if ent.location && ent.items.empty? }
      end

      # What its prototype says an NPC or a vehicle wears and wields.
      def outfit!(ent)
        return unless (ent.is_a?(Mobile) || ent.is_a?(Vehicle)) && ent.proto_id && (list = world.prototype(ent.proto_id)&.[]("equip"))

        list.each do |ref|
          item = world.spawn(ref, into: ent, spawned_by: "equip:#{ent.id}")
          v = view(item)
          equip(ent, item, force: true) if v.equippable?
        rescue ValidationError => err
          Log.debug("gear: #{ent.id} could not wear #{ref}: #{err.message}")
        end
      end

      def spawned(e)
        ent = e[:entity]
        outfit!(ent)
        return unless ent.is_a?(Item) && (holder = carrier_of(ent))

        inventory_changed(holder)
        # (the economy merges the coins it makes once its transaction commits)
        merge_stack(holder, ent) if ent.location.equal?(holder) && gear?(ent) && view(ent).stackable && !ent.instance_variable_get(:@merge_later)
        encumbrance_check(holder)
      end

      def encumbrance_relevant? = policy("encumbrance") && !@defs.all(:encumbrance).empty?

      def destroying(ent)
        return unless ent.is_a?(Item)

        holder = carrier_of(ent)
        return unless holder

        if ItemData.worn?(ent)
          ItemData.change(ent) { |g| g.delete("worn") }
          state(holder).worn = nil
          events.publish(:item_unequipped, actor: holder, item: ent, slots: [], reason: :destroyed)
        end
        # after it is gone (destroy completes the move first)
        @engine.completions.push(lambda {
          inventory_changed(holder)
          refresh(holder)
        })
        inventory_changed(holder)
      end

      # -- stacks ------------------------------------------------------------------------

      def stack_key(item)
        g = item.gear || {}
        key = [item.proto_id, item.name, g.except("n", "hist").hash, cosmetic_stack_key(item)]
        key << stack_apart.map { |k| item[k] } unless stack_apart.empty?
        key
      end

      # Item properties that keep stacks apart (1.0.0): a system that marks
      # whose an item is (property: deposited by, held for) adds their
      # names, so merging never moves units from one owner's stack into
      # another's. Empty by default: stacks as before.
      def stack_apart = (@stack_apart ||= [])

      # An item's own appearance (0.24.1): dyes, effects added or switched
      # off, customization, hidden effects. Items stack only with the same;
      # an item with a temporary effect never stacks (each keeps its own
      # end). nil for items with none, so ordinary stacks are as before.
      def cosmetic_stack_key(item)
        look = item["appearance"]
        return nil unless look.is_a?(Hash) && !look.empty?
        return [:own, item.id] if look["fx"].is_a?(Hash) && !Array(look["fx"]["temp"]).empty?

        look.hash
      end

      # Joins an item to an identical stack in the same place.
      def merge_stack(holder, item)
        # (an item already merged away, e.g. by the transfer hook, must not
        # be counted into a stack a second time)
        return unless item.world && item.location.equal?(holder)
        return if item.instance_variable_get(:@merge_later) # (joined when the money unit it moved in succeeds)
        return if ItemData.worn?(item) || ItemData.reserved(item)
        return if ascension_state?(item) # (1.0.0: never one stack for two items' records)

        v = view(item)
        key = stack_key(item)
        # (never into a stack an economy unit has set aside: coins about to
        # be spent go when it commits, and so would anything merged into them;
        # goods waiting to join a stack join it when the unit succeeds)
        target = holder.items.find do |o|
          !o.equal?(item) && o.proto_id == item.proto_id && !ItemData.worn?(o) && !ItemData.reserved(o) && !ascension_state?(o) && stack_key(o) == key &&
            ItemData.qty(o) < v.stack_limit && !o.instance_variable_get(:@value_moved) && !o.instance_variable_get(:@merge_later)
        end
        return unless target

        room = v.stack_limit - ItemData.qty(target)
        moving = [room, ItemData.qty(item)].min
        change_item(target) { |g| g["n"] = ItemData.qty(target) + moving }
        if moving >= ItemData.qty(item)
          world.destroy(item)
        else
          change_item(item) { |g| g["n"] = ItemData.qty(item) - moving }
        end
        @stats[:stack_merges] += 1
      end

      # Splits n off a stack into a new item next to it. Returns the new item.
      def split_stack(item, n)
        q = ItemData.qty(item)
        n = n.to_i
        raise ValidationError, "Split between 1 and #{q - 1}." unless n.between?(1, q - 1)
        raise ValidationError, "#{item.name} is being used for crafting." if ItemData.reserved(item)
        # (resources stored in an item belong to it: a copy would double them)
        raise ValidationError, "#{item.name} holds stored resources and can't be split." unless (ItemData.get(item)["advr"] || {}).empty?
        # (1.0.0: what an ascension or a specialization cost is recorded once,
        # for one item: a copy would give it twice)
        g0 = ItemData.get(item)
        raise ValidationError, "#{item.name} has been ascended or specialized and can't be split." if g0["spec"] || g0["asc"]

        copy = Item.from_h(item.to_h.merge("id" => YamiMUD::ID.generate("i")))
        copy["appearance"] = Gear.deep_copy(item["appearance"]) if item["appearance"].is_a?(Hash) # (its own state, not shared)
        ItemData.change(copy) { |g| g["n"] = n; g.delete("hist") }
        world.register(copy)
        copy.move_to(item.location)
        change_item(item) { |g| g["n"] = q - n }
        item_changed(copy) # (coins: the split-off part is counted where it is)
        world.mark_dirty(copy)
        copy
      end

      # Removes n from a stack (or the item). Returns the units removed.
      def take_units(item, n)
        q = ItemData.qty(item)
        if n >= q
          world.destroy(item)
          q
        else
          change_item(item) { |g| g["n"] = q - n }
          n
        end
      end
    end
  end
end
