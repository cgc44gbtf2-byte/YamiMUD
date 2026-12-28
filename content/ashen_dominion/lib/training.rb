# frozen_string_literal: true

# (1.0.26) The training grounds (data/newcomers.yml targets, placed by the
# ad_welcome seed area; data/assistance.yml training:). Practice targets are
# the engine's (combat "practice": struck in safe rooms, worth no record or
# reward; (1.0.32) practice up to a point, below, and a statistic's first
# steps: lib/growth.rb). This file measures what is done to them ('training'),
# keeps a sparring frame's blows gentle, and shows a technique's numbers.

module ADTraining
  CFG = ASSIST["training"].freeze
  PRACTICE = %w[combat_hit combat_defense technique branch:].freeze
  LOG = ADWeakKeyMap.new # character => the current session's sums

  module_function

  def target?(e) = e.is_a?(YamiMUD::Mobile) && (e.props&.dig("ad_training") || CFG["posts"].include?(e.proto_id)) ? true : false
  def gains = Array(CFG["gains"]).empty? ? true : Array(CFG["gains"]).map(&:to_s)
  def mark!(e) = target?(e) && (e["practice"] = gains)

  # In a fight with practice targets and nothing else.
  def training?(c, api)
    return false unless c.is_a?(YamiMUD::Character) && api.combat.engaged?(c)

    foes = api.combat.opponents(c)
    foes.any? && foes.all? { |o| target?(o) }
  end

  # What practice at a target is worth: part of a real opponent's, and
  # nothing for a proficiency past `skill_limit`. false: nothing.
  def practice_worth(c, skill, amount, api)
    left = CFG["skill_limit"].to_f - api.rpg.skill_value(c, skill).to_f
    return [amount * CFG["skill_rate"].to_f, left].min if left.positive?

    told = (log(c)[:told] ||= {})
    unless told[skill]
      told[skill] = true
      c.send_text("{yellow}Targets have taught you all they can of #{api.rpg.defs.skill(skill).name}. Real opponents teach the rest.{x}")
    end
    false
  end

  def log(c) = (LOG[c] ||= fresh)
  def fresh = { tries: 0, hits: 0, crits: 0, dealt: 0.0, raw: 0.0, best: 0.0, taken: 0.0, stopped: 0.0, defended: 0, faced: 0, companion: 0.0, spent: Hash.new(0.0), by: {}, since: nil, last: nil }
  def reset!(c) = LOG.delete(c)

  def touch(c, api)
    l = log(c)
    l[:last] = api.combat.clock_now
    l[:since] ||= l[:last]
    l
  end

  # Whose blow it is: the character, or the owner of a companion.
  def trainee(entity, api)
    return [entity, false] if entity.is_a?(YamiMUD::Character)

    o = api.engine.companions.companion?(entity) ? api.engine.companions.owner_of(entity) : nil
    [o, true]
  end

  def struck(o, act, hit, api)
    who, comp = trainee(o.attacker, api)
    if target?(o.defender) && who
      l = touch(who, api)
      return l[:companion] += o.final.to_f if comp

      ADGrowth.trained(who, act, api) if hit && act
      l[:tries] += 1
      row = (l[:by][act.defn.name] ||= [0, 0, 0.0])
      row[0] += 1
      return unless hit

      l[:hits] += 1
      l[:crits] += 1 if o.crit
      l[:dealt] += o.final.to_f
      l[:raw] += o.raw.to_f
      l[:best] = [l[:best], o.final.to_f].max
      row[1] += 1
      row[2] += o.final.to_f
    elsif target?(o.attacker) && o.defender.is_a?(YamiMUD::Character)
      l = touch(o.defender, api)
      l[:faced] += 1
      l[:defended] += 1 if %w[dodged parried blocked].include?(o.contact.to_s)
      l[:taken] += o.final.to_f
      l[:stopped] += o.prevented.to_f
      ADGrowth.trained(o.defender, act, api, defended: %w[dodged parried].include?(o.contact.to_s))
    end
  end

  def num(v) = v.to_f == v.to_f.round ? v.to_i.to_s : v.to_f.round(1).to_s
  def pct(a, b) = b.to_f.positive? ? "#{(100.0 * a / b).round}%" : "-"

  def report(c, api, f)
    l = LOG[c]
    return f.lines(f.header("Training"), f.wrap(here?(c) ? "Nothing to show yet. 'kill post', 'kill target' or 'kill frame' begins; 'disengage' or 'training stop' ends it." : "You have not trained since you last arrived. #{where(c, api)}")) unless l && l[:last]

    secs = [l[:last] - l[:since], 1.0].max
    rows = [["Damage", "#{num(l[:dealt])} in #{l[:hits]} hits, #{num(l[:dealt] / secs)} a second, best #{num(l[:best])}"],
            ["Accuracy", "#{pct(l[:hits], l[:tries])} (#{l[:hits]} of #{l[:tries]})#{l[:crits].positive? ? ", #{l[:crits]} critical" : ''}"],
            ["Lost to armour", l[:raw].positive? ? pct([l[:raw] - l[:dealt], 0].max, l[:raw]) : nil],
            ["Spent", l[:spent].any? ? l[:spent].map { |r, n| "#{num(n)} #{r.tr('_', ' ')}" }.join(", ") : nil],
            ["Defence", l[:faced].positive? ? "#{l[:defended]} of #{l[:faced]} blows turned, #{num(l[:taken])} damage taken, #{num(l[:stopped])} stopped" : nil],
            ["Companion", l[:companion].positive? ? "#{num(l[:companion])} damage" : nil]]
    by = l[:by].sort_by { |_, r| -r[2] }.map { |n, (t, h, d)| [n, pct(h, t), num(h.positive? ? d / h : 0), num(d)] }
    f.lines(f.header("Training", "#{secs.round}s"), f.kv(rows), by.empty? ? nil : ["", f.table(by, headers: ["Attack", "Hits", "Average", "Total"])], "",
            f.hint("'training reset' starts the count again. Training builds the first steps of a statistic ('growth'); and proficiencies up to #{CFG['skill_limit_name']}, slower than real opponents do."))
  end

  def here?(c) = c.room ? ADRoutes.target?(c.room) : false
  def where(c, api) = (r = api.engine.world.room(CFG["rooms"][ADLib.char_civ(c)].to_s)) ? "Your training ground is #{r.name}: 'guide route training'." : ""

  # A technique shown by its numbers, against a target like these.
  def demo(c, api, f, words)
    l = api.rpg
    t = l.defs.find_technique(words) || l.techniques_for(c).map(&:first).find { |x| x.name.downcase.start_with?(words.downcase) }
    raise YamiMUD::ValidationError, "There is no technique called #{words}. 'techniques' lists yours." unless t

    d = t.action && api.combat.defs.get(:action, t.action.to_s) or raise YamiMUD::ValidationError, "#{t.name} isn't something to show on a target."
    a = AD_TECH[t.id]
    teacher = c.room.npcs.find { |n| n.props&.dig("ad_service", "trainer") }
    costs = Hash(d["costs"]).select { |_, n| n.to_f.positive? }.map { |r, n| "#{num(n)} #{r.tr('_', ' ')}" }.join(", ")
    dmg = Array(d["damage"]).map { |x| "#{Array(x['base']).map { |n| num(n) }.join('-')} #{x['type']}#{Hash(x['stat']).any? ? " plus #{Hash(x['stat']).map { |s, m| "#{num(m.to_f * l.value(c, s).to_f)} from your #{s.tr('_', ' ')}" }.join(' and ')}" : ''}" }
    dmg << "your weapon's damage#{d['mult'].to_f.positive? && d['mult'].to_f != 1.0 ? " x#{num(d['mult'])}" : ''}" if d["uses"].to_s == "weapon"
    why = l.technique_known?(c, t.id) ? l.technique_use_problems(c, t) : ["you haven't learned it"]
    rows = [["What it does", t.description.to_s], ["Damage", dmg.empty? ? "none: it does something else" : dmg.join("; ")], ["Costs", costs.empty? ? "nothing" : costs],
            ["Ready again", d["cooldown"].to_f.positive? ? "after #{num(d['cooldown'])}s" : "at once"], ["Takes", "#{num(d['prep'].to_f)}s to prepare"],
            ["Type", a && ADTech::ARCHE_WORDS[a["archetype"].to_s]], ["For you", why.empty? ? "ready to use" : ADMastery.why_words(why.join("; "))]]
    f.lines(f.header("Demonstration", t.name), teacher && f.wrap("#{teacher.name.sub(/\A./, &:upcase)} shows you #{t.name} on the target, slowly, then at full speed."), f.kv(rows), "",
            f.hint("Try it: '#{t.name.downcase} target'. 'training' shows how it did."))
  end

  def companion(c, api, f)
    cs = api.engine.companions
    x = cs.companions_of(c).find { |m| m.room.equal?(c.room) } or raise YamiMUD::ValidationError, "No companion of yours is here."
    tgt = c.room.npcs.find { |n| target?(n) } or raise YamiMUD::ValidationError, "There is nothing here for it to train on."
    cs.attack!(c, x, tgt)
    f.lines(f.wrap("#{x.name.sub(/\A./, &:upcase)} goes for #{tgt.name}. Try its orders while it works: 'companion mode protective', 'companion mode passive', 'companion abilities'."),
            f.hint("'training stop' calls everyone off."))
  end

  def stop!(c, api)
    cs = api.engine.companions
    ([c] + cs.companions_of(c)).each do |x|
      next unless api.combat.engaged?(x) && api.combat.opponents(x).all? { |o| target?(o) || target?(x) }

      api.combat.leave(x, reason: :left)
    end
  end
end

# (1.0.32) Practice on targets, before anything else is worked out from it
# (lib/growth.rb builds statistics from real use; targets have their own rule there).
skill_progression_rule do |entity, skill, amount, source, api|
  next amount unless amount.to_f.positive? && ADTraining::PRACTICE.any? { |p| source.to_s.start_with?(p) } && ADTraining.training?(entity, api)

  ADTraining.practice_worth(entity, skill, amount, api)
end

# A post is a post: only the sparring frame answers a blow.
combat_restriction do |attacker, _target, _info, _api|
  next nil unless ADTraining.target?(attacker) && attacker.props&.dig("ad_training") != "sparring_frame"

  "#{attacker.name} doesn't fight."
end

# The older posts and every new target, however they came into the world.
on(:entity_spawned) { |e| ADTraining.mark!(e[:entity]) }
on(:boot) { |e| e[:engine].world.npcs.each { |n| ADTraining.mark!(n) } }

%i[combat_attack_connected combat_attack_missed].each do |ev|
  on(ev) do |e|
    o = e[:outcome] or next
    next unless ADTraining.target?(o.defender) || ADTraining.target?(o.attacker)

    api = ADHooks.api or next
    ADTraining.struck(o, e[:act], ev == :combat_attack_connected, api)
  end
end

on(:combat_resource_consumed) do |e|
  c = e[:actor]
  next unless c.is_a?(YamiMUD::Character) && c.room && Array(e[:act]&.targets).any? { |t| ADTraining.target?(t) }

  l = ADTraining.log(c)
  Array(e[:costs]).each { |id, res, n| l[:spent][res.to_s] += n.to_f if id == c.id }
end

# A target is whole again after every blow: it can't be beaten.
on(:combat_damage_applied, priority: 10) do |e|
  t = e[:target]
  next unless ADTraining.target?(t) && (api = ADHooks.api)

  api.rpg.set_resource(t, :health, api.rpg.resource_max(t, :health))
end

# A sparring frame pulls its blows: a small share of your health, and none
# once you are down to half.
combat_formula(:damage) do |comps, ctx, api|
  next comps unless ADTraining.target?(ctx.combatant)

  t = ctx.target
  max = api.rpg.resource_max(t, :health).to_f
  now = api.rpg.resource_value(t, :health).to_f
  total = comps.sum { |x| x["raw"].to_f }
  cap = now <= max * ADTraining::CFG["frame_floor"].to_f ? 0.0 : [max * ADTraining::CFG["frame_hit"].to_f, 1.0].max
  next comps if total <= cap

  comps.map { |x| x.merge("raw" => x["raw"].to_f * cap / total) }
end

on(:actor_left) { |e| ADTraining.reset!(e[:actor]) if e[:actor].is_a?(YamiMUD::Character) && e[:room] && ADRoutes.target?(e[:room]) }

command "training", category: "ashen dominion", usage: "training [reset | stop | demo <technique> | companion]",
                    help: "At a training ground: how your last blows did, a technique's numbers, or an exercise for your companion." do |ctx|
  me = ctx.actor
  api = ctx.api
  f = api.format(me)
  word, rest = ctx.args.to_s.strip.split(/\s+/, 2)
  case word.to_s.downcase
  when "", "report", "results" then ctx.reply(ADTraining.report(me, api, f))
  when "reset"
    ADTraining.reset!(me)
    ctx.reply("The count starts again.")
  when "stop", "end"
    ADTraining.stop!(me, api)
    ctx.reply(f.lines("You step back.", ADTraining.report(me, api, f)))
  when "demo", "show", "demonstrate"
    ctx.fail!("A demonstration needs a target. #{ADTraining.where(me, api)}") unless ADTraining.here?(me)
    ctx.fail!("Which technique? 'training demo <technique>'.") if rest.to_s.empty?
    ctx.reply(ADTraining.demo(me, api, f, rest))
  when "companion", "pet" then ctx.reply(ADTraining.companion(me, api, f))
  else ctx.usage!
  end
end
