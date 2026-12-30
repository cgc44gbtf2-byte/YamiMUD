# frozen_string_literal: true

module YamiMUD
  module Combat
    # Basic attacks beside the action (1.0.36; mixed into Combat::System):
    # a rounds mode with `basic_attacks`. Everyone who fights strikes with
    # what they hold every round by themselves, whatever technique they
    # prepare, use or recover from; the one action a round is for the
    # techniques, defences and moves they choose.
    #
    # How many a round is the weapon's own pace (its interval, execution
    # and recovery, as in the other modes) quickened by a statistic, Speed
    # unless the mode says another, and by whatever else quickens it (a
    # specialist's proficiency). It needn't be whole: 1.5 is one, then two.
    # Fewer, weightier blows than in the other modes, for the same damage
    # per second: `density` of the blows, each worth 1 / density
    # (`densities` by weapon class: many light blows lose more to armour).
    # Keeping them off by oneself costs `defense_cost` of what a defence
    # costs (nothing unless said: with blows every round stamina would never
    # come back; a defence one chooses has its reaction's price).
    module BasicAttacks
      BASIC_DEFAULTS = { "stat" => "speed", "stats" => {}, "densities" => {}, "density" => 0.55, "stat_gain" => 0.004, "density_max" => 1.0, "max" => 5.0, "defense_cost" => 0.0 }.freeze

      # The mode's basic_attacks with the defaults, or nil without them.
      def basics_def(d)
        v = d && round_opt(d, "basic_attacks")
        return nil if v.nil? || v == false

        v == true ? BASIC_DEFAULTS : BASIC_DEFAULTS.merge(v.transform_keys(&:to_s))
      end

      def basics?(eng) = !basics_def(rounds_def(eng)).nil?

      # The statistic behind the number of someone's basic attacks.
      def basic_stat(spec, profile) = (Hash(spec["stats"])[(profile || {})["class"].to_s] || spec["stat"]).to_s

      # [blows a round, what each is worth] for an attack.
      def basic_rate(a, d, spec, classic = classic_timing(a))
        swings = swings_in(round_seconds(d), classic)
        s = stat(a.actor, basic_stat(spec, a.profile))
        base = Hash(spec["densities"])[(a.profile || {})["class"].to_s] || spec["density"]
        density = (base.to_f + (spec["stat_gain"].to_f * s)).clamp(0.05, [spec["density_max"].to_f, 0.05].max)
        n = (swings * density).clamp(0.1, spec["max"].to_f)
        [n, swings / n]
      end

      def swings_in(seconds, classic) = seconds / [classic[:prep] + classic[:exec] + classic[:recovery] + policy("timing")["min_gap"].to_f, 0.2].max

      # The basic attack someone would make now, not yet made; nil for none.
      def basic_plan(actor)
        f = actor.fighter or return
        t = f.target or return
        id = basic_attack_id(actor, t) or return
        d = @defs.action(id) or return
        a = Act.new(id: "basic", seq: 0, defn: d, actor: actor, declared: clock_now, controller: controller_of(actor))
        a.data = {}
        a.targets = [t]
        a.engagement = f.engagement
        a.profile = attack_profile(actor, d, nil)
        a
      rescue ValidationError
        nil
      end

      def basic_attack_id(actor, t)
        id = ai_basic_action(actor, t, basic: true)
        id || (t.room.equal?(actor.room) ? policy("basic_action") : nil)
      end

      # What someone's basic attacks come to, for 'combat' and clients:
      # {rate:, stat:} or nil.
      def basic_attacks_of(actor)
        d = rounds_def(actor.fighter&.engagement)
        spec = basics_def(d) or return
        a = basic_plan(actor) or return
        { rate: basic_rate(a, d, spec)[0], stat: basic_stat(spec, a.profile) }
      end

      # -- a fighter's beat ---------------------------------------------------------------------

      # One event a beat for whoever fights: what they do by themselves (a
      # creature's decision, a player's automatic techniques), then their
      # basic attacks.
      def schedule_beat(actor, f, d, beat)
        eng = f.engagement
        f.next_auto = @timeline.at(beat_at(eng, d, beat), order: Actions::PHASE_ORDER["auto"], key: skey(actor), label: "beat #{actor.id}") do
          f.next_auto = nil
          take_beat(actor, beat) if f.engagement.equal?(eng)
        end
      end

      def take_beat(actor, beat)
        f = actor.fighter
        d = f && rounds_def(f.engagement) or return
        return unless f.auto && alive?(actor) && !passive?(actor)

        schedule_beat(actor, f, d, beat + 1)
        t = f.target
        return retarget(actor) unless t && alive?(t) && hostile?(actor, t)
        return if f.held?(clock_now)

        guarded("combat choice") { choose_for_round(actor, f, d) }
        strike_basics(actor, f, d) if f.engagement && alive?(actor)
      end

      def choose_for_round(actor, f, d)
        return if f.busy? || !f.queue.empty? || automatic_beat(f, d) > beat_index(f.engagement, d)
        return ai_choose(actor, f) if ai_controlled?(actor)

        @engine.autotech.try!(actor, f.target) if actor.is_a?(Character) && @engine.respond_to?(:autotech)
      end

      # A creature or companion: its behavior first (run, duck, close in),
      # then a special attack that is ready.
      def ai_choose(actor, f)
        ai_think(actor)
        return if f.busy? || !f.engagement || !(t = f.target) || !alive?(t)
        return if @engine.respond_to?(:autotech) && @engine.autotech.try_companion!(actor, t) == true

        id = ai_basic_action(actor, t, special: true) or return
        act(actor, id, target: t, by: :auto)
      rescue ValidationError, RPG::InsufficientResource
        nil
      end

      def strike_basics(actor, f, d)
        spec = basics_def(d) or return
        a = basic_plan(actor) or return
        return if restricting_state(actor, a.defn)

        rate, = basic_rate(a, d, spec)
        eng = f.engagement
        # (a fight begins with a blow, however slow the weapon)
        left = (f.basics && f.basics[0] == eng.id ? f.basics[1] : [1.0 - rate, 0.0].max) + rate
        n = (left + Rounds::EPS).floor
        f.basics = [eng.id, left - n]
        return ready_next_shot(a, left, rate) if n.zero?

        n.times { break unless f.engagement.equal?(eng) && basic_attack(actor, a.defn, f.target) }
      end

      # One more of them, beside whatever else is being done.
      def basic_attack(actor, defn, target)
        return false unless target && alive?(target)

        act(actor, defn, target: target, by: :auto, data: { basic: true })
      rescue ValidationError, RPG::InsufficientResource => e
        tell(actor, "{yellow}#{e.message}{x}") if Combatant.player?(controller_of(actor)) && !repeat_note?(actor, e.message)
        false
      end

      def strike_beside!(a, f, d)
        eng = a.engagement = f.engagement
        return close_in(a) if a.data[:approach_to]

        classic = classic_timing(a)
        worth = basic_rate(a, d, basics_def(d), classic)[1] * (Hash(d["weapon_worth"])[(a.profile || {})["class"].to_s] || 1.0).to_f
        a.data[:timing] = { prep: 0.0, exec: classic[:exec], recovery: 0.0, factor: classic[:factor], rounds: [0, 0, 0], secs: round_seconds(d), tempo: worth }
        a.data[:direct] = true
        a.rng = rng_for(a)
        a.recover_end = a.exec_start = a.prep_end = a.exec_end = clock_now
        commit!(a)
        a.phase = "executing"
        touch(eng)
        @stats[:started] += 1
        publish(:combat_action_started, act: a, actor: a.actor)
        a.events << @timeline.at(clock_now, order: Actions::PHASE_ORDER["contact"], priority: a.priority, key: skey(a.actor), label: "basic #{a.id}") do
          a.targets.any? { |t| alive?(t) || @batch_dying&.key?(t) } ? execute(a) : cancel(a, reason: :gone)
        end
        a
      end

      # Out of reach: this round is for closing the distance.
      def close_in(a)
        t, = a.data[:approach_to]
        approached(a)
        a.phase = "completed"
        tell(a.actor, { "standard" => "{@dim}You close in on #{t.pn}.{x}", "compact" => "{@dim}closing in{x}" }) if Combatant.player?(a.controller)
        mark_protocol(a.actor)
        false
      end

      # A slow gun: the round before its shot is spent bringing it to bear.
      def ready_next_shot(a, left, rate)
        return unless Combatant.player?(a.controller) && ranged_weapon_profile?(a.profile || {}) && left + rate + Rounds::EPS >= 1.0
        return if a.actor.fighter.busy? # (the hands are full with a technique)

        tell(a.actor, { "standard" => "{@dim}#{weapon_ready_words(a, 'You', 'your', '')}{x}", "compact" => false })
      end

      # 'attack' typed in a fight: whom one's basic attacks go to, and that
      # they go on; it takes no round.
      def order_basics(a, f)
        set_target(a.actor, a.targets.first, quiet: true) if a.targets.first && !a.targets.first.equal?(f.target)
        f.auto = true
        kick_auto(a.actor)
        a.phase = "completed"
        a
      end

      # Whether an order is only for the basic attacks.
      def basics_order?(a, f, d)
        a.channel.nil? && basics_def(d) && basic_action?(a.defn) && a.dir.nil? && a.weapon.nil? && a.data[:part].nil? &&
          a.targets.size == 1 && f.engagement&.hostile?(a.actor, a.targets.first)
      end
    end
  end
end
