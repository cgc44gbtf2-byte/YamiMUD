# frozen_string_literal: true

# (1.0.26) Finding the way (data/assistance.yml routes:). Directions over
# the world's own exits, for places a character may know: rooms they have
# been in, their own capital (its guides hand out maps), the roads to the
# homesteads, and homestead rows. A way never goes through, and a
# destination never is, a room outside those; hidden and undiscovered exits
# are left out. Every step is asked of the same rules walking asks (doors,
# exit conditions, terrain, private property), and nobody is moved.

module ADRoutes
  CFG = ADLib.load("assistance")["routes"].freeze

  Way = Struct.new(:from, :to, :steps, :blocked, keyword_init: true) # steps: [[direction, room], ...]; blocked: [[room, why], ...]

  # What a service is called when asked for (words => how to find it).
  KINDS = {
    "storage" => { words: %w[storage store warehouse locker lockers], service: "storage", has: "a place to store things" },
    "bank" => { words: %w[bank banks vault money], service: "bank", has: "a bank" },
    "medical" => { words: %w[medical healer doctor hospital infirmary clinic surgeon medic mender], service: "mender", has: "healers" },
    "garage" => { words: %w[garage garages vehicle vehicles mechs hangar], service: "vehicles", has: "vehicles for sale" },
    "companions" => { words: %w[companion companions kennel kennels stable pets], service: "companions", has: "companions for sale" },
    "trainer" => { words: %w[trainer trainers instructor teacher training], service: "trainer", has: "a trainer" },
    "merchant" => { words: %w[merchant merchants shop shops seller market vendor], service: "shop", has: "a shop" },
    "guide" => { words: %w[guide newcomers], service: "guide", has: "the newcomers' guide" },
    "water" => { words: %w[water well spring], has: "water" },
    "crafting" => { words: %w[crafting craft station stations workshop], has: "a crafting station" },
    "ground" => { words: %w[ground grounds practice range dummy], has: "training targets" },
    "shelter" => { words: %w[shelter roof indoors cover], has: "a roof" }
  }.freeze

  module_function

  # -- what a character knows --------------------------------------------------------------------------

  def own_area(c) = ADLib.civ(ADLib.char_civ(c))&.dig("area")

  def known?(c, room, api)
    return true if c.explored?(room.id) || room.equal?(c.room)
    return true if room.area && room.area.key == own_area(c)

    ADOutskirts.rooms(api).include?(room.id) || room.flag?("ad_trail") || own_home?(c, room, api)
  end

  def own_home?(c, room, api)
    return false unless room.flag?("ad_homestead")

    st = ADSettlement.of(c, api)
    !!(st && Array(st["rooms"]).include?(room.id))
  end

  # -- one step ----------------------------------------------------------------------------------------

  # [room beyond, nil or why it can't be walked now], or nil: not a way
  # this character knows of.
  def step(c, room, ex, api)
    w = api.engine.world
    return nil if ex.dynamic? || ex.expired? || (ex.hidden? && !c.explored?(ex.to)) || (ex.secret? && !w.discovered?(c, room, ex))

    to = w.room(ex.to) or return nil
    return nil unless known?(c, to, api)

    [to, refusal(c, room, ex, to, api)]
  end

  def refusal(c, room, ex, to, api)
    w = api.engine.world
    if ex.closed? && ex.locked?
      return "the #{ex.name} #{ex.direction} is locked" unless ex.key && c.items.any? { |i| i.proto_id == ex.key }
    end
    if (why = w.failed_condition(ex, c, room))
      return why.to_s.sub(/\.\z/, "").sub(/\A./, &:downcase)
    end
    begin
      w.check_terrain!(c, to, w.terrain_of(to))
    rescue YamiMUD::ValidationError => e
      return e.message.sub(/\.\z/, "").sub(/\A./, &:downcase)
    end
    return "nobody may walk in there" if to.flag?("no_entry")

    private_place(c, room, to, api)
  end

  def private_place(c, from, to, api)
    props = api.properties
    if props&.active? && (why = props.entry_refusal(c, from, to))
      return why.to_s.sub(/\.\z/, "").sub(/\A./, &:downcase)
    end
    cons = api.construction
    st = cons&.active? ? cons.structure_at(to) : nil
    return nil unless st && cons.property_of(st).nil?

    same = cons.structure_at(from)
    same && same["id"] == st["id"] || cons.can?(c, st, "enter") ? nil : "#{st['name']} is private"
  rescue StandardError
    nil
  end

  # -- searching ---------------------------------------------------------------------------------------

  # The nearest room the block accepts, by breadth-first search: a Way, or
  # nil. avoid: rooms not to pass through. blocked: true lets the search
  # pass what can't be walked now, noting why.
  def search(c, api, from: c.room, avoid: nil, blocked: false)
    return nil unless from
    return Way.new(from: from, to: from, steps: [], blocked: []) if yield(from)

    prev = { from.id => nil }
    queue = [[from, 0]]
    until queue.empty?
      room, depth = queue.shift
      next if depth >= CFG["max"].to_i

      room.exits.each_value do |ex|
        next if prev.key?(ex.to)

        to, why = step(c, room, ex, api)
        next if to.nil? || (why && !blocked)

        found = yield(to)
        next if !found && avoid&.call(to)

        prev[to.id] = [room, ex.direction, to, why]
        return unwind(from, to, prev) if found

        queue << [to, depth + 1]
      end
    end
    nil
  end

  def unwind(from, to, prev)
    steps = []
    blocked = []
    cur = to
    while (p = prev[cur.id])
      steps.unshift([p[1], p[2]])
      blocked.unshift([p[2], p[3]]) if p[3]
      cur = p[0]
    end
    Way.new(from: from, to: to, steps: steps, blocked: blocked)
  end

  # The nearest: open if there is an open way, else one with what bars it.
  def nearest(c, api, &want) = search(c, api, &want) || search(c, api, blocked: true, &want)

  def to_room(c, api, room) = nearest(c, api) { |r| r.equal?(room) }

  # -- what is where ------------------------------------------------------------------------------------

  def services(room) = room.npcs.filter_map { |n| (s = n.props&.dig("ad_service")).is_a?(Hash) ? [n, s] : nil }

  def keeper(room, service) = services(room).find { |_, s| s[service] }&.first

  # The proficiencies this room's trainers teach: {prof id => npc}.
  def taught(room, api)
    out = {}
    room.npcs.each do |n|
      next unless n.proto_id

      api.rpg.defs.trainers.each_value do |t|
        next unless t.npcs.include?(n.proto_id)

        ADLib::PROFS.each_key { |pid| out[pid] ||= n if t.skills.key?(ADLib.skill_of(pid)) }
      end
    end
    out
  end

  def sells(room, api) = services(room).filter_map { |n, s| s["shop"] && [n, api.record("shop", s["shop"]) || shop_of(n, api)] }

  def shop_of(npc, api) = api.records("shop").find { |r| r["data"]["keeper"] == npc.proto_id }

  # [npc, prototype] of a shop here that sells something of this name.
  def seller(room, api, word)
    w = word.downcase
    sells(room, api).each do |npc, rec|
      Array(rec&.dig("data", "sells")).each do |ref|
        p = api.engine.world.prototype(ref) or next
        words = [YamiMUD::ANSI.strip(p.name).downcase, *Array(p["keywords"]).map(&:to_s), p.data.dig("gear", "category").to_s, *Array(p.data.dig("gear", "tags")).map(&:to_s)]
        return [npc, p] if words.any? { |x| x == w || x.split.include?(w) || (w.size > 3 && x.include?(w)) }
      end
    end
    nil
  end

  def station(room) = room.contents.filter_map { |i| i.respond_to?(:proto_id) && i.is_a?(YamiMUD::Item) ? i.proto_id.to_s[/:station_(\w+)\z/, 1] : nil }.first

  def target?(room) = room.npcs.any? { |n| ADTraining.target?(n) }

  def kind?(kind, room, api, _c = nil)
    case kind
    when "water" then !!ADWater.source(room)
    when "crafting" then !!station(room)
    when "ground" then target?(room)
    when "shelter" then ADSurvival.indoors?(api, room)
    else !!keeper(room, KINDS.dig(kind, :service))
    end
  end

  def kind_named(word) = KINDS.find { |_, k| k[:words].include?(word.to_s.downcase) }&.first

  # What makes a place worth remembering, for a hint: "a bank", or nil.
  def notable(room, api)
    KINDS.each do |id, k|
      next if %w[shelter guide].include?(id)
      return [id, k[:has]] if kind?(id, room, api)
    end
    nil
  end

  # -- understanding a request -----------------------------------------------------------------------------

  # [Way or nil, what was looked for, a note], or raises what to say.
  def find(c, api, words)
    q = words.to_s.strip.downcase.sub(/\A(?:the|a|an|my|to)\s+/, "")
    raise YamiMUD::ValidationError, "The way to what? Try: #{suggestions}." if q.empty?

    case q
    when "home", "homestead", "settlement" then return home(c, api)
    when "capital", "city", ADLib.civ(ADLib.char_civ(c))&.dig("capital").to_s.downcase then return capital(c, api)
    when "training", "training ground", "training grounds", "practice" then return kind_way(c, api, "ground")
    end
    if (m = q.match(/\A(?:trainer|instructor|teacher|training)s?\s+(?:for\s+|of\s+|in\s+)?(.+)\z/)) then return trainer(c, api, m[1]) end
    if (m = q.match(/\A(?:merchant|shop|seller|vendor)s?\s+(?:for\s+|of\s+|selling\s+)?(.+)\z/)) then return merchant(c, api, m[1]) end
    if q =~ /\Aquests?(?: givers?)?\z/ then return quest_giver(c, api) end
    if (id = kind_named(q)) then return kind_way(c, api, id) end
    if AshenStations::NAMES.include?(q.tr(" ", "_")) then return [nearest(c, api) { |r| station(r) == q.tr(" ", "_") }, "a #{q}", nil] end
    if (pid = ADMastery.find(q)) && q.size > 3 then return trainer(c, api, q) end

    place(c, api, q)
  end

  def suggestions = "homestead, capital, trainer <proficiency>, merchant <goods>, bank, storage, medical, crafting, garage, companions, water, shelter, quests, or a place you have been"

  def home(c, api)
    st = ADSettlement.of(c, api) or raise YamiMUD::ValidationError, "You hold no homestead. 'help homestead' says how to build one."
    y = ADSettlement.yard(st, api) or raise YamiMUD::ValidationError, "Your homestead can't be found: ask staff."
    [to_room(c, api, y), st["name"], nil]
  end

  def capital(c, api)
    civ = ADLib.civ(ADLib.char_civ(c)) or raise YamiMUD::ValidationError, "You have no capital."
    area = civ["area"]
    return [Way.new(from: c.room, to: c.room, steps: [], blocked: []), civ["capital"], "You are in #{civ['capital']}."] if c.room&.area&.key == area

    [nearest(c, api) { |r| r.area&.key == area }, civ["capital"], nil]
  end

  def kind_way(c, api, id)
    w = nearest(c, api) { |r| kind?(id, r, api) }
    # (an open sky is no shelter, but a shelter kit is)
    note = id == "shelter" && c.contents.any? { |i| i.props&.dig("ad_shelter") } ? "You also carry a shelter kit: 'shelter' pitches it where you stand." : nil
    [w, KINDS[id][:has], note]
  end

  def trainer(c, api, word)
    pid = ADMastery.find(word) or raise YamiMUD::ValidationError, "There is no proficiency called #{word}. 'mastery' lists them."
    name = ADTech.prof_name(pid)
    w = nearest(c, api) { |r| taught(r, api).key?(pid) }
    return [w, "a #{name} trainer", nil] if w

    where = Hash(ADLib::PROFS.dig(pid, "trainers")).keys.reject { |x| x == ADLib.char_civ(c) }.filter_map { |x| ADLib.civ(x) }
    more = where.empty? ? "No capital teaches it: 'mastery #{name.downcase}' says how it is learned." : "It is taught in #{where.map { |x| x['capital'] }.join(' and in ')}, to those they trust ('reputation')."
    [nil, "a #{name} trainer", more]
  end

  AMMO = /\Aammo\z|\Aammunition\z|\Arounds?\z|\Abullets?\z/

  def merchant(c, api, word)
    word = ammo_word(c, api) || "ammunition" if word.match?(AMMO)
    got = nil
    w = nearest(c, api) { |r| (got = seller(r, api, word)) && true }
    [w, w ? "#{YamiMUD::ANSI.strip(got[0].name)}, who sells #{YamiMUD::ANSI.strip(got[1].name)}" : "a seller of #{word}", nil]
  end

  # What the weapon in hand fires, as a merchant's word for it.
  def ammo_word(c, api)
    api.combat.wielded_weapons(c).each do |i|
      api.gear.view(i).weapon["profiles"].each_value do |p|
        t = p["ammo"].is_a?(Hash) ? p["ammo"]["type"].to_s : ""
        return t.tr("_", " ") unless t.empty?
      end
    end
    nil
  end

  def quest_giver(c, api)
    q = api.engine.gameplay.quests
    [nearest(c, api) { |r| r.npcs.any? { |n| !q.offered_by(c, n).empty? } }, "someone with work for you", nil]
  end

  # A place by its name (or an NPC met there), among those known.
  def place(c, api, q)
    w = api.engine.world
    rooms = w.rooms.select { |r| known?(c, r, api) }
    names = ->(r) { YamiMUD::ANSI.strip(r.name).downcase.sub(/\A(?:the|a|an)\s+/, "") }
    area = rooms.select { |r| r.area && r.area.name.downcase.sub(/\Athe\s+/, "") == q }
    hit = rooms.select { |r| names.(r) == q }
    hit = area if hit.empty?
    hit = rooms.select { |r| names.(r).start_with?(q) } if hit.empty?
    hit = rooms.select { |r| names.(r).include?(q) } if hit.empty? && q.size > 3
    hit = rooms.select { |r| r.npcs.any? { |n| YamiMUD::ANSI.strip(n.name).downcase.include?(q) } } if hit.empty? && q.size > 3
    raise YamiMUD::ValidationError, "You know no place called '#{q}'. Try: #{suggestions}." if hit.empty?

    set = hit.to_h { |r| [r.id, true] }
    way = nearest(c, api) { |r| set[r.id] }
    # (a room of their own city nobody has shown them stays unnamed)
    raise YamiMUD::ValidationError, "You know no place called '#{q}'. Try: #{suggestions}." if way.nil? && hit.none? { |r| c.explored?(r.id) }

    [way, YamiMUD::ANSI.strip((way ? way.to : hit.find { |r| c.explored?(r.id) }).name), nil]
  end

  # -- telling it ---------------------------------------------------------------------------------------------

  def danger(room) = (room.props&.dig("danger") || 0).to_i
  def pvp?(api, room) = api.combat.pvp_allowed?(room)

  def hazards(way, api)
    out = []
    worst = way.steps.map(&:last).max_by { |r| danger(r) }
    out << "#{worst.name} is dangerous (#{danger(worst)} of 5)" if worst && danger(worst) >= CFG["careful"].to_i
    rooms = way.steps.map(&:last)
    if (r = rooms.find { |x| ADSurvival.hazards(x).any? }) then out << "toxic air in #{r.name}" end
    if (r = rooms.find { |x| ADSurvival.aether_level(x).positive? }) then out << "raw aether in #{r.name}" end
    if (r = rooms.find { |x| pvp?(api, x) }) then out << "other players may attack you from #{r.name} on" end
    out << "#{rooms.count { |x| !ADSurvival.indoors?(api, x) && x.area&.props&.dig('ad_civ').nil? }} rooms of open desert: carry water" if rooms.count { |x| !ADSurvival.indoors?(api, x) && x.area&.props&.dig("ad_civ").nil? } > 4
    out
  end

  # A way round the worst of it, when there is one and it isn't absurd.
  def safer(c, way, api)
    bad = ->(r) { danger(r) >= CFG["careful"].to_i || pvp?(api, r) || ADSurvival.hazards(r).any? }
    return nil unless way.steps[0..-2].any? { |_, r| bad.(r) }

    alt = search(c, api, avoid: bad) { |r| r.equal?(way.to) }
    alt if alt && alt.steps.size <= way.steps.size * 3 + 6
  end

  # "north, east (3 times), up"
  def directions(steps)
    steps.map(&:first).chunk_while { |a, b| a == b }.map { |g| g.size > 1 ? "#{g.first} (#{g.size} times)" : g.first }.join(", ")
  end

  def rooms_word(n) = "#{n} room#{n == 1 ? '' : 's'}"

  def text(c, api, way, what, note, f = api.format(c))
    return f.lines("You know of no way to #{what} from here.", note && f.wrap(note)) unless way
    return f.lines(note || "#{what.sub(/\A./, &:upcase)}: right here, in #{way.to.name}.") if way.steps.empty?

    rows = [["To", "#{what}#{what.downcase.include?(YamiMUD::ANSI.strip(way.to.name).downcase) ? '' : ", in #{way.to.name}"}"],
            ["Distance", rooms_word(way.steps.size)], ["Way", directions(way.steps)]]
    risks = hazards(way, api)
    rows << ["Beware", risks.join("; ")] unless risks.empty?
    rows << ["Barred", way.blocked.map { |r, why| "#{r.name}: #{why}" }.join("; ")] unless way.blocked.empty?
    if (alt = safer(c, way, api))
      rows << ["Safer", "#{directions(alt.steps)} (#{rooms_word(alt.steps.size)})"]
    end
    walk = ADAtlas.travel_words(c, api, way) # (1.2.0) the engine's automatic travel
    f.lines(f.header("The way", what), f.kv(rows), note && f.wrap(note), walk && f.wrap("#{f.command(walk)} walks you there, room by room."))
  end
end

# The crafting stations by name (contrib/ashen_dominion/build_world.rb STATION_NAMES).
module AshenStations
  NAMES = %w[forge fabricator refinery med_station cyber_bench aether_infuser].freeze
end
