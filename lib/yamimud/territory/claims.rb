# frozen_string_literal: true

module YamiMUD
  module Territory
    # Claiming, founding, boundaries, transfers and state (mixed into
    # Territory::System). Docs: docs/TERRITORY.md#claiming.
    #
    # Every change of hands is checked, paid for and recorded as one step:
    # the money (an economy unit, with an operation id so it can never be
    # taken twice), the territory's new state, its history and the audit
    # are written in the world's next snapshot together. Materials are
    # used up only once the payment has gone through.
    module Claims
      # -- state -------------------------------------------------------------------------------------

      def transition_ok?(from, to) = Array(TRANSITIONS[from.to_s]).include?(to.to_s)

      # Moves a territory to another state (only valid transitions, unless
      # forced by staff). Returns the territory.
      def change_state!(h, to, by: nil, why: nil, force: false)
        to = to.to_s
        raise ValidationError, "States: #{STATES.join(', ')}." unless STATES.include?(to)

        from = h.state
        return h if from == to
        raise ValidationError, "#{h.name} can't go from #{from} to #{to}." unless force || transition_ok?(from, to)

        raise ValidationError, "Nobody holds #{h.name}: assign a holder instead." if HELD.include?(to) && h.controller.nil?

        h.st["state"] = to
        h.st["since"] = now.round
        if !HELD.include?(to) && to != "pending" && !%w[protected restricted].include?(to)
          clear_holder!(h)
        end
        h.st.delete("pending") unless to == "pending"
        history!(h, "state", from: from, to: to, by: actor_ref(by), why: why&.to_s&.slice(0, 200))
        dirty!(h)
        publish(:territory_state_changed, territory: h.id, from: from, to: to, by: by, why: why)
        h
      end

      def clear_holder!(h)
        h.st["controller"] = nil
        %w[officers sovereign_officers permits offer policies quota].each { |k| h.st.delete(k) }
        (h.st["upkeep"] ||= {}).merge!("arrears" => 0, "suspended" => false)
        h.st["upkeep"].delete("due")
      end

      # Sets who holds a territory (claimed), with its history and events.
      def set_controller!(h, ctrl, by:, method:, why: nil, event: :territory_claimed, price: nil)
        before = h.controller
        from_state = h.state
        unless ctrl == before
          %w[officers sovereign_officers permits offer policies quota].each { |k| h.st.delete(k) }
        end
        h.st["controller"] = ctrl
        h.st["state"] = "claimed"
        h.st["since"] = now.round
        h.st.delete("pending")
        h.st["seen"] = now.round
        up = (h.st["upkeep"] ||= {})
        up["arrears"] = 0
        up["suspended"] = false
        up["due"] = (now + (upkeep_spec(h)["every"].to_f * 3600)).round if upkeep_spec(h)
        history!(h, event.to_s.delete_prefix("territory_"), from: before, to: ctrl, by: actor_ref(by), method: method&.to_s,
                                                            price: price, why: why&.to_s&.slice(0, 200))
        dirty!(h)
        index_changed!
        payload = { territory: h.id, controller: ctrl, from: before, by: by, method: method&.to_s }
        publish(event, **payload)
        publish(:territory_state_changed, territory: h.id, from: from_state, to: "claimed", by: by, why: why) unless from_state == "claimed"
        h
      end

      # -- requirements ------------------------------------------------------------------------------

      def spec_of(h, key) = h[key]

      def claim_cost(h, method)
        if method.to_s == "purchase"
          price = h["price"] or raise ValidationError, "#{h.name} isn't for sale."
          { "amount" => price, "currency" => h["cost"]&.[]("currency"), "to" => h["cost"]&.[]("to") }
        else
          h["cost"]
        end
      end

      def count_items(c, ref) = c.items.select { |i| i.proto_id == ref }.sum { |i| Gear::ItemData.qty(i) }

      def proto_name(ref) = world.prototype(ref)&.name || ref

      # What a claim still needs (a list of reasons; empty: everything is
      # met). Checked for the actor, where it stands.
      def unmet(c, h, method: "unoccupied", ctrl: nil, room: nil)
        out = []
        room ||= c.room
        ok, why = Gear::Conditions.check(@engine, c, h["requires"])
        out << why.to_s unless ok
        (h["materials"] || {}).each do |ref, n|
          out << "#{n.to_i} x #{proto_name(ref)}" if count_items(c, ref) < n.to_i
        end
        if method.to_s == "marker" || !Array(h["markers"]).empty?
          refs = Array(h["markers"])
          if !refs.empty? && !(room && room.contents.any? { |i| i.is_a?(Item) && refs.include?(i.proto_id) })
            out << "a marker here (#{refs.map { |r| proto_name(r) }.join(' or ')})"
          end
        end
        if (min = h["min_members"].to_i).positive? && ctrl && !ctrl.start_with?("c:")
          have = world.players.count { |p| member?(p, ctrl) }
          out << "#{min} members of #{ctrl} in the world (#{have} now)" if have < min
        end
        if (cost = claim_cost(h, method)) && cost["amount"].to_f.positive?
          cur = currency_for(cost, room)
          have = cur ? YamiMUD.best_effort("territory: purse") { @engine.economy.carried(c, cur) }.to_i : 0
          out << "#{money_text(cur, cost['amount'])} (you have #{money_text(cur, have)})" if have < cost["amount"].to_f.ceil
        end
        out
      end

      def currency_for(cost, room = nil)
        cost["currency"]&.to_s || YamiMUD.best_effort("territory: currency") { @engine.economy.default_currency(room) }
      end

      def money_text(cur, n)
        YamiMUD.best_effort("territory: money") { @engine.economy.fmt(cur, n.to_f.ceil) } || "#{n.to_f.ceil} #{cur}"
      end

      # Where money paid for a territory goes: a named treasury, else the
      # treasury of the territory it is in, else out of the economy.
      def payee_account(h, to = nil)
        eco = @engine.economy
        name = to || (parent(h)&.then { |p| p.held? ? p.treasury : nil })
        name && eco.treasury!(eco.treasury_id(name))
      end

      def check_claimant!(c, h, ctrl, method)
        type = h.type
        check_controller_kind!(h, ctrl)
        raise ValidationError, "You don't speak for #{ctrl}." unless acts_for?(c, ctrl) || method.to_s == "admin"

        check_limit!(h, ctrl)
        if type["adjacent"] && !%w[admin transfer grant].include?(method.to_s)
          mine = @holdings.values.select { |x| x.type.equal?(type) && x.controller == ctrl && x != h }
          unless mine.empty? || mine.any? { |x| borders?(x, h) }
            raise ValidationError, "#{h.name} must border land #{ctrl} already holds."
          end
        end
        # (a subdivision: the territory it is in must allow claims within it)
        ancestors(h).each do |p|
          next unless p.governing?
          raise ValidationError, format(DENIED["claims"], p.name) if decide(c, p, "claims") == :deny && method.to_s != "admin"
        end
      end

      # Territories of a type a controller holds or is claiming (pending
      # claims count: no limit is passed by claiming several at once).
      def held_count(type, ctrl, except = nil)
        @holdings.values.count do |x|
          x.type.equal?(type) && !x.equal?(except) && (x.controller == ctrl || (x.state == "pending" && x.st.dig("pending", "as") == ctrl))
        end
      end

      def check_limit!(h, ctrl)
        lim = h.type["limit"].to_i
        return unless lim.positive? && held_count(h.type, ctrl, h) >= lim

        raise ValidationError, "#{ctrl} holds as many #{h.type.name.downcase} territories as it may (#{lim})."
      end

      # Whether a controller of this kind may hold a territory of this type.
      def check_controller_kind!(h, ctrl)
        kind = ctrl.split(":", 2).first
        raise ValidationError, "Nobody can hold land as #{kind}." unless BUILTIN_CONTROLLERS.include?(kind) || @defs.hooks[:memberships].key?(kind)

        allowed = h.type["controllers"]
        return if allowed.nil? || Array(allowed).include?(kind)

        raise ValidationError, "A #{h.type.name.downcase} is held by #{allowed.join(' or ')}, not #{kind}."
      end

      # Why a territory can't be claimed at all (nil: it can).
      def claimable_refusal(h, founding: false)
        return "#{h.name} is protected: it can't be claimed." if h.protected?
        return "#{h.name} is restricted: it can't be claimed." if h.state == "restricted"
        return "#{h.name} is being claimed already." if h.state == "pending"
        return "#{h.name} is held by #{controller_name(h.controller)}." unless OPEN.include?(h.state)
        return "#{h.name} can't be claimed." unless h.type["claimable"] || founding

        nil
      end

      # -- claiming ----------------------------------------------------------------------------------

      # Claims a territory for a controller (default: the character).
      # method: unoccupied, purchase, marker, quest, contract, grant, admin.
      # Quests, contracts and grants are the game's to award (the API,
      # with requirements: false); admin is staff's.
      def claim!(c, h, as: nil, method: "unoccupied", requirements: true, why: nil, founding: false, authorized: false)
        active!
        method = method.to_s
        raise ValidationError, "Methods: #{METHODS.join(', ')}." unless METHODS.include?(method)

        method = check_method!(c, h, method, requirements: requirements, authorized: authorized)

        ctrl = as ? Territory.controller!(as) : self_ref(c)
        if (why_not = claimable_refusal(h, founding: founding))
          raise ValidationError, why_not unless method == "admin"
        end
        if requirements && method != "admin"
          raise ValidationError, "You must be in #{h.name} to claim it." unless c.room && includes?(h, c.room)
          if (w = world_refusal(c.room, "claims")) || world.restricted?(c.room, "no_claim")
            raise ValidationError, w || "Land here can't be claimed."
          end
        end
        check_claimant!(c, h, ctrl, method)
        # (all of its land, before anything is paid, used up or changes hands; staff assignment overrides)
        if method != "admin" && (why_land = boundary_refusal(h))
          raise ValidationError, "#{h.name} can't be claimed: #{why_land}."
        end
        if requirements && method != "admin"
          missing = unmet(c, h, method: method, ctrl: ctrl)
          raise ValidationError, "To claim #{h.name} you need: #{missing.join('; ')}." unless missing.empty?
        end
        ev = publish(:before_territory_claim, territory: h.id, character: c, controller: ctrl, method: method)
        raise ValidationError, (ev.cancel_reason || "You can't claim #{h.name} now.") if ev.respond_to?(:cancelled?) && ev.cancelled?

        cost = requirements && method != "admin" ? claim_cost(h, method) : nil
        paid = pay_for!(c, h, cost, "claim", op: op_id(h, "claim")) if cost
        use_materials!(c, h["materials"]) if requirements && method != "admin"
        secs = h["establish"].to_f
        if secs.positive? && method != "admin"
          from = h.state
          h.st["pending"] = { "by" => c.id, "bn" => c.name, "as" => ctrl, "until" => (now + secs).round, "method" => method }
          h.st["state"] = "pending"
          h.st["since"] = now.round
          history!(h, "pending", by: actor_ref(c), to: ctrl, method: method, price: paid)
          dirty!(h)
          publish(:territory_state_changed, territory: h.id, from: from, to: "pending", by: c, why: "claim")
          return h
        end
        set_controller!(h, ctrl, by: c, method: method, why: why, price: paid)
      end

      # Which methods reach claim! from where. Players choose among
      # PLAYER_METHODS (land with a price is always bought, whichever they
      # name); quests and contracts are the game's awards (requirements:
      # false, or authorized: true); grants and transfers have their own
      # paths (grant!, accept_transfer!); admin is staff's; conquest waits
      # for warfare. Returns the method in force.
      def check_method!(c, h, method, requirements:, authorized:)
        case method
        when "conquest" then raise ValidationError, "Conquest belongs to warfare, which this world doesn't have yet."
        when "grant" then raise ValidationError, "Land is granted by the holder of the land around it ('territory grant')."
        when "transfer" then raise ValidationError, "Land changes hands by an offer its holder makes ('territory transfer', 'territory accept')."
        when "admin" then raise ValidationError, "Only staff assign territories." unless staff?(c) || authorized
        when *AWARD_METHODS
          raise ValidationError, "A #{method} claim is the game's to award, not yours to make." unless authorized || !requirements
        end
        return "purchase" if h["price"] && PLAYER_METHODS.include?(method) && requirements
        raise ValidationError, "#{h.name} isn't for sale." if method == "purchase" && !h["price"]

        method
      end

      # A unique operation id for a payment about a territory (the
      # economy never takes the same operation twice).
      def op_id(h, what)
        h.st["ops"] = h.st["ops"].to_i + 1
        "territory:#{h.id}:#{what}:#{h.st['ops']}:#{h.st['since']}"
      end

      # Charges a cost (one economy unit). Returns what was paid.
      def pay_for!(c, h, cost, what, op:)
        amount = cost["amount"].to_f.ceil
        return 0 unless amount.positive?

        eco = @engine.economy
        cur = currency_for(cost, c.room) or raise ValidationError, "There is no money in this world to pay with."
        raise ValidationError, "You need #{money_text(cur, amount)}." if eco.carried(c, cur) < amount

        to = payee_account(h, cost["to"])
        eco.atomic do
          eco.charge(c, cur, amount, to: to, sink: "territory_#{what}", op: op, meta: { "territory" => h.id })
        end
        amount
      end

      def use_materials!(c, mats)
        (mats || {}).each do |ref, n|
          left = n.to_i
          c.items.select { |i| i.proto_id == ref }.each do |i|
            break if left <= 0

            left -= @engine.gear.enabled? ? @engine.gear.take_units(i, left) : (world.destroy(i) && 1)
          end
        end
      end

      # A pending claim whose time has come: claimed, if its claimant can
      # still speak for the controller and nothing else holds it.
      def settle_pending!(h, at = now)
        p = h.st["pending"] or return
        return if p["until"].to_f > at

        c = pending_claimant(p)
        ctrl = p["as"].to_s
        if (why = pending_refusal(h, c, ctrl, p))
          history!(h, "claim_failed", to: ctrl, by: "c:#{p['by']}", why: why)
          change_state!(h, "unclaimed", by: nil, why: "claim failed: #{why}", force: true)
          publish(:territory_claim_failed, territory: h.id, controller: ctrl, character: p["by"], why: why)
          c.send_text("{yellow}Your claim on #{h.name} fails: #{why}.{x}") if c&.world && c.respond_to?(:send_text)
          return
        end
        set_controller!(h, ctrl, by: c || "c:#{p['by']}", method: p["method"], why: "established")
      end

      # The character who made a pending claim: in the world, or as saved
      # (an offline claimant is checked as they were when they left).
      def pending_claimant(p)
        c = world.find(p["by"].to_s)
        return c if c.is_a?(Character)

        name = p["bn"].to_s
        name = p["bn"] = saved_name_of(p["by"]).to_s if name.empty? # (a claim made before claimant names were kept)
        return nil if name.empty?

        loaded = YamiMUD.best_effort("territory: claimant") { @engine.players.load(name) }
        loaded.is_a?(Character) && loaded.id == p["by"].to_s ? loaded : nil
      end

      # The saved character name of a character id (looked up in the
      # player files; only for pending claims made before names were kept).
      def saved_name_of(id)
        ps = @engine.players
        YamiMUD.best_effort("territory: claimant name") do
          ps.names.find do |n|
            doc = @engine.store.read_json(ps.path(n))
            doc.is_a?(Hash) && doc["id"].to_s == id.to_s
          end
        end
      end

      # Why a territory's land can't be taken now, room by room (whatever
      # it is made of: rooms, areas, zones, rooms added): rooms closed to
      # claims, protected or restricted land around them, another territory
      # of its level that holds one, rooms outside its parent. nil: none.
      # Checked by immediate claims and grants before anything is paid or
      # used up, and again when a pending claim completes.
      def boundary_refusal(h)
        ids = room_ids(h)
        rooms = ids.filter_map { |id| world.room(id) }
        return "none of its places exist any more" if rooms.empty?

        par = parent(h)
        rooms.each do |r|
          return "land there can no longer be claimed (#{ANSI.strip(r.name)})" if world.restricted?(r, "no_claim") || world_refusal(r, "claims")
          return "#{ANSI.strip(r.name)} is outside #{par.name}" if par && !includes?(par, r)

          at(r).each do |x|
            next if x.equal?(h)
            return "#{x.name} is protected" if x.protected? && x.level <= h.level
            return "#{x.name} is restricted" if x.state == "restricted" && x.level <= h.level
            return "#{x.name} holds #{ANSI.strip(r.name)}" if x.level == h.level
          end
        end
        nil
      end

      # Why a claim being established can't be completed now (nil: it
      # can): everything checked when it was made, checked again.
      def pending_refusal(h, c, ctrl, p)
        return "the claimant is gone" unless c
        return "#{h.name} is now protected" if h["protected"] == true
        return "the claimant no longer speaks for #{controller_name(ctrl)}" unless p["method"] == "admin" || acts_for?(c, ctrl)

        check_controller_kind!(h, ctrl)
        check_limit!(h, ctrl)
        unless p["method"] == "admin"
          ancestors(h).each do |a|
            return format(DENIED["claims"], a.name).delete_suffix(".") if a.governing? && decide(c, a, "claims") == :deny
          end
          if (why = boundary_refusal(h))
            return why
          end
        end
        ev = publish(:before_territory_claim, territory: h.id, character: c, controller: ctrl, method: p["method"], completing: true)
        return (ev.cancel_reason || "it was refused").to_s.delete_suffix(".") if ev.respond_to?(:cancelled?) && ev.cancelled?

        nil
      rescue ValidationError => e
        e.message.delete_suffix(".")
      end

      # The claimant (or staff) abandons a claim in progress (nothing paid
      # comes back: it was the cost of trying).
      def cancel_claim!(by, h)
        p = h.st["pending"] or raise ValidationError, "No claim on #{h.name} is in progress."
        raise ValidationError, "That claim isn't yours." unless p["by"] == by.id || acts_for?(by, p["as"]) || staff?(by)

        change_state!(h, "unclaimed", by: by, why: "claim cancelled")
      end

      # -- founding ----------------------------------------------------------------------------------

      def foundable_types = @defs.all(:type).values.select { |t| t["foundable"] }

      # Founds a new territory of a foundable type here: the room it
      # starts with; inside the territory of a parent type, if the type
      # names one (which must allow claims within it).
      def found!(c, type_id, name, as: nil)
        active!
        type = @defs.find(:type, type_id) || @defs.type(type_id) or raise ValidationError, "There is no such kind of territory."
        raise ValidationError, "A #{type.name.downcase} can't be founded; claim one." unless type["foundable"]

        room = c.room or raise ValidationError, "You are nowhere."
        name = name.to_s.strip.gsub(/\s+/, " ")
        raise ValidationError, "Name it (2-40 letters)." unless name.match?(/\A[\p{L}\p{N}][\p{L}\p{N} '\-]{1,39}\z/)
        raise ValidationError, "There is already a territory called #{name}." if @holdings.values.any? { |x| x.name.casecmp?(name) }

        check_room_free!(room, type)
        parent = nil
        unless Array(type["parents"]).empty?
          parent = at(room).reverse.find { |x| Array(type["parents"]).include?(x.type.id) }
          raise ValidationError, "A #{type.name.downcase} is founded inside a #{type['parents'].join(' or ')}." unless parent
        end
        id = new_id(name)
        st = { "id" => id, "def" => { "name" => name, "type" => type.id, "rooms" => [room.id], "parent" => parent&.id, "seat" => room.id }.compact,
               "state" => "unclaimed", "controller" => nil, "since" => now.round, "history" => [], "founder" => c.id }
        h = Holding.new(id, nil, type, st)
        @holdings[id] = h
        reindex!
        begin
          claim!(c, h, as: as, method: "unoccupied", founding: true)
        rescue StandardError
          @holdings.delete(id)
          reindex!
          raise
        end
        @states[id] = st
        @global["seq"] = @global["seq"].to_i + 1
        dirty_global!
        history!(h, "founded", by: actor_ref(c), to: h.controller || h.st.dig("pending", "as"), room: room.id)
        dirty!(h)
        publish(:territory_founded, territory: id, character: c, type: type.id, room: room.id)
        h
      end

      def new_id(name)
        base = name.downcase.gsub(/[^a-z0-9]+/, "_").gsub(/\A_+|_+\z/, "")
        base = "land" if base.empty? || !base.match?(/\A[a-z]/)
        base = base[0, 30]
        n = @global["seq"].to_i + 1
        n += 1 while @holdings.key?("#{base}_#{n}") || @defs.territory("#{base}_#{n}") || @states.key?("#{base}_#{n}")
        "#{base}_#{n}"
      end

      # A room may join a territory of this type: no territory of the same
      # level has it, nothing protected covers it, the world allows claims.
      def check_room_free!(room, type, except: nil)
        raise ValidationError, "Land here can't be claimed." if world.restricted?(room, "no_claim") || world_refusal(room, "claims")

        at(room).each do |x|
          next if x.equal?(except)
          raise ValidationError, "#{x.name} is protected: its land can't be claimed." if x.protected? && x.level <= type["level"].to_i
          raise ValidationError, "#{x.name} already holds this place." if x.level == type["level"].to_i
        end
      end

      # -- boundaries --------------------------------------------------------------------------------

      def neighbours(room_id)
        r = world.room(room_id) or return []
        r.exits.each_value.filter_map { |ex| ex.to&.to_s }
      end

      # Whether two territories share a border (an exit between them).
      def borders?(a, b)
        ra = room_ids(a)
        rb = room_ids(b).to_set
        ra.any? { |r| neighbours(r).any? { |n| rb.include?(n) } }
      end

      # Its border rooms: {room id => [[direction, room id, territory or nil], ...]}.
      def borders(h)
        mine = room_ids(h).to_set
        out = {}
        mine.each do |rid|
          r = world.room(rid) or next
          r.exits.each do |dir, ex|
            to = ex.to.to_s
            next if mine.include?(to)

            other = (tr = world.room(to)) ? at(tr).select { |x| x.level == h.level }.last : nil
            (out[rid] ||= []) << [dir.to_s, to, other&.id]
          end
        end
        out
      end

      def connected?(ids)
        return true if ids.size <= 1

        set = ids.to_set
        seen = Set[ids.first]
        queue = [ids.first]
        until queue.empty?
          neighbours(queue.shift).each do |n|
            next unless set.include?(n) && !seen.include?(n)

            seen << n
            queue << n
          end
        end
        seen.size == set.size
      end

      def check_contained!(h, room)
        p = parent(h) or return
        raise ValidationError, "#{room.name} is outside #{p.name}, which #{h.name} is part of." unless includes?(p, room)
      end

      # Adds the room the actor stands in (staff: any room) to a territory.
      def expand!(c, h, room = nil)
        active!
        room ||= c.room
        raise ValidationError, "You don't govern #{h.name}." unless authority?(c, h) || staff?(c)
        # (1.0.7: a protected territory with a holder may still grow; protection keeps others out, not its holder)
        raise ValidationError, "#{h.name} isn't held." unless h.held? || (h.state == "protected" && h.controller)
        raise ValidationError, "#{h.name} already has #{room.name}." if includes?(h, room)

        check_room_free!(room, h.type, except: h)
        check_contained!(h, room)
        if (max = h["max_rooms"].to_i).positive? && room_ids(h).size >= max
          raise ValidationError, "#{h.name} is as large as #{Appearance::Grammar.with_article(h.type.name.downcase)} may be (#{max} places)."
        end
        if h["contiguous"] && !neighbours(room.id).any? { |n| (r = world.room(n)) && includes?(h, r) }
          raise ValidationError, "#{room.name} doesn't border #{h.name}."
        end
        unless staff?(c)
          ancestors(h).each { |p| raise ValidationError, format(DENIED["claims"], p.name) if p.governing? && decide(c, p, "claims") == :deny }
          ev = publish(:before_territory_claim, territory: h.id, character: c, controller: h.controller, method: "expand", room: room.id)
          raise ValidationError, (ev.cancel_reason || "You can't claim this place now.") if ev.respond_to?(:cancelled?) && ev.cancelled?

          cost = h["expand_cost"]
          pay_for!(c, h, cost, "expand", op: op_id(h, "expand")) if cost
        end
        if Array(h.st["rooms_del"]).include?(room.id)
          h.st["rooms_del"].delete(room.id)
        else
          (h.st["rooms_add"] ||= []) << room.id
        end
        h.st["rooms_add"]&.uniq!
        reindex!
        history!(h, "expanded", by: actor_ref(c), room: room.id)
        dirty!(h)
        publish(:territory_expanded, territory: h.id, room: room.id, by: c)
        h
      end

      # Gives up one room of a territory (not its last, not one a
      # subdivision holds, never splitting a contiguous territory).
      def contract!(c, h, room)
        active!
        raise ValidationError, "You don't govern #{h.name}." unless authority?(c, h) || staff?(c)
        raise ValidationError, "#{room.name} isn't part of #{h.name}." unless includes?(h, room)

        ids = room_ids(h)
        raise ValidationError, "#{room.name} is all #{h.name} has: relinquish it instead." if ids.size <= 1
        if (kid = children(h).find { |k| includes?(k, room) })
          raise ValidationError, "#{kid.name} holds #{room.name}: it must give it up first."
        end
        raise ValidationError, "Giving up #{room.name} would split #{h.name} in two." if h["contiguous"] && !connected?(ids - [room.id])

        if Array(h.st["rooms_add"]).include?(room.id)
          h.st["rooms_add"].delete(room.id)
        else
          (h.st["rooms_del"] ||= []) << room.id
          h.st["rooms_del"].uniq!
        end
        h.st.dig("def", "rooms")&.delete(room.id)
        reindex!
        history!(h, "contracted", by: actor_ref(c), room: room.id)
        dirty!(h)
        publish(:territory_contracted, territory: h.id, room: room.id, by: c)
        h
      end

      # The controller gives a territory up: unclaimed again (a founded
      # one is gone). Its subdivisions stay as they are; its treasury stays
      # with the land.
      def relinquish!(c, h, why: nil)
        active!
        raise ValidationError, "You don't govern #{h.name}." unless sovereign?(c, h) || staff?(c)
        raise ValidationError, "#{h.name} isn't held." unless h.held? || h.state == "pending"

        before = h.controller
        if h.founded? && children(h).empty?
          history!(h, "relinquished", by: actor_ref(c), from: before, why: why)
          publish(:territory_relinquished, territory: h.id, controller: before, by: c, removed: true)
          forget!(h)
          return nil
        end
        change_state!(h, "unclaimed", by: c, why: why || "relinquished", force: true)
        publish(:territory_relinquished, territory: h.id, controller: before, by: c, removed: false)
        h
      end

      # -- transfers ---------------------------------------------------------------------------------

      def offer_transfer!(c, h, to, price: nil, currency: nil)
        active!
        raise ValidationError, "You don't speak for #{h.name}'s holder." unless sovereign?(c, h) || staff?(c)
        raise ValidationError, "#{h.name} isn't held." unless h.held?

        to = Territory.controller!(to, "the new holder")
        raise ValidationError, "#{h.name} is #{controller_name(to)}'s already." if to == h.controller

        check_controller_kind!(h, to)
        price = price.to_i
        raise ValidationError, "A price is a whole amount." if price.negative?

        cur = currency || YamiMUD.best_effort("territory: currency") { @engine.economy.default_currency(c.room) }
        h.st["offer"] = { "to" => to, "price" => price, "currency" => (price.positive? ? cur : nil), "by" => c.id,
                          "until" => (now + (policy("offer_hours").to_f * 3600)).round }.compact
        history!(h, "offered", by: actor_ref(c), to: to, price: price.positive? ? price : nil)
        dirty!(h)
        publish(:territory_transfer_offered, territory: h.id, to: to, price: price, by: c)
        h.st["offer"]
      end

      # The other side accepts (paying the price, if any, to the holder).
      def accept_transfer!(c, h)
        active!
        o = h.st["offer"] or raise ValidationError, "Nobody has offered you #{h.name}."
        if o["until"].to_f <= now
          h.st.delete("offer")
          dirty!(h)
          raise ValidationError, "The offer of #{h.name} has run out."
        end
        raise ValidationError, "That offer isn't to you." unless acts_for?(c, o["to"])

        seller = h.controller
        check_claimant!(c, h, o["to"], "transfer")
        price = o["price"].to_i
        if price.positive?
          eco = @engine.economy
          cur = o["currency"]
          raise ValidationError, "You need #{money_text(cur, price)}." if eco.carried(c, cur) < price

          to = seller_account(h, seller)
          eco.atomic do
            eco.charge(c, cur, price, to: to, sink: "territory_purchase", op: op_id(h, "transfer"),
                                      meta: { "territory" => h.id })
          end
        end
        set_controller!(h, o["to"], by: c, method: "transfer", event: :territory_transferred, price: price.positive? ? price : nil)
      end

      def seller_account(h, seller)
        eco = @engine.economy
        if seller.to_s.start_with?("c:")
          eco.payee(seller.delete_prefix("c:"))
        else
          eco.treasury!(eco.treasury_id(h.treasury))
        end
      end

      def decline_transfer!(c, h)
        o = h.st["offer"] or raise ValidationError, "Nothing about #{h.name} is on offer."
        raise ValidationError, "That offer isn't yours to end." unless acts_for?(c, o["to"]) || sovereign?(c, h) || staff?(c)

        h.st.delete("offer")
        history!(h, "offer_withdrawn", by: actor_ref(c))
        dirty!(h)
        true
      end

      # The holder of the territory above grants a subdivision (unheld) to
      # a controller: no requirements, no cost.
      def grant!(c, h, to)
        active!
        p = parent(h) or raise ValidationError, "#{h.name} isn't part of a larger territory."
        raise ValidationError, "You can't grant land within #{p.name}." unless sovereign?(c, p) || staff?(c)
        raise ValidationError, "#{p.name} isn't held: there is nobody to grant its land." unless p.held? || staff?(c)
        raise ValidationError, "#{h.name} is protected: it can't be granted." if h.protected?
        raise ValidationError, "#{h.name} is restricted: it can't be granted." if h.state == "restricted"
        raise ValidationError, "#{h.name} is being claimed." if h.state == "pending"
        raise ValidationError, "#{h.name} is held by #{controller_name(h.controller)}." if h.held? && h.controller != p.controller

        to = Territory.controller!(to, "the grantee")
        raise ValidationError, "#{h.name} is #{controller_name(to)}'s already." if to == h.controller

        check_controller_kind!(h, to)
        check_limit!(h, to)
        if (why_land = boundary_refusal(h))
          raise ValidationError, "#{h.name} can't be granted: #{why_land}."
        end
        prev = h.controller
        set_controller!(h, to, by: c, method: "grant", event: prev ? :territory_transferred : :territory_claimed)
      end

      # Staff set a territory's holder (or none), whatever its state.
      def assign!(by, h, ctrl, why: nil)
        raise ValidationError, "Only staff assign territories." unless by.nil? || staff?(by) || by.is_a?(String)

        if ctrl.nil? || ctrl.to_s.empty? || ctrl.to_s == "none"
          return change_state!(h, "unclaimed", by: by, why: why || "assigned to nobody", force: true)
        end

        ctrl = Territory.controller!(ctrl)
        prev = h.controller
        set_controller!(h, ctrl, by: by, method: "admin", why: why, event: prev ? :territory_transferred : :territory_claimed)
      end

      # -- officers ----------------------------------------------------------------------------------

      # Officers govern a territory for its holder. Only those who act for
      # the holder appoint them; with sovereignty: true they may also give
      # it away (transfer, relinquish, grant within it), which officers
      # otherwise never may.
      def delegate!(c, h, who, sovereignty: false)
        raise ValidationError, "You don't speak for #{h.name}'s holder." unless (h.controller && acts_for?(c, h.controller)) || staff?(c)

        ((h.st["officers"] ||= []) << who.id).uniq!
        ((h.st["sovereign_officers"] ||= []) << who.id).uniq! if sovereignty
        history!(h, "delegated", by: actor_ref(c), to: "c:#{who.id}", sovereignty: sovereignty || nil)
        dirty!(h)
        true
      end

      def dismiss!(c, h, who_id)
        raise ValidationError, "You don't speak for #{h.name}'s holder." unless (h.controller && acts_for?(c, h.controller)) || staff?(c)
        raise ValidationError, "They aren't an officer of #{h.name}." unless Array(h.st["officers"]).delete(who_id)

        Array(h.st["sovereign_officers"]).delete(who_id)
        history!(h, "dismissed", by: actor_ref(c), to: "c:#{who_id}")
        dirty!(h)
        true
      end

      # Whether c may give a territory away: acts for its holder, or is an
      # officer explicitly given sovereignty.
      def sovereign?(c, h)
        return false unless c.is_a?(Character) && h.controller

        acts_for?(c, h.controller) || Array(h.st["sovereign_officers"]).include?(c.id)
      end

      # A readable name for a controller.
      def controller_name(ref)
        return "nobody" unless ref

        kind, id = ref.to_s.split(":", 2)
        case kind
        when "c"
          c = world.find(id)
          return c.name if c.respond_to?(:name) && c.is_a?(Character)

          ((@saved_names ||= {})[id] ||= saved_name_of(id)&.capitalize) || id
        when "faction"
          e = faction_entry(id)
          (e.respond_to?(:name) ? e.name : (e.is_a?(Hash) && e["name"])) || id.tr("_", " ")
        when "alliance" then @defs.alliance(id)&.name || id.tr("_", " ")
        else id.tr("_", " ")
        end
      end
    end
  end
end
