# frozen_string_literal: true

# (1.0.14) The who list's Ashen Dominion columns, and staff tools for
# testing: 'max' raises a character to the top of what they have (or of
# everything), 'profset' sets one proficiency. Both are admins' and
# audited. Nothing beyond what was named is raised: what gear or a vehicle
# asks is reported, and raised only with 'meet'.

# -- who --------------------------------------------------------------------------------------------------

who_detail :ad_civilization, order: 10 do
  heading "Civilization"
  text do |char, _viewer, _api|
    civ = ADLib.civ(ADLib.char_civ(char))
    civ && "#{civ['color']}#{civ['name']}{x}"
  end
end

who_detail :ad_mastery, order: 20 do
  heading "Mastery"
  text do |char, _viewer, api|
    ADStaff.best_mastery(api, char)
  end
end

# (1.0.14) 'restore' resets the pack's own cooldowns and timers too, so
# repeated tests (PvP above all) start even.
on(:staff_restored) do |e|
  t = e[:entity]
  next unless t

  if t.is_a?(YamiMUD::Character)
    ADLib.update_state(t) { |st| st.delete("set_cooldowns") } if ADLib.state(t)["set_cooldowns"]
  end
  st = ADSets::STATE[t]
  st&.delete_if { |k, _| k.to_s.start_with?("cd_") }
  ADCompanionModes::LAST.delete(t) if defined?(ADCompanionModes) && ADCompanionModes::LAST.key?(t)
  # a companion's self-repair and reveal timers (its bonuses' record stays)
  if defined?(ADCompanionPassives) && (m = ADCompanionPassives::MEM[t])
    m.delete("repair")
    m.delete("reveal")
  end
end

module ADStaff
  STAGE_AT = [0, 200, 400, 650, 900, 1000].freeze # Novice .. Grandmaster (lib/skills.rb)
  TOP = STAGE_AT.last
  PARTS = %w[proficiencies techniques standing companion mount heirloom gear].freeze
  PART_WORDS = { "proficiencies" => "proficiencies", "proficiency" => "proficiencies", "profs" => "proficiencies", "prof" => "proficiencies",
                 "techniques" => "techniques", "technique" => "techniques", "techs" => "techniques", "skills" => "techniques",
                 "standing" => "standing", "reputation" => "standing", "rep" => "standing",
                 "companion" => "companion", "companions" => "companion", "pet" => "companion", "comp" => "companion",
                 "mount" => "mount", "vehicle" => "mount", "mounts" => "mount",
                 "heirloom" => "heirloom", "heir" => "heirloom", "gear" => "gear", "set" => "gear", "equipment" => "gear",
                 "everything" => :all }.freeze
  DEFAULT_MOUNT = "hover_skiff"

  module_function

  def rpg(api) = api.rpg

  # The proficiency a character is furthest in ("Hacking (Grandmaster)").
  def best_mastery(api, c)
    best = ADLib::PROFS.keys.filter_map do |pid|
      sk = ADLib.skill_of(pid)
      next unless api.rpg.learned_skill?(c, sk)

      v = api.rpg.skill_value(c, sk, :natural).to_f
      v.positive? ? [v, pid] : nil
    end.max_by { |v, pid| [v, -ADLib::PROFS.keys.index(pid)] }
    return nil unless best

    "#{ADTech.prof_name(best[1])} (#{stage_of(best[0])})"
  end

  def stage_of(v) = ADTechGen::STAGES[STAGE_AT.rindex { |t| v.to_f + 1e-9 >= t }.to_i]

  def player!(ctx, word)
    w = word.to_s.strip.downcase
    ctx.fail!("Whom? 'max <player> ...'") if w.empty?
    return ctx.actor if %w[me self].include?(w)

    ctx.world.character(w) || ctx.world.players.find { |c| c.name.downcase.start_with?(w) } ||
      ctx.fail!("No player called #{word} is online.")
  end

  # Their own proficiencies: those they have learned, and those chosen at creation.
  def own(api, c)
    chosen = Array(ADLib.state(c)["proficiencies"])
    learned = ADLib::PROFS.keys.select { |pid| api.rpg.learned_skill?(c, ADLib.skill_of(pid)) }
    (chosen + learned).uniq & ADLib::PROFS.keys
  end

  def raise_skill!(api, c, sid, value)
    sid = sid.to_s
    api.rpg.learn_skill(c, sid, force: true) unless api.rpg.learned_skill?(c, sid)
    base = api.rpg.block(c)&.base(sid).to_f
    api.rpg.set_base(c, sid.to_sym, value) if base < value
  end

  # -- parts ------------------------------------------------------------------------------------------------

  def proficiencies!(api, c, profs)
    profs.map { |pid| ADLib.skill_of(pid) }.uniq.each { |sid| raise_skill!(api, c, sid, TOP) }
    "#{profs.size} proficienc#{profs.size == 1 ? 'y' : 'ies'} at Grandmaster"
  end

  def stage_met?(api, c, combined)
    combined.all? do |pid, stage|
      sk = ADLib.skill_of(pid)
      api.rpg.learned_skill?(c, sk) && api.rpg.skill_value(c, sk, :natural).to_f + 1e-9 >= STAGE_AT[stage.to_i.clamp(1, 6) - 1]
    end
  end

  def techniques!(api, c, profs)
    n = 0
    learn = lambda do |id|
      next if api.rpg.technique_known?(c, id)

      api.rpg.learn_technique(c, id, force: true)
      n += 1
    end
    profs.each { |pid| ADLib.abilities(pid).each { |a| learn.(a["id"]) } }
    # combined and synchronized techniques whose stages they have reached
    ADLib::COMBINED.merge(ADLib::SYNC).each_value { |a| learn.(a["id"]) if stage_met?(api, c, Hash(a["combined"])) }
    "#{n} technique#{'s' unless n == 1} learned"
  end

  def standing!(api, c)
    civ = ADLib.civ(ADLib.char_civ(c)) or return "no civilization, so no standing"
    fac = civ["faction"]
    top = 1000
    if api.engine.gameplay
      api.engine.gameplay.factions.set(c, fac, top)
    else
      c.adjust_reputation(fac, top - c.standing(fac))
    end
    "standing #{c.standing(fac)} with #{civ['name']}"
  end

  def companion!(api, c, form)
    cs = api.engine.companions
    list = cs.companions_of(c)
    return "no companion" if list.empty?

    cp = defined?(ADCompProf) ? ADCompProf : nil
    notes = list.map do |comp|
      d = cs.cd(comp)
      d["lvl"] = cs.level_cap(comp)
      d["xp"] = 0
      cs.change_bond(comp, 100 - cs.bond(comp), :admin)
      cs.auto_learn(comp)
      evolved = ""
      unless api.engine.companions.defs.evolutions_from(d["t"]).empty?
        if comp.room&.equal?(c.room)
          begin
            cs.evolve!(c, comp, form)
            evolved = ", evolved"
          rescue YamiMUD::ValidationError => e
            evolved = " (not evolved: #{e.message.sub(/\.\z/, '')})"
          end
        else
          evolved = " (not evolved: it must be with them)"
        end
      end
      comp = api.engine.world.find(comp.id) || comp
      if cp
        top = cp::RANKS.last["xp"].to_i
        cp.access(api, comp).each { |pid| cp.xp_of(api, comp)[pid] = top }
      end
      ADCompanionPassives.settle!(api, comp) if defined?(ADCompanionPassives)
      cs.auto_learn(comp)
      max = api.rpg.resource_max(comp, :health)
      api.rpg.set_resource(comp, :health, max) if max
      api.engine.world.mark_dirty(comp)
      "#{comp.name} level #{cs.level(comp)}, bond #{cs.bond(comp).round}#{evolved}"
    end
    notes.join("; ")
  end

  def vehicle_key(word)
    w = word.to_s.downcase.strip.tr(" ", "_")
    return DEFAULT_MOUNT if w.empty?

    keys = ADVehicleData.keys
    keys.find { |k| k == w } || keys.find { |k| ADVehicleData[k]["name"].to_s.downcase.sub(/\A(an?|the) /, "").tr(" ", "_") == w } ||
      keys.find { |k| k.include?(w) || Array(ADVehicleData[k]["keywords"]).include?(w) }
  end

  def mount!(api, c, word, by, meet)
    key = vehicle_key(word) or return "no vehicle called #{word} (try: #{ADVehicleData.keys.map { |k| k.tr('_', ' ') }.join(', ')})"
    spec = ADVehicleData[key]
    short = []
    Array(spec.dig("requires", "control")).each do |r|
      m = r.to_s.match(/\Askill:([a-z_]+)>=(\d+)\z/) or next
      have = api.rpg.learned_skill?(c, m[1]) ? api.rpg.skill_value(c, m[1], :natural).to_f : 0.0
      next if have + 1e-9 >= m[2].to_i

      name = api.rpg.defs.find_skill(m[1])&.name || m[1]
      if meet
        raise_skill!(api, c, m[1], m[2].to_i)
        short << "raised #{name} to #{stage_of(m[2].to_i)}"
      else
        short << "needs #{name} #{stage_of(m[2].to_i)} to drive it"
      end
    end
    note = short.empty? ? "" : " (#{short.join('; ')})"
    vs = api.engine.vehicles
    proto = "ad_catalog:#{key}"
    have = vs.vehicles.find { |v| v.respond_to?(:proto_id) && v.proto_id == proto && vs.owner?(c, v) }
    return "already owns #{have.name}#{note}" if have

    v = api.engine.world.spawn(proto, into: c.room, spawned_by: "staff:#{by.name}")
    vs.set_owner(v, c, by: by, force: true)
    "#{v.name} (theirs, here)#{note}"
  end

  # Every advancement track the item can take, at its highest level.
  def max_item!(api, item)
    g = api.gear
    tracks = g.tracks_for(item)
    g.change_item(item) do |data|
      enh = (data["enh"] ||= {})
      tracks.each { |t| enh[t.id.to_s] = g.track_max(t) }
    end
    tracks.size
  end

  def heirloom!(api, c)
    hs = c.items.select { |i| Array(api.gear.view(i).tags).include?("heirloom") }
    return "no heirloom" if hs.empty?

    hs.each { |h| max_item!(api, h) }
    api.gear.inventory_changed(c)
    hs.map(&:name).join(", ") + " at its fullest"
  end

  # Raises what a requirement asks (proficiencies, statistics, standing),
  # never lowers anything.
  def satisfy!(api, c, cond, raised = [])
    return raised unless cond.is_a?(Hash)
    return raised if YamiMUD::Gear::Conditions.met?(api.engine, c, cond)

    cond.each do |k, v|
      case k.to_s
      when "all" then Array(v).each { |x| satisfy!(api, c, x, raised) }
      when "any"
        opts = Array(v)
        satisfy!(api, c, opts.first, raised) unless opts.any? { |x| YamiMUD::Gear::Conditions.met?(api.engine, c, x) }
      when "skill"
        want = v.is_a?(Hash) ? v : { v.to_s => cond["min"] || 0 }
        want.each do |sid, min|
          st = api.rpg.defs.find_skill(sid) or next
          need = api.rpg.skill_at(st, min || 0).to_f
          next if api.rpg.learned_skill?(c, st.id) && api.rpg.skill_value(c, st.id, :natural).to_f + 1e-9 >= need

          raise_skill!(api, c, st.id, need)
          raised << "#{st.name} #{min}"
        end
      when "stat"
        next unless cond["min"]

        base = api.rpg.block(c)&.base(v.to_s).to_f
        have = api.rpg.value(c, v.to_s, :natural).to_f
        if have < cond["min"].to_f
          api.rpg.set_base(c, v.to_sym, base + (cond["min"].to_f - have))
          raised << "#{v.to_s.tr('_', ' ')} #{cond['min']}"
        end
      when "faction", "reputation"
        min = (cond["min"] || 1).to_i
        if c.standing(v) < min
          c.adjust_reputation(v, min - c.standing(v))
          raised << "standing #{min}"
        end
      end
    end
    raised
  end

  # The skills a requirement names, anywhere in it.
  def req_skills(cond)
    case cond
    when Array then cond.flat_map { |x| req_skills(x) }
    when Hash
      cond.flat_map do |k, v|
        if k.to_s == "skill" then v.is_a?(Hash) ? v.keys.map(&:to_s) : [v.to_s]
        else req_skills(v)
        end
      end
    else []
    end
  end

  def set_key(api, c, word)
    sets = ADSets::SETS
    if word && !word.empty?
      w = word.downcase.tr(" ", "_")
      return sets.keys.find { |k| k == w } || sets.keys.find { |k| sets[k]["name"].downcase.tr(" ", "_").start_with?(w) }
    end
    civ = ADLib.char_civ(c)
    mine = sets.select { |_, s| s["civilization"] == civ }
    mine = sets if mine.empty?
    have = own(api, c).map { |pid| ADLib.skill_of(pid) }
    # the set whose pieces ask most for what they already know
    mine.keys.max_by do |k|
      asks = mine[k]["pieces"].flat_map do |p|
        req_skills(ADSets.protos(p).filter_map { |pr| api.engine.world.prototype(pr)&.data&.dig("gear", "requires") }.first)
      end
      [(asks & have).size, -mine.keys.index(k)]
    end
  end

  # What a requirement asks that they lack, in words ("Pistol Mastery
  # Apprentice"), raising nothing.
  def unmet(api, c, cond, out = [])
    return out unless cond.is_a?(Hash)
    return out if YamiMUD::Gear::Conditions.met?(api.engine, c, cond)

    cond.each do |k, v|
      case k.to_s
      when "all" then Array(v).each { |x| unmet(api, c, x, out) }
      when "any" then out << Array(v).map { |x| unmet(api, c, x).join(' and ') }.reject(&:empty?).join(" or ")
      when "skill"
        (v.is_a?(Hash) ? v : { v.to_s => cond["min"] || 0 }).each do |sid, min|
          st = api.rpg.defs.find_skill(sid) or next
          need = api.rpg.skill_at(st, min || 0).to_f
          have = api.rpg.learned_skill?(c, st.id) ? api.rpg.skill_value(c, st.id, :natural).to_f : 0.0
          out << "#{st.name} #{min}" if have + 1e-9 < need
        end
      when "stat" then out << "#{v.to_s.tr('_', ' ')} #{cond['min']}" if cond["min"]
      when "faction", "reputation" then out << "standing #{cond['min'] || 1}"
      end
    end
    out
  end

  def gear!(api, c, word, by, meet)
    key = set_key(api, c, word) or return "no set called #{word}"
    set = ADSets::SETS[key]
    g = api.gear
    # what they wear now goes into their pack (heirlooms stay on)
    g.worn_items(c).each_key { |i| g.unequip(c, i, by: by) unless Array(g.view(i).tags).include?("heirloom") }
    problems = []
    raised = []
    lacking = []
    set["pieces"].each do |p|
      proto = ADSets.protos(p).first
      it = c.items.find { |i| i.proto_id == proto } || api.engine.world.spawn(proto, into: c)
      max_item!(api, it)
      if meet
        satisfy!(api, c, g.view(it).requires, raised)
      else
        lacking.concat(unmet(api, c, g.view(it).requires))
      end
      begin
        g.equip(c, it, force: true, by: by)
      rescue YamiMUD::ValidationError => e
        problems << "#{it.name}: #{e.message}"
      end
    end
    g.inventory_changed(c)
    text = "#{set['name']} set, ascended and worn"
    text += " (raised to wear it: #{raised.uniq.join(', ')})" unless raised.empty?
    text += " (worn, but it asks for what they lack: #{lacking.uniq.join(', ')}; 'meet' raises it)" unless lacking.empty?
    text += " (#{problems.join('; ')})" unless problems.empty?
    text
  end
end

ADVehicleData = ADLib.load("vehicles").freeze

command "max", capability: "admin", category: "admin", abbrev: false,
               usage: "max <player> [own|all] [proficiencies techniques standing companion mount heirloom gear] [set=<name>] [form=<name>] [mount=<name>] [meet]",
               help: "Staff testing: raise a character to the top (audited). 'own' (the default) raises the proficiencies they have; 'all' every one." do |ctx|
  api = ctx.api
  words = ctx.args.to_s.strip.split(/\s+/)
  target = ADStaff.player!(ctx, words.shift)
  YamiMUD::Commands::Builtin::StaffAccess.entity!(ctx, target, target.name)
  opts = {}
  words = words.reject { |w| (m = w.match(/\A(set|form|mount)=(.+)\z/i)) && (opts[m[1].downcase] = m[2].tr("_", " ")) }
  # (1.0.14) nothing is raised to meet what gear or a vehicle asks unless
  # 'meet' says so: a balance test keeps exactly the build it was given
  meet = !words.delete("meet").nil?
  scope = words.delete("all") ? :all : (words.delete("own") && :own) || :own
  parts = words.map { |w| ADStaff::PART_WORDS[w.downcase] || ctx.fail!("I don't know '#{w}'. Parts: #{ADStaff::PARTS.join(', ')}.") }
  parts = ADStaff::PARTS if parts.empty? || parts.include?(:all)
  parts |= ["mount"] if opts["mount"]
  parts |= ["gear"] if opts["set"]
  parts |= ["companion"] if opts["form"]
  profs = scope == :all ? ADLib::PROFS.keys : ADStaff.own(api, target)
  ctx.fail!("#{target.name} has no proficiencies yet: 'max #{target.name} all' raises every one.") if profs.empty? && (parts & %w[proficiencies techniques]).any?

  done = []
  ADStaff::PARTS.each do |part|
    next unless parts.include?(part)

    done << case part
            when "proficiencies" then ADStaff.proficiencies!(api, target, profs)
            when "techniques" then ADStaff.techniques!(api, target, profs)
            when "standing" then ADStaff.standing!(api, target)
            when "companion" then ADStaff.companion!(api, target, opts["form"])
            when "mount" then ADStaff.mount!(api, target, opts["mount"], ctx.actor, meet)
            when "heirloom" then ADStaff.heirloom!(api, target)
            when "gear" then ADStaff.gear!(api, target, opts["set"], ctx.actor, meet)
            end
  end
  ctx.world.mark_dirty(target)
  YamiMUD::Log.audit("MAX #{target.name} #{scope}#{meet ? ' meet' : ''} #{parts.join(',')} #{opts.map { |k, v| "#{k}=#{v}" }.join(' ')} by #{ctx.account&.name || 'system'} (#{ctx.role})".strip)
  target.send_text("{bgreen}Staff raised you: #{parts.join(', ')}.{x}") unless target.equal?(ctx.actor)
  ctx.reply((["{bold}#{target.name}{x} (#{scope == :all ? 'every proficiency' : 'their own proficiencies'}):"] + done.map { |d| "  #{d}" }).join("\n"))
end

command "profset", capability: "admin", category: "admin", abbrev: false,
                   usage: "profset <player> <proficiency> <Novice|Apprentice|Adept|Expert|Master|Grandmaster|0-1000>",
                   help: "Staff testing: set one proficiency's mastery (audited). Techniques are not taught: 'max <player> techniques' does that." do |ctx|
  api = ctx.api
  words = ctx.args.to_s.strip.split(/\s+/)
  ctx.fail!("Usage: profset <player> <proficiency> <stage or 0-1000>") if words.size < 3
  target = ADStaff.player!(ctx, words.shift)
  YamiMUD::Commands::Builtin::StaffAccess.entity!(ctx, target, target.name)
  level = words.pop
  pid = ADMastery.find(words.join(" ")) or ctx.fail!("No proficiency called '#{words.join(' ')}'.")
  value = if level.match?(/\A\d+\z/)
            level.to_i.clamp(0, ADStaff::TOP)
          else
            i = ADTechGen::STAGES.index { |s| s.downcase.start_with?(level.downcase) } or ctx.fail!("A stage (Novice to Grandmaster) or a number from 0 to 1000.")
            ADStaff::STAGE_AT[i]
          end
  sid = ADLib.skill_of(pid)
  api.rpg.learn_skill(target, sid, force: true) unless api.rpg.learned_skill?(target, sid)
  api.rpg.set_base(target, sid.to_sym, value)
  ctx.world.mark_dirty(target)
  YamiMUD::Log.audit("PROFSET #{target.name} #{pid}=#{value} by #{ctx.account&.name || 'system'} (#{ctx.role})")
  ctx.reply("#{target.name}: #{ADTech.prof_name(pid)} #{ADStaff.stage_of(value)} (#{value}/#{ADStaff::TOP}).")
end
