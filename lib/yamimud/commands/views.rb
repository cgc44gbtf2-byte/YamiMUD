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
      def room(room, viewer, builder: false, brief: false)
        return "You are floating in nothingness." unless room

        lines = []
        world = room.world
        if !builder && world&.environment&.dark_for?(room, viewer)
          return "{dim}It is too dark to see.{x}\n#{exits(room, false, viewer)}"
        end

        title = "{bcyan}#{room.name}{x}"
        title += " {dim}[#{room.id}]{x}" if builder
        lines << title
        lines << room.description unless brief || room.description.empty?
        if world&.environment && (sky = world.environment.sky_line(room))
          lines << "{dim}#{sky}{x}"
        end
        lines << exits(room, builder, viewer)
        ext = world&.view_extension
        app = world&.appearance
        app = nil unless app&.active? && viewer
        tagged(room.items, app, viewer).each { |name, n| lines << "  #{name}#{n > 1 ? " (x#{n})" : ''}" }
        lines.concat(ext.room_lines(room, viewer)) if ext && !room.vehicles.empty?
        room.actors.each do |a|
          next if a.equal?(viewer)
          next if app && !builder && !app.perceives?(viewer, a)

          if ext && a.aboard && (line = ext.actor_line(a, viewer))
            lines << line unless line == :hide
            next
          end

          tag = a.is_a?(Character) && a.linkdead? ? " {dim}(link-dead){x}" : ""
          color = a.is_a?(Mobile) ? "{yellow}" : "{bwhite}"
          line = app ? (app.room_line(a, viewer) || "Someone is here.") : "#{a.name} is here."
          lines << "#{color}#{line}{x}#{tag}"
        end
        lines.join("\n")
      end

      # Exits the viewer can see; builders see all, marked: * hidden,
      # ! secret, ~ conditional, + temporary.
      def exits(room, show_hidden = false, viewer = nil)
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
        "{green}Exits: #{names.empty? ? 'none' : names.join(' ')}{x}"
      end

      # [name, count] (stacks count their quantity).
      def grouped(items) = items.group_by(&:name).map { |name, list| [name, list.sum { |i| Gear::ItemData.qty(i) }] }

      # Like grouped, with each item's appearance effects as a brief tag
      # ("a steel sword (wreathed in crimson flame)"); items that look
      # different never group together.
      def tagged(items, app, viewer)
        return grouped(items) unless app&.effects_on? && viewer

        items.group_by { |i| [i.name, app.item_tag(i, viewer)] }
             .map { |(name, tag), list| ["#{name}#{tag ? " {dim}(#{tag}){x}" : ''}", list.sum { |i| Gear::ItemData.qty(i) }] }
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
        lines.join("\n")
      end

      def entity(target, viewer, detail: :look)
        app = viewer&.world&.appearance
        if app&.active? && viewer && (target.is_a?(Actor) || target.is_a?(Vehicle))
          text = app.describe(target, viewer, detail: detail) || "You can't make that out."
          app.send_look(viewer, target, text)
          return text
        end
        lines = ["{bwhite}#{target.name}{x}"]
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
