# frozen_string_literal: true

module YamiMUD
  module Commands
    # Text rendering helpers shared by commands.
    module Views
      module_function

      # The n-th (from 1) of a list as a player numbers it, or nil: not a
      # number, 0, negative or past the end (never the last one by -1).
      def nth(list, n)
        i = n.is_a?(Integer) ? n : (n.to_s.strip.match?(/\A\d{1,9}\z/) ? n.to_s.to_i : 0)
        i.between?(1, list.size) ? list[i - 1] : nil
      end

      # The view on arriving somewhere (walking, riding, being moved): the
      # viewer's autolook and brief preferences (prefs) decide how much.
      def arrival(room, viewer, builder: false, engine: nil)
        return room(room, viewer, builder: builder) unless viewer.respond_to?(:setting)

        if Presentation::Prefs.get(engine, viewer, "autolook") == "off"
          return "{bcyan}#{room&.name}{x}" if room
        end
        room(room, viewer, builder: builder, brief: Presentation::Prefs.get(engine, viewer, "brief") == "on")
      end

      # brief: without the room's description.
      #
      # Two layouts, from the same perceived contents (what the
      # appearance system lets this viewer see: darkness, concealment,
      # disguises and names are decided once, before layout):
      #   classic   the room's lines as before
      #   sections  grouped by kind: players, others, companions, mounts and
      #             vehicles, objects, features, exits; only groups with
      #             something in them
      # The player's 'display' choice wins, then the room's or area's
      # room_style prop (a builder's), then the server's default. With the
      # map preference on, a small map follows.
      def room(room, viewer, builder: false, brief: false, engine: nil)
        return "You are floating in nothingness." unless room

        engine ||= room.world&.script_api&.engine
        world = room.world
        if !builder && world&.environment&.dark_for?(room, viewer)
          return "{dim}It is too dark to see.{x}\n#{exits(room, false, viewer)}"
        end

        seen = room_contents(room, viewer, builder)
        text = room_style(engine, room, viewer) == "sections" ? room_sections(room, viewer, seen, builder, brief, engine) : room_classic(room, viewer, seen, builder, brief)
        map = room_minimap(engine, room, viewer, builder)
        map ? "#{text}\n#{map}" : text
      end

      def room_style(engine, room, viewer)
        if viewer.respond_to?(:setting) && Presentation::Prefs.explicit?(viewer, "room")
          return Presentation::Prefs.get(engine, viewer, "room")
        end

        room["room_style"] || room.area&.props&.[]("room_style") || Presentation::Prefs.get(engine, nil, "room")
      end

      def room_minimap(engine, room, viewer, builder)
        return nil unless engine && viewer.respond_to?(:setting) && Presentation::Prefs.get(engine, viewer, "map") == "on"
        return nil if room.flag?("no_map") && !builder

        style = engine.presentation.style_for(viewer)
        YamiMUD.best_effort("minimap") { Mapping::Renderer.new(room.world, unicode: style.unicode, mapping: engine.mapping, width: style.width).minimap(room, viewer: viewer, builder: builder) }
      end

      # What the viewer perceives in a room, decided once for both layouts:
      # {items: [[name, n, item]], vehicles: [lines], actors: [[actor, line]]}.
      def room_contents(room, viewer, builder)
        world = room.world
        ext = world&.view_extension
        app = world&.appearance
        app = nil unless app&.active? && viewer
        items = tagged(room.items, app, viewer)
        vehicles = ext && !room.vehicles.empty? ? ext.room_lines(room, viewer) : []
        actors = room.actors.filter_map do |a|
          next if a.equal?(viewer)
          next if app && !builder && !app.perceives?(viewer, a)

          if ext && a.aboard && (line = ext.actor_line(a, viewer))
            next if line == :hide

            next [a, line, :aboard]
          end
          # what the viewer can truly tell about them: someone seen
          # only vaguely (dim light, from inside a vehicle) or in a disguise
          # they haven't seen through is not told apart as a player or an
          # NPC, by colour or by the link-dead mark
          clear = room_clear?(app, viewer, a, builder)
          tag = clear && a.is_a?(Character) && a.linkdead? ? " {dim}(link-dead){x}" : ""
          color = clear && a.is_a?(Mobile) ? "{yellow}" : "{bwhite}"
          line = app ? (app.room_line(a, viewer) || "Someone is here.") : "#{a.name} is here."
          # the title they wear, for a viewer who sees them under their own name
          if a.is_a?(Character) && (ach = engine_of(a)&.achievements)&.active?
            titled = ach.title_line(line, a, viewer)
            line = titled == line ? line : "#{titled}{bwhite}"
          end
          line = a.world.interactions.posture_line(a, line) if clear && a.world&.interactions # (1.0.33)
          [a, "#{color}#{line}{x}#{tag}", :here, line, tag, clear]
        end
        actors = room_effects(actors, app, viewer) if app && app.respond_to?(:lines_layout?) && app.effects_on? && app.lines_layout?
        { items: items, vehicles: vehicles, actors: actors }
      end

      # Effects in a room, as the lines layout shows them: each
      # person in the colour of their strongest effect; while few people
      # here have effects, those effects on lines of their own under them;
      # a companion listed beside its owner ("A bulwark hound is here beside
      # Kael.").
      def room_effects(actors, app, viewer)
        cs = engine_of(viewer)&.companions
        owner = lambda do |a|
          next nil unless cs.respond_to?(:companion?) && YamiMUD.best_effort("room companion") { cs.companion?(a) }

          YamiMUD.best_effort("room owner") { cs.owner_of(a) }
        end
        fx = actors.to_h do |entry|
          a, _, how, _, _, clear = entry
          code = how == :here && clear != false ? YamiMUD.best_effort("room fx") { app.lead_color(a, viewer, :full) } : nil
          [a.object_id, code]
        end
        people = actors.count { |a, *| fx[a.object_id] }
        nested = people <= app.policy("room_effect_people").to_i
        per = app.policy("room_effect_lines").to_i
        out = actors.map do |entry|
          a, line, how, bare, tag, clear = entry
          next entry unless bare && how == :here

          o = owner.(a)
          if o && o.room.equal?(a.room) && (o.equal?(viewer) || app.perceives?(viewer, o))
            bare = bare.sub(/ is here(?=[,.])/, " is here beside #{o.equal?(viewer) ? 'you' : app.display_name(o, viewer)}")
          end
          if (code = fx[a.object_id])
            bare = "{#{code}}#{bare.gsub('{x}', "{x}{#{code}}")}{x}"
          end
          line = "#{bare}#{tag}" if code || o
          if code && nested && per.positive?
            look = YamiMUD.best_effort("room look") { app.send(:cached_look, a) }
            subs = look ? (YamiMUD.best_effort("room fx lines") { app.effect_lines(a, viewer, look, :full) } || []).first(per) : []
            f = engine_of(viewer)&.presentation&.format_for(viewer)
            under = subs.flat_map do |t, _, _|
              (f ? f.wrap(t, [f.width - 4, 20].max).split("\n") : [t]).map { |l| "    #{l}" }
            end
            line = ([line] + under).join("\n")
            bare = ([bare] + under).join("\n")
          end
          [a, line, how, bare, tag, clear]
        end
        # a companion right after its owner
        byowner = {}
        rest = out.reject do |entry|
          o = owner.(entry[0])
          next false unless o && out.any? { |x| x[0].equal?(o) }

          (byowner[o.object_id] ||= []) << entry
          true
        end
        rest.flat_map { |entry| [entry, *Array(byowner[entry[0].object_id])] }
      rescue StandardError => e
        Log.exception(e, "room effects")
        actors
      end

      # Under a companion's name: whose it is, what it has become,
      # its level and bond ("Kael's companion · Ironjaw hound · level 46 ·
      # bond 100/100"). Words only, what its owner's 'companion' shows.
      def companion_status(target, viewer)
        cs = engine_of(viewer)&.companions
        return nil unless cs.respond_to?(:companion?) && YamiMUD.best_effort("look companion") { cs.companion?(target) }

        o = YamiMUD.best_effort("look owner") { cs.owner_of(target) }
        app = viewer.world&.appearance
        whose = if o.nil? then nil
                elsif o.equal?(viewer) then "Your companion"
                else "#{app ? app.possessive_word(app.display_name(o, viewer)) : "#{o.name}'s"} companion"
                end
        t = YamiMUD.best_effort("look template") { cs.template_of(target) }
        bits = [whose, t&.name && Appearance::Grammar.cap(t.name.to_s.sub(/\A(?:a|an|the)\s+/i, ""))]
        lvl = YamiMUD.best_effort("look level") { cs.level(target) }
        bits << "level #{lvl}" if lvl
        bd = YamiMUD.best_effort("look bond") { [cs.bond(target), cs.bond_max(target)] }
        bits << "bond #{bd[0].round}/#{bd[1].round}" if bd
        bits = bits.compact
        return nil if bits.empty?

        f = engine_of(viewer)&.presentation&.format_for(viewer)
        text = bits.join(" · ")
        (f ? f.wrap(text).split("\n") : [text]).map { |l| "{dim}#{l}{x}" }.join("\n")
      end

      def room_clear?(app, viewer, a, builder)
        return true if builder || app.nil? || viewer.nil?
        return false unless app.perception(viewer, a) == :full

        !YamiMUD.best_effort("room disguise") { app.persona_for(viewer, a).instance }
      end

      def room_header_lines(room, viewer, builder, brief)
        world = room.world
        lines = []
        lines << room.description unless brief || room.description.empty?
        if world&.environment && (sky = world.environment.sky_line(room))
          lines << "{dim}#{sky}{x}"
        end
        world&.room_annotators&.each do |an|
          line = YamiMUD.best_effort("room annotation") { an.room_annotation(room, viewer) }
          lines << line if line
        end
        lines
      end

      def room_classic(room, viewer, seen, builder, brief)
        title = "{bcyan}#{room.name}{x}"
        title += " {dim}[#{room.id}]{x}" if builder
        lines = [title] + classic_prose(viewer, room_header_lines(room, viewer, builder, brief))
        lines << exits(room, builder, viewer)
        seen[:items].each { |name, n| lines << "  #{name}#{n > 1 ? " (x#{n})" : ''}" }
        lines.concat(seen[:vehicles])
        seen[:actors].each { |_, line, _| lines << line }
        lines.join("\n")
      end

      # The description at the client's own width, when it is known:
      # some clients cut long lines in the middle of a word. Without a known
      # width the client wraps, as before.
      def classic_prose(viewer, lines)
        e = engine_of(viewer)
        return lines unless e && YamiMUD.best_effort("room width") { e.presentation.width_known?(viewer) }

        f = e.presentation.format_for(viewer)
        lines.map { |l| f.wrap(l) }
      end

      def room_sections(room, viewer, seen, builder, brief, engine)
        f = engine ? engine.presentation.format_for(viewer) : Presentation::Format.plain(width: 80)
        cs = engine&.companions
        companion = ->(a) { cs.respond_to?(:companion?) && YamiMUD.best_effort("room companion") { cs.companion?(a) } }
        mine = ->(a) { cs.respond_to?(:owner_of) && YamiMUD.best_effort("room owner") { cs.owner_of(a) }.equal?(viewer) }
        groups = Hash.new { |h, k| h[k] = [] }
        combat = engine&.combat
        seen[:actors].each do |a, line, how, bare, tag, clear|
          # grouped only by what the viewer can tell: someone seen
          # vaguely or in a disguise not seen through is one of the Others;
          # hostility is shown only when they are fighting the viewer (never
          # from a creature's hidden aggressive nature)
          clear = true if clear.nil?
          key = if how == :aboard then "Mounts and vehicles"
                elsif !clear then "Others"
                elsif a.is_a?(Character) then "Players"
                elsif companion.(a) then "Companions"
                elsif a.respond_to?(:vehicle_data?) && a.vehicle_data? then "Mounts and vehicles"
                else "Others"
                end
          own = key == "Companions" && mine.(a)
          fighting = combat&.enabled? && YamiMUD.best_effort("room hostility") { combat.hostile?(a, viewer) }
          # (in the viewer's theme: players stand out, your own are friendly, the rest neutral)
          if bare
            role = if fighting then :hostile
                   elsif own then :friendly
                   elsif clear && a.is_a?(Character) then :accent
                   else :neutral
                   end
            line = "#{f.c(role, bare)}#{tag}"
          end
          line = "#{line} #{f.c(:friendly, '(yours)')}" if own
          groups[key] << line
        end
        groups["Mounts and vehicles"].concat(seen[:vehicles])
        seen[:items].each do |name, n, item|
          key = item.respond_to?(:takeable?) && !item.takeable? ? "Features" : "Objects"
          groups[key] << "#{name}#{n > 1 ? " (x#{n})" : ''}"
        end
        title = f.c(:heading, room.name)
        title += " {dim}[#{room.id}]{x}" if builder
        area = room.area&.name
        head = area && !area.empty? ? "#{title}  #{f.c(:dim, area)}" : title
        body = room_header_lines(room, viewer, builder, brief).map { |l| f.wrap(l) } # (prose wraps flush, not hanging)
        order = ["Players", "Others", "Companions", "Mounts and vehicles", "Objects", "Features"]
        secs = order.filter_map { |k| groups[k].empty? ? nil : f.section(k, groups[k].map { |l| "  #{l}" }) }
        # within the viewer's width (classic is left to the client's wrapping, as before)
        f.fit(f.lines(head, *body, "", *secs.flat_map { |x| [x] }, exits(room, builder, viewer, f: f)))
      end

      # The colour of ways out in the viewer's theme.
      def exit_colour(viewer)
        engine = viewer && engine_of(viewer)
        (engine&.presentation&.theme_of(viewer) || Presentation::Theme::CLASSIC)["exit"]
      rescue StandardError
        Presentation::Theme::CLASSIC["exit"]
      end

      # Exits the viewer can see; builders see all, marked: * hidden,
      # ! secret, ~ conditional, + temporary.
      def exits(room, show_hidden = false, viewer = nil, f: nil)
        world = room.world
        names = Directions.sort(room.exits.keys).filter_map do |dir|
          ex = room.exits[dir]
          visible = world && viewer ? world.exit_visible?(room, ex, viewer) : !ex.concealed?
          next if !visible && !show_hidden
          next if ex.expired?

          label = ex.closed? ? "[#{dir}]" : dir
          if show_hidden
            label += "*" if ex.hidden?
            label += "!" if ex.secret?
            label += "~" if ex.conditional?
            label += "+" if ex.temporary?
          end
          "{send:#{dir}}#{label}{/send}"
        end
        return "#{exit_colour(viewer)}Exits: #{names.empty? ? 'none' : names.join(' ')}{x}" unless f

        "#{f.c(:label, 'Exits:')} #{names.empty? ? f.c(:dim, 'none') : names.map { |n| f.c(:exit, n) }.join(' ')}"
      end

      # [name, count] (stacks count their quantity).
      def grouped(items) = items.group_by(&:name).map { |name, list| [name, list.sum { |i| Gear::ItemData.qty(i) }, list.first] }

      # Like grouped, with each item's appearance effects as a brief tag
      # ("a steel sword (wreathed in crimson flame)"); items that look
      # different never group together.
      def tagged(items, app, viewer)
        return grouped(items) unless app&.effects_on? && viewer

        items.group_by { |i| [i.name, app.item_tag(i, viewer)] }
             .map { |(name, tag), list| ["#{name}#{tag ? " {dim}(#{tag}){x}" : ''}", list.sum { |i| Gear::ItemData.qty(i) }, list.first] }
      end

      def inventory(actor)
        gear = actor.world&.script_api && actor.world.script_api.engine.gear
        gear = nil unless gear&.enabled?
        items = gear ? gear.loose_items(actor) : actor.items
        lines = if items.empty?
                  ["You are carrying nothing#{' else' if gear && !actor.items.empty?}."]
                else
                  [heading(actor, "Inventory", "#{items.size} item#{'s' unless items.size == 1}"), "You are carrying:"]
                end
        app = actor.world&.appearance
        lines += tagged(items, app&.active? ? app : nil, actor).map { |n, c| "  #{n}#{c > 1 ? " (x#{c})" : ''}" }
        if gear
          worn = actor.items.size - items.size
          enc = gear.encumbrance(actor)
          f = ->(x) { x.to_f == x.to_f.round ? x.to_f.round.to_s : x.to_f.round(1).to_s }
          lines << "(and #{worn} item#{'s' unless worn == 1} you are using: see equipment)" if worn.positive?
          lines << "Weight #{f.(enc['weight'])}/#{f.(enc['capacity'])}: #{enc['state_name']}."
        end
        format_for(actor).fit(lines.join("\n"))
      end

      def entity(target, viewer, detail: :look)
        app = viewer&.world&.appearance
        if app&.active? && viewer && (target.is_a?(Actor) || target.is_a?(Vehicle))
          text = app.describe(target, viewer, detail: detail) || "You can't make that out."
          if (status = companion_status(target, viewer))
            first, rest = text.split("\n", 2)
            text = [first, status, rest].compact.join("\n")
          end
          if target.is_a?(Character) && (ach = engine_of(target)&.achievements)&.active?
            first, rest = text.split("\n", 2)
            text = [ach.title_line(first, target, viewer), rest].compact.join("\n")
          end
          app.send_look(viewer, target, text)
          return text
        end
        ach = target.is_a?(Character) ? engine_of(target)&.achievements : nil
        lines = [ach&.active? ? "{bwhite}#{ach.title_line(target.name, target, viewer)}{x}" : "{bwhite}#{target.name}{x}"]
        if app&.active? && target.is_a?(Item) && app.respond_to?(:item_badges) && (b = YamiMUD.best_effort("item badges") { app.item_badges(target) })
          lines << b
        end
        lines << (target.description.empty? ? "You see nothing special." : target.description)
        lines.concat(app.item_lines(target, viewer)) if app&.active? && target.is_a?(Item)
        if target.is_a?(Item) && target.container?
          if target.closed?
            lines << "It is closed."
          elsif target.contents.empty?
            lines << "It is empty."
          else
            lines << "It contains:"
            grouped(target.items).each { |n, c| lines << "  #{n}#{c > 1 ? " (x#{c})" : ''}" }
          end
        elsif target.is_a?(Actor) && !target.equal?(viewer) && !target.items.empty?
          lines << "#{target.name} is carrying:"
          grouped(target.items).each { |n, c| lines << "  #{n}#{c > 1 ? " (x#{c})" : ''}" }
        end
        lines.join("\n")
      end

      # A table with a rule under its headers (Presentation::Format#table;
      # viewer: their theme, width and screen reader).
      def table(rows, headers, viewer: nil)
        f = viewer ? format_for(viewer) : PLAIN
        f.table(rows.map { |r| r.map(&:to_s) }, headers: headers.map(&:to_s), indent: 0, rule: true, wrap: false)
      end

      PLAIN = Presentation::Format.new(Presentation::Style.new(theme: Presentation::Theme::BUILTIN["plain"], width: 1000, unicode: false,
                                                                screen_reader: false, detail: "standard", page: 0))

      # The engine an actor lives in (nil outside one).
      def engine_of(actor) = actor.respond_to?(:world) && actor.world&.script_api ? actor.world.script_api.engine : nil

      # The formatter for an actor (their preferences; defaults otherwise).
      def format_for(viewer)
        e = engine_of(viewer)
        e ? e.presentation.format_for(viewer) : Presentation::Format.plain(width: 80)
      end

      # A screen's heading line, for one viewer.
      def heading(viewer, title, right = nil) = format_for(viewer).header(title, right)

      def duration(seconds)
        s = seconds.to_i
        parts = []
        parts << "#{s / 86_400}d" if s >= 86_400
        parts << "#{(s % 86_400) / 3600}h" if s >= 3600
        parts << "#{(s % 3600) / 60}m" if s >= 60
        parts << "#{s % 60}s"
        parts.join(" ")
      end
    end
  end
end
