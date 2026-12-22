# frozen_string_literal: true

# (1.0.13) What companion passives do beyond the companion's own statistics
# (data/companion_passives.yml; the passives themselves are companion
# abilities, lib/companions.rb).
#
# A sweep every few seconds looks at each player online and the companions
# with them (active, alive, in the same room):
#   - owner statistics: per statistic the best one companion gives, never a
#     sum, capped (settings companion_passives); transient, never saved, and
#     gone as soon as the companion isn't with its owner;
#   - restoring the owner's resources: the best one, capped;
#   - survival protection for the owner: per kind the best one, capped
#     (lib/survival.rb adds it to gear's);
#   - a companion's own regeneration and repair (repair waits between uses);
#   - spotting the hidden (waits between uses);
#   - bond growing while together.
# None of it triggers anything else, and nothing in it can stack across
# companions, so several companions never add up.
#
# Migration: companions owned before 1.0.13 get their innate passive, a
# trait, their evolution's passive if they already evolved, and any role
# passive their bond already earned, at their owner's next login.

module ADCompanionPassives
  module_function

  DATA = AD_COMP_PASSIVES
  DEFS = DATA["passives"].freeze
  SET = Hash(ADLib.setting(:companion_passives)).freeze
  SOURCE = "ad_companion_passive"
  SKILLS = ->(api, stat) { api.rpg.defs.skill(stat.to_s) ? true : false }
  # the companion's data id: "ad_bulwark_hound" and "ad_bulwark_hound_evolved" are "bulwark_hound"
  # (and a path form, "ad_bulwark_hound_evolved_skirmisher")
  def base_id(tid) = tid.to_s.sub(/\Aad_/, "").sub(/_evolved(_[a-z]+)?\z/, "")

  # Per-entity memory (cooldowns, the owner's current bonuses): kept while
  # the entity lives, never saved.
  MEM = ObjectSpace::WeakKeyMap.new
  def mem(e) = (MEM[e] ||= {})

  def known(api, comp)
    Array(api.engine.companions.send(:cd, comp)["ab"]).select { |id| DEFS.key?(id) }
  rescue StandardError
    []
  end

  def passives(api, comp) = known(api, comp).map { |id| DEFS[id].merge("id" => id) }

  # Active, alive and beside its owner.
  def with_owner(api, owner)
    cs = api.engine.companions
    cs.active_companions(owner).select do |c|
      c.world && c.room && owner.room && c.room.equal?(owner.room) && api.engine.combat.alive?(c)
    end
  rescue StandardError
    []
  end

  # What the owner gets from companions now: the best of each, capped.
  def owner_effects(api, owner)
    stats = Hash.new(0.0)
    restore = Hash.new(0.0)
    protect = Hash.new(0.0)
    with_owner(api, owner).each do |c|
      passives(api, c).each do |p|
        Array(p["owner"]).each { |stat, v| stats[stat.to_s] = [stats[stat.to_s], v.to_f].max }
        if (r = p["restore"])
          restore[r[0].to_s] = [restore[r[0].to_s], r[1].to_f].max
        end
        Hash(p["protect"]).each { |k, v| protect[k.to_s] = [protect[k.to_s], v.to_f].max }
      end
    end
    stat_cap = SET["owner_cap"].to_f
    skill_cap = SET["skill_cap"].to_f
    stats = stats.to_h { |k, v| [k, [v, SKILLS.(api, k) ? skill_cap : stat_cap].min] }
    restore = restore.to_h { |k, v| [k, [v, SET["restore_cap"].to_f].min] }
    protect = protect.to_h { |k, v| [k, [v, SET["protect_cap"].to_f].min] }
    { "stats" => stats, "restore" => restore, "protect" => protect }
  end

  # Survival protection from companions with their owner (lib/survival.rb).
  def protection(entity) = Hash(mem(entity)["protect"])

  # Brings the owner's modifiers in line with what their companions give now.
  def apply_owner!(api, owner, stats)
    m = mem(owner)
    return if m["stats"] == stats

    api.rpg.remove_modifiers(owner, source: SOURCE)
    stats.each do |stat, v|
      next unless v.positive?

      api.rpg.apply_modifier(owner, target: "stat", stat: stat, op: "add", value: v, source: SOURCE, category: "companion",
                                    persistence: "transient")
    rescue YamiMUD::ValidationError => e
      YamiMUD::Log.warn("[ashen_dominion] companion passive #{stat}: #{e.message}")
    end
    m["stats"] = stats
  end

  def sweep!(api, owner)
    fx = owner_effects(api, owner)
    apply_owner!(api, owner, fx["stats"])
    mem(owner)["protect"] = fx["protect"]
    every = SET["sweep"].to_f
    fx["restore"].each do |res, n|
      next unless api.rpg.resource_max(owner, res.to_sym).to_f.positive?

      api.rpg.restore(owner, res.to_sym, n)
    rescue StandardError
      nil
    end
    now = ADTech.now(api)
    with_owner(api, owner).each do |c|
      cm = mem(c)
      # its own regeneration: all of its passives' together (a trait may add
      # to its innate), capped
      regen = passives(api, c).sum { |p| p["regen"].to_f }
      api.rpg.restore(c, :health, [regen, SET["regen_cap"].to_f].min) if regen.positive?
      passives(api, c).each do |p|
        if p["repair"] && (cm["repair"].to_f <= now)
          max = api.rpg.resource_max(c, :health).to_f
          if max.positive? && api.rpg.resource_value(c, :health).to_f < max / 2
            api.rpg.restore(c, :health, max * p["repair"].to_f / 100.0)
            cm["repair"] = now + SET["repair_every"].to_f
            owner.send_text("{cyan}#{c.name.to_s.sub(/\A./, &:upcase)} repairs itself.{x}")
          end
        end
        if p["reveal"] && (cm["reveal"].to_f <= now)
          n = reveal!(api, c, owner)
          cm["reveal"] = now + SET["reveal_every"].to_f if n.positive?
        end
        if p["bond"] && every.positive?
          api.engine.companions.change_bond(c, p["bond"].to_f * every / 3600.0, "passive", quiet: true)
        end
      end
    end
  end

  # The hidden near its owner, uncovered (only those not on the owner's side).
  def reveal!(api, comp, owner)
    room = owner.room or return 0
    combat = api.engine.combat
    n = 0
    room.characters.chain(room.npcs).each do |o|
      next if o.equal?(owner) || o.equal?(comp) || ADTech.allies(api, owner).include?(o)
      next if api.engine.companions.respond_to?(:owner_of) && api.engine.companions.owner_of(o).equal?(owner)
      next unless combat.states(o).key?("hidden")

      combat.clear_state(o, "hidden")
      o.send_text("{yellow}#{comp.name.to_s.sub(/\A./, &:upcase)} gives you away.{x}") if o.respond_to?(:send_text)
      n += 1
    end
    owner.send_text("{yellow}#{comp.name.to_s.sub(/\A./, &:upcase)} spots #{n == 1 ? 'someone hiding' : "#{n} hiding"}.{x}") if n.positive?
    n
  end

  # A companion's trait: one from its category's pool, chosen by the
  # companion itself (its id), so it is the same every time.
  def trait_for(api, comp)
    t = api.engine.companions.template_of(comp) or return nil
    pool = Array(DATA.dig("pools", t["category"].to_s))
    return nil if pool.empty?

    pool[Digest::SHA256.hexdigest("trait|#{comp.id}")[0, 8].to_i(16) % pool.size]
  end

  # Everything a companion should have and may not yet: its innate passive,
  # its trait, its evolution's passive and ultimate (if it evolved), and
  # whatever its level and bond have earned. Idempotent.
  def settle!(api, comp)
    cs = api.engine.companions
    tid = cs.send(:cd, comp)["t"].to_s
    pair = DATA.dig("companions", base_id(tid)) or return
    innate, evo = pair
    cs.learn_quietly(comp, innate)
    (t = trait_for(api, comp)) && cs.learn_quietly(comp, t)
    if tid.end_with?("_evolved")
      cs.learn_quietly(comp, evo)
      # (phase 3b) and its ultimate
      ult = ADCompTech.id(base_id(tid), "ultimate")
      cs.learn_quietly(comp, ult) if ADCompTech::TECH.key?(ult)
    elsif (path = ADCompPaths.path_of(tid))
      # (phase 3c) a path form: the path's passive and ultimate
      cs.learn_quietly(comp, ADCompPaths::PATHS.dig(path, "passive"))
      cs.learn_quietly(comp, ADCompTech.path_ult(base_id(tid)))
    end
    refit_look!(api, comp)
    cs.auto_learn(comp) # (its techniques by level and bond, too)
  rescue StandardError => e
    YamiMUD::Log.warn("[ashen_dominion] companion passives for #{comp&.id}: #{e.message}")
  end

  # (phase 3c) A companion that evolved before its form had a look of its
  # own takes it on: its prototype, and its name, description and keywords
  # unless its owner renamed it. Nothing else about it changes.
  def refit_look!(api, comp)
    cs = api.engine.companions
    t = cs.template_of(comp) or return
    want = t["proto"].to_s
    return if want.empty? || !comp.respond_to?(:proto_id=) || comp.proto_id == want

    p = api.engine.world.prototype(want) or return
    comp.proto_id = want
    unless cs.send(:cd, comp)["nm"]
      comp.name = p["name"] || comp.name
      comp.description = p["description"] || comp.description
      comp.keywords = Array(p["keywords"]) unless Array(p["keywords"]).empty?
    end
    api.engine.world.mark_dirty(comp)
  end

  def settle_all!(api, owner)
    api.engine.companions.companions_of(owner).each { |c| settle!(api, c) }
  end
end

# -- when -------------------------------------------------------------------------------------------------
every(ADCompanionPassives::SET["sweep"].to_f.clamp(1, 60), name: "ashen dominion companion passives") do |api|
  api.engine.world.players.each do |owner|
    ADCompanionPassives.sweep!(api, owner)
  rescue StandardError => e
    YamiMUD::Log.warn("[ashen_dominion] companion passives: #{e.message}")
  end
end

on(:character_login) do |e|
  c = e[:character] or next
  api = ADHooks.api(c) or next
  ADCompanionPassives.settle_all!(api, c)
  ADCompanionPassives.sweep!(api, c)
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] companion passives at login: #{err.message}")
end

%i[companion_acquired companion_hatched companion_tamed companion_evolved companion_bond_threshold_reached companion_transferred].each do |ev|
  on(ev) do |e|
    comp = e[:companion] or next
    api = ADHooks.api(e[:owner] || comp) or next
    ADCompanionPassives.settle!(api, comp)
  rescue StandardError => err
    YamiMUD::Log.warn("[ashen_dominion] companion passives (#{ev}): #{err.message}")
  end
end

# A companion that leaves its owner's side takes its gifts with it at once
# (not only at the next sweep).
%i[companion_dismissed companion_defeated companion_released].each do |ev|
  on(ev) do |e|
    owner = e[:owner] or next
    next unless owner.is_a?(YamiMUD::Character)

    api = ADHooks.api(owner) or next
    ADCompanionPassives.sweep!(api, owner)
  rescue StandardError => err
    YamiMUD::Log.warn("[ashen_dominion] companion passives (#{ev}): #{err.message}")
  end
end

# -- 'passives': yours, and your companions' ------------------------------------------------------------
module ADPassiveSheet
  module_function

  STAT_WORDS = { "strength" => "Strength", "speed" => "Speed", "durability" => "Durability", "reflexes" => "Reflexes",
                 "perception" => "Perception", "energy_control" => "Energy Control", "ability_output" => "Ability Output",
                 "intelligence" => "Intelligence" }.freeze
  PROTECT_WORDS = { "heat" => "heat", "sand" => "sand", "toxic" => "fumes", "aether" => "aether" }.freeze

  def stat_name(api, id) = STAT_WORDS[id.to_s] || api.rpg.defs.skill(id.to_s)&.name || id.to_s.tr("_", " ")
  def signed(v) = v.to_f.positive? ? "+#{v.to_s.sub(/\.0\z/, '')}" : v.to_s.sub(/\.0\z/, "")

  # What a passive does, in words.
  def effects(api, p)
    out = []
    out << "it gains #{Array(p['mods']).map { |s, v| "#{signed(v)} #{stat_name(api, s)}" }.join(', ')}" if p["mods"]
    out << "you gain #{Array(p['owner']).map { |s, v| "#{signed(v)} #{stat_name(api, s)}" }.join(', ')} while it is with you" if p["owner"]
    out << "it heals #{p['regen']} every few seconds" if p["regen"]
    out << "it repairs #{p['repair']}% of itself when badly hurt (then waits)" if p["repair"]
    out << "you regain #{p['restore'][1]} #{p['restore'][0]} every few seconds" if p["restore"]
    out << "shelters you from #{Hash(p['protect']).map { |k, v| "#{PROTECT_WORDS[k] || k} (#{v}%)" }.join(', ')}" if p["protect"]
    out << "spots the hidden near you" if p["reveal"]
    out << "your bond grows faster" if p["bond"]
    out.join("; ").sub(/\A./, &:upcase)
  end

  def row(api, p, how, have)
    mark = have ? "{bgreen}[x]{x}" : "{dim} - {x}"
    "  #{mark} #{have ? '' : '{dim}'}#{p['name']}{x} {dim}(#{p['kind']}, #{how}){x}\n        #{p['description']} #{'{dim}' unless have}#{effects(api, p)}.{x}"
  end

  def companion(api, owner, comp)
    cs = api.engine.companions
    m = ADCompanionPassives
    tid = cs.send(:cd, comp)["t"].to_s
    cid = m.base_id(tid)
    innate, evo = m::DATA.dig("companions", cid)
    return [] unless innate

    have = m.known(api, comp)
    t = cs.template_of(comp)
    role = m::DATA.dig("roles", t&.dig("props", "role").to_s)
    l4 = Array(t&.[]("abilities")).find { |a| cs.defs.ability(a)&.[]("kind") == "passive" && !a.to_s.start_with?("ad_cp") }
    evolved_to = api.engine.companions.defs.evolutions_from("ad_#{cid}").first&.[]("to")
    evo_name = cs.defs.template(evolved_to)&.name if evolved_to
    trait = m.trait_for(api, comp)
    status = cs.status(comp)
    together = m.with_owner(api, owner).include?(comp)
    lines = ["", "{bwhite}#{comp.name.to_s.sub(/\A./, &:upcase)}{x} {dim}(#{status}#{together ? ', with you' : ''}; level #{cs.level(comp)}, bond #{cs.bond(comp).round}){x}"]
    lines << row(api, m::DEFS[innate], "innate", have.include?(innate))
    lines << row(api, m::DEFS[trait], "its trait", have.include?(trait)) if trait
    if l4 && (a = cs.defs.ability(l4))
      ok = Array(cs.send(:cd, comp)["ab"]).include?(l4)
      mods = Array(a["mods"]).map { |x| "#{signed(x['value'])} #{stat_name(api, x['stat'])}" }.join(", ")
      lines << "  #{ok ? '{bgreen}[x]{x}' : '{dim} - {x}'} #{ok ? '' : '{dim}'}#{a.name}{x} {dim}(level 4){x}\n        #{ok ? '' : '{dim}'}It gains #{mods}.{x}"
    end
    lines << row(api, m::DEFS[role], "bond 50", have.include?(role)) if role
    lines << row(api, m::DEFS[evo], evo_name ? "when it becomes a #{evo_name}" : "evolution", have.include?(evo)) if evo
    lines
  end

  def sheet(api, me, word = nil)
    cs = api.engine.companions
    lines = []
    unless word
      mine = ADPassives.all(me)
      lines << "{bold}Your passives{x} {dim}(born with them; companions' passives never take their place){x}"
      mine.each { |p| lines << "  {bgreen}[x]{x} #{p['name']} {dim}(#{p['rarity']}){x}\n        #{p['description']}" }
      lines << "  {dim}none{x}" if mine.empty?
    end
    comps = cs.companions_of(me)
    comps = comps.select { |c| c.name.to_s.downcase.include?(word.downcase) || c.keywords.any? { |k| k.casecmp?(word) } } if word
    return "You have no companion called #{word}." if word && comps.empty?

    unless comps.empty?
      lines << "" << "{bold}Your companions' passives{x} {dim}(innate from the start; a trait of its own; earned by level, bond and evolution){x}"
      comps.each { |c| lines.concat(companion(api, me, c)) }
      fx = ADCompanionPassives.owner_effects(api, me)
      gains = fx["stats"].map { |s, v| "#{signed(v)} #{stat_name(api, s)}" } +
              fx["restore"].map { |r, v| "#{v.to_s.sub(/\.0\z/, '')} #{r} every few seconds" } +
              fx["protect"].map { |k, v| "#{v.to_i}% #{PROTECT_WORDS[k] || k} shelter" }
      lines << "" << (gains.empty? ? "{dim}No companion is with you to lend you anything now.{x}" : "{bcyan}From your companions now:{x} #{gains.join(', ')} {dim}(the best of them, never added together){x}")
    end
    lines.join("\n")
  end
end

command "passives", category: "ashen dominion", usage: "passives [companion]",
                    help: "Your own passives, and your companions': innate, trait, level, bond and evolution, what each does and what they lend you now." do |ctx|
  ctx.reply(ADPassiveSheet.sheet(ctx.api, ctx.actor, ctx.args.to_s.strip.empty? ? nil : ctx.args.to_s.strip))
end

# (1.0.13) players see a companion's bonus by its passive and companion
# ("+1 from Thick Hide (your bulwark hound)"), never "ad_companion_passive"
modifier_source_label(:ad_companion_passive) do |_source, _mod_id, entity, api|
  names = ADCompanionPassives.with_owner(api, entity).flat_map do |c|
    ADCompanionPassives.passives(api, c).select { |p| Array(p["owner"]).any? }.map { |p| "#{p['name']} (#{ADSync.cname(c)})" }
  end
  names.empty? ? "your companion" : names.uniq.join(", ")
end
