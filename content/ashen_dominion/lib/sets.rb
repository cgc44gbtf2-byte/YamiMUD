# frozen_string_literal: true

# (1.0.12) The equipment collection (data/equipment_sets.yml): fifteen sets
# beside the three in lib/equipment.rb, eighteen in all.
#
#   - the sets: cumulative partial bonuses, a full-set ability and a bonus
#     for ascended pieces, built on the bundled item sets and ascension;
#   - their recipes (some only in one region's workshops: "regional crafting");
#   - the full-set abilities, resolved in combat here;
#   - the civilizations' set merchants, who ask for standing piece by piece;
#   - relic sites, surveyed by exploring;
#   - Panoply, a resonance for set pieces worn together (any mix of sets);
#   - the appearance of a complete set, and of an ascended one;
#   - 'gearsets', the collection and where each piece comes from.
#
# Requirements stay classless: statistics and proficiencies, never a
# civilization. Standing is earned with any civilization by anyone.

AD_SETS = ADLib.load("equipment_sets").freeze

module ADSets
  module_function

  DATA = AD_SETS
  SETS = DATA.fetch("sets").freeze
  STANDING = DATA.fetch("standing").freeze
  ITEMS = DATA.fetch("items").values.reduce({}, :merge).freeze
  # every catalog item (for the collection's listing of the classic sets)
  CATALOG = ADLib.load("items").values.reduce({}, :merge).merge(ITEMS).freeze
  NOW = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }

  # The three sets lib/equipment.rb defines, for the collection's listing.
  CLASSIC = {
    "bastion_warplate" => { "civilization" => "iron_dominion", "role" => "Sword, shield and plate: the Bastion's line, the first set a Kharn warden earns." },
    "veilwalker" => { "civilization" => "veiled_covenant", "role" => "A pilgrim's veil, focus and ward suit for the deep desert and its aether." },
    "meridian_fieldkit" => { "civilization" => "meridian_collective", "role" => "Coolsuit, vest, sidearm and implant: what every Collective operative is issued." }
  }.freeze

  def protos(piece) = Array(piece[0]).map { |i| "ad_catalog:#{i}" }
  def mech(sid) = SETS.dig(sid, "mechanic") || {}
  def effect_id(mid) = "ad_set_#{mid}"

  # The civilization and standing a merchant asks for a piece: [faction, min, rank name].
  PRICE_STANDING = SETS.each_with_object({}) do |(_, s), h|
    next unless s["civilization"]

    s["pieces"].each do |p|
      rank = p[2] or next
      protos(p).each { |r| h[r] = [s["civilization"], STANDING.fetch(rank), rank] }
    end
  end.freeze

  # Is a set's full ability active on this entity? (and is it ascended?)
  def effects(api, e)
    return [] unless api && e && YamiMUD::Gear.holder?(e) && api.gear.enabled?

    api.gear.effects_for(e)
  rescue StandardError
    []
  end

  def has?(list, mid) = list.any? { |x| x["id"] == effect_id(mid) }

  # A mechanic's multiplier, strengthened by a quarter when its whole set
  # has ascended (Ascension II or higher on every piece).
  def factor(list, mid, value)
    v = value.to_f
    has?(list, "#{mid}_ascended") ? 1.0 + ((v - 1.0) * 1.25) : v
  end

  def num(list, mid, value) = has?(list, "#{mid}_ascended") ? value.to_f * 1.25 : value.to_f

  def health(api, e) = [api.rpg.resource_value(e, :health).to_f, api.rpg.resource_max(e, :health).to_f]

  def prop(e, key) = e.respond_to?(:props) && e.props ? e.props[key] : nil

  def companion_owner(api, e)
    return nil unless e.respond_to?(:companion_data?) && e.companion_data?

    api.engine.companions.owner_of(e)
  rescue StandardError
    nil
  end

  # Short-lived combat state (a riposte readied, a blow in flight): not
  # saved, and gone with the entity.
  STATE = ObjectSpace::WeakKeyMap.new # (1.0.13: a WeakMap let the collector drop the values)
  def state(e) = (STATE[e] ||= {})

  # Cooldowns (Rebirth, Foresight) run on the wall clock and, for a
  # character, are saved with it: logging out, being reloaded or a restart
  # does not reset them. (An NPC's live only as long as it does.)
  def ready?(e, key) = cooldown_until(e, key) <= Time.now.to_f

  def cooldown_until(e, key)
    return state(e)[:"cd_#{key}"].to_f unless e.is_a?(YamiMUD::Character)

    Hash(ADLib.state(e)["set_cooldowns"])[key.to_s].to_f
  end

  def cool!(e, key, seconds)
    t = Time.now.to_f + seconds.to_f
    return state(e)[:"cd_#{key}"] = t unless e.is_a?(YamiMUD::Character)

    ADLib.update_state(e) do |st|
      st["set_cooldowns"] = Hash(st["set_cooldowns"]).select { |_, v| v.to_f > Time.now.to_f }.merge(key.to_s => t.round(1))
    end
    e.mark_dirty! if e.respond_to?(:mark_dirty!)
    t
  end

  # Every prototype that is a piece of one of the eighteen sets (the
  # earlier three included), for Panoply.
  # (Built from the definitions the caller's api sees, remembered per
  # definitions object, and never remembered half-built: during start-up a
  # set may not be registered yet.)
  def set_proto?(api, proto)
    defs = api.gear.defs
    unless @set_protos && @set_protos_for.equal?(defs)
      found = (CLASSIC.keys + SETS.keys).filter_map { |sid| defs.set(sid) }
      map = found.each_with_object({}) { |d, h| Array(d["pieces"]).each { |pc| pc["protos"].each { |r| h[r] = true } } }
      return map.key?(proto.to_s) if found.size < CLASSIC.size + SETS.size

      @set_protos = map
      @set_protos_for = defs
    end
    @set_protos.key?(proto.to_s)
  end

  # Rebirth: the core restores its share of health and starts cooling down.
  def rebirth!(api, e, list)
    m = AD_SET_M["rebirth"]
    _, max = health(api, e)
    api.rpg.restore(e, :health, (max * num(list, "rebirth", m["heal"])).round)
    cool!(e, "rebirth", m["cooldown"])
    e.send_text("{byellow}Your phoenix core flares: you stay on your feet, and the fire mends you.{x}") if e.respond_to?(:send_text)
    e.room&.broadcast("Orange fire bursts from #{e.pn}'s chest, and #{e.pn} stays standing.", except: e) if e.respond_to?(:pn)
  end

  # Where a catalog item can be had, in words (never ids): crafting,
  # merchants, quests, drops, exploration.
  def sources(item_id)
    @sources ||= build_sources
    @sources[item_id.to_s] || []
  end

  def build_sources
    out = Hash.new { |h, k| h[k] = [] }
    world = ADLib.load("world")
    exp = ADLib.load("world_expansion")
    camp = ADLib.load("campaigns")
    npcs = Hash(world["npcs"]).merge(Hash(exp["npcs"])).merge(Hash(camp["npcs"])).merge(Hash(DATA["npcs"]))
    shops = Hash(world["shops"]).merge(Hash(exp["shops"])).merge(Hash(DATA["shops"]))
    CATALOG.each do |id, it|
      r = it["recipe"] or next
      where = r["region"] ? " in #{area_name(r['region'])}" : ""
      out[id] << "crafted (#{r['discipline'].tr('_', ' ')}) at a #{r['station'].tr('_', ' ')}#{where}"
    end
    npcs.each do |nid, n|
      sh = n["shop"] && shops[n["shop"]] or next
      Array(sh["sells"]).each do |i|
        st = PRICE_STANDING["ad_catalog:#{i}"]
        out[i] << "sold by #{n['name']}#{st ? " (#{st[2]} with the #{ADLib.civ(st[0])&.[]('name')})" : ''}"
      end
    end
    Hash(world["quests"]).merge(Hash(exp["quests"])).merge(Hash(camp["quests"])).merge(Hash(DATA["quests"])).each_value do |q|
      Array(q.dig("rewards", "items")).each { |ref| out[ref.split(":", 2).last] << "reward of the quest \"#{q['name']}\"" }
    end
    loot_sources.each { |item, why| out[item] |= why }
    out.transform_values(&:uniq)
  end

  def area_name(key) = { "ad_kharn" => "Bastion Kharn", "ad_hollowmere" => "Hollowmere", "ad_meridian" => "Meridian",
                         "ad_frontier" => "Concord Crossing" }[key.to_s] || key.to_s

  # Which creatures' loot gives an item or a set's pieces (by name, rank).
  def loot_sources
    cre = ADLib.load("creatures")
    enc = ADLib.load("encounters")
    creatures = cre["creatures"].merge(enc["creatures"])
    tables = Hash.new { |h, k| h[k] = [] }
    creatures.each_value { |c| tables[c["loot"]] << c if c["loot"] }
    out = Hash.new { |h, k| h[k] = [] }
    DATA.fetch("loot").each do |table, entries|
      who = tables[table]
      next if who.empty?

      ranks = who.map { |c| c["rank"] || "normal" }.uniq
      label = if ranks == ["world_boss"] then who.size == 1 ? "the world boss #{who.first['name']}" : "world bosses"
              elsif ranks == ["boss"] then who.size == 1 ? "the regional boss #{who.first['name']}" : "regional bosses"
              elsif ranks == ["elite"] then who.size == 1 ? "the elite #{who.first['name']}" : "elite enemies"
              else who.map { |c| c["name"] }.first(2).join(" and ")
              end
      entries.each do |e|
        how = e["chance"] ? "sometimes dropped" : "dropped"
        ids = e["set"] ? SETS[e["set"]]["pieces"].flat_map { |p| Array(p[0]) } : [e["item"]]
        ids.each { |i| out[i] << "#{how} by #{label}" }
      end
    end
    out.transform_values { |v| v.uniq.first(4) }
  end

  def describe_mod(m)
    n = m["value"].to_i
    what = (m["stat"] || (m["resource"] == "health" ? "max health" : m["resource"])).to_s.tr("_", " ")
    "#{n.positive? ? '+' : ''}#{n} #{what}"
  end

  def describe_requires(r)
    return [] unless r

    return r["all"].flat_map { |x| describe_requires(x) } if r["all"]
    return [r["any"].flat_map { |x| describe_requires(x) }.join(" or ")] if r["any"]
    return ["#{r['stat'].tr('_', ' ')} #{r['min']}+"] if r["stat"]
    return r["skill"].map { |s, rank| "#{ADChargen.prof_name(s) rescue s.tr('_', ' ')} #{rank}" } if r["skill"].is_a?(Hash) # rubocop:disable Style/RescueModifier

    []
  end

  def slot_word(it)
    g = it["gear"]
    return "weapon" if g["category"] == "weapon"
    return "shield" if g["category"] == "shield"
    return "implant" if g["category"] == "implant"
    return "accessory" if g["category"] == "accessory"

    Array(Array(g["slots"]).first).first.to_s.tr("_", " ")
  end

  # Relic sites: survey (a cipher; two the first time), again after the wait.
  SITES = DATA.dig("relic_sites", "rooms").to_h { |r| [r, true] }.freeze
  RESURVEY = DATA.dig("relic_sites", "resurvey_hours").to_f * 3600
end

# -- recipes (regional ones need a station in that area) ---------------------------------------------------
requirement_type :ad_region do |entity, value, _spec, _api|
  room = entity.respond_to?(:room) ? entity.room : nil
  (room && room.id.to_s.start_with?("#{value}:")) || "a workshop in #{ADSets.area_name(value)}"
end

ADSets::ITEMS.each do |id, item|
  r = item["recipe"] or next

  recipe :"ad_#{id}", name: item["name"].sub(/\A(an?|the|a set of|a pair of|a suit of) /, "").then { |n| n[0].upcase + n[1..] } do
    discipline r["discipline"].to_sym
    station r["station"].to_sym
    duration r["seconds"] || 60
    environment({ "ad_region" => r["region"] }) if r["region"]
    Array(r["inputs"]).each { |proto, qty| input item: "ad_catalog:#{proto}", qty: qty }
    output item: "ad_catalog:#{id}", qty: r["count"] || 1
  end
end

# -- the sets ---------------------------------------------------------------------------------------------------
ADSets::SETS.each do |sid, s|
  m = s["mechanic"]
  full = s["pieces"].size
  item_set sid.to_sym do
    name s["name"]
    description "#{s['description']} #{s['role']}"
    mode :cumulative
    s["pieces"].each { |p| piece ADSets.protos(p), name: p[1] }
    s["bonuses"].each { |count, b| bonus count.to_i, mods: b["mods"] }
    bonus full, description: "#{m['name']}: #{m['text']}",
                effects: [{ id: ADSets.effect_id(m["id"]), kind: "custom", name: m["name"], description: m["text"] }]
  end
  configure_item_set sid.to_sym, ascension: {
    track: :ascension, mode: :cumulative,
    thresholds: [
      { key: :paired, name: "Ascended pair", pieces: 2, mods: s.dig("ascended", "mods") },
      { key: :ascended, name: "#{m['name']}, ascended", complete: true, min_tier: 2,
        effects: [{ id: ADSets.effect_id("#{m['id']}_ascended"), kind: "custom",
                    description: "#{m['name']} is a quarter stronger." }],
        looks: ["ad_set_#{sid}_ascended"] }
    ]
  }
  look = s["look"]
  appearance_effect :"ad_set_#{sid}", name: s["name"], category: :aura, scope: :entity, auto: true, entities: %w[character npc],
                                      colors: look["colors"], ansi: look["ansi"], text: look["text"], room: look["room"], short: look["short"],
                                      priority: 45, when: { set: { id: sid, pieces: full } }
  appearance_effect :"ad_set_#{sid}_ascended", name: "#{s['name']}, ascended", category: :glow, scope: :wearer,
                                               colors: look["colors"], ansi: look["ansi"], style: %w[bold],
                                               text: "Every piece of {his} #{s['name']} burns with a steady {color} light, ascended as one.",
                                               room: "burning {color} in ascended #{s['name']}", short: "ascended"
end

# -- Panoply: set pieces worn together (any mix), counted with their advancement ------------------------------
# Only pieces of the eighteen sets count (the earlier three included, by
# set membership rather than a tag, so their unchanged items count too);
# other gear adds nothing however far it is refined.
advancement_formula :ad_panoply_points do |vars, ctx|
  item = ctx[:item]
  api = ctx[:api] # (the gear system's own, as it scores the item)
  api && item && ADSets.set_proto?(api, item.proto_id) ? vars[:points].to_f + 2.0 : 0.0
end

resonance_category :ad_panoply, name: "Panoply", description: "Set pieces worn together, of any sets, and the work put into them." do
  applies %w[weapon armor shield jewelry accessory implant]
  points({ tracks: { refinement: 0.5, ascension: 3 }, rule: "ad_panoply_points" })
  combine :sum
  min_items 3
  threshold 10, name: "Matched", mods: [{ stat: :durability, op: :add, value: 1 }]
  threshold 20, name: "Kitted", mods: [{ resource: :health, target: :max, op: :add, value: 15 }]
  threshold 34, name: "Panoplied", mods: [{ stat: :perception, op: :add, value: 1 }, { stat: :reflexes, op: :add, value: 1 }]
end

# -- full-set abilities in combat ---------------------------------------------------------------------------------
# (each reads the set's numbers from the data; the ascended set adds a quarter)
AD_SET_M = ADSets::SETS.to_h { |_, s| [s["mechanic"]["id"], s["mechanic"]] }.freeze

combat_formula(:damage) do |comps, ctx, api|
  who = ctx.combatant
  tgt = ctx.target
  mine = ADSets.effects(api, who)
  owner = mine.empty? ? ADSets.companion_owner(api, who) : nil
  theirs = owner ? ADSets.effects(api, owner) : []
  # Sovereign's Banner can come from an ally in the room, so it is weighed
  # first: neither attacker nor target need wear any set
  banner = ADSetBanner.factor(api, who, "dealt")
  next comps if mine.empty? && theirs.empty? && banner == 1.0

  mult = banner
  pen = 0.0
  typed = {}
  cls = ctx.profile["class"].to_s
  if ADSets.has?(mine, "unstoppable") && cls == "heavy_gun"
    mult *= ADSets.factor(mine, "unstoppable", AD_SET_M["unstoppable"]["heavy_dealt"])
  end
  if ADSets.has?(mine, "riposte") && (st = ADSets.state(who))[:riposte].to_f > ADSets::NOW.()
    mult *= ADSets.factor(mine, "riposte", AD_SET_M["riposte"]["dealt"])
    st[:riposte] = nil
  end
  if ADSets.has?(mine, "breach") && %w[elite boss world_boss].include?(ADSets.prop(tgt, "ad_rank").to_s)
    mult *= ADSets.factor(mine, "breach", AD_SET_M["breach"]["dealt"])
    pen += ADSets.num(mine, "breach", AD_SET_M["breach"]["pen"])
  end
  if ADSets.has?(mine, "weave")
    f = ADSets.factor(mine, "weave", AD_SET_M["weave"]["dealt"])
    AD_SET_M["weave"]["types"].each { |t| typed[t] = (typed[t] || 1.0) * f }
  end
  if ADSets.has?(mine, "ghost") && tgt
    hp, max = ADSets.health(api, tgt)
    mult *= ADSets.factor(mine, "ghost", AD_SET_M["ghost"]["dealt"]) if max.positive? && hp >= max
  end
  if ADSets.has?(mine, "deadeye") && AD_SET_M["deadeye"]["classes"].include?(cls)
    mult *= ADSets.factor(mine, "deadeye", AD_SET_M["deadeye"]["dealt"])
  end
  if ADSets.has?(mine, "overclock") && cls == "energy"
    mult *= ADSets.factor(mine, "overclock", AD_SET_M["overclock"]["energy_dealt"])
  end
  if ADSets.has?(mine, "reap") && tgt
    hp, max = ADSets.health(api, tgt)
    mult *= ADSets.factor(mine, "reap", AD_SET_M["reap"]["dealt"]) if max.positive? && hp < max * AD_SET_M["reap"]["below"].to_f
  end
  if ADSets.has?(mine, "horizon")
    mult *= ADSets.factor(mine, "horizon", AD_SET_M["horizon"]["dealt"])
    pen += ADSets.num(mine, "horizon", AD_SET_M["horizon"]["pen"])
  end
  if ADSets.has?(mine, "treasure") && (AD_SET_M["treasure"]["kinds"].include?(ADSets.prop(tgt, "ad_kind").to_s) || ADSets.prop(tgt, "ad_machine"))
    mult *= ADSets.factor(mine, "treasure", AD_SET_M["treasure"]["dealt"])
  end
  # a companion's owner: Soul Tether and Overclock
  mult *= ADSets.factor(theirs, "tether", AD_SET_M["tether"]["companion_dealt"]) if ADSets.has?(theirs, "tether")
  mult *= ADSets.factor(theirs, "overclock", AD_SET_M["overclock"]["companion_dealt"]) if ADSets.has?(theirs, "overclock")
  next comps if mult == 1.0 && pen.zero? && typed.empty?

  comps.map do |c|
    m = mult * (typed[c["type"].to_s] || 1.0)
    c.merge("raw" => c["raw"].to_f * m, "pen" => c["pen"].to_f + pen)
  end
end

module ADSetBanner
  module_function

  # The banner's factor for an entity (itself, its owner if a companion, or a
  # party ally in the room wearing the complete set); several do not add up.
  def factor(api, who, key)
    return 1.0 unless who.respond_to?(:room) && who.room

    me = ADSets.companion_owner(api, who) || who
    parties = api.engine.parties
    best = nil
    who.room.characters.each do |c|
      next unless c.equal?(me) || (parties.respond_to?(:allies?) && parties.allies?(me, c))

      list = ADSets.effects(api, c)
      next unless ADSets.has?(list, "banner")

      f = ADSets.factor(list, "banner", AD_SET_M["banner"][key])
      best = best.nil? ? f : (key == "dealt" ? [best, f].max : [best, f].min)
    end
    best || 1.0
  rescue StandardError
    1.0
  end
end

combat_formula(:mitigation) do |comps, ctx, api|
  tgt = ctx.target
  # Soul Tether heals by health actually lost, so note it before the blow
  if tgt && ADSets.has?(ADSets.effects(api, ctx.combatant), "tether")
    ADSets.state(tgt)[:hp_before] = ADSets.health(api, tgt).first
  end
  mine = ADSets.effects(api, tgt)
  owner = mine.empty? ? ADSets.companion_owner(api, tgt) : nil
  theirs = owner ? ADSets.effects(api, owner) : []
  mult = ADSetBanner.factor(api, tgt, "taken")
  next comps if mine.empty? && theirs.empty? && mult == 1.0

  if ADSets.has?(mine, "unstoppable")
    hp, max = ADSets.health(api, tgt)
    mult *= ADSets.factor(mine, "unstoppable", AD_SET_M["unstoppable"]["taken"]) if max.positive? && hp > max * AD_SET_M["unstoppable"]["above"].to_f
  end
  mult *= ADSets.factor(mine, "shell", AD_SET_M["shell"]["taken"]) if ADSets.has?(mine, "shell")
  mult *= ADSets.factor(theirs, "overclock", AD_SET_M["overclock"]["companion_taken"]) if ADSets.has?(theirs, "overclock")
  energy = ADSets.has?(mine, "horizon") ? ADSets.factor(mine, "horizon", AD_SET_M["horizon"]["energy_taken"]) : 1.0
  comps.each do |c|
    next unless c.is_a?(Hash)

    c["final"] = c["final"].to_f * mult * (c["type"].to_s == "energy" ? energy : 1.0)
  end
  # Rebirth: a blow that would defeat its wearer leaves them standing
  if ADSets.has?(mine, "rebirth")
    st = ADSets.state(tgt)
    hp, = ADSets.health(api, tgt)
    total = comps.sum { |c| c.is_a?(Hash) ? c["final"].to_f : 0.0 }
    if total >= hp && total.positive? && hp.positive? && ADSets.ready?(tgt, "rebirth")
      left = (hp - 1).floor # (whole points: rounding the blow up must not make it lethal again)
      keep = [left, 0].max / total
      comps.each { |c| c["final"] = c["final"].to_f * keep if c.is_a?(Hash) }
      if left >= 1
        st[:rebirth_pending] = true # (the core flares once the blow has landed)
      else
        ADSets.rebirth!(api, tgt, mine) # at 1 health or less: the blow is turned aside entirely, and no blow lands to flare after
      end
    end
  end
  comps
end

combat_formula(:defense) do |chance, ctx, api|
  list = ADSets.effects(api, ctx.target)
  next chance if list.empty?

  %w[riposte foresight ghost].each do |mid|
    chance += ADSets.num(list, mid, AD_SET_M[mid]["defense"]) if ADSets.has?(list, mid)
  end
  chance
end

combat_formula(:crit) do |chance, ctx, api|
  list = ADSets.effects(api, ctx.combatant)
  next chance unless ADSets.has?(list, "deadeye") && AD_SET_M["deadeye"]["classes"].include?(ctx.profile["class"].to_s)

  chance + ADSets.num(list, "deadeye", AD_SET_M["deadeye"]["crit"])
end

on_combat_event(:defense_succeeded) do |e|
  o = e[:outcome] or next
  # a parry or a dodge, in full: not a block, not a partial defence
  next unless %w[parried dodged].include?(e[:result].to_s) && %w[parry dodge].include?(o.defense.to_s)

  d = o.defender
  api = ADHooks.api(d) or next
  list = ADSets.effects(api, d)
  next unless ADSets.has?(list, "riposte")

  ADSets.state(d)[:riposte] = ADSets::NOW.() + AD_SET_M["riposte"]["window"].to_f
end

on_combat_event(:damage_applied) do |e|
  o = e[:outcome] or next
  tgt = e[:target]
  amount = e[:amount].to_f
  att = o.attacker
  api = ADHooks.api(tgt) || ADHooks.api(att) or next
  # Soul Tether: the wearer drinks back part of what it dealt
  alist = ADSets.effects(api, att)
  if ADSets.has?(alist, "tether") && amount.positive? && tgt
    # health the target actually lost (not the blow's size: overkill on a
    # weakened enemy heals nothing extra, nor does damage a companion took for it)
    before = ADSets.state(tgt).delete(:hp_before)
    lost = before ? (before.to_f - ADSets.health(api, tgt).first).clamp(0.0, amount) : 0.0
    heal = (lost * ADSets.num(alist, "tether", AD_SET_M["tether"]["drain"])).round
    api.rpg.restore(att, :health, heal) if heal.positive?
  end
  tlist = ADSets.effects(api, tgt)
  next if tlist.empty?

  st = ADSets.state(tgt)
  ADSets.rebirth!(api, tgt, tlist) if st.delete(:rebirth_pending)
  if ADSets.has?(tlist, "foresight")
    m = AD_SET_M["foresight"]
    hp, max = ADSets.health(api, tgt)
    if max.positive? && hp.positive? && hp < max * m["below"].to_f && ADSets.ready?(tgt, "foresight")
      api.rpg.restore(tgt, :health, (max * ADSets.num(tlist, "foresight", m["heal"])).round)
      ADSets.cool!(tgt, "foresight", m["cooldown"])
      tgt.send_text("{bmagenta}You saw this moment coming, and step back from it: your wounds close.{x}") if tgt.respond_to?(:send_text)
    end
  end
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] set ability: #{err.message}")
end

# -- the set merchants: standing, piece by piece ---------------------------------------------------------------
on(:before_buy) do |e|
  need = ADSets::PRICE_STANDING[e[:proto].to_s] or next
  actor = e[:actor]
  faction, min, rank = need
  next if actor.respond_to?(:standing) && actor.standing(faction).to_i >= min

  civ = ADLib.civ(faction)&.[]("name") || faction
  e.cancel!("That piece is issued to those #{rank} with the #{civ} or better (standing #{min}); yours is " \
            "#{actor.respond_to?(:standing) ? actor.standing(faction).to_i : 0}. Their quests raise it, whoever you are.")
end

# -- relic sites -----------------------------------------------------------------------------------------------
on(:actor_entered) do |e|
  c = e[:actor]
  room = e[:room]
  next unless room && ADSets::SITES[room.id] && c.is_a?(YamiMUD::Character)

  now = Time.now.to_i
  last = Hash(ADLib.state(c)["relic_surveys"])[room.id]
  next if last && now - last.to_i < ADSets::RESURVEY

  api = ADHooks.api(c) or next
  n = last ? 1 : 2
  n += AD_SET_M["treasure"]["extra_ciphers"].to_i if ADSets.has?(ADSets.effects(api, c), "treasure")
  ADLib.update_state(c) { |st| st["relic_surveys"] = Hash(st["relic_surveys"]).merge(room.id => now) }
  c.mark_dirty! if c.respond_to?(:mark_dirty!)
  n.times { api.engine.world.spawn("ad_catalog:relic_cipher", into: c, spawned_by: "relic_site") }
  c.send_text("{yellow}You survey the old place and rub #{n == 1 ? 'a relic cipher' : "#{n} relic ciphers"} from its glyphs.{x}")
  # (1.0.13) sometimes an ancient data core too (data/progression.yml
  # relic_core_chance): a Master technique to 'decipher'. The roll is
  # seeded by the character, the site and the survey, so it can be replayed.
  chance = ADLib::PROGRESSION["relic_core_chance"].to_f
  if chance.positive? && ADCreation.rng_for(c, "relic_core|#{room.id}|#{now}").rand < chance
    api.engine.world.spawn("ad_catalog:ancient_data_core", into: c, spawned_by: "relic_site")
    c.send_text("{bcyan}Under the glyphs, a sealed housing: you pry out an ancient data core. ('decipher core' to study it.){x}")
  end
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] relic site: #{err.message}")
end

# -- 'gearsets': the collection ---------------------------------------------------------------------------------
module ADSetShow
  module_function

  def all_sets(api)
    ADSets::CLASSIC.keys + ADSets::SETS.keys
  end

  def worn_count(api, me, sid)
    (api.gear.state(me).sets || {}).dig(sid, "count").to_i
  rescue StandardError
    0
  end

  def find(api, words)
    w = words.downcase.strip
    names = all_sets(api).to_h { |sid| [sid, api.gear.defs.set(sid)&.name.to_s.downcase] }
    names.find { |_, n| n == w }&.first || names.find { |_, n| n.start_with?(w) }&.first ||
      names.find { |_, n| n.split.any? { |x| x.start_with?(w) } }&.first || names.find { |_, n| n.include?(w) }&.first
  end

  def summary(api, me)
    lines = ["{bold}The equipment collection{x}: eighteen sets. Bonuses add up as you wear more of a set, and pieces of different sets mix freely."]
    groups = ADLib.civ_ids.map { |civ| [ADLib.civ(civ)["name"], civ] } + [["Universal (found in the open world)", nil]]
    groups.each do |label, civ|
      lines << "" << "{bwhite}#{label}{x}"
      all_sets(api).each do |sid|
        s = ADSets::SETS[sid] || ADSets::CLASSIC[sid]
        next unless s["civilization"] == civ

        d = api.gear.defs.set(sid) or next
        max = d["pieces"].size
        have = worn_count(api, me, sid)
        lines << "  #{d.name.ljust(20)} #{have.positive? ? "{green}#{have}/#{max} worn{x}" : "{dim}#{max} pieces{x}"}  #{s['role']}"
      end
    end
    lines << "" << "'gearsets <set>' for its pieces, bonuses, full-set ability and where to find each piece."
    lines.join("\n")
  end

  def detail(api, me, sid)
    d = api.gear.defs.set(sid)
    s = ADSets::SETS[sid]
    c = s || ADSets::CLASSIC[sid]
    civ = c["civilization"] && ADLib.civ(c["civilization"])
    have = (api.gear.state(me).sets || {})[sid] || {}
    lines = ["{bold}#{d.name}{x} #{civ ? "(#{civ['name']} craft; anyone may wear it)" : '(universal)'}", "  #{c['role']}"]
    lines << "" << "{bwhite}Pieces{x}"
    d["pieces"].each do |p|
      worn = have.dig("pieces", p["key"])
      p["protos"].each_with_index do |ref, i|
        id = ref.split(":", 2).last
        it = ADSets::CATALOG[id]
        name = it ? it["name"] : (api.engine.world.prototype(ref)&.name || p["name"])
        req = it ? ADSets.describe_requires(it.dig("gear", "requires")) : []
        mark = worn ? "{green}[x]{x}" : "[ ]"
        lines << "  #{i.zero? ? mark : '   '} #{i.zero? ? '' : 'or '}#{name} (#{it ? ADSets.slot_word(it) : p['name'].downcase})#{req.empty? ? '' : " - needs #{req.join(', ')}"}"
        src = ADSets.sources(id)
        lines << "        #{src.first(3).join('; ')}" unless src.empty?
      end
    end
    mats = d["pieces"].flat_map { |p| p["protos"] }.flat_map do |ref|
      Array(ADSets::CATALOG.dig(ref.split(":", 2).last, "recipe", "inputs")).map(&:first)
    end.uniq.select { |m| ADSets::DATA["materials"].key?(m) }
    unless mats.empty?
      lines << "" << "{bwhite}Materials{x}"
      mats.each { |m| lines << "  #{ADSets::ITEMS[m]['name'].sub(/\A(an?|the) /, '').sub(/\A(plate|pair|chunk) of /, '')}: #{ADSets::DATA['materials'][m]}" }
    end
    lines << "" << "{bwhite}Bonuses{x} (they add up)"
    d["bonuses"].each do |count, b|
      on = Array(have["thresholds"]).include?(count.to_i)
      text = Array(b["mods"]).map { |m| ADSets.describe_mod(m) }
      text << b["description"] if b["description"]
      lines << "  #{on ? '{green}' : ''}#{count} pieces: #{text.join(', ')}#{on ? '{x}' : ''}"
    end
    if s
      lines << "" << "{bwhite}Ascended{x} (ascend pieces at a master smith's)"
      lines << "  2 ascended pieces: #{Array(s.dig('ascended', 'mods')).map { |m| ADSets.describe_mod(m) }.join(', ')}"
      lines << "  the whole set at Ascension II: #{s['mechanic']['name']} grows a quarter stronger, and the set shines"
    end
    lines << "" << "Mix freely: partial bonuses from several sets add up. Set pieces also count toward Panoply, the resonance of matched gear."
    lines.join("\n")
  end
end

command "gearsets", aliases: %w[collection], category: "ashen dominion", usage: "gearsets [set]",
                    help: "The eighteen equipment sets: what each is for, its pieces and bonuses, its full-set ability, and where to find each piece." do |ctx|
  api = ctx.api
  me = ctx.actor
  arg = ctx.args.to_s.strip
  next ctx.reply(ADSetShow.summary(api, me)) if arg.empty?

  sid = ADSetShow.find(api, arg) or ctx.fail!("There is no set called #{arg}. 'gearsets' lists them all.")
  ctx.reply(ADSetShow.detail(api, me, sid))
end
