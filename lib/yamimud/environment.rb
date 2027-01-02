# frozen_string_literal: true

module YamiMUD
  # A calendar: how game time is divided. Defined by content packs, e.g.
  #
  #   calendar :standard do
  #     time_scale 12                 # game seconds per real second
  #     hours_per_day 24; minutes_per_hour 60; days_per_month 30
  #     months %w[Deepwinter Thaw ...]
  #     weekdays %w[Firstday Secondday ...]
  #     seasons winter: [12, 1, 2], spring: [3, 4, 5], summer: [6, 7, 8], autumn: [9, 10, 11]
  #     phases dawn: 5, day: 7, dusk: 18, night: 20   # hour each phase starts
  #     epoch_year 1
  #   end
  #
  # Without one, a generic "default" calendar (24 hours, 12 numbered months)
  # runs at world.time_scale.
  class Calendar
    DEFAULTS = {
      time_scale: 12, minutes_per_hour: 60, hours_per_day: 24, days_per_month: 30,
      months: (1..12).map { |m| "Month #{m}" }, weekdays: [],
      seasons: { "winter" => [12, 1, 2], "spring" => [3, 4, 5], "summer" => [6, 7, 8], "autumn" => [9, 10, 11] },
      phases: { "dawn" => 5, "day" => 7, "dusk" => 18, "night" => 20 }, epoch_year: 1
    }.freeze

    Clock = Struct.new(:calendar, :seconds, :year, :month, :month_name, :day, :weekday, :hour, :minute,
                       :season, :phase, :total_hours, :total_days, keyword_init: true) do
      def time_string = format("%02d:%02d", hour, minute)
      def date_string = "day #{day} of #{month_name}, year #{year}"
      def to_h = super.except(:calendar).merge("calendar" => calendar.id).transform_keys(&:to_s)
    end

    attr_reader :id, :time_scale, :minutes_per_hour, :hours_per_day, :days_per_month, :months, :weekdays,
                :seasons, :phases, :epoch_year

    def self.from_definition(defn, default_scale)
      a = defn.attributes
      new(defn.id, **a.slice(*DEFAULTS.keys), time_scale: a[:time_scale] || default_scale)
    end

    def initialize(id, **opts)
      o = DEFAULTS.merge(opts.compact)
      @id = id.to_s
      @time_scale = o[:time_scale].to_f.clamp(0.001, 1_000_000)
      @minutes_per_hour = o[:minutes_per_hour].to_i.clamp(1, 1000)
      @hours_per_day = o[:hours_per_day].to_i.clamp(1, 1000)
      @days_per_month = o[:days_per_month].to_i.clamp(1, 1000)
      @months = Array(o[:months]).map(&:to_s)
      @months = DEFAULTS[:months] if @months.empty?
      @weekdays = Array(o[:weekdays]).map(&:to_s)
      @seasons = o[:seasons].to_h { |k, v| [k.to_s, Array(v).map(&:to_i)] }
      @phases = o[:phases].to_h { |k, v| [k.to_s, v.to_i % @hours_per_day] }.sort_by { |_, h| h }
      @epoch_year = o[:epoch_year].to_i
    end

    def seconds_per_hour = @minutes_per_hour * 60
    def seconds_per_day = seconds_per_hour * @hours_per_day
    def seconds_per_month = seconds_per_day * @days_per_month
    def seconds_per_year = seconds_per_month * @months.size

    def clock(game_seconds)
      s = game_seconds.floor
      year, rem = s.divmod(seconds_per_year)
      month0, rem = rem.divmod(seconds_per_month)
      day0, rem = rem.divmod(seconds_per_day)
      hour, rem = rem.divmod(seconds_per_hour)
      minute = rem / 60
      total_days = s / seconds_per_day
      Clock.new(calendar: self, seconds: s, year: year + @epoch_year, month: month0 + 1, month_name: @months[month0],
                day: day0 + 1, weekday: @weekdays.empty? ? nil : @weekdays[total_days % @weekdays.size],
                hour: hour, minute: minute, season: season_of(month0 + 1), phase: phase_of(hour),
                total_hours: s / seconds_per_hour, total_days: total_days)
    end

    def season_of(month) = @seasons.find { |_, ms| ms.include?(month) }&.first || "none"

    def phase_of(hour)
      return "day" if @phases.empty?

      current = @phases.last.first # wraps around midnight
      @phases.each { |name, start| current = name if hour >= start }
      current
    end
  end

  # The living environment: game time per calendar, seasons, day and night,
  # weather per climate region, light and temperature, persistent
  # environmental conditions, and the hour tick that drives world events
  # and NPC routines.
  #
  # Event-driven: one timer per calendar fires at each game-hour boundary;
  # each tick touches weather regions and online players, never every room.
  class Environment
    STATE_FILE = "world/environment.json"
    EPOCH = 1_767_225_600 # 2026-01-01T00:00:00Z: game time 0 for every calendar
    AMBIENT = { "night" => 5, "dawn" => 40, "day" => 100, "dusk" => 40 }.freeze
    WEATHER_LIGHT = { "clear" => 0, "cloudy" => -10, "overcast" => -15, "rain" => -20, "snow" => -15,
                      "storm" => -35, "fog" => -25 }.freeze
    WEATHER_TEMP = { "rain" => -2, "snow" => -4, "storm" => -3, "fog" => -1 }.freeze
    DEFAULT_WEATHER = { "clear" => 45, "cloudy" => 25, "rain" => 15, "fog" => 8, "storm" => 7 }.freeze
    WINTER_WEATHER = { "clear" => 35, "cloudy" => 25, "snow" => 25, "fog" => 10, "storm" => 5 }.freeze
    MESSAGES = {
      "clear" => "The sky clears.", "cloudy" => "Clouds gather overhead.", "overcast" => "The sky turns grey.",
      "rain" => "It begins to rain.", "snow" => "Snow begins to fall.", "storm" => "A storm breaks.",
      "fog" => "Fog rolls in."
    }.freeze
    SKY = {
      "clear" => nil, "cloudy" => "Clouds drift overhead.", "overcast" => "The sky is grey.",
      "rain" => "Rain is falling.", "snow" => "Snow is falling.", "storm" => "A storm rages.",
      "fog" => "Fog hangs in the air."
    }.freeze
    PHASE_MESSAGES = { "dawn" => "The sky lightens with the dawn.", "day" => "The sun rises.",
                       "dusk" => "The sun begins to set.", "night" => "Night falls." }.freeze

    attr_reader :calendars, :offsets
    attr_accessor :rng

    def initialize(engine, now: -> { Time.now.to_f })
      @engine = engine
      @world = engine.world
      @now = now
      @rng = Random.new
      @offsets = Hash.new(0.0) # calendar id => game seconds added (admins can set the time)
      @weather = {}            # scope => {"state", "next", "climate", "calendar"}
      @conditions = {}         # scope => {name => {"value", "until"}}
      @last = {}               # calendar id => last Clock seen by the tick
      @scanned = nil
      @calendars = {}
    end

    # -- setup ---------------------------------------------------------------

    def start
      @calendars.each_key { |id| @engine.scheduler.cancel_owner([self, id]) }
      load_calendars
      # (once: when a content pack is reloaded, what has happened since the
      # last save is here and not in the file yet)
      load_state unless @loaded
      @loaded = true
      @engine.scheduler.cancel_owner(self)
      @calendars.each_key { |id| schedule_tick(id) }
      @conditions.each { |scope, h| h.each { |name, c| schedule_condition_expiry(scope, name, c["until"]) } }
      scan_weather_scopes
      self
    end

    def load_calendars
      scale = @engine.config["world.time_scale"].to_f
      @calendars = { "default" => Calendar.new("default", time_scale: scale.positive? ? scale : 12) }
      @engine.content.all(:calendar).each do |defn|
        @calendars[defn.id.to_s] = Calendar.from_definition(defn, scale)
      rescue StandardError => e
        Log.error("calendar #{defn.id}: #{e.message}")
      end
    end

    def load_state
      doc = @engine.store.read_json(STATE_FILE) || {}
      (doc["offsets"] || {}).each { |k, v| @offsets[k] = v.to_f }
      @weather = (doc["weather"] || {}).select { |_, v| v.is_a?(Hash) }
      now = @now.call
      @conditions = (doc["conditions"] || {}).to_h do |scope, conds|
        [scope, conds.reject { |_, c| c["until"] && c["until"].to_f <= now }]
      end.reject { |_, c| c.empty? }
    end

    def to_h = { "format" => 1, "offsets" => @offsets, "weather" => @weather, "conditions" => @conditions }
    # Serialised when the next snapshot is taken, not on every change
    # (conditions can change many times a second under simulation).
    def save! = @world.queue_write(STATE_FILE, -> { to_h })

    # -- time ------------------------------------------------------------------

    # Systems that start before the environment (companions put
    # away at boot, and the appearance effects that watch them) may ask the
    # time already: the calendars are read then, ahead of start.
    def calendar(id)
      load_calendars if @calendars.empty?
      @calendars[id.to_s] || @calendars["default"]
    end
    def calendar_for(room) = calendar(@world.env(room)["calendar"] || "default")

    def game_seconds(cal) = ((@now.call - EPOCH) * cal.time_scale) + @offsets[cal.id]

    def clock(calendar_id = "default")
      cal = calendar(calendar_id)
      cal.clock(game_seconds(cal))
    end

    def clock_for(room) = clock(calendar_for(room).id)

    # Sets the current game time of a calendar (admin `settime`).
    def set_time(calendar_id, hour: nil, day: nil, month: nil, year: nil)
      cal = calendar(calendar_id)
      c = cal.clock(game_seconds(cal))
      target = (((year || c.year) - cal.epoch_year) * cal.seconds_per_year) +
               (((month || c.month) - 1) * cal.seconds_per_month) + (((day || c.day) - 1) * cal.seconds_per_day) +
               ((hour || c.hour) * cal.seconds_per_hour)
      @offsets[cal.id] += target - game_seconds(cal)
      @last.delete(cal.id)
      save!
      schedule_tick(cal.id)
      tick(cal.id)
      clock(cal.id)
    end

    def env_indoors?(room) = @world.env(room)["indoors"] ? true : false

    def season(room) = clock_for(room).season
    def phase(room) = clock_for(room).phase

    # time:<phase> or time:<from>-<to> (game hours, may wrap midnight).
    def time_matches?(room, spec)
      c = clock_for(room)
      if (m = spec.match(/\A(\d{1,2})-(\d{1,2})\z/))
        from, to = m[1].to_i, m[2].to_i
        from <= to ? c.hour.between?(from, to - 1) : (c.hour >= from || c.hour < to)
      else
        c.phase == spec
      end
    end

    # -- weather ------------------------------------------------------------------

    # Where a room's weather comes from: the most specific place that sets
    # a climate (room, area or zone). nil = no weather.
    def weather_scope(room)
      return nil if room.nil?
      return "room:#{room.id}" if room.attrs["climate"]
      return "area:#{room.area.key}" if room.area&.env&.key?("climate")

      zone = @world.zone_chain(room.area).find { |z| z.env.key?("climate") }
      zone && "zone:#{zone.key}"
    end

    def weather(room)
      return "clear" if @world.env(room)["indoors"]

      scope = weather_scope(room) or return "clear"
      entry = @weather[scope] || init_weather(scope, room)
      entry["state"]
    end

    def set_weather(scope, state)
      entry = @weather[scope] or raise ValidationError, "no weather region '#{scope}'"
      change_weather(scope, entry, state.to_s)
    end

    def weather_regions = @weather.keys.sort
    def weather_entry(scope) = @weather[scope]

    # -- light, temperature, description ---------------------------------------

    # Day/night and weather only apply where builders opted in by setting a
    # calendar or climate somewhere above the room; elsewhere rooms keep
    # full light (unless flagged dark or given a fixed lighting).
    def simulated?(room)
      e = @world.env(room)
      e.key?("calendar") || e.key?("climate")
    end

    def light(room)
      e = @world.env(room)
      level = if e["lighting"]
                e["lighting"]
              elsif !simulated?(room)
                100
              elsif e["indoors"]
                60
              else
                AMBIENT.fetch(phase(room), 60) + WEATHER_LIGHT.fetch(weather(room), 0)
              end
      level += e["light_modifier"].to_i unless e["lighting"]
      level = 0 if room.flag?("dark") || level.negative? # no darker than dark: a lamp helps on the sea floor at night too
      level += 50 if light_source?(room)
      level.clamp(0, 100)
    end

    def light_source?(room)
      room.contents.any? do |e|
        (e.is_a?(Item) && e.flag?("light")) || (e.respond_to?(:items) && e.items.any? { |i| i.flag?("light") })
      end
    end

    def dark_for?(room, viewer)
      return false if viewer&.flag?("see_in_dark")
      # Fast path for the common case: no day/night here, no fixed lighting,
      # not flagged dark: always lit (no need to look for light sources).
      e = @world.env(room)
      return false unless e.key?("lighting") || room.flag?("dark") || e.key?("calendar") || e.key?("climate")

      light(room) < World::Movement::DARK
    end

    def temperature(room)
      e = @world.env(room)
      base = (e["temperature"] || 15).to_f
      unless e["indoors"]
        climate = climate_def(room)
        base += (climate&.[](:temperature) || {}).transform_keys(&:to_s)[season(room)].to_f
        base += WEATHER_TEMP.fetch(weather(room), 0)
      end
      (base + e["temperature_modifier"].to_f).round(1)
    end

    # One line about the sky for outdoor rooms, or nil.
    def sky_line(room)
      e = @world.env(room)
      return nil if e["indoors"] || room.flag?("no_weather") || !simulated?(room)

      c = clock_for(room)
      w = weather(room)
      climate = climate_def(room)
      sky = sky_text((climate&.[](:descriptions) || {}).transform_keys(&:to_s)[w], c.phase) || SKY[w]
      ["It is #{c.phase == 'day' ? 'daytime' : c.phase}.", sky].compact.join(" ")
    end

    # A weather description, or one per time of day ({ day:,
    # night:, dawn:, dusk:, default: }): "blotting out the sun" by day,
    # "the stars" by night. Dawn and dusk fall back to day, then default.
    def sky_text(v, phase)
      return v unless v.is_a?(Hash)

      h = v.transform_keys(&:to_s)
      h[phase.to_s] || (%w[dawn dusk].include?(phase.to_s) ? h["day"] : nil) || h["default"] || h["day"]
    end

    # -- persistent conditions ----------------------------------------------------

    # Marks a room ("room:<id>"), area ("area:<key>") or zone ("zone:<key>")
    # with a named condition (flooded, burning, ...), optionally for a
    # limited real time. Saved, survives restarts, usable by exits
    # (state:<name>) and content packs.
    def set_condition(scope, name, value = true, seconds: nil)
      check_scope!(scope)
      raise ValidationError, "condition names are identifiers" unless Attributes::ID.match?(name.to_s)

      until_ts = seconds ? (@now.call + seconds.to_f).round(3) : nil
      (@conditions[scope] ||= {})[name.to_s] = { "value" => value, "until" => until_ts }.compact
      schedule_condition_expiry(scope, name.to_s, until_ts)
      save!
      @engine.events.publish(:condition_changed, scope: scope, name: name.to_s, value: value)
    end

    def clear_condition(scope, name)
      removed = @conditions[scope]&.delete(name.to_s)
      @conditions.delete(scope) if @conditions[scope]&.empty?
      return false unless removed

      save!
      @engine.events.publish(:condition_changed, scope: scope, name: name.to_s, value: nil)
      true
    end

    def conditions(room)
      out = {}
      scopes_of(room).reverse_each { |s| (@conditions[s] || {}).each { |k, c| out[k] = c["value"] } }
      out
    end

    def condition?(room, name) = conditions(room).key?(name.to_s)

    # Changes a condition's intensity without announcing it (simulation
    # updates; see Interact::Dynamics).
    def update_intensity(scope, name, value)
      c = @conditions.dig(scope, name.to_s) or return false
      c["value"] = value
      save!
      true
    end
    def all_conditions = @conditions

    # -- the hour tick ---------------------------------------------------------------

    def tick(cal_id)
      c = clock(cal_id)
      last = @last[cal_id]
      @last[cal_id] = c
      return if last && last.total_hours == c.total_hours

      rescan_if_changed
      @engine.events.publish(:game_hour, calendar: cal_id, clock: c)
      if last && last.phase != c.phase
        @engine.events.publish(:time_phase, calendar: cal_id, phase: c.phase, clock: c)
        announce_outdoors(cal_id, PHASE_MESSAGES[c.phase]) if PHASE_MESSAGES[c.phase]
      end
      @engine.events.publish(:season_changed, calendar: cal_id, season: c.season, clock: c) if last && last.season != c.season
      advance_weather(cal_id, c) if @engine.config["world.weather"] != false
    end

    private

    def schedule_tick(cal_id)
      @engine.scheduler.cancel_owner([self, cal_id])
      cal = calendar(cal_id)
      gs = game_seconds(cal)
      wait = (cal.seconds_per_hour - (gs % cal.seconds_per_hour)) / cal.time_scale
      @engine.scheduler.after([wait, 0.05].max, owner: [self, cal_id], name: "game hour #{cal_id}") do
        tick(cal_id)
        schedule_tick(cal_id)
      end
    end

    def climate_def(room)
      id = @world.env(room)["climate"]
      id && @engine.content.get(:climate, id)
    end

    def rescan_if_changed
      scan_weather_scopes if @scanned != @world.geo_version
    end

    # Registers weather regions set on zones and areas (not rooms: a room
    # with its own climate joins when first asked about).
    def scan_weather_scopes
      @scanned = @world.geo_version
      @world.geography.zones.each_value do |z|
        init_weather("zone:#{z.key}", nil, z.env["climate"], z_calendar(z)) if z.env["climate"]
      end
      @world.areas.each_value do |a|
        next unless a.env["climate"]

        room = a.rooms.each_value.first
        init_weather("area:#{a.key}", room) if room
      end
    end

    def z_calendar(zone)
      @world.geography.ancestors(zone.key).find { |z| z.env["calendar"] }&.env&.[]("calendar") || "default"
    end

    def init_weather(scope, room, climate = nil, cal = nil)
      return @weather[scope] if @weather[scope]

      climate ||= room ? @world.env(room)["climate"] : "default"
      cal ||= room ? calendar_for(room).id : "default"
      c = clock(cal)
      @weather[scope] = { "state" => pick_weather(climate, c.season, nil), "next" => c.total_hours + change_every(climate),
                          "climate" => climate, "calendar" => cal }
    end

    def advance_weather(cal_id, c)
      @weather.each do |scope, entry|
        next unless entry["calendar"] == cal_id && c.total_hours >= entry["next"].to_i

        entry["next"] = c.total_hours + change_every(entry["climate"])
        change_weather(scope, entry, pick_weather(entry["climate"], c.season, entry["state"]))
      end
    end

    def change_weather(scope, entry, state)
      old = entry["state"]
      entry["state"] = state
      save!
      return if old == state

      @engine.events.publish(:weather_changed, scope: scope, from: old, to: state)
      defn = @engine.content.get(:climate, entry["climate"])
      msg = (defn&.[](:messages) || {}).transform_keys(&:to_s)[state] || MESSAGES[state]
      announce_scope(scope, msg) if msg
    end

    def pick_weather(climate, season, _current)
      defn = climate && @engine.content.get(:climate, climate)
      table = if defn
                seasonal = (defn[:seasons] || {}).transform_keys(&:to_s)[season]
                seasonal || defn[:weather]
              end
      table ||= season == "winter" ? WINTER_WEATHER : DEFAULT_WEATHER
      table = table.transform_keys(&:to_s)
      total = table.values.sum(&:to_f)
      return table.keys.first || "clear" unless total.positive?

      roll = @rng.rand * total
      table.each do |state, weight|
        roll -= weight.to_f
        return state if roll <= 0
      end
      table.keys.last
    end

    def change_every(climate)
      defn = climate && @engine.content.get(:climate, climate)
      base = (defn&.[](:change_every) || 3).to_i.clamp(1, 1000)
      base + @rng.rand(base)
    end

    def announce_outdoors(cal_id, text)
      @world.players.each do |p|
        room = p.room or next
        next if p.session.nil? || @world.env(room)["indoors"] || room.flag?("no_weather") || !simulated?(room)
        next unless calendar_for(room).id == cal_id

        Presentation::Categories.about("environment") { p.send_text("{dim}#{text}{x}") }
      end
    end

    def announce_scope(scope, text)
      @world.players.each do |p|
        room = p.room or next
        next if p.session.nil? || @world.env(room)["indoors"] || room.flag?("no_weather")
        next unless weather_scope(room) == scope

        Presentation::Categories.about("environment") { p.send_text("{dim}#{text}{x}") }
      end
    end

    def scopes_of(room)
      return [] unless room

      ["room:#{room.id}", "area:#{room.area&.key}", *@world.zone_chain(room.area).map { |z| "zone:#{z.key}" }]
    end

    def check_scope!(scope)
      kind, key = scope.to_s.split(":", 2)
      ok = case kind
           when "room" then @world.room(key)
           when "area" then @world.areas[key]
           when "zone" then @world.geography[key]
           end
      raise ValidationError, "scope must be room:<id>, area:<key> or zone:<key> of something that exists" unless ok
    end

    def schedule_condition_expiry(scope, name, until_ts)
      return unless until_ts

      @engine.scheduler.after([until_ts.to_f - @now.call, 0].max, owner: self, name: "condition #{scope} #{name}") do
        entry = @conditions.dig(scope, name)
        clear_condition(scope, name) if entry && entry["until"] == until_ts
      end
    end
  end
end
