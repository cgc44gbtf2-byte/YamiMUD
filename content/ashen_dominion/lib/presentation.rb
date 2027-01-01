# frozen_string_literal: true

# Presentation (docs/PRESENTATION.md): a theme in the colours of rust,
# sand and aether, the game's own help (data/help.yml), and the commands
# that show what is particular to this game: your origin, your heirloom
# and its Legacy. No sprites: everything is text.

presentation_theme :ashen, base: :default, default: true, description: "Rust, sand and aether: the Ashen Dominion's colours.",
                           roles: { "heading" => "{#e8a75a}{bold}", "subheading" => "{#d08a3c}", "border" => "{#7a4a22}",
                                    "label" => "{#c9b28a}", "value" => "{#f2e6cf}", "accent" => "{#6fd3e8}", "link" => "{#6fd3e8}{underline}",
                                    "good" => "{#9ccc65}", "warn" => "{#f2c14e}", "bad" => "{#e0533d}", "dim" => "{#8a7a66}",
                                    # (1.0.12) combat: sand and gold for your blows, rust for theirs, aether for abilities
                                    "you_hit" => "{#e3c48d}", "hit_you" => "{#e07a5f}", "dmg_out" => "{#f0c674}",
                                    "dmg_in" => "{#e0533d}", "ally" => "{#8fbfa8}", "companion" => "{#8fbfa8}",
                                    "critical" => "{bold}{#ffd166}", "ability" => "{#6fd3e8}", "enemy_ability" => "{#f2a65a}",
                                    "telegraph" => "{bold}{#f2a65a}", "boss" => "{bold}{#d9534f}", "reward" => "{#ffd166}",
                                    "absorb" => "{#7fa7c9}", "miss" => "{#8a7a66}", "heal" => "{#9ccc65}", "status" => "{#c39bd3}" },
                           style: { header: :rule, bars: :blocks }

help_category :ashen_dominion, title: "Ashen Dominion", order: 5, description: "How to survive and prosper in the Ashen Dominion."

# (1.0.12) How fights read (data/combat_presentation.yml): the words of
# headers, boss announcements and a creature's own narration.
AD_COMBAT_PRES = ADLib.load("combat_presentation").freeze
combat_presentation labels: AD_COMBAT_PRES["labels"], bosses: AD_COMBAT_PRES["bosses"]
Hash(AD_COMBAT_PRES["narration"]).each do |id, n|
  combat_narration :"ad_#{id}", when: n["when"].transform_keys(&:to_sym), text: n["text"]
end

AD_HELP_ID = ->(id) { id.to_s == "ashen" ? :ashen : :"ashen_#{id}" }
ADLib.load("help").each do |id, h|
  help_topic AD_HELP_ID.(id),
             title: h["title"], summary: h["summary"], category: :ashen_dominion, keywords: Array(h["keywords"]),
             aliases: Array(h["aliases"]), syntax: Array(h["syntax"]), related: Array(h["related"]).map { |r| AD_HELP_ID.(r).to_s },
             text: h["text"].to_s, permission: h["permission"] || "play", # (1.0.14: staff topics are staff's)
             commands: Array(h["commands"]), examples: Array(h["examples"]) # (1.0.19)
end

# (1.2.0) the rest of the description on the pages of commands, resources,
# proficiencies and conditions (data/help_details.yml)
ADLib.load("help_details").each { |kind, pages| help_details kind.to_sym, pages }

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

command "origin", aliases: %w[civilization civ], category: "ashen dominion", usage: "origin [proficiencies | upgrade ...]",
                  help: "Who you are: your civilization, standing with each, your passive gifts and your starting choices. " \
                        "'origin proficiencies' lists every proficiency; 'origin upgrade' takes the one-time update, where offered." do |ctx|
  me = ctx.actor
  st = ADLib.state(me)
  civ = ADLib.civ(st["civ"])
  ctx.fail!("You have no origin in the Ashen Dominion.") unless civ

  verb, rest = ctx.args.to_s.strip.split(/\s+/, 2)
  case verb.to_s.downcase
  when "proficiencies", "profs"
    spec = Array(civ["specialties"])
    mine = Array(st["proficiencies"])
    rows = ADChargen.ids.map { |p| "  #{mine.include?(p) ? '[x]' : '   '} #{ADChargen.prof_name(p)}#{spec.include?(p) ? '*' : ''}: #{ADLib::PROFS[p]['description']}" }
    next ctx.reply((["{bold}Proficiencies{x} (* what the #{civ['name']} teach best; [x] your starting ones)"] + rows).join("\n"))
  when "upgrade"
    if !ADMigration.chosen?(me) && !ADMigration.offered?(me) && rest.to_s.empty?
      ctx.fail!(ADCreation.migration_enabled? ? "There is nothing to add to your origin." : "That is not offered on this server.")
    end
    next ctx.reply(ADMigration.offer_text(me)) if rest.to_s.strip.empty? && ADMigration.room_for(me).positive? && !ADMigration.chosen?(me)

    begin
      text = rest.to_s.strip
      # one name of several words ('heavy weapons'), several with commas, or one-word names with spaces
      words = if text.include?(",") then text.split(",").map(&:strip)
              elsif ADChargen.pick(ADChargen.ids, text) { |p| ADChargen.prof_name(p) } then [text]
              else text.split
              end
      ADMigration.choose!(me, ctx.api, words)
    rescue YamiMUD::ValidationError => e
      ctx.fail!(e.message)
    end
    next
  end

  lines = ["{bold}{byellow}#{me.name} of the #{civ['name']}{x}",
           "  #{civ['summary']}",
           "  Home         #{civ['capital']}",
           "  Proficiencies #{Array(st['proficiencies']).map { |p| ADChargen.prof_name(p) }.join(', ')}"]
  rolls = ADPassives.times(me)
  ADPassives.all(me).each_with_index do |passive, i|
    n = rolls[passive["id"]].to_i
    twice = n > 1 ? " (rolled #{n == 2 ? 'twice' : "#{n} times"}: its effect once)" : ""
    lines << "  #{i.zero? ? 'Passives     ' : '             '} #{passive['name']} (#{passive['rarity']})#{twice}: #{passive['description']}"
  end
  lines << "  Standing     " + ADLib::CIVS.values.map { |o| "#{o['name']} #{me.standing(o['faction'])}" }.join(', ')
  if ADProtection.newcomer?(me)
    left = ((me["ad_newcomer_until"].to_f - Time.now.to_f) / 3600.0).ceil
    lines << "  {bgreen}Under the capitals' protection: no other player may attack you (about #{left}h left, or until you attack one).{x}"
  end
  lines << "  {yellow}#{ADMigration.offer_text(me).lines.drop(1).first.to_s.strip}{x}" if ADMigration.offered?(me)
  ctx.reply(lines.join("\n"))
end
