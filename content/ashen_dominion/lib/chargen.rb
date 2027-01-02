# frozen_string_literal: true

# Character creation (docs/games/ASHEN_DOMINION.md#creation).
#
# Everyone is human. After the engine asks for a name, these steps ask for
# a civilization, four proficiencies (1.0.12; settings `creation`), how to
# spread the statistic points,
# a companion and a bound heirloom, then confirm. Nothing is a class: the
# civilization decides where you start, who teaches you first, the
# companions and heirlooms on offer, your standing and your capital's
# prices, and any proficiency can be learned later from anyone who will
# teach it.
#
# The choices are kept in char["ad"]; the first time the character enters
# the world, ADSetup gives them what the choices mean (skills, rolled
# passives, the introductory abilities their statistics allow, the
# companion, the heirloom, a starter kit,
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

  def ids = ADLib::PROFS.keys

  # (1.0.14) Each step opens the same way: a rule, its name and where it
  # is in the six.
  STEP_NAMES = %w[Civilization Proficiencies Statistics Companion Heirloom Confirm].freeze
  def head(title, session = nil, n = STEP_NAMES.index(title).to_i + 1)
    ["", "{dim}#{'-' * [60, columns(session)].min}{x}", "{bold}{byellow}#{title}{x}  {dim}step #{n} of #{STEP_NAMES.size}{x}"]
  end

  # (1.0.31) How wide the player's screen is; 75 when their client doesn't
  # say (the width these screens were always written for).
  def columns(session)
    return 75 unless session.respond_to?(:engine)

    pres = session.engine.presentation
    pres.width_known?(session) ? [pres.format_for(session).width, 20].max : 75
  end

  # Text wrapped to that screen, the lines after the first `hang` in.
  # A list's items ("strength 16") stay whole when given as an Array.
  def para(session, text, first: "", hang: 0)
    words = text.is_a?(Array) ? text.each_with_index.map { |w, i| i < text.size - 1 ? "#{w}," : w } : text.split
    width = columns(session)
    lines = [first.dup]
    words.each do |w|
      size = ->(s) { YamiMUD::ANSI.strip(s).size }
      lines << " " * hang if !lines.last.strip.empty? && size.(lines.last) + (lines.last.end_with?(" ") ? 0 : 1) + size.(w) > width
      lines.last << (lines.last.empty? || lines.last.end_with?(" ") ? "" : " ") << w
    end
    lines
  end

  # "  Label         text", the text in its own column where there is room.
  def field(session, label, text)
    para(session, text, first: "  #{label.ljust(13)} ", hang: columns(session) >= 50 ? 16 : 4)
  end

  # The proficiency menu in two columns (one on a screen too narrow for
  # two: 1.0.31), marking those chosen and the civilization's specialties.
  def prof_menu(picked, spec, session = nil)
    across = columns(session) >= 67 ? 2 : 1
    lines = []
    i = 0
    ADLib::PROFICIENCIES.each do |cat, profs|
      next if cat == "general"

      lines << "  {bwhite}#{cat.capitalize}{x}"
      cells = profs.keys.map do |id|
        i += 1
        mark = picked.include?(id) ? "{bgreen}[x]{x}" : "   "
        [mark, "#{i.to_s.rjust(2)}. #{prof_name(id)}#{spec.include?(id) ? '*' : ''}"]
      end
      cells.each_slice(across) do |row|
        lines << "  #{row.map.with_index { |(m, t), k| k.zero? && row.size > 1 ? "#{m}#{t.ljust(31)}" : "#{m}#{t}" }.join}"
      end
    end
    lines
  end
  def starters(prof) = ADLib.abilities(prof).select { |a| a["starter"] }
  def ability_name(a) = a["name"] || a["id"].sub(/\Aad_/, "").split("_").map(&:capitalize).join(" ")

  # The statistics a proficiency leans on, most first (what it scales with,
  # what its skill asks, what its introductory abilities need).
  def primary_stats(prof)
    w = Hash.new(0.0)
    d = ADLib::PROFS[prof]
    Hash(d["scaling"]).each { |k, v| w[k] += v.to_f if STATS.include?(k) }
    Hash(d["stats"]).each_key { |k| w[k] += 0.3 if STATS.include?(k) }
    starters(prof).each { |a| Hash(a["requires"]).each_key { |k| w[k] += 0.2 if STATS.include?(k) } }
    w.sort_by { |k, v| [-v, STATS.index(k)] }.first(3).map(&:first)
  end

  # Statistics as chosen so far: every one 10, plus the allocation.
  def stats_of(char)
    base = STATS.to_h { |st| [st, 10] }
    Hash(choices(char)["stats"]).each { |st, n| base[st] += n.to_i if base.key?(st) }
    base
  end

  # An introductory ability's requirements, met or not with these statistics.
  def requirement_text(a, stats)
    req = Hash(a["requires"])
    return [true, "no requirement"] if req.empty?

    unmet = req.reject { |st, min| stats && stats[st].to_i >= min.to_i }
    text = req.map { |st, min| "#{st.tr('_', ' ')} #{min}" }.join(", ")
    [unmet.empty?, text]
  end

  # One proficiency, as 'info' shows it.
  def prof_info(prof, char)
    civ = ADLib.civ(choices(char)["civ"])
    stats = choices(char)["stats"] ? stats_of(char) : nil
    lines = ["{bold}#{prof_name(prof)}{x}#{civ && Array(civ['specialties']).include?(prof) ? " (#{civ['name']} teach it best)" : ''}",
             "  #{ADLib::PROFS[prof]['description']}",
             "  Leans on: #{primary_stats(prof).map { |st| st.tr('_', ' ') }.join(', ')}",
             "  Introductory abilities:"]
    starters(prof).each do |a|
      ok, text = requirement_text(a, stats)
      mark = stats.nil? ? "-" : (ok ? "{green}ready{x}" : "{red}not yet{x}")
      lines << "    #{mark} #{ability_name(a)}: #{a['description']} (needs #{text})"
    end
    more = ADLib.abilities(prof).reject { |a| a["starter"] }.map { |a| ability_name(a) }
    lines << "  Learned later, from trainers and practice: #{more.join(', ')}" unless more.empty?
    lines.join("\n")
  end

  # Spreads points over the statistics the proficiencies scale with. (1.0.12)
  # First the points the introductory abilities need (the requirement most
  # abilities share first), then the rest by weight.
  def auto_stats(profs, points, max)
    out = STATS.to_h { |st| [st, 0] }
    left = points
    needs = profs.flat_map { |p| starters(p) }.flat_map { |a| Hash(a["requires"]).to_a }
                 .group_by(&:first).transform_values { |l| l.map { |_, m| m.to_i } }
    needs.sort_by { |st, mins| [-mins.size, mins.max, STATS.index(st) || 99] }.each do |st, mins|
      next unless STATS.include?(st)

      want = [mins.max - 10, 0].max
      add = [want - out[st], left, max - out[st]].min
      next unless add.positive? && want <= max

      out[st] += add
      left -= add
    end
    rest = weighted_stats(profs, left, max, out)
    rest.reject { |_, v| v.zero? }
  end

  # How many introductory abilities a spread makes ready.
  def readiness_line(profs, alloc)
    stats = STATS.to_h { |st| [st, 10 + alloc[st].to_i] }
    all = profs.flat_map { |p| starters(p) }
    ready = all.count { |a| requirement_text(a, stats)[0] }
    "  With it, #{ready} of your #{all.size} introductory abilities are ready from the start."
  end

  # (1.0.42) The statistic a proficiency's own blows grow with: whoever
  # took up energy weapons or fire was advised everything but that.
  AIMED_WITH = { "pistol" => "perception", "rifle" => "perception", "sniper_rifle" => "perception", "bow" => "perception",
                 "energy" => "ability_output" }.freeze
  def hits_with(prof)
    spec = ADLib::TECHNIQUES.dig(ADLib::PROFS.dig(prof, "category"), prof) or return
    case spec["style"].to_s
    when "weapon", "shot", "unarmed" then AIMED_WITH[Array(spec["wielding"]).first] || "strength"
    else (spec["stat"] if STATS.include?(spec["stat"].to_s))
    end
  end

  def weighted_stats(profs, points, max, out)
    weights = Hash.new(0.0)
    profs.each do |p|
      d = ADLib::PROFS[p]
      sc = d["scaling"] || {}
      sc = { "strength" => 0.2, "reflexes" => 0.2, "perception" => 0.2 } if sc.empty?
      sc.each { |k, v| weights[k] += v.to_f if STATS.include?(k) }
      Hash(d["stats"]).each_key { |k| weights[k] += 0.3 if STATS.include?(k) }
      ADLib.abilities(p).select { |a| a["starter"] }.each { |a| Hash(a["requires"]).each_key { |k| weights[k] += 0.2 } }
      (k = hits_with(p)) && weights[k] = [weights[k] + 0.3, 0.7].max
    end
    weights["durability"] += 0.2
    weights["reflexes"] += 0.1 # (1.0.42: whoever fights with an art is struck at too)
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
  prompt do |session, _char|
    lines = ADChargen.head("Civilization", session) + ["Three civilizations share the desert. Which raised you?", ""]
    ADLib.civ_ids.each_with_index do |id, i|
      c = ADLib.civ(id)
      lines << "  #{i + 1}. {bold}#{c['name']}{x} (#{c['capital']}): #{c['summary']}"
    end
    lines << ""
    lines.concat(ADChargen.para(session, "Your civilization decides where you begin, who teaches you first and what you can choose now. It is not a class: anything can be learned later."))
    lines << "" << "Choose 1-3 (or a name): "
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

# (1.0.12) Four proficiencies (settings `creation.starting_proficiencies`),
# chosen from all of them (1.0.13: 58) whatever the civilization: one at a time or all at
# once, with 'info' for what each is, does and needs.
chargen_step :ad_proficiencies, order: 20 do
  prompt do |session, char|
    civ = ADLib.civ(ADChargen.choices(char)["civ"])
    spec = Array(civ && civ["specialties"])
    n = ADCreation.proficiencies
    picked = Array(ADChargen.choices(char)["prof_pick"])
    chosen = "{bold}#{picked.size}/#{n}{x} chosen#{picked.empty? ? '' : ": #{picked.map { |pr| ADChargen.prof_name(pr) }.join(', ')}"}"
    menu = !ADChargen.choices(char)["prof_menu"]
    if menu
      # (1.0.14) the menu once, and again on 'list': not after every pick
      ADChargen.set(char, "prof_menu", true)
      lines = ADChargen.head("Proficiencies", session) + [chosen, *ADChargen.para(session, "Choose #{n}, all different. They start you well on the way and decide your introductory " \
                                                                                              "abilities; anything else can be learned later. Those marked * are what " \
                                                                                              "#{civ ? civ['name'] : 'your people'} teach best; every one is open to you."), ""]
      lines.concat(ADChargen.prof_menu(picked, spec, session))
      lines << ""
      lines.concat(ADChargen.para(session, "Type numbers or names (e.g. '1 12 20 27'), 'info <one>' for what it is and does, " \
                                           "'remove <one>' or 'clear' to change your mind, 'list' for this menu again."))
    else
      lines = ["", "{bold}{byellow}Proficiencies{x}  #{chosen}"]
      lines << "{dim}Numbers or names to choose, 'info <one>', 'remove <one>', 'clear', 'list' for the menu.{x}"
    end
    lines << (picked.size == n ? "Type 'done' to go on: " : "Choose #{n - picked.size} more: ")
    lines.join("\n")
  end
  handle do |_session, char, input|
    n = ADCreation.proficiencies
    ids = ADChargen.ids
    # (1.0.13: a renamed proficiency answers to its former name too)
    find = lambda do |w|
      ADChargen.pick(ids, w) { |pr| ADChargen.prof_name(pr) } ||
        ids.find { |pr| ADLib::PROFS.dig(pr, "formerly").to_s.casecmp?(w.to_s.strip) }
    end
    picked = Array(ADChargen.choices(char)["prof_pick"])
    text = input.to_s.strip
    verb, rest = text.split(/\s+/, 2)
    case verb.to_s.downcase
    when "list", "menu", "l"
      ADChargen.set(char, "prof_menu", nil)
      next nil # (the prompt shows it again)
    when "info", "?", "about"
      pr = find.(rest.to_s) or next "Which proficiency? 'info <number or name>'."
      next ADChargen.prof_info(pr, char)
    when "clear"
      ADChargen.set(char, "prof_pick", [])
      next "Cleared: 0/#{n} chosen."
    when "remove", "drop", "unpick"
      pr = find.(rest.to_s) or next "Which one? 'remove <number or name>'."
      ADChargen.set(char, "prof_pick", picked - [pr])
      next "#{ADChargen.prof_name(pr)} removed: #{(picked - [pr]).size}/#{n} chosen."
    when "done", "ok", ""
      next "Choose #{n - picked.size} more (#{picked.size}/#{n})." unless picked.size == n

      ADChargen.set(char, "proficiencies", picked)
      next true
    end
    words = text.include?(",") ? text.split(",") : (text.split.all? { |w| w.match?(/\A\d+\z/) } ? text.split : text.split(/\s+and\s+|,/))
    # (1.0.13) a whole name first: "Blunt Weapons" is one proficiency, not
    # "Blunt" and "Weapons" (several names now share words)
    exact = ids.any? { |pr| ADChargen.prof_name(pr).casecmp?(text) || ADLib::PROFS.dig(pr, "formerly").to_s.casecmp?(text) }
    words = text.split if !exact && words.size == 1 && text.split.size > 1 && text.split.all? { |w| find.(w) }
    got = words.map { |w| find.(w) }
    next "I didn't recognise '#{words[got.index(nil)].strip}'. ('info <one>' describes a proficiency.)" if got.include?(nil)
    next "#{got.find { |pr| got.count(pr) > 1 }.then { |pr| ADChargen.prof_name(pr) }} is named twice: choose #{n} different proficiencies." if got.uniq.size < got.size

    # all of them at once replaces the selection; fewer add to it
    if got.size == n
      ADChargen.set(char, "prof_pick", got)
      ADChargen.set(char, "proficiencies", got)
      next true
    end
    again = got & picked
    next "#{again.map { |pr| ADChargen.prof_name(pr) }.join(', ')} #{again.size == 1 ? 'is' : 'are'} already chosen: choose different ones." unless again.empty?
    next "That would be #{picked.size + got.size}; choose #{n} in all ('remove <one>' to change one)." if picked.size + got.size > n

    now = picked + got
    ADChargen.set(char, "prof_pick", now)
    if now.size == n
      ADChargen.set(char, "proficiencies", now)
      next true
    end
    "#{got.map { |pr| ADChargen.prof_name(pr) }.join(', ')} chosen: #{now.size}/#{n}. Choose #{n - now.size} more."
  end
end

chargen_step :ad_statistics, order: 30 do
  prompt do |session, char|
    pts = CH["stat_points"]
    max = CH["stat_max_bonus"]
    suggestion = ADChargen.auto_stats(Array(ADChargen.choices(char)["proficiencies"]), pts, max)
    [*ADChargen.head("Statistics", session), "Every statistic starts at 10. Spread #{pts} points, at most #{max} on one.",
     *ADChargen.para(session, STATS.map { |st| st.tr('_', ' ') }, first: "  ", hang: 2),
     "For example: 'strength 6 durability 4 reflexes 6 perception 4'.",
     "Or type 'auto' for this spread, suited to your proficiencies:",
     *ADChargen.para(session, suggestion.map { |s, n| "#{s.tr('_', ' ')} #{n}" }, first: "  ", hang: 2).map { |l| "{bold}#{l}{x}" },
     ADChargen.readiness_line(Array(ADChargen.choices(char)["proficiencies"]), suggestion),
     "", "Your spread (or 'auto'): "].join("\n")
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
  prompt do |session, char|
    civ = ADChargen.choices(char)["civ"]
    lines = ADChargen.head("Companion", session) + ["One of these will come with you. None is better than the others, only different.", ""]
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
  prompt do |session, char|
    civ = ADChargen.choices(char)["civ"]
    lines = ADChargen.head("Heirloom", session) + [*ADChargen.para(session, "Your family's legacy, bound to you for life. It cannot be traded, lost or destroyed, " \
                                                                                   "and it grows with what you do."), ""]
    ADLib.civ(civ)["heirlooms"].each_with_index do |id, i|
      h = ADLib::HEIRLOOMS[civ][id]
      lines << "  #{i + 1}. {bold}#{h['name']}{x} (#{h['kind']}): #{h['description'].to_s.split('. ').first.to_s.sub(/[.!?]\z/, '')}." # (1.0.11: one stop, not two)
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
  prompt do |session, char|
    c = ADChargen.choices(char)
    civ = ADLib.civ(c["civ"])
    stats = ADChargen.stats_of(char)
    lines = ADChargen.head("Confirm", session) + ["{bold}{bwhite}#{char.name}{x}",
             *ADChargen.field(session, "Civilization", "#{civ['name']} (you begin in #{civ['capital']}; it is where you start, not what you can become)"),
             *ADChargen.field(session, "Statistics", ADChargen::STATS.map { |st| "#{st.tr('_', ' ')} #{stats[st]}" }),
             "  Proficiencies #{Array(c['proficiencies']).size}/#{ADCreation.proficiencies}"]
    spec = Array(civ["specialties"])
    Array(c["proficiencies"]).each do |pr|
      lines << "    {bold}#{ADChargen.prof_name(pr)}{x}#{spec.include?(pr) ? ' *' : ''}: #{ADLib::PROFS[pr]['description']}"
      ADChargen.starters(pr).each do |a|
        ok, text = ADChargen.requirement_text(a, stats)
        lines << (ok ? "      {green}ready{x}    #{ADChargen.ability_name(a)}" : "      {red}not yet{x}  #{ADChargen.ability_name(a)} (needs #{text})")
      end
    end
    lines << "    (* what #{civ['name']} teach best. An ability not yet ready opens when your statistics reach it.)"
    lines << "  Companion     #{ADLib::COMPANIONS[c['civ']][c['companion']]['name']}"
    lines << "  Heirloom      #{ADLib::HEIRLOOMS[c['civ']][c['heirloom']]['name']}"
    lines << "  Also: a protected homestead outside #{civ['capital']}, a Frontier Survival Handbook and a starter kit."
    lines << "  #{ADCreation.passives == 1 ? 'A passive gift' : "#{ADCreation.passives} passive gifts"}, rolled for you, will be revealed when you wake."
    lines << "" << "Type 'yes' (or 'y') to begin, or 'cancel' to start again: "
    lines.join("\n")
  end
  handle do |_session, char, input|
    next "Type 'yes' (or 'y') to begin, or 'cancel' to start again." unless input.strip.downcase.start_with?("y")

    # (1.0.12) the selection is final: what the steps below read is the list,
    # never the half-made choice
    ADChargen.set(char, "prof_pick", nil)
    ADChargen.set(char, "prof_menu", nil)
    ADChargen.set(char, "created_at", Time.now.to_i) unless ADChargen.choices(char)["created_at"]
    true
  end
end

# -- the first time in the world -----------------------------------------------------------------------------
module ADSetup
  STEPS = %w[home reputation skills passive abilities heirloom kit companion purse protection settlement handbook heirloom_rounds assistance].freeze

  module_function

  # (Steps added in later releases run for characters made before them:
  # a 1.0.6 character gets its homestead and handbook at its next login.)
  def pending?(c) = ADLib.state(c)["civ"] && (STEPS + ["complete"]).any? { |s| !ADLib.step_done?(c, s) }

  def run(c, api, rng: nil)
    rng ||= ADCreation.rng_for(c)
    return unless pending?(c)

    # (1.0.11) what the steps set off (achievements, the homestead's
    # completion) is told after the wake-up, not before it
    ran = []
    held = c.respond_to?(:deferring_text) ? c.deferring_text { run_steps(c, api, rng, ran) } : run_steps(c, api, rng, ran).then { [] }
    unless STEPS.all? { |s| ADLib.step_done?(c, s) }
      held.each { |m| c.send_text(m) }
      return
    end

    if ADLib.step_done?(c, "complete")
      held.each { |m| c.send_text(m) }
      # (1.0.14: only when the homestead is what was just done, not for every later step)
      c.send_text("{bgreen}The frontier office has registered a homestead to you: 'handbook 15' shows the way.{x}") if ran.include?("settlement") && ADSettlement.of(c, api)
      return
    end
    ADLib.mark_step!(c, "complete")
    begin_navigation(c, api)
    welcome(c, api, held)
  end

  def run_steps(c, api, rng, ran = [])
    STEPS.each do |step|
      next if ADLib.step_done?(c, step)

      begin
        send(:"step_#{step}", c, api, rng)
        ADLib.mark_step!(c, step)
        ran << step
      rescue StandardError => e
        YamiMUD::Log.error("[ashen_dominion] setup #{c.name} #{step}: #{e.class}: #{e.message}")
        c.send_text("{bred}Something went wrong preparing your #{step}; it will be tried again when you next log in.{x}")
      end
    end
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

  # (1.0.12) Every skill the proficiencies need, once, at the highest value
  # any of them asks: a proficiency at its starting value, what it needs
  # first (Weapon Mastery before Swordsmanship) at the level it needs. A
  # skill known higher already is never lowered.
  def step_skills(c, api, _rng)
    start = CH["proficiency_start"].to_f
    want = {}
    Array(ADLib.state(c)["proficiencies"]).each do |p|
      skill = ADLib.skill_of(p)
      Hash(api.rpg.defs.stat(skill)&.skill&.dig("prereqs")).each { |pre, min| want[pre] = [want[pre].to_f, min.to_f].max }
      want[skill] = [want[skill].to_f, start].max
    end
    # prerequisites first, so a skill that needs one can be learned
    order = want.keys.sort_by { |sk| Array(ADLib.state(c)["proficiencies"]).map { |p| ADLib.skill_of(p) }.include?(sk) ? 1 : 0 }
    order.each do |skill|
      have = api.rpg.skill_value(c, skill, :natural).to_f
      unless api.rpg.learned_skill?(c, skill)
        api.rpg.learn_skill(c, skill, via: "origin", start: want[skill], force: true)
        have = api.rpg.skill_value(c, skill, :natural).to_f
      end
      api.rpg.award_skill_xp(c, skill, want[skill] - have, source: "origin", limit: want[skill]) if have < want[skill]
    end
  end

  # (1.0.12) The starting passives: rolled once, from the character's own
  # generator (the same character always rolls the same), recorded, and only
  # then applied. A character made before 1.0.12 keeps the one it has.
  def step_passive(c, api, rng)
    st = ADLib.state(c)
    if Array(st["passives"]).empty?
      ids = if st["passive"]
              [st["passive"].to_s]
            else
              ADCreation.roll_passives(st["proficiencies"], ADCreation.passives, rng).map { |r| r[:passive]["id"] }
            end
      ADLib.update_state(c) do |s|
        s["passives"] = ids
        s["passive"] = ids.first
      end
      api.engine.world.mark_dirty(c) if api.engine.world.respond_to?(:mark_dirty)
    end
    ADPassives.apply(c, api)
  end

  # (1.0.12) The introductory abilities of every starting proficiency whose
  # requirements the character meets (learned by the skill system on its
  # own: up to two each, eight in all), then general abilities to make up
  # `minimum_abilities` if the statistics opened fewer. Nothing beyond the
  # introductory abilities: the rest come from trainers, practice and play.
  def step_abilities(c, api, _rng) = ADSurvival.apart_from_weather(c, api) { choose_abilities(c, api) }

  def choose_abilities(c, api)
    api.rpg.resolve_skill_unlocks(c)
    profs = Array(ADLib.state(c)["proficiencies"])
    known = profs.flat_map { |p| ADLib.starters(p).map { |a| a["id"] } }.uniq.select { |t| api.rpg.technique_known?(c, t) }
    want = CH["minimum_abilities"].to_i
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
    failed = []
    merged_kit(kit).each do |spec|
      # (1.0.12) each item recorded once it is given: a kit interrupted
      # half-way finishes without giving the first items again, and an item
      # that could not be made is not recorded, so it is tried again
      proto = ADLib.parse_item(spec).first
      next if Array(ADLib.state(c)["kit_given"]).include?(proto)

      item = ADLib.give(api, spec, c)
      unless item
        failed << proto
        next
      end
      ADLib.update_state(c) { |s| s["kit_given"] = (Array(s["kit_given"]) | [proto]) }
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
    # the step is not done while an item is missing: the next login tries
    # those again (and only those)
    raise "could not give #{failed.join(', ')}" unless failed.empty?
  end

  # (1.0.14) A firearm heirloom comes with rounds for it: the Meridian
  # Duelist was handed over empty, and a newcomer who drew it could not hurt
  # a jackal. The rounds are those a proficiency's kit gives with a weapon
  # of the same class (pistol rounds for a pistol). Characters made before
  # get them once, at their next login, unless they already carry some.
  def heirloom_rounds_spec(api, item)
    cls = api.gear.view(item).weapon&.dig("class").to_s
    return nil if cls.empty?

    ADLib::PROFS.each_value do |p|
      kit = Array(p["kit"])
      weapon = kit.find { |spec| api.engine.world.prototype(ADLib.parse_item(spec).first)&.data&.dig("gear", "weapon", "class").to_s == cls }
      next unless weapon

      ammo = kit.find { |spec| api.engine.world.prototype(ADLib.parse_item(spec).first)&.data&.dig("gear", "ammo") }
      return ammo if ammo
    end
    nil
  end

  def step_heirloom_rounds(c, api, _rng)
    item = ADShow.heirloom(c, api) or return
    spec = heirloom_rounds_spec(api, item) or return
    proto = ADLib.parse_item(spec).first
    return if c.items.any? { |i| i.proto_id == proto } || Array(ADLib.state(c)["kit_given"]).include?(proto)

    got = ADLib.give(api, spec, c) or raise "could not give #{proto}"
    ADLib.update_state(c) { |s| s["kit_given"] = (Array(s["kit_given"]) | [proto]) }
    c.send_text("{bgreen}Rounds for #{item.name}: #{ADLib.parse_item(spec)[1]}, in your pack.{x}") if got && ADLib.step_done?(c, "complete")
  end

  # (1.0.12) One of each item, at the largest count any kit asks: two
  # firearms that share rounds give the larger box, not both; an item two
  # proficiencies both bring comes once.
  def merged_kit(specs)
    counts = {}
    specs.compact.each do |spec|
      proto, n = ADLib.parse_item(spec)
      counts[proto] = [counts[proto].to_i, n].max
    end
    counts.map { |proto, n| n > 1 ? "#{proto}*#{n}" : proto }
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

  # (1.0.26) A new character starts with full guidance (lib/assistance.rb);
  # one made before keeps things as they were, until they ask.
  def step_assistance(c, api, _rng)
    return if ADLib.step_done?(c, "complete") || ADAssist.data(c)["level"]

    ADAssist.set_level!(c, ASSIST.dig("levels", "new_characters").to_s)
    ADGuide.start!(c, api)
  end

  # (1.0.31) The first step into the world begins Navigation by itself
  # (content/skills), which was announced right after the wake-up. It begins
  # here instead, a moment earlier and the same way, unannounced.
  def begin_navigation(c, api)
    return if api.rpg.learned_skill?(c, "navigation") || !api.rpg.defs.skill("navigation")&.skill&.dig("auto")

    c.respond_to?(:deferring_text) ? c.deferring_text { api.rpg.learn_skill(c, "navigation", via: "practice") } : api.rpg.learn_skill(c, "navigation", via: "practice")
  rescue StandardError => e
    YamiMUD::Log.warn("[ashen_dominion] #{c.name}: navigation not begun at creation: #{e.message}")
  end

  # The wake-up. (1.0.30) One short screen: who you are, what you own and
  # what to do first. What the setup itself set off (achievements, the
  # homestead's completion, an armor rank) is not told: the player did none
  # of it, and 'achievements', 'abilities' and 'ranks' have it all.
  WELCOME_WIDTH = 60
  SETUP_NOISE = Regexp.union(
    /\AAchievement earned: /, /\A\+\d+ Legacy\b/, /\AYou have learned .+\.\z/, /\AYou can now use .+\.\z/,
    /\A.+ is open to you now \(.+\)\.\z/, /\A.+ is finished\.\z/, /\AYour \w+ rank rises to .+!\z/
  )

  def welcome(c, api, held = [])
    f = api.format(c)
    wrap = ->(text) { f.wrap(text, [f.width, WELCOME_WIDTH].min) }
    lines = ["", "{bold}{byellow}You wake in #{civ(c)['capital']}.{x}"]
    # (1.0.12) the passives, revealed now: something in you is different
    if (shown = ADPassives.reveal(c, api))
      lines << "Something in you is different from other people." << "" << shown << ""
    end
    st = ADLib.state(c)
    skills = Array(st["proficiencies"]).map { |p| ADChargen.prof_name(p) }
    names = ADLib.all_abilities.to_h { |a| [a["id"], ADChargen.ability_name(a)] }
    ready = Array(st["abilities"]).filter_map { |a| names[a] }
    lines << wrap.("You are trained in #{[skills[0..-2].join(', '), skills.last].reject(&:empty?).join(' and ')}.") unless skills.empty?
    lines << wrap.("Ready to use: #{ready.join(', ')}.") unless ready.empty?
    lines << "" << wrap.("You own a homestead outside #{civ(c)['capital']}, and your glow lantern lights the dark while you carry it.")
    lines << ""
    unless ADAssist.off?(c)
      lines << "What to do first:  {send:guide next}{bold}guide next{x}{/send}"
      lines << "Someone to ask:    {send:talk guide}{bold}talk guide{x}{/send}"
    end
    lines << "Everything else:   {send:handbook}{bold}handbook{x}{/send}"
    lines << "" # (1.0.31: the room comes next)
    c.send_text(lines.join("\n"))
    # anything unexpected (a step that failed) is still said
    held.each do |m|
      said = YamiMUD::ANSI.strip(m.to_s).strip.lines.first.to_s.strip
      c.send_text(m) unless said.empty? || SETUP_NOISE.match?(said)
    end
    c.session.skip_motd! if c.session.respond_to?(:skip_motd!)
  end
end

on(:character_login) do |e|
  c = e[:character]
  next unless c.is_a?(YamiMUD::Character) && ADSetup.pending?(c)

  api = ADHooks.api(c) or next
  ADSetup.run(c, api)
  ADSurvival.refresh(c, api)
end
