# frozen_string_literal: true

# (1.0.10) Elite encounters, regional bosses and world bosses
# (data/encounters.yml). The creatures themselves are prototypes (the
# generator writes their behaviour, abilities, rewards, routes and resets
# with respawn periods); here, what makes them play differently:
#
#   abilities   their special attacks (combat actions)
#   rewards     the ad_encounter reward policy: shares by contribution,
#               counting damage done, damage taken from the foe (holding
#               it) and support given to allies in the fight (healing,
#               protection), so healers and defenders are recognised too,
#               and nobody steals a kill: everyone who took part shares
#   env/resist  damage dealt under conditions (night, day, storm, dark,
#               indoors, outdoors, water) and taken by type
#   phases      at health thresholds: a warning, a temporary bonus, adds,
#               a heal; each once per fight
#   drain       abilities that heal the attacker for part of the damage
#   spawn       world bosses' conditions (before_reset_spawn): players
#               online, day phase or weather, rivals absent
#   titles      an achievement and a title for each regional and world boss
#
# Everything reads the creature's prototype (props.ad_encounter), so a
# builder's change in the Studio is what plays.

ENC = ADLib.load("encounters").freeze

# -- abilities --------------------------------------------------------------------------------------
ENC["abilities"].each_with_index do |(id, a), i|
  base = { name: a["name"], description: "#{a['name']}: an encounter's special attack.", order: 1500 + i }
  base[:prep] = a["prep"] if a["prep"]
  base[:cooldown] = a["cooldown"] if a["cooldown"]
  base[:stagger] = a["stagger"] if a["stagger"]
  dmg = a["damage"] && [{ "type" => a["damage"][0], "base" => [a["damage"][1], a["damage"][2]] }]
  spec = case a["type"]
         when "heavy" then base.merge(category: :heavy_attack, kind: :attack, uses: :weapon, mult: a["mult"] || 1.5)
         when "quick" then base.merge(category: :quick_attack, kind: :attack, uses: :weapon, mult: a["mult"] || 1.2, exec: 0.25)
         when "area" then base.merge(category: :special, kind: :attack, uses: :none, damage: dmg, pattern: :room)
         when "ranged"
           r = a["range"].to_i.clamp(1, 5)
           base.merge(category: :special, kind: :attack, uses: :none, damage: dmg, projectile: :bolt, range: { rooms: r, effective: [r - 1, 0].max })
         when "special" then base.merge(category: :special, kind: :attack, uses: :none, damage: dmg)
         when "guard" then base.merge(category: :defend, kind: :defense, defense: :guard, sets_state: :guarding, window: 3)
         else raise ContentError, "encounters.yml: ability #{id} has an unknown type #{a['type'].inspect}"
         end
  combat_action id.to_sym, **spec
end

# -- rewards: contribution of every kind ---------------------------------------------------------------
reward_policy :ad_encounter, name: "Ashen Dominion encounter", distribution: :contribution, min_share: 5,
                             purse: true, loot: true, lock: 180, quest: true,
                             contribution: { "damage" => 1.0, "taken" => 0.5, "support" => 1.0 },
                             description: "Shared by what each did: damage dealt, damage taken holding the foe, and support given to allies."

module ADEncounters
  module_function

  DRAIN = ENC["abilities"].select { |_, a| a["drain"] }.transform_values { |a| a["drain"].to_f }.freeze
  STORMS = %w[sandstorm aetherstorm].freeze

  def data(entity)
    return nil unless entity.respond_to?(:props) && entity.props

    entity.props["ad_encounter"]
  end

  # Whether a condition holds in a room: night, day, dusk, dawn, storm, a
  # weather name, dark, indoors, outdoors, water.
  def holds?(api, cond, room)
    return false unless room

    env = api.engine.environment
    case cond.to_s
    when "storm" then STORMS.include?(env.weather(room).to_s)
    when "dark" then env.light(room).to_i < 20
    when "indoors" then indoors?(api, room)
    when "outdoors" then !indoors?(api, room)
    when "water" then !room.props["water_source"].nil? || %w[water lake river].include?(Hash(room.attrs)["terrain"].to_s)
    when "night", "day", "dusk", "dawn" then env.phase(room).to_s == cond.to_s
    else env.weather(room).to_s == cond.to_s
    end
  rescue StandardError
    false
  end

  def indoors?(api, room) = Hash(room.attrs)["indoors"] == true || api.engine.world.env(room)["indoors"] == true

  # Damage dealt by `attacker` here, and taken by `target`, as multipliers.
  def dealt(api, attacker, room)
    d = data(attacker) or return 1.0
    Hash(d["env"]).reduce(1.0) { |m, (cond, f)| holds?(api, cond, room) ? m * f.to_f : m }
  end

  def taken(target, type)
    d = data(target) or return 1.0
    r = Hash(d["resist"])
    f = r[type.to_s] || (api_category(type) && r[api_category(type)])
    f ? f.to_f.clamp(0.0, 3.0) : 1.0
  end

  CATEGORY = { "blunt" => "physical", "slashing" => "physical", "piercing" => "physical", "explosive" => "physical" }.freeze
  def api_category(type) = CATEGORY[type.to_s]

  # -- phases ------------------------------------------------------------------------------------------
  def phases!(api, victim)
    d = data(victim) or return
    list = Array(d["phases"])
    return if list.empty?

    hp = api.rpg.resource_value(victim, :health).to_f
    max = api.rpg.resource_max(victim, :health).to_f
    return unless max.positive? && hp.positive?

    pct = 100.0 * hp / max
    done = Array(victim["ad_phases_done"])
    reset!(api, victim) if pct >= 99.0 && !done.empty? # (a fresh fight against a foe that recovered)
    done = Array(victim["ad_phases_done"])
    list.each_with_index do |ph, i|
      next if done.include?(i) || pct > ph["at"].to_f

      done |= [i]
      victim["ad_phases_done"] = done
      enter_phase(api, victim, ph, i, max)
    end
  end

  # Back to the start: no phase taken, no bonus, no adds.
  def reset!(api, victim)
    victim["ad_phases_done"] = nil
    api.rpg.transaction(victim, reason: :encounter_reset) do |tx|
      api.rpg.block(victim).modifiers.select { |m| m.id.to_s.start_with?("ad_phase:") }.each { |m| tx.remove(m.id) }
    end
    api.engine.world.npcs.select { |n| n["ad_summoned_by"] == victim.id && n.world }.each { |n| api.engine.world.destroy(n) }
  rescue StandardError => e
    YamiMUD::Log.warn("[ashen_dominion] encounter reset of #{victim.name}: #{e.message}")
  end

  def enter_phase(api, victim, ph, index, max)
    room = victim.room
    room&.broadcast("{bred}#{ph['say']}{x}") if ph["say"]
    if (bonus = ph["enrage"])
      api.rpg.transaction(victim, reason: :encounter_phase) do |tx|
        bonus.each do |stat, n|
          tx.apply("id" => "ad_phase:#{index}:#{stat}", "stat" => stat.to_s, "op" => "add", "value" => n.to_f,
                   "source" => "encounter:phase", "category" => "passive", "persistence" => "transient", "duration" => 300.0)
        end
      end
    end
    api.rpg.restore(victim, :health, max * ph["heal"].to_f / 100.0) if ph["heal"].to_f.positive?
    if (s = ph["summon"]) && room
      proto = "ad_catalog:#{s['proto']}"
      s["count"].to_i.clamp(1, 4).times do
        add = api.engine.world.spawn(proto, into: room, spawned_by: "phase:#{victim.id}")
        add.set_flag("ephemeral") if add.respond_to?(:set_flag)
        add["ad_summoned_by"] = victim.id
      end
    end
  rescue StandardError => e
    YamiMUD::Log.warn("[ashen_dominion] encounter phase of #{victim.name}: #{e.message}")
  end

  # -- spawning ------------------------------------------------------------------------------------
  # Why a world boss may not appear now (nil: it may).
  def spawn_refusal(api, proto, room)
    d = proto.data.dig("props", "ad_encounter") or return nil
    s = d["spawn"] or return nil
    online = api.engine.world.players.count { |c| c.respond_to?(:session) && c.session }
    return "too few players online (#{online}/#{s['min_online']})" if online < s["min_online"].to_i
    if (during = Array(s["during"])).any? && during.none? { |cond| holds?(api, cond, room) }
      return "waits for #{during.join(' or ')}"
    end
    absent = Array(s["absent"]).map { |x| "ad_catalog:#{x}" }
    return "a rival is here" if room.npcs.any? { |n| absent.include?(n.proto_id) }

    nil
  end
end

# Environment and resistances: the damage components of every hit.
combat_formula(:damage) do |comps, ctx, api|
  ADHooks.remember(api)
  room = ctx.origin_room || ctx.combatant&.room
  dealt = ADEncounters.dealt(api, ctx.combatant, room)
  Array(comps).each do |c|
    f = dealt * ADEncounters.taken(ctx.target, c["type"])
    c["raw"] = c["raw"].to_f * f unless f == 1.0
  end
  comps
end

# Phases (the victim's health crossing a threshold), and drains (the
# attacker healed for part of the damage).
on(:combat_damage_applied) do |e|
  t = e[:target]
  api = ADHooks.api or next
  ADEncounters.phases!(api, t) if t && !t.is_a?(YamiMUD::Character) && ADEncounters.data(t)
  a = e[:outcome]&.attacker
  act = e[:act]
  share = act && ADEncounters::DRAIN[act.defn.id.to_s]
  api.rpg.restore(a, :health, e[:amount].to_f * share) if share && a && e[:amount].to_f.positive?
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] encounter damage hook: #{err.message}")
end

# A boss returns whole: its phases start again, and its adds leave with it.
on(:combat_reward_distributed) do |e|
  v = e[:victim]
  next unless v.respond_to?(:id)

  api = ADHooks.api or next
  api.engine.world.npcs.select { |n| n["ad_summoned_by"] == v.id && n.world }.each do |n|
    n.room&.broadcast("#{n.name} scatters with its master gone.")
    api.engine.world.destroy(n)
  rescue StandardError
    nil
  end
end

# World bosses' spawn conditions.
on(:before_reset_spawn) do |e|
  api = ADHooks.api or next
  proto = e[:prototype]
  next unless proto.id.to_s.start_with?("ad_catalog:")

  why = ADEncounters.spawn_refusal(api, proto, e[:room])
  e.cancel!(why) if why
end

# -- titles and achievements: every regional and world boss ------------------------------------------
ENC["titles"].each do |id, t|
  spec = t.transform_keys(&:to_sym)
  %i[position kind rarity].each { |k| spec[k] = spec[k].to_sym if spec[k] }
  title :"ad_#{id}", **spec
end

ENC["boss_titles"].each_with_index do |(boss, t), i|
  name = ENC.dig("creatures", boss, "name").to_s.sub(/\Athe /, "the ")
  record_stat :"ad_boss_#{boss}", name: "#{name.sub(/\A./, &:upcase)} defeated", category: :ad_waste, order: 200 + i
  world = ENC.dig("creatures", boss, "rank") == "world_boss"
  achievement :"ad_slay_#{boss}", name: ENC.dig("titles", t, "name"), category: :ad_combat, points: world ? 50 : 25,
                                  description: "Help defeat #{name}.", order: 300 + i,
                                  criteria: [{ record: :"ad_boss_#{boss}", min: 1 }], rewards: { titles: ["ad_#{t}"] }
end
NAMED_WORLD_BOSSES = %w[colossus_of_the_shifting_sands aetherite_devourer starfall_dreadnought hollow_sovereign buried_leviathan].freeze
record_stat :ad_boss_starfall_dreadnought, name: "The Starfall Dreadnought defeated", category: :ad_waste, order: 240
record_stat :ad_boss_ashmaw, name: "Ashmaw defeated", category: :ad_waste, order: 241
achievement :ad_storm_crowned, name: "Storm-Crowned", category: :ad_combat, points: 100, any: false, order: 340,
                               description: "Help defeat all five world bosses of the Ashen Dominion.",
                               criteria: NAMED_WORLD_BOSSES.map { |b| { record: :"ad_boss_#{b}", min: 1 } }, rewards: { titles: ["ad_storm_crowned"] }

# Everyone who shared a boss's defeat has it on their record.
on(:combat_reward_distributed) do |e|
  v = e[:victim]
  next unless v.respond_to?(:proto_id) && v.proto_id.to_s.start_with?("ad_catalog:")
  next unless %w[boss world_boss].include?(v.props&.dig("ad_rank").to_s)

  api = ADHooks.api or next
  ids = Hash(e[:shares]).keys
  key = v.proto_id.to_s.delete_prefix("ad_catalog:")
  api.engine.world.players.each do |c|
    next unless ids.include?(c.id)

    api.achievements.record!(c, "ad_boss_#{key}", 1)
  rescue StandardError => err
    YamiMUD::Log.warn("[ashen_dominion] boss record #{key}: #{err.message}")
  end
end

# What is known of a foe: how many it takes, what it is strong and weak
# against, its lore.
command "study", category: "ashen dominion", usage: "study <foe>",
                 help: "What is known of a creature here: how dangerous, its strengths and weaknesses, its story." do |ctx|
  ctx.usage! if ctx.args.empty?
  foe = YamiMUD::Targeting.find(ctx.room.npcs, ctx.args) || ctx.fail!("You see no #{ctx.args} here.")
  props = foe.props || {}
  d = props["ad_encounter"] || {}
  size = { "elite" => "an elite: one prepared fighter, or two", "boss" => "a regional boss: two to four fighters",
           "world_boss" => "a world boss: four to six prepared fighters" }[props["ad_rank"].to_s] || "an ordinary creature"
  lines = ["{bwhite}#{foe.name}{x}: #{size}."]
  strong = Hash(d["env"]).select { |_, f| f.to_f > 1 }.keys
  weak = Hash(d["env"]).select { |_, f| f.to_f < 1 }.keys
  lines << "Stronger #{strong.map { |c| c == 'storm' ? 'in storms' : (%w[dark water].include?(c) ? "in the #{c}" : "by #{c}") }.join(', ')}." unless strong.empty?
  lines << "Weaker #{weak.map { |c| "by #{c}" }.join(', ')}." unless weak.empty?
  res = Hash(d["resist"])
  lines << "Shrugs off #{res.select { |_, f| f.to_f < 1 }.keys.join(', ')}." if res.any? { |_, f| f.to_f < 1 }
  lines << "Vulnerable to #{res.select { |_, f| f.to_f > 1 }.keys.join(', ')}." if res.any? { |_, f| f.to_f > 1 }
  lines << "It changes as it weakens." unless Array(d["phases"]).empty?
  lines << d["lore"].to_s if d["lore"]
  ctx.reply(lines.join("\n"))
end
