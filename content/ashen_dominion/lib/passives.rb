# frozen_string_literal: true

# Passives (data/passives.yml): rolled for each new character from the pool
# their starting proficiencies open (1.0.12: two, each with its own rarity
# roll; lib/creation.rb and data/settings.yml `creation`).
#
# A character's passives are kept in their state as `passives` (a list of
# ids; `passive` is the first, as characters made before 1.0.12 have it).
# Each passive's statistic and resource modifiers are permanent modifiers
# of category "passive" (source "ad_passive", id "ad_passive.<passive>.<n>"),
# so the statistics library stacks and shows them like any other and two
# passives never share a modifier. Survival protection, experience boosts
# and flags are read from the passives when needed and combined: the same
# kind of bonus adds up to `passives.limits`. Legendary passives each have
# a mechanic of their own, below; holding two changes neither.

module ADPassives
  RARITIES = %w[legendary rare common].freeze
  BY_ID = ADLib::PASSIVES.flat_map { |rarity, list| Array(list).map { |p| [p["id"], p.merge("rarity" => rarity)] } }.to_h.freeze
  SOURCE = "ad_passive"
  SURVIVAL_LIMITS = { "heat" => "protection", "sand" => "protection", "toxic" => "protection", "aether" => "protection",
                      "hydration_decay" => "hydration_decay" }.freeze

  module_function

  def get(id) = BY_ID[id.to_s]

  # A character's passives as rolled: the list (or, before 1.0.12, the one).
  # With `allow_duplicate_passives` a passive can be in it twice: the
  # record keeps both rolls.
  def ids_of(entity)
    st = ADLib.state(entity)
    list = Array(st["passives"]).map(&:to_s)
    list = [st["passive"].to_s] if list.empty? && st["passive"]
    list
  end

  # The passives a character has, each once: a passive rolled twice has its
  # effect once (never doubled modifiers or bonuses).
  def all(entity) = ids_of(entity).uniq.filter_map { |id| get(id) }

  # How many times each was rolled (1 unless duplicates are allowed).
  def times(entity) = ids_of(entity).tally
  def of(entity) = all(entity).first

  def unique?(entity, mechanic) = all(entity).any? { |p| p["unique"].to_s == mechanic.to_s }

  # Survival bonuses of all the passives, added up to the limits.
  def survival(entity)
    out = Hash.new(0.0)
    all(entity).each { |p| Hash(p["survival"]).each { |k, v| out[k] += v.to_f } }
    lim = Hash(ADLib.setting(:passives, :limits))
    out.to_h do |k, v|
      case SURVIVAL_LIMITS[k]
      when "protection" then [k, [v, lim["protection"].to_f].min]
      when "hydration_decay" then [k, [v, lim["hydration_decay"].to_f].max]
      else [k, v]
      end
    end
  end

  # The passives a character with these proficiencies may roll, by rarity.
  def pool(proficiencies)
    profs = Array(proficiencies).map(&:to_s)
    RARITIES.to_h do |r|
      [r, Array(ADLib::PASSIVES[r]).map { |p| p.merge("rarity" => r) }
                                   .select { |p| p["any"] || (Array(p["proficiencies"]).map(&:to_s) & profs).any? }]
    end
  end

  # One passive by the configured rarity weights (falling to the next
  # rarity down when the rolled one has none).
  def roll(proficiencies, rng = Random)
    ADCreation.roll_passives(proficiencies, 1, rng).first&.dig(:passive)
  end

  # Applies the passives' modifiers and flags. Idempotent: whatever this
  # source had is replaced, each passive's modifiers once, by their own ids
  # (a passive listed twice still applies once).
  def apply(entity, api, passives = all(entity))
    list = Array(passives).compact.uniq { |p| p["id"] }
    return if list.empty?

    api.rpg.remove_modifiers(entity, source: SOURCE)
    list.each do |passive|
      specs(passive).each { |spec| api.rpg.apply_modifier(entity, **spec) }
      Array(passive["flags"]).each { |f| entity.set_flag(f) }
    end
  end

  # A passive's modifiers, as the statistics library takes them.
  def specs(passive)
    Array(passive["mods"]).each_with_index.map do |m, i|
      spec = { op: m["op"] || "add", value: m["value"].to_f, source: SOURCE, category: "passive", id: "ad_passive.#{passive['id']}.#{i}" }
      m["resource"] ? spec.merge(resource: m["resource"], target: m["target"] || "max") : spec.merge(stat: m["stat"])
    end
  end

  # (1.0.42) A passive that gives more than when the character was born with
  # it: what is missing is added as they log in, and nothing they have is
  # touched (taking a "+20 Health" off and on again would cost them health).
  def catch_up(entity, api)
    block = api.rpg.block(entity) or return
    have = block.modifiers.map { |m| m.id.to_s }
    all(entity).flat_map { |p| specs(p) }.each { |spec| api.rpg.apply_modifier(entity, **spec) unless have.include?(spec[:id]) }
  end

  # (1.0.42) A Merchant Prince's own percentage, at every counter, on top of
  # the bargainer's discount any shop gives (data/settings.yml passives).
  def prince(entity) = entity.flag?("ad_merchant_prince") ? Hash(ADLib.setting(:passives))["merchant_prince"].to_f : 0.0

  # Percent more experience in a skill: the passives' bonuses added up, to the limit.
  def xp_bonus(entity, skill)
    total = all(entity).sum { |p| Hash(p["xp"])[skill.to_s].to_f }
    [total, Hash(ADLib.setting(:passives, :limits))["xp"].to_f].min
  end

  # (1.0.12) The passives as revealed at the first wake (and by 'origin'),
  # in the game's rarity colours.
  def reveal(entity, api) = reveal_list(all(entity), api, times: times(entity))

  def reveal_list(list, api, times: {})
    return nil if list.empty?

    color = lambda do |r|
      c = (api&.gear&.defs&.rarity(r) rescue nil)&.dig("color") # rubocop:disable Style/RescueModifier
      { "white" => "bwhite", "blue" => "bblue", "yellow" => "byellow" }[c.to_s] || c || "white"
    end
    title = list.size == 1 ? "INNATE PASSIVE" : "INNATE PASSIVES"
    bar = "━" * 10
    lines = ["{bold}#{bar} #{title} #{bar}{x}"]
    list.each do |p|
      twice = times[p["id"]].to_i > 1 ? " {white}(rolled #{times[p['id']] == 2 ? 'twice' : "#{times[p['id']]} times"}: its effect once){x}" : ""
      lines << "" << "{#{color.(p['rarity'])}}[#{p['rarity'].upcase}] {bold}#{p['name']}{x}#{twice}"
      wrap(p["description"].to_s, 46).each { |l| lines << l }
    end
    lines << "" << "{bold}#{'━' * (bar.size * 2 + title.size + 2)}{x}"
    lines.join("\n")
  end

  def wrap(text, width)
    out = [+""]
    text.split.each do |w|
      out << +"" if !out.last.empty? && out.last.size + 1 + w.size > width
      out.last << (out.last.empty? ? w : " #{w}")
    end
    out
  end
end

on(:character_login, priority: -40) do |e|
  c = e[:character]
  api = c && ADHooks.api(c)
  ADPassives.catch_up(c, api) if api && ADPassives.ids_of(c).any?
end

# More experience in the skills a passive favours.
skill_progression_rule do |entity, skill, amount, _source, api|
  ADHooks.remember(api)
  next amount unless entity.is_a?(YamiMUD::Character) && amount.to_f.positive?

  bonus = ADPassives.xp_bonus(entity, skill)
  bonus.zero? ? amount : amount * (1 + bonus / 100.0)
end

# -- legendary mechanics ------------------------------------------------------------------------

# Second Dawn: once an hour, a blow that leaves you under 15% health
# restores 40% at once.
on(:combat_damage_applied) do |e|
  t = e[:target]
  next unless t.is_a?(YamiMUD::Character) && ADPassives.unique?(t, "second_dawn")

  api = ADHooks.api(t) or next
  hp = api.rpg.resource_value(t, :health).to_f
  max = api.rpg.resource_max(t, :health).to_f
  next unless max.positive? && hp.positive? && hp / max < 0.15 && t["ad_second_dawn_at"].to_f < Time.now.to_f - 3600

  t["ad_second_dawn_at"] = Time.now.to_f # (set before the heal: nothing the heal sets off can fire it again)
  api.rpg.restore(t, :health, max * 0.4)
  t.send_text("{bgreen}Light breaks behind your eyes. A second dawn: your strength floods back.{x}")
  t.room&.broadcast("Light flares around #{t.name}; their wounds close.", except: t)
end

# Mirage Step: one hit in ten leaves only an afterimage (hidden, briefly).
on(:combat_damage_applied) do |e|
  t = e[:target]
  next unless t.is_a?(YamiMUD::Character) && ADPassives.unique?(t, "mirage_step") && rand < 0.1

  api = ADHooks.api(t) or next
  begin
    api.combat.set_state(t, "hidden", source: "ad_mirage_step", duration: 4)
    t.send_text("{bgreen}You leave a shimmering afterimage where the blow landed, and are gone from sight for a moment.{x}")
  rescue StandardError
    nil
  end
end

# Machine Whisperer: rogue machines (prototypes with props.ad_machine)
# never attack first. Strike one and it may answer.
on(:combat_damage_applied) do |e|
  a = e[:outcome]&.attacker
  t = e[:target]
  next unless a.is_a?(YamiMUD::Character) && t && !t.is_a?(YamiMUD::Character) && t.props&.dig("ad_machine")

  t["ad_provoked"] = (Array(t["ad_provoked"]) | [a.name]).last(20)
end

combat_restriction do |attacker, target, _info, api|
  ADHooks.remember(api)
  next nil unless target.is_a?(YamiMUD::Character) && !attacker.is_a?(YamiMUD::Character)
  next nil unless attacker.props&.dig("ad_machine") && ADPassives.unique?(target, "machine_whisperer")
  next nil if Array(attacker["ad_provoked"]).include?(target.name)

  "#{attacker.name} does not see #{target.name} as a threat."
end

# (1.0.42) Master Builder: a spell of work builds more. (The flag was set, and
# nothing asked for it.)
construction_labor(:ad_master_builder) do |c, _project, amount, _api|
  c.flag?("ad_master_builder") ? amount * (1.0 + (Hash(ADLib.setting(:passives))["master_builder"].to_f / 100.0)) : nil
end

# Echo of the Ancients: each ancient fragment recovered brings a second,
# and Legacy for the heirloom.
on(:resource_extracted) do |e|
  c = e[:character]
  next unless c.is_a?(YamiMUD::Character) && e[:resource].to_s == "ancient_fragments" && ADPassives.unique?(c, "echo_of_the_ancients")

  api = ADHooks.api(c) or next
  ADLib.give(api, "ad_catalog:ancient_fragment*#{[e[:amount].to_i, 1].max}", c)
  ADLegacy.award(c, api, ADLib.setting(:legacy, :extraction_milestone).to_i / 2, "echo of the ancients")
  c.send_text("{bgreen}The old world whispers: you find more than you dug for.{x}")
end

# (1.0.11) players see a passive's modifiers as coming from the passive,
# by name ("+20 from Second Heart"), not from "ad_passive"
modifier_source_label(:ad_passive) do |_source, mod_id, _entity, _api|
  id = mod_id.to_s.split(".")[1]
  id && ADPassives::BY_ID[id]&.[]("name")
end
