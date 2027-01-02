# frozen_string_literal: true

module YamiMUD
  # Timers that outlive the server (docs/TIMERS.md): irrigation, refineries,
  # lockdowns, fields that hold for an hour. Each is a definition (a record
  # or a pack's `timer`) on a room, an area, a territory or a kind of thing;
  # every room, territory or single thing it is on has its own, and there is
  # never more than one of them. They run on the engine's Scheduler.
  module Timers
    START = %w[auto manual].freeze
    # What the time the server was down means to a timer.
    DOWNTIME = {
      "resume" => "its clock stood still: it goes on with what was left",
      "pause" => "it is held, until someone or something lets it go on",
      "skip" => "its clock went on; what came due meanwhile is left out",
      "catch_up" => "its clock went on; what came due is done now, at most catch_up times"
    }.freeze
    MIN_EVERY = 5
    MAX_SECONDS = 366 * 86_400
    MAX_CATCH_UP = 24
    TARGETS = %w[room area zone world territory structure item npc companion mount vehicle].freeze
    EACH = %w[item npc companion mount vehicle].freeze # (one for every single thing of that kind)

    Timer = Struct.new(:id, :where, :data, :target, :if, :actions, :error, keyword_init: true) do
      def name = data["name"] || id
      def seconds = (data["every"] || data["after"]).to_f
      def repeats? = !data["every"].nil?
      def times = repeats? ? data["times"].to_i : 1
      def auto? = (data["start"] || "auto") == "auto"
      def downtime = data["downtime"] || "resume"
      def catch_up = (data["catch_up"] || 1).to_i.clamp(1, MAX_CATCH_UP)
      def enabled? = data["enabled"] != false
      def each? = EACH.include?(target.to_s.split(":").first)
      def owner = data["owner"] || where
    end

    def self.check(data, area: nil, known: nil)
      raise ValidationError, "every (again and again) or after (once): seconds" if data["every"].nil? == data["after"].nil?

      key = data["every"] ? "every" : "after"
      min = data["every"] ? MIN_EVERY : 1
      raise ValidationError, "#{key} is #{min} seconds to a year" unless data[key].to_f.between?(min, MAX_SECONDS)
      raise ValidationError, "times is for every, and 1 or more" if data["times"] && (data["every"].nil? || data["times"].to_i < 1)
      raise ValidationError, "jitter is 0 to #{key}" if data["jitter"] && !data["jitter"].to_f.between?(0, data[key].to_f)
      raise ValidationError, "start is #{START.join(' or ')}" if data["start"] && !START.include?(data["start"])
      raise ValidationError, "downtime is #{DOWNTIME.keys.join(', ')}" if data["downtime"] && !DOWNTIME.key?(data["downtime"])
      raise ValidationError, "catch_up is 1 to #{MAX_CATCH_UP}" if data["catch_up"] && !data["catch_up"].to_i.between?(1, MAX_CATCH_UP)

      target = data["target"].to_s.empty? ? nil : Triggers.target!(data["target"], area)
      kind = target&.split(":")&.first
      raise ValidationError, "target: a timer is on one of #{TARGETS.join(', ')}" if target && !TARGETS.include?(kind)
      raise ValidationError, "target: what it is on, e.g. room:area:key or item:area:key" if target.nil? && (data["start"] || "auto") == "auto"

      cond = data["if"].to_s.empty? ? nil : Conditions.compile(data["if"], known: known)
      acts = Triggers::Actions.parse(data["do"], area: area)
      Triggers.check_scope!(acts, area) if area
      reward = acts.find { |h| Triggers::Actions::LIST[h["do"]].reward }
      raise ValidationError, "#{reward['do']}: a timer that repeats gives nobody anything (let a trigger do it, with a limit)" if reward && data["every"]

      Timer.new(data: data, target: target, if: cond, actions: acts)
    end

    # engine.timers
    class System
      FILE = "world/timers.json"
      SEEN = "world/timers_seen.json"
      HEARTBEAT = 60
      MAX = 20_000
      SPREAD = 5.0 # what came due while the server was down runs over the first seconds
      AWAY_DAYS = 180 # so long a thing that is with somebody who does not play keeps its timers

      attr_reader :engine, :finished

      def initialize(engine)
        @engine = engine
        @defs = {}
        @live = {}       # key => {"id", "owner", "at" | "left", "n", ...}
        @tasks = {}      # key => Scheduler::Task
        @of_owner = {}   # entity id => [keys]
        @on_things = []  # definitions that start by themselves on a kind of thing
        @finished = 0
        @errors = {}
      end

      def world = @engine.world
      def now = Time.now.to_f
      def definitions = @defs.values
      def size = @live.count { |_, e| !e["done"] }
      def entries = @live

      # near: the key of an area, whose own timer of that name comes first.
      def definition(id, near: nil)
        d = (near && @defs["#{near}:#{id}"]) || @defs[id.to_s] and return d

        list = @defs.values.select { |t| t.id.end_with?(":#{id}") }
        list.size == 1 ? list.first : nil
      end

      # -- setting up ----------------------------------------------------------------------------------

      def start
        unless @loaded
          load_state
          save! unless @live.empty? # (that the server was down has been dealt with)
        end
        @started = true
        rebuild!
        @engine.scheduler.cancel_owner(:timers_beat)
        @engine.scheduler.every(HEARTBEAT, owner: :timers_beat, name: "timers.seen") { beat }
      end

      def stop
        @started = false
        @engine.events.unsubscribe_owner(self)
        @engine.scheduler.cancel_owner(:timers_beat)
        @tasks.each_value(&:cancel!)
        @tasks.clear
      end

      # Definitions again: timers of definitions that are gone end, those
      # that stay go on where they are, new ones begin. Never two of one.
      def rebuild!
        @defs = {}
        @engine.content.all(:timer).each { |d| add(d.id.to_s, "pack:#{d.pack}", nil) { Conditions.data_of(d) } }
        @engine.presentation&.records&.all("timer")&.each do |r|
          add(r.key, r.where, world.areas.key?(r.where) ? r.where : nil) { r.data }
        end
        @on_things = @defs.each_value.select { |t| t.each? && t.auto? && t.error.nil? && t.enabled? }
        return self unless @started

        changed = false
        @live.each do |key, e|
          t = @defs[e["id"]]
          if t.nil? || t.error || !t.enabled? || (!t.each? && t.target && e["owner"] != t.target && e["auto"])
            drop(key)
            changed = true
          elsif e["at"] && !e["done"] && e["at"] - now > longest(t, e)
            e["at"] = now + t.seconds # (it is quicker now than when it was started)
            changed = true
          end
        end
        @live.each_key { |key| schedule(key) }
        changed = true if begin_auto.positive?
        save! if changed
        subscribe!
        self
      end

      def longest(t, e) = (e["seconds"] || t.seconds).to_f + t.data["jitter"].to_f + 1

      def add(id, where, area)
        data = yield
        t = Timers.check(data, area: area)
        t.id = id
        t.where = where
        @defs[id] = t
      rescue ValidationError => e
        Log.warn("timer #{id} (#{where}): #{e.message}; it does not run")
        @defs[id] = Timer.new(id: id, where: where, data: data || {}, target: (data || {})["target"], actions: [], error: e.message)
      end

      def subscribe!
        ev = @engine.events
        ev.unsubscribe_owner(self)
        return if @defs.empty? && @live.empty?

        ev.subscribe(:entity_destroyed, owner: self) { |e| owner_gone(e[:entity]) }
        return unless @defs.any? { |_, t| (t.target.nil? || t.each?) && t.error.nil? }

        # Things leave the world without being destroyed: with a player who
        # logs out, into storage. Their timers stand still until they are back.
        ev.subscribe(:character_logout, owner: self) { |e| gone_with(e[:character]) }
        %i[character_login character_restored].each { |on| ev.subscribe(on, owner: self) { |e| back_with(e[:character]) } }
        ev.subscribe(:transferred, owner: self) { |e| back(e[:entity]) }
        ev.subscribe(:entity_summoned, owner: self) { |e| back(e[:entity]) }
        ev.subscribe(:entity_spawned, owner: self) { |e| back(e[:entity]) }
      end

      # What somebody has with them, and what is in that.
      def with(entity, out = [], depth = 0)
        return out if entity.nil? || depth > 8 || !entity.respond_to?(:contents)

        entity.contents.each do |x|
          out << x
          with(x, out, depth + 1)
        end
        out
      end

      def gone_with(char)
        n = with(char).sum { |x| away(x) }
        save! if n.positive?
      end

      def back_with(char)
        n = with(char).sum { |x| back(x, save: false) }
        save! if n.positive?
      end

      # Its timers wait: the thing is not destroyed, but not in the world.
      def away(entity)
        Array(@of_owner[entity.id]).count { |k| leave(k) }
      end

      def leave(k)
        e = @live[k]
        return false if e.nil? || e["at"].nil?

        hold(k, now, "it is not in the world")
        e["away"] = now.round
        true
      end

      # It is there (again): its timers go on, and those begin that start by
      # themselves and it does not have yet.
      def back(entity, save: true)
        return 0 unless entity.respond_to?(:proto_id)

        n = Array(@of_owner[entity.id]).count do |k|
          e = @live[k]
          next false unless e&.delete("away")

          e["at"] = (now + e.delete("left").to_f).round(2)
          e.delete("held")
          schedule(k)
          true
        end
        n += begin_for(entity, save: false)
        save! if save && n.positive?
        n
      end

      # Starts what starts by itself and is not there yet.
      def begin_auto
        started = 0
        per_thing = []
        @defs.each_value do |t|
          next if t.error || !t.enabled? || !t.auto?

          if t.each? then per_thing << t
          elsif !@live.key?(key(t.id, t.target))
            started += 1 if launch(t, t.target, auto: true)
          end
        end
        unless per_thing.empty?
          world.each_entity { |e| started += begin_for(e, per_thing, save: false) if e.respond_to?(:proto_id) }
        end
        started
      end

      def begin_for(entity, list = nil, save: true)
        list ||= @on_things
        return 0 if list.empty?

        keys = Triggers::Events.kinds_of(entity, @engine)
        return 0 if keys.empty?

        n = list.count { |t| keys.include?(t.target) && !@live.key?(key(t.id, entity.id)) && launch(t, entity.id, auto: true) }
        save! if save && n.positive?
        n
      end

      def key(id, owner) = "#{id}@#{owner}"

      # -- starting and stopping ----------------------------------------------------------------------------

      # Starts a timer on something (again, if it is running). owner: the
      # entity or room it is to be on; what the definition says comes first.
      def start_timer(id, owner: nil, room: nil, actor: nil, seconds: nil)
        t = definition(id) or raise ValidationError, "there is no timer #{id}"
        raise ValidationError, "timer #{t.id}: #{t.error}" if t.error
        raise ValidationError, "timer #{t.id} is switched off" unless t.enabled?

        launch(t, owner_ref(t, owner), actor: actor, room: room, seconds: seconds) or raise ValidationError, "there are too many timers (#{MAX})"
        save!
        true
      end

      # What a timer is on: its own target; for a kind of thing, that one
      # thing; for one without a target, whatever started it.
      def owner_ref(t, owner)
        return t.target if t.target && !t.each?
        raise ValidationError, "timer #{t.id} needs something to be on" if owner.nil?

        ref_of(owner)
      end

      def ref_of(owner)
        case owner
        when String then owner
        when Room then "room:#{owner.id}"
        when Exit then raise ValidationError, "a timer cannot be on an exit: put it on the room"
        else owner.id
        end
      end

      def launch(t, owner, actor: nil, room: nil, seconds: nil, auto: false)
        k = key(t.id, owner)
        return false if !@live.key?(k) && @live.size >= MAX

        span = (seconds || t.seconds).to_f
        put(k, { "id" => t.id, "owner" => owner, "at" => (now + span + jitter(t)).round(2), "n" => 0, "auto" => auto || nil,
                 "seconds" => seconds, "actor" => actor&.id, "room" => room&.id }.compact)
        true
      end

      def jitter(t) = t.data["jitter"].to_f.positive? ? rand * t.data["jitter"].to_f : 0.0

      def put(k, entry)
        @live[k] = entry
        (@of_owner[entry["owner"]] ||= []) << k unless @of_owner[entry["owner"]]&.include?(k)
        schedule(k)
      end

      def drop(k)
        e = @live.delete(k) or return
        @tasks.delete(k)&.cancel!
        list = @of_owner[e["owner"]]
        list&.delete(k)
        @of_owner.delete(e["owner"]) if list && list.empty?
        @errors.delete(k)
        e
      end

      def find(id, owner)
        t = definition(id, near: owner.respond_to?(:room) ? owner.room&.area&.key : (owner.area&.key if owner.is_a?(Room))) or return nil
        ref = t.target && !t.each? ? t.target : (owner && YamiMUD.best_effort("timer owner") { ref_of(owner) })
        k = key(t.id, ref)
        return k if @live.key?(k)

        # one that is on only one thing may be named without it
        list = @live.keys.select { |x| @live[x]["id"] == t.id }
        list.size == 1 && owner.nil? ? list.first : nil
      end

      def running?(id, owner = nil)
        k = find(id, owner)
        k ? !@live[k]["at"].nil? && !@live[k]["done"] : false
      end

      def stop_timer(id, owner: nil)
        k = find(id, owner) or return false
        # one that starts by itself stays ended, until it is started
        e = @live[k]
        t = @defs[e["id"]]
        if t&.auto?
          @tasks.delete(k)&.cancel!
          e["done"] = now.round
          e.delete("at")
          e.delete("left")
        else drop(k)
        end
        save!
        true
      end

      def pause_timer(id, owner: nil, why: nil)
        k = find(id, owner) or return false
        hold(k, now, why)
        save!
        true
      end

      def hold(k, at, why = nil)
        e = @live[k]
        return if e["at"].nil?

        e["left"] = [e["at"] - at, 0].max.round(2)
        e["held"] = why if why
        e.delete("at")
        @tasks.delete(k)&.cancel!
      end

      def resume_timer(id, owner: nil)
        k = find(id, owner) or return false
        e = @live[k]
        return false if e["left"].nil?

        return false if e["away"]

        e["at"] = (now + e.delete("left").to_f).round(2)
        e.delete("held")
        schedule(k)
        save!
        true
      end

      # -- running ------------------------------------------------------------------------------------------

      def schedule(k)
        @tasks.delete(k)&.cancel!
        e = @live[k]
        return unless @started && e && e["at"] && !e["done"]

        @tasks[k] = @engine.scheduler.after([e["at"] - now, 0].max, owner: self, name: "timer #{k}") { due(k) }
      end

      def due(k)
        @tasks.delete(k)
        e = @live[k] or return
        t = @defs[e["id"]]
        return drop(k) && save! if t.nil? || t.error

        owner = resolve(e["owner"])
        if owner.nil?
          # what was destroyed took its timers along, so a thing that is not
          # there is with somebody who is away; a room or area is gone for good
          may_return?(t, e) ? leave(k) : drop(k)
          return save!
        end

        # its next time is set before it does anything: whatever happens, it
        # runs once for each time that it was due
        e["n"] = e["n"].to_i + 1
        over = !t.repeats? || (t.times.positive? && e["n"] >= t.times)
        owed = e["owed"].to_i
        if over then finish(k, t, e)
        elsif owed.positive?
          owed == 1 ? e.delete("owed") : e["owed"] = owed - 1
          e["at"] = (now + 1).round(2)
        else
          e["at"] = next_time(t, e)
        end
        schedule(k)
        save!
        carry_out(k, t, e, owner)
      end

      # Kept to its rhythm (a tick that came late does not move the next).
      def next_time(t, e)
        span = (e["seconds"] || t.seconds).to_f
        at = (e["base"] || e["at"]).to_f + span
        at = now + span if at <= now
        e.delete("base")
        (at + jitter(t)).round(2)
      end

      def finish(k, t, e)
        if t.auto? # (so that it does not begin again at the next start)
          e["done"] = now.round
          %w[at left owed].each { |f| e.delete(f) }
        else drop(k)
        end
      end

      def carry_out(k, t, e, owner)
        room = room_of(owner) || (e["room"] && world.room(e["room"]))
        actor = e["actor"] && world.players.find { |c| c.id == e["actor"] }
        entity = owner.is_a?(String) ? nil : owner
        if t.if
          r = @engine.conditions.evaluate(t.if, Conditions::Context.new(engine: @engine, actor: actor, room: room, entity: entity))
          unless r.met
            @engine.triggers.trace_timer(t, e, :skipped, "if: #{r.need || r.text} does not hold", room)
            return
          end
        end
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        run = Triggers::Actions::Run.new(engine: @engine, actor: actor, room: room, entity: entity || room, by: t.id, where: t.where, system: @engine.triggers)
        Security::Guard.section("timer #{t.id}") { Triggers::Actions.perform(t.actions, run) } unless t.actions.empty?
        @finished += 1
        ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0
        @engine.triggers.trace_timer(t, e, :done, nil, room, ms)
        @engine.events.publish(:timer_finished, timer: t.id, owner: entity || room, target: t.target, room: room, actor: actor)
      rescue ValidationError => err
        @engine.triggers.trace_timer(t, e, :refused, err.message, room)
      rescue StandardError, ScriptError, ScriptTimeout => err
        @errors[k] = { "at" => now.round, "text" => "#{err.class}: #{err.message}"[0, 300], "incident" => Log.exception(err, "timer #{t.id}") }
        @engine.triggers.trace_timer(t, e, :failed, err.message, room)
      end

      # An owner as saved -> the thing itself, a room, or the text for an
      # area, zone, territory or structure that is still there; nil if gone.
      def resolve(ref)
        kind, id = ref.to_s.split(":", 2)
        case kind
        when "room" then world.room(id)
        when "area" then world.areas.key?(id) ? ref : nil
        when "zone" then world.geography.key?(id) ? ref : nil
        when "world" then ref
        when "territory" then @engine.territories.holding(id) ? ref : nil
        when "structure"
          c = @engine.construction
          c.respond_to?(:structure) && (c.structure(id) || c.defs&.blueprint(id)) ? ref : nil
        else world.find(ref)
        end
      end

      def room_of(owner)
        case owner
        when Room then owner
        when String
          kind, id = owner.split(":", 2)
          case kind
          when "territory" then (h = @engine.territories.holding(id)) && h.seat && world.room(h.seat)
          when "area" then world.areas[id]&.rooms&.each_value&.first
          end
        else owner.respond_to?(:room) ? owner.room : nil
        end
      end

      def owner_gone(entity)
        keys = entity && @of_owner[entity.id] or return
        keys.dup.each { |k| drop(k) }
        save!
      end

      # On a thing that somebody took along who is away (not for ever).
      def waiting_for?(e) = (t = @defs[e["id"]]) && may_return?(t, e) && (e["away"].nil? || now - e["away"].to_f < AWAY_DAYS * 86_400)

      # Things, vehicles and companions go with their owners; an NPC that is
      # not there has been taken out of the world.
      def may_return?(t, e)
        return %w[item vehicle mount companion].include?(t.target.split(":").first) if t.target

        e["owner"].to_s.match?(/\A[iv]/) && !e["owner"].include?(":")
      end

      # Timers whose owner is no longer in the world, and owners' lists that
      # lead nowhere (diagnostics; `fix` takes them away).
      def orphans(fix: false)
        list = @live.select { |_, e| !@defs.key?(e["id"]) || (resolve(e["owner"]).nil? && !waiting_for?(e)) }.keys
        list.each { |k| drop(k) } if fix
        save! if fix && !list.empty?
        list
      end

      # -- saving, and the time the server was down ---------------------------------------------------------------

      def save! = world.queue_write(FILE, -> { to_h })

      def to_h
        { "format" => 1, "live" => @live, "saved" => now.round(1), "closed" => @closed }.compact
      end

      # The server is going down (how: "shutdown") or over to new code
      # ("hotboot", which is no interruption at all).
      def closing!(how)
        return if @live.empty?

        @closed = { "at" => now.round(2), "how" => how }
        save!
      end

      # It stays after all (a hot reboot that was called off).
      def staying!
        return unless @closed

        @closed = nil
        save!
      end

      def beat
        return if @live.empty?

        at = now.round
        @engine.store.transaction_async(label: "timers") { |tx| tx.write_json(SEEN, { "at" => at }) }
      end

      def load_state
        doc = @engine.store&.read_json(FILE) || {}
        seen = (@engine.store&.read_json(SEEN) || {})["at"].to_f
        @loaded = true
        (doc["live"] || {}).each do |k, e|
          next unless e.is_a?(Hash) && e["id"] && e["owner"] && k == key(e["id"], e["owner"])

          @live[k] = e.dup
          (@of_owner[e["owner"]] ||= []) << k
        end
        old = @live.select { |_, e| e["away"] && now - e["away"].to_f > AWAY_DAYS * 86_400 }.keys
        old.each { |k| drop(k) }
        settle_gap(doc["closed"], [doc["saved"].to_f, seen].max)
      end

      def settle_gap(closed, last)
        return if @live.empty?

        hot = closed.is_a?(Hash) && closed["how"] == "hotboot"
        from = closed.is_a?(Hash) ? closed["at"].to_f : last
        from = now if from <= 0 || from > now
        defs = policies
        @live.each { |k, e| after_gap(k, e, defs[e["id"]] || { "downtime" => "resume" }, from, hot) }
      end

      # (Read from the definitions as they are now, before they are checked.)
      def policies
        out = {}
        @engine.content.all(:timer).each { |d| out[d.id.to_s] = YamiMUD.best_effort("timer policy") { Conditions.data_of(d) } || {} }
        @engine.presentation&.records&.all("timer")&.each { |r| out[r.key] = r.data }
        out
      end

      def after_gap(k, e, data, from, hot)
        return if e["at"].nil? || e["done"]

        t = now
        gap = t - from
        span = [(e["seconds"] || data["every"] || data["after"]).to_f, 1.0].max
        if hot
          e["at"] = [e["at"], t + (rand * SPREAD)].max.round(2) if e["at"] < t
          return
        end
        case data["downtime"] || "resume"
        when "pause" then hold(k, from, "the server was down")
        when "skip"
          return if e["at"] > t

          if data["every"] then e["at"] = (e["at"] + (((t - e["at"]) / span).floor + 1) * span).round(2)
          else e.merge!("done" => t.round).delete("at")
          end
        when "catch_up"
          return if e["at"] > t

          missed = data["every"] ? ((t - e["at"]) / span).floor + 1 : 1
          run = [missed, (data["catch_up"] || 1).to_i.clamp(1, MAX_CATCH_UP)].min
          e["owed"] = run - 1 if run > 1
          e["at"] = (t + (rand * SPREAD)).round(2)
        else # resume
          e["at"] = (e["at"] + gap).round(2)
        end
      end

      def error_of(k) = @errors[k]

      def counts
        { "definitions" => @defs.size, "broken" => @defs.count { |_, t| t.error }, "running" => @live.count { |_, e| e["at"] },
          "held" => @live.count { |_, e| e["left"] }, "ended" => @live.count { |_, e| e["done"] }, "finished" => @finished, "scheduled" => @tasks.size }
      end
    end
  end
end
