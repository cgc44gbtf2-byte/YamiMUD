# frozen_string_literal: true

# (1.0.38) Elemental auras (data/auras.yml). Ice Armour was "a shell of ice
# over the skin" and Static Field "a field that jolts anyone who touches
# you", and neither did anything to anyone. Now whoever is clad in an
# element may catch the foes they trade blows with hand to hand: chilled,
# set burning, jolted and so on. The same for elemental gear, and for
# creatures made of an element.
#
# Nothing is kept on the character: what someone is clad in is read from
# the technique's own modifiers, from what they wear and from what they
# are, so an aura ends exactly when its cause does. What it leaves on a foe
# is an ordinary combat state (or a burn), which 'affects', the score sheet
# and clients show like any other.

module ADAuras
  CFG = ADLib.load("auras").freeze
  CHANCE = CFG.fetch("chance").transform_values(&:to_f).freeze
  ELEMENTS = CFG.fetch("elements").freeze
  EVERY = CFG["every"].to_f
  REST = CFG["rest"].to_f
  GEAR = CFG.fetch("gear").transform_keys { |k| "ad_catalog:#{k}" }.freeze
  CREATURES = CFG.fetch("creatures").transform_keys { |k| "ad_catalog:#{k}" }.freeze
  STATES = ELEMENTS.filter_map { |id, e| e["state"] && [e["state"], id] }.to_h.freeze
  # "technique:<id>" (the source of its modifiers) => [element, chance, name]
  TECHNIQUES = CFG.fetch("techniques").to_h do |id, el|
    a = AD_TECH.fetch(id)
    n = CHANCE["technique"] + (CHANCE["per_stage"] * [a["stage"].to_i, 1].max)
    n += CHANCE["transform"] if a.dig("ad", "transform")
    n *= (ELEMENTS[el]["often"] || 1.0).to_f
    ["technique:#{id}", [el, n.round(3), a["name"]]]
  end.freeze
  # those with no modifier of their own to be seen by: known by when they were used
  UNSEEN = CFG["techniques"].keys.reject { |id| Array(AD_TECH[id]["effects"]).any? { |e| e["modifier"] } }.freeze
  SEEN = ADWeakKeyMap.new # who => [clock, what they are clad in]
  MET = ADWeakKeyMap.new  # foe => { "wearer's id|element" => the clock before which it can't happen again }

  module_function

  # { element => [chance, what it comes from] } for someone, now.
  def of(entity, api)
    now = api.combat.clock_now
    kept = SEEN[entity]
    return kept[1] if kept && now - kept[0] < 0.5 && now >= kept[0]

    out = {}
    add = lambda do |el, n, from|
      was = out[el]
      left = was ? 1.0 - was[0] : 1.0
      out[el] = [[1.0 - (left * (1.0 - n)), CHANCE["most"]].min, was ? was[1] : from]
    end
    api.rpg.block(entity)&.modifiers&.map { |m| m.source.to_s }&.uniq&.each { |s| (t = TECHNIQUES[s]) && add.(*t) }
    UNSEEN.each { |id| add.(*TECHNIQUES["technique:#{id}"]) if ADTech.timed_value(api, entity, "aura:#{id}") }
    if (c = entity.is_a?(YamiMUD::Mobile) && CREATURES[entity.proto_id])
      add.(c[0], c[1], nil)
    end
    api.gear.worn_items(entity).each_key { |i| (g = GEAR[i.proto_id]) && add.(g[0], g[1], YamiMUD::ANSI.strip(i.name)) } if api.gear.enabled? && YamiMUD::Gear.holder?(entity)
    SEEN[entity] = [now, out.freeze]
    out
  end

  def forget(entity) = SEEN[entity] = nil

  # Hand to hand: in the same place, with a blade, a fist or a claw.
  def close?(outcome)
    act = outcome.act
    return false if outcome.projectile || outcome.rooms.to_i.positive?
    return false unless %w[weapon unarmed natural].include?(act.defn["uses"].to_s)

    p = act.profile || {}
    !p["range"] && !p["ammo"] && !p["rooms"]
  end

  # Two have traded a blow: each may be caught by what the other is clad in.
  def met!(outcome, api)
    return unless close?(outcome)

    a = outcome.attacker
    d = outcome.defender
    return unless a && d && a.world && d.world && a.room.equal?(d.room)

    catch!(a, d, api, outcome.act)
    catch!(d, a, api, outcome.act)
  end

  # The fight's own luck: the same fight, told again, goes the same way.
  def roll(act) = act&.rng ? act.rng.rand : rand

  def catch!(wearer, foe, api, act = nil)
    mine = of(wearer, api)
    return if mine.empty? || !can_be_caught?(foe, api)

    theirs = of(foe, api)
    now = api.combat.clock_now
    met = (MET[foe] ||= {})
    met.delete_if { |_, t| t <= now } if met.size > 8
    mine.each do |el, (chance, from)|
      key = "#{wearer.id}|#{el}"
      next if met[key].to_f > now

      met[key] = now + EVERY - 0.05
      e = ELEMENTS[el]
      next if spared?(foe, el, e, theirs)
      next unless roll(act) < chance * weakness(foe, el, api)

      return hold!(wearer, foe, el, from, api, act) && (met[key] = now + e["seconds"].to_f + REST)
    end
  end

  def can_be_caught?(foe, api)
    (foe.is_a?(YamiMUD::Character) || foe.is_a?(YamiMUD::Mobile)) && api.combat.alive?(foe) && !(defined?(ADTraining) && ADTraining.target?(foe))
  end

  # Clad in the same element, or in one that undoes it, or not a thing it can hurt.
  def spared?(foe, el, e, theirs)
    return true if theirs.key?(el) || Array(e["against"]).any? { |x| theirs.key?(x) }

    kind = foe.respond_to?(:props) && foe.props ? foe.props["ad_kind"].to_s : ""
    Array(e["spares"]).include?(kind)
  end

  DAMAGE_TYPE = { "aether" => "energy", "void" => "spiritual", "force" => "blunt", "sand" => "" }.freeze

  # What it takes of that kind of damage, from its nature and its armour.
  def weakness(foe, el, api)
    type = DAMAGE_TYPE.fetch(el, el)
    return 1.0 if type.empty?

    n = ADEncounters.taken(foe, type)
    n *= 1.0 - api.combat.armor_at(foe, nil)[1][type].to_f.clamp(-0.5, 0.9)
    n.clamp(0.0, 1.5)
  end

  def hold!(wearer, foe, el, from, api, act = nil)
    combat = api.combat
    e = ELEMENTS[el]
    if e["dot"]
      id = ADTech.dot_id(e["dot"], 1)
      return false if combat.injuries(foe).any? { |i| i["type"].to_s.start_with?("ad_dot_#{e['dot']}_") }

      combat.apply_injury(foe, combat.defs.injury(id), type: e["dot"], by: wearer)
    else
      return false if combat.states(foe).key?(e["state"])
      return false unless combat.set_state(foe, e["state"], source: "aura:#{el}")

      n = e.dig("techniques", "breaks").to_f
      combat.interrupt(foe, by: wearer, source: "aura") if n.positive? && roll(act) < n
    end
    tell!(wearer, foe, e, from, api)
    true
  end

  # (a moment later: after the blow that caused it has been told)
  def tell!(wearer, foe, e, from, api)
    what = from ? from.sub(/\A(an?|the) /i, "") : "aura"
    word, rest = e["does"].split(": ", 2)
    rest = rest.gsub(/\bthey\b/, "you").gsub(/\btheir\b/, "your").gsub(/\bthem\b/, "you")
    c = "{#{e['color']}}"
    api.engine.scheduler.after(0.05, name: "ad_aura_told", owner: :ad_auras) do
      foe.send_text("#{c}\u25CF You are #{word} by #{wearer.pn_s} #{what}: #{rest} (#{e['seconds']}s).{x}") if foe.world && foe.respond_to?(:send_text)
      wearer.send_text("#{c}\u25CF Your #{what} catches #{foe.pn}: #{word.sub(/\A(set|thrown) /, '')} (#{e['seconds']}s).{x}") if wearer.world && wearer.respond_to?(:send_text)
    end
  end

  # What an effect does to the techniques of whoever is under it: the
  # product of what is on them.
  def on_techniques(entity, key, api)
    states = api.combat.states(entity)
    return 1.0 if states.empty?

    states.each_key.reduce(1.0) { |m, s| (el = STATES[s]) ? m * (ELEMENTS[el].dig("techniques", key) || 1.0).to_f : m }
  end

  def slowed(entity, api)
    states = api.combat.states(entity)
    return 1.0 if states.empty?

    states.each_key.reduce(1.0) { |m, s| (el = STATES[s]) ? m * (ELEMENTS[el]["slow"] || 1.0).to_f : m }
  end

  def percent(n) = "#{(n * 100).round}%"

  # For a technique's help page.
  def note(id)
    el, n, = TECHNIQUES["technique:#{id}"]
    el && "While it lasts, each foe trading blows with you hand to hand has #{n >= 0.795 && n < 0.9 || n.between?(0.175, 0.185) || n.between?(0.105, 0.115) ? 'an' : 'a'} #{percent(n)} chance a round to be #{ELEMENTS[el]['does']}, for #{ELEMENTS[el]['seconds']} seconds ('help auras')."
  end

  # 'help auras'
  def help
    names = [ADLib.load("items"), ADLib.load("encounters")["items"]].flat_map(&:values).grep(Hash).reduce({}, :merge).merge(ADSets::ITEMS)
    rows = ELEMENTS.map do |el, e|
      techs = TECHNIQUES.values.select { |x| x[0] == el }.map { |x| x[2] }
      gear = CFG["gear"].select { |_, g| g[0] == el }.keys.map { |i| names.dig(i, "name").to_s.sub(/\A(an?|the) (pair of )?/, "") }
      lead = "#{e['word'].sub(/\Athe /, '').capitalize}. A foe is #{e['does']}, for #{e['seconds']} seconds."
      from = [techs.empty? ? nil : "Techniques: #{techs.join(', ')}.", gear.empty? ? nil : "Gear: #{gear.join(', ')}."].compact
      [lead, *(from.empty? ? ["Some creatures of the waste have it."] : from)].join(" ")
    end
    <<~TEXT.strip
      Whoever is clad in an element is dangerous to stand next to. Each foe
      trading blows with them hand to hand may be caught by it, once a round,
      whichever of the two strikes. Guns, bows and arts from a distance are
      safe.

      It comes from techniques, for as long as they last, from some rare gear,
      and from what some creatures are made of. A higher technique catches more
      often, and pieces of gear add up, to #{percent(CHANCE['most'])} at most. 'look' at someone shows
      what they are clad in.

      An effect weakens techniques as well as ordinary blows. Once it is over,
      the same aura can't catch you again for #{REST.to_i} seconds. Being clad in the
      same element keeps you safe from it, and cold and fire keep each other
      off. Resistances help.

      #{rows.join("\n\n")}
    TEXT
  end
end

# -- what they leave on a foe --------------------------------------------------------------------------------
ADAuras::ELEMENTS.each do |el, e|
  next unless e["state"]

  combat_state e["state"].to_sym, name: e["name"].downcase, priority: 5, duration: e["seconds"], presentation: { kind: "debuff" },
                                  description: "#{e['does'].sub(/\A[^:]+: /, '').then { |t| t[0].upcase + t[1..] }}. From an aura of #{e['word']} ('help auras').",
                                  mods: e["mods"], ends: e["ends"]
  visible_condition :"ad_#{e['state']}", source: :state, ids: [e["state"]], text: e["marked"], group: :"ad_aura_#{el}", priority: 25
end

# What someone is clad in, seen by whoever looks at them.
appearance_condition(:ad_aura) do |entity, api|
  next unless api && api.combat.enabled?

  ADAuras.of(entity, api).keys.map { |el| ADAuras::ELEMENTS[el]["look"] }.join(" ")
end

# -- when it happens -------------------------------------------------------------------------------------------
%i[attack_connected attack_missed].each do |ev|
  on_combat_event(ev) do |e|
    o = e[:outcome] or next
    api = ADHooks.api(o.attacker) || ADHooks.api or next
    ADAuras.met!(o, api)
  rescue StandardError => err
    YamiMUD::Log.warn("[ashen_dominion] aura: #{err.message}")
  end
end

on(:technique_used) do |e|
  id = e[:technique].to_s
  next unless ADAuras::TECHNIQUES.key?("technique:#{id}") && (api = ADHooks.api(e[:entity]))

  ADAuras.forget(e[:entity])
  next unless ADAuras::UNSEEN.include?(id)

  secs = Array(AD_TECH[id]["effects"]).map { |x| x["duration"].to_f }.push(AD_TECH[id].dig("ad", "duration").to_f).max
  ADTech.timed(e[:entity])["aura:#{id}"] = [ADTech.now(api) + secs, true]
end

on(:item_equipped) do |e|
  who = e[:actor]
  ADAuras.forget(who) if who
  el, = ADAuras::GEAR[e[:item]&.proto_id]
  next unless el && who.is_a?(YamiMUD::Character) && who.session

  x = ADAuras::ELEMENTS[el]
  who.send_text("{dim}#{x['word'].sub(/\Athe /, 'The ').sub(/\A./, &:upcase)} gathers around you: foes who fight you hand to hand may be #{x['does'][/\A[^:]+/]} ('help auras').{x}")
end
on(:item_unequipped) { |e| ADAuras.forget(e[:actor]) if e[:actor] }

# -- what it does to whoever is caught --------------------------------------------------------------------------
combat_formula(:timing) do |out, act, api|
  n = ADAuras.slowed(act.actor, api)
  n == 1.0 ? out : out.merge(exec: out[:exec].to_f * n, recovery: out[:recovery].to_f * n)
end

combat_formula(:cooldown) { |seconds, ctx, api| api.rpg.technique_actions.key?(ctx.defn.id) ? seconds * ADAuras.on_techniques(ctx.actor, "cooldown", api) : seconds }

combat_formula(:accuracy) do |chance, ctx, api|
  act = ctx.respond_to?(:act) ? ctx.act : nil
  act && api.rpg.technique_actions.key?(act.defn.id) ? chance * ADAuras.on_techniques(act.actor, "hit", api) : chance
end

combat_formula(:damage) do |comps, ctx, api|
  act = ctx.respond_to?(:act) ? ctx.act : nil
  next comps unless act && api.rpg.technique_actions.key?(act.defn.id)

  n = ADAuras.on_techniques(act.actor, "dealt", api)
  n == 1.0 ? comps : comps.map { |c| c.merge("raw" => c["raw"].to_f * n) }
end

help_topic :ashen_auras, title: "Auras", category: :ashen_dominion, related: %w[ashen_rounds ashen_combat], aliases: %w[aura elements], summary: "Clad in ice, fire or lightning: what it does to those who come close.",
                   keywords: %w[aura auras element elemental chill chilled cold ice fire burning lightning jolted poison acid void aether force sand], text: ADAuras.help,
                   commands: [["look <who>", "what they are clad in, and what has caught them"], ["help <technique>", "whether it gives an aura, and how often it catches"],
                              ["affects", "what is on you now"]],
                   examples: [["help ice armour", "its chance to chill"], ["look engine", "before you go near it"]]
