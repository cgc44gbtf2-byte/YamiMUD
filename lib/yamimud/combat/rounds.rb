# frozen_string_literal: true

module YamiMUD
  module Combat
    # Round-based combat (1.0.35; mixed into Combat::System): a combat mode
    # with `rounds: true`. Everyone in an engagement acts on the same beat,
    # every round_seconds, at the same instant; rounds go on by themselves.
    #
    # It is not a second timing system. An action keeps its stages
    # (Actions: preparation, execution, recovery), its place as the one
    # thing a fighter is doing, its queue, costs, cooldown and
    # cancellation; in rounds the stages last whole rounds and begin on a
    # beat instead of lasting seconds. Beats come from the engagement's
    # start, so nothing runs for a round in which nobody does anything.
    #
    #   round n             round n+1            round n+2
    #   |-- preparation ----|-- execution -------|-- recovery ------|
    #   ^ told, telegraphed  ^ checked again,     ^ nothing new yet
    #                          paid for, strikes
    #
    # An attack strikes at the beat its (last) execution round begins, so a
    # one-round slash lands at once and holds its round. What is typed
    # during a round happens at the next beat (or within GRACE of this one).
    module Rounds
      GRACE = 0.25 # seconds after a beat that still count as on it
      EPS = 1e-6

      # What a rounds mode may leave out. Each can also be set for a server
      # (config combat.<key>), which comes first.
      ROUND_DEFAULTS = {
        "round_seconds" => 2.0, "queue_limit" => 1, "queue_full" => "replace", "reactions" => true, "reactions_per_round" => 1,
        "reaction_stages" => %w[ready executing preparing], "reaction_bonus" => 0.15, "reaction_costs" => { "stamina" => 3 },
        "basic_attacks" => false, "interruptions" => true, "show_round_headers" => true, "max_prep" => 4, "technique_recovery" => 0,
        # Damage keeps its worth per second: see round_tempo.
        "tempo" => { "enabled" => true, "gain" => 0.3, "min" => 0.5, "max" => 4.0 },
        # Statistics, bounded: at `at` or more, `less` rounds fewer (a
        # preparation never under one, a recovery never under none); twice
        # the reactions at most.
        "round_stats" => { "prep" => { "at" => 45, "less" => 1 }, "recovery" => { "stat" => "speed", "at" => 45, "less" => 1 },
                           "reactions" => { "stat" => "reflexes", "at" => 60, "more" => 1 } },
        "resist" => { "physical" => "durability", "energy" => "energy_control", "max" => 0.4 },
        "npc_counter" => 0.25, "npc_flee" => 0.25, "npc_tactics" => 0.2,
        # How much longer the policy's defence limit looks back (defense
        # limit per_seconds): a round's blow stands for about two.
        "defense_span" => 3.0
      }.freeze

      # -- the mode ---------------------------------------------------------------------------

      # The rounds mode an engagement is in, or nil.
      def rounds_def(eng)
        d = mode_def(eng)
        d && d["rounds"] ? d : nil
      end

      def rounds?(eng) = !rounds_def(eng).nil?

      # An option of a rounds mode: the server's (config), the mode's, else the default.
      def round_opt(d, key)
        v = config(key)
        v = d[key] if v.nil?
        base = ROUND_DEFAULTS[key]
        return base if v.nil?

        base.is_a?(Hash) && v.is_a?(Hash) ? base.merge(v.transform_keys(&:to_s)) : v
      end

      def round_seconds(d) = round_opt(d, "round_seconds").to_f.clamp(0.5, 30.0)

      # The rounds mode an action is timed by: its fight's; an attack made
      # before there is one takes as long as it would in it.
      def rounds_for(a)
        eng = a.engagement || engagement_of(a.actor)
        return rounds_def(eng) if eng
        return nil unless a.kind == "attack" && a.actor.room

        d = @defs.mode(mode_for(a.actor))
        d && d["rounds"] ? d : nil
      end

      # -- beats ----------------------------------------------------------------------------------

      def beat_at(eng, d, k) = eng.started + (k * round_seconds(d))
      def beat_index(eng, d, now = clock_now) = [((now - eng.started) / round_seconds(d) + EPS).floor, 0].max

      # The beat something decided now begins on: this one, if it has only
      # just been, else the next.
      def open_beat(eng, d, now = clock_now)
        k = beat_index(eng, d, now)
        now - beat_at(eng, d, k) <= [GRACE, round_seconds(d) / 4].min ? k : k + 1
      end

      # The beat an automatic action may begin on: not the one in which the
      # last thing its fighter began was lost.
      def automatic_beat(f, d)
        k = open_beat(f.engagement, d)
        f.stalled && f.stalled[0] == f.engagement.id ? [k, f.stalled[1]].max : k
      end

      def stall!(actor)
        f = actor.fighter
        d = f && rounds_def(f.engagement) or return
        f.stalled = [f.engagement.id, beat_index(f.engagement, d) + 1]
      end

      # The round a fight is in, from 1; nil in other modes.
      def round_number(eng) = (d = rounds_def(eng)) ? beat_index(eng, d) + 1 : nil

      # -- how long an action takes ---------------------------------------------------------------

      # [preparation, execution, recovery] in rounds: the action's own
      # (preparation_rounds, execution_rounds, recovery_rounds), else its
      # weapon profile's (rounds: [1, 1, 0]), else worked out from the
      # seconds it takes in the other modes.
      def base_rounds(a, d)
        x = a.defn
        w = Array((a.profile || {})["rounds"] || weapon_rounds(a, d))
        prep = x["preparation_rounds"] || [w[0].to_i, prep_rounds_from(x["prep"] || (w.empty? ? (a.profile || {})["prep"] : nil))].max
        exec = x["execution_rounds"] || w[1] || 1
        rec = x["recovery_rounds"] || [w[2].to_i, x["recovery"].to_f >= 1.5 ? 1 : 0, spent_by?(x) ? round_opt(d, "technique_recovery").to_i : 0].max
        [prep.to_i.clamp(0, round_opt(d, "max_prep").to_i), [exec.to_i, 1].max, [rec.to_i, 0].max]
      end

      # What asks for a recovery in a mode that has technique_recovery: a
      # technique, or a creature's own special attack.
      def spent_by?(x) = !x["reaction"] && (technique_action?(x.id) || (x["kind"] == "attack" && ability_action?(x)))

      # The mode's own word for a weapon: weapons: { sniper_rifle: { fire: [1, 1, 0] } }.
      def weapon_rounds(a, d)
        p = a.profile || {}
        Hash(Hash(d["weapons"])[p["class"].to_s])[p["profile"].to_s]
      end

      def prep_rounds_from(seconds)
        s = seconds.to_f
        s < 0.75 ? 0 : (s / 1.25).round.clamp(1, 3)
      end

      # What steadies an action: energy (it costs energy, or is a spell),
      # technical, else physical. An action may say (discipline).
      def discipline(a)
        x = a.defn
        return x["discipline"].to_s if x["discipline"]
        return "energy" if (x["costs"] || {}).key?("energy") || (x["presentation"] || {})["kind"].to_s == "spell"

        (x["presentation"] || {})["kind"].to_s == "tech" ? "technical" : "physical"
      end

      PREP_STATS = { "energy" => "energy_control", "technical" => "intelligence", "physical" => "strength" }.freeze

      # (1.0.39) A weapon whose damage grows with statistics of its own (a
      # rifle: Perception) is steadied by the first of them, not by Strength.
      def prep_stat(a)
        kind = discipline(a)
        own = kind == "physical" ? (a.profile || {})["stats"] : nil
        (own.is_a?(Hash) && own.keys.first) || PREP_STATS[kind] || "strength"
      end

      def with_stats(a, d, prep, rec)
        sp = round_opt(d, "round_stats")
        p = sp["prep"] || {}
        st = a.defn["preparation_stat"] || prep_stat(a)
        prep = [prep - p["less"].to_i, 1].max if prep > 1 && p["at"] && st != "none" && stat(a.actor, st) >= p["at"].to_f
        r = sp["recovery"] || {}
        least = spent_by?(a.defn) ? [round_opt(d, "technique_recovery").to_i, rec].min : 0
        rec = [rec - r["less"].to_i, least].max if rec.positive? && r["at"] && stat(a.actor, r["stat"] || "speed") >= r["at"].to_f
        [prep, rec]
      end

      # The timing of an action in rounds. `classic`: its seconds in the
      # other modes (statistics, encumbrance and the game's own timing
      # rules in them), from which its damage keeps its worth.
      def round_timing(a, classic, d)
        secs = round_seconds(d)
        bp, exec, br = base_rounds(a, d)
        prep, rec = with_stats(a, d, bp, br)
        far = a.data[:approach].to_f
        prep += (far / secs).round.clamp(0, 2) # (a step is taken in one's stride; a long approach is a round)
        { prep: prep * secs, exec: classic[:exec], recovery: rec * secs, factor: classic[:factor],
          rounds: [prep, exec, rec], secs: secs, tempo: round_tempo(a, d, (bp + exec + br) * secs, classic) }
      end

      # A blow that takes its whole round lands for what it dealt in that
      # time before: a jab every 0.8 seconds becomes one telling blow every
      # two, so fast weapons, heavy ones and Speed keep their places. An
      # action with a cooldown is used as often as before but keeps its
      # fighter from ordinary attacks for longer (or less long); it is
      # made worth that difference, no more: `gain` is what a technique is
      # worth beyond ordinary attacks, per second of its cooldown.
      # (An action says its own, round_gain: a creature whose bite is
      # nothing beside its fire.)
      # Statistics that shorten its stages are a gain on top. round_worth
      # (an action's) and weapon_worth (the mode's, by class) tune it.
      def round_tempo(a, d, seconds, classic)
        t = round_opt(d, "tempo")
        return 1.0 unless t["enabled"] && a.kind == "attack" && !a.data[:reaction]

        was = [classic[:prep] + classic[:exec] + classic[:recovery] + policy("timing")["min_gap"].to_f, 0.2].max
        worth = (a.defn["round_gain"] || t["gain"]).to_f * a.defn["cooldown"].to_f
        seconds = 0.0 if basics_def(d) && !basic_action?(a.defn) # (1.0.36: basic attacks go on meanwhile, so it costs none)
        own = a.defn["round_worth"] || (a.defn["auto"] || basic_action?(a.defn) ? Hash(d["weapon_worth"])[(a.profile || {})["class"].to_s] : nil) || 1.0
        ((worth + seconds) / (worth + was)).clamp(t["min"].to_f, t["max"].to_f) * own.to_f
      end

      def tempo_of(a) = (a&.data&.dig(:timing, :tempo) || 1.0).to_f

      # Sets when an action's stages begin and end, on the beat.
      def set_round_times!(a, t)
        d = rounds_for(a)
        prep, exec, rec = t[:rounds]
        eng = a.engagement
        at = if eng
               k = open_beat(eng, d)
               ->(n) { beat_at(eng, d, k + n) }
             else
               now = clock_now
               ->(n) { now + (n * t[:secs]) }
             end
        a.data[:begins] = at.(0)
        a.prep_end = a.exec_start = at.(prep)
        a.exec_end = at.(prep + exec - 1)
        a.data[:done_at] = at.(prep + exec)
        a.recover_end = at.(prep + exec + rec)
      end

      # Among actions of the same instant: the game's priority, then Reflexes.
      def initiative!(a) = a.priority = (a.defn["priority"].to_i * 10_000) + stat(a.actor, "reflexes").to_i.clamp(0, 9_999)

      # What happens during a preparation: it is told as it begins (and as
      # each further round of it does), its price is paid then if the
      # action says so, and a state may hold for as long as it lasts.
      def schedule_preparation(a)
        prep = a.data[:timing][:rounds][0]
        return unless prep.positive?

        prep.times do |n|
          at = a.data[:begins] + (n * a.data[:timing][:secs])
          a.events << @timeline.at(at, order: Actions::PHASE_ORDER["prep"], priority: a.priority, key: skey(a.actor), label: "prepare #{a.id}") do
            next if a.cancelled || a.committed

            n.zero? ? preparation_begins(a) : tell_preparing(a, n + 1)
            mark_protocol(a.actor)
          end
        end
      end

      def preparation_begins(a)
        pay_early!(a) if a.defn["pay"].to_s == "preparation"
        stage_state(a, "preparation")
        telegraph(a) if a.kind == "attack"
        tell_preparing(a, 1)
        threaten(a) if a.kind == "attack"
        publish(:combat_action_preparing, act: a, actor: a.actor)
      rescue ValidationError, RPG::InsufficientResource => e
        cancel(a, reason: :invalid, message: e.message)
      end

      # The price paid as the preparation begins: gone if it is broken off.
      def pay_early!(a)
        return if a.data[:paid] || a.reservations.empty?

        rpg.atomic(reason: :combat, op_id: "pre#{@op_prefix}#{a.id}".tr("_", "")) do |x|
          a.reservations.each { |r, tok, _, e| x.on(e).commit_reservation(r, tok) }
        end
        a.data[:paid] = true
        a.data[:spent] = a.reservations.map { |r, _, n, e| [r, n, e] }
        a.reservations = []
        publish(:combat_resource_consumed, act: a, actor: a.actor, costs: a.data[:spent].map { |r, n, e| [e.id, r, n] })
      end

      # stages: { preparation: { state: :braced, requires: {...} }, recovery: { state: :winded } }
      def stage_state(a, stage)
        spec = (a.defn["stages"] || {})[stage] or return
        return if spec["requires"] && !Gear::Conditions.check(@engine, a.actor, spec["requires"]).first

        prep, exec, rec = a.data[:timing][:rounds]
        n = stage == "recovery" ? rec : prep
        n = exec if n.zero? && stage == "recovery"
        set_state(a.actor, spec["state"], source: "act:#{a.id}", duration: n * a.data[:timing][:secs]) if spec["state"] && @defs.state(spec["state"])
      end

      def end_stage_state(a)
        spec = (a.defn["stages"] || {})["preparation"] or return
        clear_state_from(a.actor, "act:#{a.id}") if spec["state"]
      end

      # -- checks at the moment of execution --------------------------------------------------------

      # The weapon an action was begun with must still be in hand (or, on a
      # machine, aboard and working).
      def weapon_kept!(a)
        id = (a.profile || {})["item"] or return
        item = @engine.world.find(id)
        held = item && gear.carrier_of(item).equal?(a.actor) &&
               ((a.profile || {})["thrown"] || a.weapon || !equips?(a.actor) || gear.worn_items(a.actor).key?(item))
        raise ValidationError, "You no longer have #{item ? item.name : 'your weapon'} ready: #{a.name} is lost." unless held
      end

      # A target that is out of reach when a prepared attack comes: the
      # attack is cancelled, or (on_lost: miss) made at nothing: paid for,
      # cooling down, and no damage.
      def lost_target?(a) = a.defn["on_lost"].to_s == "miss" && a.kind == "attack" && a.data[:timing][:rounds]&.first.to_i.positive?

      def strike_nothing(a, why)
        commit!(a)
        cool_down!(a)
        a.data[:lost] = true
        tell(a.actor, "{yellow}#{why} #{a.name} strikes nothing.{x}")
        recover(a)
      end

      # Cooldowns run from the execution (cooldown_from: completion, or
      # preparation, for an action that says so), and end on a beat.
      def cool_down!(a, stage = "execution")
        return if a.data[:cooled] || !a.data[:timing]&.key?(:rounds)
        return unless (a.defn["cooldown_from"] || "execution").to_s == stage

        a.data[:cooled] = true
        set_cooldown(a.actor, a.defn, a.channel)
      end

      # A cooldown in whole rounds, a hair short of the beat it ends on.
      def round_cooldown(actor, seconds)
        d = rounds_def(actor.fighter&.engagement) or return seconds
        r = round_seconds(d)
        ((seconds / r) - EPS).ceil * r - 0.1
      end

      # -- movement and equipment -----------------------------------------------------------------------

      # movement: free, hold (you can't walk off while preparing it) or
      # cancel (walking, or being moved, loses it). Unless said: cancel for
      # what takes a round or more to prepare; machines move as they fire.
      def movement_rule(a)
        own = a.defn["movement"]
        return own.to_s if own
        return "free" unless a.data[:timing]&.dig(:rounds)&.first.to_i.positive? && equips?(a.actor)

        "cancel"
      end

      def preparing_in_rounds(actor)
        a = actor.fighter&.current
        a if a && a.phase == "preparing" && a.data[:timing]&.key?(:rounds)
      end

      def moved_while_preparing(actor)
        a = preparing_in_rounds(actor) or return
        return unless movement_rule(a) == "cancel"

        cancel(a, reason: :interrupted, message: "You move, and lose your #{a.name}.")
      end

      # Taking off or changing what a prepared attack is to be made with.
      def unready_weapon(actor, item)
        a = preparing_in_rounds(actor) or return
        id = (a.profile || {})["item"]
        return unless id && (item.nil? || item.id == id)

        cancel(a, reason: :interrupted, message: "#{a.name} is lost with the weapon for it.")
      end

      # -- interruption -------------------------------------------------------------------------------

      # How likely a fighter is to hold on to what it prepares against a
      # staggering blow or an interrupting technique (never against a stun,
      # a seizure or a lost weapon): the action's own resistance, and
      # Durability or Energy Control, bounded.
      def interruption_resistance(a, d)
        rs = round_opt(d, "resist")
        s = stat(a.actor, rs[discipline(a) == "energy" ? "energy" : "physical"])
        (a.defn["interrupt_resist"].to_f + (rs["max"].to_f * s / (s + (4 * ref)))).clamp(0.0, 0.95)
      end

      # Whether this source can break this action off (interrupted_by: only
      # these: stagger, stun, grapple, silence, technique).
      def breaks?(a, source)
        only = a.defn["interrupted_by"]
        only.nil? || source.nil? || Array(only).map(&:to_s).include?(source.to_s)
      end

      def holds_on?(actor, a, source)
        d = rounds_def(actor.fighter&.engagement) or return false
        return true unless round_opt(d, "interruptions") && breaks?(a, source)
        return false unless %w[stagger technique].include?(source.to_s)

        eng = actor.fighter.engagement
        return false unless round_roll(eng, "hold") < interruption_resistance(a, d)

        tell(actor, { "standard" => "{@good}You keep hold of your #{a.name}.{x}", "compact" => "{@good}#{a.name} holds{x}", important: true })
        true
      end

      # A number for a choice made in a fight, the same when it is replayed
      # (its seed and how many such choices came before; no ids in it).
      def round_roll(eng, what) = Random.new(eng.seed ^ stable_hash("#{what}#{eng.rolls += 1}")).rand

      # -- the queue ------------------------------------------------------------------------------------

      # How long until a choice made now has its turn, while something else is
      # under way (nil: it is for now). What passes by then (a stumble) is no
      # reason to refuse it: it is checked again when it comes.
      def wait_in_rounds(a)
        f = a.actor.fighter or return
        return unless a.channel.nil? && !a.data&.[](:basic) && (d = rounds_def(f.engagement)) && !(a.defn["reaction"] && round_opt(d, "reactions"))

        till = f.current ? f.current.recover_end.to_f : beat_at(f.engagement, d, open_beat(f.engagement, d))
        [till - clock_now, 0].max
      end

      # A choice accepted because its cooldown would be over by its turn, whose
      # turn came sooner (what was under way was broken off). Outside rounds, one
      # queued before the same action began its cooldown (1.1.2: several of one
      # action queued in advance skipped it).
      def ready_in_time!(a)
        f = a.actor.fighter
        d = rounds_def(f&.engagement)
        left = cooldown_left(a.actor, a.defn, a.channel)
        if d.nil?
          raise ValidationError, "#{a.name} isn't ready yet (#{left.round(1)}s)." if left > 1e-6

          return
        end
        wait = [beat_at(f.engagement, d, open_beat(f.engagement, d)) - clock_now, 0].max
        raise ValidationError, "#{a.name} isn't ready yet (#{left.round(1)}s)." if left > wait + 0.05
      end

      # Chosen between beats, with nothing under way: it is heard, and comes
      # with the next round.
      def tell_chosen(a)
        return unless a.data[:by].nil? && a.engagement && a.data[:begins].to_f > clock_now + EPS && Combatant.player?(a.controller)

        tell(a.actor, { "standard" => "{@dim}Next: #{a.name}.{x}", "compact" => "{@dim}next: #{a.name}{x}" })
      end

      # What to do next, while something else is under way: one action by
      # default (queue_limit). A new order takes the last one's place
      # (queue_full: replace) or is refused (refuse).
      def queue_round_action(a, f, d)
        by = a.data[:by]
        if f.queue.any? { |q| same_order?(q, a) } || (f.current && a.defn["cooldown"].to_f.positive? && f.current.defn.equal?(a.defn))
          raise ValidationError, "#{a.name} is already #{f.queue.any? { |q| same_order?(q, a) } ? 'next' : 'under way'}."
        end
        limit = [round_opt(d, "queue_limit").to_i, 1].max
        if f.queue.size >= limit
          raise ValidationError, "#{f.queue.last.name} is already next ('cancel queue' forgets it)." if by || round_opt(d, "queue_full").to_s != "replace"

          was = f.queue.pop
          was.cancelled = true
          was.phase = "cancelled"
          publish(:combat_action_cancelled, act: was, actor: a.actor, reason: :replaced)
        end
        a.phase = "queued"
        f.queue << a
        mark_protocol(a.actor)
        if by.nil? && Combatant.player?(a.controller)
          tell(a.actor, { "standard" => "{@dim}Next: #{a.name}#{was ? " (instead of #{was.name})" : ''}.{x}", "compact" => "{@dim}next: #{a.name}{x}" })
        end
        a
      end

      def same_order?(x, y) = x.defn.equal?(y.defn) && x.targets == y.targets && x.dir == y.dir

      # 'cancel action': breaks off what is being prepared (what was paid
      # stays paid); what is already happening can't be taken back.
      def withdraw_action(actor)
        a = actor.fighter&.current or raise ValidationError, "You aren't preparing anything."
        raise ValidationError, "It is too late to stop your #{a.name}." unless a.phase == "preparing" && !a.committed

        cancel(a, reason: :withdrawn)
        a
      end

      def clear_queue(actor)
        f = actor.fighter
        list = f ? f.queue.dup : []
        f&.queue&.clear
        list.each do |q|
          q.cancelled = true
          q.phase = "cancelled"
          publish(:combat_action_cancelled, act: q, actor: actor, reason: :withdrawn)
        end
        mark_protocol(actor)
        list
      end

      # -- reactions ------------------------------------------------------------------------------------

      # An action with `reaction: true` answers what is happening instead of
      # taking a place in the rounds: at once, beside what one is preparing
      # or has just done, a bounded number of times a round, for its price.
      def react!(a, f, d)
        eng = a.engagement = f.engagement
        stage = action_stage(f.current) || "ready"
        unless Array(round_opt(d, "reaction_stages")).map(&:to_s).include?(stage)
          raise ValidationError, "You can't react while #{stage}."
        end
        k = beat_index(eng, d)
        raise ValidationError, "You have already reacted this round." if reactions_left(f, d).zero?

        a.data[:reaction] = true
        classic = classic_timing(a)
        a.data[:timing] = { prep: 0.0, exec: classic[:exec], recovery: 0.0, factor: classic[:factor], rounds: [0, 0, 0], secs: round_seconds(d), tempo: 1.0 }
        a.data[:direct] = true
        a.data[:until] = beat_at(eng, d, k + 1) + GRACE # (to the end of the next beat's blows)
        a.rng = rng_for(a)
        a.recover_end = a.exec_start = a.prep_end = a.exec_end = clock_now
        commit!(a)
        f.reactions = f.reactions && f.reactions[0] == [eng.id, k] ? [[eng.id, k], f.reactions[1] + 1] : [[eng.id, k], 1]
        a.phase = "executing"
        cool_down!(a, (a.defn["cooldown_from"] || "execution").to_s)
        @stats[:reactions] += 1
        publish(:combat_action_started, act: a, actor: a.actor)
        a.events << @timeline.at(clock_now, order: Actions::PHASE_ORDER["contact"], priority: a.priority, key: skey(a.actor), label: "react #{a.id}") do
          a.kind == "attack" ? execute(a) : perform(a)
        end
        a
      end

      def reactions_allowed(actor, d)
        r = round_opt(d, "round_stats")["reactions"] || {}
        n = round_opt(d, "reactions_per_round").to_i
        n += r["more"].to_i if r["at"] && stat(actor, r["stat"] || "reflexes") >= r["at"].to_f
        n
      end

      def reactions_left(f, d)
        return 0 unless f.engagement && round_opt(d, "reactions")

        used = f.reactions && f.reactions[0] == [f.engagement.id, beat_index(f.engagement, d)] ? f.reactions[1] : 0
        [reactions_allowed(f.actor, d) - used, 0].max
      end

      # The reactions someone could make now (names for players).
      def available_reactions(actor)
        f = actor.fighter
        d = f && rounds_def(f.engagement) or return []
        return [] if reactions_left(f, d).zero? || !Array(round_opt(d, "reaction_stages")).map(&:to_s).include?(action_stage(f.current) || "ready")

        @defs.all(:action).values.select do |x|
          x["reaction"] && restricting_state(actor, x).nil? && cooldown_left(actor, x).zero? && reaction_possible?(actor, f, x)
        end
      end

      def reaction_possible?(actor, f, x)
        case x["defense"].to_s
        when "block" then !shields(actor).empty?
        when "parry" then !parry_weapon(actor).nil?
        else x["category"] == "counter" ? f.counter_until.to_f >= clock_now && @engine.rpg.technique_check(actor, x.id).nil? : true
        end
      end

      # -- stages, for whoever asks -----------------------------------------------------------------------

      # waiting (for the next beat), preparing, executing (its round isn't
      # over) or recovering; nil for nothing. Other modes: the phase.
      def action_stage(a)
        return nil unless a
        return a.phase unless a.data[:timing]&.key?(:rounds)

        now = clock_now
        if a.phase == "preparing" then now + EPS < a.data[:begins].to_f ? "waiting" : (a.data[:timing][:rounds][0].zero? ? "waiting" : "preparing")
        elsif now + EPS < a.data[:done_at].to_f then "executing"
        else a.data[:reaction] ? "executing" : "recovering"
        end
      end

      # {stage:, left:, of:} in rounds (this one counted), or nil.
      def stage_rounds(a)
        t = a&.data&.[](:timing)
        return nil unless t&.key?(:rounds)

        stage = action_stage(a)
        till, of = case stage
                   when "waiting", "preparing" then [a.exec_start, t[:rounds][0]]
                   when "executing" then [a.data[:done_at], t[:rounds][1]]
                   else [a.recover_end, t[:rounds][2]]
                   end
        { stage: stage, left: [((till.to_f - clock_now) / t[:secs] - EPS).ceil, 0].max, of: of }
      end

      # -- telling ----------------------------------------------------------------------------------------

      # A line for a stage: the action's own (messages: preparation,
      # execution, interruption), as each reader is concerned.
      def stage_line(a, key, att_you: false, def_you: false)
        own = a.defn["messages"].is_a?(Hash) ? Array(a.defn["messages"][key]).first : nil
        own = own["text"] if own.is_a?(Hash)
        return nil unless own

        narration&.line(own, narration_facts(a, nil, a.target, att_you: att_you, def_you: def_you, mode: "standard"))
      end

      # An action told by its stages, each under its name (PREPARATION,
      # EXECUTION, RECOVERY): one that takes more than its own round.
      def staged?(a)
        t = a&.data&.dig(:timing, :rounds) or return false
        !a.data[:reaction] && (t[0].positive? || t[2].positive?)
      end

      def stage_title(key) = "{@ability}#{term(key).upcase}{x}"

      def tell_preparing(a, n)
        of = a.data[:timing][:rounds][0]
        bar = "{@dim}Preparing: #{a.name} (#{n}/#{of + 1}){x}"
        first = n == 1 ? (stage_line(a, "preparation", att_you: true) || prepared_words(a)) : nil
        a.data[:told_preparation] = true if first
        return tell_still_preparing(a, n, of) unless Combatant.player?(a.controller)

        left = of - n + 1
        wait = of == 1 ? nil : "{@dim}#{a.name} comes #{left == 1 ? 'next round' : "in #{left} rounds"}.{x}"
        tell(a.actor, { "standard" => [stage_title("preparation"), first, wait].compact.join("\n"), "compact" => bar, important: true, block: a.id, flush: true,
                        proxy: { "standard" => "{@dim}#{a.actor.pn}: preparing #{a.name} (#{n}/#{of + 1}){x}" } })
        tell_still_preparing(a, n, of)
      end

      # What is over but for its recovery isn't taken back when the fight ends
      # or its maker leaves: it was used, and counts as used.
      def finish_early(a, reason)
        a.cancel_events
        end_stage_state(a)
        a.phase = "completed"
        f = fighter(a.actor)
        f.current = nil if f.current.equal?(a)
        set_cooldown(a.actor, a.defn) unless a.data[:cooled]
        note_result(a, "completed")
        pass_on_cooldown(a)
        @stats[:completed] += 1
        publish(:combat_action_completed, act: a, actor: a.actor)
        mark_protocol(a.actor)
        next_action(a.actor) unless %i[defeated ended left moved fled disengaged].include?(reason)
      end

      # The recovery begins: what it looks like, and when one may act again.
      def schedule_recovery(a)
        n = a.data[:timing][:rounds][2]
        return unless n.positive? && Combatant.player?(a.controller) && a.data[:done_at].to_f > clock_now

        a.events << @timeline.at(a.data[:done_at], order: Actions::PHASE_ORDER["prep"], priority: a.priority, key: skey(a.actor), label: "recovery #{a.id}") do
          tell_recovering(a, n) if !a.cancelled && a.phase == "recovering" && a.actor.fighter&.current.equal?(a) && opponents(a.actor).any?
        end
      end

      def tell_recovering(a, n)
        said = stage_line(a, "recovery", att_you: true) || recovery_words(a)
        rounds = "#{n} round#{'s' unless n == 1}"
        tell(a.actor, { "standard" => [stage_title("recovery"), said, "{@dim}#{a.name} is recovering. Next action available in #{rounds}.{x}"].compact.join("\n"),
                        "compact" => "{@dim}Recovering: #{a.name} (#{rounds}){x}", block: a.id, flush: true,
                        proxy: { "standard" => "{@dim}#{a.actor.pn}: recovering (#{rounds}){x}" } })
      end

      # What getting over an action looks like, from what it was done with.
      def recovery_words(a)
        p = a.profile || {}
        if a.kind == "attack" && a.defn["uses"].to_s != "none" && p["item"] && (item = @engine.world.find(p["item"]))
          name = ANSI.strip(item.name.to_s).sub(/\A(an?|the) /i, "")
          return ranged_weapon_profile?(p) ? "You steady yourself and bring your #{name} back under control." : "You recover your footing and bring your #{name} back to guard."
        end
        case discipline(a)
        when "energy" then "You catch your breath as the power ebbs."
        when "technical" then "You steady yourself while your gear cycles."
        else "You catch your breath and recover your stance."
        end
      end

      # Whoever a longer preparation is aimed at is told it goes on.
      def tell_still_preparing(a, n, of)
        return if n == 1 || a.kind != "attack"

        line = { "standard" => "{!telegraph} {@telegraph}#{a.actor.pn} is still preparing #{a.name}!{x} {@dim}(#{n}/#{of + 1}){x}",
                 "compact" => "{!telegraph} {@telegraph}#{a.actor.pn}: #{a.name} (#{n}/#{of + 1}){x}", important: true }
        a.targets.each { |t| tell(t, line) if visible_in?(t, a.actor, 0) }
      end

      # The build-up of a technique, told as it begins rather than as it lands.
      def prepared_words(a)
        own = a.defn["messages"].is_a?(Hash) ? a.defn["messages"] : nil
        t = ability_action?(a.defn) ? narration&.activation(narration_facts(a, nil, a.target, att_you: true, def_you: false, mode: "standard"), own: own) : nil
        t ||= weapon_ready_words(a, "You", "your", "") if basic_action?(a.defn)
        t || "You ready #{ability_action?(a.defn) ? a.name : article(a.name.to_s.downcase)}#{a.target && a.kind == 'attack' ? ", aiming for #{a.target.pn}" : ''}."
      end

      # An ordinary attack with a weapon that takes a round to bring to bear.
      def weapon_ready_words(a, who, own, s)
        return "#{who} close#{s} in on #{a.target.pn}." if a.data[:approach_to] && a.target

        item = (id = (a.profile || {})["item"]) && @engine.world.find(id)
        name = item ? ANSI.strip(item.name.to_s).sub(/\A(an?|the) /i, "") : "weapon"
        at = a.target ? ", aiming at #{a.target.pn}" : ""
        ranged_weapon_profile?(a.profile || {}) ? "#{who} bring#{s} #{own} #{name} to bear#{at}." : "#{who} draw#{s} back #{own} #{name}#{at.sub('aiming at', 'facing')}."
      end

      # "COMBAT — The Old Highway" and who fights whom, once a fight.
      def fight_header(cb, eng, st)
        return if st[:fight] == eng.id || cb.room.nil?

        st[:fight] = eng.id
        foes = eng.hostiles_of(cb).map(&:pn)
        return if foes.empty?

        more = foes.size - 3
        list = more.positive? ? "#{foes.first(3).join(', ')} and #{more} more" : (foes.size > 1 ? "#{foes[0..-2].join(', ')} and #{foes[-1]}" : foes[0])
        "{@title}COMBAT{x} — #{cb.room.name}\n#{cb.pn} vs. #{list}\n"
      end

      # "──────── ROUND 2 ────────": before the first line of a round this
      # reader is told anything in, so an empty round says nothing.
      def round_header(listener, r)
        cb = combatant_of(listener)
        eng = cb.fighter&.engagement
        d = eng && rounds_def(eng) or return nil
        return nil if r.rounds == "off" || !round_opt(d, "show_round_headers")

        n = beat_index(eng, d) + 1
        st = layout_of(listener)
        return nil if st[:round] == [eng.id, n]

        st[:round] = [eng.id, n]
        return "Round #{n}." if r.sr
        return "{@dim}#{r.unicode ? '—' : '-'} R#{n} #{r.unicode ? '—' : '-'}{x}" if r.compact?

        rule = r.unicode ? "─" : "-"
        title = " ROUND #{n} "
        width = r.width.to_i.positive? ? [r.width.to_i, 34].min : 34
        side = rule * [(width - title.length) / 2, 2].max
        st[:blank] = true
        "#{r.space == 'tight' ? '' : "\n"}#{fight_header(cb, eng, st)}{@dim}#{side}#{title}#{side}{x}"
      end

      # -- what clients and 'combat' are told -----------------------------------------------------------------

      def round_payload(out, cb)
        f = cb.fighter
        eng = f&.engagement
        d = eng && rounds_def(eng) or return
        out["round"] = beat_index(eng, d) + 1
        out["round_seconds"] = round_seconds(d)
        (b = basic_attacks_of(cb)) && out["basic_attacks"] = b[:rate].round(1)
        if (a = f.current) && (st = stage_rounds(a)) && out["action"]
          out["action"].merge!("stage" => st[:stage], "rounds_left" => st[:left], "rounds" => a.data[:timing][:rounds])
        end
        re = available_reactions(cb)
        out["reactions"] = re.map(&:name)
        out["last_action"] = f.last_result if f.last_result
      end

      def note_result(a, result)
        f = a.actor.fighter or return
        return if a.data[:by] == :auto && a.defn["auto"]

        f.last_result = { "name" => a.name, "result" => result }
      end

      # The lines 'combat' adds in a rounds fight.
      def round_status(cb)
        f = cb.fighter
        eng = f&.engagement
        d = eng && rounds_def(eng) or return []
        lines = ["Round: #{beat_index(eng, d) + 1} (#{tech_num(round_seconds(d))} seconds each)"]
        if (a = f.current) && (st = stage_rounds(a))
          what = case st[:stage]
                 when "waiting" then "begins next round"
                 when "preparing" then "preparing, #{st[:left]} round#{'s' unless st[:left] == 1} to go"
                 when "recovering" then "recovering, #{st[:left]} round#{'s' unless st[:left] == 1} left"
                 else "under way"
                 end
          lines << "Action: #{a.name}#{a.target && !a.target.equal?(cb) ? " at #{a.target.pn}" : ''} (#{what})"
        else
          lines << "Action: none"
        end
        if (b = basic_attacks_of(cb)) # (1.0.36)
          lines << "Basic attacks: #{format('%.1f', b[:rate])} a round (#{stat_name(b[:stat])} and your weapon)"
        end
        lines << "Next: #{f.queue.empty? ? 'nothing chosen' : f.queue.map(&:name).join(', ')}"
        re = available_reactions(cb)
        lines << "Reactions: #{re.empty? ? 'none now' : "#{re.map { |x| x.name.downcase }.join(', ')} (#{reactions_left(f, d)} left this round)"}"
        lines
      end
    end
  end
end
