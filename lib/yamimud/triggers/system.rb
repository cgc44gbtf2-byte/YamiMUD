# frozen_string_literal: true

module YamiMUD
  # Triggers (docs/TRIGGERS.md): "when this happens here, if that holds, do
  # these things", set up as data on rooms, exits, NPCs, things, equipment,
  # companions, mounts, vehicles, structures, territories, areas and zones.
  module Triggers
    WHO = %w[players npcs anyone].freeze
    PER = %w[trigger actor entity].freeze
    TARGETS = %w[room exit area zone world npc item companion mount vehicle structure territory deposit quest].freeze
    # A reward may be had once, or again after this long, or paid for.
    REWARD_COOLDOWN = 60

    # One trigger, read and checked.
    Trigger = Struct.new(:id, :where, :data, :target, :on, :match, :if, :require, :actions, :error, :stats, :within, keyword_init: true) do
      def name = data["name"] || id
      def before? = Events.before?(on)
      def priority = data["priority"].to_i
      def who = data["who"] || "players"
      def per = data["per"] || "trigger"
      def enabled? = data["enabled"] != false
      def owner = data["owner"] || where
      def limited? = data["limit"].to_i.positive? || data["cooldown"].to_f.positive?
    end

    # What a trigger has done since the server started.
    Stats = Struct.new(:fired, :refused, :skipped, :errors, :in_a_row, :last, :last_ms, :max_ms, :last_error, keyword_init: true) do
      def self.fresh = new(fired: 0, refused: 0, skipped: 0, errors: 0, in_a_row: 0, last_ms: 0.0, max_ms: 0.0)
    end

    # Reads a trigger from a record or a pack's definition. area: the key of
    # the area it lives in (its target and the exits it names are there).
    def self.check(data, area: nil, known: nil)
      on = data["on"].to_s
      raise ValidationError, "on: what it waits for (#{Events::LIST.keys.join(', ')})" if on.empty?
      raise ValidationError, "on: there is no event '#{on}' (#{Events::LIST.keys.join(', ')})" unless Events.known?(on)

      target = target!(data["target"], area)
      match = (data["match"] || {}).to_h { |k, v| [k.to_s, v] }
      bad = match.keys - Events.facts(on)
      raise ValidationError, "match: #{on} says #{Events.facts(on).empty? ? 'nothing to match' : Events.facts(on).join(', ')}" unless bad.empty?
      raise ValidationError, "who is #{WHO.join(', ')}" if data["who"] && !WHO.include?(data["who"])
      raise ValidationError, "per is #{PER.join(', ')}" if data["per"] && !PER.include?(data["per"])
      raise ValidationError, "chance is above 0 and at most 100" if data["chance"] && !data["chance"].to_f.between?(0.001, 100)
      raise ValidationError, "cooldown is 0 seconds to a year" if data["cooldown"] && !data["cooldown"].to_f.between?(0, 366 * 86_400)
      raise ValidationError, "limit is 1 or more" if data["limit"] && data["limit"].to_i < 1

      cond = data["if"].to_s.empty? ? nil : Conditions.compile(data["if"], known: known)
      req = data["require"].to_s.empty? ? nil : Conditions.compile(data["require"], known: known)
      acts = Actions.parse(data["do"], area: area)
      check_before!(on, req, data, acts)
      check_rewards!(data, on, acts)
      check_scope!(acts, area) if area
      # on a thing of some other area it listens only inside its own
      kind, ref = target.split(":", 2)
      within = area if area && !(%w[room exit area npc item mount vehicle].include?(kind) && ref.split(%r{[:/]}).first == area)
      Trigger.new(data: data, target: target, on: on, match: match, if: cond, require: req, actions: acts, stats: Stats.fresh, within: within)
    end

    def self.check_before!(on, req, data, acts)
      unless Events.before?(on)
        raise ValidationError, "require and deny need an event that can still be refused (#{Events::LIST.keys.grep(/\Abefore_/).join(', ')})" if req || !data["deny"].to_s.empty?
        raise ValidationError, "do: what it does" if acts.empty?

        return
      end
      bad = acts.reject { |h| Actions::LIST[h["do"]].before }.map { |h| h["do"] }.uniq
      unless bad.empty?
        raise ValidationError, "#{on} comes before the thing is done, and it may still be refused: only message and tell go there, not #{bad.join(', ')} (use #{after_of(on)})"
      end
      raise ValidationError, "#{on} needs require, deny or do" if req.nil? && data["deny"].to_s.empty? && acts.empty?
    end

    def self.after_of(on)
      base = on.delete_prefix("before_")
      Events.known?("after_#{base}") ? "after_#{base}" : (Events.known?(base) ? base : "a later event")
    end

    # Nothing to be had again and again for nothing.
    def self.check_rewards!(data, on, acts)
      kinds = acts.map { |h| Actions::LIST[h["do"]] }
      return unless acts.any? { |h| Actions::LIST[h["do"]].reward && !(h["do"] == "standing" && h["amount"].negative?) }
      return if data["limit"] || data["cooldown"].to_f >= REWARD_COOLDOWN || on == "quest_complete" || kinds.any? { |k| %w[take charge].include?(k.id) }

      raise ValidationError, "it gives something each time: add a limit, a cooldown of #{REWARD_COOLDOWN} seconds or more, or take or charge something for it"
    end

    # A builder's area trigger acts in that area.
    def self.check_scope!(acts, area)
      acts.each do |h|
        [h["exit"], h["room"], (h["to"] if ID.ref?(h["to"].to_s))].compact.each do |ref|
          raise ValidationError, "#{h['do']}: #{ref} is outside the area #{area}" unless ref.split(":").first == area
        end
      end
      wide = acts.find { |h| h["scope"].to_s.match?(/\A(area|zone|room):/) && h["scope"].split(":")[1] != area } ||
             acts.find { |h| %w[zone world].include?(h["to"]) }
      raise ValidationError, "#{wide['do']}: an area's trigger stays in its area" if wide
    end

    # "room:hall", "exit:area:hall/north", "npc:guard", "area", "world"
    def self.target!(text, area)
      t = text.to_s.strip.downcase
      raise ValidationError, "target: what it is on, e.g. room:area:key, item:area:key, exit:area:key/north, area, territory:<id>" if t.empty?
      return "area:#{area}" if t == "area" && area
      if t == "world"
        raise ValidationError, "target: an area's trigger cannot listen to the whole world (area:#{area})" if area

        return t
      end

      kind, ref = t.split(":", 2)
      raise ValidationError, "target: #{kind} is not one of #{TARGETS.join(', ')}" unless TARGETS.include?(kind)
      raise ValidationError, "target: which #{kind}?" if ref.to_s.empty?

      case kind
      when "room", "npc", "item", "mount", "vehicle"
        ref = ID.qualify(ref, area) if area && !ref.include?(":")
        raise ValidationError, "target: #{kind}:area:key" unless ID.ref?(ref)
      when "exit"
        room, dir = ref.split("/", 2)
        room = ID.qualify(room, area) if area && !room.include?(":")
        raise ValidationError, "target: exit:area:room/direction" unless dir && ID.ref?(room)

        ref = "#{room}/#{Directions.normalize(dir)}"
      else
        raise ValidationError, "target: '#{ref}' is not an id" unless Attributes::ID.match?(ref) || ID.ref?(ref)
      end
      if area && %w[room exit area].include?(kind) && ref.split(%r{[:/]}).first != area
        raise ValidationError, "target: #{ref} is outside the area #{area}"
      end
      raise ValidationError, "target: an area's trigger cannot listen to #{kind == 'zone' ? 'a whole zone' : 'the world'}" if area && kind == "zone"

      "#{kind}:#{ref}"
    end

    # engine.triggers
    class System
      include Tracing

      FILE = "world/triggers.json"
      MAX_DEPTH = 6       # a trigger's actions set off another, and so on
      MAX_PER_EVENT = 64  # triggers run by one happening, all told
      BREAKER = 5         # failures in a row, after which one is switched off
      PRIORITY = 20       # on the event bus: before the packs' ordinary hooks

      attr_reader :engine, :stats

      def initialize(engine)
        @engine = engine
        @by = {}
        @all = {}
        @runs = {}
        @passes = {}
        @off = {}
        @counted = []
        @running = {}
        @depth = 0
        @budget = 0
        @events_heard = 0
        @wants_zones = false
        init_tracing
      end

      def world = @engine.world
      def conditions = @engine.conditions
      def now = Time.now.to_f
      def all = @all.values
      def find(id) = @all[id.to_s] || one_named(id.to_s)
      def started? = @started == true

      # "alarm" finds "town:alarm" when there is only one.
      def one_named(id)
        list = @all.values.select { |t| t.id.end_with?(":#{id}") }
        list.size == 1 ? list.first : nil
      end

      # -- setting up --------------------------------------------------------------------------------

      def start
        load_state unless @loaded
        @started = true
        rebuild!
      end

      def stop
        @started = false
        @engine.events.unsubscribe_owner(self)
      end

      # Reads every definition again. A broken one is kept, switched off and
      # listed with what is wrong; what ran before keeps its counts.
      def rebuild!
        old = @all
        @all = {}
        @engine.content.all(:trigger).each { |d| add(d.id.to_s, "pack:#{d.pack}", nil) { Conditions.data_of(d) } }
        @engine.presentation&.records&.all("trigger")&.each do |r|
          area = world.areas.key?(r.where) ? r.where : nil
          add(r.key, r.where, area) { r.data }
        end
        @all.each { |id, t| t.stats = old[id].stats if old[id] && old[id].data == t.data }
        index!
        subscribe! if @started
        self
      end

      def add(id, where, area)
        data = yield
        t = Triggers.check(data, area: area)
        t.id = id
        t.where = where
        @all[id] = t
      rescue ValidationError => e
        Log.warn("trigger #{id} (#{where}): #{e.message}; it does nothing")
        @all[id] = Trigger.new(id: id, where: where, data: data || {}, target: (data || {})["target"].to_s, on: (data || {})["on"].to_s,
                               match: {}, actions: [], error: e.message, stats: Stats.fresh)
      end

      def index!
        @by = Hash.new { |h, k| h[k] = {} }
        @all.each_value do |t|
          next if t.error

          (@by[t.on][t.target] ||= []) << t
        end
        @by.each_value { |h| h.each_value { |list| list.sort_by! { |t| [-t.priority, t.id] } } }
        @by.default_proc = nil
      end

      # Only what a trigger waits for is listened to: a game without
      # triggers pays nothing.
      def subscribe!
        @engine.events.unsubscribe_owner(self)
        @by.each_key do |on|
          Events::LIST[on].each do |spec|
            @engine.events.subscribe(spec.bus, priority: PRIORITY, owner: self) { |e| heard(spec, e) }
          end
        end
        @counted = @all.each_value.select { |t| t.error.nil? && t.limited? && t.per != "trigger" }
        return if @counted.empty? && @passes.empty?

        @engine.events.subscribe(:entity_destroyed, owner: self) { |e| forget_entity(e[:entity]) }
      end

      # A creature or thing that is destroyed never comes back under its
      # name: what was counted for it goes with it. (Players are not
      # destroyed; what they have had is remembered.)
      def forget_entity(entity)
        return if entity.nil? || entity.is_a?(Character)

        n = @passes.delete(entity.id) ? 1 : 0
        @counted.each { |t| n += 1 if @runs.delete("#{t.id}|#{entity.id}") }
        save! if n.positive?
      end

      def size = @all.size

      # -- when something happens ------------------------------------------------------------------------

      def heard(spec, event)
        return if event.cancelled?

        h = Security::Guard.section("trigger event #{spec.id}") { spec.about.call(event, @engine) } or return
        @events_heard += 1
        list = matching(spec.id, h)
        return if list.empty? && !tracing?

        trace_event(spec, h, list) if tracing?
        outer = @depth.zero?
        @budget = MAX_PER_EVENT if outer
        if @depth >= MAX_DEPTH
          note_stopped(spec, h, "triggers set each other off more than #{MAX_DEPTH} deep")
          return
        end
        @depth += 1
        begin
          list.each do |t|
            break if event.cancelled?

            if @budget <= 0
              note_stopped(spec, h, "more than #{MAX_PER_EVENT} triggers for one event")
              break
            end
            run(t, h)
          end
        ensure
          @depth -= 1
        end
      end

      # The triggers on what this is about, then on its place, in order of
      # priority.
      def matching(on, h)
        table = @by[on] or return []
        return table.values.flatten if h.keys == [:all]

        places = h.places || (h.room ? Events.places_of(@engine, h.room) : ["world"])
        found = nil
        (h.keys + places).each { |k| (l = table[k]) && (found = found ? found | l : l) }
        return [] unless found

        found.size == 1 ? found : found.sort_by { |t| [-t.priority, t.id] }
      end

      # One trigger, for one happening. Returns what came of it.
      def run(t, h)
        why = skip(t, h)
        if why
          t.stats.skipped += 1
          trace_run(t, h, :skipped, why) if tracing?
          return :skipped
        end
        @budget -= 1
        t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        key = [t.id, h.entity || h.room].hash
        @running[key] = true
        begin
          result, note = Security::Guard.section("trigger #{t.id}") { t.before? ? decide(t, h) : act(t, h) }
          t.stats.in_a_row = 0 unless result == :failed
        rescue StandardError, ScriptError, SystemStackError, ScriptTimeout => e
          result = :failed
          note = failed!(t, e)
        ensure
          @running.delete(key)
        end
        ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000.0
        t.stats.last_ms = ms
        t.stats.max_ms = ms if ms > t.stats.max_ms
        t.stats.last = now unless result == :skipped
        t.stats.fired += 1 if result == :done
        t.stats.refused += 1 if result == :refused
        trace_run(t, h, result, note, ms) if tracing?
        result
      end

      # Why it does nothing this time (nil: it runs).
      def skip(t, h, quiet: false)
        return "switched off" unless on?(t)
        return "outside its area" if t.within && h.room && h.room.area&.key != t.within
        return "not for #{h.actor.is_a?(Character) ? 'players' : 'this'}" unless who?(t, h)
        return "already running" if !quiet && @running[[t.id, h.entity || h.room].hash]

        t.match.each { |k, v| return "#{k} is #{h.facts[k].inspect}" unless same?(h.facts[k], v) }
        if t.limited?
          why = spent(t, h) and return why
        end
        return "chance" if t.data["chance"] && conditions.roll >= t.data["chance"].to_f
        return nil unless t.if

        r = conditions.evaluate(t.if, context(h))
        r.met ? nil : "if: #{r.need || r.text} does not hold"
      end

      def same?(have, want)
        return want.any? { |w| same?(have, w) } if want.is_a?(Array)

        # (a quest or timer of an area may be called by its short name)
        have.to_s == want.to_s || (have.is_a?(String) && !want.to_s.include?(":") && have.end_with?(":#{want}"))
      end

      def who?(t, h)
        case t.who
        when "anyone" then true
        when "npcs" then !h.actor.nil? && !h.actor.is_a?(Character)
        else h.actor.nil? || h.actor.is_a?(Character)
        end
      end

      def context(h) = Conditions::Context.new(engine: @engine, actor: h.actor, room: h.room, entity: h.entity, exit: h.exit, event: h.facts)

      # A trigger before the thing is done: it may refuse, with a reason.
      def decide(t, h)
        if t.require
          r = conditions.evaluate(t.require, context(h))
          unless r.met
            reason = t.data["deny"].to_s.empty? ? (conditions.refusal(r) || "You can't do that.") : t.data["deny"]
            h.bus&.cancel!(words(reason, t, h))
            return [:refused, r.need || r.text]
          end
        elsif !t.data["deny"].to_s.empty?
          h.bus&.cancel!(words(t.data["deny"], t, h))
          return [:refused, "deny"]
        end
        Actions.perform(t.actions, run_for(t, h)) unless t.actions.empty?
        [:done, nil]
      end

      # A trigger once it is done. It counts as used before its actions run
      # (they cannot set it off again), and not at all if they are refused.
      def act(t, h)
        slot = use!(t, h)
        Actions.perform(t.actions, run_for(t, h))
        [:done, nil]
      rescue Actions::NoActor => e
        unuse!(t, slot)
        [:skipped, e.message]
      rescue ValidationError => e
        unuse!(t, slot)
        h.actor.send_text(e.message) if h.actor.is_a?(Character)
        [:refused, e.message]
      rescue StandardError
        unuse!(t, slot)
        raise
      end

      def words(text, t, h) = run_for(t, h).words(text)

      def run_for(t, h)
        Actions::Run.new(engine: @engine, actor: h.actor, room: h.room || (h.actor.respond_to?(:room) ? h.actor.room : nil),
                         entity: h.entity, exit: h.exit, by: t.id, where: t.where, system: self)
      end

      def failed!(t, e)
        t.stats.errors += 1
        t.stats.in_a_row += 1
        incident = Log.exception(e, "trigger #{t.id}")
        t.stats.last_error = { "at" => now, "text" => "#{e.class}: #{e.message}"[0, 300], "incident" => incident }
        if t.stats.in_a_row >= BREAKER
          switch(t, false, by: "the engine, after #{BREAKER} errors in a row")
          @engine.alert_staff("{yellow}Trigger #{t.id} was switched off after #{BREAKER} errors in a row (trigger show #{t.id}).{x}") if @engine.respond_to?(:alert_staff)
        end
        t.stats.last_error["text"]
      end

      def note_stopped(spec, h, why)
        @stopped = @stopped.to_i + 1
        @engine.metrics&.increment("triggers.stopped")
        Log.warn("triggers: #{why} (#{spec.id} at #{h.room&.id || h.keys.first})") if @stopped % 100 == 1
        trace_note("#{spec.id}: stopped, #{why}") if tracing?
      end
      attr_reader :stopped

      # -- limits and cooldowns (saved) ---------------------------------------------------------------------

      def slot_of(t, h)
        case t.per
        when "actor" then "#{t.id}|#{h.actor&.id}"
        when "entity" then "#{t.id}|#{thing_id(h)}"
        else t.id
        end
      end

      def thing_id(h)
        e = h.entity
        return "#{h.room&.id}/#{e.direction}" if e.is_a?(Exit)

        e.respond_to?(:id) ? e.id : h.keys.first
      end

      def spent(t, h)
        u = @runs[slot_of(t, h)] or return nil
        return "limit of #{t.data['limit']} reached" if t.data["limit"] && u["n"].to_i >= t.data["limit"].to_i

        left = u["t"].to_f + t.data["cooldown"].to_f - now
        left.positive? ? "#{left.ceil} s of its cooldown left" : nil
      end

      def use!(t, h)
        return nil unless t.limited?

        slot = slot_of(t, h)
        was = @runs[slot]
        @runs[slot] = { "n" => was ? was["n"].to_i + 1 : 1, "t" => now.round(1) }
        save!
        [slot, was]
      end

      def unuse!(t, slot)
        return unless slot

        slot[1] ? @runs[slot[0]] = slot[1] : @runs.delete(slot[0])
        save!
        t
      end

      # Forgets how often a trigger has run (for one person, or altogether).
      def reset!(t, actor: nil)
        keys = @runs.keys.select { |k| actor ? k == "#{t.id}|#{actor.id}" : k == t.id || k.start_with?("#{t.id}|") }
        keys.each { |k| @runs.delete(k) }
        save! unless keys.empty?
        keys.size
      end

      def uses(t) = @runs.select { |k, _| k == t.id || k.start_with?("#{t.id}|") }

      # -- on and off ------------------------------------------------------------------------------------------

      def on?(t) = t.enabled? && !@off.key?(t.id) && t.error.nil?

      # Switched on or off while the game runs, without changing the record.
      # Kept over restarts until it is switched back.
      def switch(t, on, by:)
        on ? @off.delete(t.id) : @off[t.id] = { "by" => by.to_s, "at" => now.round }
        t.stats.in_a_row = 0 if on
        save!
        on?(t)
      end

      def off_since(t) = @off[t.id]

      # -- passes: leave to do something, for a while ------------------------------------------------------------

      def grant_pass(actor, id, seconds = nil)
        (@passes[actor.id] ||= {})[id.to_s] = seconds ? (now + seconds.to_f).round(1) : 0
        save!
      end

      def revoke_pass(actor, id)
        list = @passes[actor.id] or return
        list.delete(id.to_s)
        @passes.delete(actor.id) if list.empty?
        save!
      end

      def pass_until(actor, id) = @passes.dig(actor.id, id.to_s)

      def restore_pass(actor, id, was)
        was.nil? ? revoke_pass(actor, id) : (@passes[actor.id] ||= {})[id.to_s] = was
        save!
      end

      def pass?(actor, id)
        u = actor.respond_to?(:id) ? pass_until(actor, id) : nil
        !u.nil? && (u.to_f.zero? || u.to_f > now)
      end

      def passes_of(actor) = (@passes[actor.id] || {}).select { |_, u| u.to_f.zero? || u.to_f > now }

      # -- saving ------------------------------------------------------------------------------------------------
      #
      # Counts, cooldowns and passes go into the same snapshot as what the
      # actions gave, so a crash never keeps one without the other.

      def save! = world.queue_write(FILE, -> { to_h })

      def to_h
        prune!
        { "format" => 1, "runs" => @runs, "passes" => @passes, "off" => @off }
      end

      # What no longer says anything: cooldowns that are over, passes that
      # have run out. Counts of triggers that are gone are kept for thirty
      # days, in case a draft or a pack brings them back. (Once a minute is
      # enough: it looks at every one.)
      def prune!
        t = now
        return if @pruned && (t - @pruned).between?(0, 60)

        @pruned = t
        @runs.delete_if do |slot, u|
          trig = @all[slot.split("|", 2).first]
          age = t - u["t"].to_f
          trig.nil? ? age > 30 * 86_400 : (!trig.data["limit"] && age > trig.data["cooldown"].to_f)
        end
        @passes.each_value { |h| h.delete_if { |_, u| u.to_f.positive? && u.to_f <= t } }
        @passes.delete_if { |_, h| h.empty? }
      end

      def load_state
        doc = @engine.store&.read_json(FILE) || {}
        @runs = (doc["runs"] || {}).select { |_, v| v.is_a?(Hash) }
        @passes = (doc["passes"] || {}).select { |_, v| v.is_a?(Hash) }
        @off = (doc["off"] || {}).select { |_, v| v.is_a?(Hash) }
        @loaded = true
      end

      # -- asking without doing -----------------------------------------------------------------------------------

      # What would happen if the actor did this now: nothing is changed, no
      # count is used, nobody is told. Returns lines for staff.
      def preview(t, actor: nil, room: nil, entity: nil)
        return ["{red}It does nothing:{x} #{t.error}"] if t.error

        entity ||= sample_entity(t, room)
        room ||= entity.respond_to?(:room) ? entity.room : (entity.is_a?(Room) ? entity : actor&.room)
        h = Events::Happening.new(actor: actor, room: room, entity: entity, exit: entity.is_a?(Exit) ? entity : nil, keys: [t.target], facts: t.match.dup)
        out = []
        out << "#{on?(t) ? '{green}on{x}' : '{red}switched off{x}'}, waits for #{t.on} on #{t.target}#{" where #{t.match.map { |k, v| "#{k}=#{v}" }.join(', ')}" unless t.match.empty?}"
        out << "{red}not for #{actor.is_a?(Character) ? 'players' : 'NPCs'}{x} (who: #{t.who})" unless who?(t, h)
        why = t.limited? ? spent(t, h) : nil
        out << "{red}not now:{x} #{why}" if why
        out << "chance #{t.data['chance']}%" if t.data["chance"]
        [["if", t.if], ["require", t.require]].each do |label, c|
          next unless c

          r = conditions.evaluate(c, context(h))
          out << "#{label}: #{ANSI.escape(c.to_s)}"
          out.concat(conditions.preview(r, 1))
          out << "  {dim}a player would be told:{x} #{words(t.data['deny'].to_s.empty? ? (conditions.refusal(r) || "You can't do that.") : t.data['deny'], t, h)}" if label == "require" && !r.met
        end
        out << "it refuses: #{words(t.data['deny'], t, h)}" if t.before? && t.require.nil? && !t.data["deny"].to_s.empty?
        unless t.actions.empty?
          out << "it would:"
          out.concat(Actions.describe(t.actions, run_for(t, h)).map { |l| "  - #{l}" })
        end
        out << "{dim}Nothing was changed.{x}"
        out
      end

      # Something in the room the trigger is on, for a preview.
      def sample_entity(t, room)
        kind, ref = t.target.split(":", 2)
        case kind
        when "room" then world.room(ref)
        when "exit"
          id, dir = ref.split("/", 2)
          world.room(id)&.get_exit(dir)
        when "item", "npc", "mount", "vehicle" then Array(room&.contents).find { |e| e.respond_to?(:proto_id) && e.proto_id == ref } || room
        else room
        end
      end

      # What is on an entity, a room or an exit, in the order it would run.
      def on(*keys) = @all.values.select { |t| keys.include?(t.target) }.sort_by { |t| [t.on, -t.priority, t.id] }

      def keys_for(entity, room: nil)
        case entity
        when Room then [Events.room_key(entity)]
        when Exit then room ? [Events.exit_key(room, entity)] : []
        else Events.kinds_of(entity, @engine)
        end
      end

      def counts
        { "triggers" => @all.size, "broken" => @all.count { |_, t| t.error }, "off" => @all.count { |_, t| t.error.nil? && !on?(t) },
          "events" => @by.keys.sort, "heard" => @events_heard, "stopped" => @stopped.to_i, "fired" => @all.sum { |_, t| t.stats.fired },
          "limits" => @runs.size, "passes" => @passes.sum { |_, h| h.size } }
      end
    end
  end
end
