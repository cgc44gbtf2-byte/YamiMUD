# frozen_string_literal: true

# (1.0.19, refined 1.0.21) Ashen Dominion's score sheet: the player's own
# character only. Seven sections: identity, vitals, statistics, survival,
# condition, progression and an equipment summary. Companions, mounts,
# vehicles, parties, money, property, territory and the homestead have
# their own commands ('companions', 'vehicle', 'party', 'wallet',
# 'property', 'territory', 'handbook 15') and are not on the sheet, not
# even in 'score full'.
#
# Everything is read from what 'origin', 'survival', 'heirloom', 'mastery',
# 'affects' and 'equipment' already keep (through the engine's own section
# helpers); nothing is calculated or changed here. Built only with
# score_section and remove_score_section (docs/SCORE.md).

module ADScore
  module_function

  B = YamiMUD::Presentation::Score::Builtin

  # The standing tiers the quartermasters use (data/equipment_sets.yml).
  def tiers = (@tiers ||= (ADLib.load("equipment_sets")["standing"] || {}).sort_by { |_, v| -v.to_i })

  def tier(n)
    t = tiers.find { |_, v| n.to_i >= v.to_i }
    t ? t[0] : nil
  end

  def civ_of(c) = ADLib.civ(ADLib.char_civ(c))

  def standing(c, civ) = c.standing(civ["faction"])

  def known?(c, api, tid) = api.engine.rpg.technique_known?(c, tid)

  SURVIVAL_RESOURCES = %w[hydration aether_exposure].freeze

  # Combat states split as 'affects' tells them: buffs (and a
  # transformation) against everything else.
  def states(view)
    B.live_states(view).partition { |d, _| %w[buff transformation].include?(view.engine.combat.send(:state_kind, d).to_s) }
  end

  # Resource thresholds the character is in, but water and aether's
  # (Survival tells those).
  def thresholds(view)
    return [] unless view.system?(:rpg) && view.engine.rpg.resources?

    view.engine.rpg.thresholds_of(view.char).reject { |rid, _| SURVIVAL_RESOURCES.include?(rid.to_s) }.map { |_, th| th.name.to_s }.uniq
  end
end

# -- what is not about the character ------------------------------------------------
remove_score_section :companion  # 'companions', 'vehicle'
remove_score_section :reputation # standing is under Identity; the rest in 'reputation'
remove_score_section :economy    # 'wallet', 'bank'
remove_score_section :property   # 'property', 'territory'
remove_score_section :combat     # its status, states and injuries are under Condition

# -- 1. Identity --------------------------------------------------------------------
# (the name and title head the sheet; the engine's location and condition rows give way)
score_section :identity, title: "Identity", priority: 0, command: "origin" do
  standard do |char, _api, view|
    civ = ADScore.civ_of(char)
    rows = []
    if civ
      s = ADScore.standing(char, civ)
      t = ADScore.tier(s)
      rows << ["Civilization", "#{civ['color']}#{civ['name']}{x}"]
      rows << ["Reputation", t ? "#{t} #{view.dim("(#{s})")}" : view.dim("#{s}, not yet Trusted")]
    end
    factions = ADScore::B.memberships(view).reject { |f| civ && f.start_with?(civ["name"].to_s) }
    rows << ["Factions", factions.join(", ")] unless factions.empty?
    rows << ["Form", ADScore::B.form(view) || view.dim("your own")]
    if view.detailed?
      ADLib::CIVS.each_value do |o|
        next if civ && o["faction"] == civ["faction"]

        s = char.standing(o["faction"])
        rows << ["", view.dim("#{o['name']}: #{ADScore.tier(s) || s}")]
      end
    end
    rows
  end
  compact do |char, _api, _view|
    civ = ADScore.civ_of(char)
    next nil unless civ

    t = ADScore.tier(ADScore.standing(char, civ))
    ["#{civ['name']}#{t ? ", #{t}" : ''}"]
  end
end

# -- 2. Vitals: health, stamina, energy (water and aether are Survival's) -------------
score_section :vitals, config: { skip: ADScore::SURVIVAL_RESOURCES }

# -- 4. Survival ----------------------------------------------------------------------
score_section :survival, title: "Survival", priority: 25, command: "survival" do
  visible { |char, api, _view| ADSurvival.tracked?(char) && !api.rpg.resource_value(char, :hydration).nil? }
  standard do |char, api, view|
    r = ADSurvival.report(char, api)
    h = api.rpg.resource_value(char, :hydration).to_f
    hmax = (api.rpg.resource_max(char, :hydration) || ADSurvival::SV.dig("hydration", "max")).to_f
    x = api.rpg.resource_value(char, :aether_exposure).to_f
    xmax = (api.rpg.resource_max(char, :aether_exposure) || ADSurvival::SV.dig("exposure", "max")).to_f
    where = if r["sheltered"] then "sheltered"
            elsif r["outdoors"] then "outdoors"
            else "indoors"
            end
    phase = (api.engine.environment.phase(char.room).to_s rescue "")
    penalties = api.rpg.thresholds_of(char).select { |rid, _| ADScore::SURVIVAL_RESOURCES.include?(rid.to_s) }.map { |_, th| th.name }
    penalties << "Sandblind" if r["sandblind"]
    penalties << "Choking on fumes" if r["fumes"]
    prot = r["protection"]
    rows = [["Weather", [r["weather"]&.tr("_", " ")&.capitalize || "Still air", where, phase.empty? ? nil : phase].compact.join(", ")],
            ["Temperature", "#{r['temperature']}°"],
            ["Hydration", "#{view.bar(h, hmax)} #{view.dim(view.pct(h, hmax))}  #{view.dim(format('-%.1f/h', r['hydration_decay'] * 3600))}"],
            ["Aether", "#{view.bar(x, xmax)} #{view.dim(view.pct(x, xmax))}#{r['exposure_gain'].positive? ? "  #{view.warn(format('+%.1f/h', r['exposure_gain'] * 3600))}" : ''}"]]
    rows << ["Visibility", r["sandblind"] ? view.bad("you can barely see") : "clear"] if view.detailed? || r["sandblind"]
    rows << ["Hazards", view.warn(r["hazards"].map { |z| z.tr("_", " ") }.join(", "))] unless r["hazards"].empty?
    rows << ["Protection", "heat #{prot['heat']}%  sand #{prot['sand']}%  fumes #{prot['toxic']}%  aether #{prot['aether']}%"]
    rows << ["Penalties", penalties.empty? ? view.good("none") : view.bad(penalties.uniq.join(', '))]
    rows
  end
  compact do |char, api, view|
    r = ADSurvival.report(char, api)
    h = api.rpg.resource_value(char, :hydration).to_f
    hmax = (api.rpg.resource_max(char, :hydration) || 100).to_f
    x = api.rpg.resource_value(char, :aether_exposure).to_f
    xmax = (api.rpg.resource_max(char, :aether_exposure) || 100).to_f
    ["#{r['temperature']}°#{r['weather'] ? " #{r['weather'].tr('_', ' ')}" : ''}  ·  water #{view.pct(h, hmax)}  ·  aether #{view.pct(x, xmax)}"]
  end
end

# -- 5. Condition: combat, injuries, buffs and debuffs, status, load -----------------
score_section :condition, title: "Character condition", priority: 30, command: "affects" do
  standard do |_char, _api, view|
    b = ADScore::B
    foe = b.opponent(view)
    buffs, debuffs = ADScore.states(view)
    inj = b.live_injuries(view)
    status = ADScore.thresholds(view)
    timed = lambda do |list|
      list.map { |d, left| view.detailed? && left ? "#{d.name} #{view.dim("(#{left.ceil}s)")}" : d.name }.join(", ")
    end
    [["Combat", foe ? view.warn("fighting #{foe}") : "not fighting"],
     ["Injuries", inj.empty? ? view.good("none") : view.warn(inj.map { |i| b.injury_name(view, i) }.uniq.join(", "))],
     ["Buffs", buffs.empty? ? nil : view.good(timed.(buffs))],
     ["Debuffs", debuffs.empty? ? nil : view.warn(timed.(debuffs))],
     ["Status", status.empty? ? nil : view.warn(status.join(", "))],
     ["Encumbrance", view.system?(:gear) ? b.load(view) : nil]]
  end
  compact do |_char, _api, view|
    b = ADScore::B
    buffs, debuffs = ADScore.states(view)
    inj = b.live_injuries(view)
    bits = [b.opponent(view) ? "fighting #{b.opponent(view)}" : "not fighting"]
    bits << "#{inj.size} #{inj.size == 1 ? 'injury' : 'injuries'}" unless inj.empty?
    bits << "#{buffs.size} buff#{buffs.size == 1 ? '' : 's'}" unless buffs.empty?
    bits << "#{debuffs.size} debuff#{debuffs.size == 1 ? '' : 's'}" unless debuffs.empty?
    [bits.join("  ·  ")]
  end
end

# -- 6. Progression: mastery, techniques, passive gifts, Legacy ----------------------
score_section :ad_progression, extends: "progression" do
  visible { |char, _api, _view| !ADScore.civ_of(char).nil? }
  standard do |char, api, view|
    st = ADLib.state(char)
    rows = []
    start = Array(st["proficiencies"]).map { |p| ADChargen.prof_name(p) }
    rows << ["Starting", start.join(", ")] if view.detailed? && !start.empty?
    comb = ADLib::COMBINED.keys.count { |id| ADScore.known?(char, api, id) }
    sync = ADLib::SYNC.keys.count { |id| ADScore.known?(char, api, id) }
    rows << ["Combined", "#{comb} of #{ADLib::COMBINED.size}"] if comb.positive? || view.detailed?
    rows << ["Synchronized", "#{sync} of #{ADLib::SYNC.size}"] if sync.positive? || view.detailed?
    gifts = ADPassives.all(char).map { |p| "#{p['name']}#{view.dim(" (#{p['rarity']})")}" }
    rows << ["Passives", gifts.join(", ")] unless gifts.empty?
    rows << ["Legacy", api.gear.resource_balance(char, "legacy").round.to_s]
    rows
  end
end

# -- 7. Equipment summary: ranks, the set, the heirloom ------------------------------
# (condition and load: 'equipment' and Condition)
score_section :equipment, title: "Equipment summary", config: { omit: %w[Condition Load Weapons] }

score_section :ad_heirloom_line, extends: "equipment" do
  standard do |char, api, view|
    item = ADShow.heirloom(char, api) or next nil
    level = ADShow.lineage(api, item)
    tier = level.positive? ? ADShow.tier_for(level) : nil
    name = YamiMUD::ANSI.strip(item.name).sub(/\A./, &:upcase)
    rows = [["Heirloom", "#{name}#{tier ? " #{view.dim("(lineage #{level}, #{tier['name']})")}" : view.dim(' (lineage not yet begun)')}"]]
    if view.detailed?
      nxt = ADShow.next_tier(level)
      if nxt && nxt["milestone"]
        met = ADLegacy.milestone?(char, nxt["milestone"], api)
        need = ADLib.setting(:legacy, :milestones, nxt["milestone"]) || {}
        have = met ? {} : ADLegacy.progress(char, api)
        rows << ["Next tier", "#{nxt['name']} (level #{nxt['min']}): " +
                              (met ? view.good("ready") : need.map { |k, v| "#{k.tr('_', ' ')} #{have[k].to_i}/#{v}" }.join(", "))]
      end
    end
    rows
  end
end
