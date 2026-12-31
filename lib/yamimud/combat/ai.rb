# frozen_string_literal: true

module YamiMUD
  module Combat
    # Combat decisions for NPCs and other AI controllers (mixed into
    # Combat::System). Only fighters in an engagement think about combat,
    # and only when something happens to them or their current action
    # ends: an idle world costs nothing. Behaviors (combat_behavior) are
    # data: aggression, caution, when to flee or surrender, whether to
    # protect allies, prefer range, take cover, pursue, alert others.
    #
    # NPCs know only what they perceive: an attacker they cannot see is
    # "somewhere to the east", not a name and a room.
    module AI
      def behavior(entity)
        # (a companion's own behavior, set by its mode and personality, comes first)
        own = entity.respond_to?(:flag?) && entity.flag?("companion") ? entity["combat_behavior"] : nil
        id = own || proto_combat(entity)["behavior"] || entity["combat_behavior"]
        @defs.behavior(id) || @defs.behavior("balanced")
      end

      def ai_controlled?(combatant) = !Combatant.player?(controller_of(combatant))

      # Someone attacked this combatant: it fights back (or runs), tells
      # its mind (memory, relationship, danger), and alerts allies.
      def ai_alerted(target, attacker)
        return unless ai_controlled?(target)

        f = fighter(target)
        f.auto = true
        if (brain = @engine.brain) && target.is_a?(Mobile) && (m = brain.mind(target))
          brain.interacted(m, controller_of(attacker), -5, "attacked") if Combatant.player?(controller_of(attacker))
          brain.danger!(target.room, level: 1.0, seconds: 30) if target.room
        end
        alert_allies(target, attacker) if behavior(target)&.[]("alert") != false
        ai_think_soon(target, 0.2)
      end

      def alert_allies(target, attacker)
        room = target.room or return
        room.contents.each do |c|
          next unless c.is_a?(Mobile) && !c.equal?(target) && !c.equal?(attacker) && alive?(c) && !engaged?(c)
          next unless helps?(c, target)

          begin
            engage(c, attacker, quiet: true)
            tell_room(room, "#{c.pn} comes to #{target.pn_s} aid!")
            ai_think_soon(c, 0.3)
          rescue ValidationError
            nil
          end
        end
      end

      def helps?(helper, victim)
        # (an extension may decide: a companion takes its owner's side, by its mode, not its kin's)
        unless @extensions.empty?
          v = ext_value(:helps?, helper, victim)
          return v unless v.nil?
        end
        pc = proto_combat(helper)
        return true if victim.respond_to?(:proto_id) && (Array(pc["assist"]).include?(victim.proto_id) || Array(pc["allies"]).include?(victim.proto_id))
        return true if victim.respond_to?(:proto_id) && helper.respond_to?(:proto_id) && helper.proto_id == victim.proto_id && pc["assist"] != []

        false
      end

      def ai_think_soon(actor, delay)
        f = fighter(actor)
        return if f.think_event && !f.think_event.cancelled && f.think_event.at <= clock_now + delay

        f.think_event&.cancel!
        f.think_event = @timeline.after(delay, order: 6, key: skey(actor), label: "think #{actor.id}") do
          f.think_event = nil
          ai_think(actor)
        end
      end

      def ai_ready(actor)
        ai_think_soon(actor, (behavior(actor)&.[]("think") || 1.0).to_f) if ai_controlled?(actor) && engaged?(actor) && !basics?(actor.fighter.engagement)
      end

      # One decision: flee, surrender, switch target, protect an ally, take
      # cover, reload, keep range or close in. Auto attacks do the rest.
      def ai_think(actor)
        return unless actor.world && alive?(actor) && engaged?(actor) && ai_controlled?(actor)

        b = behavior(actor) || {}
        f = fighter(actor)
        @stats[:ai_decisions] += 1
        hp = health_pct(actor)
        eng = engagement_of(actor)
        decay_threat(eng, (b["think"] || 1.0).to_f) if threat_enabled?
        unless b["berserk"]
          if b["surrender_at"] && hp <= b["surrender_at"].to_f && @defs.actions_in("surrender").any?
            return ai_do(actor, @defs.actions_in("surrender").first.id)
          end
          if hp <= (b["flee_at"] || 0).to_f && !f.busy? && now_and_then?(actor, f, "npc_flee")
            return ai_do(actor, flee_action)
          end
        end
        f.stance ||= b["defend"] if %w[dodge block parry].include?(b["defend"])
        # Target choice by the behavior.
        foes = opponents(actor)
        return if foes.empty?

        pick = ai_target(actor, foes, b)
        set_target(actor, pick, quiet: true) if pick && !pick.equal?(f.target)
        t = f.target or return
        return if f.busy?

        if b["reload"] != false && !ammo_supplied?(actor) && loaded(actor).any? { |_, n, _| n.zero? } && @defs.actions_in("reload").any?
          return ai_do(actor, @defs.actions_in("reload").first.id)
        end
        if b["cover"] && !f.incoming.empty? && f.cover.to_i.zero? && @defs.actions_in("take_cover").any? && now_and_then?(actor, f, "npc_tactics")
          f.incoming.clear
          return ai_do(actor, @defs.actions_in("take_cover").first.id)
        end
        unless t.room.equal?(actor.room)
          return if ranged_ready?(actor) # auto attacks shoot (ai_basic_action)

          return ai_pursue(actor, t, b)
        end
        if b["ranged"] && ranged_ready?(actor) && bands? && (band_between(actor, t) || 0) < (@defs.band_index(policy("ranged_band")) || 3) &&
           now_and_then?(actor, f, "npc_tactics")
          retreat = @defs.all(:action).values.find { |d| d["move"].to_i.positive? }
          return ai_do(actor, retreat.id, target: t) if retreat
        end
        kick_auto(actor)
      end

      # (1.0.35) In a rounds fight a creature decides every round; elsewhere
      # only when it happened to be idle, which was seldom. Running, ducking
      # and backing away are for some of those rounds, or it did little else.
      def now_and_then?(actor, f, key)
        rd = rounds_def(f.engagement) or return true
        round_roll(f.engagement, key) < round_opt(rd, key).to_f
      end

      def ai_target(actor, foes, b)
        case b["target"]
        when "nearest" then foes.min_by { |x| [distance_rooms(actor, x) || 99, x.id] }
        when "weakest" then foes.min_by { |x| [health_pct(x), x.id] }
        when "strongest" then foes.max_by { |x| [health_pct(x), x.id] }
        when "attacker" then fighter(actor).target || foes.first
        when "random" then foes.min_by { |x| [Random.new(stable_hash(skey(x)) ^ engagement_of(actor).rolls).rand, skey(x)] }
        else best_target(actor, foes)
        end
      end

      def ai_do(actor, action, **kw)
        act(actor, action, by: :ai, **kw)
      rescue ValidationError
        kick_auto(actor)
        nil
      end

      # An attacker out of sight or reach: follow it a few rooms (behavior
      # pursue), along the direction it was last known to be in.
      def ai_pursue(actor, t, b)
        max = b["pursue"].to_i
        return kick_auto(actor) if max.zero?

        hit = locate_any(actor, t, [max, 1].max)
        return kick_auto(actor) unless hit

        ex = actor.room.get_exit(hit[0])
        return unless ex && !ex.closed? && exit_usable?(actor, ex)

        dest = @engine.world.room(ex.to) or return
        move_combatant(actor, dest, direction: hit[0])
        @stats[:pursuits] += 1
        ai_think_soon(actor, 1.0)
      rescue ValidationError
        nil
      end

      def ai_counter(defender, attacker)
        return unless ai_controlled?(defender) && alive?(defender)

        c = @defs.actions_in("counter").first or return
        b = behavior(defender) || {}
        return unless (b["aggression"] || 0.5).to_f >= 0.4

        f = fighter(defender)
        if (rd = rounds_def(f.engagement)) && c["reaction"] # (1.0.35: a reaction, now and then)
          return if reactions_left(f, rd).zero? || round_roll(f.engagement, "counter") >= round_opt(rd, "npc_counter").to_f
        elsif f.busy?
          return
        end

        act(defender, c.id, target: attacker, by: :ai, data: { counter: true })
      rescue ValidationError
        nil
      end

      # Which action an automatic attack uses: the NPC's own list, a ranged
      # shot at a target elsewhere, else the basic attack.
      # (1.0.36) basic: never one of its special attacks; special: only those.
      def ai_basic_action(actor, t, basic: false, special: false)
        if !t.room.equal?(actor.room)
          return nil if special
          return @defs.actions_in("ranged_attack").first&.id if ranged_ready?(actor)
          return @defs.actions_in("throw").first&.id if throwable_ready?(actor)

          return nil
        end
        # Only a ranged weapon in hand: shoot, even at close quarters.
        # (1.0.14) With nothing to shoot, fists: an empty gun used to stop a
        # fighter attacking at all ("You have no pistol rounds." and nothing)
        if !special && !melee_ready?(actor) && ranged_ready?(actor) && Array(proto_combat(actor)["actions"]).empty? && (@extensions.empty? || Array(ext_value(:extra_actions, actor)).empty?)
          return @defs.actions_in("ranged_attack").first&.id if (why = ammo_missing(actor)).nil?

          f = actor.fighter
          if f && Combatant.player?(controller_of(actor)) && !f.instance_variable_get(:@fists_told).equal?(f.engagement)
            f.instance_variable_set(:@fists_told, f.engagement) # (once a fight)
            tell(actor, "{yellow}#{why} You fight with your fists.{x}")
          end
        end

        list = Array(proto_combat(actor)["actions"])
        list += Array(ext_value(:extra_actions, actor)) unless @extensions.empty?
        list = list.select { |id| (d = @defs.action(id)) && basic_action?(d) == basic } if basic || special
        unless list.empty?
          ready = list.select { |id| (d = @defs.action(id)) && cooldown_left(actor, d).zero? }
          unless ready.empty?
            pick = ready[(engagement_of(actor)&.rolls || 0) % ready.size]
            return pick.to_s == policy("basic_action").to_s && shoots_instead?(actor) ? @defs.actions_in("ranged_attack").first.id : pick
          end
        end
        nil
      end

      # (1.0.38) A creature whose list says "attack", with nothing but a gun
      # in its hands and something to fire: that is how it attacks. (It
      # struck with its fists.)
      def shoots_instead?(actor) = !melee_ready?(actor) && ranged_ready?(actor) && ammo_missing(actor).nil?

      # Why the ranged weapon in hand can't shoot now (no rounds, not
      # loaded), or nil when it can.
      def ammo_missing(actor)
        d = @defs.actions_in("ranged_attack").first or return nil
        prof = ranged_profile(actor, d)
        ammo_plan(Struct.new(:profile, :actor).new(prof, actor))
        nil
      rescue ValidationError => e
        e.message
      end

      def ranged_ready?(actor)
        ranged_profile(actor, @defs.actions_in("ranged_attack").first || {})
        true
      rescue ValidationError
        false
      end

      def melee_ready?(actor) = wielded_weapons(actor).any? { |w| !ranged_only?(gear.view(w)) }

      def throwable_ready?(actor) = wielded_weapons(actor).any? { |w| gear.view(w).weapon["profiles"].any? { |_, p| p["throwable"] } }

      def health_pct(entity)
        v = vital_value(entity) or return 100.0
        m = rpg.resource_max(entity, vital_id(entity)).to_f
        m.positive? ? 100.0 * v / m : 100.0
      end

      # Aggressive NPCs attack players who come into view.
      def aggro(actor, room)
        return unless Combatant.player?(actor) && room

        room.contents.each do |npc|
          next unless npc.is_a?(Mobile) && alive?(npc) && !engaged?(npc)

          pc = proto_combat(npc)
          next unless pc["aggressive"]
          next if restriction(npc, actor)

          @timeline.after(0.5 + (Random.new(stable_hash(npc.id)).rand * 1.0), order: 6, key: skey(npc), label: "aggro") do
            next unless npc.world && actor.world && npc.room.equal?(actor.room) && alive?(npc) && !engaged?(npc)

            begin
              engage(npc, actor)
              tell_room(npc.room, "#{npc.pn} attacks #{actor.pn}!", except: [actor])
              tell(actor, "{red}#{npc.pn} attacks you!{x}")
              kick_auto(npc)
            rescue ValidationError
              nil
            end
          end
        end
      end
    end
  end
end
