# frozen_string_literal: true

# (1.0.36) What the help pages of skills, techniques, states and passives
# say beyond the engine's own reading of the definitions
# (YamiMUD::Presentation::Reference): the descriptions in
# data/reference.yml, and in words what this game's scripts do for a
# technique (lib/techniques.rb). Loaded after everything that defines them.
module ADReference
  WORDS = ADLib.load("reference").freeze

  module_function

  def span(seconds) = seconds.to_f >= 120 ? "#{(seconds.to_f / 60).round} minutes" : "#{seconds.to_i} seconds"

  # The sentences for a technique's `ad` effects.
  def notes(a)
    ad = a["ad"] || {}
    out = []
    if (d = ad["dot"])
      word = { "slashing" => "bleeding", "piercing" => "bleeding", "fire" => "burning" }[d["type"].to_s] || "hurting"
      out << "Leaves its target #{word} for 8 seconds: more damage every 2 seconds, whatever they do. Used again, it starts over."
    end
    if (r = ad["regen"])
      out << "Then mends #{r['amount'].to_i} more health every #{r['interval'].to_i} seconds, #{r['ticks'].to_i} times#{r['to'].to_s == 'allies' ? ', for you and your allies here' : ''}."
    end
    out << "Uncovers whoever is hiding here." if ad["reveal"]
    (n = ADAuras.note(a["id"])) && out << n # (1.0.38)
    if (s = ad["summon"])
      out << "Calls #{s['kind'].to_s.match?(/\A[aeiou]/) ? 'an' : 'a'} #{s['kind'].to_s.tr('_', ' ')} to fight beside you for #{span(s['duration'])}. One summoned ally at a time."
    end
    out << "A transformation: a new one takes the place of the last." if ad["transform"]
    if (p = ad["protect"])
      out << "Shelters you and your allies here from #{p.map { |k, v| "#{k} (#{v.to_i}%)" }.join(', ')} for #{span(ad['duration'])}."
    end
    out << "Everything you buy costs #{ad['discount'].to_i}% less for #{span(ad['duration'])}." if ad["discount"]
    out << "Whatever you sell fetches #{ad['sale'].to_i}% more for #{span(ad['duration'])}." if ad["sale"]
    out << "Stops #{Array(ad['cure']).map { |k| { 'bleed' => 'bleeding' }[k] || k }.join(' and ')}." if ad["cure"]
    out << "Repairs #{ad['vehicle_repair'].to_i}% of the machine you are aboard, unless it is a wreck." if ad["vehicle_repair"]
    if (c = ad["companion"])
      out << "Mends #{c['heal'].to_i}% of the health of the companions with you." if c["heal"].to_f.positive?
      out << "Deepens your bond with them." if c["bond"].to_f.positive?
    end
    out
  end

  # A passive in words: what it adds for good.
  def passive_words(p)
    stat = ->(id) { id.to_s.split("_").map(&:capitalize).join(" ") }
    out = Array(p["mods"]).map do |m|
      what = m["resource"] ? "#{stat.(m['resource'])}#{m['target'].to_s == 'regen' ? ' recovery' : ''}" : stat.(m["stat"])
      "#{'+' if m['value'].to_f >= 0}#{m['value']}#{'%' if m['op'].to_s == 'percent'} #{what}"
    end
    Hash(p["survival"]).each { |k, v| out << (k == "hydration_decay" ? "#{v.abs}% #{v.negative? ? 'less' : 'more'} water lost" : "#{v}% protection from #{k == 'toxic' ? 'toxins' : k}") }
    # (1.0.42) what a flag stands for
    set = Hash(ADLib.setting(:passives))
    Array(p["flags"]).each do |f|
      out << "10% off wherever a good haggler is known" if f == "ad_bargainer"
      out << "#{set['merchant_prince']}% off everything you buy and #{set['merchant_prince']}% more for what you sell" if f == "ad_merchant_prince"
      out << "#{set['master_builder']}% more done each time you work on a building" if f == "ad_master_builder"
    end
    Hash(p["xp"]).each { |k, v| out << "#{v}% faster progress in #{ADLib::PROFS.key?(k) ? ADTech.prof_name(k) : stat.(k)}" }
    out
  end
end

ADReference::WORDS["skills"].each { |id, text| configure_rpg_skill id.to_sym, description: text }
ADLib::PROFS.each do |id, p|
  next unless p["description"]

  sid = ADLib.skill_of(id).to_s
  # (1.0.42) what mastering a weapon does for ordinary attacks with it
  spec = AD_SPECIALISTS[sid]
  more = spec && "The better you are, the more often you strike with one: up to #{(spec['max'].to_f * 100).round}% more at Master."
  configure_rpg_skill sid.to_sym, description: [p["description"], more].compact.join(" ")
end
ADReference::WORDS["techniques"].each { |id, text| configure_skill_technique id.to_sym, description: text }
ADReference::WORDS["states"].each { |id, text| configure_combat_state id.to_sym, description: text }

AD_TECH.each_value do |a|
  notes = ADReference.notes(a)
  configure_combat_action a["id"].to_sym, does: notes unless notes.empty?
end

# The passives, each its own page ('help thick hide', 'help passive ...').
%w[common rare legendary].each do |rarity|
  Array(ADLib.load("passives")[rarity]).each do |p|
    gives = ADReference.passive_words(p)
    who = p["any"] ? "Anyone can be born with it." : "Those who start with #{Array(p['proficiencies']).map { |x| ADTech.prof_name(x) }.first(6).join(', ')} may be born with it."
    help_topic :"passive_#{p['id']}", title: p["name"], reference: "passive",
                                      text: [p["description"], gives.empty? ? nil : "#{gives.join('; ')}.", "A #{rarity} passive. #{who}", "'passives' shows yours."].compact.join("\n\n")
  end
end

# Companions' own techniques and passives ('help companion plated charge').
ADLib.load("companion_techniques")["companions"].each do |cid, list|
  list.each do |kind, (name, text, _)|
    next unless name.is_a?(String) && text.is_a?(String)

    help_topic :"companion_#{cid}_#{kind}", title: name, reference: "companion",
                                            text: "#{text}\n\n#{kind.capitalize == 'Ultimate' ? 'The greatest technique' : "A technique (#{kind})"} of the #{cid.tr('_', ' ')}. It uses its own statistics, stamina and cooldowns."
  end
end
ADLib.load("companion_passives")["passives"].each do |pid, p|
  help_topic :"companion_passive_#{pid}", title: p["name"], reference: "companion", text: "#{p['description']}\n\nA companion's passive. 'passives' shows those of the companions with you."
end
