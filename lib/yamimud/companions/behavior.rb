# frozen_string_literal: true

module YamiMUD
  module Companions
    # What companions do (mixed into Companions::System): modes, obedience,
    # following their owner (through the same exits, by the same rules: no
    # passing a locked door), standing, attacking, defending, guarding,
    # scouting and patrolling. Combat is the combat system's: companions are
    # combatants in their own right, joined to fights by events, never by a
    # loop over companions.
    module Behavior
      COMBAT_BEHAVIOR = {
        "passive" => "defensive", "defensive" => "defensive", "aggressive" => "aggressive", "protective" => "protective",
        "support" => "defensive", "autonomous" => "balanced", "manual" => "balanced", "guard" => "protective",
        "scout" => "opportunistic", "patrol" => "balanced"
      }.freeze

      def mode(c) = cd(c)["m"] || "defensive"
      def personality(c) = @defs.personality(cd(c)["p"])

      # Modes a companion may take: its template's (all if it names none),
      # plus any its bond has unlocked.
      def modes_for(c)
        t = template_of(c)
        list = Array(t&.[]("modes"))
        (list.empty? ? MODES : list) | unlocked(c, "modes")
      end

      def combat_behavior_for(c)
        personality(c)&.[]("combat_behavior") && mode(c) == "autonomous" ? personality(c)["combat_behavior"] : COMBAT_BEHAVIOR.fetch(mode(c), "balanced")
      end

      # The chance a companion does as it is told: policy base, personality,
      # bond, neglect, the owner's command statistics.
      def obedience(c, owner = owner_of(c))
        o = policy("obey").to_f
        o += personality(c)&.[]("obey").to_f
        if (b = bond_def(c)) && b["obey"]
          o += b["obey"].to_f * (bond(c) / bond_max(c))
        end
        o += care_obey(c)
        if owner && rpg.enabled?
          (policy("control_stats") || {}).each { |stat, k| o += rpg.value(owner, stat).to_f * k.to_f if rpg.defs.stats.key?(stat) }
        end
        o.clamp(0.05, 1.0)
      end

      # Whether it obeys this time; refusals have a cooldown (no spamming
      # until it gives in).
      # gain: false, the order earns no bond (1.0.26: practice targets).
      def obeys!(owner, c, gain: true)
        raise ValidationError, "#{c.name} is in no state to obey." unless status(c) == "active"

        wait = cd(c)["cc"].to_f + policy("command_cooldown").to_f - wall_now
        raise ValidationError, "#{c.name} is still ignoring you (#{wait.ceil}s)." if wait.positive? && cd(c)["refused"]

        settle_care(c)
        if rng.rand < obedience(c, owner)
          cd(c)["refused"] = nil
          gain_bond(c, :command) if gain
          true
        else
          cd(c)["cc"] = wall_now.round(1)
          cd(c)["refused"] = true
          @stats[:refused] += 1
          raise ValidationError, "#{c.name} ignores you."
        end
      end

      def set_mode!(owner, c, m)
        m = m.to_s.downcase
        raise ValidationError, "Modes: #{modes_for(c).join(', ')}." unless modes_for(c).include?(m)

        obeys!(owner, c)
        cd(c)["m"] = m
        cd(c).delete("route") unless m == "patrol"
        cancel_timer(c, :patrol) unless m == "patrol"
        refresh(c)
        dirty(c)
        protocol_dirty(owner)
        m
      end

      def follow!(owner, c, on = true)
        obeys!(owner, c) if on
        cd(c)["f"] = on
        if on && !c.room.equal?(owner.room)
          raise ValidationError, "#{c.name} is too far away to follow you." unless telepathic?(c)
        end
        cd(c)["m"] = "defensive" if on && %w[guard patrol].include?(mode(c))
        cancel_timer(c, :patrol)
        dirty(c)
        protocol_dirty(owner)
      end

      def telepathic?(c) = category_of(c)&.[]("telepathic") == true

      def rename!(owner, c, name)
        name = name.to_s.strip
        raise ValidationError, "Rename it to what?" if name.empty?
        raise ValidationError, "Names are 2 to 30 letters, spaces, apostrophes or hyphens." unless name.match?(/\A[[:alpha:]][[:alpha:] '\-]{1,29}\z/)
        require_owner!(owner, c)

        cd(c)["nm"] = name
        c.name = name
        kws = (Array(c.keywords) | name.downcase.split(/[\s'-]+/)).first(12)
        c.keywords = kws
        dirty(c)
        YamiMUD.best_effort("companions: appearance") { @engine.appearance.touched(c) } if @engine.respond_to?(:appearance)
        protocol_dirty(owner)
        name
      end

      # -- following -------------------------------------------------------------------------------------

      # The owner went through an exit: following companions that were with
      # them go the same way, if they can (plan_move: doors, rules, terrain).
      def owner_moved(owner, from, ex)
        interrupt(owner, :move) unless @attempts.empty?
        return unless owner.is_a?(Character) && @by_owner.key?(owner.id)

        companions_of(owner, "active").each do |c|
          next unless cd(c)["f"] && c.room.equal?(from) && !c.is_a?(Vehicle)
          next if combat.enabled? && combat.engaged?(c)

          follow_through(owner, c, from, ex)
        end
      end

      # A mount or vehicle carried its riders through an exit: their
      # companions follow as they would on foot (a horse ridden down the
      # stairs no longer leaves the wolf at the top).
      def owners_carried(v, from, direction)
        return if @by_owner.empty? || !from.respond_to?(:get_exit)

        ex = from.get_exit(direction.to_s) or return
        vs = @engine.vehicles
        return unless vs.respond_to?(:occupants_of)

        vs.occupants_of(v).each { |o| owner_moved(o, from, ex) if o.is_a?(Character) && o.room.equal?(v.room) }
      end

      def follow_through(owner, c, from, ex)
        plan = world.plan_move(c, from, ex)
        dest = plan.respond_to?(:to) ? plan.to : world.room(ex.to)
        if (harm = @engine.environs.unsafe_for(c, dest))
          return tell(owner, "#{c.name} stays behind: #{harm} would harm it there.")
        end
        world.move_actor(c, dest, direction: ex.direction)
        settle_time_bond(c)
      rescue ValidationError => e
        tell(owner, "#{c.name} can't follow you: #{e.message.sub(/\AYou /, 'it ').downcase}")
      end

      # Puts a companion next to its owner (login, retrieval, recall).
      def place_with(c, owner)
        room = owner.room or return
        return if c.room.equal?(room)

        world.move_actor(c, room, silent: false, arrive_msg: "#{c.name} arrives at #{owner.name}'s side.")
      end

      # -- combat ------------------------------------------------------------------------------------------

      # Orders it to attack (an obedience check; manual mode needs this).
      def attack!(owner, c, target, ability: nil)
        raise ValidationError, "#{c.name} isn't here." unless c.room.equal?(owner.room)
        raise ValidationError, "Attack whom?" unless target
        raise ValidationError, "#{c.name} won't attack you." if target.equal?(owner)
        raise ValidationError, "Combat is not available." unless combat.enabled?

        training = combat.practice_withholds?(target, "bond")
        obeys!(owner, c, gain: !training)
        if (why = combat.restriction(owner, target, combatant: c))
          raise ValidationError, why
        end
        engage(c, target)
        if ability
          a = abilities(c).find { |x| x.id == ability || x.name.to_s.downcase.start_with?(ability.to_s.downcase) } or raise ValidationError, "#{c.name} doesn't know that."
          raise ValidationError, "#{a.name} is not something it can do on command." unless a["action"]

          combat.act(c, a["action"], target: target, by: owner)
        end
        gain_bond(c, :battle) unless training
        true
      end

      def engage(c, target)
        combat.engage(c, target)
        f = combat.fighter(c)
        f.auto = true
        combat.kick_auto(c)
        true
      end

      # Someone turned hostile in a room: companions there take their
      # owner's side as their mode says.
      def hostility(attacker, target)
        interrupt(attacker, :combat)
        interrupt(target, :combat)
        return if @assisting

        @assisting = true
        [target, attacker].each do |side|
          owner = companion?(side) ? owner_of(side) : side
          next unless owner.is_a?(Character) && @by_owner.key?(owner.id)

          other = side.equal?(target) ? attacker : target
          next if companion?(other) && owner_id(other) == owner.id

          companions_of(owner, "active").each do |c|
            next if c.equal?(side) || !c.room.equal?(other.room)
            next if combat.engaged?(c) && combat.fighter(c).target

            assist(c, owner, other, defending: side.equal?(target))
          end
        end
      ensure
        @assisting = false
      end

      def assist(c, owner, foe, defending:)
        m = mode(c)
        return if %w[passive manual scout].include?(m)
        return if m == "support" && !defending
        return if m == "defensive" && !defending
        return if m == "guard" && !defending && !c.room.equal?(owner.room)
        return if personality(c)&.[]("assist") == false
        return if combat.restriction(owner, foe, combatant: c)

        YamiMUD.best_effort("companions: assist") { engage(c, foe) }
      end

      # Experience for defeating someone: the companion that did it, or the
      # owner's companions fighting beside them (once per defeat).
      def defeated_someone(victim, by, defeat_id)
        return if victim.nil? || companion?(victim) || by.nil?

        @seen_defeats ||= {}
        return if @seen_defeats.key?(defeat_id)

        @seen_defeats[defeat_id] = true
        @seen_defeats.shift while @seen_defeats.size > 2000
        xp = policy("kill_xp").to_f
        if companion?(by)
          add_xp!(by, xp)
          gain_bond(by, :victory)
          return
        end
        return unless by.is_a?(Character) && @by_owner.key?(by.id)

        companions_of(by, "active").each do |c|
          next unless c.room.equal?(victim.room) || (combat.engaged?(c) rescue false)

          add_xp!(c, xp / 2.0)
          gain_bond(c, :victory, 0.5)
        end
      end

      # -- scouting and patrols ----------------------------------------------------------------------------

      # Sent through an exit: it reports what it sees and comes back.
      def scout!(owner, c, direction)
        raise ValidationError, "#{c.name} isn't here." unless c.room.equal?(owner.room)

        room = c.room
        ex = room.get_exit(direction) || room.exits.values.find { |x| x.direction.start_with?(direction.to_s) } or raise ValidationError, "There is no exit that way."
        obeys!(owner, c)
        plan = world.plan_move(c, room, ex)
        dest = plan.respond_to?(:to) ? plan.to : world.room(ex.to)
        cd(c)["scout"] = room.id
        world.move_actor(c, dest, direction: ex.direction)
        report_room(owner, c, dest)
        timer(c, :scout, policy("scout_seconds")) { return_from_scout(c) }
        true
      end

      def report_room(owner, c, room)
        others = room.contents.select { |x| x.is_a?(Actor) && !x.equal?(c) }.map(&:name)
        items = room.contents.count { |x| x.is_a?(Item) }
        text = "#{c.name} reaches #{room.name}. "
        text << (others.empty? ? "It finds nobody there" : "It finds #{others.first(6).join(', ')}#{others.size > 6 ? ' and others' : ''}")
        text << (items.positive? ? " and #{items} thing#{'s' unless items == 1} lying about." : ".")
        tell(owner, text)
      end

      def return_from_scout(c)
        back = world.room(cd(c).delete("scout")) or return
        owner = owner_of(c)
        dest = owner&.room && cd(c)["f"] ? owner.room : back
        world.move_actor(c, dest, arrive_msg: "#{c.name} returns.") unless c.room.equal?(dest) || status(c) != "active"
        tell(owner, "#{c.name} is back.") if owner
        dirty(c)
      end

      # Patrol: the rooms around where it was told (up to six, through open
      # ways), visited in turn.
      def patrol!(owner, c)
        raise ValidationError, "#{c.name} isn't here." unless c.room.equal?(owner.room)

        set_mode!(owner, c, "patrol")
        room = c.room
        route = [room.id] + room.exits.values.reject { |x| x.closed? || x.secret? }.filter_map(&:to).uniq.first(5)
        cd(c)["route"] = route
        cd(c)["f"] = false
        schedule_patrol(c)
        route.size
      end

      def schedule_patrol(c)
        return unless mode(c) == "patrol" && Array(cd(c)["route"]).size > 1

        timer(c, :patrol, policy("patrol_seconds")) { patrol_step(c) }
      end

      def patrol_step(c)
        return unless companion?(c) && mode(c) == "patrol" && status(c) == "active"

        route = Array(cd(c)["route"])
        i = route.index(c.room&.id) || -1
        dest = world.room(route[(i + 1) % route.size])
        if dest && !(combat.enabled? && combat.engaged?(c))
          ex = c.room&.exits&.values&.find { |x| x.to == dest.id }
          begin
            world.plan_move(c, c.room, ex) if ex
            world.move_actor(c, dest, direction: ex&.direction)
          rescue ValidationError
            nil
          end
        end
        schedule_patrol(c)
      end

      # Guarding: it stays where it is and defends the place.
      def guard!(owner, c)
        set_mode!(owner, c, "guard")
        cd(c)["f"] = false
        cd(c)["post"] = c.room.id
        dirty(c)
      end
    end
  end
end
