# frozen_string_literal: true

module YamiMUD
  module Parties
    # Moving together (mixed into Parties::System): following a member,
    # the group moving when the one they follow moves, a group retreat,
    # gathering, and boarding a mount or vehicle together.
    #
    # Nothing is done for anyone: each follower walks through the same
    # code a typed direction does (doors, locks, exit conditions, terrain,
    # capacity, hazards, :before_move vetoes, timed travel, a vehicle's own
    # rules), and fails on their own if they can't. Being in a party never
    # opens an exit, makes room aboard or skips a hazard.
    module Movement
      MAX_CHAIN = 50

      def follow(char, word)
        p = require_party!(char)
        m = p.member(char.id)
        if %w[off stop none no].include?(word.to_s.downcase.strip)
          was = m.follow
          m.follow = nil
          tell(char, was ? "You stop following." : "You aren't following anyone.")
          dirty!(p)
          return nil
        end
        raise ValidationError, "This game doesn't move parties together." unless policy("follow")

        target = word.to_s.strip.empty? || word.to_s.downcase.strip == "leader" ? p.leader : find_member(p, word)
        raise ValidationError, "No one called #{word} is in your party." unless target
        raise ValidationError, "You lead the way; others follow you." if target.id == char.id

        m.follow = target.id
        tell(char, "You follow #{target.name}.")
        if (tc = char_of(target))
          tell(tc, "#{char.name} follows you.")
        end
        publish(:party_follow_changed, party: p, character: char, following: target.id)
        dirty!(p)
        target
      end

      def followers_of(p, id) = p.members.values.select { |m| m.follow == id }

      # Someone walked through an exit: the members following them who
      # were with them try the same exit, each by every rule of their own.
      def moved(actor, from, exit, depth = 0)
        return unless policy("follow") && actor.is_a?(Character) && exit && depth < MAX_CHAIN
        return if @group_moving # (a retreat or boarding moves its group itself)

        p = party_of(actor) or return
        fs = followers_of(p, actor.id)
        return if fs.empty?

        went = []
        failed = []
        fs.each do |m|
          c = char_of(m) or next
          next unless c.room.equal?(from)
          next if world.travelling?(c)

          if combat_engaged?(c)
            tell(c, "You can't follow #{actor.name} while fighting (flee first).")
            failed << c
            next
          end
          tell(c, "You follow #{actor.name} #{exit.direction}.")
          if walk(c, exit.direction)
            went << c
          else
            failed << c
          end
        end
        return if went.empty? && failed.empty?

        @stats[:follow_moves] += went.size
        publish(:party_moved, party: p, leader: actor, from: from, direction: exit.direction, moved: went, failed: failed)
      end

      # One step as `char` would type it (nil: they stayed).
      def walk(char, dir)
        ctx = context_for(char, "go", dir) or return false
        before = char.room
        Targeting.as(char) { Commands::Builtin::Movement.move(ctx, dir) }
        !char.room.equal?(before) || world.travelling?(char)
      rescue CommandError, ValidationError => e
        tell(char, "You can't follow: #{e.message}")
        false
      end

      def context_for(char, verb, args)
        role = char.session&.account&.role || "player"
        cmd = @engine.commands.lookup(verb, role) or return nil
        Commands::Context.new(engine: @engine, session: char.session, actor: char, command: cmd, verb: verb, args: args.to_s)
      end

      # Runs a command as a member typed it (their own permissions, checks
      # and messages). False when there is no such command.
      def run_as(char, verb, args)
        ctx = context_for(char, verb, args) or return false
        @engine.dispatcher.execute(ctx)
        true
      end

      def combat_engaged?(c)
        cs = @engine.combat
        cs.enabled? && YamiMUD.best_effort("parties: engaged") { cs.engaged?(c) }
      end

      # Those with `actor` who follow them (or follow the leader, when the
      # leader calls it): the group a retreat or boarding moves.
      def group_here(p, actor)
        lead = p.member(actor.id)
        p.members.values.filter_map do |m|
          next if m.id == actor.id

          c = char_of(m) or next
          next unless c.room.equal?(actor.room)
          next unless m.follow == actor.id || (lead.leader? && m.follow == lead.id)

          c
        end
      end

      # Everyone following the caller (and the caller) runs through `dir`:
      # fleeing if they are fighting (combat's own flee, with its own
      # chances), walking if not.
      def retreat(actor, dir)
        p = require_party!(actor)
        require!(p, actor, "retreat")
        raise ValidationError, "This game has no group retreat." unless policy("retreat")

        d = Directions.normalize(dir.to_s)
        raise ValidationError, "Retreat which way?" unless actor.room&.get_exit(d)

        origin = actor.room
        group = [actor] + group_here(p, actor)
        each_hearing(p, actor) { |c| tell(c, "{yellow}[Party] #{actor.name} calls a retreat #{d}!{x}") }
        @group_moving = true
        out = begin
          group.map do |c|
            next [c, false] unless c.room.equal?(origin)

            ok = combat_engaged?(c) ? (run_as(c, "flee", d) && !c.room.equal?(origin)) : walk(c, d)
            [c, ok]
          end
        ensure
          @group_moving = false
        end
        publish(:party_retreated, party: p, by: actor, direction: d, moved: out.select(&:last).map(&:first),
                                  failed: out.reject(&:last).map(&:first))
        out
      end

      def gather(actor, label = nil) = mark_location(actor, label, kind: "gather")

      # Boarding together: everyone following the caller boards the same
      # mount or vehicle through the vehicle system (its capacity, seats,
      # locks and owner's permissions decide; no one is squeezed in).
      def board(actor, vehicle_word)
        p = require_party!(actor)
        vs = @engine.vehicles
        raise ValidationError, "There are no vehicles in this world." unless vs.enabled?

        group = [actor] + group_here(p, actor)
        out = group.map do |c|
          was = c.respond_to?(:aboard) ? c.aboard : nil
          run_as(c, "board", vehicle_word)
          [c, c.respond_to?(:aboard) && !c.aboard.nil? && !c.aboard.equal?(was)]
        end
        publish(:party_boarded, party: p, by: actor, boarded: out.select(&:last).map(&:first), failed: out.reject(&:last).map(&:first))
        out
      end
    end
  end
end
