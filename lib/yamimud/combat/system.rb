# frozen_string_literal: true

module YamiMUD
  module Combat
    # engine.combat: the Universal Combat and Projectile System. Dormant
    # until a content pack declares combat definitions. Built from
    # independent parts, each a module with its own API (docs/COMBAT.md):
    #
    #   Engagements  who fights whom          Actions      declare, schedule, phases
    #   Resolution   the pipeline             Weapons      equipment, ammunition
    #   Ranged       positions, lines, range  Projectiles  scheduled projectiles
    #   Area         area patterns            Body         anatomy, injuries
    #   States       states, grappling        Defeat       defeat, death, rewards
    #   Rules        PvP, safe rooms, modes   AI           combat decisions
    #   Tactics      defense, aim, flee       Presentation messages, logs, GMCP/MSDP
    #   Rounds       round-based modes (1.0.35)
    #   Control      controllers and combatants (Context)
    #
    # Time comes from a Timeline: the engine scheduler drives it in the
    # live game, a virtual clock in simulations (Combat::Simulation), so
    # both run the same code in the same order.
    class System
      include Control
      include Engagements
      include Actions
      include Resolution
      include Weapons
      include Ranged
      include Projectiles
      include Area
      include Body
      include States
      include Defeat
      include Rules
      include AI
      include Tactics
      include Rounds
      include BasicAttacks
      include Presentation
      include Feed
      include Summary

      attr_reader :defs, :stats, :engine, :timeline

      def initialize(engine)
        @engine = engine
        @pack_ops = {}
        @pack_hooks = {}
        @defs = Registry.empty
        @enabled = false
        @stats = Hash.new(0)
        @wear_pending = {}.compare_by_identity
        @vital_cache = {}.compare_by_identity
        @engagements = {}
        @remembered = {}.compare_by_identity # combatant => [when, the engagement it left]
        @active = {}.compare_by_identity
        @controls = {}.compare_by_identity
        @controlled = {}.compare_by_identity
        @projectiles = {}
        @projectiles_by_room = {}
        @corpses = {}
        @rewarded = {}
        @offers = {}
        @consent = {}
        @changed = {}.compare_by_identity
        @sent = {}.compare_by_identity
        @recent = []
        @archive = []
        @eng_seq = @act_seq = @proj_seq = @death_seq = @injury_seq = 0
        # Act numbers restart with the process, but resource operation ids
        # are remembered by each entity (saved with it) to refuse a replay:
        # this boot's own prefix keeps a new "a1" from looking like an old
        # one (which would make a hit or a cost silently not happen).
        @op_prefix = Random.new_seed.to_s(36)[0, 5]
        @proto_cache = {}
        @trace_detail = false
        @timeline = Timeline.new(clock: -> { @engine.scheduler.now }, on_change: ->(at) { wake(at) })
        @timeline.after_batch = ->(t) { batch_done(t) }
        @extensions = []
      end

      # Engine systems that extend combat (the vehicle system): asked, in
      # order, for answers the combat code cannot know by itself. An
      # extension implements any of:
      #   authorize?(who, combatant, channel)  may `who` act as `combatant` on `channel`?
      #   max_channels(combatant)              weapon systems that may act at once
      #   vital_for(entity)                    resource whose exhaustion is defeat (hull)
      #   stat_map(entity)                     {combat stat => {weights}}: what "reflexes" means for it
      #   scale_of(entity)                     physical scale (1 = a person)
      #   damage_factor(ctx)                   multiplier on damage (weapon scale against target scale)
      #   occupants(entity) / listeners(entity)
      #   defeated(entity, ctx)                true when it handled the defeat itself
      #   action_restriction(combatant, d, act) why it can't act now (unpowered, disabled), or nil
      #   weapon_items(entity) / hit_bonus(ctx)
      #   ally?(a, b)                  true: on the same side (spared by area attacks without friendly fire)
      #   attack_restriction(controller, target_controller, combatant, target)  why not (a party's friendly fire)
      #   locked_on?(combatant, target, rooms)  true: its sensors hold a target it cannot see
      #   pvp_permitted?(controller, target_controller, combatant, target)  true: players may fight here
      #                                        though the server's PvP rule forbids it (faction warfare)
      #   reward_weights(victim, weights, info)  re-weighted shares of a defeat's rewards (a party's distribution)
      #   distribute_loot(victim, drops, into, weights, defeat)  true when it placed the loot itself
      attr_reader :extensions

      def extend_with(ext)
        @extensions.delete_if { |e| e.equal?(ext) }
        @extensions << ext
        @ext_for = nil
        @vital_cache.clear
      end

      def remove_extension(ext)
        @extensions.delete_if { |e| e.equal?(ext) }
        @ext_for = nil
      end

      # Labels for guarded sections, built once per name.
      EXT_LABELS = Hash.new { |h, k| h[k] = "extension #{k}".freeze }
      ENVIRONMENT_STAGES = %i[accuracy damage timing].freeze
      FORMULA_LABELS = Hash.new { |h, k| h[k] = "combat formula #{k}".freeze }

      # The first non-nil answer from an extension (guarded).
      # Whether a combatant can take an exit at all, and moving it (fleeing,
      # pursuing): an extension moves its own entities (a vehicle with
      # everyone aboard); actors walk.
      attr_reader :op_prefix

      def exit_usable?(entity, ex)
        return true if @extensions.empty?

        ext_value(:exit_usable?, entity, ex) != false
      end

      def move_combatant(entity, dest, direction: nil)
        return if !@extensions.empty? && ext_value(:move_combatant, entity, dest, direction)

        @engine.world.move_actor(entity, dest, direction: direction)
      end

      # The first non-nil answer of the extensions that implement `name`
      # (which ones do is worked out once per name, until extensions change).
      def ext_value(name, *args)
        list = (@ext_for ||= {})[name] ||= @extensions.select { |e| e.respond_to?(name) }
        return nil if list.empty?

        label = EXT_LABELS[name]
        list.each do |e|
          v = guarded(label) { e.public_send(name, *args) }
          return v unless v.nil?
        end
        nil
      end

      def world = @engine.world
      def api = @engine.api
      def rpg = @engine.rpg
      def gear = @engine.gear
      def events = @engine.events
      def config(key, default = nil) = @engine.config["combat.#{key}"].then { |v| v.nil? ? default : v }
      def enabled? = @enabled
      def pack_enabled? = @pack_ops.any? { |_, ops| !ops.empty? }
      def policy(key) = @defs.policy[key.to_s]

      # Room flags combat reads (Building::Validator.room_flags).
      def room_flags = ["pvp", "arena", policy("safe_flag")].compact
      def ref = @ref ||= policy("stat_ref").to_f

      # Seconds for timing (monotonic live, virtual in simulations).
      def clock_now = @timeline.now
      # Wall-clock seconds for what is saved (cooldowns, states, defeats).
      def wall_now = rpg.now

      # Simulations (and tests) run on their own clock.
      attr_writer :seed_source, :log_hook, :trace_detail

      def use_clock!(clock)
        @virtual = true
        @timeline = Timeline.new(clock: clock)
        @timeline.after_batch = ->(t) { batch_done(t) }
      end

      def virtual? = @virtual == true

      # -- definitions ---------------------------------------------------------------

      def pack_loaded(pack, ops, hooks)
        @pack_ops[pack] = ops
        @pack_hooks[pack] = hooks
      end

      def pack_unloaded(pack)
        @pack_ops.delete(pack)
        @pack_hooks.delete(pack)
      end

      def flat_ops(pack_ops = @pack_ops)
        rpg.ordered_packs(pack_ops.keys).flat_map { |p| pack_ops[p].map { |op| [p, op] } }
      end

      def merged_hooks(pack_hooks = @pack_hooks)
        out = { formulas: PackDSL::FORMULAS.to_h { |k| [k, []] }, restrictions: [], checks: {}, occupants: [],
                presentation: [], ranks: [], boss_status: [] }
        rpg.ordered_packs(pack_hooks.keys).each do |p|
          h = pack_hooks[p]
          h[:formulas].each { |k, v| out[:formulas][k].concat(v) }
          out[:restrictions].concat(h[:restrictions])
          out[:checks].merge!(h[:checks])
          out[:occupants].concat(h[:occupants] || [])
          %i[presentation ranks boss_status].each { |k| out[k].concat(h[k] || []) } # (1.0.12)
        end
        out
      end

      def live_records = world ? world.geography.records : {}

      def check_pack(name, ops, hooks)
        before = Registry.build(flat_ops(@pack_ops.except(name)), {}).problems
        after = Registry.build(flat_ops(@pack_ops.merge(name => ops)), {}, hooks: merged_hooks(@pack_hooks.merge(name => hooks))).problems
        after - before
      end

      def check_records(records)
        base = Registry.build(flat_ops, {}).problems
        Registry.build(flat_ops, records).problems - base
      end

      def rebuild!
        was = @defs
        @defs = Registry.build(flat_ops, live_records, hooks: merged_hooks)
        @ref = nil
        @proto_cache.clear
        @enabled = config("enabled", true) != false && pack_enabled? && !@defs.empty?
        @defs.problems.each { |p| Log.warn("combat: #{p}") }
        return if @defs.empty? && was.empty?

        Log.info("combat: #{@defs.ids(:action).size} actions, #{@defs.ids(:mode).size} modes, #{@defs.ids(:projectile).size} projectile types, " \
                 "#{@defs.ids(:band).size} range bands")
      end

      def definitions_changed! = rebuild!

      # -- lifecycle ------------------------------------------------------------------

      def start
        @engine.scheduler.cancel_owner(:combat)
        @engine.events.unsubscribe_owner(:combat)
        @tick_task = nil
        @tick_at = nil
        return unless enabled?

        ev = @engine.events
        ev.subscribe(:actor_entered, owner: :combat) { |e| entered(e[:actor], e[:room], e[:from]) }
        ev.subscribe(:before_move, owner: :combat, priority: -4) { |e| check_move(e) }
        ev.subscribe(:entity_destroying, owner: :combat) { |e| gone(e[:entity]) }
        ev.subscribe(:character_leaving, owner: :combat) { |e| gone(e[:character]) }
        # (and again as it is taken out of the world: whatever it was given
        # to do while its save ran, an auto-flee say, goes with it)
        ev.subscribe(:character_logout, owner: :combat) { |e| gone(e[:character]) }
        ev.subscribe(:character_login, owner: :combat) { |e| logged_in(e[:character], e[:session]) }
        ev.subscribe(:character_restored, owner: :combat) { |e| logged_in(e[:character], e[:session]) }
        ev.subscribe(:character_reconnect, owner: :combat) do |e|
          if (f = e[:character].fighter)
            f.auto = true
            kick_auto(e[:character]) if engaged?(e[:character]) # (1.0.35: their attacks go on without a word)
          end
          send_combat(e[:session], force: true)
        end
        ev.subscribe(:character_linkdead, owner: :combat) { |e| linkdead(e[:character]) }
        ev.subscribe(:saving_all, owner: :combat) { |_e| flush_wear }
        # skill progress during a fight, for its summary
        ev.subscribe(:skill_experience_gained, owner: :combat) { |e| tally_progress(e) if @tallies && !@tallies.empty? }
        ev.subscribe(:transformation_applied, owner: :combat) { |e| transformation_applied(e) }
        ev.subscribe(:before_quit, owner: :combat) do |e|
          e.cancel!("You can't leave in the middle of a fight!") unless quit_allowed?(e[:character])
        end
        ev.subscribe(:before_get, owner: :combat) do |e|
          c = e[:container]
          e.cancel!("That loot isn't yours yet.") if c && !loot_allowed?(e[:actor], c)
        end
        %i[before_equip before_unequip].each do |name|
          ev.subscribe(name, owner: :combat) { |e| equipment_change(e) }
        end
        @engine.scheduler.every(config("protocol_interval", 0.25).to_f.clamp(0.1, 5), owner: :combat, name: "combat protocols") { flush_protocols }
        # the feed's own task: condensed lines, effects that ended, abilities ready, summaries
        @engine.scheduler.every(0.25, owner: :combat, name: "combat feed") { feed_tick }
        reschedule_corpses
        resume_npcs
        wake(@timeline.next_at) if @timeline.next_at
      end

      # After a restart, NPCs pick up where they were (players do when they
      # log in): a defeat that ends recovers, timed states expire, bleeding
      # goes on. Only NPCs with combat data are looked at, once, at start.
      def resume_npcs
        world.each_entity do |e|
          next unless e.is_a?(Mobile) && e.combat_data?

          logged_in(e, nil)
        rescue StandardError => err
          Log.exception(err, "combat: resuming #{e.id}")
        end
      end

      # -- the timeline in the live game -------------------------------------------------

      # One engine scheduler task, due at the earliest combat event.
      def wake(at)
        return if @virtual || at.nil?
        return if @tick_task && !@tick_task.cancelled? && @tick_at && @tick_at <= at

        @tick_task&.cancel!
        @tick_at = at
        @tick_task = @engine.scheduler.after([at - @engine.scheduler.now, 0.0].max, owner: :combat, name: "combat") do
          @tick_task = nil
          @tick_at = nil
          run_timeline
        end
      end

      # In the game a wake-up runs for at most combat.batch_ms (whole
      # instants), then lets the loop serve input and other tasks before
      # the rest: many fights at once delay each other a little instead of
      # stalling the game.
      def run_timeline(upto = clock_now)
        @in_batch = true
        n = @timeline.run_due(upto, budget: @virtual ? nil : config("batch_ms", 15).to_f / 1000.0)
        @stats[:events] += n
        n
      ensure
        @in_batch = false
        nxt = @timeline.next_at
        wake(nxt) if nxt
      end

      def batch_done(t)
        was = @in_batch
        @in_batch = false
        resolve_batch(t)
      ensure
        @in_batch = was
      end

      # -- world events -----------------------------------------------------------------

      def entered(actor, room, from)
        return unless actor.respond_to?(:fighter)

        if (f = actor.fighter) && f.engagement
          f.cover = 0
          moved_while_preparing(actor) if from # (1.0.35)
          eng = f.engagement
          eng.distance.delete_if { |k, _| k.start_with?("#{actor.id}|") || k.end_with?("|#{actor.id}") }
          eng.actors.each { |o| seed_distance(eng, actor, o) if o.room.equal?(room) && eng.hostile?(actor, o) }
          f.grapple && release_grapple(actor, quiet: true)
          f.moving_until = clock_now + 1.0
          mark_protocol(actor)
          # Melee fighters left behind follow or look for a shot.
          eng.hostiles_of(actor).each { |o| ai_think_soon(o, 0.5) if ai_controlled?(o) && alive?(o) }
        end
        aggro(actor, room)
        _ = from
      end

      def check_move(e)
        a = e[:actor]
        return unless a.respond_to?(:fighter) && (f = a.fighter)

        e.cancel!("You are held fast!") if f.grapple && f.grapple[:role] == "held"
        e.cancel!("You can't move in your state.") if !e.cancelled? && helpless?(a)
        if !e.cancelled? && (x = preparing_in_rounds(a)) && movement_rule(x) == "hold" # (1.0.35)
          e.cancel!("Not while you prepare #{x.name} ('cancel action' gives it up).")
        end
      end

      # A corpse that decayed (or was destroyed some other way) is forgotten.
      def forget_corpse(item)
        c = item["corpse"]
        return unless c.is_a?(Hash) && @corpses[c["defeat"]].equal?(item)

        @corpses.delete(c["defeat"])
      end

      # An entity leaves the world (destroyed, logged out): out of combat,
      # nothing keeps a reference to it.
      def gone(entity)
        @vital_cache.delete(entity)
        @last_summary&.delete(entity) # (1.0.37: these two kept everyone who had ever fought)
        @remembered.delete(entity) if entity.is_a?(Character)
        @launch_slots&.delete(entity)
        @offers.delete_if { |(a, b), _| a.equal?(entity) || b.equal?(entity) } unless @offers.empty?
        forget_corpse(entity) if entity.is_a?(Item)
        unless entity.respond_to?(:fighter) && entity.fighter
          @tallies&.delete(entity)
          return
        end

        leave(entity, reason: :left) if entity.fighter.engagement
        # (what it had queued outside a fight, a flee typed after the fight
        # ended, goes too: it must never run once it has gone)
        cancel_all(entity, reason: :left)
        release_control(entity)
        if (c = @controls[entity])
          release_control(c)
        end
        @active.delete(entity)
        @projectiles.each_value { |p| p[:target] = nil if p[:target].equal?(entity) }
        @tallies&.delete(entity)
        entity.fighter = nil
      end

      def logged_in(char, session)
        rec = char.combat_data["def"]
        if rec && !rec["permanent"]
          rec["until"].to_f <= wall_now ? finish_defeat(char) : schedule_respawn(char, rec, @defs.death(rec["policy"]))
        end
        states(char).each do |sid, (until_t, _)|
          next unless until_t

          @timeline.after([until_t.to_f - wall_now, 0.0].max, order: 8, key: skey(char), label: "state") { clear_state(char, sid) if states(char).key?(sid) && states(char)[sid][0].to_f <= wall_now + 0.001 }
        end
        resume_injuries(char)
        send_combat(session, force: true) if session
      end

      # Changing equipment in combat: not while an attack is under way, and
      # it costs a moment (policy equip_lock) before the next action.
      def equipment_change(e)
        actor = e[:actor]
        f = actor.respond_to?(:fighter) ? actor.fighter : nil
        return unless f&.engagement

        if rounds?(f.engagement) && f.busy? # (1.0.35)
          case action_stage(f.current)
          when "recovering" then return e.cancel!("Not while you are recovering.")
          when "executing" then return e.cancel!("Not while you are attacking.") if f.current.phase == "executing"
          else unready_weapon(actor, e[:item])
          end
        elsif f.busy? && %w[executing recovering].include?(f.current.phase)
          return e.cancel!("Not while you are #{f.current.phase == 'executing' ? 'attacking' : 'recovering'}.")
        end
        f.equip_lock = clock_now + policy("equip_lock").to_f
      end

      # -- helpers --------------------------------------------------------------------

      def fighter(entity) = (entity.fighter ||= Fighter.new(entity))

      # An entity's effective statistic (0 for one it lacks): the entity's
      # own, never anyone else's.
      # {combat statistic => {weights}} for an entity whose statistics are
      # not a person's (an extension's answer, e.g. a vehicle's control
      # policy), or nil.
      def stat_map(entity)
        return nil if @extensions.empty?

        ext_value(:stat_map, entity)
      end

      def stat(entity, id)
        return 0.0 unless entity && rpg.enabled?
        return 0.0 unless rpg.defs.stat(id) || rpg.defs.find(id) # undefined: 0, without an exception

        (rpg.value(entity, id) || 0).to_f
      rescue ValidationError
        0.0
      end

      def stat_name(id) = rpg.defs.respond_to?(:stats) && rpg.defs.stats[id.to_s]&.name || id.to_s.tr("_", " ")

      # A prototype's "combat" field (cached by prototype data identity).
      def proto_combat(entity)
        return {} unless entity.respond_to?(:proto_id) && entity.proto_id

        p = world&.prototype(entity.proto_id) or return {}
        c = @proto_cache[entity.proto_id]
        return c[1] if c && c[0].equal?(p.data)

        h = p.data["combat"].is_a?(Hash) ? p.data["combat"] : {}
        @proto_cache[entity.proto_id] = [p.data, h]
        h
      end

      # Most combat events have no listener: then nothing is built.
      QUIET = EventBus::Event.new(:combat_quiet, {}.freeze).freeze

      def publish(name, data = {})
        bus = @engine.events
        bus.subscribed?(name) ? bus.publish(name, data) : QUIET
      end

      # Pack hooks for a formula stage (each may change the value).
      def formula(stage, value, ctx)
        hooks = @defs.hooks.dig(:formulas, stage)
        unless hooks.nil? || hooks.empty?
          value = hooks.reduce(value) do |v, h|
            out = guarded(FORMULA_LABELS[stage]) { h.call(v, ctx, api) }
            out.nil? ? v : out
          end
        end
        # last, what the surroundings make of it (under water, without weight)
        env = @engine.environs
        return value unless ENVIRONMENT_STAGES.include?(stage) && env.fights_differ?

        guarded(FORMULA_LABELS[stage]) { env.combat_formula(stage, value, ctx) } || value
      end

      def guarded(what)
        Security::Guard.section(what) { yield }
      rescue StandardError, ScriptError, ScriptTimeout => e
        Log.warn("#{what}: #{e.class}: #{e.message}")
        nil
      end

      # Reproducible randomness: a fight's seed and how many draws it has
      # made (never a global counter), so a replay with the same seed and
      # the same decisions gives the same results.
      def rng_for(a)
        eng = a.engagement || engagement_of(a.actor)
        return Random.new(stable_hash(skey(a.actor)) ^ (a.declared * 1000).to_i) unless eng

        eng.rolls += 1
        Random.new((eng.seed * 1_000_003) ^ eng.rolls)
      end

      def stable_hash(s) = Zlib.crc32(s.to_s)

      # A combatant's place in deterministic ordering.
      def skey(entity) = entity.fighter&.skey || entity.id

      def rng_engagement(eng) = Random.new(eng.seed + eng.rolls)

      def dirty(entity) = entity.world&.mark_dirty(entity, soft: true)

      # Actions declared so far (sandboxes number a battle's log from here,
      # so a replay's log is identical to the original's).
      def act_count = @act_seq

      def summary
        { "enabled" => enabled?, "version" => @defs.version, "problems" => @defs.problems.size,
          "engagements" => @engagements.size, "fighters" => @active.size, "projectiles" => @projectiles.size,
          "timeline" => @timeline.size, "stats" => @stats.dup }
      end
    end
  end
end
