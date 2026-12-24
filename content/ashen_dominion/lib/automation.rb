# frozen_string_literal: true

# (1.0.16) How Ashen Dominion's techniques may be used automatically
# ('autotech', Combat::AutoTech). Grandmaster (ultimate) techniques,
# summonings and transformations need the player's 'autotech ultimates on';
# whom each is for follows its type: strikes, shots, blasts, areas and
# weakenings at enemies, heals, stances and enhancements for yourself or an
# ally. Nothing here changes how a technique works.
AD_AUTO_TARGET = { "strike" => "enemy", "unarmed" => "enemy", "shot" => "enemy", "blast" => "enemy", "debuff" => "enemy",
                   "area" => "area", "heal" => "ally", "buff" => "ally", "stance" => "self" }.freeze

AD_TECH.each_value do |a|
  attrs = {}
  attrs[:auto_target] = AD_AUTO_TARGET[a["type"].to_s] if AD_AUTO_TARGET[a["type"].to_s]
  ad = a["ad"].is_a?(Hash) ? a["ad"] : {}
  attrs[:automation] = "permission" if a["stage"].to_i >= 6 || a["rank"].to_s == "Grandmaster" || ad["summon"] || ad["transform"]
  configure_combat_action a["id"].to_sym, **attrs unless attrs.empty?
end

# Companions' techniques ('companion autotech'): an ultimate needs the
# owner's permission; strikes and signatures at enemies, a defence for
# itself, support for an ally.
AD_COMP_AUTO_TARGET = { "defend" => "self", "support" => "ally" }.freeze
ADCompTech::TECH.each do |tid, t|
  attrs = {}
  attrs[:automation] = "permission" if t["kind"] == "ultimate"
  attrs[:auto_target] = ADCompTech.attack?(t) ? "enemy" : AD_COMP_AUTO_TARGET[t["kind"]]
  attrs.compact!
  configure_combat_action tid.to_sym, **attrs unless attrs.empty?
end
