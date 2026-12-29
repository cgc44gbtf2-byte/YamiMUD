# frozen_string_literal: true

# Starter settlements and the Frontier Survival Handbook
# (data/settlements.yml, data/handbook.yml; docs/games/ASHEN_DOMINION.md).
#
# Every new character is given a homestead outside their capital. It is a
# construction structure (never an authored room):
#   - a yard with a territory claim marker, a water condenser and a
#     fabricator, and room to build;
#   - a dug-out shelter with a cot, a lamp and a strongbox, under a hatch.
# Homesteads line "homestead rows": chains of structure rooms that run from
# the civilization's two trailheads, owned by its frontier government
# (gov:<civilization>). A row room holds a homestead on either side and the
# next row room beyond it. A row is extended when it is full, so there is
# always room.
#
# Granting uses the construction system's own operations:
#   1. the character plans the structure (the zone, territory, site and
#      geography checks all apply);
#   2. the pack completes it as a script (the planner's authority set
#      aside, nothing else);
#   3. the pack hands it to its owner and protects it for a while.
# The settlement's territory (an `ad_homestead` territory) is founded the
# first time the owner stands in it. Players name it, customise it, build
# in it, upgrade it, expand it and defend it with the ordinary 'build' and
# 'territory' commands.
#
# The handbook is a bound, read-only book (the notes system's written items).
# Chapter 15 is rewritten for its reader whenever it is read or the
# settlement changes, from the real exits of the world.

SET = ADLib.load("settlements").freeze
HANDBOOK = ADLib.load("handbook").freeze
DUGOUT = ADLib.load("homestead").freeze # (1.0.33) what a shelter holds, and its hatch
AD_BY = "ashen dominion: settlements" # (who the construction and territory audits name)

# -- blueprints ---------------------------------------------------------------------------------------
construction_blueprint :ad_homestead_row, name: "Homestead Row", category: :infrastructure, order: 90,
                                          description: "A graded track between staked homesteads, kept by the civilization's frontier office.",
                                          materials: {}, durability: 600, material: "packed sand and posts",
                                          access: { roles: { public: %w[enter use] } },
                                          rooms: [{ key: "row", name: "A Homestead Row", attrs: { terrain: "dunes" }, flags: %w[ad_trail],
                                                    description: "A graded track of packed sand between rows of staked homesteads. Posts " \
                                                                 "painted with registry numbers mark each claim, and the track runs on " \
                                                                 "into the waste." }]

construction_blueprint :ad_homestead, name: "Homestead", category: :residential, order: 91,
                                      description: "A staked yard and a dug-out shelter: a frontier homestead.",
                                      materials: {}, durability: 300, material: "scrap, sandbags and composite",
                                      decay: { amount: 1, every: 24, weather: { sandstorm: 2 } },
                                      functions: { storage: { capacity: 40 } },
                                      upgrades: %w[ad_homestead_hold],
                                      rooms: [{ key: "yard", name: "A Homestead Yard", attrs: { terrain: "dunes" }, flags: %w[ad_homestead],
                                                fixtures: %w[ad_catalog:claim_marker ad_catalog:water_condenser ad_catalog:station_fabricator],
                                                exits: { down: { to: "shelter", door: DUGOUT["hatch"] } },
                                                description: "A square of staked ground behind a windbreak of sandbags and scrap. A claim " \
                                                             "marker stands by the track, a condenser ticks beside a fabricator, and the " \
                                                             "rest is open ground waiting to be built on. A ramp leads down into a shelter." },
                                              { key: "shelter", name: "A Dug-Out Shelter", attrs: { indoors: true }, flags: %w[ad_homestead bed],
                                                fixtures: %w[ad_catalog:homestead_strongbox] + DUGOUT["shelter"].map { |i| "ad_dugout:#{i}" }, restricted: "tenant",
                                                description: "A room dug into the cool sand and roofed with composite sheeting. A cot, a " \
                                                             "lamp, a strongbox. Out of the sun, the air is almost cold." }]

construction_blueprint :ad_homestead_hold, name: "Homestead Hold", category: :residential, order: 92,
                                           description: "Fused-sand walls, a cistern room and a stronger door: a homestead grown into a hold.",
                                           materials: { "ad_catalog:alloy_scrap" => 10, "ad_catalog:carbon_composite" => 6, "ad_catalog:ashsteel_ingot" => 2 },
                                           work: 6, tools: %w[tag:hammer], durability: 700, material: "fused sand",
                                           door: { name: "steel door", locked: true },
                                           functions: { storage: { capacity: 120 } },
                                           rooms: [{ key: "yard", name: "A Homestead Yard", attrs: { terrain: "dunes" }, flags: %w[ad_homestead],
                                                     exits: { down: { to: "shelter", door: DUGOUT["hatch"] } },
                                                     description: "A walled yard of fused sand, its gate facing the track." },
                                                   { key: "shelter", name: "A Fused-Sand Hall", attrs: { indoors: true }, flags: %w[ad_homestead bed],
                                                     exits: { north: "cistern" }, restricted: "tenant",
                                                     fixtures: DUGOUT["shelter"].map { |i| "ad_dugout:#{i}" },
                                                     description: "A vaulted hall of fused sand, cool and quiet." },
                                                   { key: "cistern", name: "A Cistern Room", attrs: { indoors: true }, flags: %w[ad_homestead],
                                                     description: "A covered cistern fed by the condenser, and racks for stores." }]

construction_blueprint :ad_homestead_annex, name: "Homestead Annex", category: :residential, kind: :expansion, order: 93,
                                            directions: %w[north east south west],
                                            description: "Another room for a homestead: a workshop, a garage, a store, whatever it becomes.",
                                            materials: { "ad_catalog:alloy_scrap" => 6, "ad_catalog:carbon_composite" => 2 }, work: 3,
                                            tools: %w[tag:hammer], durability: 250, material: "scrap and composite",
                                            rooms: [{ key: "annex", name: "A Homestead Annex", attrs: { indoors: true }, flags: %w[ad_homestead],
                                                      description: "A plain room of plate and composite, waiting to be made something." }]

# -- where they stand ---------------------------------------------------------------------------------------
construction_zone :ad_trailheads, name: "Frontier trailheads", rooms: %w[ad_wastes:windbreak_canyon], wilderness: true,
                                  categories: %w[infrastructure], max_structures: 4,
                                  description: "Where a civilization's homestead rows begin."
construction_zone :ad_rows, name: "Homestead rows", room_flag: :ad_trail, wilderness: true, categories: %w[infrastructure residential],
                            description: "The tracks between homesteads (no limit: rows grow as settlers arrive)."
construction_zone :ad_homesteads, name: "Homesteads", room_flag: :ad_homestead, wilderness: true, links: true, barriers: true,
                                  categories: %w[residential industrial commercial defensive infrastructure],
                                  description: "A homestead's own ground: build what you like on it."

territory_type :ad_homestead, name: "Homestead", level: 2, foundable: true, contiguous: true, max_rooms: 12, parents: %w[ad_waste],
                              cost: { amount: 0 }, expand_cost: { amount: 0 },
                              description: "A settler's own ground, staked and registered.",
                              policies: { construction: :members, extraction: :members, claims: :members }

# Rows and starter homesteads are granted, never planned by hand; nothing
# else is built on a row.
construction_requirement :ad_settlements do |_c, bp, site, _api|
  granted = %w[ad_homestead_row ad_homestead].include?(bp.id.to_s)
  if granted && !ADSettlement.granting?
    "#{bp.name}s are granted by the frontier office, not built."
  elsif !granted && site&.flag?("ad_trail") && !%w[link expansion].include?(bp["kind"].to_s) && !ADSettlement::HOMESTEADS.include?(bp.id.to_s)
    "Nothing is built on a homestead row: build on your own homestead."
  end
end

# While a grant is being made, the frontier office lets the new settler
# build on its row.
construction_access :ad_rows do |_c, st, perm, _api|
  ADSettlement.granting? && perm.to_s == "build" && st["blueprint"].to_s == "ad_homestead_row"
end

require "securerandom"

module ADSettlement
  @granting = 0
  HOMESTEADS = %w[ad_homestead ad_homestead_hold].freeze
  SIDES = { "north" => %w[east west], "south" => %w[east west], "east" => %w[north south], "west" => %w[north south] }.freeze

  module_function

  def granting? = @granting.positive?

  def grant
    @granting += 1
    yield
  ensure
    @granting -= 1
  end

  def cons(api) = api.construction
  def homestead?(st) = st && HOMESTEADS.include?(st["blueprint"].to_s)
  def row?(st) = st && st["blueprint"].to_s == "ad_homestead_row"

  # The character's homestead, if it still stands and is theirs.
  def of(c, api)
    id = ADLib.state(c)["settlement"]
    st = id && cons(api).structure(id)
    return st if st && homestead?(st) && st["owner"] == "c:#{c.id}" && st["state"] != "removed"

    moved = cons(api).owned_by("c:#{c.id}").find { |s| homestead?(s) && s["state"] != "removed" }
    ADLib.update_state(c) { |s| s["settlement"] = moved["id"] } if moved # (relocated by staff: the record follows)
    moved
  end

  def room_of(st, key, api) = (id = Hash(st["room_keys"])[key]) && api.engine.world.room(id)
  def yard(st, api) = room_of(st, "yard", api) || api.engine.world.room(Array(st["rooms"]).first.to_s)
  def shelter(st, api) = room_of(st, "shelter", api) || yard(st, api)

  # -- the dug-out (1.0.33) ------------------------------------------------------------------------------------
  FURNISHED = 1

  # The way down and the way up, where they are the homestead's own.
  def hatchway(st, api)
    y = room_of(st, "yard", api)
    s = room_of(st, "shelter", api)
    ex = y && s && y.exits.values.find { |e| e.to == s.id } or return nil
    back = api.engine.world.reverse_exit(y, ex)
    [[y, ex], back && [s, back]].compact
  end

  def open_hatch!(st, api)
    Array(hatchway(st, api)).each do |r, ex|
      %w[closed locked].each { |f| ex.clear_flag(f) }
      r.area&.room_changed(r)
    end
  end

  # A homestead from before 1.0.33 gets what its shelter's description
  # always said was there, and its hatch (open): once. What its owner
  # changed, a door of their own hung there included, stays.
  def furnish!(st, api)
    return if st["ad_furnished"].to_i >= FURNISHED || st["state"] == "removed"

    w = api.engine.world
    s = room_of(st, "shelter", api) or return
    protos = DUGOUT["shelter"].map { |i| "ad_dugout:#{i}" }
    return unless protos.all? { |p| w.prototype(p) }

    cs = cons(api)
    protos.each { |p| cs.place_fixture!(st, p, s) unless s.items.any? { |i| i.proto_id == p } }
    Array(hatchway(st, api)).each do |r, ex|
      next if ex.door?

      ex.door_name = DUGOUT["hatch"]
      ex.set_flag("door")
      (st["doors"] ||= []) << [r.id, ex.direction]
      r.area&.room_changed(r)
    end
    st["ad_furnished"] = FURNISHED
    cs.index_structure!(st)
    cs.structure_dirty!(st)
  end

  def furnish_all!(api)
    cons(api).structures.each do |st|
      furnish!(st, api) if homestead?(st)
    rescue StandardError => e
      YamiMUD::Log.warn("[ashen_dominion] furnishing #{st['id']}: #{e.message}")
    end
  end

  # 'cover' and 'uncover': the hatch of the homestead one is in.
  def cover!(ctx, open:)
    api = ctx.api
    st = cons(api).structures.find { |x| homestead?(x) && Array(x["rooms"]).include?(ctx.room.id) }
    ex = st && Array(hatchway(st, api)).find { |r, _| r.equal?(ctx.room) }&.last
    raise YamiMUD::ValidationError, "There is no dug-out here to #{open ? 'uncover' : 'cover'}." unless ex&.door?

    moves = YamiMUD::Commands::Builtin::Movement
    moves.toggle_door(ctx, ex, :unlock) if open && ex.locked?
    moves.toggle_door(ctx, ex, open ? :open : :close)
    ctx.reply("The dug-out is covered. Only those you let in can open it; 'lock hatch' bars it.") unless open
  end

  def trailheads(civ) = Array(SET.dig("trailheads", civ.to_s))

  def per_account(api, account)
    cons(api).structures.count { |s| homestead?(s) && s["ad_account"].to_s.casecmp?(account.to_s) }
  end

  def count_at(api, trailhead)
    cons(api).structures.count { |s| homestead?(s) && s["ad_trailhead"] == trailhead["room"] }
  end

  # The next free place along a trailhead's row: [row room, side] or
  # [the last room, nil] when a row room must be added first.
  def free_slot(api, th)
    w = api.engine.world
    dir = th["direction"]
    room = w.room(th["room"])
    seen = {}
    loop do
      ex = room.get_exit(dir)
      nxt = ex && w.room(ex.to)
      return [room, nil] unless nxt && !seen[nxt.id] && w.room(nxt.id)&.flag?("ad_trail")

      seen[nxt.id] = true
      side = SIDES.fetch(dir).find { |s| nxt.get_exit(s).nil? }
      return [nxt, side] if side

      room = nxt
    end
  end

  # Plans and completes one structure for the character, as the
  # construction system would build it; returns the structure.
  def raise_structure(c, api, bp_id, room, dir, name, public: false)
    cs = cons(api)
    bp = cs.defs.blueprint(bp_id) or raise YamiMUD::ValidationError, "no blueprint #{bp_id}"
    p = cs.plan!(c, bp, room, dir: dir, name: name, public: public)
    cs.admin_complete!(AD_BY, p)
    st = p["status"] == "completed" && cs.structure(p["result"].to_s)
    raise YamiMUD::ValidationError, "the #{bp.name} was not raised" unless st

    st
  end

  # Gives the character a homestead once: never a second, and never more
  # than the account's share.
  def allocate!(c, api)
    st = of(c, api)
    if st
      remember(c, st)
      return st
    end
    return nil if ADLib.state(c)["settlement_granted"] # (one grant per character; lost ones are staff's to restore)

    max = SET["max_per_account"].to_i
    if max.positive? && per_account(api, c.account_name) >= max
      ADLib.update_state(c) { |s| s["settlement_refused"] = "account limit" }
      c.send_text("{byellow}Your account already holds #{max} starter homesteads: this character starts without one.{x}")
      return nil
    end

    civ = ADLib.char_civ(c)
    th = trailheads(civ).min_by { |t| [count_at(api, t), trailheads(civ).index(t)] } or return nil
    name = format(SET["name"], name: c.name)
    grant do
      room, side = free_slot(api, th)
      unless side
        row = raise_structure(c, api, "ad_homestead_row", room, th["direction"], "#{ADLib.civ(civ)['capital']} homestead row")
        cons(api).admin_owner!(AD_BY, row, "gov:#{civ}")
        cons(api).admin_protect!(AD_BY, row, true)
        room, side = free_slot(api, th)
      end
      raise YamiMUD::ValidationError, "no room on the homestead row" unless side

      st = raise_structure(c, api, "ad_homestead", room, side, name)
      cons(api).admin_owner!(AD_BY, st, "c:#{c.id}")
      cons(api).admin_protect!(AD_BY, st, true)
      open_hatch!(st, api)
      st["ad_furnished"] = FURNISHED
      st["ad_account"] = c.account_name.to_s
      st["ad_trailhead"] = th["room"]
      set_intro!(st, api, until: Time.now.to_f + SET["protection_days"].to_f * 86_400, structure: "applied", territory: nil)
    end
    st = of(c, api)
    remember(c, st)
    st
  end

  def remember(c, st)
    ADLib.update_state(c) do |s|
      s["settlement"] = st["id"]
      s["settlement_granted"] ||= Time.now.to_i
    end
  end

  # -- territory ----------------------------------------------------------------------------------------------
  def territory_of(c, api)
    id = ADLib.state(c)["settlement_territory"]
    h = id && api.territories.territory(id)
    return h if h

    st = of(c, api)
    st && territory_for(st, api)
  end

  # Founded the first time the owner stands in their homestead.
  def found_territory!(c, api, st)
    return if territory_of(c, api)

    t = api.territories
    base = st["name"].to_s.gsub(/[^\p{L}\p{N} '\-]/, "").strip[0, 36]
    base = "#{c.name} Homestead" if base.size < 2
    name = base
    n = 1
    name = "#{base} #{n += 1}" while t.holdings.any? { |h| h.name.casecmp?(name) }
    h = t.found!(c, "ad_homestead", name)
    ADLib.update_state(c) { |s| s["settlement_territory"] = h.id }
    st["ad_territory"] = h.id # (the persistent link the protection timer uses)
    cons(api).structure_dirty!(st)
    claim_rooms!(c, api, st)
    if intro(st) && intro(st)["until"].to_f > Time.now.to_f && intro(st)["territory"].nil?
      t.change_state!(h, "protected", by: AD_BY, why: INTRO_WHY, force: true)
      set_intro!(st, api, territory: "applied")
    end
    c.send_text("{bgreen}You drive your claim marker home. #{h.name} is registered to you.{x}")
  rescue YamiMUD::ValidationError => e
    YamiMUD::Log.info("[ashen_dominion] #{c.name}'s homestead territory: #{e.message}")
  end

  # Rooms of the homestead (or of a structure built on it) join its claim.
  def claim_rooms!(c, api, st = of(c, api))
    h = territory_of(c, api)
    return unless h && st

    t = api.territories
    pending = Array(st["rooms"]).filter_map { |id| api.engine.world.room(id) }.reject { |r| t.at(r).include?(h) }
    # contiguous claims grow outwards: retry until nothing more joins
    loop do
      joined = pending.select do |r|
        t.expand!(c, h, r)
        true
      rescue YamiMUD::ValidationError
        false
      end
      pending -= joined
      break if joined.empty? || pending.empty?
    end
  end

  # Introductory protection ends: the structure can be damaged again and
  # the territory contested, under the ordinary rules.
  # -- introductory protection (1.0.9) ------------------------------------------------------------------------
  # A homestead's introductory protection is recorded on its structure:
  #   st["ad_intro"] = {"until" => time, "structure" => s, "territory" => s}
  # where s is "applied" (this pack protected it and will lift it), "admin"
  # (staff protected or released it since: never touched again by this
  # pack) or "ended". Only protection this pack applied is ever removed.
  INTRO_WHY = "a new settler's homestead"

  def intro(st) = st["ad_intro"].is_a?(Hash) ? st["ad_intro"] : nil

  def set_intro!(st, api, **changes)
    rec = (intro(st) || {}).merge(changes.transform_keys(&:to_s))
    st["ad_intro"] = rec
    cons(api).structure_dirty!(st)
    rec
  end

  # The homestead's territory from persistent identifiers, verified: an
  # ad_homestead territory, held by the structure's owner, that really
  # contains the homestead's yard. Without a valid recorded id, only a
  # single territory meeting all three is accepted (and recorded); another
  # holding of the same owner is never taken for it.
  def territory_for(st, api)
    t = api.territories
    y = yard(st, api) or return nil
    ok = ->(h) { h && h.type.id == "ad_homestead" && h.controller == st["owner"] && t.at(y).include?(h) }
    h = st["ad_territory"] && t.territory(st["ad_territory"])
    return h if ok.call(h)

    found = t.at(y).select { |x| ok.call(x) }
    return nil unless found.size == 1

    st["ad_territory"] = found.first.id
    cons(api).structure_dirty!(st)
    found.first
  end

  # Whose protection a territory is under: :intro (the last change to
  # protected was this pack's), :admin (anyone else's), :unknown (no record).
  def territory_protector(h)
    e = Array(h.st["history"]).reverse.find { |x| x["event"] == "state" && x["to"] == "protected" }
    return :unknown unless e

    e["by"] == AD_BY ? :intro : :admin
  end

  # A homestead from before 1.0.9 has no intro record: rebuild it from its
  # deadline and the construction audit (the last protection change).
  def legacy_intro!(st, api)
    return intro(st) if intro(st)
    # (1.0.7 deleted the deadline when it lifted the structure's protection:
    # an unprotected homestead with no record is past its introduction)
    return nil unless st.key?("ad_protected_until") || st.key?("ad_protection_ended") || !st["protected"]

    last = cons(api).audit_log(5000, structure: st["id"]).find { |e| e["event"] == "structure_protected" }
    structure = if !st["protected"] then "ended"
                elsif last.nil? || (last["by"] == AD_BY && last["protected"]) then "applied"
                else "admin"
                end
    set_intro!(st, api, until: (st["ad_protected_until"] || st["ad_protection_ended"]).to_f, structure: structure,
                        territory: st["ad_territory"] ? "applied" : nil)
  end

  # Introductory protection ends: the structure can be damaged again and
  # the territory contested, under the ordinary rules, whether or not the
  # owner is online. Staff protection is never lifted.
  def expire_protection!(api)
    now = Time.now.to_f
    cons(api).structures.each do |st|
      next unless homestead?(st) && st["owner"].to_s.start_with?("c:")

      rec = legacy_intro!(st, api) or next
      next if rec["until"].to_f > now
      next if rec["structure"] != "applied" && rec["territory"] == "ended"

      ended = false
      if rec["structure"] == "applied"
        cons(api).admin_protect!(AD_BY, st, false) if st["protected"]
        st.delete("ad_protected_until")
        set_intro!(st, api, structure: "ended")
        ended = true
      end
      h = territory_for(st, api)
      if h && h.state == "protected" && intro(st)["territory"] != "admin"
        case territory_protector(h)
        when :intro
          api.territories.change_state!(h, "claimed", by: AD_BY, why: "settler's protection ended", force: true)
          set_intro!(st, api, territory: "ended")
          ended = true
        else # (staff's, or nothing on record: left for staff)
          set_intro!(st, api, territory: "admin")
          YamiMUD::Log.info("[ashen_dominion] #{h.name} stays protected: its protection isn't the settlers' introduction")
        end
      elsif intro(st)["territory"] != "admin"
        set_intro!(st, api, territory: "ended")
      end
      next unless ended

      st["ad_protection_ended"] ||= now
      cons(api).structure_dirty!(st)
      owner = api.engine.world.players.find { |p| "c:#{p.id}" == st["owner"] }
      tell_protection_ended(owner, st) if owner
    end
  end

  # Told once, online or at the next login.
  def tell_protection_ended(c, st)
    return unless st["ad_protection_ended"] && ADLib.state(c)["protection_told"] != st["id"]

    ADLib.update_state(c) { |s| s["protection_told"] = st["id"] }
    c.send_text("{byellow}Your homestead's protection has ended: defend it.{x}")
  end

  # Staff changing a homestead's protection takes it over.
  def staff_changed_structure!(api, id, by)
    return if by.to_s == AD_BY

    st = cons(api).structure(id.to_s)
    return unless homestead?(st) && intro(st) && intro(st)["structure"] == "applied"

    set_intro!(st, api, structure: "admin")
  end

  def staff_changed_territory!(api, tid, from, to, by)
    return if by.to_s == AD_BY || !(from.to_s == "protected" || to.to_s == "protected")

    st = cons(api).structures.find { |s| homestead?(s) && s["ad_territory"] == tid.to_s } or return
    set_intro!(st, api, territory: "admin") if intro(st)
  end

  # -- respawn ------------------------------------------------------------------------------------------------
  def set_respawn!(c, api, where)
    case where
    when "settlement", "homestead"
      st = of(c, api) or raise YamiMUD::ValidationError, "You have no homestead."
      c["home"] = shelter(st, api).id
    when "capital"
      c["home"] = ADLib.civ(ADLib.char_civ(c))["home"]
    else raise YamiMUD::ValidationError, "Respawn where: 'respawn settlement' or 'respawn capital'?"
    end
    c["home"]
  end

  # -- navigation ----------------------------------------------------------------------------------------------
  # The shortest way between two rooms by the exits as they are now
  # (concealed exits left out): [[direction, room], ...] or nil.
  def route(world, from, to)
    return [] if from.equal?(to)

    prev = { from.id => nil }
    queue = [from]
    until queue.empty?
      r = queue.shift
      r.exits.each_value do |e|
        next if e.concealed? || prev.key?(e.to)

        nxt = world.room(e.to) or next
        prev[nxt.id] = [r, e.direction]
        if nxt.equal?(to)
          path = []
          cur = nxt
          while (p = prev[cur.id])
            path.unshift([p[1], cur])
            cur = p[0]
          end
          return path
        end
        queue << nxt
      end
    end
    nil
  end

  def describe_route(path)
    return "You are already there." if path.empty?

    steps = []
    path.each do |dir, room|
      if steps.last && steps.last[0] == dir
        steps.last[1] += 1
        steps.last[2] = room
      else
        steps << [dir, 1, room]
      end
    end
    lines = steps.each_with_index.map do |(dir, n, room), i|
      "  #{i + 1}. #{dir}#{n > 1 ? " (#{n} times)" : ''} to #{room.name}"
    end
    lines << "  (#{path.size} moves; the walking directions in order: #{path.map(&:first).join(', ')})"
    lines.join("\n")
  end

  # -- the handbook -----------------------------------------------------------------------------------------------
  def chapter_15(c, api)
    w = api.engine.world
    st = of(c, api)
    civ = ADLib.civ(ADLib.char_civ(c))
    lines = ["Chapter 15: Directions to Your Settlement", ""]
    unless st
      why = ADLib.state(c)["settlement_refused"]
      lines << (why ? "You hold no starter homestead (#{why})." : "You hold no homestead.")
      lines << "Build one anywhere building is allowed ('build blueprints'), or found a settlement ('territory found')."
      return lines.join("\n")
    end
    y = yard(st, api)
    th = Array(SET.dig("trailheads", ADLib.char_civ(c).to_s)).find { |t| t["room"] == st["ad_trailhead"] } || {}
    h = territory_of(c, api)
    capital = civ && w.room(civ["start"])
    path = capital && y ? route(w, capital, y) : nil
    lines << "Settlement:  #{st['name']}"
    lines << "Region:      #{th['region'] || y&.area&.name}"
    lines << "Owner:       you (#{c.name})#{h ? "; territory #{h.name}, #{h.state}" : '; your claim is registered when you first stand in your yard'}"
    if st["protected"]
      rec = intro(st)
      days = rec && rec["structure"] == "applied" ? ((rec["until"].to_f - Time.now.to_f) / 86_400.0).ceil : 0
      lines << "Protection:  no one can damage it or take its ground#{days.positive? ? " (a settler's welcome: about #{days} more days)" : ''}."
    end
    lines << ""
    lines << "The way from #{capital ? capital.name : 'your capital'}:"
    lines << (path ? describe_route(path) : "  (no way is known from your capital: ask staff)")
    lines << ""
    lines << "Landmarks: #{th['landmarks']}." if th["landmarks"]
    lines << "Your yard opens off a homestead row; your shelter is 'down' from the yard."
    lines << ""
    lines << "Facilities:"
    lines << "  a territory claim marker ('look marker')"
    lines << "  a water condenser: 'drink' and 'fill <canteen>' in the yard"
    lines << "  a fabricator: 'recipes', 'craft <recipe>'"
    lines << "  a dug-out shelter with a cot ('sleep on cot'), a lamp, and a strongbox: 'put <item> in strongbox', 'get <item> from strongbox'"
    lines << "  a hatch over it: 'cover' and 'uncover', from the yard or inside; 'lock hatch' bars it"
    lines << "  open ground: 'build blueprints' in the yard"
    lines << ""
    id = st["id"]
    lines << "Making it yours (#{id} is your homestead's registry mark):"
    lines << "  'build rename #{id} <new name>'      name your homestead"
    lines << "  'build name <text>', 'build describe <text>'   name or describe the room you stand in"
    lines << "  'build upgrade #{id}'                grow it into a Homestead Hold: walls, a cistern room, more storage"
    lines << "  'build plan homestead annex <direction>'   add a room to the north, east, south or west"
    lines << "  'build blueprints'                 workshops, garages, refineries, towers and walls for your ground"
    lines << "  'build lock #{id}', 'build invite #{id} <player>'   keep it shut, or let a friend in"
    lines << "  'build repair #{id}', 'build reinforce #{id}'      mend it and harden it against attack"
    lines << "  New rooms you build here join your homestead's claim; 'territory expand' claims another room you stand in."
    lines << ""
    lines << "Where you wake:"
    home = c["home"] && w.room(c["home"])
    lines << "  You wake now in #{home ? home.name : 'your capital'} after a defeat."
    lines << "  'respawn settlement'   wake in your shelter instead"
    lines << "  'respawn capital'      wake in your capital again"
    lines.join("\n")
  end

  def pages_for(c, api)
    HANDBOOK["chapters"].each_with_index.map do |ch, i|
      "Chapter #{i + 1}: #{ch['title']}\n\n#{ch['text']}"
    end + [chapter_15(c, api)]
  end

  # -- reading it (1.0.14) ---------------------------------------------------------------------------------------
  # Four sections on the contents page, a section's chapters on its own,
  # and every chapter and section a link ({send:...}: clickable where the
  # client shows links, plain words elsewhere).
  def chapter_titles = HANDBOOK["chapters"].map { |ch| ch["title"] } + ["Directions to Your Settlement"]
  def sections = Array(HANDBOOK["sections"])
  def link(cmd, label) = "{send:#{cmd}}#{label}{/send}"
  def chapter_link(n) = link("handbook #{n}", "#{n.to_s.rjust(2)}. #{chapter_titles[n - 1]}")

  def contents
    lines = ["Four sections; choose one, or a chapter by its number (1-#{chapter_titles.size}).", ""]
    w = sections.map { |sec| sec["name"].size }.max.to_i
    sections.each do |sec|
      lines << "  {bold}#{link("handbook #{sec['name'].downcase}", sec['name'])}{x}#{' ' * (w - sec['name'].size)}  {dim}#{sec['about']}{x}"
    end
    lines << "" << "New to the waste? #{link('handbook 1', 'Start with chapter 1')}; #{link('handbook 15', 'chapter 15')} shows the way to your homestead."
    lines << "{dim}'handbook <section or chapter>', 'handbook all' for every chapter.{x}"
    lines.join("\n")
  end

  def section_for(word)
    w = word.to_s.downcase.strip
    return nil if w.empty?

    sections.find { |s| s["name"].downcase == w } || sections.find { |s| s["name"].downcase.start_with?(w) } ||
      sections.find { |s| s["name"].downcase.split.any? { |x| x.start_with?(w) && w.size >= 3 } }
  end

  def section_page(sec)
    lines = ["{bold}{byellow}#{sec['name']}{x}  {dim}#{sec['about']}{x}"]
    Array(sec["chapters"]).each { |n| lines << "  #{chapter_link(n)}" }
    lines << "" << "{dim}#{link('handbook', 'Contents')}{x}"
    lines.join("\n")
  end

  def all_chapters
    (["{bold}{byellow}#{HANDBOOK['title']}{x}: every chapter"] + (1..chapter_titles.size).map { |n| "  #{chapter_link(n)}" } +
      ["", "{dim}#{link('handbook', 'Contents')}{x}"]).join("\n")
  end

  # Below a chapter: back, contents, onward.
  def chapter_nav(n)
    parts = []
    parts << link("handbook #{n - 1}", "< #{n - 1}. #{chapter_titles[n - 2]}") if n > 1
    parts << link("handbook", "Contents")
    parts << link("handbook #{n + 1}", "#{n + 1}. #{chapter_titles[n]} >") if n < chapter_titles.size
    "{dim}#{parts.join('   ')}{x}"
  end

  # -- the one copy ----------------------------------------------------------------------------------------------
  # Each issued copy carries a serial, recorded on the character. Only the
  # copy with the current serial is theirs; any other (an old copy that
  # was in storage when a new one was issued) is withdrawn when it surfaces.
  def handbook?(item) = item.is_a?(YamiMUD::Item) && item.props&.dig("ad_handbook")
  def serial(c) = ADLib.state(c)["handbook_serial"]

  def owner_of_book?(c, item)
    return item["ad_owner"] == c.id if item["ad_owner"]

    own = item.gear && item.gear["own"] # (a copy from before serials: bound by name)
    own && own["mode"] == "character" && own["id"].to_s.casecmp?(c.name)
  end

  def current?(c, item) = serial(c) && item["ad_serial"] == serial(c)

  # Every copy of this character's handbook anywhere in the loaded world:
  # carried, in a bag, in a strongbox, a vault, a vehicle, on the ground.
  def copies(c, api)
    out = []
    c.each_descendant { |i| out << i if handbook?(i) }
    api.engine.world.each_item { |i| out << i if handbook?(i) && !out.include?(i) && owner_of_book?(c, i) }
    out
  end

  # The character's own copy, wherever it is (nil if none is loaded).
  def book_of(c, api = ADHooks.api(c))
    found = api ? copies(c, api) : [].tap { |o| c.each_descendant { |i| o << i if handbook?(i) } }
    found.find { |i| current?(c, i) } || (serial(c).nil? && found.find { |i| owner_of_book?(c, i) || i.carrier.equal?(c) })
  end

  # Writes the book's pages for its reader (chapter 15 from the world now).
  def refresh_book!(c, api, book = book_of(c, api))
    return unless book

    book["doc"] = { "title" => HANDBOOK["title"], "pages" => pages_for(c, api), "contents" => contents }
    book
  end

  # Marks a copy as the character's one copy.
  def adopt!(c, book)
    sn = serial(c) || SecureRandom.hex(8)
    book["ad_serial"] = sn
    book["ad_owner"] = c.id
    ADLib.update_state(c) { |s| s["handbook_serial"] = sn }
    book
  end

  # Withdraws every copy of this character's handbook but the current one.
  def withdraw_stale!(c, api)
    copies(c, api).each do |i|
      next if current?(c, i) || (!owner_of_book?(c, i) && !i.carrier.equal?(c))

      api.engine.world.destroy(i)
      YamiMUD::Log.info("[ashen_dominion] withdrew a superseded handbook of #{c.name}")
    end
  end

  # One bound copy: given at creation, recovered if mislaid, replaced if
  # lost, never two. Returns [book, how] (how: :carried, :recovered, :new).
  def give_book!(c, api)
    book = book_of(c, api)
    how = :new
    if book
      adopt!(c, book)
      withdraw_stale!(c, api) # (first: a stale copy in their bag would block the recall)
      how = :carried
      unless book.location.equal?(c)
        api.engine.world.transfer(book, c, reason: :ad_handbook_recall)
        how = :recovered
      end
    else
      ADLib.update_state(c) { |s| s.delete("handbook_serial") } # (a new serial: any copy out of reach is superseded)
      withdraw_stale!(c, api)
      book = adopt!(c, api.spawn("ad_catalog:frontier_handbook", into: c))
    end
    refresh_book!(c, api, book)
    [book, how]
  end
end

# -- when things happen ------------------------------------------------------------------------------------------
# Entering one's own homestead registers its claim.
on(:actor_entered) do |e|
  c = e[:actor]
  r = e[:room]
  next unless c.is_a?(YamiMUD::Character) && r&.flag?("ad_homestead")

  api = ADHooks.api(c) or next
  st = ADSettlement.of(c, api)
  next unless st && Array(st["rooms"]).include?(r.id)

  ADSettlement.found_territory!(c, api, st)
end

# Every login: the book is there (a lost one comes back) and current.
on(:character_login) do |e|
  c = e[:character]
  next unless c.is_a?(YamiMUD::Character) && ADLib.step_done?(c, "handbook")

  api = ADHooks.api(c) or next
  ADSettlement.give_book!(c, api)
  st = ADSettlement.of(c, api)
  ADSettlement.tell_protection_ended(c, st) if st
end

# The book is current whenever it is opened.
on(:command) do |e|
  c = e[:actor]
  next unless c.is_a?(YamiMUD::Character) && e[:command] == "read" && e[:args].to_s.match?(/\A(handbook|book|frontier|survival)/i)

  api = ADHooks.api(c) or next
  ADSettlement.refresh_book!(c, api)
end

# A superseded copy that comes out of storage is withdrawn as it moves.
on(:transferred) do |e|
  item = e[:entity]
  next unless ADSettlement.handbook?(item) && item["ad_owner"] && e[:reason] != :ad_handbook_recall

  owner = item.world&.players&.find { |p| p.id == item["ad_owner"] } or next # (offline: withdrawn at their login)
  next if ADSettlement.current?(owner, item)

  api = ADHooks.api(owner) or next
  api.engine.world.destroy(item)
  owner.send_text("An old, superseded copy of your handbook crumbles to dust.")
end

%i[construction_owner_changed construction_room_changed construction_upgraded construction_completed].each do |ev|
  on(ev) do |e|
    api = ADHooks.api or next
    st = api.construction.structure(e[:structure].to_s)
    next unless ADSettlement.homestead?(st)

    owner = api.engine.world.players.find { |p| "c:#{p.id}" == st["owner"] }
    next unless owner

    ADSettlement.claim_rooms!(owner, api)
    ADSettlement.refresh_book!(owner, api)
  end
end

# An annex (or anything else) the owner builds on their homestead.
on(:construction_completed) do |e|
  api = ADHooks.api or next
  st = api.construction.structure(e[:structure].to_s)
  next unless st && st["owner"].to_s.start_with?("c:") && !ADSettlement.homestead?(st)

  owner = api.engine.world.players.find { |p| "c:#{p.id}" == st["owner"] } or next
  home = ADSettlement.of(owner, api) or next
  next unless Array(home["rooms"]).include?(st["site"])

  ADSettlement.claim_rooms!(owner, api, st)
end

on(:construction_protection_changed) do |e|
  api = ADHooks.api or next
  ADSettlement.staff_changed_structure!(api, e[:structure], e[:by])
end

on(:territory_state_changed) do |e|
  api = ADHooks.api or next
  ADSettlement.staff_changed_territory!(api, e[:territory], e[:from], e[:to], e[:by])
end

every(300, name: "ashen dominion homestead protection") do |api|
  ADHooks.remember(api)
  ADSettlement.expire_protection!(api)
end

# (1.0.33) Homesteads that stand already are furnished at the next start.
on(:boot) { |e| ADSettlement.furnish_all!(e[:engine].api) }

# The lamp gives light while it is lit.
on(:mechanism_changed) do |e|
  next unless e[:item].proto_id == "ad_dugout:lamp"

  e[:to] == "lit" ? e[:item].set_flag("light") : e[:item].clear_flag("light")
end

# -- commands ---------------------------------------------------------------------------------------------------
command "handbook", category: "ashen dominion", usage: "handbook [<section> | <chapter> | all | replace]",
                    help: "The Frontier Survival Handbook: its chapters, one chapter, or a new copy if you lost yours." do |ctx|
  me = ctx.actor
  api = ctx.api
  if ctx.args.casecmp?("replace")
    _, how = ADSettlement.give_book!(me, api)
    next ctx.reply({ carried: "You already have your handbook.",
                     recovered: "Your handbook is returned to you from where you left it.",
                     new: "A clerk's copy of the Frontier Survival Handbook is pressed into your hands." }[how])
  end
  book = ADSettlement.book_of(me, api)
  pages = ADSettlement.pages_for(me, api)
  ADSettlement.refresh_book!(me, api, book) if book
  arg = ctx.args.to_s.strip
  if arg.empty?
    ctx.reply("{bold}{byellow}#{HANDBOOK['title']}{x}\n#{ADSettlement.contents}")
  elsif arg.casecmp?("all") || arg.casecmp?("chapters")
    ctx.reply(ADSettlement.all_chapters)
  elsif arg.match?(/\A\d+\z/)
    n = arg.to_i
    ctx.fail!("Chapters 1-#{pages.size}.") unless n.between?(1, pages.size)
    ctx.reply("#{pages[n - 1]}\n\n#{ADSettlement.chapter_nav(n)}")
  elsif (sec = ADSettlement.section_for(arg))
    ctx.reply(ADSettlement.section_page(sec))
  else
    ctx.fail!("No section or chapter '#{arg}'. 'handbook' shows the contents.")
  end
end

command "respawn", category: "ashen dominion", usage: "respawn [settlement | capital]",
                   help: "Where you wake after a defeat: your homestead's shelter or your capital." do |ctx|
  me = ctx.actor
  api = ctx.api
  if ctx.args.empty?
    home = me["home"] && api.engine.world.room(me["home"])
    next ctx.reply("You wake in #{home ? home.name : 'your capital'} after a defeat. 'respawn settlement' or 'respawn capital' to change it.")
  end
  room = ADSettlement.set_respawn!(me, api, ctx.args.downcase)
  ctx.reply("From now on you wake in #{api.engine.world.room(room)&.name} after a defeat.")
end

# -- the homestead outskirts (1.0.14) --------------------------------------------------------------------
# Every newcomer's homestead lies a few steps into the waste, and two wild
# things waited at each trailhead: a character walking home from creation,
# with a companion a day old and (for many) no weapon worth the name, was
# set on at once by two of them. On the way from each capital to its
# trailheads, at the trailheads and on the homestead rows, wild creatures
# no longer start a fight with a player. They are still there to hunt, and
# anything attacked fights back as before; beyond the outskirts nothing
# changes.
module ADOutskirts
  module_function

  def rooms(api)
    w = api.engine.world
    return @cache[1] if @cache && @cache[0].equal?(w)

    set = Set.new
    ADLib.civ_ids.each do |civ|
      start = w.room(ADLib.civ(civ)["start"].to_s) or next
      ADSettlement.trailheads(civ).each do |th|
        tr = w.room(th["room"].to_s) or next
        set << tr.id
        Array(ADSettlement.route(w, start, tr)).each { |_, r| set << r.id }
      end
    end
    @cache = [w, set]
    set
  end

  def outskirts?(api, room)
    return false unless room
    return true if rooms(api).include?(room.id)

    st = YamiMUD.best_effort("ashen_dominion: outskirts") { api.construction.structure_at(room) }
    !!(st && (ADSettlement.homestead?(st) || ADSettlement.row?(st)))
  end
end

combat_restriction do |attacker, target, _info, api|
  ADHooks.remember(api)
  next nil if attacker.is_a?(YamiMUD::Character) || !target.is_a?(YamiMUD::Character)
  next nil if api.engine.companions.companion?(attacker)
  next nil if api.engine.combat.engaged?(attacker) # (attacked, it fights back)
  next nil unless ADOutskirts.outskirts?(api, target.room)

  "#{attacker.name} keeps its distance this close to the homesteads."
end

command "cover", category: "ashen dominion", usage: "cover", help: "Close the hatch over your homestead's dug-out, from the yard or from inside." do |ctx|
  ADSettlement.cover!(ctx, open: false)
rescue YamiMUD::ValidationError => e
  ctx.fail!(e.message)
end

command "uncover", category: "ashen dominion", usage: "uncover", help: "Open the hatch over your homestead's dug-out." do |ctx|
  ADSettlement.cover!(ctx, open: true)
rescue YamiMUD::ValidationError => e
  ctx.fail!(e.message)
end
