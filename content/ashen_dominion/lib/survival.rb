# frozen_string_literal: true

# Survival (data/settings.yml, survival:): water, heat, sandstorms, aether
# contamination, fumes, exertion, shelter and protective gear, built on
# the engine's resources (docs/RESOURCES.md), environment (temperature,
# weather, time of day; docs/WORLD_BUILDING.md) and equipment.
#
# Nothing is ticked. Hydration and Aether Exposure are resources whose
# rates the engine projects; this file only changes their rates (resource
# modifiers, source "ad_env") when something they depend on changes: the
# character moves, logs in, changes what they wear, deploys a shelter, the
# weather turns or the time of day does.
#
# Kept deliberately forgiving: nothing here kills. Thirst and contamination
# weaken (statistic penalties while a threshold holds); water is cheap,
# capitals and shelters halve the loss, and being offline costs nothing.

SV = ADLib.setting(:survival)

# -- terrain and climates ---------------------------------------------------------------
terrain(:dunes)        { name "Dunes";        symbol "~"; color "byellow"; movement_cost 2; temperature 6;  hazards :heat; visibility 90 }
terrain(:salt_flat)    { name "Salt flat";    symbol "_"; color "bwhite";  movement_cost 1; temperature 8;  hazards :heat; visibility 100 }
terrain(:badlands)     { name "Badlands";     symbol "%"; color "yellow";  movement_cost 2; temperature 4;  hazards :heat; visibility 70 }
terrain(:canyon)       { name "Canyon";       symbol "v"; color "red";     movement_cost 2; temperature(-2); visibility 60 }
terrain(:ruins)        { name "Ruins";        symbol "#"; color "white";   movement_cost 2; temperature 0;  visibility 50 }
terrain(:aether_field) { name "Aether field"; symbol "*"; color "bcyan";   movement_cost 2; temperature 4;  hazards :aether; visibility 70 }

climate :ashen_waste do
  weather clear: 58, hazy: 14, sandstorm: 16, heatwave: 12
  temperature winter: 6, spring: 12, summer: 20, autumn: 12
  descriptions hazy: { day: "A copper haze hangs over the dunes.", night: "A copper haze hides the stars over the dunes." },
               sandstorm: { day: "A wall of sand roars across the sky, blotting out the sun.",
                            night: "A wall of sand roars across the sky, blotting out the stars." },
               heatwave: { day: "The air shimmers; the sun is a white hammer.",
                           night: "The night brings no relief: the sand breathes back the day's heat." }
  messages hazy: "A copper haze thickens on the horizon.", sandstorm: "The wind rises to a howl: a sandstorm sweeps in!",
           heatwave: "The heat builds until the air itself seems to burn.", clear: "The wind drops and the sky clears."
  change_every 4
end

climate :aether_fields do
  weather clear: 50, hazy: 15, sandstorm: 15, aetherstorm: 20
  temperature winter: 4, spring: 10, summer: 18, autumn: 10
  descriptions aetherstorm: "Blue-white light crawls across the sky in silent sheets.",
               sandstorm: "Glittering sand scours everything in sight."
  messages aetherstorm: "The air crackles: an aether storm rolls over the fields!", clear: "The light fades from the sky."
  change_every 3
end

climate :ashen_capital do
  weather clear: 72, hazy: 18, sandstorm: 10
  temperature winter: 4, spring: 10, summer: 16, autumn: 10
  descriptions sandstorm: "Sand hisses against walls and shutters."
  messages sandstorm: "Shutters slam: a sandstorm reaches the city."
  change_every 6
end

# -- resources ------------------------------------------------------------------------------------
regen_policy :ad_thirst, rate: 0, decay: SV.dig("hydration", "base_decay"), offline: false
regen_policy :ad_purge, rate: 0, decay: SV.dig("exposure", "natural_purge"), offline: true, offline_factor: 1

rpg_resource :hydration do
  name "Hydration"
  abbrev "H2O"
  description "Water in your body. The desert takes it: faster in heat and storms, slower in shade and shelter. Drink to restore it."
  max SV.dig("hydration", "max")
  color "bcyan"
  order 4
  regen :ad_thirst
  capacity_policy :percent
  threshold :parched, below: "35%", name: "parched", flags: %w[parched], message: "Your mouth is dry and your head aches: you need water."
  threshold :dehydrated, below: "10%", name: "dehydrated", flags: %w[dehydrated],
                         message: "You are badly dehydrated. Every step is a struggle. Drink something, now."
end

rpg_resource :aether_exposure do
  name "Aether exposure"
  abbrev "AE"
  description "Raw aether in your blood. It builds up near Aetherite and in aether storms and leaves you on its own, slowly."
  max SV.dig("exposure", "max")
  start 0
  color "bblue"
  order 5
  regen :ad_purge
  capacity_policy :value
  threshold :tainted, above: "50%", name: "tainted", flags: %w[tainted], message: "Your veins glow faintly blue. The aether is getting into you."
  threshold :saturated, above: "85%", name: "saturated", flags: %w[saturated],
                        message: "Aether sings in your blood. Get clear of the crystal before it burns you out."
end

# -- the adapter --------------------------------------------------------------------------------
module ADSurvival
  SV = ADLib.setting(:survival)
  KINDS = %w[heat sand toxic aether].freeze
  SOURCE = "ad_env"

  module_function

  def tracked?(entity) = entity.is_a?(YamiMUD::Character) && entity.room

  # Percent protection (0..cap) of each kind: worn gear (gear.props.survival),
  # the character's passive, an active shelter.
  def protection(entity, api)
    p = KINDS.to_h { |k| [k, 0.0] }
    api.gear.worn_items(entity).each_key do |item|
      s = api.gear.view(item).props&.dig("survival")
      next unless s.is_a?(Hash)

      KINDS.each { |k| p[k] += s[k].to_f }
    end
    passive = ADPassives.survival(entity)
    KINDS.each { |k| p[k] += passive[k].to_f }
    tech = ADTech.protection(api, entity) # (1.0.13) a technique's shelter (Heat-Haze Ward, Hazard Seals...)
    KINDS.each { |k| p[k] += tech[k].to_f }
    comp = ADCompanionPassives.protection(entity) # (1.0.13) a companion's shelter (Burrower's Hide, Mire-Born...)
    KINDS.each { |k| p[k] += comp[k].to_f }
    cap = SV["protection_cap"].to_f
    p.transform_values { |v| v.clamp(0, cap) / 100.0 }
  end

  def sheltered?(entity)
    s = entity["ad_shelter"]
    s.is_a?(Hash) && s["room"] == entity.room&.id && s["until"].to_f > Time.now.to_f
  end

  def indoors?(api, room) = api.engine.world.env(room)["indoors"] ? true : false

  def outdoors?(entity, api) = !indoors?(api, entity.room) && !sheltered?(entity)

  def weather(entity, api)
    return nil unless outdoors?(entity, api)

    api.engine.environment.weather(entity.room).to_s
  rescue StandardError
    nil
  end

  # The temperature a character feels: the engine's (base, season, weather,
  # terrain) plus the time of day and this game's weather, outdoors only.
  def temperature(entity, api)
    room = entity.room
    t = api.engine.environment.temperature(room).to_f
    return t unless outdoors?(entity, api)

    phase = api.engine.environment.phase(room).to_s
    t + SV.dig("phase_temperature", phase).to_f + SV.dig("weather_temperature", weather(entity, api).to_s).to_f
  rescue StandardError
    15.0
  end

  def aether_level(room) = (room&.props&.dig("aether") || 0).to_f
  def hazards(room) = Array(room&.props&.dig("hazards")).map(&:to_s)

  # Everything about a character's surroundings, for 'survival' and tests.
  def report(entity, api)
    prot = protection(entity, api)
    temp = temperature(entity, api)
    w = weather(entity, api)
    h = SV["hydration"]
    out = outdoors?(entity, api)
    decay = h["base_decay"].to_f * (out ? 1.0 : h["sheltered_factor"].to_f)
    decay += [temp - h["heat_threshold"].to_f, 0].max * h["heat_decay_per_degree"].to_f * (1 - prot["heat"]) if out
    decay += h["sandstorm_decay"].to_f * (1 - prot["sand"]) if w == "sandstorm" && !ADPassives.unique?(entity, "sandwalker")
    decay *= (1 + ADPassives.survival(entity)["hydration_decay"].to_f / 100.0)
    decay *= 0.5 if ADPassives.unique?(entity, "waterbound")
    x = SV["exposure"]
    gain = aether_level(entity.room) * x["per_level"].to_f
    gain += x["aetherstorm"].to_f if w == "aetherstorm"
    gain *= (1 - prot["aether"])
    { "temperature" => temp.round(1), "weather" => w, "outdoors" => out, "sheltered" => sheltered?(entity),
      "protection" => prot.transform_values { |v| (v * 100).round }, "hydration_decay" => decay.round(6),
      "exposure_gain" => gain.round(6), "aether" => aether_level(entity.room), "hazards" => hazards(entity.room),
      "sandblind" => w == "sandstorm" && prot["sand"] < 0.5 && !ADPassives.unique?(entity, "sandwalker"),
      "fumes" => hazards(entity.room).include?("toxic_fumes") && prot["toxic"] < 0.5 }
  end

  # Brings a character's rates and conditions in line with where they are.
  def refresh(entity, api)
    return unless api && tracked?(entity)
    return if api.rpg.resource_value(entity, :hydration).nil?

    r = report(entity, api)
    rpg = api.rpg
    rpg.remove_modifiers(entity, source: SOURCE)
    base = SV.dig("hydration", "base_decay").to_f
    rpg.apply_modifier(entity, resource: "hydration", target: "decay", op: "add", value: (r["hydration_decay"] - base).round(6),
                               source: SOURCE, category: "environment", id: "ad_env.hydration", persistence: "transient")
    if r["exposure_gain"].positive?
      rpg.apply_modifier(entity, resource: "aether_exposure", target: "regen", op: "add", value: r["exposure_gain"],
                                 source: SOURCE, category: "environment", id: "ad_env.exposure", persistence: "transient")
    end
    if r["weather"] == "sandstorm" && ADPassives.unique?(entity, "sandwalker")
      # (1.0.42: and Speed, which is what quickens blows, and Perception, which a marksman's shots go by)
      { "reflexes" => 15, "speed" => 10, "strength" => 10, "perception" => 10 }.each do |stat, pct|
        rpg.apply_modifier(entity, stat: stat, op: "percent", value: pct, source: SOURCE, category: "passive",
                                   id: "ad_env.sandwalker.#{stat}", persistence: "transient")
      end
    end
    penalty(entity, api, "sandblind") if r["sandblind"]
    penalty(entity, api, "fumes") if r["fumes"]
    r
  rescue StandardError => e
    YamiMUD::Log.warn("[ashen_dominion] survival refresh #{entity.name}: #{e.class}: #{e.message}")
    nil
  end

  # (1.2.0) A character as they are, apart from where they stand: for what
  # is decided once, such as the first abilities. A sandstorm over the
  # starting place must not cost anybody one of them.
  def apart_from_weather(entity, api)
    api.rpg.remove_modifiers(entity, source: SOURCE)
    yield
  ensure
    refresh(entity, api)
  end

  def penalty(entity, api, name, source: SOURCE)
    Hash(SV.dig("penalties", name)).each do |stat, pct|
      api.rpg.apply_modifier(entity, stat: stat, op: "percent", value: pct.to_f, source: source, category: "environment",
                                     id: "#{source}.#{name}.#{stat}", persistence: source == SOURCE ? "transient" : "permanent")
    end
  end

  # Threshold conditions (parched, dehydrated, tainted, saturated): their
  # penalties hold exactly while the threshold does. Aetherborn turns the
  # aether thresholds into strength instead (lib/passives.rb).
  def threshold_changed(entity, api, threshold, entered)
    source = "ad_cond_#{threshold}"
    api.rpg.remove_modifiers(entity, source: source)
    return unless entered

    if %w[tainted saturated].include?(threshold) && ADPassives.unique?(entity, "aetherborn")
      api.rpg.apply_modifier(entity, stat: "ability_output", op: "percent", value: threshold == "saturated" ? 20 : 10,
                                     source: source, category: "passive", id: "#{source}.aetherborn")
      return
    end
    penalty(entity, api, threshold, source: source)
  end

  def refresh_online(api, &filter)
    api.engine.world.players.each { |c| refresh(c, api) if c.room && (!filter || filter.call(c)) }
  end
end

# -- when the surroundings change ---------------------------------------------------------------
on(:character_login) { |e| ADSurvival.refresh(e[:character], ADHooks.api(e[:character])) }
on(:actor_entered) { |e| ADSurvival.refresh(e[:actor], ADHooks.api(e[:actor])) if e[:actor].is_a?(YamiMUD::Character) }
on(:item_equipped) { |e| ADSurvival.refresh(e[:actor], ADHooks.api(e[:actor])) if e[:actor].is_a?(YamiMUD::Character) }
on(:item_unequipped) { |e| ADSurvival.refresh(e[:actor], ADHooks.api(e[:actor])) if e[:actor].is_a?(YamiMUD::Character) }
on(:weather_changed) { |_e| ADSurvival.refresh_online(ADHooks.api) if ADHooks.api }
on(:time_phase) { |_e| ADSurvival.refresh_online(ADHooks.api) if ADHooks.api }
on_resource_threshold do |e|
  ent = e[:entity]
  next unless ent.is_a?(YamiMUD::Character) && %w[hydration aether_exposure].include?(e[:resource].to_s)

  ADSurvival.threshold_changed(ent, ADHooks.api(ent), e[:threshold].to_s, e[:entered])
end

# Exertion: moving costs more stamina in heat, cold and storms (less with
# protection). The resource system's own movement cost, scaled.
cost_rule do |entity, resource, activity, amount, api|
  ADHooks.remember(api)
  next amount unless resource.to_s == "stamina" && activity.to_s == "move" && ADSurvival.tracked?(entity)

  x = SV["exertion"]
  r = ADSurvival.report(entity, api)
  next amount unless r["outdoors"]

  prot = ADSurvival.protection(entity, api)
  t = r["temperature"]
  f = 1.0
  f += [t - SV.dig("hydration", "heat_threshold").to_f, 0].max * x["heat_cost_per_degree"].to_f * (1 - prot["heat"])
  f += [x["cold_threshold"].to_f - t, 0].max * x["cold_cost_per_degree"].to_f
  f += x["sandstorm_cost"].to_f * (1 - prot["sand"]) if r["weather"] == "sandstorm" && !ADPassives.unique?(entity, "sandwalker")
  amount * f.clamp(1.0, x["max_factor"].to_f)
end

# -- commands ----------------------------------------------------------------------------------------
command "survival", aliases: %w[surv conditions], category: "ashen dominion", usage: "survival",
                    help: "How the desert is treating you: temperature, weather, water, aether, protection." do |ctx|
  me = ctx.actor
  r = ADSurvival.report(me, ctx.api)
  h = ctx.api.rpg.resource_value(me, :hydration).to_f
  x = ctx.api.rpg.resource_value(me, :aether_exposure).to_f
  where = if r["sheltered"] then "in your shelter"
          elsif r["outdoors"] then "out in the open"
          else "under cover"
          end
  lines = ["{bold}{byellow}Survival{x}",
           "  Air          #{r['temperature']}°  (#{where}#{r['weather'] ? ", #{r['weather']}" : ''})",
           format("  Hydration    %d / %d  (losing about %.1f an hour)", h.round, SV.dig("hydration", "max"), r["hydration_decay"] * 3600),
           format("  Aether       %d / %d%s", x.round, SV.dig("exposure", "max"),
                  r["exposure_gain"].positive? ? format("  (rising about %.1f an hour here)", r["exposure_gain"] * 3600) : ""),
           "  Protection   heat #{r['protection']['heat']}%, sand #{r['protection']['sand']}%, " \
           "fumes #{r['protection']['toxic']}%, aether #{r['protection']['aether']}%"]
  lines << "  {bred}The sand is in your eyes: you can barely see.{x}" if r["sandblind"]
  lines << "  {bred}The fumes here sting your lungs.{x}" if r["fumes"]
  ctx.reply(lines.join("\n"))
end

module ADWater
  module_function

  def containers(actor) = actor.contents.select { |i| i.props&.dig("ad_water") }
  def charges(item) = item["ad_charges"].nil? ? item.props.dig("ad_water", "charges").to_i : item["ad_charges"].to_i
  def capacity(item) = item.props.dig("ad_water", "charges").to_i

  # Water here: the room's own (a well, a spring) or a fixture's (a condenser).
  def source(room)
    return nil unless room

    room.props&.dig("water_source") ||
      room.contents.find { |i| i.respond_to?(:props) && i.props&.dig("ad_water_source") }&.props&.dig("ad_water_source")
  end
end

command "drink", category: "ashen dominion", usage: "drink [<container>]",
                 help: "Drink from a canteen or water cell, or from a well or cistern here." do |ctx|
  me = ctx.actor
  api = ctx.api
  sip = SV.dig("hydration", "drink").to_f
  if ctx.args.empty? && ADWater.source(ctx.room)
    got = api.rpg.restore(me, :hydration, sip * 2)
    ctx.reply(got.positive? ? "You drink deeply from the #{ADWater.source(ctx.room)}." : "You are not thirsty.")
    next
  end
  item = ctx.args.empty? ? ADWater.containers(me).find { |i| ADWater.charges(i).positive? } : ctx.find_target(ctx.args, where: %i[inventory])
  ctx.fail!("You have nothing to drink.") unless item
  ctx.fail!("You can't drink from #{item.name}.") unless item.props&.dig("ad_water")
  ctx.fail!("#{item.name.capitalize} is empty.") unless ADWater.charges(item).positive?
  ctx.fail!("You are not thirsty.") if api.rpg.resource_value(me, :hydration).to_f >= api.rpg.resource_max(me, :hydration).to_f - 0.5

  api.rpg.restore(me, :hydration, sip)
  left = ADWater.charges(item) - 1
  if left <= 0 && item.props.dig("ad_water", "consumed")
    ctx.reply("You drain #{item.name}.")
    api.destroy(item)
  else
    item["ad_charges"] = left
    ctx.reply("You drink from #{item.name}#{left.zero? ? ', and it is empty' : ''}.")
  end
  ctx.room&.broadcast("#{me.name} takes a drink.", except: me)
end

command "fill", category: "ashen dominion", usage: "fill <container>",
                help: "Fill a canteen at a well, cistern or condenser (rooms that have water)." do |ctx|
  me = ctx.actor
  free = ADPassives.unique?(me, "waterbound") && me["ad_waterbound_at"].to_f < Time.now.to_f - 3600
  source = ADWater.source(ctx.room)
  ctx.fail!("There is no water here to fill anything from.") unless source || free
  item = ctx.args.empty? ? ADWater.containers(me).min_by { |i| ADWater.charges(i) } : ctx.find_target(ctx.args, where: %i[inventory])
  ctx.fail!("You have nothing to fill.") unless item&.props&.dig("ad_water")
  ctx.fail!("#{item.name.capitalize} can't be refilled.") if item.props.dig("ad_water", "consumed")

  item["ad_charges"] = ADWater.capacity(item)
  if source
    ctx.reply("You fill #{item.name} at the #{source}.")
  else
    me["ad_waterbound_at"] = Time.now.to_f
    ctx.reply("You close your hand around #{item.name} and draw water out of the dry air. It fills.")
  end
end

command "eat", category: "ashen dominion", usage: "eat <food>", help: "Eat something: rations, fruit, field food." do |ctx|
  me = ctx.actor
  ctx.require_args!
  item = ctx.find_target(ctx.args, where: %i[inventory]) or ctx.fail!("You have no #{ctx.args}.")
  food = item.props&.dig("ad_food")
  ctx.fail!("You can't eat #{item.name}.") unless food.is_a?(Hash)

  api = ctx.api
  api.rpg.restore(me, :health, food["health"].to_f) if food["health"]
  api.rpg.restore(me, :stamina, food["stamina"].to_f) if food["stamina"]
  api.rpg.restore(me, :energy, food["energy"].to_f) if food["energy"] # (1.0.9: aether flasks)
  # (1.0.26) dry food costs a little water: as a negative amount it was
  # refused, after the health and stamina were given and the food kept
  water = food["hydration"].to_f
  api.rpg.restore(me, :hydration, water) if water.positive?
  api.rpg.consume(me, :hydration, -water, partial: true) if water.negative?
  api.rpg.consume(me, :aether_exposure, food["purge"].to_f, partial: true) if food["purge"]
  if api.gear.view(item).qty > 1
    api.gear.change_item(item) { |g| g["n"] = api.gear.view(item).qty - 1 }
  else
    api.destroy(item)
  end
  ctx.reply("You eat #{item.name}.")
  ctx.room&.broadcast("#{me.name} eats #{item.name}.", except: me)
end

command "shelter", category: "ashen dominion", usage: "shelter",
                   help: "Pitch a shelter kit: shade and windbreak until you move on (it folds back into your pack)." do |ctx|
  me = ctx.actor
  api = ctx.api
  ctx.fail!("You are already under cover here.") if ADSurvival.indoors?(api, ctx.room) || ADSurvival.sheltered?(me)
  kit = me.contents.find { |i| i.props&.dig("ad_shelter") }
  ctx.fail!("You need a shelter kit.") unless kit
  ctx.fail!("You can't pitch a shelter in a fight.") if api.combat.respond_to?(:in_combat?) && api.combat.in_combat?(me)

  me["ad_shelter"] = { "room" => ctx.room.id, "until" => Time.now.to_f + SV["shelter_minutes"].to_f * 60 }
  ADSurvival.refresh(me, api)
  ctx.reply("You stake out #{kit.name}. Shade, and a wall against the wind.")
  ctx.room.broadcast("#{me.name} pitches a small shelter.", except: me)
end

# (1.0.11) Darkness without a light. A carried lantern lights the room for
# everyone in it; someone who walks into the dark without one (sold it,
# dropped it, a character older than the lantern) is told once per visit
# to the dark what is wrong and where to get one.
on(:actor_entered) do |e|
  c = e[:actor]
  next unless c.is_a?(YamiMUD::Character) && c.session
  next if c.items.any? { |i| i.flag?("light") }

  env = c.world&.environment or next
  room = e[:room]
  if env.dark_for?(room, c)
    next if c["ad_dark_hinted"]

    c["ad_dark_hinted"] = true
    c.send_text("{yellow}It is too dark here to see what moves. Carry a light: the glow lantern every new arrival is given, " \
                "or another from Kharn's caravan stalls, Hollowmere's moss terraces or Meridian's solar gardens.{x}")
  else
    c["ad_dark_hinted"] = nil
  end
end

# (1.0.13) players see survival's penalties by the condition ("-30% from
# sandblindness"), never "ad env" or "ad cond parched"
AD_CONDITION_WORDS = { "parched" => "being parched", "dehydrated" => "dehydration", "tainted" => "aether taint",
                       "saturated" => "aether saturation", "sandblind" => "sandblindness", "fumes" => "the fumes" }.freeze
modifier_source_label(:ad_env) do |_source, mod_id, _entity, _api|
  AD_CONDITION_WORDS[mod_id.to_s.split(".")[1].to_s] || "the conditions here"
end
AD_CONDITION_WORDS.each do |cond, words|
  modifier_source_label(:"ad_cond_#{cond}") do |_source, mod_id, _entity, _api|
    mod_id.to_s.end_with?(".aetherborn") ? "Aetherborn (#{words})" : words
  end
end
