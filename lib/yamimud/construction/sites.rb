# frozen_string_literal: true

module YamiMUD
  module Construction
    # Where something may be built, and for whom (mixed into
    # Construction::System). Docs: docs/CONSTRUCTION.md#land-and-property.
    #
    # Precedence is the property system's: the world first, then
    # territories from the outermost in, then the property. A territory's
    # construction policy can forbid building, and its permits can allow
    # it, but holding a territory gives no right to build in someone's
    # property, nor past what the zone and the blueprint allow.
    #
    #   on a property    the property's `remodel` permission (which asks the
    #                    territory too); what is built belongs to the
    #                    property and follows it when it is sold or let
    #   in a structure   that structure's `build` permission
    #   on open land     a construction zone that takes private building
    #                    (wilderness) or public works (public), and the
    #                    territory's construction policy
    module Sites
      VECTORS = {
        "north" => [0, 1, 0], "south" => [0, -1, 0], "east" => [1, 0, 0], "west" => [-1, 0, 0], "up" => [0, 0, 1],
        "down" => [0, 0, -1], "northeast" => [1, 1, 0], "northwest" => [-1, 1, 0], "southeast" => [1, -1, 0],
        "southwest" => [-1, -1, 0]
      }.freeze

      def props = @engine.properties
      def territories = @engine.territories
      def warfare = @engine.warfare
      def role_of(c) = territories.role_of(c)

      def staff?(c)
        c.is_a?(Character) && Permissions.rank(role_of(c).to_s) >= Permissions.rank(policy("staff_role").to_s)
      end

      # Whether a character acts for an owner (a faction's officers with
      # the warfare system; otherwise as the property system says).
      def acts_for?(c, ref)
        return false unless c.is_a?(Character) && ref

        kind, id = ref.to_s.split(":", 2)
        case kind
        when "property"
          p = props.estate(id)
          p ? props.allowed?(c, p, "remodel") : false
        when "faction"
          f = warfare.active? ? warfare.faction(id) : nil
          f ? (warfare.may?(c, f, "objectives") || warfare.may?(c, f, "headquarters")) : props.acts_for?(c, ref)
        else props.acts_for?(c, ref)
        end
      end

      def member_of?(c, ref)
        kind, id = ref.to_s.split(":", 2)
        return warfare.factions_of(c).include?(id) if kind == "faction" && warfare.active? && warfare.faction(id)
        return (p = props.estate(id)) ? props.share_of(c, p).positive? : false if kind == "property"

        props.member?(c, ref)
      end

      def owner_name(ref)
        kind, id = ref.to_s.split(":", 2)
        case kind
        when "property" then props.estate(id)&.name || id
        when "faction" then (warfare.active? && warfare.faction(id)&.[]("name")) || props.owner_name(ref)
        else props.owner_name(ref)
        end
      end

      # The owner a character names: themselves, "faction" (their own),
      # or a reference they act for.
      def resolve_owner!(c, word)
        w = word.to_s.strip.downcase
        return "c:#{c.id}" if w.empty? || %w[me self].include?(w) || w == "c:#{c.id}".downcase
        return word.to_s if staff?(c) && word.to_s.match?(/\Ac:[A-Za-z0-9_-]+\z/)

        ref = if w == "faction"
                fid = warfare.active? ? warfare.factions_of(c).first : nil
                raise ValidationError, "You belong to no faction." unless fid

                "faction:#{fid}"
              elsif w.match?(/\A(faction|org|biz|gov):[a-z0-9_:.-]{1,60}\z/) then w
              else raise ValidationError, "Build it for whom? (me, faction, or faction:<id>, org:<name>, biz:<id>, gov:<id>)"
              end
        raise ValidationError, "You don't act for #{owner_name(ref)}." unless staff?(c) || acts_for?(c, ref)

        ref
      end

      # The zone a room is in: the one naming the room, else one whose
      # flag the room carries, else one naming its area.
      def zone_for(room)
        zs = @defs.all(:zone).values.sort_by { |z| [z["order"].to_i, z.id] }
        zs.find { |z| Array(z["rooms"]).include?(room.id) } ||
          zs.find { |z| z["room_flag"] && room.flag?(z["room_flag"]) } ||
          zs.find { |z| Array(z["areas"]).include?(room.id.split(":").first) }
      end

      # Everything that must hold to plan `bp` at `room`. Returns the
      # site's context; raises why not. `project`: a project re-checked
      # (its own reservations don't count against it).
      def site_context!(c, bp, room, owner: nil, dir: nil, target: nil, public: false, project: nil)
        raise ValidationError, "There is nowhere to build here." unless room.is_a?(Room)

        world_prohibition!(room)

        kind = bp["kind"].to_s
        own = bp["ownership"] || {}
        on = Array(own["on"] || PLACES).map(&:to_s)
        prop = props.active? ? props.at(room) : nil
        host = structure_at(room)
        zone = zone_for(room)
        ref = resolve_owner!(c, owner)
        hook_requirement!(c, bp, room)
        site_terrain!(c, bp, room)
        place = if prop
                  raise ValidationError, "Nothing is built on properties in this world." unless policy("property_building")
                  raise ValidationError, "#{bp.name} isn't built on a property." unless on.include?("property")

                  pc = Array(own["property_categories"]).map(&:to_s)
                  unless pc.empty? || pc.include?(prop.type["category"].to_s)
                    raise ValidationError, "#{bp.name} isn't built on #{Appearance::Grammar.with_article(prop.type.name.downcase)}."
                  end
                  ok, why, = props.permit(c, "remodel", room, quiet: true)
                  raise ValidationError, why || "#{prop.name} isn't yours to build on." unless ok
                  raise ValidationError, "Building #{bp.name} takes the majority owner of #{prop.name}." if own["majority"] && !(staff?(c) || props.majority?(c, prop))

                  ref = "property:#{prop.id}" # (what stands on a property is the property's)
                  "property"
                else
                  if host
                    raise ValidationError, "#{host['name']} isn't yours to build in." unless can?(c, host, "build")

                    ref = host["owner"]
                  else
                    raise ValidationError, "#{room.name} is not land anyone may build on." unless zone || policy("unzoned") == "allow" || staff?(c)

                    if public
                      raise ValidationError, "#{bp.name} is no public work." unless on.include?("public")
                      raise ValidationError, "#{zone.name} takes no public works." unless zone.nil? || zone["public"] || staff?(c)
                    else
                      raise ValidationError, "#{bp.name} isn't built on open land." unless on.include?("wilderness")
                      raise ValidationError, "#{zone.name} is not open to private building." unless zone.nil? || zone["wilderness"] || staff?(c)
                    end
                  end
                  world_refusal!(c, bp, room)
                  host ? host["place"].to_s : (public ? "public" : "wilderness")
                end
        okind = ref.split(":").first
        unless okind == "property"
          allowed = Array(own["owners"]).map(&:to_s)
          raise ValidationError, "#{bp.name} can't be built for #{owner_name(ref)}." unless allowed.empty? || allowed.include?(okind)

          zo = Array(zone&.[]("owners")).map(&:to_s)
          raise ValidationError, "#{zone.name} isn't open to #{owner_name(ref)}." unless zo.empty? || zo.include?(okind) || staff?(c)
        end
        raise ValidationError, "A public work is built for a government or a faction (for gov:<id>)." if public && !%w[gov faction org].include?(okind)

        zone_categories!(zone, bp) unless staff?(c)
        ctx = { "place" => place, "owner" => ref, "property" => prop&.id, "zone" => zone&.id, "host" => host&.[]("id") }
        ctx.merge!(site_geometry!(c, bp, room, kind, dir, target, zone, prop, host, project))
        site_limits!(c, bp, room, ctx, zone, project)
        ctx
      end

      def hook_requirement!(c, bp, room)
        @defs.hooks[:requirements].each do |id, hook|
          v = guarded("construction_requirement #{id}") { hook.call(c, bp, room, api) }
          raise ValidationError, v if v.is_a?(String)
          raise ValidationError, "That can't be built here (#{id})." if v == false
        end
      end

      def site_terrain!(c, bp, room)
        s = bp["site"] or return
        env = world.env(room)
        t = (env["terrain"] || "default").to_s
        list = Array(s["terrain"]).map(&:to_s)
        raise ValidationError, "#{bp.name} needs #{list.join(' or ')} ground (this is #{t})." unless list.empty? || list.include?(t)
        raise ValidationError, "#{bp.name} can't stand on #{t} ground." if Array(s["not_terrain"]).map(&:to_s).include?(t)
        unless s["indoors"].nil?
          inside = env["indoors"] ? true : false
          raise ValidationError, "#{bp.name} is built #{s['indoors'] ? 'indoors' : 'in the open'}." unless inside == (s["indoors"] ? true : false)
        end
        miss = Array(s["flags"]).map(&:to_s).reject { |f| room.flag?(f) }
        raise ValidationError, "#{bp.name} needs a place that is #{miss.join(', ')}." unless miss.empty?

        bad = Array(s["not_flags"]).map(&:to_s).select { |f| room.flag?(f) }
        raise ValidationError, "#{bp.name} can't be built where it is #{bad.join(', ')}." unless bad.empty?
        return unless s["requires"]

        ok, why = Gear::Conditions.check(@engine, c, s["requires"], room: room)
        raise ValidationError, "#{bp.name} can't be built here: #{why}." unless ok
      end

      # What the world itself forbids, whoever asks: a room or area flagged
      # no_construction, or a zone or area rule `construction: false`.
      # Nothing exempts anyone from it: not staff, not a permit, not a
      # blueprint that needs no permit, not owning the land.
      def world_prohibition?(room)
        world.restricted?(room, "no_construction") || world.rules(room)["construction"] == false
      end

      def world_prohibition!(room)
        raise ValidationError, "Building isn't allowed #{room.is_a?(Room) ? "at #{room.name}" : 'here'}." if world_prohibition?(room)
      end

      # The world's prohibitions, then the territories' construction policy.
      # A blueprint with `ownership: { permit: false }` (and staff) is
      # excused the territories' policy and permits only: never the world's.
      def world_refusal!(c, bp, room)
        world_prohibition!(room)
        return if staff?(c) || !territories.active? || bp&.dig("ownership", "permit") == false

        ok, why, = territories.permit(c, "construction", room, quiet: true, world_rules: false)
        raise ValidationError, why || "Building isn't allowed here." unless ok
      end

      # Whether c may put an end of something (a barrier, a link) at a
      # room: on a property, its `remodel`; in a structure, its `build`; on
      # open land, a zone that takes them (`flag`) and the territory.
      def endpoint!(c, bp, room, flag, what)
        world_prohibition!(room)
        if props.active? && (pr = props.at(room))
          ok, why, = props.permit(c, "remodel", room, quiet: true)
          raise ValidationError, why || "#{pr.name} isn't yours to build on." unless ok
        elsif (h = structure_at(room))
          raise ValidationError, "#{h['name']} isn't yours to build in." unless can?(c, h, "build")

          world_refusal!(c, bp, room)
        else
          z = zone_for(room)
          raise ValidationError, "#{room.name} is not land #{Appearance::Grammar.with_article(bp.name.downcase)} may #{what}." unless z&.[](flag) || staff?(c)

          world_refusal!(c, bp, room)
        end
      end

      def zone_categories!(zone, bp)
        return unless zone

        cat = bp["category"].to_s
        allow = Array(zone["categories"]).map(&:to_s)
        raise ValidationError, "#{zone.name} isn't zoned for #{category_name(cat)}." unless allow.empty? || allow.include?(cat)
        raise ValidationError, "#{zone.name} isn't zoned for #{category_name(cat)}." if Array(zone["deny_categories"]).map(&:to_s).include?(cat)
      end

      def category_name(id) = @defs.category(id)&.name&.downcase || id.to_s.tr("_", " ")

      # Where it goes: the direction, the way back, what it joins, and the
      # coordinates its rooms would take.
      def site_geometry!(c, bp, room, kind, dir, target, zone, prop, host, project)
        others = live_projects.reject { |p| project && p["id"] == project["id"] }
        case kind
        when "building", "expansion"
          if kind == "expansion"
            raise ValidationError, "#{bp.name} extends a structure: stand in one of its rooms." unless host

            ex = Array(bp["expands"]).map(&:to_s)
            raise ValidationError, "#{bp.name} doesn't extend #{host['name']}." unless ex.empty? || ex.include?(host["blueprint"])
            raise ValidationError, "#{host['name']} is in ruins: rebuild it first." if host["state"] == "ruined"

            cap = max_rooms_of(host)
            n = Array(host["rooms"]).size + Array(bp["rooms"]).size + others.sum { |p| p["host"] == host["id"] ? p["rooms_n"].to_i : 0 }
            raise ValidationError, "#{host['name']} has room for no more than #{cap} rooms." if n > cap
          end
          dirs = Array(bp["directions"])
          dir = dirs.first if dir.to_s.empty? && dirs.size == 1
          d = free_direction!(room, dir)
          raise ValidationError, "#{bp.name} is built #{dirs.join(' or ')} of where you stand." unless dirs.empty? || dirs.include?(d)

          rev = Directions.reverse(d) or raise ValidationError, "Use a direction with a way back (a compass direction, up or down)."
          raise ValidationError, "Something is already planned #{d} of here." if others.any? { |p| p["site"] == room.id && p["dir"] == d }

          coords = plan_coords!(bp, room, d, others)
          { "dir" => d, "rev" => rev, "coords" => coords }
        when "fixture" then {}
        when "barrier"
          d = Directions.normalize(dir.to_s)
          ex = room.exits[d] or raise ValidationError, "A #{bp.name.downcase} stands on a way out of here: which way?"
          raise ValidationError, "#{zone ? zone.name : 'This land'} takes no barriers." unless prop || host || zone&.[]("barriers") || staff?(c)

          far = world.room(ex.to.to_s) or raise ValidationError, "That way leads nowhere."
          # (the other side is closed off too: unless it is part of the
          # same property or structure, it needs the same authority there)
          # (the world's prohibition is asked there whoever the far side belongs to)
          world_prohibition!(far)
          same = (prop && props.at(far).equal?(prop)) || (host && structure_at(far)&.[]("id") == host["id"])
          endpoint!(c, bp, far, "barriers", "close off") unless same
          # (the way back, if there is one that really leads here)
          back = world.reverse_exit(room, ex)
          back = nil unless back && back.to.to_s == room.id
          rev = back&.direction&.to_s
          taken = (structures_on(room) + structures_on(far)).any? { |s| s["work"] == "barrier" && (barrier_exit?(s, room, d) || (rev && barrier_exit?(s, far, rev))) } ||
                  others.any? { |p| p["work"] == "barrier" && ((p["site"] == room.id && p["dir"] == d) || (rev && p["site"] == far.id && p["dir"] == rev)) }
          raise ValidationError, "That way has a barrier already." if taken

          { "dir" => d, "rev" => rev, "target" => far.id }
        when "link"
          d = free_direction!(room, dir)
          rev = Directions.reverse(d) or raise ValidationError, "Use a direction with a way back."
          other = target.is_a?(Room) ? target : (world.room(target.to_s) || world.room("#{room.id.split(':').first}:#{target}"))
          raise ValidationError, "Join it to which room? (build plan #{bp.id} <direction> to <room>)" unless other && !other.equal?(room)
          raise ValidationError, "#{other.name} already has a way #{rev}." if other.exits.key?(rev)

          # (both ends: each needs the authority, or the zone, to take a link)
          # (the world's prohibition is asked at both ends, even inside one property)
          [room, other].each { |r| world_prohibition!(r) }
          same_prop = prop && props.at(other).equal?(prop)
          [room, other].each { |r| endpoint!(c, bp, r, "links", "join") } unless same_prop
          link_geography!(bp, room, other, d)
          taken = others.any? { |p| (p["site"] == room.id && p["dir"] == d) || (p["target"] == other.id && p["rev"] == rev) || (p["site"] == other.id && p["dir"] == rev) }
          raise ValidationError, "Something is already planned that way." if taken

          { "dir" => d, "rev" => rev, "target" => other.id }
        else {}
        end
      end

      # Whether a barrier stands on this way out of this room: its own side,
      # or the far side by the way that leads back (if one does).
      def barrier_exit?(s, room, dir)
        (s["site"] == room.id && s["dir"] == dir) || (!s["rev"].nil? && s["target"] == room.id && s["rev"] == dir)
      end

      def free_direction!(room, dir)
        d = Directions.normalize(dir.to_s)
        raise ValidationError, "Which way? (a direction)" unless !d.empty? && Directions.valid_name?(d)
        raise ValidationError, "#{room.name} already has a way #{d}." if room.exits.key?(d)

        d
      end

      # Two rooms a link joins must lie that way from each other: with
      # coordinates, in a straight line within the blueprint's size; without,
      # in the same area.
      def link_geography!(bp, a, b, dir)
        if a.coords && b.coords && world.room_space(a) == world.room_space(b)
          v = VECTORS[dir] or raise ValidationError, "A #{bp.name.downcase} runs in a compass direction, up or down."
          delta = a.coords.zip(b.coords).map { |x, y| y - x }
          n = delta.zip(v).filter_map { |dl, vv| vv.zero? ? nil : dl / vv }.first.to_i
          ok = n.between?(1, [bp["size"].to_i, 1].max) && delta == v.map { |vv| vv * n }
          raise ValidationError, "#{b.name} doesn't lie #{dir} of here (within #{[bp['size'].to_i, 1].max})." unless ok
        elsif a.area != b.area
          raise ValidationError, "#{b.name} is too far from here to join."
        end
      end

      # Where each room of the blueprint would lie, if the site has
      # coordinates: {room key => [x, y, z]}. Nothing may stand, or be
      # planned, there already.
      def plan_coords!(bp, room, dir, others)
        return nil unless room.coords && VECTORS[dir]

        rooms = Array(bp["rooms"])
        entrance = (bp["entrance"] || rooms.first&.[]("key")).to_s
        at = { entrance => room.coords.zip(VECTORS[dir]).map(&:sum) }
        queue = [entrance]
        until queue.empty?
          k = queue.shift
          r = rooms.find { |x| x["key"] == k } or next
          (r["exits"] || {}).each do |d, to|
            t = to.is_a?(Hash) ? to["to"].to_s : to.to_s
            v = VECTORS[Directions.normalize(d.to_s)] or next
            next if at[t]

            at[t] = at[k].zip(v).map(&:sum)
            queue << t
          end
        end
        space = world.room_space(room)
        taken = others.flat_map { |p| p["space"] == space ? (p["coords"] || {}).values : [] }
        at.each_value do |xyz|
          raise ValidationError, "Something already stands where it would go." if world.room_at(space, xyz) || xyz == room.coords
          raise ValidationError, "Something is already planned where it would go." if taken.include?(xyz)
        end
        raise ValidationError, "Its rooms would lie on top of each other." unless at.values.uniq.size == at.size

        at
      end

      def max_rooms_of(st)
        bp = @defs.blueprint(st["blueprint"])
        [(bp&.[]("max_rooms") || policy("max_rooms_per_structure")).to_i, policy("max_rooms_per_structure").to_i].min
      end

      def site_limits!(c, bp, room, ctx, zone, project)
        return if staff?(c)

        others = live_projects.reject { |p| project && p["id"] == project["id"] }
        unless project
          mine = others.count { |p| p.dig("by", "id") == c.id }
          raise ValidationError, "You have as many projects as you may (#{policy('max_projects_per_character')})." if mine >= policy("max_projects_per_character").to_i
        end
        kind = bp["kind"].to_s
        unless kind == "expansion"
          here = structures_on(room).size + others.count { |p| p["site"] == room.id && p["work"] != "expansion" }
          cap = [bp.dig("ownership", "max_per_site"), policy("max_structures_per_site")].compact.map(&:to_i).min
          raise ValidationError, "No more can be built here (#{cap} at one place)." if here >= cap

          ref = ctx["owner"]
          owned = @owned[ref] + others.count { |p| p["owner"] == ref && p["kind"] == "build" && p["work"] != "expansion" }
          raise ValidationError, "#{owner_name(ref)} has as many structures as it may (#{policy('max_structures_per_owner')})." if owned >= policy("max_structures_per_owner").to_i

          if (cm = (bp.dig("ownership", "max_per_owner") || @defs.category(bp["category"])&.[]("max_per_owner")).to_i).positive?
            scope = bp.dig("ownership", "max_per_owner") ? ->(b) { b == bp.id } : ->(b) { @defs.blueprint(b)&.[]("category") == bp["category"] }
            n = (bp.dig("ownership", "max_per_owner") ? @owned["#{ref}|#{bp.id}"] : owned_by(ref).count { |s| s["owner"] == ref && scope.call(s["blueprint"]) }) +
                others.count { |p| p["owner"] == ref && p["kind"] == "build" && scope.call(p["blueprint"]) }
            raise ValidationError, "#{owner_name(ref)} may have no more of those (#{cm})." if n >= cm
          end
          if zone && (zm = zone["max_structures"].to_i).positive?
            n = @zone_count[zone.id] + others.count { |p| p["zone"] == zone.id && p["work"] != "expansion" }
            raise ValidationError, "#{zone.name} is full (#{zm} structures)." if n >= zm
          end
        end
        new = Array(bp["rooms"]).size
        return unless new.positive?

        raise ValidationError, "#{bp.name} has more rooms than a structure may (#{policy('max_rooms_per_structure')})." if kind == "building" && new > policy("max_rooms_per_structure").to_i

        area = room.id.split(":").first
        if (m = policy("max_rooms_total").to_i).positive? && made_rooms_total + others.sum { |p| p["rooms_n"].to_i } + new > m
          raise ValidationError, "The world has as many built rooms as it may."
        end
        if (m = policy("max_rooms_per_area").to_i).positive? &&
           @area_rooms[area] + others.sum { |p| p["site"].to_s.split(":").first == area ? p["rooms_n"].to_i : 0 } + new > m
          raise ValidationError, "This area has as many built rooms as it may."
        end
        return unless zone && (zm = zone["max_rooms"].to_i).positive?

        n = @zone_rooms[zone.id] + others.sum { |p| p["zone"] == zone.id ? p["rooms_n"].to_i : 0 }
        raise ValidationError, "#{zone.name} has as many built rooms as it may (#{zm})." if n + new > zm
      end
    end
  end
end
