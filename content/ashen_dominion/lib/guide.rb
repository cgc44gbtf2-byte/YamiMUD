# frozen_string_literal: true

# (1.0.26) The beginner guide (data/guide.yml): six chapters of objectives
# that are noticed as they happen, whatever the character is doing and in
# any order. It never asks for anything to be done, bars nothing, and pays
# each chapter's reward once per character.
#
# Kept in char["ad_guide"]: "done" {objective => when}, "claimed" {chapter
# => rewards still owed}, "skipped" [chapters], "off" (true: no messages),
# "titles". 'guide reset' empties "done" and "skipped" and keeps "claimed",
# so nothing is ever paid twice.

GUIDE = ADLib.load("guide").freeze

module ADGuide
  CHAPTERS = GUIDE["chapters"].freeze
  # objective => [chapter, definition]
  OBJECTIVES = CHAPTERS.flat_map { |ch, d| d["objectives"].map { |id, o| [id, [ch, o]] } }.to_h.freeze
  # "command" => [[objective, pattern], ...]
  BY_COMMAND = OBJECTIVES.flat_map { |id, (_, o)| Array(o["commands"]).map { |cmd, re| [cmd, id, Regexp.new(re.to_s, Regexp::IGNORECASE)] } }
                         .group_by(&:first).transform_values { |l| l.map { |_, id, re| [id, re] } }.freeze
  # what lib/guide.rb watches for => objectives
  BY_EVENT = OBJECTIVES.flat_map { |id, (_, o)| Array(o["event"]).map { |ev| [ev, id] } }.group_by(&:first).transform_values { |l| l.map(&:last) }.freeze

  # Facts on record that prove an objective was done before the guide.
  HAD = {
    "kills" => ->(c, api) { ADLegacy.record(api, c, "ad_kills").positive? },
    "quests" => ->(c, _api) { Hash(c.quest_log["completed"]).any? },
    "gathered" => ->(c, api) { ADLegacy.record(api, c, "ad_gathered").positive? },
    "wandered" => ->(c, api) { c.explored.any? { |id| (r = api.engine.world.room(id)) && open_world?(r, api) } },
    "settled" => ->(c, api) { c.explored.any? { |id| (r = api.engine.world.room(id)) && settlement?(r) } }
  }.freeze

  module_function

  def data(c) = c["ad_guide"].is_a?(Hash) ? c["ad_guide"] : {}

  def update(c)
    d = data(c).dup
    yield d
    c["ad_guide"] = d
  end

  # Kept for everyone who began the guide: a new character, or one who
  # turned to it ('guide', 'assistance beginner').
  def started?(c) = !data(c).empty?
  def silent?(c) = data(c)["off"] || !ASSIST.dig("levels", ADAssist.level(c), "guide")

  def start!(c, api)
    return if started?(c)

    update(c) { |d| d["done"] = {} }
    OBJECTIVES.each do |id, (_, o)|
      h = o["had"] && HAD[o["had"]]
      note(c, id) if h && YamiMUD.best_effort("guide: #{id}") { h.call(c, api) }
    end
  end

  def done?(c, id) = Hash(data(c)["done"]).key?(id)
  def note(c, id) = update(c) { |d| d["done"] = Hash(d["done"]).merge(id => ADAssist.now.round) }

  def applies?(c, o, api)
    case o["if"]
    when "companion" then api.engine.companions.companions_of(c).any?
    when "homestead" then !ADSettlement.of(c, api).nil?
    else true
    end
  end

  def objectives(c, chapter, api) = CHAPTERS[chapter]["objectives"].select { |id, o| done?(c, id) || applies?(c, o, api) }
  def finished?(c, chapter, api) = objectives(c, chapter, api).all? { |id, _| done?(c, id) }
  def skipped?(c, chapter) = Array(data(c)["skipped"]).include?(chapter)
  def claimed?(c, chapter) = Hash(data(c)["claimed"]).key?(chapter)
  def current(c, api) = CHAPTERS.keys.find { |ch| !skipped?(c, ch) && !finished?(c, ch, api) }

  # -- noticing ----------------------------------------------------------------------------------------------

  def happened(c, event, api) = Array(BY_EVENT[event.to_s]).each { |id| complete!(c, id, api) }

  def complete!(c, id, api)
    return unless c.is_a?(YamiMUD::Character) && started?(c) && !done?(c, id) && ADLib.step_done?(c, "complete")

    note(c, id)
    ch, o = OBJECTIVES[id]
    all = objectives(c, ch, api)
    n = all.count { |x, _| done?(c, x) }
    tell(c, api, "#{o['do']}: done. (#{CHAPTERS[ch]['name']}, #{n} of #{all.size})") if n < all.size
    finish!(c, ch, api) if n == all.size
  end

  def tell(c, api, text)
    return if silent?(c)

    f = api.format(c)
    c.send_text(f.wrap(f.success(text)))
  end

  # A chapter's last objective: its reward, once ever.
  def finish!(c, ch, api)
    return if claimed?(c, ch)

    owed = owed_for(c, ch, api)
    update(c) { |d| d["claimed"] = Hash(d["claimed"]).merge(ch => owed) } # (recorded before anything is given)
    f = api.format(c)
    c.send_text(f.wrap(f.success("Chapter complete: #{CHAPTERS[ch]['name']}.")))
    pay!(c, ch, api)
    nxt = current(c, api)
    c.send_text(f.wrap(f.hint(nxt ? "Next: #{CHAPTERS[nxt]['name']}. 'guide next' shows where to begin." : "That was the last chapter. The desert is yours."))) unless silent?(c)
    ADNewcomers.guide_chapter!(c, ch, api)
  end

  def owed_for(c, ch, api)
    r = Hash(CHAPTERS[ch]["reward"])
    out = Array(r["items"]).map { |i| "item:#{i}" }
    if r["ammunition"] && (spec = ammunition(c, api)) then out << "item:#{spec}" end
    out << "drams:#{r['drams']}" if r["drams"]
    out << "legacy:#{r['legacy']}" if r["legacy"]
    out << "title:#{r['title']}" if r["title"]
    out
  end

  # Rounds for what their first kit brought, if it brought a gun.
  def ammunition(c, api)
    Array(ADLib.state(c)["proficiencies"]).flat_map { |p| Array(ADLib::PROFS.dig(p, "kit")) }
                                          .find { |s| api.engine.world.prototype(ADLib.parse_item(s).first)&.data&.dig("gear", "ammo") }
  end

  # Gives what is owed, striking each off before the next: interrupted, the
  # rest comes at the next login and nothing comes twice.
  def pay!(c, ch, api)
    got = []
    Array(Hash(data(c)["claimed"])[ch]).each do |spec|
      kind, what = spec.split(":", 2)
      update(c) { |d| d["claimed"] = Hash(d["claimed"]).merge(ch => Array(Hash(d["claimed"])[ch]) - [spec]) }
      ok = begin
        case kind
        when "item"
          item = ADLib.give(api, what, c)
          got << "#{YamiMUD::ANSI.strip(item.name)}#{(n = ADLib.parse_item(what)[1]) > 1 ? " (#{n})" : ''}" if item
          item
        when "drams"
          api.engine.economy.reward(c, ADLib.currency, what.to_i, source: "newcomers_guide", op: "guide:#{c.id}:#{ch}")
          got << "#{what} drams"
        when "legacy" then ADLegacy.award(c, api, what.to_i, "the newcomers' guide") && true
        when "title" then give_title(c, what, api)
        end
      rescue StandardError => e
        YamiMUD::Log.error("[ashen_dominion] guide reward #{spec} for #{c.name}: #{e.class}: #{e.message}")
        nil
      end
      next if ok

      update(c) { |d| d["claimed"] = Hash(d["claimed"]).merge(ch => Array(Hash(d["claimed"])[ch]) | [spec]) }
    end
    c.send_text("{yellow}You receive #{got.join(', ')}.{x}") unless got.empty?
  end

  def give_title(c, id, api)
    return true if api.achievements.holds_title?(c, "ad_#{id}")

    api.achievements.grant_title!(c, "ad_#{id}")
    true
  rescue YamiMUD::ValidationError
    true # (already held)
  end

  def pay_owed!(c, api) = Hash(data(c)["claimed"]).each { |ch, owed| pay!(c, ch, api) if CHAPTERS.key?(ch) && Array(owed).any? }

  # -- places --------------------------------------------------------------------------------------------------

  def open_world?(room, api) = room.area && room.area.props&.dig("ad_civ").nil? && room.id.start_with?("ad_") && room.area.key != "ad_frontier" && !ADOutskirts.outskirts?(api, room)
  def settlement?(room) = GUIDE["settlements"].include?(room.id) || GUIDE["settlements"].include?(room.area&.key)

  # -- pages --------------------------------------------------------------------------------------------------------

  def bar(c, f, ch, api)
    all = objectives(c, ch, api)
    f.progress(all.count { |id, _| done?(c, id) }, all.size)
  end

  def chapter_text(c, api, ch, f = api.format(c))
    d = CHAPTERS[ch]
    n = CHAPTERS.keys.index(ch) + 1
    rows = objectives(c, ch, api).map { |id, o| [f.status(done?(c, id)), o["do"], done?(c, id) ? "" : f.c(:dim, o["how"])] }
    f.lines(f.header("Chapter #{n}: #{d['name']}", skipped?(c, ch) ? "skipped" : nil), f.wrap(d["about"]), "",
            f.sr? ? rows.map { |s, w, how| "#{w}: #{s == 'yes' ? 'done' : 'not yet'}#{how.empty? ? '' : ". #{how}"}" }.join("\n") : f.table(rows))
  end

  def overview(c, api)
    f = api.format(c)
    ch = current(c, api)
    unless ch
      return f.lines(f.header("The newcomers' guide", "complete"), f.wrap("You have finished every chapter you meant to. #{recommend_words}"))
    end
    f.lines(chapter_text(c, api, ch, f), "", next_line(c, api, f), f.wrap(f.hint("'guide chapters' lists them all; 'guide combat', 'survival', 'equipment', 'homestead' and 'quests' explain one thing each.")))
  end

  def recommend_words = "'recommend' and 'guide quests' suggest what to do from here."

  def next_objective(c, api)
    ch = current(c, api) or return nil
    objectives(c, ch, api).find { |id, _| !done?(c, id) }
  end

  def next_line(c, api, f)
    _, o = next_objective(c, api)
    o ? f.wrap("Next: #{o['do']}. #{f.command(o['how'])}") : f.wrap(recommend_words)
  end

  def progress(c, api)
    f = api.format(c)
    rows = CHAPTERS.map { |ch, d| [d["name"], bar(c, f, ch, api), claimed?(c, ch) ? "complete" : (skipped?(c, ch) ? "skipped" : "")] }
    total = CHAPTERS.keys.flat_map { |ch| objectives(c, ch, api).keys }
    f.lines(f.header("Guide progress", "#{total.count { |id| done?(c, id) }} of #{total.size}"), f.table(rows), "", next_line(c, api, f))
  end

  def chapters(c, api)
    f = api.format(c)
    f.lines(*CHAPTERS.keys.flat_map { |ch| [chapter_text(c, api, ch, f), ""] }[0..-2])
  end

  def page(c, api, id)
    p = GUIDE.dig("pages", id)
    f = api.format(c)
    more = page_facts(c, api, id, f)
    f.lines(f.header(p["title"]), *p["text"].strip.split(/\n\s*\n/).flat_map { |para| [f.wrap(para.tr("\n", " ").squeeze(" ")), ""] }, more && [more, ""],
            f.table(p["commands"].map { |cmd, w| [f.command(cmd.gsub(/[{}]/, "")), w] }))
  end

  # A line of the character's own under a page.
  def page_facts(c, api, id, f)
    case id
    when "survival" then f.wrap("Now: #{ADAssist.pct(c, api, :hydration)}% water, #{ADAssist.pct(c, api, :aether_exposure)}% aether. #{ADAssist.water_action(c) if ADAssist.pct(c, api, :hydration) < 60}")
    when "combat"
      cats = Array(ADLib.state(c)["proficiencies"]).filter_map { |p| ADLib::PROFS.dig(p, "category") }.tally.max_by(&:last)&.first
      cats && f.wrap("With what you know: #{ASSIST.dig('strategies', cats)}")
    when "homestead"
      st = ADSettlement.of(c, api)
      f.wrap(st ? "Yours is #{st['name']}." : "You hold none now: a homestead can be built where building is allowed ('build blueprints').")
    when "heirloom" then (i = ADShow.heirloom(c, api)) && f.wrap("Yours: #{YamiMUD::ANSI.strip(i.name)}, lineage #{ADShow.lineage(api, i)}, with #{api.gear.resource_balance(c, 'legacy').round} Legacy to spend.")
    end
  end

  def find_chapter(word)
    w = word.to_s.downcase.strip
    keys = CHAPTERS.keys
    return keys[w.to_i - 1] if w.match?(/\A[1-9]\z/) && keys[w.to_i - 1]

    keys.find { |k| k == w || CHAPTERS[k]["word"] == w || CHAPTERS[k]["name"].downcase == w } ||
      (w.size > 2 ? keys.find { |k| CHAPTERS[k]["name"].downcase.include?(w) } : nil)
  end

  def capital_word(c) = ADLib.civ(ADLib.char_civ(c))&.dig("capital") || "your capital"
end

command "guide", category: "ashen dominion",
                 usage: "guide [next | progress | chapters | <chapter> | <topic> | route <place> | trainer <proficiency> | merchant <goods> | skip | reset | off]",
                 help: "The newcomers' guide: what to learn next, short explanations, and directions to people and places." do |ctx|
  me = ctx.actor
  api = ctx.api
  ADGuide.start!(me, api)
  word, rest = ctx.args.to_s.strip.split(/\s+/, 2)
  word = word.to_s.downcase
  way = ->(q) { ctx.reply(ADRoutes.text(me, api, *ADRoutes.find(me, api, q))) }
  case word
  when "" then ctx.reply(ADGuide.overview(me, api))
  when "next"
    f = api.format(me)
    ch = ADGuide.current(me, api)
    ctx.reply(ch ? f.lines(ADGuide.next_line(me, api, f), f.hint("(#{ADGuide::CHAPTERS[ch]['name']})")) : ADGuide.next_line(me, api, f))
  when "progress" then ctx.reply(ADGuide.progress(me, api))
  when "chapters", "all" then ctx.reply(ADGuide.chapters(me, api))
  when "chapter"
    ch = ADGuide.find_chapter(rest) or ctx.fail!("Which chapter? 1 to #{ADGuide::CHAPTERS.size}, or its name: 'guide chapters'.")
    ctx.reply(ADGuide.chapter_text(me, api, ch))
  when "route", "way", "directions", "path" then way.(rest)
  when "trainer", "trainers" then way.("trainer #{rest}".strip)
  when "merchant", "merchants", "shop" then way.("merchant #{rest}".strip)
  when "shelter", "capital" then way.(word)
  when "homestead"
    f = api.format(me)
    ctx.reply(f.lines(ADGuide.page(me, api, "homestead"), ADSettlement.of(me, api) && ["", ADRoutes.text(me, api, *ADRoutes.home(me, api))]))
  when "quests", "quest" then ctx.reply(ADQuests.text(me, api))
  when "skip"
    ch = rest ? ADGuide.find_chapter(rest) : ADGuide.current(me, api)
    ctx.fail!(rest ? "There is no chapter called #{rest}." : "There is nothing left to skip.") unless ch
    ADGuide.update(me) { |d| d["skipped"] = Array(d["skipped"]) | [ch] } unless ADGuide.finished?(me, ch, api)
    f = api.format(me)
    ctx.reply(f.lines("#{ADGuide::CHAPTERS[ch]['name']} is set aside. Its objectives still count if you do them, and it still pays when they are all done.", ADGuide.next_line(me, api, f)))
  when "reset"
    ADGuide.update(me) do |d|
      d["done"] = {}
      d["skipped"] = []
      d.delete("off")
    end
    ctx.reply("The guide starts over. Rewards you have had are not given again.")
  when "off"
    ADGuide.update(me) { |d| d["off"] = true }
    ctx.reply("The guide will no longer speak up. It still keeps count: 'guide' any time, 'guide on' to hear from it again.")
  when "on"
    ADGuide.update(me) { |d| d.delete("off") }
    ctx.reply(ADGuide.silent?(me) ? "The guide is on, but your assistance level keeps it quiet: 'assistance beginner'." : "The guide will tell you as you go. 'guide next' shows where to begin.")
  when "permission", "permissions" then ctx.reply(ADGuide.page(me, api, "permissions"))
  else
    if GUIDE["pages"].key?(word) then ctx.reply(ADGuide.page(me, api, word))
    elsif (ch = ADGuide.find_chapter(ctx.args)) then ctx.reply(ADGuide.chapter_text(me, api, ch))
    else ctx.fail!("The guide has no '#{ctx.args}'. Topics: #{GUIDE['pages'].keys.join(', ')}, quests. For places: 'guide route <place>'.")
    end
  end
end

# -- what it watches ---------------------------------------------------------------------------------------------

on(:command_completed) do |e|
  c = e[:actor]
  list = ADGuide::BY_COMMAND[e[:command]] or next
  next unless c.is_a?(YamiMUD::Character) && ADGuide.started?(c)

  api = ADHooks.api(c) or next
  list.each { |id, re| ADGuide.complete!(c, id, api) if re.match?(e[:args].to_s) }
end

on(:actor_entered, priority: 60) do |e|
  c = e[:actor]
  room = e[:room]
  next unless c.is_a?(YamiMUD::Character) && room && ADGuide.started?(c)

  api = ADHooks.api(c) or next
  out = !ADSurvival.indoors?(api, room)
  home = room.area&.props&.dig("ad_civ")
  ADGuide.happened(c, :training_ground, api) if ADRoutes.target?(room)
  ADGuide.happened(c, :trainer, api) if api.rpg.trainers_here(c).any?
  ADGuide.happened(c, :protected_outside, api) if out && home.nil? && ADSurvival.protection(c, api).values.sum.positive?
  ADGuide.happened(c, :came_inside, api) if !out && e[:from] && e[:direction] && # (walked: not carried home after a defeat)
                                              !ADSurvival.indoors?(api, e[:from]) && e[:from].area&.props&.dig("ad_civ").nil?
  ADGuide.happened(c, :homestead, api) if ADRoutes.own_home?(c, room, api)
  ADGuide.happened(c, :open_world, api) if ADGuide.open_world?(room, api)
  ADGuide.happened(c, :settlement, api) if ADGuide.settlement?(room)
end

on(:combat_damage_applied, priority: 60) do |e|
  api = ADHooks.api or next
  by = e[:outcome]&.controller || e[:outcome]&.attacker
  ADGuide.happened(by, :hit, api) if by.is_a?(YamiMUD::Character) && !by.equal?(e[:target]) && ADGuide.started?(by)
  [by, e[:target]].grep(YamiMUD::Character).each do |c|
    foe = c.equal?(by) ? e[:target] : by
    ADGuide.happened(c, :elite, api) if ADGuide.started?(c) && foe.respond_to?(:props) && %w[elite boss world_boss].include?(foe.props&.dig("ad_rank"))
  end
end

on(:technique_used, priority: 60) { |e| (a = ADHooks.api) && Array(e[:act]&.targets).any? && ADGuide.happened(e[:entity], :technique, a) if e[:entity].is_a?(YamiMUD::Character) }
on(:combat_defense_succeeded, priority: 60) { |e| (d = e[:outcome]&.defender).is_a?(YamiMUD::Character) && (a = ADHooks.api) && ADGuide.happened(d, :defended, a) }
on(:combat_reward_distributed, priority: 60) do |e|
  api = ADHooks.api or next
  api.engine.world.players.each { |c| ADGuide.happened(c, :victory, api) if Hash(e[:shares]).key?(c.id) }
end
on(:technique_learned, priority: 60) { |e| (a = ADHooks.api) && ADGuide.happened(e[:entity], :learned, a) if e[:entity].is_a?(YamiMUD::Character) }
%i[skill_rank_advanced training_completed].each do |ev|
  on(ev, priority: 60) { |e| (a = ADHooks.api) && ADGuide.happened(e[:entity], :improved, a) if e[:entity].is_a?(YamiMUD::Character) && (e[:skill] || ev == :skill_rank_advanced) }
end
on(:quest_completed, priority: 60) { |e| (a = ADHooks.api) && ADGuide.happened(e[:actor], :quest, a) }
on(:item_equipped, priority: 60) do |e|
  c = e[:actor]
  i = e[:item]
  next unless c.is_a?(YamiMUD::Character) && !Array(ADLib.state(c)["kit_given"]).include?(i.proto_id) && !i.props&.dig("ad_heirloom")

  a = ADHooks.api and ADGuide.happened(c, :new_gear, a)
end
on(:item_enhanced, priority: 60) do |e|
  next unless e[:success] && e[:actor].is_a?(YamiMUD::Character) && (a = ADHooks.api)

  ADGuide.happened(e[:actor], :new_gear, a)
  ADGuide.happened(e[:actor], :heirloom_grew, a) if e[:item]&.props&.dig("ad_heirloom")
end
on(:resource_extracted, priority: 60) do |e|
  a = ADHooks.api or next
  %i[extracted materials].each { |ev| ADGuide.happened(e[:character], ev, a) }
end
on(:harvested, priority: 60) { |e| (a = ADHooks.api) && ADGuide.happened(e[:actor], :materials, a) }
on(:bought, priority: 60) do |e|
  a = ADHooks.api or next
  ADGuide.happened(e[:actor], :materials, a) if Array(e[:items]).any? { |i| i.respond_to?(:proto_id) && a.gear.view(i).categories.include?("material") }
end
%i[construction_completed construction_upgraded].each do |ev|
  on(ev, priority: 60) do |e|
    a = ADHooks.api or next
    owner = e[:owner] || a.construction.structure(e[:structure].to_s)&.[]("owner")
    c = a.engine.world.players.find { |p| "c:#{p.id}" == owner.to_s }
    ADGuide.happened(c, :built, a) if c && !ADSettlement.granting?
  end
end
on(:resource_threshold, priority: 60) { |e| (a = ADHooks.api) && ADGuide.happened(e[:entity], :aether_felt, a) if e[:entered] && e[:threshold].to_s == "tainted" && e[:entity].is_a?(YamiMUD::Character) }
on(:party_member_joined, priority: 60) { |e| (a = ADHooks.api) && ADGuide.happened(e[:character], :party, a) }

# Rewards a crash or a full pack interrupted.
on(:character_login, priority: 90) do |e|
  c = e[:character]
  next unless c.is_a?(YamiMUD::Character) && ADGuide.started?(c)

  a = ADHooks.api(c) and ADGuide.pay_owed!(c, a)
end
