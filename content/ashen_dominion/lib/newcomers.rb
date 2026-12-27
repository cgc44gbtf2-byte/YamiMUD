# frozen_string_literal: true

# (1.0.26) For newcomers among other players (data/assistance.yml): when
# protection ends and what it keeps them out of, the capitals' guides, the
# newbie channel and its moderation, and volunteer mentors.
#
# Protection itself is lib/pve.rb's: nobody may attack a protected
# character, and it ends when they attack another player. It never softens
# creatures, hazards or thirst.

module ADNewcomers
  P = ASSIST["protection"].freeze
  M = ASSIST["mentors"].freeze
  CH = ASSIST["channel"].freeze
  STAGE_NAMES = ADTechGen::STAGES

  module_function

  def stage?(c, api, stage)
    want = STAGE_NAMES.index(stage.to_s) or return false
    ADRecommend.profs(c, api).any? { |p| STAGE_NAMES.index(ADMastery.stage_name(api, c, ADLib.skill_of(p))).to_i >= want }
  end

  def hours_left(c) = ((c["ad_newcomer_until"].to_f - Time.now.to_f) / 3600.0)

  def end_protection!(c, why)
    return false unless ADProtection.newcomer?(c)

    c["ad_newcomer_until"] = nil
    c.send_text("{yellow}Your newcomer protection has ended: #{why}. Other players may attack you where that is allowed.{x}")
    true
  end

  # Progress ends it too: they are newcomers no longer.
  def check!(c, api)
    return unless ADProtection.newcomer?(c)

    w = Hash(P["ends_with"])
    if w["quests"].to_i.positive? && Hash(c.quest_log["completed"]).size >= w["quests"].to_i then end_protection!(c, "you have completed #{w['quests']} quests")
    elsif w["stage"] && stage?(c, api, w["stage"]) then end_protection!(c, "you have mastered a proficiency as far as #{w['stage']}")
    elsif w["guide"] && ADGuide.claimed?(c, w["guide"]) then end_protection!(c, "you have finished the guide")
    end
  end

  def protection_text(c, api, f)
    w = Hash(P["ends_with"])
    on = ADProtection.newcomer?(c)
    back = !on && ADProtection.respawning?(c)
    ends = ["you attack another player", w["quests"] && "you complete #{w['quests']} quests", w["stage"] && "a proficiency reaches #{w['stage']}",
            w["guide"] && "you finish the guide", "you end it: 'protection end'"].compact
    left = on ? hours_left(c) : 0
    f.lines(f.header("Newcomer protection", on ? "on" : "off"),
            if on then f.kv([["Left", left < 1 ? "less than an hour" : "about #{left.ceil} hours"], ["It means", "no other player can attack you"],
                             ["Not", "creatures, heat, thirst, aether and falls: those treat you like anyone"],
                             (P["war_objectives"] ? nil : ["Nor", "you can't take, hold or fortify a war's objectives while it lasts"]), ["Ends when", ends.join("; or ")]].compact)
            elsif back then f.wrap("You were just defeated: no player may attack you for #{((c['ad_respawn_until'].to_f - Time.now.to_f) / 60).ceil} more minutes, unless you attack one.")
            else f.wrap("You are not protected. Other players can attack you only where fighting between players is allowed: the Aetherite Fields, the Contested Reach, and wars your side is in. Never in a capital.")
            end)
  end

  # -- mentors -------------------------------------------------------------------------------------------------
  def mentor(c) = c["ad_mentor"].is_a?(Hash) ? c["ad_mentor"] : {}
  def mentee(c) = c["ad_mentee"].is_a?(Hash) ? c["ad_mentee"] : {}

  def set(c, key)
    d = (c[key].is_a?(Hash) ? c[key] : {}).dup
    yield d
    c[key] = d.empty? ? nil : d
  end

  def age_hours(c)
    t = Time.parse(c.created_at.to_s) rescue nil
    t ? (Time.now - t) / 3600.0 : 0.0
  end

  def newcomer?(c) = ADProtection.newcomer?(c) || age_hours(c) < M["newcomer_days"].to_f * 24
  def account(c) = c.account_name.to_s.downcase
  def volunteers(api) = api.engine.world.players.select { |c| mentor(c)["on"] && c.session }

  def mentor_problem(c, api)
    return "you need #{M['stage']} in a proficiency first" unless stage?(c, api, M["stage"])
    return "your character must be #{M['hours']} hours old" if age_hours(c) < M["hours"].to_f

    nil
  end

  def pair!(m, n)
    raise YamiMUD::ValidationError, "You can't mentor yourself." if m.equal?(n) || account(m) == account(n)
    raise YamiMUD::ValidationError, "#{m.name} isn't taking anyone on just now." unless mentor(m)["on"]
    raise YamiMUD::ValidationError, "#{m.name} already guides #{M['active']} newcomers." if Array(mentor(m)["with"]).size >= M["active"].to_i
    raise YamiMUD::ValidationError, "#{n.name} already has a mentor." if mentee(n)["by"]
    raise YamiMUD::ValidationError, "#{n.name} isn't a newcomer any more." unless newcomer?(n)

    set(m, "ad_mentor") { |d| d["with"] = Array(d["with"]) | [n.name] }
    set(n, "ad_mentee") { |d| d.merge!("by" => m.name, "id" => m.id, "at" => Time.now.to_i, "chapters" => 0) }
    m.send_text("{bgreen}You are now #{n.name}'s mentor. 'tell #{n.name.downcase} <message>' and 'party invite #{n.name.downcase}' are good places to begin.{x}")
    n.send_text("{bgreen}#{m.name} is now your mentor: 'tell #{m.name.downcase} <question>' any time. 'mentor end' parts you.{x}")
  end

  def part!(m, n_name)
    set(m, "ad_mentor") { |d| d["with"] = Array(d["with"]).reject { |x| x.casecmp?(n_name) } } if m
  end

  # A chapter of the guide done while mentored. Enough of them, and the
  # mentor is credited: once for that account, never their own, so many a
  # week. Credit is a count and in the end a title, nothing to trade.
  def guide_chapter!(c, _chapter, api)
    check!(c, api)
    by = mentee(c)
    return unless by["by"]

    n = by["chapters"].to_i + 1
    set(c, "ad_mentee") { |d| d["chapters"] = n }
    return unless n >= M["credit_chapters"].to_i && !by["credited"]

    m = api.engine.world.character(by["by"]) or return
    return unless m.id == by["id"] && account(m) != account(c)

    set(c, "ad_mentee") { |d| d["credited"] = true }
    credit!(m, account(c), api)
  end

  def credit!(m, acct, api)
    d = mentor(m)
    return if Array(d["for"]).include?(acct)

    week = Time.now.utc.strftime("%G-%V")
    used = d["week"] == week ? d["used"].to_i : 0
    return if used >= M["credit_per_week"].to_i

    set(m, "ad_mentor") do |x|
      x["for"] = (Array(x["for"]) + [acct]).last(200)
      x["week"] = week
      x["used"] = used + 1
      x["n"] = x["n"].to_i + 1
    end
    m.send_text("{bgreen}Someone you mentored has found their feet. That makes #{mentor(m)['n']}.{x}")
    ADGuide.give_title(m, M["title"], api) if mentor(m)["n"].to_i >= M["title_after"].to_i
  end

  # -- the channel ------------------------------------------------------------------------------------------------
  def muted_until(c) = c["ad_newbie_mute"].to_f
  def muted?(c) = muted_until(c) > Time.now.to_f
  LAST = ADWeakKeyMap.new

  # -- the capitals' guides ------------------------------------------------------------------------------------------
  def trainers_line(c, api)
    known = Array(ADLib.state(c)["proficiencies"])
    area = api.engine.world.areas[ADRoutes.own_area(c).to_s] or return nil
    rows = area.rooms.values.filter_map { |r| (t = ADRoutes.taught(r, api)).any? && [r, t] }
    return nil if rows.empty?

    here = rows.flat_map { |_, t| t.keys }.uniq
    names = ->(l) { l.map { |p| ADTech.prof_name(p) }.join(", ") }
    ["Those who train here: #{rows.map { |r, t| "#{YamiMUD::ANSI.strip(t.values.first.name)} in #{r.name}" }.join('; ')}.",
     (known & here).any? ? "They teach your #{names.(known & here)}." : nil,
     (known - here).any? ? "For #{names.(known - here)} you must go elsewhere: 'guide trainer <proficiency>'." : nil].compact.join(" ")
  end

  def merchants_line(c, api)
    area = api.engine.world.areas[ADRoutes.own_area(c).to_s] or return nil
    rows = area.rooms.values.flat_map { |r| ADRoutes.services(r).filter_map { |n, s| s["shop"] && "#{YamiMUD::ANSI.strip(n.name)} in #{r.name}" } }
    "Our merchants: #{rows.join('; ')}."
  end

  def quests_line(c, api)
    l = ADQuests.pick(ADQuests.list(c, api), 3)
    l.empty? ? "Nobody here has work for you just now." : "There is work: #{l.map { |x| "#{x[:quest].name}, from #{YamiMUD::ANSI.strip(x[:giver])} in #{x[:room].name}" }.join('; ')}."
  end

  def standing_line(c)
    civ = ADLib.civ(ADLib.char_civ(c)) or return nil
    s = c.standing(civ["faction"])
    "Your standing with the #{civ['name']} is #{s} (#{s >= 800 ? 'Exalted' : s >= 400 ? 'Honoured' : s >= 150 ? 'Citizen' : s >= 50 ? 'Trusted' : 'Known'})."
  end
end

# What protection keeps them out of: a war's objectives (warfare's own hook).
war_participant(:ad_newcomers) do |c, _what, _api|
  next nil if ASSIST.dig("protection", "war_objectives")

  ADProtection.newcomer?(c) ? "You are under newcomer protection: a war's objectives are not for you until it ends ('protection')." : nil
end

%i[quest_completed skill_rank_advanced].each do |ev|
  on(ev, priority: 95) do |e|
    c = e[:actor] || e[:entity]
    next unless c.is_a?(YamiMUD::Character)

    a = ADHooks.api(c) and ADNewcomers.check!(c, a)
  end
end

command "protection", category: "ashen dominion", usage: "protection [end]",
                      help: "Newcomer protection: how long you have it, what it does and doesn't do, and how it ends." do |ctx|
  me = ctx.actor
  case ctx.args.to_s.strip.downcase
  when "" then ctx.reply(ADNewcomers.protection_text(me, ctx.api, ctx.api.format(me)))
  when "end"
    ctx.fail!("You are not under newcomer protection.") unless ADProtection.newcomer?(me)
    ctx.reply("It can't be taken back once it has ended. Type 'protection end now' if you are sure.")
  when "end now" then ADNewcomers.end_protection!(me, "you gave it up") || ctx.fail!("You are not under newcomer protection.")
  else ctx.usage!
  end
end

# -- the newbie channel ------------------------------------------------------------------------------------------------
channel ADNewcomers::CH["name"], color: "bgreen", description: "Questions from new players, and answers from anyone who knows. 'channels #{ADNewcomers::CH['name']} off' leaves it."

on(:channel_message) do |e|
  next unless e[:channel] == ADNewcomers::CH["name"] && e[:actor].is_a?(YamiMUD::Character)

  c = e[:actor]
  why = if ADNewcomers.muted?(c) then "You can't use this channel for another #{((ADNewcomers.muted_until(c) - Time.now.to_f) / 60).ceil} minutes."
        elsif e[:message].to_s.size > ADNewcomers::CH["length"].to_i then "That is too long: #{ADNewcomers::CH['length']} characters at most."
        elsif ADNewcomers::LAST[c].to_f > Time.now.to_f - ADNewcomers::CH["seconds"].to_f then "One moment between messages, please."
        end
  if why
    c.send_text(why)
    next e.cancel!
  end
  ADNewcomers::LAST[c] = Time.now.to_f
end

command "newbiemod", capability: "admin", category: "admin", abbrev: false, usage: "newbiemod [mute <player> [minutes] | unmute <player> | list]",
                     help: "Moderate the newbie channel: keep a player off it for a while (60 minutes unless you say)." do |ctx|
  word, name, mins = ctx.argv
  who = name && (ctx.world.character(name) || ctx.fail!("No such player online."))
  case word.to_s.downcase
  when "", "list"
    l = ctx.world.players.select { |c| ADNewcomers.muted?(c) }
    ctx.reply(l.empty? ? "Nobody online is muted there." : l.map { |c| "#{c.name}: #{((ADNewcomers.muted_until(c) - Time.now.to_f) / 60).ceil} minutes" }.join("\n"))
  when "mute"
    ctx.usage! unless who
    n = (mins || 60).to_i.clamp(1, 60 * 24 * 30)
    who["ad_newbie_mute"] = Time.now.to_f + n * 60
    YamiMUD::Log.audit("NEWBIE #{ctx.actor.name} muted #{who.name} for #{n} minutes")
    who.send_text("{yellow}You have been taken off the newbie channel for #{n} minutes.{x}")
    ctx.reply("#{who.name} is off the newbie channel for #{n} minutes.")
  when "unmute"
    ctx.usage! unless who
    who["ad_newbie_mute"] = nil
    YamiMUD::Log.audit("NEWBIE #{ctx.actor.name} unmuted #{who.name}")
    ctx.reply("#{who.name} may use the newbie channel again.")
  else ctx.usage!
  end
end

command "mentor", aliases: %w[mentors], category: "ashen dominion", usage: "mentor [on | off | ask <player> | accept <player> | end [<player>]]",
                  help: "Experienced players who offer to help newcomers: see who is there, ask one, or volunteer." do |ctx|
  me = ctx.actor
  api = ctx.api
  f = api.format(me)
  word, name = ctx.argv
  other = lambda do
    ctx.usage! unless name
    ctx.world.players.find { |c| c.name.casecmp?(name) && c.session } || ctx.fail!("#{name.capitalize} isn't here now.")
  end
  case word.to_s.downcase
  when "", "list"
    list = ADNewcomers.volunteers(api).map { |c| [c.name, ADLib.civ(ADLib.char_civ(c))&.dig("name").to_s, "#{Array(ADNewcomers.mentor(c)['with']).size} of #{ADNewcomers::M['active']}"] }
    by = ADNewcomers.mentee(me)["by"]
    with = Array(ADNewcomers.mentor(me)["with"])
    ctx.reply(f.lines(f.header("Mentors"), by ? "Your mentor is #{by}." : nil, with.any? ? "You are mentoring #{with.join(', ')}." : nil,
                      list.empty? ? f.wrap("No mentor is about just now. Ask on the newbie channel: 'newbie <question>'.") : f.table(list, headers: ["Mentor", "Of", "Guiding"]),
                      "", f.hint("'mentor ask <player>' asks one; 'mentor on' offers your own help.")))
  when "on"
    why = ADNewcomers.mentor_problem(me, api) and ctx.fail!("Thank you, but #{why}.")
    ADNewcomers.set(me, "ad_mentor") { |d| d["on"] = true }
    ctx.reply("You are on the list of mentors. Newcomers can ask for you, and you will be told; 'mentor off' takes you off it.")
  when "off"
    ADNewcomers.set(me, "ad_mentor") { |d| d.delete("on") }
    ctx.reply("You are off the list of mentors. Anyone you already guide keeps you until 'mentor end <player>'.")
  when "ask"
    m = other.call
    ctx.fail!("#{m.name} isn't on the list of mentors.") unless ADNewcomers.mentor(m)["on"]
    ctx.fail!("You already have a mentor: #{ADNewcomers.mentee(me)['by']}.") if ADNewcomers.mentee(me)["by"]
    ctx.fail!("Mentors are for newcomers. The newbie channel is open to everyone.") unless ADNewcomers.newcomer?(me)
    ctx.fail!("You can't mentor yourself.") if ADNewcomers.account(m) == ADNewcomers.account(me)
    ADNewcomers.set(me, "ad_mentee") { |d| d["asked"] = m.name }
    m.send_text("{bgreen}#{me.name} asks you to be their mentor. 'mentor accept #{me.name.downcase}' agrees.{x}")
    ctx.reply("You ask #{m.name}. They will answer when they can.")
  when "accept"
    n = other.call
    ctx.fail!("#{n.name} hasn't asked you.") unless ADNewcomers.mentee(n)["asked"].to_s.casecmp?(me.name)
    begin
      ADNewcomers.pair!(me, n)
      ADNewcomers.set(n, "ad_mentee") { |d| d.delete("asked") }
    rescue YamiMUD::ValidationError => e
      ctx.fail!(e.message)
    end
  when "end"
    by = ADNewcomers.mentee(me)["by"]
    if name && Array(ADNewcomers.mentor(me)["with"]).any? { |x| x.casecmp?(name) }
      ADNewcomers.part!(me, name)
      if (n = ctx.world.players.find { |c| c.name.casecmp?(name) })
        ADNewcomers.set(n, "ad_mentee") { |d| %w[by id at].each { |k| d.delete(k) } }
        n.send_text("#{me.name} is no longer your mentor.")
      end
      ctx.reply("You are no longer #{name.capitalize}'s mentor.")
    elsif by
      m = ctx.world.players.find { |c| c.name == by }
      ADNewcomers.part!(m, me.name)
      m&.send_text("#{me.name} is no longer in your care.")
      ADNewcomers.set(me, "ad_mentee") { |d| %w[by id at].each { |k| d.delete(k) } }
      ctx.reply("#{by} is no longer your mentor.")
    else ctx.fail!("You have no mentor, and nobody of that name in your care.")
    end
  else ctx.usage!
  end
end

# A pair one of them left while the other was away is put right at login.
on(:character_login, priority: 95) do |e|
  c = e[:character]
  next unless c.is_a?(YamiMUD::Character)

  by = ADNewcomers.mentee(c)
  m = by["by"] && c.world&.players&.find { |x| x.name == by["by"] }
  if m && Array(ADNewcomers.mentor(m)["with"]).none? { |x| x.casecmp?(c.name) }
    ADNewcomers.set(c, "ad_mentee") { |d| %w[by id at].each { |k| d.delete(k) } }
  end
end

# -- the guides of the three capitals (data/newcomers.yml) ----------------------------------------------------------------
# One conversation, in each one's voice; what they say of trainers,
# merchants and work is looked up for whoever asks.
AD_GUIDE_VOICES = {
  "guide_kharn" => {
    hello: "New to the Bastion? Then you're mine for a few minutes. Ask. It's cheaper than finding out.",
    outsider: "You're not one of ours, but water's water and advice is advice. What do you need?",
    grow: "You are what you practise. Use a proficiency and it grows; pay a trainer and it grows faster. Nobody here will tell you what you must be. ('recommend' for ideas.)",
    gear: "Look after what you carry and compare before you buy: 'compare <item>'. Heavy plate on weak shoulders is a coffin with straps.",
    survive: "Water. Then shade. Then water again. 'survival' tells you how you stand. If the air glows blue, you walk the other way.",
    home: "There's a homestead out there with your name on it. A short walk past the Iron Gate. 'guide homestead' and you'll find it.",
    world: "Three civilizations, one desert. Do us good and doors open; do the others good and theirs do too. 'reputation' keeps score.",
    train: "The Drill Hall, west of the barracks. Steel posts, a target on a rail and a frame that hits back. Break them if you can. You can't.",
    bye: "Off you go, then. Drink something."
  },
  "guide_hollowmere" => {
    hello: "You came down the stair. That is the hardest part. What would you like to understand?",
    outsider: "You carry another city's dust. You are welcome here all the same. What would you like to understand?",
    grow: "What you attend to grows. Use an art and it deepens; sit with a teacher and it deepens sooner. No one here will name you a kind of person. ('recommend' offers thoughts.)",
    gear: "A thing suits you or it does not, whatever it is worth. 'compare <item>' lets you see before you choose.",
    survive: "The desert asks for water, always. 'survival' will tell you how much of you it has taken. And do not linger where the light is blue, however lovely it is.",
    home: "A place has been kept for you above, a little way from the canyon. 'guide homestead' shows the path.",
    world: "Three peoples remember the same water differently. Kindness to one is noticed by the others. 'reputation' shows how you are remembered.",
    train: "In the Resonance Choir the stone forgives. We keep targets there now; strike them, and be struck, and learn. Nothing there can harm you.",
    bye: "Go gently. We will hear your steps when you come back."
  },
  "guide_meridian" => {
    hello: "Welcome to the Spire! First advice is free, and so is all the rest. What do you need?",
    outsider: "Visiting? Lovely, visitors spend money. What can I tell you?",
    grow: "Think of proficiencies as investments: use them and they pay, train them and they pay faster. No fixed careers here, we find it bad for business. ('recommend' has suggestions.)",
    gear: "Never buy on the badge alone. 'compare <item>' puts it next to what you have, line by line.",
    survive: "Hydration first: 'survival' has the figures. Heat, storms, aether. If something is glowing blue, it's worth a fortune and it's bad for you.",
    home: "You've a homestead! Fully registered, just past the Transit Gate. 'guide homestead' for directions.",
    world: "Three civilizations and we trade with all of them. Good standing means better doors. 'reputation' has your numbers.",
    train: "The Firing Range, east of the Hab Ring. Targets, a post and a very polite sparring machine. No charge, no prizes.",
    bye: "Mind how you go! And keep your receipts."
  }
}.freeze

AD_GUIDE_VOICES.each do |id, v|
  civ = ADLib.load("newcomers").dig("guides", id, "civ")
  home = ->(t) { ADLib.char_civ(t.player) == civ }
  back = [{ text: "Something else.", to: "ask" }, { text: "That's all. Thank you.", to: "end" }]
  topic = ->(text, *lines) { { text: text, do: lines, choices: back } }
  menu = [{ text: "How do I get better at things?", to: "grow" }, { text: "Who can train me?", to: "trainers" }, { text: "Where can I practise fighting?", to: "train" },
          { text: "What about equipment?", to: "gear" }, { text: "Who sells what I need?", to: "merchants" }, { text: "How do I stay alive out there?", to: "survive" },
          { text: "Is there work for me?", to: "work" }, { text: "Where do I live?", to: "home" }, { text: "What should I know about the civilizations?", to: "world" },
          { text: "What should I do next?", to: "next" }, { text: "Goodbye.", to: "bye" }]
  dialogue :"ad_#{id}", name: ADLib.load("newcomers").dig("guides", id, "name"), start: "hello", nodes: {
    hello: { redirect: [{ if: [->(t) { !home.(t) }], to: "outsider" }], text: v[:hello], choices: menu },
    outsider: { text: v[:outsider], choices: menu },
    ask: { choices: menu },
    grow: topic.(v[:grow]),
    trainers: topic.("Whoever you like, if you can pay. ('guide trainer <proficiency>' leads to one.)", ->(t) { ADNewcomers.trainers_line(t.player, t.api) }),
    train: topic.(v[:train], ->(_t) { "('guide route training' shows the way.)" }),
    gear: topic.(v[:gear]),
    merchants: topic.("Here is who sells what. ('guide merchant <goods>' finds one thing.)", ->(t) { ADNewcomers.merchants_line(t.player, t.api) }),
    survive: topic.(v[:survive], ->(t) { "(You are at #{ADAssist.pct(t.player, t.api, :hydration)}% water now.)" }),
    work: topic.("Let me see.", ->(t) { ADNewcomers.quests_line(t.player, t.api) }, ->(_t) { "('guide quests' lists more.)" }),
    home: topic.(v[:home]),
    world: topic.(v[:world], ->(t) { ADNewcomers.standing_line(t.player) }),
    next: topic.("Here is what I'd do.", ->(t) { ADGuide.start!(t.player, t.api); ADGuide.next_line(t.player, t.api, t.api.format(t.player)) }),
    bye: { text: v[:bye], end: true }
  }
end
