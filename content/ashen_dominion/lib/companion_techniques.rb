# frozen_string_literal: true

# (1.0.13) Companion techniques (data/companion_techniques.yml): six of each
# companion's own beside its basic attack or aid.
#
# - Each is a combat action of the companion's (users: npcs) and a companion
#   ability (one slot), learned by level and bond, or granted by its
#   evolution (the ultimate).
# - Numbers come from the companion's own statistics (damage and healing
#   scale with its strength, perception or ability output), its own stamina
#   pays, and its own cooldowns hold. Its owner's statistics never feed them.
# - What combat actions can't express (heals for the owner, shields, target
#   states and burns, scouting) is applied here when the action is done or
#   lands. Each happens once per use; none of them triggers anything else.
# - The tactician below picks a technique for each companion fighting beside
#   its owner, by mode, health, cooldowns and stamina. The engine's combat AI
#   still makes the basic attacks; manual companions only act when ordered.

# (1.0.13) Companion behaviour modes (data/settings.yml companion_modes).
module ADCompanionModes
  module_function

  SET = ADLib.setting(:companion_modes)
  PROFILES = SET.fetch("profiles").freeze
  ALL = PROFILES.keys.freeze
  ALIASES = Hash(SET["aliases"]).freeze
  GRANTED = Array(SET["granted"]).freeze
  ENV = Hash(SET["environment"]).freeze
  LAST = ADWeakKeyMap.new # companion => when it last picked for itself

  %w[aggressive defensive passive support protective utility].each do |m|
    raise YamiMUD::ContentError, "ashen_dominion: companion_modes needs #{m}" unless PROFILES.key?(m)
  end

  def name(mode) = ALIASES[mode.to_s] || mode.to_s

  # Its mode's profile, with the weather's say: in a sandstorm outdoors it
  # guards its owner sooner and a machine's sensors can't serve its tricks;
  # in a heatwave or above the heat threshold it keeps more stamina back and
  # tends its owner sooner.
  def profile(api, comp, owner)
    pr = PROFILES.fetch(name(api.engine.companions.mode(comp)), PROFILES["defensive"]).dup
    w = ADSurvival.weather(owner, api).to_s
    if w == "sandstorm" && (sand = ENV["sandstorm"])
      pr["defend_owner_at"] = pr["defend_owner_at"].to_f + sand["defend_owner_at"].to_f
      pr["blind"] = Array(sand["blind"])
    end
    # (heat, like the sandstorm, is an outdoor exposure: indoors they shelter)
    hot = ADSurvival.outdoors?(owner, api) &&
          (w == "heatwave" || ADSurvival.temperature(owner, api).to_f > ADLib.setting(:survival)["heat_threshold"].to_f)
    if hot && (heat = ENV["heat"])
      pr["reserve"] = pr["reserve"].to_f + heat["reserve"].to_f
      pr["support_at"] = pr["support_at"].to_f + heat["support_at"].to_f
    end
    pr
  rescue StandardError
    PROFILES["defensive"]
  end

  # Who is attacking its owner right now.
  def attackers_of(api, owner)
    api.engine.combat.opponents(owner).select { |o| o.respond_to?(:fighter) && o.fighter&.target.equal?(owner) }
  rescue StandardError
    []
  end

  # Never two picks of its own closer together than min_gap seconds.
  def gap_ok?(api, comp) = api.rpg.now.to_f - LAST[comp].to_f >= SET["min_gap"].to_f
  def picked!(api, comp) = (LAST[comp] = api.rpg.now.to_f)
end

module ADCompTech
  module_function

  DATA = ADLib.load("companion_techniques").freeze
  KINDS = %w[strike defend support utility signature ultimate].freeze
  COOLDOWN = { "strike" => 9, "defend" => 24, "support" => 20, "utility" => 18, "signature" => 16, "ultimate" => 120 }.freeze
  COST = { "strike" => 10, "defend" => 14, "support" => 16, "utility" => 12, "signature" => 20, "ultimate" => 35 }.freeze
  # damage relative to the basic attack's
  POWER = { "strike" => 1.25, "signature" => 1.7, "ultimate" => 2.6 }.freeze
  HEALERS = ["healer", "support and repair", "hauler and medic"].freeze

  def id(cid, kind) = "ad_ct_#{cid}_#{kind}"

  # the companion data (civilization, frontier, rare): id => entry
  ALL = (ADLib::COMPANIONS.values.flat_map(&:to_a) + ADLib.load("companions_frontier").to_a +
         ADLib.load("encounters")["companions"].to_a).to_h.freeze

  # its five learned by level and bond (the ultimate comes with evolving)
  def own(cid) = (KINDS - ["ultimate"]).map { |k| id(cid, k) }

  # Every technique: id => { companion, kind, name, description, opts }
  TECH = DATA["companions"].each_with_object({}) do |(cid, rows), h|
    KINDS.each do |kind|
      name, desc, opts = rows.fetch(kind) { raise YamiMUD::ContentError, "ashen_dominion: companion #{cid} has no #{kind} technique" }
      h[id(cid, kind)] = { "companion" => cid, "kind" => kind, "name" => name, "description" => desc, "opts" => (opts || {}).transform_keys(&:to_s) }
    end
  end

  # (phase 3c) a path form's ultimate, instead of its own (data/companion_paths.yml)
  PATHS = ADLib.load("companion_paths").freeze
  def path_ult(cid) = "ad_ct_#{cid}_path_ultimate"
  PATHS["companions"].each do |cid, c|
    name, desc, opts = c.dig("path", "ultimate")
    TECH[path_ult(cid)] = { "companion" => cid, "kind" => "ultimate", "name" => name, "description" => desc,
                            "opts" => (opts || {}).transform_keys(&:to_s), "path" => c.dig("path", "path") }
  end
  TECH.freeze

  # The ultimate it has or would have: its path's if it took one.
  def ultimate_for(api, comp, cid)
    ab = Array(api.engine.companions.send(:cd, comp)["ab"])
    ab.include?(path_ult(cid)) || api.engine.companions.send(:cd, comp)["t"].to_s.match?(/_evolved_[a-z]+\z/) ? path_ult(cid) : id(cid, "ultimate")
  end

  def attack?(t) = %w[strike signature ultimate].include?(t["kind"]) && Hash(t["opts"])["kind"].to_s != "support"

  # The combat action for a technique, from its companion's basic one.
  def action(t, order)
    c = ALL.fetch(t["companion"])
    cat = c["category"]
    kind = t["kind"]
    hits = t.dig("opts", "hits").to_i.clamp(1, 8)
    base = { category: :special, users: :npcs, cooldown: COOLDOWN[kind], costs: { "stamina" => COST[kind] }, order: order }
    base[:presentation] = { "kind" => "ultimate" } if kind == "ultimate"
    line = t.dig("opts", "line")
    base[:messages] = { "activate" => line } if line
    return base.merge(kind: :utility, prep: kind == "ultimate" ? 1.0 : 0.5) unless attack?(t)

    power = POWER[kind]
    # many small hits each lose armour: a flurry's total grows 10% a hit
    total = power * (1.1**(hits - 1))
    attack = { kind: :attack, prep: kind == "ultimate" ? 1.0 : 0.4, hits: hits > 1 ? hits : nil,
               accuracy: { "perception" => 0.6, "reflexes" => 0.4 }, flat_accuracy: kind == "ultimate" ? 0.25 : nil }.compact
    if cat == "beast"
      base.merge(attack).merge(uses: :natural, profile: "bite", mult: (1.4 * total / hits).round(2))
    else
      lo, hi = [4, 8].map { |x| (x * total / hits).round(1) }
      type = cat == "familiar" ? "psychic" : "piercing"
      base.merge(attack).merge(uses: :none, damage: [{ "type" => type, "base" => [lo, hi],
                                                       "stat" => { cat == "familiar" ? "ability_output" : "perception" => 0.5 } }])
    end
  end

  def learn_for(kind)
    l = DATA.dig("learn", kind) or return nil
    { level: l["level"], bond: l["bond"], auto: true }.compact
  end

  # Every companion has its six, and nothing else is listed.
  missing = ALL.keys - DATA["companions"].keys
  extra = DATA["companions"].keys - ALL.keys
  raise YamiMUD::ContentError, "ashen_dominion: companion techniques missing for #{missing.join(', ')}" unless missing.empty?
  raise YamiMUD::ContentError, "ashen_dominion: companion techniques for unknown #{extra.join(', ')}" unless extra.empty?

  # (1.0.13) a healer's basic aid (its first ability; it heals by lib/balance.rb
  # since 1.0.12, but the combat AI never chose it: the tactician does)
  MENDS = ALL.select { |_, c| HEALERS.include?(c["role"]) }.to_h { |cid, c| [c["abilities"].first.to_s, cid] }.freeze

  # -- effects -------------------------------------------------------------------------------------------
  DUR = 15
  def name_of(e) = (e.respond_to?(:pn) ? e.pn : e.name).to_s.sub(/\A./, &:upcase)

  # A timed boost, never saved, one per source (using it again refreshes it).
  def boost!(api, who, stats, source, dur = DUR)
    return if stats.nil? || stats.empty?

    api.rpg.remove_modifiers(who, source: source)
    stats.each do |stat, v|
      api.rpg.apply_modifier(who, target: "stat", stat: stat.to_s, op: "add", value: v, source: source, category: "companion",
                                  persistence: "transient", duration: dur)
    end
  rescue YamiMUD::ValidationError => e
    YamiMUD::Log.warn("[ashen_dominion] companion technique boost: #{e.message}")
  end

  def party_here(api, owner)
    party = api.engine.parties.party_of(owner)
    list = party ? api.engine.parties.present_chars(party) : [owner]
    list.select { |p| p.room && owner.room && p.room.equal?(owner.room) }
  rescue StandardError
    [owner]
  end

  # Healing by the companion's own aether or skill (never its owner's).
  def heal_amount(api, comp, base)
    stat = { "familiar" => :ability_output, "construct" => :intelligence, "beast" => :durability }[api.engine.companions.template_of(comp)&.[]("category").to_s] || :ability_output
    (base + (api.rpg.value(comp, stat).to_f * 0.5)).round
  end

  def heal!(api, comp, who, amount)
    max = api.rpg.resource_max(who, :health).to_f
    before = api.rpg.resource_value(who, :health).to_f
    api.rpg.restore(who, :health, amount)
    got = (api.rpg.resource_value(who, :health).to_f - before).round
    who.send_text("{green}\u271A #{name_of(comp)} restores #{got} health to you.{x}") if got.positive? && who.respond_to?(:send_text)
    got.positive? && max.positive?
  end

  def state!(api, tgt, state, secs)
    api.engine.combat.set_state(tgt, state, duration: secs, source: "ad_comptech")
  rescue StandardError
    nil
  end

  # What a technique does besides its action, once per use.
  def apply!(api, comp, t, tgt)
    owner = api.engine.companions.owner_of(comp) or return
    o = t["opts"]
    src = "ad_comptech:#{comp.id}:#{t['kind']}"
    case t["kind"]
    when "defend"
      state!(api, comp, "guarding", 10)
      boost!(api, comp, [["durability", 4]], src)
      boost!(api, owner, [["durability", 2 + ADCompProf.shield(api, comp, t)]], src)
      owner.send_text("{cyan}#{name_of(comp)} shields you.{x}") if owner.respond_to?(:send_text)
    when "support"
      c = ALL[t["companion"]]
      if HEALERS.include?(c["role"]) || c["category"] == "familiar"
        heal!(api, comp, owner, (heal_amount(api, comp, 8) * ADCompProf.heal_mult(api, comp, t)).round)
      else
        api.rpg.restore(owner, :stamina, 12)
        boost!(api, owner, [["reflexes", 1]], src)
        owner.send_text("{cyan}#{name_of(comp)} steadies you: you catch your breath.{x}") if owner.respond_to?(:send_text)
      end
    when "utility"
      cat = ALL[t["companion"]]["category"]
      hold = ADCompProf.control(api, comp, t)
      if cat == "construct"
        ADCompanionPassives.reveal!(api, comp, owner)
        boost!(api, tgt, [["perception", -3]], src, 10 + hold) if tgt
      elsif tgt
        cat == "beast" ? state!(api, tgt, "staggered", 2 + hold) : boost!(api, tgt, [["reflexes", -3]], src, 10 + hold)
      end
    end
    # a signature's or an ultimate's own
    return unless %w[signature ultimate].include?(t["kind"])

    boost!(api, comp, o["self"], "#{src}:self") if o["self"]
    boost!(api, owner, o["owner"], "#{src}:owner") if o["owner"]
    if o["heal"]
      amt = (heal_amount(api, comp, o["heal"].to_i) * ADCompProf.heal_mult(api, comp, t)).round
      (o["party"] ? party_here(api, owner) : [owner]).each { |p| heal!(api, comp, p, amt) }
    end
    party_here(api, owner).each { |p| state!(api, p, "guarding", 10) } if o["guard"]
  end

  # On a hit: a signature's or an ultimate's state or burn on its target.
  def on_hit!(api, comp, t, tgt)
    o = t["opts"]
    secs = (o["state"].to_s == "stunned" ? 2 : 3) + ADCompProf.control(api, comp, t)
    state!(api, tgt, o["state"].to_s, secs) if o["state"]
    return unless o["dot"]

    id = ADTech.dot_id(o["dot"].to_s, t["kind"] == "ultimate" ? 5 : 3)
    combat = api.engine.combat
    return if combat.injuries(tgt).any? { |i| i["type"].to_s == id }

    inj = combat.defs.injury(id) or return
    combat.apply_injury(tgt, inj, type: o["dot"].to_s, by: comp)
    owner = api.engine.companions.owner_of(comp)
    secs = inj.dig("bleed", "seconds").to_i
    line = "{yellow}\u25CF #{name_of(comp)} gives #{inj['name'] || inj.name} (#{secs}s) to #{name_of(tgt)}.{x}"
    api.engine.scheduler.after(0.05, name: "ad_ct_dot_told", owner: :ad_comptech) { owner.send_text(line) if owner&.world }
  end

  # -- the tactician -------------------------------------------------------------------------------------
  # A companion fighting beside its owner picks at most one technique at a
  # time, by its mode's profile (data/settings.yml companion_modes): aid
  # first when its owner or it is in trouble, then an attack ultimate
  # against an elite or a boss, then its signature, a trick, a strike.
  # It weighs its own and its owner's health, its stamina (keeping a reserve
  # for guarding and tending), cooldowns, how many are on its owner, its
  # target's rank and the weather. A manual companion only does what it is
  # told; a passive one never attacks but still tends its owner.
  QUIET = %w[manual].freeze
  def hp(api, e) = api.rpg.resource_value(e, :health).to_f / [api.rpg.resource_max(e, :health).to_f, 1].max

  def known_tech(api, comp)
    ab = Array(api.engine.companions.send(:cd, comp)["ab"])
    list = ab.select { |a| TECH.key?(a) }.map { |a| TECH[a].merge("id" => a) }
    mend = ab.find { |a| MENDS.key?(a) }
    list << { "kind" => "mend", "id" => mend, "opts" => {} } if mend
    list
  end

  def cost_of(api, t) = Hash(api.engine.combat.action_def(t["id"])&.[]("costs"))["stamina"].to_f

  # off cooldown, not mid-action, and it has the stamina
  def ready?(api, comp, t)
    combat = api.engine.combat
    d = combat.action_def(t["id"]) or return false
    # mid-action (its cooldown only starts when it finishes), or with one queued
    if comp.respond_to?(:fighter) && (now = comp.fighter&.current)
      # (1.0.35) in rounds it is always about something: it may choose what
      # follows an ordinary attack, one thing at a time
      return false unless combat.rounds?(comp.fighter.engagement) && basic?(now) && comp.fighter.queue.empty?
    end
    return false if combat.cooldown_left(comp, d).positive?
    return false if ADSync::RESERVED[comp]&.first.to_f > api.rpg.now.to_f # (its owner's synchronized move first)

    need = Hash(d["costs"])["stamina"].to_f
    need <= 0 || api.rpg.resource_value(comp, :stamina).to_f >= need
  end

  def basic?(act) = !TECH.key?(act.defn.id.to_s) && !MENDS.key?(act.defn.id.to_s) && !act.defn.id.to_s.match?(ADSync::PART_RE)

  AIDS = %w[mend support defend].freeze

  def choose(api, comp, owner, tgt)
    mode = api.engine.companions.mode(comp).to_s
    return nil if QUIET.include?(mode)

    pr = ADCompanionModes.profile(api, comp, owner)
    by = known_tech(api, comp).select { |t| ready?(api, comp, t) }.to_h { |t| [t["kind"], t] }
    return nil if by.empty?

    stamina = api.rpg.resource_value(comp, :stamina).to_f
    # attacks never dig into the reserve kept for guarding and tending
    spare = ->(t) { AIDS.include?(t["kind"]) || (t["kind"] == "ultimate" && !attack?(t)) || stamina - cost_of(api, t) >= pr["reserve"].to_f }
    by.select! { |_, t| spare.(t) }
    return nil if by.empty?

    rank = tgt ? AD_RANK_OF.(tgt).to_s : ""
    big = %w[elite boss world_boss].include?(rank)
    pressed = ADCompanionModes.attackers_of(api, owner).size >= 2
    ult = by["ultimate"]
    aid_ult = ult && !attack?(ult)
    return ult if aid_ult && hp(api, owner) < 0.5
    return by["mend"] if by["mend"] && hp(api, owner) < pr["mend_at"].to_f
    return by["support"] if by["support"] && hp(api, owner) < pr["support_at"].to_f
    return by["defend"] if by["defend"] && (hp(api, comp) < pr["defend_self_at"].to_f || hp(api, owner) < pr["defend_owner_at"].to_f)
    return nil if tgt.nil?

    attack = case pr["attack"].to_s
             when "always" then true
             when "needed" then big || pressed || hp(api, owner) < 0.6
             else false
             end
    trick = case pr["trick"].to_s
            when "any" then true
            when "big" then big
            when "threat" then big || pressed
            else false
            end
    trick &&= !Array(pr["blind"]).include?(ALL.dig(ADCompanionPassives.base_id(api.engine.companions.send(:cd, comp)["t"]), "category"))
    return by["utility"] if trick && by["utility"] && pr["trick"].to_s == "any"
    return nil unless attack || trick

    return ult if attack && ult && !aid_ult && big
    return by["signature"] if attack && by["signature"]
    return by["utility"] if trick && by["utility"]
    return by["strike"] if attack && by["strike"]

    nil
  end

  RANK_ORDER = %w[world_boss boss elite].freeze

  # Whom it fights, by its mode: whatever its owner is fighting; whoever is
  # attacking its owner (protective); or the most hurt foe (aggressive).
  def target_of(api, comp, owner)
    combat = api.engine.combat
    ok = ->(o) { o && o.world && combat.alive?(o) && comp.room && o.room.equal?(comp.room) && !o.equal?(owner) && !o.equal?(comp) }
    pr = ADCompanionModes.profile(api, comp, owner)
    case pr["target"].to_s
    when "attacker"
      on = ADCompanionModes.attackers_of(api, owner).select { |o| ok.(o) }
      return on.min_by { |o| RANK_ORDER.index(AD_RANK_OF.(o).to_s) || RANK_ORDER.size } unless on.empty?
    when "weakest"
      foes = (combat.opponents(comp) + combat.opponents(owner)).uniq.select { |o| ok.(o) }
      return foes.min_by { |o| hp(api, o) } if foes.size > 1
    end
    [owner, comp].each do |who|
      t = who.respond_to?(:fighter) && who.fighter&.target
      return t if ok.(t)
    end
    list = (combat.opponents(comp) + combat.opponents(owner)).uniq.select { |o| ok.(o) }
    list.min_by { |o| RANK_ORDER.index(AD_RANK_OF.(o).to_s) || RANK_ORDER.size }
  rescue StandardError
    nil
  end

  def think!(api, owner)
    combat = api.engine.combat
    api.engine.companions.active_companions(owner).each do |comp|
      next unless comp.world && comp.room && owner.room && comp.room.equal?(owner.room) && combat.alive?(comp)
      next unless combat.engagement_of(comp) || combat.engagement_of(owner)

      next unless ADCompanionModes.gap_ok?(api, comp)

      tgt = target_of(api, comp, owner)
      t = choose(api, comp, owner, tgt) or next
      ADCompanionModes.picked!(api, comp)
      begin
        if t["kind"] != "mend" && attack?(t)
          # (it joins its owner's fight first: an attack needs a fight to land in)
          api.engine.companions.engage(comp, tgt) unless combat.opponents(comp).include?(tgt)
          combat.act(comp, t["id"], target: tgt)
        else
          combat.act(comp, t["id"])
        end
      rescue YamiMUD::ValidationError
        nil # (on cooldown, short of stamina, or busy: next time)
      end
    end
  end
end

# -- definitions ------------------------------------------------------------------------------------------
ADCompTech::TECH.each_with_index do |(tid, t), i|
  combat_action tid.to_sym, name: t["name"], description: t["description"], **ADCompTech.action(t, 1400 + i)
  companion_ability tid.to_sym, **{ name: t["name"], kind: :active, description: t["description"], action: tid.to_sym,
                                    learn: ADCompTech.learn_for(t["kind"]) }.compact
end

# -- when -------------------------------------------------------------------------------------------------
every(1, name: "ashen dominion companion tactics") do |api|
  api.engine.world.players.each do |owner|
    ADCompTech.think!(api, owner) unless api.engine.companions.active_companions(owner).empty?
  rescue StandardError => e
    YamiMUD::Log.warn("[ashen_dominion] companion tactics: #{e.message}")
  end
end

on(:combat_action_performed) do |e|
  act = e[:act] or next
  comp = e[:actor]
  next if ADCompTech::MENDS.key?(act.defn.id.to_s) # (its heal is lib/balance.rb's, since 1.0.12)
  t = ADCompTech::TECH[act.defn.id.to_s] or next
  api = ADHooks.api(comp) or next
  tgt = ADCompTech.target_of(api, comp, api.engine.companions.owner_of(comp) || comp)
  ADCompTech.apply!(api, comp, t, tgt)
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] companion technique: #{err.message}")
end

on_combat_event(:damage_applied) do |e|
  act = e[:act] or next
  t = ADCompTech::TECH[act.defn.id.to_s] or next
  next unless %w[signature ultimate].include?(t["kind"]) && e[:amount].to_f.positive?

  tgt = e[:target]
  api = ADHooks.api(tgt) or next
  next unless api.engine.combat.alive?(tgt)

  ADCompTech.on_hit!(api, act.actor, t, tgt)
  ADCompTech.apply!(api, act.actor, t, nil) # (its boosts and heals, once: an attack is not "performed")
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] companion technique hit: #{err.message}")
end

# -- the sheet, and orders --------------------------------------------------------------------------------
module ADCompTechSheet
  module_function

  LABEL = { "strike" => "strike", "defend" => "defence", "support" => "support", "utility" => "trick",
            "signature" => "signature", "ultimate" => "ULTIMATE", "mend" => "aid" }.freeze

  def when_words(kind)
    return "when it evolves (its path's, if it takes one)" if kind == "ultimate"

    l = ADCompTech::DATA.dig("learn", kind) || {}
    ["level #{l['level']}", l["bond"] && "bond #{l['bond']}"].compact.join(", ")
  end

  def row(api, comp, t, known)
    combat = api.engine.combat
    d = combat.action_def(t["id"])
    left = d ? combat.cooldown_left(comp, d).ceil : 0
    cost = Hash(d && d["costs"])["stamina"].to_i
    status = if !known then "{dim}#{when_words(t['kind'])}{x}"
             elsif left.positive? then "{yellow}ready in #{left}s{x}"
             else "{green}ready{x}"
             end
    tag = LABEL[t["kind"]]
    "  #{t['name'].ljust(24)} {dim}#{tag.ljust(9)}{x} #{cost.positive? ? "#{cost} stamina".ljust(11) : ' ' * 11} #{status}\n" \
      "      {dim}#{t['description']}{x}"
  end

  def sheet(api, me, word)
    cs = api.engine.companions
    list = word ? [cs.find_companion(me, word)].compact : cs.companions_of(me)
    return(word ? "You have no companion called that." : "You have no companions.") if list.empty?

    list.map do |comp|
      cid = ADCompanionPassives.base_id(cs.send(:cd, comp)["t"])
      ab = Array(cs.send(:cd, comp)["ab"])
      rows = ADCompTech::KINDS.filter_map do |k|
        tid = k == "ultimate" ? ADCompTech.ultimate_for(api, comp, cid) : ADCompTech.id(cid, k)
        t = ADCompTech::TECH[tid] or next
        row(api, comp, t.merge("id" => tid), ab.include?(tid))
      end
      rows += ADCompProf.rows(api, comp) if defined?(ADCompProf)
      mode = cs.mode(comp)
      head = "{bold}#{comp.name}'s techniques{x} {dim}(mode: #{mode}; its own stamina #{api.rpg.resource_value(comp, :stamina).round}" \
             "/#{api.rpg.resource_max(comp, :stamina).round}){x}"
      note = mode == "manual" ? "It waits for your orders: {bold}tactics #{comp.name.downcase} <technique>{x}." : "In a fight it chooses for itself, by its mode; you can still order one."
      [head, *rows, "  {dim}#{note}{x}"].join("\n")
    end.join("\n\n")
  end

  # tactics <companion> <technique> [at <target>]
  def order!(ctx, rest)
    api = ctx.api
    me = ctx.actor
    cs = api.engine.companions
    words = rest.split(/\s+/)
    comp = cs.find_companion(me, words.first) or ctx.fail!("You have no companion called that.")
    what, at = words[1..].join(" ").split(/\s+at\s+/i, 2)
    ctx.fail!("Usage: tactics <companion> <technique> [at <target>]") if what.to_s.strip.empty?
    known = ADCompTech.known_tech(api, comp)
    t = known.find { |x| (ADCompTech::TECH[x["id"]] || {})["name"].to_s.downcase.start_with?(what.strip.downcase) } ||
        known.find { |x| x["kind"] == "mend" && api.engine.combat.action_def(x["id"])&.name.to_s.downcase.start_with?(what.strip.downcase) }
    ctx.fail!("#{comp.name} doesn't know that.") unless t
    ctx.fail!("#{comp.name} isn't here.") unless comp.room.equal?(me.room)
    cs.obeys!(me, comp)
    combat = api.engine.combat
    if t["kind"] != "mend" && ADCompTech.attack?(t)
      tgt = at ? ctx.find_target(at) : ADCompTech.target_of(api, comp, me)
      ctx.fail!("At whom?") unless tgt
      cs.attack!(me, comp, tgt, ability: t["id"])
    else
      combat.act(comp, t["id"], by: me)
    end
    ctx.reply("You signal #{comp.name}.")
  end
end

command "tactics", category: "ashen dominion", usage: "tactics [companion] | tactics <companion> <technique> [at <target>]",
                   help: "Your companions' techniques: what each does, its stamina, and whether it is ready; or order one now." do |ctx|
  rest = ctx.args.to_s.strip
  words = rest.split(/\s+/)
  if words.size < 2
    ctx.reply(ADCompTechSheet.sheet(ctx.api, ctx.actor, rest.empty? ? nil : rest))
  else
    ADCompTechSheet.order!(ctx, rest)
  end
end

# (1.0.13) players see a companion technique's boost or hindrance by its
# name and companion ("+2 from Plated Charge (your bulwark hound)")
modifier_source_label(:ad_comptech) do |source, _mod_id, _entity, api|
  _, cid, kind = source.to_s.split(":")
  comp = cid && api.engine.world.find(cid)
  base = comp && ADCompanionPassives.base_id(api.engine.companions.send(:cd, comp)["t"])
  t = base && ADCompTech::TECH[ADCompTech.id(base, kind.to_s)]
  if t then "#{t['name']} (#{ADSync.cname(comp)})"
  elsif comp then "a technique of #{ADSync.cname(comp)}"
  else "a companion's technique"
  end
rescue StandardError
  "a companion's technique"
end
