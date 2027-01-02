# frozen_string_literal: true

module YamiMUD
  module Combat
    # Transient fighting state of one actor (actor.fighter). Nothing here is
    # saved: engagements, queues and stances end with a restart (see
    # docs/COMBAT.md, Persistence). What must survive (injuries, long
    # states, cooldowns, a defeat awaiting recovery) is in actor.combat_data.
    class Fighter
      attr_reader :actor, :queue, :cooldowns, :recent_defenses, :incoming, :flood
      attr_accessor :engagement, :target, :current, :stance, :cover, :aim, :grapple, :auto, :mode,
                    :last_hostile, :turn_left, :defeated, :think_event, :next_auto, :counter_until,
                    :reaction, :moving_until, :equip_lock, :last_known, :last_note, :guarding, :data_hand,
                    :counter_against, :skey, :ready_at, :reactions, :last_result, :stalled, :basics

      def initialize(actor)
        @actor = actor
        @queue = []
        @cooldowns = {}
        @recent_defenses = []
        @incoming = []
        @flood = [0.0, 0.0] # token bucket: [tokens, last refill]
        @stance = nil
        @cover = 0
        @auto = true
        @last_known = {}
      end

      def busy? = !@current.nil?

      # Cooldowns a hand-over carried over from the combatant this one took
      # the fight from (Combat#hand_over), for this engagement only: the
      # same controller can't dodge a cooldown by switching bodies. The
      # entity's own cooldowns (combat_data "cd") are never touched.
      def inherited_cd = (@inherited_cd ||= {})
      def clear_inherited! = (@inherited_cd = nil)

      # Not before (combat clock): a combatant that just took over the
      # fight waits out what it took over (its recovery) and the switch.
      def held?(now) = @ready_at.to_f > now

      # Weapon systems that act alongside the main action (a vehicle's
      # turrets, each worked by its gunner): {channel => Act}.
      def channels = (@channels ||= {})
      def channel_busy?(ch) = !channels[ch].nil?
      def engaged? = !@engagement.nil?

      # The fight is over: who it was with is no longer known here. (An NPC
      # lives for weeks, and kept every player it had last fought.)
      def forget_foes!
        @target = @counter_against = nil
        @recent_defenses.clear
        @last_known.clear
      end
    end

    # One engagement: the fighters in it, who is hostile to whom, distances
    # between them, threat, damage done (rewards), a seed for reproducible
    # results and a bounded log. Fighters may be in different rooms.
    class Engagement
      attr_reader :id, :started, :seed, :members, :hostile, :distance, :threat, :damage, :log, :kind, :support
      attr_accessor :mode, :turn, :ended, :last_activity, :rolls

      def initialize(id, started:, seed:, mode:, kind: "normal")
        @id = id
        @started = started
        @seed = seed
        @mode = mode
        @kind = kind
        @members = {}.compare_by_identity  # actor => {"side", "joined"}
        @hostile = {}.compare_by_identity  # actor => {actor => true}
        @distance = {}                     # "id|id" => band index (same room)
        @threat = {}.compare_by_identity   # actor => {actor => value}
        @damage = {}.compare_by_identity   # victim => {attacker => damage}
        @support = {}.compare_by_identity  # supporter => {ally => {"heal" => points, "aid" => points}}
        @log = []
        @rolls = 0
        @last_activity = started
      end

      def actors = @members.keys
      def member?(a) = @members.key?(a)
      def hostile?(a, b) = @hostile[a]&.key?(b) || false
      def hostiles_of(a) = (@hostile[a] || {}).keys
      def size = @members.size

      def pair(a, b) = a.id < b.id ? "#{a.id}|#{b.id}" : "#{b.id}|#{a.id}"

      def make_hostile(a, b)
        (@hostile[a] ||= {}.compare_by_identity)[b] = true
        (@hostile[b] ||= {}.compare_by_identity)[a] = true
      end

      def calm(a, b)
        @hostile[a]&.delete(b)
        @hostile[b]&.delete(a)
      end

      def remove(a)
        @members.delete(a)
        (@hostile.delete(a) || {}).each_key { |b| @hostile[b]&.delete(a) }
        @threat.delete(a)
        @threat.each_value { |t| t.delete(a) }
        @distance.delete_if { |k, _| k.start_with?("#{a.id}|") || k.end_with?("|#{a.id}") }
      end

      def any_hostility? = @hostile.any? { |a, h| @members.key?(a) && h.any? { |b, _| @members.key?(b) } }

      def add_threat(of, toward, amount)
        t = (@threat[of] ||= {}.compare_by_identity)
        t[toward] = (t[toward] || 0.0) + amount.to_f
      end

      # Support is recorded per ally (1.0.10 recorded it per side,
      # so it counted against every enemy of the engagement, and was lost
      # when engagements merged). kind: "heal" (restored, capped at the harm
      # the ally suffered when rewards are worked out) or "aid" (a buff or
      # protection newly given).
      def note_support(actor, ally, amount, kind = "heal")
        h = ((@support[actor] ||= {}.compare_by_identity)[ally] ||= Hash.new(0.0))
        h[kind] += amount.to_f
      end

      # Damage this combatant suffered in the engagement, from anyone.
      def harm_to(ally) = (@damage[ally] || {}).values.sum

      # Everyone who fought this victim: struck it, or was struck by it.
      def participants_against(victim)
        out = {}.compare_by_identity
        (@damage[victim] || {}).each_key { |a| out[a] = true }
        @damage.each { |hurt, by| out[hurt] = true if !hurt.equal?(victim) && by.key?(victim) }
        out
      end

      def note_damage(victim, attacker, amount)
        d = (@damage[victim] ||= {}.compare_by_identity)
        d[attacker] = (d[attacker] || 0.0) + amount.to_f
      end

      def record(entry, limit)
        @log << entry
        @log.shift while @log.size > limit
      end

      def to_h
        { "id" => @id, "kind" => @kind, "mode" => @mode, "started" => @started.round(3), "seed" => @seed,
          "members" => @members.map { |a, m| { "id" => a.id, "name" => a.name, "side" => m["side"], "room" => a.room&.id } },
          "hostile" => @hostile.flat_map { |a, h| h.keys.map { |b| [a.id, b.id] } }.select { |x, y| x < y } }
      end
    end

    # One action in progress (an attack, a defense, a reload...). `actor`
    # is the combatant performing it; `controller` the entity that decided
    # it (the same one in personal combat). Offensive properties are frozen
    # at commitment (`profile`), so changing equipment, moving, losing
    # control or dying afterwards cannot change what was launched.
    class Act
      attr_reader :id, :seq, :defn, :actor, :declared, :controller
      attr_accessor :targets, :room, :dir, :phase, :profile, :weapon, :reservations, :committed, :events,
                    :prep_end, :exec_start, :exec_end, :recover_end, :rng, :engagement, :aim, :data, :result,
                    :part, :cancelled, :priority, :channel

      def initialize(id:, seq:, defn:, actor:, declared:, controller: nil)
        @id = id
        @seq = seq
        @defn = defn
        @actor = actor
        @controller = controller || actor
        @declared = declared
        @targets = []
        @reservations = []
        @events = []
        @phase = "declared"
        @data = {}
        @priority = defn["priority"].to_i
      end

      def combatant = @actor
      def side = @side ||= Side.new(@actor, @controller)
      def category = @defn["category"]
      def kind = @defn["kind"] || "attack"
      def target = @targets.first
      def name = @defn.name
      def interruptible? = @defn["interruptible"] != false
      def cancel_events = @events.each(&:cancel!)

      def to_h
        { "id" => @id, "action" => @defn.id, "name" => name, "phase" => @phase, "actor" => @actor.id, "controller" => @controller.id,
          "targets" => @targets.map(&:id), "room" => @room&.id, "dir" => @dir }
      end
    end
  end
end
