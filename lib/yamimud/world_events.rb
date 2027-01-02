# frozen_string_literal: true

module YamiMUD
  # Scheduled world events: builder-authored `event` records (global, zone
  # or area) with a schedule and an action, all data.
  #
  #   schedule  every 30m | every 2h | every 45s   real time
  #             hourly                             each game hour
  #             daily 06:00 | daily 18             a game hour each day
  #             phase dusk                         when dusk begins
  #             season winter                      when winter begins
  #             at 2026-12-31T23:59:00Z            once, real time
  #   action    message     params: {"outdoors": true}  (uses `message`)
  #             condition   params: {"name", "value", "seconds"}
  #             clear       params: {"name"}
  #             weather     params: {"state", "region"}
  #             spawn       params: {"proto", "room", "limit"}
  #             open_exit / close_exit  params: {"room", "dir"}
  #             hook        params: {"name"}  -> content `world_action`
  #   scope     zone or area key the event applies to (default: where the
  #             record lives; global records apply everywhere)
  #
  # Events are indexed by trigger, so each game hour only touches the
  # events due then.
  class WorldEvents
    ACTIONS = %w[message condition clear weather spawn open_exit close_exit hook].freeze
    Entry = Struct.new(:id, :record, :scope, :calendar, keyword_init: true)

    attr_reader :entries, :fired

    def initialize(engine)
      @engine = engine
      @world = engine.world
      @entries = []
      @fired = Hash.new(0)
    end

    def start
      @engine.scheduler.cancel_owner(self)
      @engine.events.unsubscribe_owner(self)
      @hourly = []
      @daily = Hash.new { |h, k| h[k] = [] }
      @phase = Hash.new { |h, k| h[k] = [] }
      @season = Hash.new { |h, k| h[k] = [] }
      @entries = collect
      @entries.each { |e| index(e) }
      @engine.events.subscribe(:game_hour, owner: self) { |ev| on_hour(ev[:calendar], ev[:clock]) }
      @engine.events.subscribe(:time_phase, owner: self) { |ev| run_all(@phase[ev[:phase]], ev[:calendar]) }
      @engine.events.subscribe(:season_changed, owner: self) { |ev| run_all(@season[ev[:season]], ev[:calendar]) }
      self
    end

    # Validates a schedule string (builders get the message).
    def self.parse_schedule(text)
      s = text.to_s.strip.downcase
      case s
      when /\Aevery (\d+)(s|m|h)\z/
        secs = Regexp.last_match(1).to_i * { "s" => 1, "m" => 60, "h" => 3600 }[Regexp.last_match(2)]
        raise ValidationError, "event interval must be at least 10s" if secs < 10

        [:every, secs]
      when "hourly" then [:hourly]
      when /\Adaily (\d{1,2})(?::(\d{2}))?\z/ then [:daily, Regexp.last_match(1).to_i]
      when /\Aphase ([a-z_]+)\z/ then [:phase, Regexp.last_match(1)]
      when /\Aseason ([a-z_]+)\z/ then [:season, Regexp.last_match(1)]
      when /\Aat (.+)\z/
        t = begin
          Time.iso8601(text.to_s.strip[3..])
        rescue ArgumentError
          nil
        end
        raise ValidationError, "use 'at 2026-12-31T23:59:00Z'" unless t

        [:at, t.to_f]
      else
        raise ValidationError, "schedule must be: every <n>s|m|h, hourly, daily HH[:MM], phase <name>, season <name>, at <ISO time>"
      end
    end

    # Runs an event now (admin `event fire`), regardless of schedule.
    def fire(id)
      entry = @entries.find { |e| e.id == id.to_s } or raise ValidationError, "no event '#{id}'"
      run(entry)
    end

    private

    # Global records, then zone and area records.
    def collect
      list = []
      add = lambda do |recs, default_scope, prefix|
        (recs["event"] || {}).each do |id, rec|
          next if rec["enabled"] == false

          scope = rec["scope"] ? resolve_scope(rec["scope"]) : default_scope
          list << Entry.new(id: "#{prefix}#{id}", record: rec, scope: scope, calendar: calendar_of(scope))
        end
      end
      add.(@world.geography.records, nil, "")
      @world.geography.zones.each_value { |z| add.(z.records, "zone:#{z.key}", "#{z.key}/") }
      @world.areas.each_value { |a| add.(a.records, "area:#{a.key}", "#{a.key}/") }
      list
    end

    def resolve_scope(key)
      return "zone:#{key}" if @world.geography.key?(key)
      return "area:#{key}" if @world.areas.key?(key)

      nil
    end

    def calendar_of(scope)
      return "default" unless scope

      kind, key = scope.split(":", 2)
      if kind == "zone"
        @world.geography.ancestors(key).find { |z| z.env["calendar"] }&.env&.[]("calendar") || "default"
      else
        area = @world.areas[key]
        area&.env&.[]("calendar") || @world.zone_chain(area).find { |z| z.env["calendar"] }&.env&.[]("calendar") || "default"
      end
    end

    def index(entry)
      kind, arg = WorldEvents.parse_schedule(entry.record["schedule"])
      case kind
      when :every then @engine.scheduler.every(arg, owner: self, name: "event #{entry.id}") { run(entry) }
      when :hourly then @hourly << entry
      when :daily then @daily[arg] << entry
      when :phase then @phase[arg] << entry
      when :season then @season[arg] << entry
      when :at
        delay = arg - Time.now.to_f
        @engine.scheduler.after(delay, owner: self, name: "event #{entry.id}") { run(entry) } if delay.positive?
      end
    rescue ValidationError => e
      Log.warn("world event #{entry.id}: #{e.message}; not scheduled")
    end

    def on_hour(cal, clock)
      run_all(@hourly, cal)
      run_all(@daily[clock.hour], cal) if @daily.key?(clock.hour)
    end

    def run_all(list, cal)
      list.each { |e| run(e) if e.calendar == cal }
    end

    def run(entry)
      rec = entry.record
      params = rec["params"] || {}
      @fired[entry.id] += 1
      case rec["action"].to_s
      when "message" then Presentation::Categories.about("environment") { announce(entry.scope, rec["message"].to_s, outdoors: params["outdoors"]) }
      when "condition"
        @engine.environment.set_condition(params["scope"] || entry.scope || raise(ValidationError, "condition needs a scope"),
                                          params["name"], params.fetch("value", true), seconds: params["seconds"])
      when "clear" then @engine.environment.clear_condition(params["scope"] || entry.scope, params["name"])
      when "weather"
        region = params["region"] || entry.scope
        @engine.environment.set_weather(region, params["state"])
      when "spawn"
        room = @world.room(params["room"]) or raise ValidationError, "no room #{params['room']}"
        tag = "event:#{entry.id}"
        limit = (params["limit"] || 1).to_i
        @world.spawn(params["proto"], into: room, spawned_by: tag) if @world.spawned_count(tag) < limit && @world.spawn_allowed?(params["proto"])
      when "open_exit", "close_exit"
        room = @world.room(params["room"]) or raise ValidationError, "no room #{params['room']}"
        ex = room.get_exit(params["dir"]) or raise ValidationError, "no exit #{params['dir']} in #{room.id}"
        [ex, @world.reverse_exit(room, ex)].compact.select(&:door?).each do |side|
          rec["action"] == "open_exit" ? side.clear_flag("closed") : side.set_flag("closed")
          side.clear_flag("locked") if rec["action"] == "open_exit"
        end
        @world.exit_changed(room, ex)
      when "hook"
        defn = @engine.content.get(:world_action, params["name"])
        raise ValidationError, "no world_action '#{params['name']}'" unless defn&.hook?(:run)

        Security::Guard.section("world_action #{params['name']}") { defn.hook(:run).call(@engine.api, rec, entry.scope) }
      else raise ValidationError, "unknown action '#{rec['action']}'"
      end
      @engine.events.publish(:world_event, id: entry.id, record: rec, scope: entry.scope)
    rescue StandardError, ScriptError, ScriptTimeout => e
      Log.warn("world event #{entry.id} failed: #{e.class}: #{e.message}")
    end

    def announce(scope, text, outdoors: false)
      return if text.empty?

      @world.players.each do |p|
        room = p.room or next
        next unless p.session && in_scope?(room, scope)
        next if outdoors && @world.env(room)["indoors"]

        p.send_text(text)
      end
    end

    def in_scope?(room, scope)
      return true unless scope

      kind, key = scope.split(":", 2)
      kind == "area" ? room.area&.key == key : @world.zone_chain(room.area).any? { |z| z.key == key }
    end
  end
end
