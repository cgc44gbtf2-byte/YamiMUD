# frozen_string_literal: true

# Character creation (docs/games/ASHEN_DOMINION.md#creation).
#
# Everyone is human. After the engine asks for a name, these steps ask for
# a civilization, two proficiencies, how to spread the statistic points,
# a companion and a bound heirloom, then confirm. Nothing is a class: the
# civilization decides where you start, who teaches you first, the
# companions and heirlooms on offer, your standing and your capital's
# prices, and any proficiency can be learned later from anyone who will
# teach it.
#
# The choices are kept in char["ad"]; the first time the character enters
# the world, ADSetup gives them what the choices mean (skills, a rolled
# passive, four abilities, the companion, the heirloom, a starter kit,
# standing, drams, newcomer protection). Each part is recorded as done,
# so a crash or a copyover half-way never gives anything twice.

CH = ADLib.setting(:character)
STATS = %w[strength speed durability reflexes perception energy_control ability_output intelligence].freeze

module ADChargen
  STATS = %w[strength speed durability reflexes perception energy_control ability_output intelligence].freeze

  module_function

  def choices(char) = (char["ad"].is_a?(Hash) ? char["ad"] : {})

  def set(char, key, value)
    h = choices(char).dup
    h[key.to_s] = value
    char["ad"] = h
  end

  def pick(list, input)
    s = input.to_s.strip.downcase
    return nil if s.empty?
    return list[s.to_i - 1] if s.match?(/\A\d+\z/) && s.to_i.between?(1, list.size)

    list.find { |id| id == s.tr(" ", "_") } ||
      list.find { |id| yield(id).downcase == s } ||
      (m = list.select { |id| yield(id).downcase.start_with?(s) }).size == 1 && m.first || nil
  end

  def prof_name(id)
    p = ADLib::PROFS[id]
    p["name"] || id.split("_").map(&:capitalize).join(" ")
  end

  # Spreads points over the statistics the proficiencies scale with.
  def auto_stats(profs, points, max)
    weights = Hash.new(0.0)
    profs.each do |p|
      d = ADLib::PROFS[p]
      sc = d["scaling"] || {}
      sc = { "strength" => 0.2, "reflexes" => 0.2, "perception" => 0.2 } if sc.empty?
      sc.each { |k, v| weights[k] += v.to_f if STATS.include?(k) }
      Hash(d["stats"]).each_key { |k| weights[k] += 0.3 if STATS.include?(k) }
      ADLib.abilities(p).select { |a| a["starter"] }.each { |a| Hash(a["requires"]).each_key { |k| weights[k] += 0.2 } }
    end
    weights["durability"] += 0.1
    out = STATS.to_h { |s| [s, 0] }
    points.times do
      best = STATS.select { |s| out[s] < max }.max_by { |s| [weights[s] / (out[s] + 1), -STATS.index(s)] }
      out[best] += 1
    end
    out.reject { |_, v| v.zero? }
  end

  def parse_stats(input, points, max)
    words = input.to_s.downcase.split(/[\s,]+/)
    out = Hash.new(0)
    words.each_slice(2) do |name, n|
      stat = STATS.find { |s| s == name || s.start_with?(name.to_s) && name.to_s.size >= 3 }
      return "I don't know a statistic called '#{name}'." unless stat
      return "Give a number after #{stat}." unless n.to_s.match?(/\A\d+\z/)

      out[stat] += n.to_i
    end
    return "That spends #{out.values.sum} points; spend exactly #{points}." unless out.values.sum == points

    over = out.find { |_, v| v > max }
    return "At most #{max} points on one statistic (#{over[0]} has #{over[1]})." if over

    out.to_h
  end
end

starting_stats do |entity, api|
  ADHooks.remember(api)
  next nil unless entity.is_a?(YamiMUD::Character)

  alloc = ADChargen.choices(entity)["stats"]
  next nil unless alloc.is_a?(Hash)

  base = STATS.to_h { |s| [s, 10] }
  alloc.each { |s, n| base[s] += n.to_i if base.key?(s) }
  base
end

chargen_step :ad_civilization, order: 10 do
  prompt do |_session, _char|
    lines = ["", "{bold}{byellow}The Ashen Dominion{x}", "Three civilizations share the desert. Which raised you?", ""]
    ADLib.civ_ids.each_with_index do |id, i|
      c = ADLib.civ(id)
      lines << "  #{i + 1}. {bold}#{c['name']}{x} (#{c['capital']}): #{c['summary']}"
    end
    lines << "" << "Your civilization decides where you begin, who teaches you first and what you can choose now."
    lines << "It is not a class: anything can be learned later. Choose 1-3 (or a name): "
    lines.join("\n")
  end
  handle do |_session, char, input|
    id = ADChargen.pick(ADLib.civ_ids, input) { |c| ADLib.civ(c)["name"] }
    next "Choose 1, 2 or 3." unless id

    ADChargen.set(char, "civ", id)
    c = ADLib.civ(id)
    char.room_id = c["start"] || c["home"]
    char["home"] = c["home"]
    true
  end
end

chargen_step :ad_proficiencies, order: 20 do
  prompt do |_session, char|
    civ = ADLib.civ(ADChargen.choices(char)["civ"])
    spec = Array(civ && civ["specialties"])
    n = CH["proficiencies"]
    lines = ["", "{bold}{byellow}Proficiencies{x}", "Choose #{n}. They start you well on the way, and decide your starting abilities.",
             "Those marked * are what #{civ ? civ['name'] : 'your people'} teach best; any of them is open to you.", ""]
    i = 0
    ADLib::PROFICIENCIES.each do |cat, profs|
      next if cat == "general"

      lines << "  {bold}#{cat.capitalize}{x}"
      row = profs.keys.map do |id|
        i += 1
        "#{i.to_s.rjust(2)}. #{ADChargen.prof_name(id)}#{spec.include?(id) ? '*' : ''}"
      end
      row.each_slice(3) { |s| lines << "    #{s.map { |x| x.ljust(30) }.join}" }
    end
    lines << "" << "Type #{n} numbers or names (e.g. '1 12'): "
    lines.join("\n")
  end
  handle do |_session, char, input|
    ids = ADLib::PROFS.keys
    words = input.to_s.include?(",") ? input.split(",") : (input.to_s.split.all? { |w| w.match?(/\A\d+\z/) } ? input.split : input.split(/\s+and\s+|,/))
    words = input.split if words.size == 1 && input.split.size == CH["proficiencies"]
    picked = words.map { |w| ADChargen.pick(ids, w) { |p| ADChargen.prof_name(p) } }
    next "I didn't recognise '#{words[picked.index(nil)].strip}'." if picked.include?(nil)
    next "Choose exactly #{CH['proficiencies']} different proficiencies." unless picked.uniq.size == CH["proficiencies"] && picked.size == picked.uniq.size

    ADChargen.set(char, "proficiencies", picked)
    true
  end
end

chargen_step :ad_statistics, order: 30 do
  prompt do |_session, char|
    pts = CH["stat_points"]
    max = CH["stat_max_bonus"]
    suggestion = ADChargen.auto_stats(Array(ADChargen.choices(char)["proficiencies"]), pts, max)
    ["", "{bold}{byellow}Statistics{x}", "Every statistic starts at 10. Spread #{pts} points, at most #{max} on one.",
     "  #{STATS.join(', ')}",
     "For example: 'strength 6 durability 4 reflexes 6 perception 4'.",
     "Or type 'auto' for this spread, suited to your proficiencies:",
     "  #{suggestion.map { |s, n| "#{s} #{n}" }.join(', ')}", "Your spread: "].join("\n")
  end
  handle do |_session, char, input|
    pts = CH["stat_points"]
    max = CH["stat_max_bonus"]
    alloc = if input.strip.casecmp?("auto")
              ADChargen.auto_stats(Array(ADChargen.choices(char)["proficiencies"]), pts, max)
            else
              ADChargen.parse_stats(input, pts, max)
            end
    next alloc if alloc.is_a?(String)

    ADChargen.set(char, "stats", alloc)
    true
  end
end

chargen_step :ad_companion, order: 40 do
  prompt do |_session, char|
    civ = ADChargen.choices(char)["civ"]
    lines = ["", "{bold}{byellow}A companion{x}", "One of these will come with you. None is better than the others, only different.", ""]
    ADLib.civ(civ)["companions"].each_with_index do |id, i|
      c = ADLib::COMPANIONS[civ][id]
      lines << "  #{i + 1}. {bold}#{c['name']}{x}, #{c['kind']} (#{c['role']}): #{c['description']}"
    end
    lines << "" << "Choose 1-6: "
    lines.join("\n")
  end
  handle do |_session, char, input|
    civ = ADChargen.choices(char)["civ"]
    list = ADLib.civ(civ)["companions"]
    id = ADChargen.pick(list, input) { |c| ADLib::COMPANIONS[civ][c]["name"] }
    next "Choose 1-6." unless id

    ADChargen.set(char, "companion", id)
    true
  end
end

chargen_step :ad_heirloom, order: 50 do
  prompt do |_session, char|
    civ = ADChargen.choices(char)["civ"]
    lines = ["", "{bold}{byellow}An heirloom{x}", "Your family's legacy, bound to you for life. It cannot be traded, lost or destroyed,",
             "and it grows with what you do.", ""]
    ADLib.civ(civ)["heirlooms"].each_with_index do |id, i|
      h = ADLib::HEIRLOOMS[civ][id]
      lines << "  #{i + 1}. {bold}#{h['name']}{x} (#{h['kind']}): #{h['description'].to_s.split('. ').first}."
    end
    lines << "" << "Choose 1-6: "
    lines.join("\n")
  end
  handle do |_session, char, input|
    civ = ADChargen.choices(char)["civ"]
    list = ADLib.civ(civ)["heirlooms"]
    id = ADChargen.pick(list, input) { |h| ADLib::HEIRLOOMS[civ][h]["name"].sub(/\A(an?|the) /i, "") }
    next "Choose 1-6." unless id

    ADChargen.set(char, "heirloom", id)
    true
  end
end

chargen_step :ad_confirm, order: 90 do
  prompt do |_session, char|
    c = ADChargen.choices(char)
    civ = ADLib.civ(c["civ"])
    ["", "{bold}{byellow}#{char.name}{x}",
     "  Civilization  #{civ['name']} (you begin in #{civ['capital']})",
     "  Proficiencies #{Array(c['proficiencies']).map { |p| ADChargen.prof_name(p) }.join(', ')}",
     "  Statistics    #{Hash(c['stats']).map { |s, n| "#{s} +#{n}" }.join(', ')}",
     "  Companion     #{ADLib::COMPANIONS[c['civ']][c['companion']]['name']}",
     "  Heirloom      #{ADLib::HEIRLOOMS[c['civ']][c['heirloom']]['name']}",
     "  A passive gift will be revealed when you wake.",
     "Type 'yes' to begin, or 'cancel' to start again: "].join("\n")
  end
  handle do |_session, char, input|
    next "Type 'yes' to begin, or 'cancel' to start again." unless input.strip.downcase.start_with?("y")

    ADChargen.set(char, "created_at", Time.now.to_i)
    true
  end
end

# -- the first time in the world -----------------------------------------------------------------------------
module ADSetup
  STEPS = %w[home reputation skills passive abilities heirloom kit companion purse protection settlement handbook].freeze

  module_function

  # (Steps added in later releases run for characters made before them:
  # a 1.0.6 character gets its homestead and handbook at its next login.)
  def pending?(c) = ADLib.state(c)["civ"] && (STEPS + ["complete"]).any? { |s| !ADLib.step_done?(c, s) }

  def run(c, api, rng: Random)
    return unless pending?(c)

    STEPS.each do |step|
      next if ADLib.step_done?(c, step)

      begin
        send(:"step_#{step}", c, api, rng)
        ADLib.mark_step!(c, step)
      rescue StandardError => e
        YamiMUD::Log.error("[ashen_dominion] setup #{c.name} #{step}: #{e.class}: #{e.message}")
        c.send_text("{bred}Something went wrong preparing your #{step}; it will be tried again when you next log in.{x}")
      end
    end
    return unless STEPS.all? { |s| ADLib.step_done?(c, s) }

    if ADLib.step_done?(c, "complete")
      c.send_text("{bgreen}The frontier office has registered a homestead to you: 'handbook 15' shows the way.{x}") if ADSettlement.of(c, api)
      return
    end
    ADLib.mark_step!(c, "complete")
    welcome(c, api)
  end

  def civ(c) = ADLib.civ(ADLib.state(c)["civ"])

  def step_home(c, _api, _rng)
    c["home"] = civ(c)["home"]
  end

  def step_reputation(c, _api, _rng)
    me = civ(c)["faction"]
    ADLib::CIVS.each_value do |o|
      target = o["faction"] == me ? CH["own_standing"].to_i : CH["other_standing"].to_i
      diff = target - c.standing(o["faction"])
      c.adjust_reputation(o["faction"], diff) unless diff.zero?
    end
  end

  def step_skills(c, api, _rng)
    start = CH["proficiency_start"].to_f
    Array(ADLib.state(c)["proficiencies"]).each do |p|
      skill = ADLib.skill_of(p)
      # what it needs first (Weapon Mastery before Swordsmanship), at the level it needs
      Hash(api.rpg.defs.stat(skill)&.skill&.dig("prereqs")).each do |pre, min|
        api.rpg.learn_skill(c, pre, via: "origin", start: min.to_f, force: true)
        have = api.rpg.skill_value(c, pre, :natural).to_f
        api.rpg.award_skill_xp(c, pre, min.to_f - have, source: "origin", limit: min.to_f) if have < min.to_f
      end
      api.rpg.learn_skill(c, skill, via: "origin", start: start, force: true)
    end
  end

  def step_passive(c, api, rng)
    st = ADLib.state(c)
    unless st["passive"]
      rolled = ADPassives.roll(st["proficiencies"], rng)
      ADLib.update_state(c) { |s| s["passive"] = rolled && rolled["id"] }
    end
    ADPassives.apply(c, api, ADPassives.of(c))
  end

  # Four starting abilities: the starters of the two proficiencies the
  # character's statistics allow (learned automatically), then general
  # ones to make up the number.
  def step_abilities(c, api, _rng)
    api.rpg.resolve_skill_unlocks(c)
    profs = Array(ADLib.state(c)["proficiencies"])
    known = profs.flat_map { |p| ADLib.starters(p).map { |a| a["id"] } }.select { |t| api.rpg.technique_known?(c, t) }
    want = CH["abilities"].to_i
    known = known.first(want)
    ADLib::GENERAL_ABILITIES.each do |a|
      break if known.size >= want
      next if api.rpg.technique_known?(c, a["id"])

      status, = api.rpg.technique_status(c, a["id"])
      next if status == :locked && !Hash(a["requires"]).empty? && !requirements_met?(c, api, a["requires"])

      api.rpg.learn_technique(c, a["id"], via: "script", force: true)
      known << a["id"]
    end
    ADLib.update_state(c) { |s| s["abilities"] = known }
  end

  def requirements_met?(c, api, req)
    Hash(req).all? { |stat, min| api.rpg.value(c, stat).to_f >= min.to_f }
  end

  def step_heirloom(c, api, _rng)
    st = ADLib.state(c)
    id = st["heirloom"] or return
    proto = "ad_catalog:#{id}"
    have = c.contents.find { |i| i.proto_id == proto }
    item = have || api.spawn(proto, into: c)
    api.gear.rebind(item, mode: "character", to: c.name, by: "ashen dominion: heirloom") unless api.gear.view(item).bind
    ADLib.update_state(c) { |s| s["heirloom_item"] = item.id }
    begin
      api.gear.equip(c, item) if api.gear.view(item).equippable? && !api.gear.view(item).categories.include?("component")
    rescue StandardError
      nil
    end
  end

  def step_kit(c, api, _rng)
    civ = civ(c)
    # (1.0.9: a lantern: outdoors at night and underground, light is what lets you see what you fight)
    kit = [civ["suit"], "ad_catalog:canteen", "ad_catalog:water_cell*2", "ad_catalog:trail_ration*3", "ad_catalog:shelter_kit", "ad_catalog:glow_lantern"]
    Array(ADLib.state(c)["proficiencies"]).each { |p| kit.concat(Array(ADLib::PROFS[p]["kit"])) }
    kit.uniq.each do |spec|
      item = ADLib.give(api, spec, c) or next
      view = api.gear.view(item)
      next unless spec == civ["suit"] || view.weapon || view.categories.include?("implant")
      # (the heirloom, if it is a weapon, stays in hand)
      next if view.weapon && api.gear.worn_items(c).each_key.any? { |w| api.gear.view(w).weapon }

      begin
        api.gear.equip(c, item)
      rescue StandardError
        nil
      end
    end
  end

  def step_companion(c, api, _rng)
    id = ADLib.state(c)["companion"] or return
    return if api.engine.companions.companions_of(c).any? { |x| api.engine.companions.template_of(x)&.id.to_s == "ad_#{id}" }

    api.engine.companions.grant!(c, "ad_#{id}", source: "origin")
  end

  def step_purse(c, api, _rng)
    n = CH["purse"].to_i
    api.engine.economy.reward(c, ADLib.currency, n, source: "starting_purse") if n.positive?
  end

  def step_protection(c, _api, _rng)
    hours = CH["newcomer_hours"].to_f
    c["ad_newcomer_until"] = Time.now.to_f + hours * 3600 if hours.positive?
  end

  # A homestead outside the capital (lib/settlements.rb), once.
  def step_settlement(c, api, _rng)
    ADSettlement.allocate!(c, api)
  end

  def step_handbook(c, api, _rng)
    ADSettlement.give_book!(c, api)
  end

  def welcome(c, _api)
    st = ADLib.state(c)
    p = ADPassives.of(c)
    lines = ["", "{bold}{byellow}You wake in #{civ(c)['capital']}.{x}"]
    if p
      lines << "Something in you is different from other people: {bold}#{p['name']}{x} (#{p['rarity']}). #{p['description']}"
    end
    lines << "Your abilities: #{Array(st['abilities']).map { |t| t.sub(/\Aad_/, '').tr('_', ' ') }.join(', ')}."
    lines << "Your homestead waits outside the capital: 'handbook 15' shows the way."
    lines << "Type 'help ashen' to begin, 'handbook' for your Frontier Survival Handbook, and 'survival' to see how the desert treats you."
    c.send_text(lines.join("\n"))
  end
end

on(:character_login) do |e|
  c = e[:character]
  next unless c.is_a?(YamiMUD::Character) && ADSetup.pending?(c)

  api = ADHooks.api(c) or next
  ADSetup.run(c, api)
  ADSurvival.refresh(c, api)
end
