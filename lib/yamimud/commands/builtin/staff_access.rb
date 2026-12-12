# frozen_string_literal: true

module YamiMUD
  module Commands
    module Builtin
      # Who may act on what with a builder's command (0.27.0). The same
      # rules as the Studio's routes, so a command and the route that does
      # the same thing agree:
      #
      #   a player character, or anything a player carries or owns (their
      #   companions, vehicles, bound items, corpse; YamiMUD::Ownership):
      #                                  admins
      #   an NPC, an object, a vehicle: whoever may build the area it is in
      #                                  (area builders, zone owners, admins)
      #   a scope (room:, area:, zone:): whoever may build it; anything
      #                                  wider (global, regions): admins
      #   a shop: as Studio (area or zone records it is in; global: admins)
      #
      # Commands with capability "build" call these before they act; the
      # capability only says who may type the command at all.
      module StaffAccess
        module_function

        def admin?(ctx) = ctx.can?("admin")

        # The room an entity is in, through whatever holds it.
        def room_of(e)
          seen = 0
          while e && !e.is_a?(Room) && seen < 32
            e = e.respond_to?(:location) ? e.location : nil
            seen += 1
          end
          e.is_a?(Room) ? e : nil
        end

        # The player whose thing this is: a character, or anything a
        # character carries (at any depth).
        def player_of(e)
          seen = 0
          while e && seen < 32
            return e if e.is_a?(Character)

            e = e.respond_to?(:location) ? e.location : nil
            seen += 1
          end
          nil
        end

        def can_build_area?(ctx, area)
          return true if admin?(ctx)

          !area.nil? && ctx.world.can_build?(ctx.account, area)
        end

        # Raises unless the actor may act on the entity: a player's thing
        # (it, or what holds it) is admins'; anything else, its area's.
        def entity!(ctx, e, what = "that")
          return if admin?(ctx)

          if (c = Ownership.claim(ctx.engine, e))
            ctx.fail!("Only admins may do that to #{name_of(e, what)}: it is #{c}#{c == 'a player' ? '' : ', or in one'}.")
          end
          area = room_of(e)&.area
          ctx.fail!("You don't build the area #{what} is in.") unless can_build_area?(ctx, area)
        end

        # Destroying takes what is inside too: nothing of a player's may be
        # in it, at any depth.
        def destroy!(ctx, e, what = "that")
          entity!(ctx, e, what)
          return if admin?(ctx)

          c = Ownership.stake(ctx.engine, e) and ctx.fail!("Only admins may destroy #{name_of(e, what)}: it holds #{c}.")
        end

        # (the same rules; kept as its own name for vehicles' callers)
        def vehicle!(ctx, v) = entity!(ctx, v, v.name)

        def name_of(e, what) = e.respond_to?(:name) && e.name ? e.name : what

        def scope!(ctx, scope)
          return if admin?(ctx)

          kind, key = scope.to_s.split(":", 2)
          ok = case kind
               when "room" then (r = ctx.world.room(key)) && can_build_area?(ctx, r.area)
               when "area" then (a = ctx.world.areas[key]) && can_build_area?(ctx, a)
               when "zone" then (z = ctx.world.geography[key]) && ctx.world.can_build_zone?(ctx.account, z)
               else false
               end
          ctx.fail!("You don't build #{scope} (admins set conditions on anything wider).") unless ok
        end

        def shop!(ctx, shop)
          return if admin?(ctx)
          ctx.fail!("Global shops are admins'.") if shop.where == "global"

          if shop.where.start_with?("zone:")
            z = ctx.world.geography[shop.where.delete_prefix("zone:")]
            ctx.fail!("You don't build that shop's zone.") unless z && ctx.world.can_build_zone?(ctx.account, z)
          else
            a = ctx.world.areas[shop.where]
            ctx.fail!("You don't build that shop's area.") unless can_build_area?(ctx, a)
          end
        end
      end
    end
  end
end
