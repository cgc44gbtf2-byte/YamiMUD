# frozen_string_literal: true

# (1.0.13) The classless progression framework's runtime
# (data/techniques.yml, data/progression.yml; numbers: lib/technique_gen.rb).
#
#   - what the engine's technique effects cannot say: damage over time (an
#     injury of its type), healing over time, revealing the hidden,
#     summoning an ally, transformations (one at a time), survival
#     protection, field repairs, tending a companion, better prices;
#   - the ways techniques are learned besides trainers and milestones:
#     codices from elites and bosses, ancient data cores, research;
#   - 'mastery': a proficiency's twelve techniques by stage, what each
#     needs, and how it is learned.
#
# Every limit is here so nothing can be spammed or chained: one
# transformation at a time; damage over time refreshes, never stacks, per
# source and type; summoned allies are few and leave; a technique's own
# effects never trigger techniques.

AD_TECH = ADLib::PROFS.each_with_object({}) do |(pid, p), h|
  Array(p["abilities"]).each { |a| h[a["id"]] = a.merge("prof" => pid) }
end.merge(ADLib::COMBINED).merge(ADLib::SYNC).freeze # (combined and synchronized techniques: "prof" is their base)

module ADTech
  module_function

  T = ADLib.setting(:techniques) || {}
  STAGES = ADTechGen::STAGES
  # The game clock (the rpg library's: wall time, or a test's).
  def now(api) = api.rpg.now.to_f

  # Damage over time: per type, [name, tick text, short, others see, on application].
  DOT = {
    "slashing" => ["Bleeding cut", "You bleed.", "bleed", "%s bleeds.", "Blood runs from the cut."],
    "piercing" => ["Bleeding wound", "You bleed.", "bleed", "%s bleeds.", "The wound will not close."],
    "blunt" => ["Deep bruising", "Something inside you aches.", "ache", "%s winces.", "Something inside you tore."],
    "fire" => ["Burning", "You burn.", "burn", "%s burns.", "Flames cling to you."],
    "explosive" => ["Burning debris", "You burn.", "burn", "%s burns.", "Burning debris clings to you."],
    "cold" => ["Frostbite", "The cold bites deeper.", "frost", "%s shivers.", "Frost creeps across your skin."],
    "lightning" => ["Shock", "Current jolts through you.", "shock", "%s twitches.", "Current crawls over you."],
    "energy" => ["Searing aether", "Aether sears you.", "sear", "%s smoulders.", "Aether clings to you, burning."],
    "poison" => ["Poison", "Poison burns in your veins.", "poison", "%s retches.", "Poison seeps into you."],
    "acid" => ["Acid burn", "The acid eats deeper.", "acid", "%s hisses in pain.", "Acid spatters you."],
    "psychic" => ["Anguish", "Your mind aches.", "anguish", "%s clutches at their head.", "A pain settles behind your eyes."]
  }.freeze
  RATE = [3, 4, 5, 6, 7, 9].freeze

  def dot_id(type, stage) = "ad_dot_#{type}_#{stage}"

  def api_of(e) = ADHooks.api(e)

  # -- learning -----------------------------------------------------------------------------------------
  # Techniques of a proficiency (in stage order) and their state for a
  # character: [technique, ability, :learned | :available | :locked, why].
  def rows(api, c, pid)
    Array(ADLib::PROFS.dig(pid, "abilities")).sort_by { |a| [STAGES.index(a["rank"].to_s) || 0, a["starter"] ? 0 : 1] }.map do |a|
      status, why = begin
        api.rpg.technique_status(c, a["id"])
      rescue YamiMUD::ValidationError
        [:locked, ["not defined"]]
      end
      [a, status.to_sym, Array(why)]
    end
  end

  # The techniques a codex, a data core or research may teach a character:
  # script-taught ones of the right kind, open to them, not yet known.
  def teachable(api, c, learn, stages)
    AD_TECH.values.select do |a|
      # a combined technique's stage is its highest proficiency's: any codex
      # of its route may hold it
      Array(a["learn"]).map(&:to_s).include?(learn) && (a["combined"] || stages.include?(a["stage"].to_i)) &&
        !api.rpg.technique_known?(c, a["id"]) && api.rpg.technique_status(c, a["id"]).first.to_s == "available"
    end
  end

  # Deterministic choice: the earliest stage first, then the proficiency the
  # character is best at, then the name (no randomness to farm).
  def pick(api, c, list)
    list.min_by { |a| [a["stage"].to_i, -api.rpg.skill_value(c, ADLib.skill_of(a["prof"])).to_f, a["name"]] }
  end

  # Uses up n of a (possibly stacked) item: the whole item, or n from its stack.
  def use_up!(api, item, n)
    q = YamiMUD::Gear::ItemData.qty(item)
    return api.engine.world.destroy(item) if n >= q

    YamiMUD::Gear::ItemData.change(item) { |g| g["n"] = q - n }
  end

  def teach!(api, c, a, via)
    api.rpg.learn_technique(c, a["id"], via: "script", force: false)
    ADLib.update_state(c) { |st| st["techniques_via"] = Hash(st["techniques_via"]).merge(a["id"] => via) }
    true
  end

  # -- the quest route: a story quest's completion teaches a combined
  # technique, now or as soon as the character is ready for it
  def quest_key(key) = key.to_s.split(":").last

  def quest_teach!(api, c)
    done = Array(ADLib.state(c)["tech_quests"])
    return if done.empty?

    ADLib::COMBINED.each_value do |a|
      next unless a["quest"] && done.include?(a["quest"]) && !api.rpg.technique_known?(c, a["id"])
      next unless api.rpg.technique_status(c, a["id"]).first.to_s == "available"

      teach!(api, c, a, "quest")
    end
  end

  def prof_name(pid) = ADChargen.prof_name(pid) rescue pid.to_s.tr("_", " ") # rubocop:disable Style/RescueModifier

  def learn_words(a) = ADTechGen.learn_words(a)

  ARCHE_WORDS = {
    "hit" => "strike", "flurry" => "flurry", "heavy" => "heavy blow", "dot" => "damage over time", "area" => "area",
    "reach" => "into other rooms", "counter" => "counter", "stance" => "stance", "cc" => "control", "move" => "movement",
    "heal" => "healing", "group_heal" => "group healing", "regen" => "healing over time", "restore" => "restoration",
    "buff" => "enhancement", "group_buff" => "group enhancement", "debuff" => "weakening", "conceal" => "concealment",
    "detect" => "detection", "summon" => "summoning", "transform" => "transformation", "craft" => "crafting",
    "extract" => "extraction", "environ" => "environment", "vehicle" => "vehicles", "companion" => "companions",
    "trade" => "trade"
  }.freeze

  # -- effects --------------------------------------------------------------------------------------------
  # Timed effects this file keeps (protection, discounts): entity =>
  # {key => [until, value]}, in memory (minutes long; a restart ends them).
  TIMED = ADWeakKeyMap.new # (values kept while the entity lives: a WeakMap drops them)
  def timed(e) = (TIMED[e] ||= {})

  def timed_value(api, e, key)
    v = timed(e)[key] or return nil
    v[0] > now(api) ? v[1] : (timed(e).delete(key) && nil)
  end

  # Survival protection from techniques (lib/survival.rb adds it to gear's).
  def protection(api, e)
    (timed_value(api, e, "protect") || {}).transform_keys(&:to_s)
  end

  def discount(api, e) = timed_value(api, e, "discount").to_f
  def sale(api, e) = timed_value(api, e, "sale").to_f # (1.0.42)

  # (1.0.42) Puts an end to bleeding or poison ("bleed", "poison": what a
  # tick is called, DOT above). An injury that is nothing else is gone; a
  # wound stops bleeding and is still a wound.
  def cure!(api, by, who, kinds)
    combat = api.engine.combat
    done = combat.injuries(who).to_a.filter_map do |i|
      kind = i["bleed"] && (i["bleed"]["short"] || "bleed").to_s
      next unless kinds.include?(kind)

      i["type"].to_s.start_with?("ad_dot_") ? combat.treat(who, i["id"], by: by) : combat.staunch(who, i["id"])
      kind
    end.uniq
    return if done.empty?

    said = done.map { |k| k == "poison" ? ["The poison is out of your blood.", "draw the poison"] : ["Your bleeding stops.", "stop the bleeding"] }
    who.send_text("{bgreen}#{said.map(&:first).join(' ')}{x}") if who.respond_to?(:send_text)
    by.send_text("{green}You #{said.map(&:last).join(' and ')}: #{who.pn}.{x}") unless by.equal?(who)
  end

  def allies(api, actor)
    room = actor.respond_to?(:room) ? actor.room : nil
    return [actor] unless room

    parties = api.engine.parties
    room.characters.select { |c| c.equal?(actor) || (parties.respond_to?(:allies?) && parties.allies?(actor, c)) }
  end

  def regen!(api, who, spec)
    amount = spec["amount"].to_f
    ticks = spec["ticks"].to_i.clamp(1, 10)
    interval = spec["interval"].to_f.clamp(1, 10)
    st = (timed(who)["regen"] ||= [])
    st.reject! { |t| t < now(api) }
    return if st.size >= (T["regen_tick_cap"] || 3).to_i

    st << (now(api) + (ticks * interval))
    ticks.times do |i|
      api.engine.scheduler.after(interval * (i + 1), name: "ad_regen", owner: :ad_techniques) do
        next unless who.world && api.engine.combat.alive?(who)

        api.rpg.restore(who, :health, amount)
      rescue StandardError
        nil
      end
    end
  end

  def reveal!(api, actor)
    room = actor.room or return 0
    combat = api.engine.combat
    n = 0
    room.characters.chain(room.npcs).each do |o|
      next if o.equal?(actor) || allies(api, actor).include?(o)
      next unless combat.states(o).key?("hidden")

      combat.clear_state(o, "hidden")
      o.send_text("{yellow}#{actor.pn} spots you.{x}") if o.respond_to?(:send_text)
      n += 1
    end
    actor.send_text(n.positive? ? "{yellow}You uncover #{n == 1 ? 'someone hiding' : "#{n} who were hiding"}.{x}" : "{dim}Nothing hides here that you can find.{x}")
    n
  end

  # -- summoned allies ----------------------------------------------------------------------------------
  SUMMONS = ADWeakKeyMap.new
  def summons(owner) = (SUMMONS[owner] ||= []).select! { |n| n.world } || SUMMONS[owner]

  def summon!(api, owner, spec)
    room = owner.room or return
    proto = "ad_catalog:summon_#{spec['kind']}"
    return owner.send_text("{dim}Nothing answers.{x}") unless api.engine.world.prototype(proto)

    list = (SUMMONS[owner] ||= []).select(&:world)
    limit = (T["summon_limit"] || 1).to_i
    dismiss!(api, list.shift) while list.size >= limit
    npc = api.engine.world.spawn(proto, into: room, spawned_by: "ad_summon:#{owner.id}")
    npc["ad_summoner"] = owner.id
    list << npc
    SUMMONS[owner] = list
    room.broadcast("#{npc.name.capitalize} answers #{owner.pn}'s call.", except: owner)
    owner.send_text("{bgreen}#{npc.name.capitalize} answers your call.{x}")
    foe = api.engine.combat.opponents(owner).find { |o| o.respond_to?(:room) && o.room.equal?(room) }
    api.engine.combat.engage(npc, foe) if foe
    api.engine.scheduler.after(spec["duration"].to_f.clamp(10, 600), name: "ad_summon", owner: :ad_techniques) { dismiss!(api, npc) }
  end

  def dismiss!(api, npc)
    return unless npc&.world

    npc.room&.broadcast("#{npc.name.capitalize} fades away.")
    api.engine.combat.leave(npc) rescue nil # rubocop:disable Style/RescueModifier
    api.engine.world.destroy(npc)
  rescue StandardError => e
    YamiMUD::Log.warn("[ashen_dominion] dismissing a summon: #{e.message}")
  end
end

# -- injuries for damage over time ------------------------------------------------------------------------
# Never applied by an ordinary blow (no types, an unreachable threshold):
# only a damage-over-time technique applies one, when it lands.
ADTech::DOT.each do |type, (name, tick, short, proxy, msg)|
  ADTech::RATE.each_with_index do |rate, i|
    injury_type ADTech.dot_id(type, i + 1).to_sym, name: name, severity: :minor, types: %w[], threshold: 1000, heal: 9,
                                                   message: msg,
                                                   bleed: { rate: rate, interval: 2, seconds: 8, text: tick, short: short, proxy: proxy }
  end
end

# (1.0.13) How summoned allies fight and are hit: a machine fires or cuts
# and is struck on its frame or sensors, never "claws" or has a "neck".
# (Configuring the natural weapon class replaces its profiles, so the
# bundled claw and bite are repeated exactly as the equipment pack has them.)
configure_weapon_class :natural do
  profile :claw, damage: [2, 6], types: %w[slashing], interval: 1.5, reach: 0.5
  profile :bite, damage: [3, 7], types: %w[piercing], interval: 2.0, reach: 0.3
  profile :ad_gunfire, noun: "burst", damage: [3, 7], types: %w[piercing], interval: 1.6, reach: 0.5
  profile :ad_cutter, noun: "cutting wheel", damage: [2, 6], types: %w[slashing], interval: 1.4, reach: 0.5
  profile :ad_light_blade, noun: "blade of light", damage: [2, 6], types: %w[slashing], interval: 1.5, reach: 0.5
end
{ ad_gunfire: "Gunfire", ad_cutter: "Cutting wheel", ad_light_blade: "Blade of light" }.each_with_index do |(id, name), i|
  combat_action id, name: name, category: :natural_attack, kind: :attack, uses: :natural, profile: id.to_s, order: 8 + i
end
hit_anatomy :ad_machine, name: "Machine" do
  part :frame, weight: 5, covers: %w[chest]
  part :sensors, weight: 1, vital: true, covers: %w[head]
  part :mount, weight: 1.5, covers: %w[core]
  part :base, weight: 2, limb: true, required_for: %w[flee reposition]
end

reward_policy :ad_summon, name: "Summoned ally", distribution: :contribution, min_share: 100, purse: false, loot: false, quest: false,
                          description: "A summoned ally: nothing to win from it."

on_combat_event(:damage_applied) do |e|
  act = e[:act] or next
  a = AD_TECH[act.defn.id.to_s] or next
  spec = a.dig("ad", "dot") or next
  tgt = e[:target]
  next unless tgt && e[:amount].to_f.positive?

  api = ADHooks.api(tgt) or next
  combat = api.engine.combat
  next unless combat.alive?(tgt)

  id = ADTech.dot_id(spec["type"], spec["stage"])
  # refreshes, never stacks: the same burn from anyone is still one burn
  next if combat.injuries(tgt).any? { |i| i["type"].to_s == id }

  inj = combat.defs.injury(id) or next
  combat.apply_injury(tgt, inj, type: spec["type"], by: act.actor)
  # the one who set it burning sees it take hold (the ticks are told to
  # whoever bleeds, and a creature tells no one)
  by = act.actor
  if by.is_a?(YamiMUD::Character) && !by.equal?(tgt)
    secs = inj.dig("bleed", "seconds").to_i
    line = "{yellow}\u25CF You give #{inj['name'] || inj.name} (#{secs}s) to #{tgt.respond_to?(:pn) ? tgt.pn : tgt.name}.{x}"
    # (a moment later: after the line that tells the blow that caused it)
    api.engine.scheduler.after(0.05, name: "ad_dot_told", owner: :ad_techniques) { by.send_text(line) if by.world }
  end
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] damage over time: #{err.message}")
end

# (1.0.13) Control on elites and bosses: after a stun or a hold takes, more
# control within settings techniques.control_immunity seconds is shrugged
# off, so a party of controllers can't keep a boss helpless.
AD_CONTROL_STATES = %w[stunned restrained].freeze
on_combat_event(:state_changed) do |e|
  next unless e[:added] && AD_CONTROL_STATES.include?(e[:state].to_s)

  tgt = e[:entity]
  window = Hash(ADTech::T["control_immunity"])[AD_RANK_OF.(tgt)].to_f
  next unless window.positive?

  api = ADHooks.api(tgt) or next
  now = ADTech.now(api)
  last = ADTech.timed(tgt)["control"]
  if last && now - last[0] < window
    api.engine.combat.clear_state(tgt, e[:state].to_s)
    # said a moment later, after the line that gave it
    who = (tgt.respond_to?(:pn) ? tgt.pn : tgt.name).to_s.sub(/\A./, &:upcase)
    api.engine.scheduler.after(0.05, name: "ad_shrug", owner: :ad_techniques) { tgt.room&.broadcast("#{who} shrugs it off.") if tgt.world }
  else
    ADTech.timed(tgt)["control"] = [now, true]
  end
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] control immunity: #{err.message}")
end

on(:technique_used) do |e|
  a = AD_TECH[e[:technique].to_s] or next
  ad = a["ad"] or next
  actor = e[:entity]
  api = ADHooks.api(actor) or next
  act = e[:act]
  target = act && Array(act.targets).first
  if (r = ad["regen"])
    who = r["to"].to_s == "allies" ? ADTech.allies(api, actor) : [actor]
    who.each { |w| ADTech.regen!(api, w, r) }
  end
  if ad["cure"]
    all = Array(a["effects"]).any? { |x| x["to"].to_s == "allies" }
    (all ? ADTech.allies(api, actor) : [actor]).each { |w| ADTech.cure!(api, actor, w, ad["cure"]) }
  end
  ADTech.reveal!(api, actor) if ad["reveal"]
  ADTech.summon!(api, actor, ad["summon"]) if ad["summon"]
  if ad["transform"]
    # one transformation at a time: the newest replaces the others
    AD_TECH.each_value do |o|
      next if o["id"] == a["id"] || !o.dig("ad", "transform")

      api.rpg.remove_modifiers(actor, source: "technique:#{o['id']}")
    end
  end
  if (prot = ad["protect"])
    until_t = ADTech.now(api) + ad["duration"].to_f
    ADTech.allies(api, actor).each { |w| ADTech.timed(w)["protect"] = [until_t, prot] }
    actor.send_text("{cyan}You and those with you are sheltered from the waste for a while.{x}")
  end
  if (pct = ad["discount"])
    ADTech.timed(actor)["discount"] = [ADTech.now(api) + ad["duration"].to_f, pct.to_f]
    actor.send_text("{yellow}You'll drive a harder bargain for a while (#{pct.to_i}% off).{x}")
  end
  if (pct = ad["sale"])
    ADTech.timed(actor)["sale"] = [ADTech.now(api) + ad["duration"].to_f, pct.to_f]
    actor.send_text("{yellow}What you sell fetches more for a while (#{pct.to_i}% more).{x}")
  end
  if (pct = ad["vehicle_repair"])
    v = api.engine.vehicles.vehicle_of(actor) rescue nil # rubocop:disable Style/RescueModifier
    vid = v && api.engine.vehicles.vital_for(v)
    if v && vid && !api.engine.combat.states(v).key?("wrecked")
      api.rpg.restore(v, vid, api.rpg.resource_max(v, vid).to_f * pct.to_f / 100.0)
      actor.send_text("{cyan}You patch #{v.name} back together.{x}")
    end
  end
  if (care = ad["companion"])
    api.engine.companions.active_companions(actor).each do |comp|
      next unless api.engine.combat.alive?(comp)

      api.rpg.restore(comp, :health, api.rpg.resource_max(comp, :health).to_f * care["heal"].to_f / 100.0)
      api.engine.companions.change_bond(comp, care["bond"].to_f, "tended", quiet: true) if care["bond"].to_f.positive?
    end
  end
  target
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] technique effect: #{err.message}")
end

# Better prices while a trade technique lasts, and always for a Merchant
# Prince (1.0.42: the passive said so and did what Bargainer does).
on(:before_buy) do |e|
  next unless e[:actor].is_a?(YamiMUD::Character) && e[:price]

  api = ADHooks.api(e[:actor]) or next
  f = 1.0 - (ADTech.discount(api, e[:actor]) / 100.0)
  f *= 1.0 - (ADPassives.prince(e[:actor]) / 100.0)
  e[:price] = [(e[:price].to_f * f).round, 1].max if f < 1.0 && e[:price].to_f >= 1
end

AD_SALE_MOST = 1.25
on(:before_sell) do |e|
  next unless e[:actor].is_a?(YamiMUD::Character) && e[:price]

  api = ADHooks.api(e[:actor]) or next
  f = 1.0 + (ADTech.sale(api, e[:actor]) / 100.0)
  f *= 1.0 + (ADPassives.prince(e[:actor]) / 100.0)
  # (never so much, with every discount there is, that a thing could be
  # bought and sold back at the same counter for a profit)
  f = [f, AD_SALE_MOST].min
  e[:price] = (e[:price].to_f * f).round if f > 1.0
end

on(:quest_completed) do |e|
  c = e[:actor]
  next unless c.is_a?(YamiMUD::Character)

  key = ADTech.quest_key(e[:quest])
  next unless ADLib::COMBINED.values.any? { |a| a["quest"] == key }

  ADLib.update_state(c) { |st| st["tech_quests"] = (Array(st["tech_quests"]) | [key]) }
  c.mark_dirty! if c.respond_to?(:mark_dirty!)
  api = ADHooks.api(c) or next
  ADTech.quest_teach!(api, c)
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] quest technique: #{err.message}")
end

# a quest finished before the character was ready: taught once they are
%i[technique_unlocked character_login].each do |ev|
  on(ev) do |e|
    c = e[:entity] || e[:character]
    next unless c.is_a?(YamiMUD::Character) && Array(ADLib.state(c)["tech_quests"]).any?

    api = ADHooks.api(c) or next
    ADTech.quest_teach!(api, c)
  rescue StandardError => err
    YamiMUD::Log.warn("[ashen_dominion] quest technique: #{err.message}")
  end
end

# Summoned allies leave with their caller.
on(:character_logout) do |e|
  c = e[:character] or next
  api = ADHooks.api(c) or next
  Array(ADTech::SUMMONS[c]).each { |n| ADTech.dismiss!(api, n) }
end

# -- codices and data cores ---------------------------------------------------------------------------------
command "decipher", aliases: %w[codex], category: "ashen dominion", usage: "decipher <codex or data core>",
                    help: "Study a codex or an ancient data core to learn a technique it holds that you are ready for." do |ctx|
  api = ctx.api
  me = ctx.actor
  ctx.fail!("Decipher what? A codex or an ancient data core.") if ctx.args.to_s.strip.empty?
  item = ctx.find_target(ctx.args.to_s.strip, where: %i[inventory])
  kind = item && item.props&.dig("ad_codex")
  ctx.fail!("That isn't a codex or a data core.") unless kind

  learn, stages = kind == "relic" ? ["relic", Array(ADTech::T["relic_stages"] || [5])] : [kind, Array(ADTech::T.dig("codex_pools", kind))]
  a = ADTech.pick(api, me, ADTech.teachable(api, me, learn, stages))
  unless a
    ctx.fail!("You study #{item.name} but find nothing you are ready to learn from it yet: it holds techniques of a stage " \
              "your proficiencies haven't reached. Keep it.")
  end
  ADTech.teach!(api, me, a, kind)
  ADTech.use_up!(api, item, 1)
  ctx.reply("{bgreen}#{item.name.capitalize} gives up its secret: #{a['name']} (#{ADTech.prof_name(a['prof'])}, #{a['rank']}).{x}")
end

# -- research ------------------------------------------------------------------------------------------------
AD_RESEARCH_STATION = { "melee" => %w[forge], "ranged" => %w[forge fabricator], "tactical" => %w[forge fabricator aether_infuser],
                        "supernatural" => %w[aether_infuser], "technology" => %w[fabricator cyber_bench], "survival" => %w[forge fabricator aether_infuser],
                        "production" => %w[forge fabricator aether_infuser cyber_bench] }.freeze

command "research", category: "ashen dominion", usage: "research [technique]",
                    help: "Work out a technique by experiment, at a workshop, for drams and research notes. 'research' lists what you could research." do |ctx|
  api = ctx.api
  me = ctx.actor
  open = ADTech.teachable(api, me, "research", (1..6).to_a)
  arg = ctx.args.to_s.strip.downcase
  if arg.empty?
    next ctx.reply("You have nothing to research yet: research opens Expert techniques of proficiencies you have reached Expert in.") if open.empty?

    lines = ["{bold}Research{x}: techniques you could work out by experiment (at the right workshop, for drams and research notes)."]
    open.sort_by { |a| [a["stage"], a["name"]] }.each do |a|
      cost = ADTech::T.dig("research", "drams")[a["stage"] - 1]
      notes = ADTech::T.dig("research", "materials")[a["stage"] - 1]
      lines << "  #{a['name'].ljust(26)} #{ADTech.prof_name(a['prof'])}, #{a['rank']}: #{cost} drams, #{notes} research notes, " \
               "at a #{AD_RESEARCH_STATION[ADLib::PROFS.dig(a['prof'], 'category')].join(' or ').tr('_', ' ')}"
    end
    next ctx.reply(lines.join("\n"))
  end
  a = open.find { |x| x["name"].downcase == arg } || open.find { |x| x["name"].downcase.start_with?(arg) }
  ctx.fail!("You can't research that now. 'research' lists what you can.") unless a
  stations = AD_RESEARCH_STATION[ADLib::PROFS.dig(a["prof"], "category")]
  here = api.gear.stations_near(me).map { |st| api.gear.station_data(st)&.[]("type").to_s }
  ctx.fail!("Research #{a['name']} at a #{stations.join(' or ').tr('_', ' ')}.") if (here & stations).empty?
  cost = ADTech::T.dig("research", "drams")[a["stage"] - 1].to_i
  notes = ADTech::T.dig("research", "materials")[a["stage"] - 1].to_i
  have = me.items.select { |i| i.proto_id == "ad_catalog:research_notes" }
  count = have.sum { |i| YamiMUD::Gear::ItemData.qty(i) }
  ctx.fail!("Researching #{a['name']} needs #{notes} research notes; you have #{count}.") if count < notes
  ctx.fail!("Researching #{a['name']} costs #{cost} drams; you have #{me.balance(ADLib.currency)}.") if me.balance(ADLib.currency) < cost
  api.engine.economy.destroy(from: me, cur: ADLib.currency, amount: cost, sink: "ad_research", by: me, meta: { "technique" => a["id"] })
  left = notes
  have.each do |i|
    break if left <= 0

    take = [YamiMUD::Gear::ItemData.qty(i), left].min
    ADTech.use_up!(api, i, take)
    left -= take
  end
  ADTech.teach!(api, me, a, "research")
  ctx.reply("{bgreen}After a long session of trial and error, you work out #{a['name']}.{x}")
end

# -- 'mastery': a proficiency's techniques by stage ----------------------------------------------------------
module ADMastery
  module_function

  COLORS = { learned: "{bgreen}", available: "{byellow}", access: "{bcyan}", lent: "{cyan}", locked: "{dim}" }.freeze
  MARK = { learned: "[x]", available: "[ ]", access: "[~]", lent: "[~]", locked: " - " }.freeze

  ROMAN = %w[I II III IV V VI].freeze
  # "Swordsmanship Rank II" -> "Swordsmanship Apprentice": stages by name
  def stage_words(text) = text.to_s.gsub(/Rank (VI|V|IV|III|II|I)\b/) { ADTechGen::STAGES[ROMAN.index(Regexp.last_match(1))] }

  def find(words)
    w = words.downcase.strip
    ADLib::PROFS.keys.find { |id| ADTech.prof_name(id).downcase == w || id.tr("_", " ") == w } ||
      ADLib::PROFS.keys.find { |id| ADTech.prof_name(id).downcase.start_with?(w) || Array(ADLib::PROFS.dig(id, "formerly")).any? { |f| f.to_s.downcase.start_with?(w) } }
  end

  CATEGORY_NAMES = { "melee" => "Melee", "ranged" => "Ranged", "tactical" => "Tactical", "supernatural" => "Supernatural",
                     "technology" => "Technology", "survival" => "Survival", "production" => "Production" }.freeze
  def category_name(cat) = CATEGORY_NAMES[cat.to_s] || cat.to_s.capitalize

  def stage_name(api, me, skill)
    r = api.rpg.rank(me, skill, :natural)
    r.respond_to?(:name) ? r.name.to_s : (r || "Novice").to_s
  end

  # Learned proficiencies with their stage; the rest of each category on
  # one wrapped line (fifty-eight rows would not fit a small screen).
  def overview(api, me)
    lines = ["{bold}Proficiency mastery{x}: each proficiency's own stages, Novice to Grandmaster.",
             "Mastering one is never a class. 'mastery <proficiency>' shows its techniques."]
    ADLib::PROFS.group_by { |_, p| p["category"] }.each do |cat, list|
      lines << "" << "{bwhite}#{category_name(cat)}{x}"
      others = []
      list.each do |id, p|
        skill = ADLib.skill_of(id)
        next others << ADTech.prof_name(id) unless api.rpg.learned_skill?(me, skill)

        known = Array(p["abilities"]).count { |a| api.rpg.technique_known?(me, a["id"]) }
        lines << "  #{ADTech.prof_name(id).ljust(22)} {bgreen}#{stage_name(api, me, skill).ljust(12)}{x} #{known}/#{p['abilities'].size} techniques"
      end
      next if others.empty?

      wrapped = others.join(", ").scan(/\S.{0,70}(?=,\s|\z)(?:,)?/).map(&:strip)
      wrapped.each_with_index { |w, i| lines << "  {dim}#{i.zero? ? 'Not learned: ' : '             '}#{w}{x}" }
    end
    lines.join("\n")
  end

  # How a known technique came to be known, in words: a codex, a data core
  # or research (recorded when it taught it), else how it is learned.
  def via_words(_api, me, a)
    own = ADLib.state(me).dig("techniques_via", a["id"])
    own ? ADTech.learn_words(a.merge("learn" => own, "starter" => false)) : ADTech.learn_words(a)
  end

  def detail(api, me, pid)
    p = ADLib::PROFS[pid]
    skill = ADLib.skill_of(pid)
    learned = api.rpg.learned_skill?(me, skill)
    val = learned ? api.rpg.skill_value(me, skill).to_f.round : 0
    stage = learned ? stage_name(api, me, skill) : nil
    lines = ["{bold}#{ADTech.prof_name(pid)}{x} (#{category_name(p['category'])}) - #{learned ? "#{stage}, #{val}/1000" : 'not learned'}",
             "  #{p['description']}"]
    lines << "  formerly #{p['formerly']}" if p["formerly"]
    ADTech.rows(api, me, pid).group_by { |a, _, _| a["rank"] }.each do |rank, rows|
      lines << "" << "{bwhite}#{rank}{x}"
      rows.each do |a, status, why|
        kind = ADTech::ARCHE_WORDS[a["archetype"].to_s] || a["type"].to_s
        lines << "  #{COLORS[status] || ''}#{MARK[status] || ' - '} #{a['name']}{x} {dim}(#{kind}){x} - #{a['description']}"
        if status == :learned
          lines << "        {dim}#{via_words(api, me, a)}{x}"
        elsif status == :access || status == :lent
          lines << "        {dim}#{status == :access ? 'usable while you have the equipment' : 'usable while a lent skill lasts'}, never learned from it{x}"
        elsif status == :locked
          lines << "        needs #{why.map { |w| why_words(w) }.join('; ')}" unless why.empty?
          lines << "        learned #{ADTech.learn_words(a)}"
        elsif status == :available
          lines << "        ready: learned #{ADTech.learn_words(a)}"
        end
      end
    end
    mine = ADLib::COMBINED.values.select { |a| a["combined"].key?(pid) }
    unless mine.empty?
      lines << "" << "{bwhite}Combined{x} {dim}(with another proficiency; 'mastery combined' for all){x}"
      mine.sort_by { |a| [a["stage"], a["name"]] }.each { |a| combined_row(api, me, a, lines) }
    end
    lines << "" << "{dim}[x] learned  [ ] ready to learn  [~] usable with equipment or lent skill  - locked{x}"
    lines.join("\n")
  end

  # "Swordsmanship Expert and Pyrokinesis Adept"
  def needs_words(a) = a["combined"].map { |pid, st| "#{ADTech.prof_name(pid)} #{ADTechGen::STAGES[st - 1]}" }.join(" and ")

  # Requirement text in words: stage names, "heavy gun" not "heavy_gun".
  def why_words(w) = stage_words(w).gsub(/\b([a-z]+(?:_[a-z]+)+)( in hand)/) { "#{Regexp.last_match(1).tr('_', ' ')}#{Regexp.last_match(2)}" }

  def combined_row(api, me, a, lines)
    status, why = begin
      api.rpg.technique_status(me, a["id"])
    rescue YamiMUD::ValidationError
      [:locked, []]
    end
    status = status.to_sym
    kind = ADTech::ARCHE_WORDS[a["archetype"].to_s] || a["type"].to_s
    lines << "  #{COLORS[status] || ''}#{MARK[status] || ' - '} #{a['name']}{x} {dim}(#{kind}; #{needs_words(a)}){x} - #{a['description']}"
    case status
    when :learned then lines << "        {dim}#{via_words(api, me, a)}{x}"
    when :access, :lent then lines << "        {dim}#{ADTechGen.route_words(a, 'equipment')}{x}"
    when :available then lines << "        ready: learned #{ADTech.learn_words(a)}"
    else
      lines << "        needs #{Array(why).map { |w| why_words(w) }.join('; ')}" unless Array(why).empty?
      lines << "        learned #{ADTech.learn_words(a)}"
    end
  end

  # Every combined technique: what you have, what is ready, the rest.
  def combined_overview(api, me)
    lines = ["{bold}Combined techniques{x}: each needs two proficiencies at their own stages. Nobody needs a class for one:",
             "learn the proficiencies, and the technique is yours to earn."]
    ADLib::COMBINED.values.group_by { |a| ADLib::PROFS.dig(a["prof"], "category") }.each do |cat, list|
      lines << "" << "{bwhite}#{category_name(cat)}{x}"
      list.sort_by { |a| [a["stage"], a["name"]] }.each { |a| combined_row(api, me, a, lines) }
    end
    lines << "" << "{dim}[x] learned  [ ] ready to learn  [~] usable with your equipment  - locked{x}"
    lines.join("\n")
  end
end

command "mastery", aliases: %w[proficiency], category: "ashen dominion", usage: "mastery [proficiency | combined | synchronized]",
                   help: "Your proficiencies' mastery stages; with a proficiency, its techniques by stage: learned, ready, or locked and what they need." do |ctx|
  api = ctx.api
  me = ctx.actor
  arg = ctx.args.to_s.strip
  next ctx.reply(ADMastery.overview(api, me)) if arg.empty?
  next ctx.reply(ADMastery.combined_overview(api, me)) if %w[combined combination combinations].include?(arg.downcase)
  # (1.0.13) with a companion (lib/synchronized.rb, loaded after this)
  next ctx.reply(ADSync.sheet(api, me)) if %w[synchronized synchronised sync together].include?(arg.downcase)

  pid = ADMastery.find(arg) or ctx.fail!("There is no proficiency called #{arg}. 'mastery' lists them.")
  ctx.reply(ADMastery.detail(api, me, pid))
end
