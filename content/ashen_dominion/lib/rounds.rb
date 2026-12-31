# frozen_string_literal: true

# (1.0.35) The Ashen Dominion fights in rounds (Combat::Rounds): the mode,
# and how many rounds each weapon and technique takes, from data/rounds.yml.
# Loaded after everything that defines an action.
module ADRounds
  CFG = ADLib.load("rounds").freeze
  FORMS = AD_TECH.values.select { |a| a["ad"].is_a?(Hash) && a["ad"]["transform"] }.map { |a| a["id"].to_s }.freeze
  HEALS = AD_TECH.values.select { |a| a["type"].to_s == "heal" }.map { |a| a["id"].to_s }.freeze

  module_function

  # The rounds an action of this game takes: { preparation_rounds:, ... },
  # or nothing where the engine's reading of its wind-up is right.
  def for_action(id, a)
    own = CFG.dig("actions", id)
    return spec(own) if own

    kind = (a["presentation"] || {})["kind"].to_s
    attack = a["kind"].to_s == "attack"
    return spec(CFG.dig("ultimates", attack ? "attack" : "utility")) if kind == "ultimate"
    return spec(CFG["transformations"]) if FORMS.include?(id)

    cd = a["cooldown"].to_f
    table = attack ? CFG.dig("attacks", kind) : (HEALS.include?(id) ? CFG["heals"] : nil)
    n = a["category"].to_s == "counter" ? 0 : Array(table).find { |from, _| cd >= from }&.last.to_i
    n = [n, wind_up(a["prep"])].max
    n.positive? ? { preparation_rounds: n } : {}
  end

  def wind_up(seconds) = seconds.to_f < 0.75 ? 0 : (seconds.to_f / 1.25).round.clamp(1, 3)

  def spec(h)
    r = h["rounds"]
    out = { preparation_rounds: r[0], execution_rounds: r[1], recovery_rounds: r[2].to_i }
    out[:interrupt_resist] = h["interrupt_resist"] if h["interrupt_resist"]
    out
  end
end

combat_mode :ad_rounds, name: "Rounds", rounds: true, auto_attack: true, auto_defense: false, manual_defense: true, default_stance: :dodge, order: 7,
                        description: "Simultaneous rounds of two seconds.", weapons: ADRounds::CFG["weapons"],
                        weapon_worth: ADRounds::CFG["weapon_worth"], **ADRounds::CFG["mode"].transform_keys(&:to_sym)
combat_policy default_mode: "ad_rounds"
combat_policy npc_ammo: "supplied" # (1.0.38: Reavers, bandits and the rest shoot their guns; they had no rounds and used their fists)

combat_ops.select { |kind, verb, _, _| kind == :action && verb == :define }.each do |_, _, id, attrs|
  add = ADRounds.for_action(id, attrs)
  add = add.merge(round_worth: ADRounds::CFG.dig("worth", id)) if ADRounds::CFG.dig("worth", id)
  add = add.merge(round_gain: ADRounds::CFG.dig("creatures", "round_gain"), preparation_stat: "none") if ENC["abilities"].key?(id)
  if (m = ADRounds::CFG.dig("messages", id))
    add = add.merge(messages: (attrs["messages"] || {}).merge(m))
  end
  configure_combat_action id.to_sym, **add unless add.empty?
end
# (1.0.37) The techniques taken over from the engine's own packs are not
# among this pack's actions: theirs is set here.
own = combat_ops.select { |kind, verb, _, _| kind == :action && verb == :define }.map { |o| o[2].to_s }
ADRounds::CFG["worth"].each { |id, w| configure_combat_action(id.to_sym, round_worth: w) unless own.include?(id) }
