# frozen_string_literal: true

# (1.0.13) Evolution paths and companion proficiencies
# (data/companion_paths.yml, data/companion_proficiencies.yml).
#
# Paths: every companion may evolve its own way (its evolution passive and
# ultimate, as before) or down one path: the same statistics shaped
# differently, the path's passive, proficiency and modes, its own ultimate
# and its own look. The choice is made at the evolution ('companion evolve
# <name>' lists both; 'companion evolve <name> <form>' takes one).
#
# Proficiencies: the companion's own, never its owner's. Practised by using
# the techniques each covers (once per use, never from anything else), five
# ranks, each improving those techniques a little: damage, healing,
# cooldowns, stamina, control, shielding. Kept in its companion data.

module ADCompPaths
  module_function

  DATA = ADCompTech::PATHS
  PATHS = DATA["paths"].freeze
  MIN_STAT = 4

  def path_of(tid) = tid.to_s[/_evolved_([a-z]+)\z/, 1]
  def evolved?(tid) = tid.to_s.include?("_evolved")
  def template_id(cid, path) = "ad_#{cid}_evolved_#{path}"
  # (a prototype key is at most 32 characters: "cf", a companion form)
  def proto(cid, path = nil) = "ad_catalog:cf_#{cid}_#{path || "evolved"}"

  # Its evolved statistics reshaped: what is added is taken from others,
  # never leaving one below MIN_STAT (the rest comes from the next weakest).
  def shifted(stats, path)
    s = stats.transform_keys(&:to_s).dup
    sh = PATHS.fetch(path)["shift"]
    total = s.values.sum
    sh["up"].each { |stat, n| s[stat.to_s] += n }
    owed = sh["up"].sum { |_, n| n }
    sh["down"].each do |stat, n|
      take = [n, s[stat.to_s] - MIN_STAT].min.clamp(0, n)
      s[stat.to_s] -= take
      owed -= take
    end
    up = sh["up"].map { |st, _| st.to_s }
    while owed.positive?
      donor = s.reject { |k, v| up.include?(k) || v <= MIN_STAT }.min_by { |_, v| v }&.first or break
      s[donor] -= 1
      owed -= 1
    end
    raise YamiMUD::ContentError, "ashen_dominion: path #{path} can't reshape #{stats}" unless s.values.sum == total

    s
  end

  # Every companion has a path; its ultimate's name is its own.
  missing = ADCompTech::ALL.keys - DATA["companions"].keys
  raise YamiMUD::ContentError, "ashen_dominion: evolution paths missing for #{missing.join(', ')}" unless missing.empty?

  DATA["companions"].each do |cid, c|
    p = c["path"] or raise YamiMUD::ContentError, "ashen_dominion: companion #{cid} has no path"
    raise YamiMUD::ContentError, "ashen_dominion: companion #{cid}: unknown path #{p['path']}" unless PATHS.key?(p["path"])
  end
end

module ADCompProf
  module_function

  DATA = ADLib.load("companion_proficiencies").freeze
  PROFS = DATA["proficiencies"].freeze
  RANKS = DATA["ranks"].freeze
  ACCESS = DATA["access"].freeze
  MEDICS = ["healer", "support and repair", "hauler and medic"].freeze

  # What a companion's data gives it: its attack, guard, aid and trick.
  def own(cid, c)
    a = ACCESS.fetch(c["category"])
    trick = ACCESS.dig("companions", cid) || ACCESS.dig("roles", c["role"]) || a["trick"]
    a.merge("trick" => trick)
  end

  def path_prof(path, category) = ACCESS.dig("paths", path, category) || ACCESS.dig("paths", path, "any")

  # Which proficiencies it may practise.
  def access(api, comp)
    tid = api.engine.companions.send(:cd, comp)["t"].to_s
    cid = ADCompanionPassives.base_id(tid)
    c = ADCompTech::ALL[cid] or return []
    mine = own(cid, c)
    role, other = MEDICS.include?(c["role"]) ? %w[aid trick] : %w[trick aid]
    list = [mine["attack"], mine["guard"], mine[role]]
    if (path = ADCompPaths.path_of(tid))
      list << path_prof(path, c["category"])
    elsif ADCompPaths.evolved?(tid)
      list << mine[other]
    end
    list.compact.uniq
  end

  # Every proficiency named is defined, and every one defined is someone's.
  named = ADCompTech::ALL.flat_map { |cid, c| own(cid, c).values } + ACCESS["paths"].values.flat_map(&:values)
  bad = named.uniq - PROFS.keys
  raise YamiMUD::ContentError, "ashen_dominion: unknown companion proficiency #{bad.join(', ')}" unless bad.empty?

  idle = PROFS.keys - named
  raise YamiMUD::ContentError, "ashen_dominion: no companion may practise #{idle.join(', ')}" unless idle.empty?

  def xp_of(api, comp) = (api.engine.companions.send(:cd, comp)["adp"] ||= {})

  def rank_for(xp) = RANKS.rindex { |r| xp.to_f >= r["xp"].to_i } .to_i + 1
  def rank(api, comp, pid) = rank_for(xp_of(api, comp)[pid])
  def rank_name(r) = RANKS[r - 1]["name"]

  # What a use of a technique counts as.
  def tags(t)
    k = t["kind"]
    return %w[mend] if k == "mend"
    return %w[aid] if k == "ultimate" && !ADCompTech.attack?(t)

    [k]
  end

  def covering(api, comp, t)
    tg = tags(t)
    access(api, comp).select { |pid| (Array(PROFS.dig(pid, "covers")) & tg).any? }
  end

  # The improvement a technique gets: each covering proficiency's per-rank
  # value times its ranks above the first, added up.
  def bonus(api, comp, t, key)
    covering(api, comp, t).sum do |pid|
      PROFS.dig(pid, "per_rank", key).to_f * (rank(api, comp, pid) - 1)
    end
  rescue StandardError
    0.0
  end

  # One use: practice in each covering proficiency; its owner hears of a new rank.
  def practise!(api, comp, t)
    xp = xp_of(api, comp)
    list = covering(api, comp, t)
    api.engine.world.mark_dirty(comp) if list.any? # (saved with it)
    list.each do |pid|
      before = rank_for(xp[pid])
      xp[pid] = xp[pid].to_i + 1
      after = rank_for(xp[pid])
      next unless after > before

      owner = api.engine.companions.owner_of(comp)
      line = "{bgreen}#{ADCompTech.name_of(comp)} is now #{rank_name(after)} in #{PROFS.dig(pid, 'name')}.{x}"
      owner.send_text(line) if owner.respond_to?(:send_text)
    end
  end

  # After a use: its cooldown shortened and stamina given back, by its ranks.
  def after_use!(api, comp, t, d)
    if (cut = bonus(api, comp, t, "cooldown")).positive? && (cd = comp.combat_data["cd"]) && cd[d.id.to_s]
      cd[d.id.to_s] = cd[d.id.to_s].to_f - (d["cooldown"].to_f * [cut, 0.5].min)
    end
    if (back = bonus(api, comp, t, "cost")).positive?
      paid = Hash(d["costs"])["stamina"].to_f
      api.rpg.restore(comp, :stamina, (paid * [back, 0.5].min).round(1)) if paid.positive?
    end
  end

  def damage_mult(api, comp, t) = 1.0 + bonus(api, comp, t, "damage")
  def heal_mult(api, comp, t) = 1.0 + bonus(api, comp, t, "heal")
  def control(api, comp, t) = bonus(api, comp, t, "control")
  def shield(api, comp, t) = (bonus(api, comp, t, "shield") / 2).floor

  # The tactics sheet's part: each proficiency, its rank and progress.
  def rows(api, comp)
    xp = xp_of(api, comp)
    lines = ["  {bold}Its proficiencies{x} {dim}(its own; practised by using what each covers){x}"]
    access(api, comp).each do |pid|
      p = PROFS[pid]
      r = rank_for(xp[pid])
      nxt = RANKS[r] ? "#{xp[pid].to_i}/#{RANKS[r]['xp']} uses to #{RANKS[r]['name']}" : "mastered"
      lines << "  #{p['name'].ljust(24)} {dim}#{rank_name(r).ljust(9)}{x} {dim}#{nxt}{x}"
      lines << "      {dim}#{p['description']}{x}"
    end
    lines
  end
end

# -- definitions: each companion's path form and its way there ---------------------------------------------
ADCompPaths::DATA["companions"].each do |cid, pc|
  c = ADCompTech::ALL.fetch(cid)
  pa = pc["path"]
  path = pa["path"]
  pdef = ADCompPaths::PATHS.fetch(path)
  evo = c["evolves"]
  base = c["stats"].merge(evo["stats"])
  innate, own_evo = AD_COMP_PASSIVES["companions"].fetch(cid)
  _ = own_evo
  ult = ADCompTech.path_ult(cid)
  tid = ADCompPaths.template_id(cid, path)
  companion_template tid.to_sym, name: pa["to"], inherits: :"ad_#{cid}", proto: ADCompPaths.proto(cid, path) do
    stats(**ADCompPaths.shifted(base, path).transform_keys(&:to_sym))
    abilities c["abilities"] + [innate, AD_COMP_PASSIVES["roles"].fetch(c["role"]), pdef["passive"]] + ADCompTech.own(cid) + [ult]
    modes((Array(c["modes"]) | Array(pdef["modes"]) | ADCompanionModes::GRANTED))
    props({ civilization: AD_CIV_OF.fetch(cid), role: c["role"], kind: c["kind"], stage: "evolved", path: path })
  end
  companion_evolution :"ad_#{cid}_path_evolution", name: "Becoming #{AD_ARTICLE.(pa['to'])} (#{pdef['name']})", from: ["ad_#{cid}"], to: tid.to_sym,
                                                    requires: { all: [{ level: 10 }, { bond: 30 }] },
                                                    description: "#{pa['change']} #{pdef['name']}: #{pdef['summary']}.",
                                                    grants: [pdef["passive"], ult]
end

# -- when ---------------------------------------------------------------------------------------------------
on_combat_event(:action_completed) do |e|
  act = e[:act] or next
  aid = act.defn.id.to_s
  t = ADCompTech::TECH[aid]
  t = t.merge("id" => aid) if t
  t ||= { "kind" => "mend", "id" => aid, "opts" => {} } if ADCompTech::MENDS.key?(aid)
  next unless t

  comp = e[:actor]
  api = ADHooks.api(comp) or next
  ADCompProf.practise!(api, comp, t)
  ADCompProf.after_use!(api, comp, t, act.defn)
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] companion proficiency: #{err.message}")
end
