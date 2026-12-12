# frozen_string_literal: true

module YamiMUD
  module Presentation
    # What one viewer's output looks like (1.0.0): their theme, width,
    # character set, screen-reader mode and level of detail, from their
    # preferences and what their client reported.
    Style = Struct.new(:theme, :width, :unicode, :screen_reader, :detail, :page, keyword_init: true) do
      def compact? = detail == "compact"
      def detailed? = detail == "detailed"
    end

    # Builds text for one viewer (1.0.0): headers, tables, lists, name/value
    # pairs, bars, dividers, messages, wrapping and pages. Every command
    # that lays out output uses this, so all of it follows the viewer's
    # theme, width, character set and screen reader, and nothing is
    # formatted twice. Widths are measured without colour tags.
    #
    #   f = engine.presentation.format_for(ctx.session || ctx.actor)
    #   ctx.reply(f.lines(f.header("Inventory"), f.table(rows, headers: %w[Item Qty], align: %i[l r])))
    class Format
      # A viewer-less formatter: the default theme, ASCII, wide (for text
      # that is not for one viewer: logs, reports, the Studio).
      def self.plain(width: 1000) = new(Style.new(theme: Theme::DEFAULT, width: width, unicode: false, screen_reader: false,
                                                  detail: "standard", page: 0))

      UNICODE = { rule: "─", bar_full: "█", bar_empty: "░", bullet: "•", yes: "✔", no: "✘", warn: "!", more: "…" }.freeze
      ASCII = { rule: "-", bar_full: "#", bar_empty: "-", bullet: "*", yes: "+", no: "x", warn: "!", more: "..." }.freeze

      attr_reader :style

      def initialize(style)
        @style = style
        @glyph = style.unicode ? UNICODE : ASCII
      end

      def width = style.width
      def sr? = style.screen_reader

      # Text in a role's colour (no colour in the plain theme or for screen
      # readers' bars and frames, which are words instead).
      def c(role, text)
        tag = style.theme[role.to_s].to_s
        tag.empty? ? text.to_s : "#{tag}#{text}{x}"
      end

      # -- measuring ------------------------------------------------------------------------------------

      def visible(text) = ANSI.visible_length(text.to_s)

      def pad(text, n, align = :l)
        gap = [n - visible(text), 0].max
        case align
        when :r then (" " * gap) + text.to_s
        when :c then (" " * (gap / 2)) + text.to_s + (" " * (gap - (gap / 2)))
        else text.to_s + (" " * gap)
        end
      end

      # Cuts text to n visible characters, keeping its colour tags.
      def truncate(text, n)
        text = text.to_s
        return text if visible(text) <= n
        return text[0, n] if n <= @glyph[:more].length

        keep = n - @glyph[:more].length
        out = +""
        seen = 0
        pos = 0
        while pos < text.length && seen < keep
          if (m = ANSI::TAG.match(text, pos)) && m.begin(0) == pos
            out << m[0]
            seen += 1 if m[0] == "{{"
            pos = m.end(0)
          else
            out << text[pos]
            seen += 1
            pos += 1
          end
        end
        "#{out}#{@glyph[:more]}{x}"
      end

      # Word-wraps to the width (or n), keeping colour tags with their words.
      def wrap(text, n = width, indent: 0)
        n = [n - indent, 10].max
        text.to_s.split("\n", -1).flat_map do |para|
          next [""] if para.strip.empty?
          next [para] if para.start_with?("  ") # (indented: laid out by its author)

          lines = []
          line = +""
          para.split(/ +/).each do |word|
            if line.empty?
              line = word.dup
            elsif visible(line) + 1 + visible(word) <= n
              line << " " << word
            else
              lines << line
              line = word.dup
            end
          end
          lines << line
          lines
        end.map { |l| (" " * indent) + l }.join("\n")
      end

      # -- blocks ------------------------------------------------------------------------------------

      # Parts joined by lines; nil parts are left out, "" is a blank line
      # (never two in a row, none at either end).
      def lines(*parts)
        out = []
        parts.flatten.compact.each do |p|
          p = p.to_s
          next if p.empty? && (out.empty? || out.last.empty?)

          out << p
        end
        out.pop while out.last&.empty?
        out.join("\n")
      end

      # A screen's title, with optional text at the right.
      def header(title, right = nil)
        return [title, right].compact.join(": ") if sr?

        left = " #{c(:heading, title)} "
        rt = right ? " #{c(:dim, right)} " : ""
        fill = [width - visible(left) - visible(rt) - 2, 2].max
        rule = @glyph[:rule]
        "#{c(:border, rule * 2)}#{left}#{c(:border, rule * fill)}#{rt}"
      end

      def subheader(title) = sr? ? "#{title}:" : c(:subheading, title)

      def divider = sr? ? "" : c(:border, @glyph[:rule] * width)

      # Name/value pairs, names aligned. [["Level", 3], ["Class", "none"]]
      def kv(pairs, indent: 2)
        pairs = pairs.reject { |_, v| v.nil? }
        return "" if pairs.empty?
        return pairs.map { |k, v| "#{k}: #{ANSI.strip(v.to_s)}" }.join("\n") if sr?

        w = pairs.map { |k, _| visible(k) }.max + 1
        pairs.map { |k, v| "#{' ' * indent}#{pad(c(:label, "#{k}:"), w)} #{c(:value, v)}" }.join("\n")
      end

      def list(items, indent: 2, bullet: true)
        items.map { |i| sr? || !bullet ? "#{' ' * indent}#{i}" : "#{' ' * indent}#{c(:dim, @glyph[:bullet])} #{i}" }.join("\n")
      end

      # Rows in aligned columns. align: per column :l, :r or :c. The widest
      # column gives way when the table is wider than the screen.
      # wrap: the last column wraps onto further lines (under itself) rather
      # than being cut short. min: least widths, to line up several tables.
      # rule: a line under the headers.
      def table(rows, headers: nil, align: [], indent: 2, gap: 2, wrap: true, min: [], rule: false)
        rows = rows.map { |r| r.map(&:to_s) }
        return "" if rows.empty? && headers.nil?

        if sr?
          return rows.map { |r| headers ? r.each_with_index.map { |v, i| "#{headers[i]}: #{ANSI.strip(v)}" }.join(", ") : r.map { |v| ANSI.strip(v) }.join(", ") }.join("\n")
        end

        cols = [rows.map(&:size).max || 0, headers&.size || 0].max
        widths = (0...cols).map { |i| [([headers&.[](i)] + rows.map { |r| r[i] }).compact.map { |v| visible(v) }.max || 0, min[i].to_i].max }
        room = width - indent - (gap * [cols - 1, 0].max)
        last = cols - 1
        wrapping = wrap && cols > 1 && (align[last] || :l) == :l
        if wrapping && widths.sum > room
          widths[last] = [room - widths[0...last].sum, [widths[last], 20].min].max
        end
        while widths.sum > room && widths.max > 8
          i = widths.index(widths.max)
          widths[i] -= 1
        end
        fmt = lambda do |cells, role = nil|
          if wrapping && role.nil? && visible(cells[last].to_s) > widths[last]
            first, *more = wrap(cells[last].to_s, widths[last]).split("\n")
            head = fmt.(cells[0...last] + [first])
            lead = " " * (widths[0...last].sum + (gap * last))
            next ([head] + more.map { |m| "#{' ' * indent}#{lead}#{m}" }).join("\n")
          end
          (0...cols).map do |i|
            v = truncate(cells[i].to_s, widths[i])
            v = c(role, v) if role
            pad(v, widths[i], align[i] || :l)
          end.join(" " * gap).rstrip
        end
        out = []
        out << (" " * indent) + fmt.(headers, :label) if headers
        out << (" " * indent) + widths.map { |w| c(:border, @glyph[:rule] * w) }.join(" " * gap) if headers && rule
        rows.each { |r| out << (" " * indent) + fmt.(r) }
        out.join("\n")
      end

      # A bar for value of max: green, yellow or red by fullness. For screen
      # readers, words: "45 of 100 (45%)".
      def bar(value, max, size: 10, label: nil)
        max = max.to_f
        pct = max.positive? ? (value.to_f / max).clamp(0.0, 1.0) : 0.0
        text = "#{fmt_num(value)}/#{fmt_num(max)}"
        return "#{label ? "#{label} " : ''}#{fmt_num(value)} of #{fmt_num(max)} (#{(pct * 100).round}%)" if sr?

        full = (pct * size).round
        role = pct >= 0.66 ? :good : (pct >= 0.33 ? :warn : :bad)
        bar = c(role, @glyph[:bar_full] * full) + c(:dim, @glyph[:bar_empty] * (size - full))
        "#{label ? "#{c(:label, label)} " : ''}#{bar} #{text}"
      end

      def percent(value, max) = max.to_f.positive? ? (value.to_f * 100 / max.to_f).round : 0

      # A yes/no indicator: ✔/✘ (+/x in ASCII, "yes"/"no" for screen readers).
      def status(ok, text = nil)
        mark = if sr? then ok ? "yes" : "no"
               else c(ok ? :good : :bad, ok ? @glyph[:yes] : @glyph[:no])
               end
        text ? "#{mark} #{text}" : mark
      end

      def success(text) = sr? ? "Done: #{text}" : "#{c(:good, @glyph[:yes])} #{text}"
      def warning(text) = sr? ? "Warning: #{text}" : "#{c(:warn, @glyph[:warn])} #{c(:warn, text)}"
      def error(text) = sr? ? "Error: #{text}" : "#{c(:bad, @glyph[:no])} #{c(:bad, text)}"
      def hint(text) = sr? ? text : c(:dim, text)
      def command(text) = c(:link, text)

      # Long text in pages of the viewer's page length (one page if off).
      def pages(text)
        n = style.page.to_i
        all = text.to_s.split("\n", -1)
        return [text.to_s] if n <= 0 || all.size <= n

        all.each_slice(n).map { |s| s.join("\n") }
      end

      def fmt_num(v)
        f = v.to_f
        f == f.round ? f.round.to_s : format("%.1f", f)
      end
    end
  end
end
