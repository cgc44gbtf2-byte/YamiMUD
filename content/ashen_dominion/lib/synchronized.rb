# frozen_string_literal: true

# (1.0.13) Synchronized techniques (data/synchronized_techniques.yml): a
# character and their companion acting as one.
#
# - The character's half is a combined technique (lib/core.rb ADLib::SYNC,
#   lib/techniques.rb runs its options); it is theirs, with its own costs
#   and cooldown.
# - The companion's half is an action of its own (users: npcs), from its
#   own statistics, paid from its own stamina; its part (strike, hold,
#   guard, mend, scout) is applied here, once per use.
# - Only with a companion that fits beside them, here, able to act (not
#   stunned, held, down or away), at the bond it needs, in a mode that
#   allows it, with the stamina for it. The check says why not, in words.
# - Learned only together: when the character's proficiencies are ready and
#   a companion that fits is beside them at that bond (never at creation,
#   never from a trainer).
# - Nothing here triggers anything else: a half never starts another
#   technique, and a companion takes part in one at a time.

module ADSync
  module_function

  SYNC = ADLib::SYNC
  PART_POWER = { "strike" => 1.4, "hold" => 1.0 }.freeze
  PART_TAG = { "strike" => "strike", "hold" => "strike", "guard" => "defend", "mend" => "mend", "scout" => "utility" }.freeze
  QUIET_MODES = %w[passive].freeze
  CATS = %w[beast construct familiar].freeze
  DUR = 15

  # the companion's half: ad_syncp_<name>_<b|c|f> (ids are at most 40)
  def part_id(id, cat) = "ad_syncp_#{id.delete_prefix('ad_sync_')}_#{cat[0]}"
  PART_RE = /\Aad_syncp_([a-z_]+)_([bcf])\z/
  def whole_id(m) = "ad_sync_#{m[1]}"

  def cats_for(a)
    w = a.dig("sync", "with")
    list = Array(w["category"]).map(&:to_s)
    list = ADCompTech::ALL.values.select { |c| fits_data?(c, w) }.map { |c| c["category"] }.uniq if list.empty?
    list & CATS
  end

  # Does a companion (by its data) fit, apart from its proficiency rank?
  def fits_data?(c, w)
    return false if w["category"] && !Array(w["category"]).include?(c["category"])
    return false if w["roles"] && !Array(w["roles"]).include?(c["role"])
    return false if w["kinds"] && !Array(w["kinds"]).include?(c["kind"])

    true
  end

  # Every technique has companions that could ever learn its proficiency.
  SYNC.each_value do |a|
    w = a.dig("sync", "with")
    cands = ADCompTech::ALL.select { |_, c| fits_data?(c, w) }
    raise YamiMUD::ContentError, "ashen_dominion: no companion fits #{a['id']}" if cands.empty?
    if (pid = w["prof"]) && !ADCompProf::PROFS.key?(pid.to_s)
      raise YamiMUD::ContentError, "ashen_dominion: #{a['id']} names an unknown companion proficiency #{pid}"
    end
    bad = (Array(a.dig("sync", "modes")) - YamiMUD::Companions::MODES - ADCompanionModes::ALL)
    raise YamiMUD::ContentError, "ashen_dominion: #{a['id']}: unknown modes #{bad.join(', ')}" unless bad.empty?
    raise YamiMUD::ContentError, "ashen_dominion: #{a['id']}: unknown part" unless PART_TAG.key?(a.dig("sync", "part").to_s)
  end

  # The companion's half: an action of its own.
  def part_action(a, cat, order)
    s = a["sync"]
    part = s["part"].to_s
    base = { category: :special, users: :npcs, cooldown: 0, prep: 0.3, order: order, presentation: { "kind" => "synchronized" },
             messages: { "activate" => "%{attacker} moves as one with %{own} partner." } }
    return base.merge(kind: :utility) unless PART_POWER.key?(part)

    power = PART_POWER[part]
    hits = [a["hits"].to_i, 1].max.clamp(1, 3)
    attack = { kind: :attack, accuracy: { "perception" => 0.6, "reflexes" => 0.4 }, flat_accuracy: 0.1, hits: hits > 1 ? hits : nil }.compact
    if cat == "beast"
      base.merge(attack).merge(uses: :natural, profile: "bite", mult: (1.4 * power * (1.1**(hits - 1)) / hits).round(2))
    else
      lo, hi = [4, 8].map { |x| (x * power * (1.1**(hits - 1)) / hits).round(1) }
      type = cat == "familiar" ? "psychic" : "piercing"
      base.merge(attack).merge(uses: :none, damage: [{ "type" => type, "base" => [lo, hi],
                                                       "stat" => { cat == "familiar" ? "ability_output" : "perception" => 0.5 } }])
    end
  end

  # -- who can take part ---------------------------------------------------------------------------------
  RESERVED = ADWeakKeyMap.new # companion => [wall time, technique id] while its half is due
  DONE = ADWeakKeyMap.new     # the character's act => true once its partner has joined

  def cs(api) = api.engine.companions
  def data_of(api, comp) = ADCompTech::ALL[ADCompanionPassives.base_id(cs(api).send(:cd, comp)["t"])]
  # its name in words (an error message is never given a viewer's names):
  # the name its owner gave it, else "your <kind>"
  def cname(comp)
    n = comp.name.to_s
    n.match?(/\A(a|an|the) /i) ? "your #{n.sub(/\A(a|an|the) /i, '')}" : n
  end

  def who_words(w)
    what = Array(w["roles"]).first || Array(w["kinds"]).first || Array(w["category"]).join(" or ")
    what = "companion" if what.to_s.empty?
    prof = w["prof"] && "#{ADCompProf::PROFS.dig(w['prof'].to_s, 'name')} at #{ADCompProf.rank_name(w['rank'].to_i.clamp(1, 5))}"
    ["#{what.match?(/\A[aeiou]/i) ? 'an' : 'a'} #{what}#{' companion' unless what.to_s.end_with?('companion')}", prof && "with #{prof}"].compact.join(" ")
  end

  def words(a)
    s = a["sync"]
    "together with #{who_words(s['with'])}, at bond #{s['bond']}"
  end

  # Why this companion can't take part now (nil: it can). learning: only
  # what it is and how much it trusts; not whether it can act this moment.
  def problem(api, owner, comp, a, learning: false)
    s = a["sync"]
    w = s["with"]
    c = data_of(api, comp) or return "#{cname(comp)} can't"
    return "#{cname(comp)} isn't #{who_words(w)}" unless fits_data?(c, w)
    if (pid = w["prof"])
      pid = pid.to_s
      return "#{cname(comp)} doesn't practise #{ADCompProf::PROFS.dig(pid, 'name')}" unless ADCompProf.access(api, comp).include?(pid)
      if ADCompProf.rank(api, comp, pid) < w["rank"].to_i
        return "#{cname(comp)} needs to be #{ADCompProf.rank_name(w['rank'].to_i)} in #{ADCompProf::PROFS.dig(pid, 'name')}"
      end
    end
    return "#{cname(comp)} doesn't trust you enough yet (bond #{cs(api).bond(comp).round} of #{s['bond']})" if cs(api).bond(comp).to_f < s["bond"].to_f
    return nil if learning

    combat = api.engine.combat
    return "#{cname(comp)} isn't with you" unless cs(api).status(comp) == "active" && comp.world && comp.room && comp.room.equal?(owner.room)
    return "#{cname(comp)} is down" unless combat.alive?(comp)

    held = (combat.states(comp).keys.map(&:to_s) & %w[stunned restrained]).first
    return "#{cname(comp)} is #{held}" if held
    modes = s["modes"] ? Array(s["modes"]) : (YamiMUD::Companions::MODES | ADCompanionModes::ALL) - QUIET_MODES
    return "#{cname(comp)} is in #{cs(api).mode(comp)} mode" unless modes.include?(cs(api).mode(comp).to_s)

    need = s["stamina"].to_f
    have = api.rpg.resource_value(comp, :stamina).to_f
    return "#{cname(comp)} is too tired (stamina #{have.floor} of #{need.round})" if have < need

    # (its reservation for this very move is no obstacle: the engine checks
    # again as the move begins)
    r = RESERVED[comp]
    return "#{cname(comp)} is already moving with you" if r && r[0] > now(api) && r[1] != a["id"]

    nil
  end

  def now(api) = api.rpg.now.to_f

  # The partner for a technique, or why none.
  def partner(api, owner, a, learning: false)
    list = cs(api).active_companions(owner)
    return [nil, "You have no companion with you"] if list.empty?

    why = nil
    list.each do |comp|
      p = problem(api, owner, comp, a, learning: learning)
      return [comp, nil] unless p

      why ||= p
    end
    [nil, why]
  end

  # -- the companion's half ------------------------------------------------------------------------------
  def join!(api, owner, a, act)
    return if DONE[act]

    DONE[act] = true
    comp = cs(api).active_companions(owner).find { |k| RESERVED[k]&.[](1) == a["id"] }
    comp ||= partner(api, owner, a)[0]
    if comp.nil? || problem(api, owner, comp, a)
      owner.send_text("{yellow}Your companion couldn't move with you.{x}") if owner.respond_to?(:send_text)
      return
    end

    s = a["sync"]
    api.rpg.consume(comp, :stamina, s["stamina"].to_f)
    cat = data_of(api, comp)["category"]
    part = s["part"].to_s
    tgt = act.respond_to?(:target) ? act.target : nil
    tgt = nil if tgt && (tgt.equal?(owner) || !api.engine.combat.alive?(tgt))
    tgt ||= ADCompTech.target_of(api, comp, owner) if PART_POWER.key?(part)
    pid = part_id(a["id"], cat)
    begin
      if PART_POWER.key?(part) && tgt
        cs(api).engage(comp, tgt) unless api.engine.combat.opponents(comp).include?(tgt)
        api.engine.combat.act(comp, pid, target: tgt)
      elsif !PART_POWER.key?(part)
        api.engine.combat.act(comp, pid)
      end
    rescue YamiMUD::ValidationError => e
      YamiMUD::Log.debug("[ashen_dominion] synchronized half: #{e.message}")
    end
    ADCompProf.practise!(api, comp, { "kind" => PART_TAG[part] })
  ensure
    RESERVED.delete(comp) if comp
  end

  # What its half does besides its action, once per use.
  def part!(api, comp, a, tgt)
    owner = cs(api).owner_of(comp) or return
    s = a["sync"]
    src = "ad_sync:#{comp.id}"
    case s["part"].to_s
    when "guard"
      ADCompTech.state!(api, comp, "guarding", 10)
      ADCompTech.boost!(api, owner, [["durability", 3]], src, DUR)
      owner.send_text("{cyan}#{cname(comp)} shields you.{x}") if owner.respond_to?(:send_text)
    when "mend"
      group = a["type"].to_s == "group_heal" || a["archetype"].to_s == "group_heal"
      (group ? ADCompTech.party_here(api, owner) : [owner]).each do |p|
        ADCompTech.heal!(api, comp, p, ADCompTech.heal_amount(api, comp, 10))
      end
    when "scout"
      ADCompanionPassives.reveal!(api, comp, owner)
      ADCompTech.boost!(api, tgt, [["perception", -3]], src, 10) if tgt
    when "hold"
      ADCompTech.state!(api, tgt, "restrained", 2) if tgt
    end
  end

  # -- learning ------------------------------------------------------------------------------------------
  def teach_all!(api, owner)
    return if cs(api).active_companions(owner).empty?

    SYNC.each_value do |a|
      next if api.rpg.technique_known?(owner, a["id"])
      next unless api.rpg.technique_status(owner, a["id"]).first.to_s == "available"

      comp, = partner(api, owner, a, learning: true)
      next unless comp && comp.room&.equal?(owner.room)

      ADTech.teach!(api, owner, a, "together")
      owner.send_text("{bmagenta}You and #{cname(comp)} have learned to move as one: {bold}#{a['name']}{x}{bmagenta}.{x} {dim}(see 'mastery synchronized'){x}")
    end
  end

  # -- the sheet -----------------------------------------------------------------------------------------
  def row(api, me, a)
    known = api.rpg.technique_known?(me, a["id"])
    status, why = api.rpg.technique_status(me, a["id"])
    comp, cwhy = partner(api, me, a, learning: !known)
    mark = if known && comp then "{green}ready{x}"
           elsif known then "{yellow}known{x}"
           elsif status.to_s == "available" then "{cyan}ready to learn{x}"
           else "{dim}locked{x}"
           end
    profs = a["combined"].map { |pid, st| "#{ADTech.prof_name(pid)} #{ADTechGen::STAGES[st - 1]}" }.join(" + ")
    lines = ["  {bold}#{a['name'].ljust(24)}{x} #{mark.ljust(20)} {dim}#{profs}{x}",
             "      {dim}#{a['description']}{x}",
             "      #{words(a)}; its stamina #{a.dig('sync', 'stamina')}"]
    if !known && status.to_s != "available"
      lines << "      needs #{Array(why).map { |w| ADMastery.why_words(w) }.join('; ')}" unless Array(why).empty?
    elsif cwhy
      lines << "      {yellow}#{cwhy}.{x}"
    end
    lines.join("\n")
  end

  def sheet(api, me)
    list = SYNC.values
    known = list.count { |a| api.rpg.technique_known?(me, a["id"]) }
    ["{bold}Synchronized techniques{x} {dim}(#{known} of #{list.size} learned; each is learned and used only together with a companion that fits){x}",
     *list.sort_by { |a| [api.rpg.technique_known?(me, a["id"]) ? 0 : 1, a["stage"], a["name"]] }.map { |a| row(api, me, a) }].join("\n")
  end
end

# -- definitions ------------------------------------------------------------------------------------------
ADSync::SYNC.each_value.with_index do |a, i|
  ADSync.cats_for(a).each_with_index do |cat, j|
    combat_action ADSync.part_id(a["id"], cat).to_sym, name: a["name"], description: "#{a['name']}: the companion's half.",
                                                       **ADSync.part_action(a, cat, 1700 + (i * 3) + j)
  end

  combat_action_check a["id"].to_sym do |actor, _act, api|
    next "Only characters can do that." unless actor.is_a?(YamiMUD::Character)

    _, why = ADSync.partner(api, actor, a)
    why ? "You can't: #{why}." : nil
  end
end

# -- when -------------------------------------------------------------------------------------------------
on(:combat_action_started) do |e|
  act = e[:act] or next
  a = ADSync::SYNC[act.defn.id.to_s] or next
  owner = e[:actor]
  api = ADHooks.api(owner) or next
  comp, = ADSync.partner(api, owner, a)
  ADSync::RESERVED[comp] = [ADSync.now(api) + 10, a["id"]] if comp
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] synchronized start: #{err.message}")
end

# The character's half done (hit or miss, attack or not): its partner follows.
on(:combat_action_completed) do |e|
  act = e[:act] or next
  a = ADSync::SYNC[act.defn.id.to_s] or next
  api = ADHooks.api(e[:actor]) or next
  ADSync.join!(api, e[:actor], a, act)
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] synchronized: #{err.message}")
end

# The companion's half: a guard, a mend or a scouting when it is done; a
# hold with its blow.
on(:combat_action_performed) do |e|
  act = e[:act] or next
  m = act.defn.id.to_s.match(ADSync::PART_RE) or next
  a = ADSync::SYNC[ADSync.whole_id(m)] or next
  api = ADHooks.api(e[:actor]) or next
  ADSync.part!(api, e[:actor], a, nil)
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] synchronized half: #{err.message}")
end

on_combat_event(:damage_applied) do |e|
  act = e[:act] or next
  m = act.defn.id.to_s.match(ADSync::PART_RE) or next
  a = ADSync::SYNC[ADSync.whole_id(m)] or next
  next if ADSync::DONE[act] || !e[:amount].to_f.positive?

  api = ADHooks.api(act.actor) or next
  next unless api.engine.combat.alive?(e[:target])

  ADSync::DONE[act] = true
  ADSync.part!(api, act.actor, a, e[:target])
rescue StandardError => err
  YamiMUD::Log.warn("[ashen_dominion] synchronized hit: #{err.message}")
end

every(10, name: "ashen dominion synchronized learning") do |api|
  api.engine.world.players.each do |owner|
    ADSync.teach_all!(api, owner)
  rescue StandardError => e
    YamiMUD::Log.warn("[ashen_dominion] synchronized learning: #{e.message}")
  end
end

# players see a synchronized move's shield by its partner
modifier_source_label(:ad_sync) do |source, _mod_id, _entity, api|
  comp = api.engine.world.find(source.to_s.split(":")[1].to_s)
  comp ? "moving as one with #{ADSync.cname(comp)}" : "a synchronized move"
rescue StandardError
  "a synchronized move"
end
