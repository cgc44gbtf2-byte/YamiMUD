# frozen_string_literal: true

# (1.0.12) Character creation's rules (data/settings.yml `creation`), checked
# when the pack loads: a value out of range refuses the pack with a message
# that names it, rather than making characters wrongly.
#
#   starting_proficiencies   how many proficiencies a new character chooses (all different)
#   starting_passives        how many passives are rolled for them
#   passive_rarity           percent for each passive's own rarity roll (add up to 100)
#   allow_duplicate_passives false: all different (drawn without replacement)
#   allow_multiple_legendary_passives  false: a second legendary roll becomes rare
#   migration                the optional one-time update for older characters
#
# Every module reads these through ADCreation; none is written into code.

module ADCreation
  RARITIES = %w[common rare legendary].freeze # (lowest first: a roll falls down this list)

  module_function

  def config = ADLib.setting(:creation) || {}
  def proficiencies = config["starting_proficiencies"].to_i
  def passives = config["starting_passives"].to_i
  def rarity_weights = config["passive_rarity"]
  def duplicates? = config["allow_duplicate_passives"] == true
  def multiple_legendary? = config["allow_multiple_legendary_passives"] == true
  def migration = Hash(config["migration"])
  def migration_enabled? = migration["enabled"] == true
  def limits = Hash(ADLib.setting(:passives, :limits))

  # The passives open to everyone, whatever they chose: the floor of every pool.
  def universal = ADLib::PASSIVES.values.flatten.select { |p| p["any"] }

  # Problems with the settings (empty when they are good).
  def problems
    out = []
    c = config
    return ["creation: missing from data/settings.yml"] if c.empty?

    nprof = ADLib::PROFS.size
    int = ->(k, lo, hi) { c[k].is_a?(Integer) && c[k].between?(lo, hi) or out << "creation.#{k} must be a whole number from #{lo} to #{hi} (is #{c[k].inspect})" }
    int.("starting_proficiencies", 1, nprof)
    int.("starting_passives", 1, 5)
    w = c["passive_rarity"]
    if !w.is_a?(Hash) || w.keys.map(&:to_s).sort != RARITIES.sort
      out << "creation.passive_rarity must give common, rare and legendary (is #{w.inspect})"
    elsif !w.values.all? { |v| v.is_a?(Integer) && v >= 0 }
      out << "creation.passive_rarity: each must be a whole number, 0 or more"
    elsif w.values.sum != 100
      out << "creation.passive_rarity must add up to 100 (adds up to #{w.values.sum})"
    end
    %w[allow_duplicate_passives allow_multiple_legendary_passives].each do |k|
      out << "creation.#{k} must be true or false (is #{c[k].inspect})" unless [true, false].include?(c[k])
    end
    m = c["migration"]
    if m.nil? || !m.is_a?(Hash)
      out << "creation.migration must be a mapping (enabled, extra_proficiencies, extra_passives)"
    else
      out << "creation.migration.enabled must be true or false" unless [true, false].include?(m["enabled"])
      out << "creation.migration.extra_proficiencies must be a whole number from 0 to #{nprof}" unless m["extra_proficiencies"].is_a?(Integer) && m["extra_proficiencies"].between?(0, nprof)
      out << "creation.migration.extra_passives must be a whole number from 0 to 4" unless m["extra_passives"].is_a?(Integer) && m["extra_passives"].between?(0, 4)
    end
    l = ADLib.setting(:passives, :limits)
    if !l.is_a?(Hash) || !%w[protection hydration_decay xp].all? { |k| l[k].is_a?(Numeric) }
      out << "passives.limits must give protection, hydration_decay and xp as numbers"
    else
      out << "passives.limits.protection must be from 0 to 100" unless l["protection"].between?(0, 100)
      out << "passives.limits.hydration_decay must be from -100 to 0" unless l["hydration_decay"].between?(-100, 0)
      out << "passives.limits.xp must be from 0 to 500" unless l["xp"].between?(0, 500)
    end
    # every combination of proficiencies must be able to receive the passives:
    # the passives open to everyone are the smallest pool there can be
    if out.empty? && !duplicates? && universal.size < passives
      out << "creation.starting_passives is #{passives} but only #{universal.size} passives are open to every character " \
             "(mark more 'any: true' in data/passives.yml, or roll fewer)"
    end
    out
  end

  # A character's own generator: the same character always rolls the same,
  # so a crash before the rolls were saved, a restart or a copyover cannot
  # roll again for something better.
  def rng_for(entity, salt = "passives")
    seed = Digest::SHA256.hexdigest("#{entity.id}|#{ADLib.state(entity)['created_at']}|#{salt}")[0, 16].to_i(16)
    Random.new(seed)
  end

  # One rarity, by the configured weights.
  def roll_rarity(rng)
    w = rarity_weights
    pick = rng.rand(100)
    RARITIES.each do |r|
      return r if (pick -= w[r].to_i).negative?
    end
    "common"
  end

  # `n` passives for these proficiencies, each with its own rarity roll,
  # none of `held` (the passives the character has already), all different
  # unless duplicates are allowed. A rarity with nothing left falls to the
  # next one down (legendary, rare, common); only if every rarity below is
  # empty does it look higher. Returns [{passive, rolled}].
  def roll_passives(profs, n, rng, held: [])
    pool = ADPassives.pool(profs)
    chosen = []
    taken = Array(held).map(&:to_s)
    n.times do
      rolled = roll_rarity(rng)
      want = rolled
      have_legendary = (taken + chosen.map { |c| c[:passive]["id"] }).any? { |id| ADPassives.get(id)&.dig("rarity") == "legendary" }
      want = "rare" if want == "legendary" && have_legendary && !multiple_legendary?
      order = RARITIES.first(RARITIES.index(want) + 1).reverse + RARITIES.drop(RARITIES.index(want) + 1)
      order.delete("legendary") if have_legendary && !multiple_legendary?
      pick = nil
      order.each do |r|
        list = pool[r]
        list = list.reject { |p| taken.include?(p["id"]) } unless duplicates?
        next if list.empty?

        pick = list[rng.rand(list.size)]
        break
      end
      break unless pick

      taken << pick["id"]
      chosen << { passive: pick, rolled: rolled }
    end
    chosen
  end
end

# Refuse to load with settings that would make characters wrongly.
unless (bad = ADCreation.problems).empty?
  raise YamiMUD::ContentError, "ashen_dominion: #{bad.join('; ')}"
end

# -- the one-time update for characters made before 1.0.12 ----------------------------------------
# Off unless `creation.migration.enabled`. A character made with fewer
# proficiencies or passives than creation now gives may, once, choose up to
# `extra_proficiencies` more starting proficiencies and receives
# `extra_passives` more passives (rolled; the one it has is kept). The choice
# is recorded before anything is given, each part is recorded as done, and
# the whole is recorded as taken: it never repeats, and an interrupted one
# finishes at the next login without giving anything twice.
module ADMigration
  KEY = "migration_1012"
  STEPS = %w[proficiencies skills kit passive abilities].freeze

  module_function

  def state(c) = Hash(ADLib.state(c)[KEY])
  def chosen?(c) = state(c).key?("profs")
  def done?(c) = Array(state(c)["done"]).include?("complete")

  def offered?(c)
    return false unless ADCreation.migration_enabled? && ADLib.step_done?(c, "complete") && !chosen?(c)

    room_for(c).positive? || passives_due(c).positive?
  end

  # More passives only up to what creation now gives (`starting_passives`):
  # a character who already has that many gets none.
  def passives_due(c)
    [[ADCreation.passives - ADPassives.ids_of(c).size, 0].max, ADCreation.migration["extra_passives"].to_i].min
  end

  def room_for(c) = [[ADCreation.proficiencies - Array(ADLib.state(c)["proficiencies"]).size, 0].max, ADCreation.migration["extra_proficiencies"].to_i].min

  def offer_text(c)
    n = room_for(c)
    extra = passives_due(c)
    lines = ["{bold}{byellow}The frontier remembers you.{x}"]
    if n.positive?
      lines << "You may take up to #{n} more starting #{n == 1 ? 'proficiency' : 'proficiencies'}: 'origin upgrade <proficiency> [<proficiency>]'" \
               " (or 'origin upgrade none'). 'origin proficiencies' lists them."
    else
      lines << "Type 'origin upgrade' to accept."
    end
    lines << "You will also find #{extra == 1 ? 'another passive gift' : "#{extra} more passive gifts"} in you; the one you have stays." if extra.positive?
    lines << "This is offered once."
    lines.join("\n")
  end

  # Records the choice (before anything is given), then gives it.
  def choose!(c, api, words)
    raise YamiMUD::ValidationError, "That is not offered on this server." unless ADCreation.migration_enabled?
    raise YamiMUD::ValidationError, "You have already taken it." if chosen?(c)
    raise YamiMUD::ValidationError, "There is nothing to add to your origin." unless offered?(c)

    have = Array(ADLib.state(c)["proficiencies"])
    words = [] if words.size == 1 && words.first.casecmp?("none")
    picked = words.map do |w|
      ADChargen.pick(ADChargen.ids, w) { |p| ADChargen.prof_name(p) } or raise YamiMUD::ValidationError, "I don't know a proficiency called '#{w}'."
    end
    raise YamiMUD::ValidationError, "Name each proficiency once." if picked.uniq.size < picked.size
    raise YamiMUD::ValidationError, "#{picked.find { |p| have.include?(p) }.then { |p| ADChargen.prof_name(p) }} is already one of yours." if picked.intersect?(have)
    raise YamiMUD::ValidationError, "At most #{room_for(c)} more." if picked.size > room_for(c)

    ADLib.update_state(c) { |s| s[KEY] = { "profs" => picked, "at" => Time.now.to_i, "done" => [] } }
    api.engine.world.mark_dirty(c) if api.engine.world.respond_to?(:mark_dirty)
    run(c, api)
  end

  def mark!(c, step) = ADLib.update_state(c) { |s| s[KEY] = Hash(s[KEY]).merge("done" => (Array(Hash(s[KEY])["done"]) | [step])) }
  def step_done?(c, step) = Array(state(c)["done"]).include?(step)

  # Gives what was chosen, part by part (each once).
  def run(c, api)
    return unless chosen?(c) && !done?(c)

    STEPS.each do |step|
      next if step_done?(c, step)

      begin
        send(:"step_#{step}", c, api)
      rescue StandardError => e
        # not marked: the next login finishes it (giving only what is missing)
        YamiMUD::Log.error("[ashen_dominion] origin upgrade #{c.name} #{step}: #{e.class}: #{e.message}")
        c.send_text("{bred}Something went wrong adding to your origin (#{step}); it will be finished when you next log in.{x}")
        return
      end
      mark!(c, step)
    end
    mark!(c, "complete")
    new_ids = Array(state(c)["passives"])
    lines = ["{bgreen}Your origin has grown.{x}"]
    added = Array(state(c)["profs"])
    lines << "New starting proficiencies: #{added.map { |p| ADChargen.prof_name(p) }.join(', ')}." unless added.empty?
    if new_ids.any?
      shown = ADPassives.reveal_list(new_ids.filter_map { |id| ADPassives.get(id) }, api)
      lines << "" << shown if shown
    end
    c.send_text(lines.join("\n"))
  end

  def step_proficiencies(c, _api)
    ADLib.update_state(c) { |s| s["proficiencies"] = (Array(s["proficiencies"]) | Array(Hash(s[KEY])["profs"])) }
  end

  def step_skills(c, api) = ADSetup.step_skills(c, api, nil)

  # Each item recorded as given (in the update's own record): an update
  # interrupted part-way through the kit finishes without giving any again.
  def step_kit(c, api)
    specs = Array(state(c)["profs"]).flat_map { |p| Array(ADLib::PROFS[p]["kit"]) }
    failed = []
    ADSetup.merged_kit(specs).each do |spec|
      proto = ADLib.parse_item(spec).first
      next if Array(state(c)["kit_given"]).include?(proto)

      # recorded only once it is given: an item that could not be made is tried again
      unless ADLib.give(api, spec, c)
        failed << proto
        next
      end
      ADLib.update_state(c) { |s| s[KEY] = Hash(s[KEY]).merge("kit_given" => (Array(Hash(s[KEY])["kit_given"]) | [proto])) }
    end
    raise "could not give #{failed.join(', ')}" unless failed.empty?
  end

  # The passives rolled once (the character's own generator), recorded with
  # the rest, and only then applied. The one the character had is kept.
  def step_passive(c, api)
    unless state(c).key?("passives")
      held = ADPassives.ids_of(c)
      rolled = ADCreation.roll_passives(ADLib.state(c)["proficiencies"], passives_due(c),
                                        ADCreation.rng_for(c, "migration"), held: held).map { |r| r[:passive]["id"] }
      ADLib.update_state(c) do |s|
        s[KEY] = Hash(s[KEY]).merge("passives" => rolled)
        s["passives"] = held + rolled
        s["passive"] ||= s["passives"].first
      end
      api.engine.world.mark_dirty(c) if api.engine.world.respond_to?(:mark_dirty)
    end
    ADPassives.apply(c, api)
  end

  def step_abilities(c, api)
    ADSurvival.apart_from_weather(c, api) { api.rpg.resolve_skill_unlocks(c) }
    known = Array(ADLib.state(c)["proficiencies"]).flat_map { |p| ADLib.starters(p).map { |a| a["id"] } }.select { |t| api.rpg.technique_known?(c, t) }
    ADLib.update_state(c) { |s| s["abilities"] = (Array(s["abilities"]) | known) }
  end
end

# At login: an interrupted update finishes; an offered one is told.
on(:character_login) do |e|
  c = e[:character]
  next unless c.is_a?(YamiMUD::Character) && ADLib.step_done?(c, "complete")

  api = ADHooks.api(c) or next
  if ADMigration.chosen?(c) && !ADMigration.done?(c)
    ADMigration.run(c, api)
  elsif ADMigration.offered?(c)
    c.send_text(ADMigration.offer_text(c))
  end
end
