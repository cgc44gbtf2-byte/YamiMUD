# frozen_string_literal: true

module YamiMUD
  module Vehicles
    # Ownership, permissions, registration, renting, buying and selling,
    # storage (garages, stables, hangars) and towing (mixed into System).
    #
    #   "own": {"o": "c:aria" | "f:guild" | "n:<npc id>",   owner (none: unowned)
    #           "co": [refs],                               co-owners (shared ownership)
    #           "acl": {ref => [access]},                   what others may do
    #           "public": [access],                         what anyone may do (a ferry: board)
    #           "rent": {"to": ref, "until": wall time},    a renter has use, not ownership
    #           "reg": "V-1A2B3C",                          registration
    #           "parked": room id}                          stored in a garage/stable/hangar
    #
    # A vehicle is a world entity: owning it is a reference to it, never a
    # copy in an inventory or an account, so it cannot be duplicated by
    # being sold, given or stored.
    module Ownership
      ACCESS = %w[board drive cargo crew modify transfer park].freeze

      def own(v) = vd(v)["own"] || {}

      def owners(v) = [own(v)["o"], *Array(own(v)["co"])].compact

      def staff?(actor) = actor.is_a?(Character) && %w[admin owner].include?(world.role_of&.call(actor).to_s)

      def owner?(actor, v)
        o = own(v)["o"]
        return false unless o

        r = ref(actor)
        return true if owners(v).include?(r)

        if o.start_with?("f:") && actor.respond_to?(:standing)
          return actor.standing(o[2..]) >= (own(v)["min_standing"] || 1).to_i
        end
        false
      end

      # The vehicles and mounts that are this character's own.
      def owned_by(char) = (r = ref(char)) ? @vehicles.each_value.select { |v| owners(v).include?(r) } : []

      def renter?(actor, v)
        rent = own(v)["rent"] or return false
        if rent["until"].to_f <= wall_now
          own_h(v).delete("rent")
          dirty(v)
          return false
        end
        rent["to"] == ref(actor)
      end

      # May `actor` do `access` (board, drive, cargo, crew, modify,
      # transfer, park) with `v`?
      def allowed?(actor, v, access)
        access = access.to_s
        return true if staff?(actor)
        return true if owner?(actor, v)
        return true if renter?(actor, v) && !%w[transfer modify].include?(access)

        o = own(v)
        return true if Array(o["public"]).include?(access) || Array(o["public"]).include?("all")
        return true if Array(o.dig("acl", ref(actor))).then { |l| l.include?(access) || l.include?("all") }
        # Crew: anyone the owner lets drive may also crew and board.
        return true if access != "drive" && Array(o.dig("acl", ref(actor))).include?("drive")
        # An NPC working for the same faction, or the owner's own NPC.
        return true if actor.is_a?(Mobile) && o["o"].to_s.start_with?("f:") && actor.respond_to?(:proto_id) &&
                       world.prototype(actor.proto_id)&.[]("faction") == o["o"][2..]
        # Unowned: anyone may use it (a wild horse still has to agree).
        o["o"].nil? && !o["rent"] && access != "transfer"
      end

      def check_access!(actor, v, access)
        if access.to_s == "transfer" && (l = lien(v))
          raise ValidationError, "#{v.name} is pledged as collateral (#{l['for']}): it can't change hands until that is settled."
        end
        return if allowed?(actor, v, access)

        what = { "board" => "board", "drive" => "take the controls of", "cargo" => "use the cargo of", "crew" => "crew",
                 "modify" => "modify", "transfer" => "give away", "park" => "park" }[access.to_s] || access
        raise ValidationError, "#{v.name} isn't yours to #{what}."
      end

      def own_h(v) = (vd(v)["own"] ||= {})

      def owner_name(v)
        o = own(v)["o"] or return "nobody"
        case o[0, 2]
        when "c:" then o[2..].capitalize
        when "f:" then gameplay_faction_name(o[2..])
        else world.find(o[2..])&.name || "someone"
        end
      end

      def gameplay_faction_name(id)
        rec = world.geography.records.dig("faction", id)
        rec.is_a?(Hash) && rec["name"] ? rec["name"] : id.tr("_", " ")
      end

      # Sets the owner (an actor, or "f:<faction>"). Registration follows
      # the vehicle, not the owner.
      def set_owner(v, who, by: nil, force: false)
        r = who.is_a?(String) ? who : ref(who)
        raise ValidationError, "An owner is a character, an NPC or a faction (f:<id>)." unless r.match?(/\A[cnf]:[a-z0-9_\-]+\z/)
        if (l = lien(v)) && !force
          raise ValidationError, "#{v.name} is pledged as collateral (#{l['for']}): it can't change hands until that is settled."
        end
        lien_overridden(v, l, by) if l && force && !by.to_s.start_with?("bank:")

        before = own(v)["o"]
        h = own_h(v)
        h["o"] = r
        h.delete("co")
        h.delete("acl")
        h.delete("rent")
        register!(v)
        history!(v, by || "system", "owner #{before || 'none'} -> #{r}")
        audit("VEHICLE owner #{v.id} #{before.inspect} -> #{r} by #{by.respond_to?(:name) ? by.name : by}")
        publish(:owner_changed, vehicle: v, from: before, to: r, by: by)
        dirty(v)
        mark(v)
        r
      end

      # A lien: the vehicle is pledged (a loan's collateral). Its owner keeps
      # using it; nobody can sell, give, share or trade it until the lien is
      # lifted (repaid, forgiven) or the lender takes it (set_owner force:).
      #   lien(v) => {"ref" => "loan:<id>", "for" => "loan ln3 from Aria's Bank"} or nil
      def lien(v) = own(v)["lien"]

      def set_lien(v, ref, text)
        raise ValidationError, "#{v.name} is already pledged (#{lien(v)['for']})." if lien(v)

        own_h(v)["lien"] = { "ref" => ref.to_s, "for" => text.to_s }
        history!(v, "system", "pledged: #{text}")
        dirty(v)
      end

      # Staff overrode a lien (an owner change or clearing it, with force):
      # recorded, audited, and the lender's loan told it lost this collateral.
      def lien_overridden(v, l, by)
        who = by.respond_to?(:name) ? by.name : by.to_s
        own_h(v).delete("lien")
        history!(v, who, "LIEN OVERRIDDEN (#{l['for']})")
        Log.audit("VEHICLE lien override #{v.id} (#{l['ref']}: #{l['for']}) by #{who}")
        @engine.economy&.businesses&.collateral_lost(l["ref"], v.id, "overridden by #{who}")
      end

      # What a rollback of the economy unit needs to put the vehicle's
      # ownership and history back as they were.
      def ownership_snapshot(v) = { "own" => YamiMUD::Economy::Ledger.dcopy(vd(v)["own"]), "hist" => YamiMUD::Economy::Ledger.dcopy(vd(v)["hist"]) }

      def restore_ownership(v, snap)
        %w[own hist].each { |k| snap[k].nil? ? vd(v).delete(k) : vd(v)[k] = snap[k] }
        dirty(v)
        mark(v)
      end

      def lift_lien(v, ref = nil)
        return unless (l = lien(v)) && (ref.nil? || l["ref"] == ref.to_s)

        own_h(v).delete("lien")
        history!(v, "system", "lien lifted (#{l['for']})")
        dirty(v)
      end

      # What a dealer here would give for it (its collateral value), in the vehicles' currency.
      def trade_in_value(v)
        (price(world.prototype(v.proto_id)) * policy("economy")["sell_factor"].to_f * condition_factor(v)).floor
      end

      def clear_owner(v, by: nil, force: false)
        if (l = lien(v)) && !force
          raise ValidationError, "#{v.name} is pledged as collateral (#{l['for']}): settle the loan first, or override (audited)."
        end
        before = own(v)["o"]
        lien_overridden(v, l, by) if l
        vd(v).delete("own")
        history!(v, by || "system", "owner #{before} -> none")
        publish(:owner_changed, vehicle: v, from: before, to: nil, by: by)
        dirty(v)
      end

      # Gives `access` (a list, or "all") to another character.
      def share(v, actor, who, access, co_owner: false)
        check_access!(actor, v, "transfer")
        r = who.is_a?(String) ? who : ref(who)
        h = own_h(v)
        if co_owner
          (h["co"] ||= []) << r unless Array(h["co"]).include?(r)
        else
          list = Array(access).map(&:to_s)
          bad = list - ACCESS - %w[all]
          raise ValidationError, "Access is #{ACCESS.join(', ')} or all." unless bad.empty?

          (h["acl"] ||= {})[r] = list.uniq
        end
        history!(v, actor, "shared with #{r}: #{co_owner ? 'co-owner' : Array(access).join(',')}")
        dirty(v)
        mark(v)
      end

      def revoke(v, actor, who)
        check_access!(actor, v, "transfer")
        r = who.is_a?(String) ? who : ref(who)
        h = own_h(v)
        h["acl"]&.delete(r)
        h["co"]&.delete(r)
        h.delete("acl") if h["acl"] && h["acl"].empty?
        h.delete("co") if h["co"] && h["co"].empty?
        # Revoked while at the controls: control goes.
        if (c = controller(v)) && ref(c) == r && !allowed?(c, v, "drive")
          leave(c, reason: :revoked, out: false)
        end
        history!(v, actor, "revoked #{r}")
        dirty(v)
        mark(v)
      end

      def transfer(v, actor, to)
        check_access!(actor, v, "transfer")
        raise ValidationError, "#{to.name} isn't here." unless to.room.equal?(actor.room) || staff?(actor)

        set_owner(v, to, by: actor)
      end

      def register!(v)
        h = own_h(v)
        return h["reg"] if h["reg"]

        h["reg"] = "#{policy('registration')['prefix']}-#{v.id.split('-', 2).last.to_s[-6..].to_s.upcase}"
      end

      # -- money ----------------------------------------------------------------------------

      def currency = (@engine.gameplay&.respond_to?(:default_currency) ? @engine.gameplay.default_currency : "gold")

      def price(proto) = (proto&.dig("vehicle", "price") || 0).to_i
      def rent_price(proto) = (proto&.dig("vehicle", "rent") || 0).to_i

      # Vehicles for sale where the actor stands: a shop whose "sells" lists
      # vehicle prototypes. [[prototype, price], ...]
      def dealer_offers(actor)
        shop, = @engine.gameplay&.commerce&.shop_in(actor.room)
        return [] unless shop

        Array(shop["sells"]).filter_map do |r|
          proto = world.prototype(r)
          next unless proto && (proto.kind == "vehicle" || proto["vehicle"])

          [proto, (price(proto) * (shop["markup"] || 1).to_f).ceil, rent_price(proto)]
        end
      end

      # Buys a new vehicle: it appears where the dealer delivers (the shop's
      # "delivery" room, else here), owned and registered. All or nothing.
      def purchase(actor, word, rent_days: nil)
        shop, = @engine.gameplay&.commerce&.shop_in(actor.room)
        raise ValidationError, "Nobody sells vehicles here." unless shop

        offer = dealer_offers(actor).find { |p, _, _| p.id == word || p.name.downcase.include?(word.to_s.downcase) } or
          raise ValidationError, "There is no #{word} for sale here."
        proto, cost, per_day = offer
        cur = shop["currency"] || currency
        if rent_days
          days = rent_days.to_i
          raise ValidationError, "#{proto.name} isn't for rent." unless per_day.positive?
          raise ValidationError, "Rent for 1-#{policy('rent')['max_days']} days." unless days.between?(1, policy("rent")["max_days"].to_i)

          cost = per_day * days
        end
        raise ValidationError, "That costs #{cost} #{cur}; you have #{actor.balance(cur)}." if actor.balance(cur) < cost

        to = (shop["delivery"] && world.room(shop["delivery"])) || actor.room
        world.spawn_allowed!(proto.id)
        eco = @engine.economy
        eco.charge(actor, cur, cost, to: eco.merchant_account(shop), sink: "vehicle_dealer", meta: { "vehicle" => proto.id, "rent" => rent_days })
        v = world.spawn(proto.id, into: to, spawned_by: "dealer:#{shop.key}")
        prepare(v)
        if rent_days
          own_h(v)["o"] = "f:dealer_#{shop.key}"
          own_h(v)["rent"] = { "to" => ref(actor), "until" => (wall_now + (rent_days.to_i * 86_400)).round }
          register!(v)
          history!(v, actor, "rented for #{rent_days} days (#{cost} #{cur})")
        else
          set_owner(v, actor, by: actor)
          history!(v, actor, "bought for #{cost} #{cur}")
        end
        Log.audit("VEHICLE #{rent_days ? 'rented' : 'bought'} #{v.id} (#{proto.id}) by #{actor.name} for #{cost} #{cur}")
        publish(rent_days ? :rented : :bought, actor: actor, vehicle: v, price: cost, currency: cur)
        [v, cost, cur]
      end

      # Sells an owned vehicle to a dealer who buys vehicles ("buys":
      # ["vehicles"]): its price x economy.sell_factor x its condition.
      def sell(actor, v)
        shop, = @engine.gameplay&.commerce&.shop_in(actor.room)
        raise ValidationError, "Nobody buys vehicles here." unless shop && Array(shop["buys"]).include?("vehicles")

        check_access!(actor, v, "transfer")
        raise ValidationError, "#{v.name} isn't here." unless v.room.equal?(actor.room) || v.room&.id == shop["delivery"]
        raise ValidationError, "Everyone must get out of #{v.name} first." unless occupants_of(v).empty?
        raise ValidationError, "Empty #{v.name}'s cargo first." unless cargo_items(v).empty?

        proto = world.prototype(v.proto_id)
        value = (price(proto) * policy("economy")["sell_factor"].to_f * condition_factor(v)).floor
        cur = shop["currency"] || currency
        eco = @engine.economy
        if (m = eco.merchant_account(shop)) && eco.ledger.available(m, cur) < value
          raise ValidationError, "#{shop.name} can't afford #{v.name} right now."
        end
        eco.reward(actor, cur, value, from: m, source: "vehicle_dealer", meta: { "vehicle" => v.proto_id })
        Log.audit("VEHICLE sold #{v.id} by #{actor.name} for #{value} #{cur}")
        publish(:sold, actor: actor, vehicle: v, price: value, currency: cur)
        world.destroy(v)
        value
      end

      # -- storage ---------------------------------------------------------------------------

      # A room stores vehicles when flagged (garage, stable, hangar,
      # shipyard) or its props say which categories ("vehicle_storage").
      def storage?(room, v)
        return false unless room

        cats = room["vehicle_storage"]
        return Array(cats).include?(spec(v)["category"]) || Array(cats).include?("all") if cats

        biological?(v) ? room.flag?("stable") : (room.flag?("garage") || room.flag?("hangar") || room.flag?("shipyard"))
      end

      def park(actor, v)
        check_access!(actor, v, "park")
        raise ValidationError, "#{v.name} can't be stored here." unless storage?(v.room, v)
        raise ValidationError, "Everyone must get out of #{v.name} first." unless occupants_of(v).all? { |o| o.equal?(actor) }

        leave(actor, reason: :parked, out: true, silent: true) if vehicle_of(actor).equal?(v)
        power_off(v, by: actor, quiet: true) if powered?(v)
        stop_route(v)
        own_h(v)["parked"] = v.room.id
        history!(v, actor, "parked in #{v.room.id}")
        dirty(v)
        mark(v)
      end

      def unpark(actor, v)
        check_access!(actor, v, "park")
        own_h(v).delete("parked")
        dirty(v)
        mark(v)
      end

      def parked?(v) = !own(v)["parked"].nil?

      # -- towing ------------------------------------------------------------------------------

      def tow(actor, v, other)
        raise ValidationError, "#{v.name} can't tow anything." unless spec(v)["tow"]
        raise ValidationError, "#{other.name} can't be towed." unless controllable?(other) && spec(other)["towable"] != false
        raise ValidationError, "#{other.name} isn't here." unless other.room.equal?(v.room)
        raise ValidationError, "#{v.name} is already towing something." if vd(v)["tow"]
        raise ValidationError, "#{other.name} is already being towed." if vd(other)["towed_by"]
        raise ValidationError, "#{v.name} can't tow itself." if other.equal?(v) || vd(v)["towed_by"] == other.id

        check_access!(actor, v, "drive")
        check_access!(actor, other, "drive") unless destroyed?(other) || own(other)["o"].nil?
        vd(v)["tow"] = other.id
        vd(other)["towed_by"] = v.id
        history!(v, actor, "towing #{other.id}")
        dirty(v)
        dirty(other)
        publish(:towing, vehicle: v, towed: other, actor: actor)
        mark(v)
      end

      def untow(v)
        other = vehicle(vd(v)["tow"].to_s)
        vd(v).delete("tow")
        vd(other)&.delete("towed_by") if other
        dirty(v)
        dirty(other) if other
        other
      end

      def towed(v) = (id = vd(v)["tow"]) && vehicle(id)
    end
  end
end
