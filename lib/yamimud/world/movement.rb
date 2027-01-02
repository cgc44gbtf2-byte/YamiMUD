# frozen_string_literal: true

module YamiMUD
  class World
    # Movement rules for exits: visibility (hidden/secret), conditions,
    # dynamic destinations, capacity, terrain requirements, movement cost and
    # travel time, temporary and destructible exits.
    #
    # The engine has no statistics: `cost` is reported to content packs
    # through the :before_move event (which may cancel the move, e.g. when a
    # pack's own stamina runs out) and :after_move.
    module Movement
      MAX_TRAVEL_SECONDS = 60
      DARK = 20 # light level below which rooms are dark (Environment#light)

      Plan = Struct.new(:exit, :from, :to, :cost, :duration, :terrain, keyword_init: true)

      # Engine services the rules need (set by the engine; absent in tools).
      # environment: Environment (time, season, weather, light)
      # role_of: ->(character) { role string }
      # api: content ScriptAPI passed to condition hooks
      attr_accessor :environment, :role_of, :script_api

      def travelling = (@travelling ||= {}.compare_by_identity)
      def travelling?(actor) = travelling.key?(actor)

      # Can `actor` see this exit listed? (Builders see everything; views
      # handle that.)
      def exit_visible?(room, ex, actor)
        return false if ex.hidden?
        return discovered?(actor, room, ex) if ex.secret?

        true
      end

      def discovered?(actor, room, ex)
        return true unless ex.secret?

        actor.is_a?(Character) && actor.discovered?(room.id, ex.direction)
      end

      # Validates a move and returns a Plan, or raises ValidationError with a
      # message for the actor. Does not move anything.
      def plan_move(actor, room, ex)
        raise ValidationError, "You can't go that way." if ex.nil? || ex.expired?
        raise ValidationError, "You can't go that way." if ex.secret? && !discovered?(actor, room, ex) && !actor.is_a?(Mobile)
        raise ValidationError, "The #{ex.name} is closed." if ex.closed?

        if (reason = failed_condition(ex, actor, room))
          raise ValidationError, reason
        end
        dest = destination(room, ex, actor) or raise ValidationError, "That way leads nowhere."
        check_entry!(actor, dest)
        @passage&.check!(actor, room, ex, dest)
        terrain = terrain_of(dest)
        check_terrain!(actor, dest, terrain)
        cost, duration = move_figures(actor, room, ex, terrain)
        Plan.new(exit: ex, from: room, to: dest, cost: cost, duration: duration, terrain: terrain)
      end

      # What going through an exit onto a terrain takes: [movement cost,
      # seconds]. Also what route planning reckons with (Mapping::Routes).
      def move_figures(actor, room, ex, terrain)
        cost = ex.cost.to_f + terrain.movement_cost.to_f
        crossing = @crossing_hook&.call(room, ex) # (a ferry's own time: Mapping::Transport)
        duration = crossing || (ex.duration.to_f + terrain.travel_time.to_f)
        duration = @move_time_hook.call(actor, duration).to_f if @move_time_hook && crossing.nil? # Gear: encumbrance
        cost, duration = @passage.figures(actor, room, ex, room(ex.to), cost, duration) if @passage && crossing.nil? && !ex.dynamic?
        [cost.round(2), duration.clamp(0, MAX_TRAVEL_SECONDS)]
      end

      # ->(room, exit) { seconds, or nil for the usual }
      attr_accessor :crossing_hook
      # Environments (Environs::System): whether someone can get about in a
      # place, and what their way of moving makes of the cost and time.
      attr_accessor :passage

      # Destination of an exit for this traversal (dynamic exits choose one).
      def destination(room, ex, actor = nil)
        return room(ex.to) unless ex.dynamic?

        list = ex.targets
        mode = ex.mode.to_s
        target = if mode.start_with?("resolver:")
                   resolve_with_content(mode.split(":", 2).last, room, ex, actor) || ex.to
                 else
                   index = case mode
                           when "hourly" then environment ? environment.clock_for(room).total_hours : 0
                           when "daily" then environment ? environment.clock_for(room).total_days : 0
                           else rand(list.size + 1)
                           end
                   ([ex.to] + list)[index % (list.size + 1)]
                 end
        room(target)
      end

      def check_entry!(actor, dest)
        # (0.29.0: documented since 0.7.0, now done) nobody walks into a
        # no_entry room; staff goto and the engine's own moves still can
        raise ValidationError, "You may not go there." if dest.flag?("no_entry")

        cap = env(dest)["capacity"].to_i
        cap = 1 if dest.flag?("solitary")
        raise ValidationError, "There is no room for you there." if cap.positive? && dest.actors.count { |a| !a.equal?(actor) } >= cap
        raise ValidationError, "You may not go there." if actor.is_a?(Mobile) && restricted?(dest, "no_npc")
      end

      # Terrain `requires` (e.g. swim, flight): satisfied by a content
      # movement_rule of that name, or by an actor flag of that name.
      def check_terrain!(actor, dest, terrain)
        terrain.requires.each do |req|
          next if req == "none" || @passage&.satisfies?(actor, req, dest)

          defn = @content&.get(:movement_rule, req)
          ok = if defn&.hook?(:check)
                 guarded("movement_rule #{req}") { defn.hook(:check).call(actor, dest, terrain, @script_api) }
               else
                 actor.flag?(req)
               end
          raise ValidationError, defn&.[](:message) || "You cannot travel there (#{req} needed)." unless ok
        end
      end

      # Checks a list of requirements in the exit-condition syntax
      # (time:night, season:!winter, item:area:tool, flag:x, weather:clear,
      # light:>=30, role:builder, terrain:x, rule:x, state:x,
      # condition:<content id>) for an actor in a room. Returns the first
      # unmet requirement, or nil. Used by resources and mechanisms.
      def unmet_requirement(list, actor, room)
        Array(list).each do |cond|
          m = Exit.plain(cond)
          if m.nil? || (m[:kind] == "condition" && named_condition?(m[:value], room))
            why = combined_unmet(cond, actor, room) and return why
            next
          end
          met = condition_met?(m[:kind], m[:value], actor, room, nil)
          met = !met if m[:neg]
          return cond.to_s unless met
        end
        nil
      end

      def self.check_requirements!(list)
        list = [list] if list.is_a?(String)
        Array(list).each do |c|
          next if Exit.plain(c)

          begin
            Conditions.check!(c.to_s)
          rescue ValidationError => e
            raise ValidationError, "requirement '#{c}': #{e.message}"
          end
        end
        Array(list).map(&:to_s)
      end

      # First unmet condition's message, or nil.
      def failed_condition(ex, actor, room)
        ex.requires.each do |cond|
          m = Exit.plain(cond)
          if m.nil? || (m[:kind] == "condition" && named_condition?(m[:value], room))
            why = combined_unmet(cond, actor, room, ex, words: false)
            next if why.nil?

            return why == true ? "Something prevents you from going that way." : why
          end
          met = condition_met?(m[:kind], m[:value], actor, room, ex)
          met = !met if m[:neg]
          next if met

          defn = m[:kind] == "condition" ? @content&.get(:exit_condition, m[:value]) : nil
          return defn&.[](:message) || "Something prevents you from going that way."
        end
        nil
      end

      # engine.conditions (set by the engine; absent in tools).
      attr_accessor :conditions

      # A condition with a name (docs/CONDITIONS.md), unless a pack has an
      # exit_condition of that name.
      def named_condition?(id, room = nil)
        !@conditions.nil? && @content&.get(:exit_condition, id).nil? && !@conditions.find(id, near: room).nil?
      end

      # nil when a combined condition holds; what is missing, in words, when
      # not (true: it may not be told; words: false asks for that).
      def combined_unmet(cond, actor, room, ex = nil, words: true)
        return words ? "something is missing" : true unless @conditions

        r = @conditions.ask(cond, actor: actor, room: room, exit: ex)
        return nil if r.met

        told = @conditions.refusal(r)
        return told || true unless words

        r.quiet || r.need.to_s.empty? ? "something is missing" : r.need
      end

      def condition_met?(kind, value, actor, room, ex)
        case kind
        when "time" then environment ? environment.time_matches?(room, value) : false
        when "season" then environment ? environment.season(room) == value : false
        when "weather" then environment ? environment.weather(room) == value : false
        when "light"
          return false unless environment

          op, num = value.match(/\A(>=|<=|>|<|=)?(\d+)\z/)&.captures
          light = environment.light(room)
          num = num.to_i
          { ">=" => light >= num, "<=" => light <= num, ">" => light > num, "<" => light < num }.fetch(op, light >= num)
        when "item" then actor.respond_to?(:items) && actor.items.any? { |i| i.proto_id == value }
        when "flag" then actor.flag?(value)
        when "role"
          role = actor.is_a?(Character) && @role_of ? @role_of.call(actor) : nil
          role ? Permissions.rank(role) >= Permissions.rank(value) : false
        when "terrain" then env(room)["terrain"] == value
        when "rule" then rules(room)[value] ? true : false
        when "state" then environment ? environment.condition?(room, value) : false
        when "condition"
          defn = @content&.get(:exit_condition, value)
          return false unless defn&.hook?(:check)

          guarded("exit_condition #{value}") { defn.hook(:check).call(actor, ex, room, @script_api) } ? true : false
        else false
        end
      end

      # -- temporary exits ----------------------------------------------------

      # Creates an exit that disappears after `seconds`.
      def link_temporary(from, direction, to, seconds:, **opts)
        ex = link(from, direction, to, **opts)
        ex.expires_at = (Time.now.to_f + seconds.to_f).round(3)
        schedule_exit_expiry(from, ex)
        ex
      end

      def schedule_exit_expiry(room, ex)
        return unless ex.temporary? && @scheduler

        delay = [ex.expires_at.to_f - Time.now.to_f, 0].max
        @scheduler.after(delay, owner: ex, name: "exit expiry #{room.id} #{ex.direction}") { expire_exit(room, ex) }
      end

      def expire_exit(room, ex)
        return unless room.get_exit(ex.direction).equal?(ex)

        room.remove_exit(ex.direction)
        room.area&.room_changed(room)
        @hard_dirty = true
        @mutations += 1
        geo_changed!
        text = ex.parting || "The way #{ex.direction} fades away."
        room.broadcast(text) unless text.empty?
        @events.publish(:exit_expired, room: room, exit: ex)
      end

      # At boot: drop expired temporary exits, schedule the rest.
      def schedule_all_exit_expiries
        @areas.each_value do |a|
          a.rooms.each_value do |r|
            r.exits.values.each do |ex|
              next unless ex.temporary?

              ex.expired? ? (r.remove_exit(ex.direction) && a.room_changed(r)) : schedule_exit_expiry(r, ex)
            end
          end
        end
      end

      # -- destructible exits -------------------------------------------------

      # Damages a destructible exit (and its other side). Returns true if it
      # broke. Content packs decide what deals damage; the engine only
      # tracks it.
      def damage_exit(room, ex, amount)
        raise ValidationError, "That cannot be damaged." unless ex.destructible?
        return false if ex.destroyed?

        sides = [ex, reverse_exit(room, ex)].compact.select(&:destructible?)
        broke = false
        sides.each do |side|
          side.damage = [side.damage.to_i + amount.to_i, side.durability.to_i].min
          next unless side.damage >= side.durability.to_i

          side.set_flag("destroyed")
          broke = true
        end
        exit_changed(room, ex)
        @events.publish(:exit_destroyed, room: room, exit: ex) if broke
        broke
      end

      def repair_exit(room, ex)
        [ex, reverse_exit(room, ex)].compact.each do |side|
          side.damage = 0
          side.clear_flag("destroyed")
        end
        exit_changed(room, ex)
      end

      def exit_changed(room, ex)
        room.area&.room_changed(room)
        (other = room(ex.to)) && other.area&.room_changed(other)
        @hard_dirty = true
        @mutations += 1
        geo_changed!
      end

      private

      def resolve_with_content(id, room, ex, actor)
        defn = @content&.get(:exit_resolver, id)
        return nil unless defn&.hook?(:resolve)

        result = guarded("exit_resolver #{id}") { defn.hook(:resolve).call(actor, ex, room, @script_api) }
        result.is_a?(Room) ? result.id : result&.to_s
      end

      # Content hooks run guarded; an error counts as "no".
      def guarded(label)
        Security::Guard.section(label) { yield }
      rescue StandardError, ScriptError, ScriptTimeout => e
        Log.exception(e, label)
        nil
      end
    end
  end
end
