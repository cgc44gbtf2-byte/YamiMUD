# frozen_string_literal: true

module YamiMUD
  module Commands
    # Text rendering helpers shared by commands.
    module Views
      module_function

      def room(room, viewer, builder: false)
        return "You are floating in nothingness." unless room

        lines = []
        world = room.world
        if !builder && world&.environment&.dark_for?(room, viewer)
          return "{dim}It is too dark to see.{x}\n#{exits(room, false, viewer)}"
        end

        title = "{bcyan}#{room.name}{x}"
        title += " {dim}[#{room.id}]{x}" if builder
        lines << title
        lines << room.description unless room.description.empty?
        if world&.environment && (sky = world.environment.sky_line(room))
          lines << "{dim}#{sky}{x}"
        end
        lines << exits(room, builder, viewer)
        grouped(room.items).each { |name, n| lines << "  #{name}#{n > 1 ? " (x#{n})" : ''}" }
        room.actors.each do |a|
          next if a.equal?(viewer)

          tag = a.is_a?(Character) && a.linkdead? ? " {dim}(link-dead){x}" : ""
          color = a.is_a?(Mobile) ? "{yellow}" : "{bwhite}"
          lines << "#{color}#{a.name} is here.{x}#{tag}"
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

      def grouped(items) = items.group_by(&:name).map { |name, list| [name, list.size] }

      def inventory(actor)
        return "You are carrying nothing." if actor.contents.empty?

        (["You are carrying:"] + grouped(actor.items).map { |n, c| "  #{n}#{c > 1 ? " (x#{c})" : ''}" }).join("\n")
      end

      def entity(target, viewer)
        lines = ["{bwhite}#{target.name}{x}"]
        lines << (target.description.empty? ? "You see nothing special." : target.description)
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

      def table(rows, headers)
        widths = headers.each_index.map { |i| ([headers[i]] + rows.map { |r| r[i].to_s }).map(&:length).max }
        fmt = ->(r) { r.each_with_index.map { |c, i| c.to_s.ljust(widths[i]) }.join("  ").rstrip }
        ([fmt.(headers), widths.map { |w| "-" * w }.join("  ")] + rows.map(&fmt)).join("\n")
      end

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
