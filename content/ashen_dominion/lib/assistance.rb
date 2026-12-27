# frozen_string_literal: true

# (1.0.26) Assistance: how much help a character wants, and the hints that
# come unasked (data/assistance.yml). Hints answer things that happen (a
# threshold crossed, a room entered, a command refused), never a timer
# looking for something to say. A level decides which priorities are heard;
# each hint has its own cooldown and session limit, all of them share a gap
# and a session total, and only those marked for it come during a fight.
#
# Kept in char["ad_assist"]: "level" and what was told ("h" hint => [when,
# times this session], "n" told this session, "at" the last one, "s" the
# things already spoken of), so a copyover changes nothing; a new login
# starts a new session.

ASSIST = ADLib.load("assistance").freeze

module ADAssist
  LEVELS = %w[beginner standard veteran off].freeze
  HINTS = ASSIST["hints"].freeze
  SEEN_MAX = 80
  @clock = nil

  module_function

  def clock=(clock)
    @clock = clock
  end

  def now = @clock ? @clock.call.to_f : Time.now.to_f

  def data(c) = c["ad_assist"].is_a?(Hash) ? c["ad_assist"] : {}

  def update(c)
    d = data(c).dup
    yield d
    c["ad_assist"] = d
  end

  def level(c)
    l = data(c)["level"].to_s
    LEVELS.include?(l) ? l : ASSIST.dig("levels", "existing_characters").to_s
  end

  def set_level!(c, level) = update(c) { |d| d["level"] = level }
  def off?(c) = level(c) == "off"
  def hears?(c, priority) = Array(ASSIST.dig("levels", level(c), "hears")).include?(priority.to_s)

  def new_session!(c)
    return unless data(c)["h"] || data(c)["n"]

    update(c) do |d|
      d["n"] = 0
      d["h"] = Hash(d["h"]).transform_values { |at, _| [at, 0] }
    end
  end

  # Tells a hint if this character hears it now. seen: something it is
  # about, told of once ever. Returns true when told.
  def hint!(c, key, api, seen: nil, **vars)
    h = HINTS[key.to_s] or return false
    return false unless c.is_a?(YamiMUD::Character) && c.session && hears?(c, h["priority"]) && ADLib.step_done?(c, "complete")

    d = data(c)
    t = now
    critical = h["priority"] == "critical"
    return false if seen && Array(d["s"]).include?("#{key}:#{seen}")
    return false if !h["combat"] && api.combat.engaged?(c)

    last, times = Hash(d["h"])[key.to_s]
    return false if last && t - last.to_f < h["cooldown"].to_f && t >= last.to_f
    return false if times.to_i >= h["session"].to_i
    return false if !critical && (d["n"].to_i >= ASSIST.dig("limits", "session").to_i || t - d["at"].to_f < ASSIST.dig("limits", "gap").to_f)

    words = h["text"].gsub(/%\{(\w+)\}/) { vars[Regexp.last_match(1).to_sym].to_s }.squeeze(" ").strip
    update(c) do |x|
      x["h"] = Hash(x["h"]).merge(key.to_s => [t.round(1), times.to_i + 1])
      x["n"] = x["n"].to_i + 1 unless critical
      x["at"] = t.round(1)
      x["s"] = (Array(x["s"]) + ["#{key}:#{seen}"]).last(SEEN_MAX) if seen
    end
    f = api.format(c)
    c.send_text(f.wrap(critical ? f.warning(words) : f.info(words)))
    true
  end

  # -- what to do about thirst: from what is carried and where they stand --------------------------------
  def water_action(c)
    return "'drink' now: you carry water." if ADWater.containers(c).any? { |i| ADWater.charges(i).positive? }
    return "There is water here: 'drink'." if ADWater.source(c.room)

    "Find some: 'guide route water', or 'guide merchant water'."
  end

  def shade_action(c, api)
    return "'shelter' pitches your shelter kit." if c.contents.any? { |i| i.props&.dig("ad_shelter") }

    way = ADRoutes.search(c, api) { |r| ADSurvival.indoors?(api, r) }
    way ? "The nearest roof you know is #{way.to.name}: #{ADRoutes.directions(way.steps)}." : "Find a roof, or buy a shelter kit ('guide merchant shelter')."
  end

  def pct(c, api, res)
    m = api.rpg.resource_max(c, res).to_f
    m.positive? ? (100 * api.rpg.resource_value(c, res).to_f / m).round : 0
  end

  # -- arriving somewhere ----------------------------------------------------------------------------------
  def arrived(c, room, from, api)
    return if off?(c)

    r = ADSurvival.report(c, api)
    civ_room = room.area&.props&.dig("ad_civ")
    if ADRoutes.pvp?(api, room) && !(from && ADRoutes.pvp?(api, from))
      hint!(c, :contested, api, protection: ADProtection.newcomer?(c) ? "You are under newcomer protection until you attack someone: 'protection' tells you more." : "Keep your wits about you, or go back the way you came.")
    end
    hint!(c, :leaving_city, api) if from && from.area&.props&.dig("ad_civ") && civ_room.nil?
    hint!(c, :fumes, api) if r["fumes"]
    hint!(c, :aether_room, api) if r["aether"].positive? && r["protection"]["aether"] < 50
    d = ADRoutes.danger(room)
    hint!(c, :hazard_region, api, seen: room.area&.key, room: room.name, danger: d) if d >= ASSIST.dig("routes", "careful").to_i
    if r["outdoors"] && civ_room.nil?
      hint!(c, :sandstorm, api, action: shade_action(c, api)) if r["weather"] == "sandstorm" && r["sandblind"]
      hint!(c, :heat, api, temp: r["temperature"].round, action: shade_action(c, api)) if r["temperature"] >= ADSurvival::SV.dig("hydration", "heat_threshold").to_f + 4
      hint!(c, :no_protection, api) if r["protection"].values.sum.zero?
    end
    if (npc, = api.rpg.trainers_here(c).first&.last&.then { |n| [n] })
      hint!(c, :trainer_here, api, npc: YamiMUD::ANSI.strip(npc.name).sub(/\A./, &:upcase))
    end
    hint!(c, :storage_here, api) if ADRoutes.keeper(room, "storage")
    return if civ_room == ADLib.char_civ(c)

    id, what = ADRoutes.notable(room, api)
    hint!(c, :landmark, api, seen: room.id, room: room.name, what: what, word: id) if id
  end

  # -- a command refused ----------------------------------------------------------------------------------
  REFUSALS = [
    [:cooling, /isn't ready yet|not ready yet|still recharging/i],
    [:no_ammo, /ammunition|out of (?:rounds|arrows|shells|slugs|bolts)|no (?:[a-z]+ )?(?:rounds|arrows|shells|slugs|knives|bolts) (?:left|to)/i],
    [:tired, /not enough (?:stamina|energy)|too tired|(?:stamina|energy)[^.]*(?:enough|short|needs)|(?:need|costs?) [\d.]+ (?:stamina|energy)/i],
    [:wrong_weapon, /\bin hand\b|wielding|needs? an? [a-z ]*(?:weapon|blade|sword|gun|rifle|pistol|bow|shield)/i],
    [:bad_target, /can't (?:be attacked|attack)|attack whom|already beaten|safe place/i]
  ].freeze

  def refused(c, command, message, api)
    return if off?(c)

    m = YamiMUD::ANSI.strip(message.to_s)
    if %w[build construct].include?(command) && m.match?(/material|need|short/i)
      return hint!(c, :materials, api)
    end
    REFUSALS.each { |key, re| return hint!(c, key, api) if m.match?(re) && !%w[buy give get put].include?(command) }
    # (three refusals close together: a hand, for those who hear routine hints)
    list = (STUMBLES[c] = (Array(STUMBLES[c]) + [now]).last(3))
    hint!(c, :stuck, api) if list.size == 3 && list.last - list.first < 60
  end
  STUMBLES = ADWeakKeyMap.new

  # -- progress --------------------------------------------------------------------------------------------
  def heirloom_ready(c, api)
    return if off?(c)

    item = ADShow.heirloom(c, api) or return
    lvl = ADShow.lineage(api, item) + 1
    tier = ADShow.tier_for(lvl)
    return unless tier && lvl.between?(tier["min"], tier["max"])
    return if tier["milestone"] && !ADLegacy.milestone?(c, tier["milestone"], api)

    need = tier["base"].to_i + tier["per"].to_i * lvl
    have = api.gear.resource_balance(c, "legacy").to_i
    hint!(c, :heirloom_ready, api, have: have, need: need, word: item.keywords.first) if have >= need
  end

  def overview(c, api)
    f = api.format(c)
    lv = level(c)
    rows = LEVELS.map { |l| [l == lv ? f.c(:accent, l) : l, "#{ASSIST.dig('levels', l, 'words')}#{l == lv ? ' (now)' : ''}"] }
    f.lines(f.header("Assistance", lv), f.table(rows),
            f.wrap(f.hint("'assistance <level>' changes it. Asking always works, at any level: 'guide', 'recommend', 'compare <item>', 'help'.")))
  end
end

command "assistance", category: "ashen dominion", usage: "assistance [beginner | standard | veteran | off]",
                      help: "How much help you are given unasked: hints, warnings and the beginner guide's objectives." do |ctx|
  want = ctx.args.to_s.strip.downcase
  want = "off" if %w[none disabled disable].include?(want)
  next ctx.reply(ADAssist.overview(ctx.actor, ctx.api)) if want.empty?

  lv = ADAssist::LEVELS.find { |l| l == want } || (want.size > 1 && ADAssist::LEVELS.find { |l| l.start_with?(want) }) || ctx.usage!
  ADAssist.set_level!(ctx.actor, lv)
  ctx.reply("Assistance is #{lv == 'off' ? 'off' : "set to #{lv}"}: #{ASSIST.dig('levels', lv, 'words')}.#{" 'guide next' shows what to do first." if lv == 'beginner'}")
end

# -- what they answer -----------------------------------------------------------------------------------------
on(:character_login) { |e| ADAssist.new_session!(e[:character]) if e[:character].is_a?(YamiMUD::Character) }

on_resource_threshold do |e|
  c = e[:entity]
  next unless e[:entered] && c.is_a?(YamiMUD::Character)

  api = ADHooks.api(c) or next
  key = e[:threshold].to_s
  case key
  when "parched", "dehydrated" then ADAssist.hint!(c, key, api, pct: ADAssist.pct(c, api, :hydration), action: ADAssist.water_action(c))
  when "tainted", "saturated" then ADAssist.hint!(c, key, api, pct: ADAssist.pct(c, api, :aether_exposure)) unless ADPassives.unique?(c, "aetherborn")
  end
end

on(:actor_entered, priority: 50) do |e|
  c = e[:actor]
  next unless c.is_a?(YamiMUD::Character) && c.session && e[:room] && !ADAssist.off?(c)

  api = ADHooks.api(c) or next
  ADAssist.arrived(c, e[:room], e[:from], api)
end

on(:command_failed) do |e|
  c = e[:actor]
  api = ADHooks.api(c) or next
  ADAssist.refused(c, e[:command], e[:message], api) if c.is_a?(YamiMUD::Character)
end

on(:combat_injury_applied) do |e|
  c = e[:entity]
  next unless c.is_a?(YamiMUD::Character) && !%w[minor light].include?(e[:injury]["sev"].to_s) && !ADAssist.off?(c)

  api = ADHooks.api(c) or next
  inj = api.combat.defs.get(:injury, e[:injury]["type"])
  ADAssist.hint!(c, :injured, api, injury: (inj&.name || e[:injury]["type"]).to_s.downcase)
end

on(:combat_damage_applied) do |e|
  c = e[:target]
  next unless c.is_a?(YamiMUD::Character) && !ADAssist.off?(c)

  api = ADHooks.api(c) or next
  left = ADAssist.pct(c, api, :health)
  ADAssist.hint!(c, :retreat, api, pct: left) if left.between?(1, 25)
end

on(:technique_unlocked) do |e|
  c = e[:entity]
  next if e[:learned] || !c.is_a?(YamiMUD::Character) || ADAssist.off?(c)

  api = ADHooks.api(c) or next
  t = api.rpg.defs.technique(e[:technique]) or next
  ADAssist.hint!(c, :technique_open, api, seen: t.id, technique: t.name, how: t.hint || "#{api.rpg.mode_words(t.mode)}")
end

%i[quest_completed achievement_earned combat_reward_distributed].each do |ev|
  on(ev, priority: 80) do |e|
    api = ADHooks.api or next
    who = [e[:actor], e[:character]].grep(YamiMUD::Character)
    who += api.engine.world.players.select { |c| Hash(e[:shares]).key?(c.id) } if e[:shares]
    who.each { |c| ADAssist.heirloom_ready(c, api) }
  end
end

on(:transferred, priority: 50) do |e|
  c = e[:to]
  item = e[:entity]
  next unless c.is_a?(YamiMUD::Character) && c.session && item.is_a?(YamiMUD::Item) && !ADAssist.off?(c) && ADLib.step_done?(c, "complete")

  api = ADHooks.api(c) or next
  state, = api.gear.encumbrance_state(c)
  if state
    w, = api.gear.carried(c)
    ADAssist.hint!(c, :heavy, api, load: "#{w.round} of #{api.gear.carry_capacity(c).round}")
  end
  if ADAssist.hears?(c, "routine") && ADRecommend.better?(c, item, api)
    ADAssist.hint!(c, :better_item, api, seen: item.proto_id, item: YamiMUD::ANSI.strip(item.name).sub(/\A./, &:upcase), word: item.keywords.last)
  end
end
