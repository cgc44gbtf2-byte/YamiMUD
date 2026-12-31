# frozen_string_literal: true

# (1.0.26) After a defeat: what did it, from the blows, resources and
# surroundings actually recorded. After an absence: where things were left.
# Both on request ('aftermath', 'recap') and, for those whose assistance
# level hears important hints, once by themselves (data/assistance.yml).

module ADAftermath
  BLOWS = ADWeakKeyMap.new # character => the last blows taken
  KEEP = 60

  module_function

  def note(c, o, amount, api)
    list = (BLOWS[c] ||= [])
    who = o.respond_to?(:controller) && o.controller || o.attacker
    kinds = Array(o.components).each_with_object(Hash.new(0.0)) { |x, h| h[x["type"].to_s] += x["final"].to_f }
    list << { t: api.combat.clock_now, by: who ? YamiMUD::ANSI.strip(who.name) : "something", player: who.is_a?(YamiMUD::Character), with: (o.act&.defn&.name if o.act&.defn&.name.to_s !~ /\A(?:attack|basic attack|strike)\z/i), n: amount.to_f, kinds: kinds }
    list.shift while list.size > KEEP
  end

  def bleed(c, amount, api)
    list = (BLOWS[c] ||= [])
    list << { t: api.combat.clock_now, by: "bleeding", with: nil, n: amount.to_f, kinds: { "bleeding" => amount.to_f } }
    list.shift while list.size > KEEP
  end

  def num(v) = v.to_f.round.to_s

  # Worked out at the moment of defeat, and kept as rows of words.
  def record!(c, by, api)
    since = api.combat.clock_now - ASSIST.dig("defeat", "seconds").to_f
    blows = Array(BLOWS[c]).select { |b| b[:t] >= since }
    rows = []
    foes = blows.group_by { |b| b[:by] }.transform_values { |l| l.sum { |b| b[:n] } }.sort_by { |_, n| -n }
    killer = by ? YamiMUD::ANSI.strip(by.name) : foes.first&.first
    rows << ["Beaten by", "#{killer || 'your surroundings'}#{(w = blows.last&.dig(:with)) ? ", with #{w}" : ''}, in #{c.room&.name}"]
    rows << ["Damage", foes.first(4).map { |n, d| "#{num(d)} from #{n}" }.join(", ")] unless foes.empty?
    kinds = blows.each_with_object(Hash.new(0.0)) { |b, h| b[:kinds].each { |k, n| h[k] += n } }.reject { |_, n| n < 0.5 }.sort_by { |_, n| -n }
    rows << ["Kinds", kinds.map { |k, n| "#{num(n)} #{k}" }.join(", ")] unless kinds.empty?
    r = ADSurvival.report(c, api)
    env = []
    env << "you were short of water (#{ADAssist.pct(c, api, :hydration)}%), which weakens you" if ADAssist.pct(c, api, :hydration) < 35
    env << "aether in your blood (#{ADAssist.pct(c, api, :aether_exposure)}%) made you fragile" if ADAssist.pct(c, api, :aether_exposure) > 50
    env << "a sandstorm half blinded you" if r["sandblind"]
    env << "the air was toxic" if r["fumes"]
    rows << ["Surroundings", env.join("; ")] unless env.empty?
    spent = %i[stamina energy].select { |x| api.rpg.resource_max(c, x).to_f.positive? && ADAssist.pct(c, api, x) < 15 }
    rows << ["Exhausted", "you had almost no #{spent.join(' or ')} left"] unless spent.empty?
    rows << ["Try", advice(kinds, foes, env, spent, by, api, c)]
    c["ad_aftermath"] = { "at" => Time.now.to_i, "rows" => rows }
    BLOWS.delete(c)
  end

  def advice(kinds, foes, env, spent, by, api, c)
    out = []
    rank = by.respond_to?(:props) ? by.props&.dig("ad_rank").to_s : ""
    out << "#{rank == 'elite' ? 'an elite is' : 'a foe like that is'} meant for more than one person: 'party'" if %w[elite boss world_boss].include?(rank)
    out << "fight fewer at once" if foes.size > 2
    out << "drink before you fight" if env.any? { |x| x.start_with?("you were short") }
    out << "keep some #{spent.first} back to 'flee'" if spent.any?
    top = kinds.first&.first
    out << "armour against #{top} would have helped: 'inspect <armour>' shows what it resists" if top && top != "bleeding"
    out << "treat bleeding early: 'guide route medical'" if top == "bleeding"
    out << "'flee' earlier: at a quarter of your health there is still time" if out.size < 2
    inj = api.combat.respond_to?(:injuries_of) ? Array(api.combat.injuries_of(c)) : []
    out << "you still carry injuries: 'injuries'" if inj.any?
    out.first(3).join("; ").sub(/\A./, &:upcase)
  end

  def text(c, api, f = api.format(c))
    d = c["ad_aftermath"]
    return nil unless d.is_a?(Hash)

    f.lines(f.header("What happened"), f.kv(Array(d["rows"])), "", f.wrap(recovery(c, api)))
  end

  def recovery(c, api)
    home = c["home"] && api.engine.world.room(c["home"])
    mins = ((c["ad_respawn_until"].to_f - Time.now.to_f) / 60).ceil
    fighting = api.engine.parties.fight_goes_on?(c)
    ["You keep what you carry.", fighting && "Your party is still fighting: if they win, you get the share you earned.", home && "You wake in #{home.name} ('respawn' changes that).", "'rest' and 'eat' to recover.", mins.positive? ? "No player may attack you for #{mins} minutes." : nil].compact.join(" ")
  end

  # -- coming back -----------------------------------------------------------------------------------------------
  def recap(c, api, f = api.format(c), away: nil)
    q = api.engine.gameplay.quests
    rows = []
    active = q.active(c)
    rows << ["Quests", active.empty? ? "none under way" : active.first(4).map { |x| (st = q.status(c, x)) && "#{x.name} (#{st.count(&:done)} of #{st.size})" }.join(", ") + (active.size > 4 ? " and #{active.size - 4} more" : "")]
    best = ADRecommend.profs(c, api).sort_by { |p| -ADRecommend.value(c, api, p) }.first(3)
    rows << ["Best at", best.map { |p| "#{ADTech.prof_name(p)} (#{ADMastery.stage_name(api, c, ADLib.skill_of(p))})" }.join(", ")] unless best.empty?
    if ADGuide.started?(c) && (id, o = ADGuide.next_objective(c, api))
      rows << ["Guide", "#{o['do']} (#{o['how']})"] if id
    end
    state = []
    state << "#{ADAssist.pct(c, api, :hydration)}% water" if ADAssist.pct(c, api, :hydration) < 60
    state << "#{ADAssist.pct(c, api, :health)}% health" if ADAssist.pct(c, api, :health) < 80
    state << "#{ADAssist.pct(c, api, :aether_exposure)}% aether" if ADAssist.pct(c, api, :aether_exposure) > 25
    rows << ["Condition", state.empty? ? "well" : state.join(", ")]
    t = ADRecommend.techniques(c, api)[:now]
    rows << ["Open to you", t.first(3).map { |a, _| a["name"] }.join(", ")] unless t.empty?
    f.lines(f.header("Where you left off", away), f.kv(rows), "", f.hint("'recommend' and 'guide quests' suggest what to do next."))
  end

  def away_words(secs)
    d = (secs / 86_400).floor
    d >= 60 ? "#{d / 30} months away" : "#{d} days away"
  end
end

on(:combat_damage_applied, priority: 40) do |e|
  c = e[:target]
  next unless c.is_a?(YamiMUD::Character)

  a = ADHooks.api(c) and ADAftermath.note(c, e[:outcome], e[:amount], a)
end
on(:combat_bleed) { |e| (c = e[:entity]).is_a?(YamiMUD::Character) && (a = ADHooks.api(c)) && ADAftermath.bleed(c, e[:amount], a) }

on(:combat_character_defeated, priority: 40) do |e|
  c = e[:entity]
  next unless c.is_a?(YamiMUD::Character)

  a = ADHooks.api(c) and ADAftermath.record!(c, e[:controller] || e[:by], a)
end

on(:combat_character_recovered) do |e|
  c = e[:entity]
  next unless c.is_a?(YamiMUD::Character) && c.session && ASSIST.dig("defeat", "summary") && ADAssist.hears?(c, "important")

  a = ADHooks.api(c) or next
  t = ADAftermath.text(c, a) and c.send_text(t)
end

on(:character_login, priority: 99) do |e|
  c = e[:character]
  next unless c.is_a?(YamiMUD::Character) && c.last_login && !ADAssist.off?(c) && ADLib.step_done?(c, "complete")

  gone = Time.now - (Time.parse(c.last_login.to_s) rescue next) # rubocop:disable Style/RescueModifier
  next if gone < ASSIST.dig("returning", "days").to_f * 86_400

  a = ADHooks.api(c) or next
  a.after(2) { c.send_text(ADAftermath.recap(c, a, away: ADAftermath.away_words(gone))) if c.session && c.world }
end

command "aftermath", category: "ashen dominion", usage: "aftermath", help: "Your last defeat: what hurt you, how, and what might help next time." do |ctx|
  ctx.reply(ADAftermath.text(ctx.actor, ctx.api) || "You have no defeat on record. Long may it last.")
end

command "recap", category: "ashen dominion", usage: "recap", help: "Where you left off: quests, what you are best at, the guide, your condition and what is open to you." do |ctx|
  ctx.reply(ADAftermath.recap(ctx.actor, ctx.api))
end
