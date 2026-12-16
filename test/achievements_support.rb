# frozen_string_literal: true

require_relative "construction_support"

# Shared helpers for the achievements tests: an engine with the
# achievements pack (and the packs whose events feed it), every clock on
# the test's time, players who log in, commands run as typed, and
# exceptions in achievements code failing the test.
module AchievementsSupport
  include ConstructionSupport

  APACKS = (ConstructionSupport::CPACKS + %w[achievements]).freeze

  AERRORS = []
  YamiMUD::Log.singleton_class.prepend(Module.new do
    def exception(err, context = nil)
      if context.to_s.match?(/\Aachievement|\Atitles? |\Aleaderboard|\Asample |\Arecord_source|\Afaction boards|\Acommand '(achievements?|titles?|records|leaderboards?|halloffame|achadmin)'/)
        AERRORS << "#{context}: #{err.class}: #{err.message}\n  #{Array(err.backtrace).first(8).join("\n  ")}"
      end
      super
    end
  end)

  def setup
    AERRORS.clear
    super
  end

  def teardown
    errs = AERRORS.dup
    AERRORS.clear
    super
    assert_empty errs, "exceptions in achievements code"
  end

  def aboot(packs = APACKS, extra = {}, hot: false)
    cboot(packs, extra, hot: hot)
    @as = @engine.achievements
    @as.clock = -> { 1_800_000_000.0 + @t }
    @engine
  end

  def arestart(packs = APACKS, extra = {}, hot: false)
    @engine.save_all!
    @engine.shutdown!
    aboot(packs, extra, hot: hot)
  end

  # Time passes and the achievements tick runs (as the scheduler would).
  def later(seconds)
    @t += seconds
    @as.tick!
  end

  def adoc(c) = @as.subject("c:#{c.id}")
  def rec(c, rid, period = nil, **kw) = @as.record_value(c, rid.to_s, period, **kw)
  def earned?(c, aid) = @as.earned?(c, aid.to_s)
  def ach(id) = @as.defs.achievement(id)
  def board(id, viewer = nil, **kw) = @as.board_page(@as.defs.leaderboard(id), viewer: viewer, **kw)
  def names(id, viewer = nil, **kw) = board(id, viewer, **kw)["rows"].map { |r| r["name"] }
  def hall(kind = nil) = @as.hall(kind: kind)
  def titles(c) = @as.held_titles(c).map { |t, _| t.id }
  def afired(*names) = watch(*names)

  def watch(*names)
    seen = Hash.new { |h, k| h[k] = [] }
    names.each { |ev| @engine.events.subscribe(ev, owner: :test) { |e| seen[ev] << e.data } }
    seen
  end

  # A step, as the movement command reports it.
  def walk!(c, to_id)
    from = c.room
    @world.move_actor(c, room(to_id))
    @engine.events.publish(:after_move, actor: c, from: from, to: c.room, exit: nil, cost: 1)
  end

  # An opponent that is not a player, as the combat system reports its defeat.
  def foe(room_id = "sanctum:hall", boss: false)
    m = YamiMUD::Mobile.new(id: "m-#{@foes = @foes.to_i + 1}", name: "a practice dummy")
    @world.place(m, room(room_id)) if @world.respond_to?(:place)
    m.set_flag("boss") if boss
    m
  end

  def defeat!(by, victim = foe, outcome: "death")
    @engine.events.publish(:combat_character_defeated, entity: victim, by: by, controller: by.is_a?(YamiMUD::Character) ? by : nil, outcome: outcome, defeat: "d#{rand(1 << 30)}")
  end
end

# Definitions the tests add to the example pack's (every kind of criterion,
# reward, title and board the pack itself has no use for).
module AchievementsSupport
  EXTRA = <<~RUBY
    record_stat :fish, name: "Fish caught", unit: "fish", track: [{ event: :fish_caught, who: :angler, amount: :count, where: { kind: %w[trout pike] } }]
    record_stat :ponds, name: "Ponds fished", track: [{ event: :fish_caught, who: :angler, unique: :pond }]
    record_stat :biggest, name: "Biggest fish", aggregate: :max, track: [{ event: :fish_caught, who: :angler, amount: :weight }]
    record_stat :bells, name: "Bells rung", cooldown: 30, track: [{ event: :bell_rung }]
    record_stat :laps, name: "Laps run", max_per_hour: 5, track: [{ event: :lap_run }]
    record_stat :songs, name: "Songs sung", source: :singing, events: %w[song_sung]
    record_source(:singing) { |event, data, api| data[:singers].map { |c| [c, data[:verses]] } }

    achievement_condition(:lucky) { |c, criterion, api| c.flag?("lucky") }
    achievement_condition(:steps) { |c, criterion, api| [api.achievements.record_value(c, "rooms_travelled"), 4] }
    achievement_reward(:fanfare) do |c, achievement, api|
      c.set_flag("fanfare_" + achievement.id)
      "a fanfare"
    end

    title :angler, name: "Angler", text: "the Angler", kind: :profession, rarity: :common
    title :strong, name: "Strong", text: "the Strong", kind: :strength, requires: [{ stat: :strength, min: 50 }], auto: true, lapse: true
    title :mighty, name: "Mighty", text: "the Mighty", position: :prefix, effects: [{ stat: :strength, op: "add", value: 5 }]
    title :veteran, name: "Veteran", text: "the Veteran", requires: [{ record: :fish, min: 2 }], transferable: true
    title :sir, name: "Sir", text: "Sir", position: :prefix, kind: :honorary, staff: true, permanent: true
    title :shadow_king, name: "Shadow King", text: "the Shadow King", position: :suffix, rarity: :legendary
    title :conqueror, name: "Conqueror", text: "Conqueror of the North", position: :standalone, rarity: :epic
    title :odd, name: "Odd", text: "the Odd", format: "%{title}: %{name}"
    title :fleeting, name: "Fleeting", text: "the Fleeting", duration: 600
    title :heirloom, name: "Heirloom", text: "Keeper of the Heirloom", position: :standalone, transferable: true
    title :crown, name: "Crown", text: "Crown-bearer", position: :standalone, exclusive: true, transferable: true

    achievement :angler, name: "Angler", points: 5, criteria: [{ record: :fish, min: 3 }],
                         rewards: { titles: %w[angler], currency: { default: 25 }, items: [{ item: "laurels:medal", count: 2 }],
                                    flags: %w[fished], unlocks: %w[boathouse], cosmetics: %w[fishing_hat], hooks: %w[fanfare] }
    achievement :catch_of_the_day, name: "Catch of the Day", points: 1, repeatable: { max: 3, cooldown: 60 },
                                   criteria: [{ record: :fish, min: 2 }], rewards: { currency: { default: 10 } }
    achievement :weekly_angler, name: "Weekly Angler", criteria: [{ record: :fish, min: 2, period: :weekly }]
    achievement :lucky, name: "Lucky", criteria: [{ hook: :lucky }]
    achievement :walker, name: "Walker", criteria: [{ hook: :steps }]
    achievement :flagged, name: "Flagged", criteria: [{ requires: { flag: "chosen" } }]
    achievement :titled, name: "Titled", criteria: [{ title: :angler }]
    achievement :strong, name: "Strong", criteria: [{ stat: :strength, min: 60 }]
    achievement :buffed, name: "Buffed", criteria: [{ stat: :strength, min: 60, kind: :effective }]
    achievement :officer, name: "Officer", criteria: [{ faction_rank: "officer" }]
    achievement :broken_gift, name: "Broken Gift", criteria: [{ record: :bells, min: 1 }],
                              rewards: { items: [{ item: "laurels:nothing" }], currency: { default: 5 } }
    achievement :household, name: "Household", scope: :account, criteria: [{ record: :fish, min: 6 }], rewards: { currency: { default: 7 } }
    achievement :river_knight, name: "River Knight", requires: %w[knighted], criteria: [{ record: :ponds, min: 1 }]
    achievement :knighted, name: "Knighted", manual: true, rewards: { titles: %w[sir] }
    achievement :whisper, name: "Whisper", secret: true, criteria: [{ record: :bells, min: 2 }]

    leaderboard_source(:name_length) { |subject, board, api| subject.name.length }
    leaderboard :long_names, name: "Long Names", source: { hook: :name_length }, refresh: 0
    leaderboard :landlords, name: "Landlords", source: { structures: true }, refresh: 0
    leaderboard :collectors, name: "Collectors", source: { achievements: :count }, refresh: 0
    leaderboard :anglers, name: "Anglers", source: { record: :fish }, refresh: 0
    leaderboard :big_fish, name: "Big Fish", source: { record: :biggest }, refresh: 0, minimum: 5, size: 3
    leaderboard :strongest, name: "Strongest", source: { stat: :strength, kind: :natural }, refresh: 0
    leaderboard :strongest_now, name: "Strongest Now", source: { stat: :strength, kind: :effective }, refresh: 0
    leaderboard :richest, name: "Richest", source: { wealth: true }, refresh: 0
    leaderboard :slow, name: "Slow Board", source: { record: :fish }
    leaderboard :staff_only, name: "Staff Board", source: { record: :fish }, visibility: :staff, include_staff: true, refresh: 0
    leaderboard :least_laps, name: "Fewest Laps", source: { record: :laps }, sort: :asc, minimum: 100, refresh: 0
  RUBY

  def xboot_extra(source = EXTRA, extra = {})
    aboot
    pack("achtest", source)
    arestart(APACKS + ["achtest"], extra)
  end

  def fish!(c, count = 1, kind: "trout", pond: "mill", weight: 1)
    @engine.events.publish(:fish_caught, angler: c, count: count, kind: kind, pond: pond, weight: weight)
  end
end
