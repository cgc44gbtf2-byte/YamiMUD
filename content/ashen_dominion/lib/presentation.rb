# frozen_string_literal: true

# Presentation (docs/PRESENTATION.md): a theme in the colours of rust,
# sand and aether, the game's own help (data/help.yml), and the commands
# that show what is particular to this game: your origin, your heirloom
# and its Legacy. No sprites: everything is text.

presentation_theme :ashen, base: :default, description: "Rust, sand and aether: the Ashen Dominion's colours.",
                           roles: { "heading" => "{#e8a75a}{bold}", "subheading" => "{#d08a3c}", "border" => "{#7a4a22}",
                                    "label" => "{#c9b28a}", "value" => "{#f2e6cf}", "accent" => "{#6fd3e8}", "link" => "{#6fd3e8}{underline}",
                                    "good" => "{#9ccc65}", "warn" => "{#f2c14e}", "bad" => "{#e0533d}", "dim" => "{#8a7a66}" },
                           style: { header: :rule, bars: :blocks }

help_category :ashen_dominion, title: "Ashen Dominion", order: 5, description: "How to survive and prosper in the Ashen Dominion."

AD_HELP_ID = ->(id) { id.to_s == "ashen" ? :ashen : :"ashen_#{id}" }
ADLib.load("help").each do |id, h|
  help_topic AD_HELP_ID.(id),
             title: h["title"], summary: h["summary"], category: :ashen_dominion, keywords: Array(h["keywords"]),
             aliases: Array(h["aliases"]), syntax: Array(h["syntax"]), related: Array(h["related"]).map { |r| AD_HELP_ID.(r).to_s },
             text: h["text"].to_s
end

module ADShow
  module_function

  def heirloom(c, api)
    id = ADLib.state(c)["heirloom_item"]
    (c.contents + api.gear.worn_items(c).keys).find { |i| i.id == id } ||
      (c.contents + api.gear.worn_items(c).keys).find { |i| i.props&.dig("ad_heirloom") }
  end

  def lineage(api, item) = api.gear.enhancement_level(item, "lineage")

  def tier_for(level)
    tiers = ADLib.setting(:legacy, :tiers) || []
    tiers.find { |t| level.between?(t["min"], t["max"]) } || tiers.first
  end

  def next_tier(level)
    tiers = ADLib.setting(:legacy, :tiers) || []
    tiers.find { |t| t["min"] > level }
  end
end

command "heirloom", aliases: %w[legacy lineage], category: "ashen dominion", usage: "heirloom",
                    help: "Your bound heirloom: how far it has grown, your Legacy, and what its next tier asks of you." do |ctx|
  me = ctx.actor
  api = ctx.api
  item = ADShow.heirloom(me, api)
  ctx.fail!("You carry no heirloom.") unless item

  level = ADShow.lineage(api, item)
  tier = ADShow.tier_for([level, 1].max)
  nxt = ADShow.next_tier(level)
  legacy = api.gear.resource_balance(me, "legacy")
  lines = ["{bold}{byellow}#{item.name.sub(/\A./, &:upcase)}{x}",
           "  Bound to you for life: it cannot be traded, dropped, sold or destroyed.",
           "  Lineage   #{level.zero? ? 'not yet begun' : "level #{level} (#{tier['name']}: #{tier['description']})"}",
           "  Legacy    #{legacy.round}"]
  if nxt && nxt["milestone"]
    have = ADLegacy.progress(me, api)
    need = ADLib.setting(:legacy, :milestones, nxt["milestone"]) || {}
    parts = need.map { |k, v| "#{k.tr('_', ' ')} #{have[k].to_i}/#{v}" }
    met = ADLegacy.milestone?(me, nxt["milestone"], api)
    lines << "  Next tier #{nxt['name']} (level #{nxt['min']}): #{met ? '{bgreen}ready{x}' : parts.join(', ')}"
  end
  lines << "  'enhance #{item.keywords.first} lineage' spends Legacy on the next level; 'enhance inspect #{item.keywords.first}' shows it all."
  ctx.reply(lines.join("\n"))
end

command "origin", aliases: %w[civilization civ], category: "ashen dominion", usage: "origin",
                  help: "Who you are: your civilization, standing with each, your passive gift and your starting choices." do |ctx|
  me = ctx.actor
  st = ADLib.state(me)
  civ = ADLib.civ(st["civ"])
  ctx.fail!("You have no origin in the Ashen Dominion.") unless civ

  passive = ADPassives.of(me)
  lines = ["{bold}{byellow}#{me.name} of the #{civ['name']}{x}",
           "  #{civ['summary']}",
           "  Home         #{civ['capital']}",
           "  Proficiencies #{Array(st['proficiencies']).map { |p| ADChargen.prof_name(p) }.join(', ')}"]
  lines << "  Passive      #{passive['name']} (#{passive['rarity']}): #{passive['description']}" if passive
  lines << "  Standing     " + ADLib::CIVS.values.map { |o| "#{o['name']} #{me.standing(o['faction'])}" }.join(', ')
  if ADProtection.newcomer?(me)
    left = ((me["ad_newcomer_until"].to_f - Time.now.to_f) / 3600.0).ceil
    lines << "  {bgreen}Under the capitals' protection: no other player may attack you (about #{left}h left, or until you attack one).{x}"
  end
  ctx.reply(lines.join("\n"))
end
