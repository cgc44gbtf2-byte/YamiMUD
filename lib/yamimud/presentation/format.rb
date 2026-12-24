# frozen_string_literal: true

module YamiMUD
  module Presentation
    # What one viewer's output looks like (1.0.0): their theme, width,
    # character set, screen-reader mode and level of detail, from their
    # preferences and what their client reported.
    # (1.0.0) options: the player's display choices that aren't the theme's
    # (bars, notices, slots, room, hud, map), each "theme" or a value.
    Style = Struct.new(:theme, :width, :unicode, :screen_reader, :detail, :page, :options, keyword_init: true) do
      def compact? = detail == "compact"
      def detailed? = detail == "detailed"
      def option(k) = (options || {})[k.to_s]
      # A layout choice: the player's, else the theme's, else the default.
      def look(k)
        v = option(k)
        return v if v && v != "theme"

        (theme || {})["style.#{k}"] || Theme::STYLE.dig(k.to_s, :default)
      end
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

      UNICODE = { rule: "─", bar_full: "█", bar_empty: "░", bullet: "•", yes: "✔", no: "✘", warn: "!", more: "…", up: "▲", down: "▼" }.freeze
      ASCII = { rule: "-", bar_full: "#", bar_empty: "-", bullet: "*", yes: "+", no: "x", warn: "!", more: "...", up: "^", down: "v" }.freeze

      # (1.0.0) Theme styles: frames, bars.
      BORDERS = {
        "single" => { h: "─", v: "│", tl: "┌", tr: "┐", bl: "└", br: "┘" },
        "double" => { h: "═", v: "║", tl: "╔", tr: "╗", bl: "╚", br: "╝" },
        "heavy" => { h: "━", v: "┃", tl: "┏", tr: "┓", bl: "┗", br: "┛" },
        "ascii" => { h: "-", v: "|", tl: "+", tr: "+", bl: "+", br: "+" },
        "none" => { h: " ", v: " ", tl: " ", tr: " ", bl: " ", br: " " }
      }.freeze
      TEES = { "single" => %w[├ ┤], "double" => %w[╠ ╣], "heavy" => %w[┣ ┫], "ascii" => %w[+ +] }.freeze
      BARS = { "blocks" => %w[█ ░], "shades" => %w[▓ ░], "dots" => %w[● ○], "ascii" => %w[# -], "brackets" => ["=", " "] }.freeze
      NOTICES = { "symbols" => nil, "words" => { yes: "Done:", warn: "Warning:", no: "Error:", info: "Note:" },
                  "brackets" => { yes: "[ok]", warn: "[!]", no: "[x]", info: "[i]" } }.freeze

      attr_reader :style

      def initialize(style)
        @style = style
        @glyph = style.unicode ? UNICODE : ASCII
        border = style.look("border")
        border = "ascii" if !style.unicode && border != "none"
        @box = BORDERS[border] || BORDERS["single"]
        @border = BORDERS.key?(border) ? border : "single"
        @glyph = @glyph.merge(rule: @box[:h]) if border != "single" || !style.unicode
        bars = style.look("bars")
        bars = "ascii" if !style.unicode && %w[blocks shades dots].include?(bars)
        @bars = bars
        @bar_chars = BARS[bars] || BARS["blocks"]
        @notice = NOTICES[style.look("notices")]
        @gap = { "compact" => 1, "relaxed" => 3 }.fetch(style.look("spacing"), 2)
      end

      def separator = style.look("separator")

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
      def cw(ch) = ANSI.char_width(ch)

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
        return "" if n <= 0

        # (1.0.0) too narrow for the ellipsis: cut to n columns, tags kept whole
        more = n <= visible(@glyph[:more]) ? "" : @glyph[:more]
        keep = n - visible(more)
        out = +""
        seen = 0
        pos = 0
        while pos < text.length && seen < keep
          if (m = ANSI::TAG.match(text, pos)) && m.begin(0) == pos
            out << m[0]
            seen += 1 if m[0] == "{{"
            pos = m.end(0)
          else
            w = cw(text[pos])
            break if seen + w > keep # (a wide character that wouldn't fit)

            out << text[pos]
            seen += w
            pos += 1
          end
        end
        "#{out}#{more}{x}"
      end

      # (1.0.0) Every line at most n columns: lines that fit are left as they
      # are (tables, frames, maps); longer ones wrap under their own indent,
      # continuing two columns further in; a word too long is broken.
      def fit(text, n = width)
        n = [n, 1].max
        text.to_s.split("\n", -1).flat_map do |line|
          next [line] if visible(line) <= n

          lead = line[/\A */].size
          lead = 0 if lead + 4 > n
          body = line[lead..].lstrip
          first, *rest = wrap(body, n - lead).split("\n")
          more = [n - lead - 2, 1].max
          rest = rest.join(" ").then { |r| r.empty? ? [] : wrap(r, more).split("\n") }
          [(" " * lead) + first.to_s, *rest.map { |r| (" " * (n - more)) + r }]
        end.join("\n")
      end

      # Word-wraps to the width (or n), keeping colour tags with their words.
      # (1.0.0) Lines are never wider than n (at least one column): the
      # old floor of 10 let a narrow column wrap wider than itself.
      def wrap(text, n = width, indent: 0)
        n = [n - indent, 1].max
        text.to_s.split("\n", -1).flat_map do |para|
          next [""] if para.strip.empty?
          next [para] if para.start_with?("  ") # (indented: laid out by its author)

          lines = []
          line = +""
          words(para).flat_map { |w| visible(w) > n ? hard_break(w, n) : [w] }.each do |word|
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

      # A paragraph's words, split at spaces. (1.0.17) A link
      # ({send:help combat}Combat basics{/send}) is one word, spaces and
      # all: cut, its tag would show as text.
      LINK_WORD = %r{(?:\{send:[^{}\n]*\}.*?\{/send\}|[^ ])+}
      def words(para) = para.include?("{send:") ? para.scan(LINK_WORD) : para.split(/ +/)

      # A word wider than the line, cut into pieces that fit (long URLs, CJK
      # text without spaces); colour tags stay whole.
      def hard_break(word, n)
        pieces = []
        cur = +""
        w = 0
        pos = 0
        while pos < word.length
          if (m = ANSI::TAG.match(word, pos)) && m.begin(0) == pos
            cur << m[0]
            pos = m.end(0)
            next
          end
          chw = cw(word[pos])
          if w + chw > n && w.positive?
            pieces << cur
            cur = +""
            w = 0
          end
          cur << word[pos]
          w += chw
          pos += 1
        end
        pieces << cur unless cur.empty?
        pieces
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
      # (1.0.0) Drawn as the theme says: rule (a title in a rule), box (a
      # framed title), underline, bracket ([ Title ]) or plain.
      def header(title, right = nil)
        return [title, right].compact.join(": ") if sr?

        # (1.0.0) never wider than the screen: the right-hand text goes
        # first, then the title is shortened
        right = nil if right && visible(title) + visible(right) + 8 > width
        title = truncate(title, [width - 8, 1].max)

        rule = @glyph[:rule]
        none = style.look("border") == "none"
        case style.look("header")
        when "box"
          inner = width - 2
          rt = right ? c(:dim, right) : ""
          body = " #{c(:heading, title)}"
          space = [inner - visible(body) - visible(rt) - 1, 1].max
          return [c(:border, @box[:tl] + (@box[:h] * inner) + @box[:tr]),
                  "#{c(:border, @box[:v])}#{body}#{' ' * space}#{rt} #{c(:border, @box[:v])}",
                  c(:border, @box[:bl] + (@box[:h] * inner) + @box[:br])].join("\n")
        when "underline"
          top = right ? "#{c(:heading, title)}  #{c(:dim, right)}" : c(:heading, title)
          return none ? top : "#{top}\n#{c(:border, rule * [visible(top), width].min)}"
        when "bracket"
          return "#{c(:border, '[')} #{c(:heading, title)} #{c(:border, ']')}#{right ? "  #{c(:dim, right)}" : ''}"
        when "plain"
          return right ? "#{c(:heading, title)}  #{c(:dim, right)}" : c(:heading, title)
        end
        left = " #{c(:heading, title)} "
        rt = right ? " #{c(:dim, right)} " : ""
        return "#{left.strip}#{right ? "  #{c(:dim, right)}" : ''}" if none

        fill = [width - visible(left) - visible(rt) - 2, 2].max
        "#{c(:border, rule * 2)}#{left}#{c(:border, rule * fill)}#{rt}"
      end

      def subheader(title) = sr? ? "#{title}:" : c(:subheading, title)

      def divider = sr? || style.look("border") == "none" ? "" : c(:border, @glyph[:rule] * width)

      # Name/value pairs, names aligned. [["Level", 3], ["Class", "none"]]
      def kv(pairs, indent: 2)
        pairs = pairs.reject { |_, v| v.nil? }
        return "" if pairs.empty?
        return pairs.map { |k, v| "#{k}: #{ANSI.strip(v.to_s)}" }.join("\n") if sr?

        w = pairs.map { |k, _| visible(k) }.max + 1
        # (1.0.0) long names give way on narrow screens; values wrap under themselves
        w = [w, [width / 3, 4].max].min
        room = width - indent - w - 1
        pairs.map do |k, v|
          # (1.0.12) a label too long for the column takes a line of its
          # own, its value under it: never cut short ("Damage receiv…")
          if visible("#{k}:") > w
            sub = indent + 2
            val = wrap(c(:value, v).to_s, [width - sub, 10].max).split("\n").map { |m| "#{' ' * sub}#{m}" }
            next ["#{' ' * indent}#{c(:label, "#{k}:")}", *val].join("\n")
          end

          label = pad(c(:label, "#{k}:"), w)
          val = c(:value, v)
          next "#{' ' * indent}#{label} #{val}" if visible(val) <= room || room < 6

          first, *more = wrap(val.to_s, room).split("\n")
          ["#{' ' * indent}#{label} #{first}", *more.map { |m| "#{' ' * (indent + w + 1)}#{m}" }].join("\n")
        end.join("\n")
      end

      def list(items, indent: 2, bullet: true)
        items.map { |i| sr? || !bullet ? "#{' ' * indent}#{i}" : "#{' ' * indent}#{c(:dim, @glyph[:bullet])} #{i}" }.join("\n")
      end

      # Rows in aligned columns. align: per column :l, :r or :c. The widest
      # column gives way when the table is wider than the screen.
      # wrap: the last column wraps onto further lines (under itself) rather
      # than being cut short. min: least widths, to line up several tables.
      # rule: a line under the headers.
      def table(rows, headers: nil, align: [], indent: 2, gap: nil, wrap: true, min: [], rule: nil)
        gap ||= @gap
        rule = style.look("table_rule") == "on" if rule.nil?
        rule = false if style.look("border") == "none"
        rows = rows.map { |r| r.map(&:to_s) }
        return "" if rows.empty? && headers.nil?

        if sr?
          return rows.map { |r| headers ? r.each_with_index.map { |v, i| "#{headers[i]}: #{ANSI.strip(v)}" }.join(", ") : r.map { |v| ANSI.strip(v) }.join(", ") }.join("\n")
        end

        cols = [rows.map(&:size).max || 0, headers&.size || 0].max
        indent = [indent, [width - 10, 0].max].min
        widths = (0...cols).map { |i| [([headers&.[](i)] + rows.map { |r| r[i] }).compact.map { |v| visible(v) }.max || 0, min[i].to_i].max }
        room = width - indent - (gap * [cols - 1, 0].max)
        last = cols - 1
        wrapping = wrap && cols > 1 && (align[last] || :l) == :l
        if wrapping && widths.sum > room
          widths[last] = [room - widths[0...last].sum, [widths[last], 20].min].max
        end
        while widths.sum > room && widths.max > TABLE_MIN
          i = widths.index(widths.max)
          widths[i] -= 1
        end
        # (1.0.0) columns that still don't fit: each row stacked instead
        return stacked(rows, headers, indent) if widths.sum > room || room < cols

        fmt = lambda do |cells, role = nil|
          if wrapping && role.nil? && visible(cells[last].to_s) > widths[last]
            # (1.0.0) wrapped to the column's own width (never wider), so the
            # first piece always fits and this recursion ends at once
            first, *more = wrap(cells[last].to_s, widths[last]).split("\n").map { |m| truncate(m, widths[last]) }
            head = fmt.(cells[0...last] + [first.to_s])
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

      TABLE_MIN = 8

      # (1.0.0) A table too wide for the screen, one row at a time: its first
      # cell on a line, then the others on one line under it as
      # "Heading: value" separated by dots, wrapped to the width. A row
      # with only one cell filled in (a category's title) is that cell alone.
      def stacked(rows, headers, indent)
        lead = [indent, 2].min
        dot = "\u00A0#{hint(style.unicode ? '·' : '-')} " # (the dot stays with the word before it)
        rows.flat_map do |r|
          filled = r.each_index.reject { |i| ANSI.strip(r[i].to_s).strip.empty? }
          next [fit("#{' ' * lead}#{r[filled.first].to_s.strip}")] if filled.size == 1
          next [] if filled.empty?

          first = r[0].to_s.strip
          rest = filled.reject(&:zero?).map do |i|
            h = ANSI.strip(headers&.[](i).to_s).strip
            "#{h.empty? ? '' : "#{c(:label, "#{h}:")} "}#{r[i].to_s.strip}"
          end
          [*(first.empty? ? [] : [fit("#{' ' * lead}#{first}")]), fit("#{' ' * (lead + 2)}#{rest.join(dot)}")]
        end.join("\n")
      end

      # A bar for value of max: green, yellow or red by fullness. For screen
      # readers, words: "45 of 100 (45%)".
      def bar(value, max, size: 10, label: nil, role: nil)
        max = max.to_f
        pct = max.positive? ? (value.to_f / max).clamp(0.0, 1.0) : 0.0
        text = "#{fmt_num(value)}/#{fmt_num(max)}"
        return "#{label ? "#{label} " : ''}#{fmt_num(value)} of #{fmt_num(max)} (#{(pct * 100).round}%)" if sr?

        size = bar_size(size, visible(text) + (label ? visible(label) + 1 : 0) + 1)
        full = (pct * size).round
        role ||= pct >= 0.66 ? :good : (pct >= 0.33 ? :warn : :bad)
        "#{label ? "#{c(:label, label)} " : ''}#{bar_cells(full, size, role)} #{text}"
      end

      # (1.0.0) A bar shrinks so it and its numbers fit the screen (at least 3 cells).
      def bar_size(size, beside)
        frame = @bars == "brackets" ? 2 : 0
        [[size, width - beside - frame - 2].min, 3].max
      end

      # The bar's cells in the theme's (or player's) bar style.
      def bar_cells(full, size, role)
        on, off = @bar_chars
        cells = c(role, on * full) + c(:dim, off * (size - full))
        @bars == "brackets" ? "#{c(:border, '[')}#{cells}#{c(:border, ']')}" : cells
      end

      # (1.0.0) Progress toward something: "to Steel: ███░ 38.3/45".
      def progress(value, goal, label: nil, size: 10, role: :good)
        return "#{label ? "#{label}: " : ''}#{fmt_num(value)} of #{fmt_num(goal)}" if sr?

        pct = goal.to_f.positive? ? (value.to_f / goal.to_f).clamp(0.0, 1.0) : 1.0
        size = bar_size(size, visible("#{fmt_num(value)}/#{fmt_num(goal)}") + (label ? visible(label) + 2 : 0) + 1)
        "#{label ? "#{c(:label, "#{label}:")} " : ''}#{bar_cells((pct * size).round, size, role)} #{fmt_num(value)}/#{fmt_num(goal)}"
      end

      def percent(value, max) = max.to_f.positive? ? (value.to_f * 100 / max.to_f).round : 0

      # A yes/no indicator: ✔/✘ (+/x in ASCII, "yes"/"no" for screen readers).
      def status(ok, text = nil)
        mark = if sr? then ok ? "yes" : "no"
               else c(ok ? :good : :bad, ok ? @glyph[:yes] : @glyph[:no])
               end
        text ? "#{mark} #{text}" : mark
      end

      def success(text) = sr? ? "Done: #{text}" : "#{c(:good, mark(:yes))} #{text}"
      def warning(text) = sr? ? "Warning: #{text}" : "#{c(:warn, mark(:warn))} #{c(:warn, text)}"
      def error(text) = sr? ? "Error: #{text}" : "#{c(:error, mark(:no))} #{c(:error, text)}"
      def info(text) = sr? ? "Note: #{text}" : "#{c(:info, mark(:info))} #{text}"
      def hint(text) = sr? ? text : fit(c(:dim, text))
      def command(text) = c(:command, text)

      # (1.0.0) A notification: :success, :warning, :error or :info.
      def notice(kind, text)
        case kind.to_sym
        when :success, :ok then success(text)
        when :warning, :warn then warning(text)
        when :error then error(text)
        else info(text)
        end
      end

      def mark(kind)
        return @notice[kind] if @notice

        { yes: @glyph[:yes], warn: @glyph[:warn], no: @glyph[:no], info: style.unicode ? "ℹ" : "i" }[kind]
      end

      # -- (1.0.0) more components ---------------------------------------------------------------------

      # A titled section, or nothing at all when it has nothing to show
      # (screens show only what is relevant).
      def section(title, body)
        body = Array(body).compact.map(&:to_s).reject(&:empty?)
        return nil if body.empty?

        lines(subheader(title), *body)
      end

      # Categorized lists: {"Weapons" => [...], "Armor" => [...]}; empty
      # categories are left out.
      def sections(groups, bullet: false)
        lines(*groups.filter_map { |t, items| section(t, items.empty? ? nil : list(Array(items), bullet: bullet)) }.flat_map { |x| [x, ""] })
      end

      # (1.0.0) A card: one thing (an item, a companion) in a frame. head is
      # its top lines; blocks are its parts, each [title or nil, rows]. A
      # row is a line of text, [left, right] (right aligned: a name and its
      # value) or [:table, rows, headers] (first column left, others right).
      # Parts are divided by rules. Frames follow the theme's border (none:
      # no frame, blank lines between parts); screen readers get plain
      # labelled lines. At most max columns wide, never wider than the screen.
      def card(head, blocks, max: 64)
        head = Array(head).compact
        blocks = blocks.compact.map { |t, rows| [t, Array(rows).compact] }.reject { |_, rows| rows.empty? }
        return card_plain(head, blocks) if sr?

        framed = style.look("border") != "none"
        w = [[width, max].min, 12].max
        inner = framed ? w - 4 : w
        body = ->(rows) { rows.flat_map { |r| card_row(r, inner) } }
        parts = [body.(head)]
        blocks.each { |t, rows| parts << ((t ? [c(:subheading, t)] : []) + body.(rows)) }
        parts.reject!(&:empty?)
        return parts.map { |p| p.join("\n") }.join("\n\n") unless framed

        b = @box
        edge = ->(l, r) { c(:border, l + (b[:h] * (w - 2)) + r) }
        tl, tr = TEES[@border] || TEES["ascii"]
        rule = c(:border, tl + (b[:h] * (w - 2)) + tr)
        out = [edge.(b[:tl], b[:tr])]
        parts.each_with_index do |p, i|
          out << rule if i.positive?
          p.each { |l| out << "#{c(:border, b[:v])} #{pad(l, inner)} #{c(:border, b[:v])}" }
        end
        out << edge.(b[:bl], b[:br])
        out.join("\n")
      end

      def card_row(row, inner)
        case row
        when String then fit(row, inner).split("\n").map { |l| truncate(l, inner) } # (indented lines wrap under themselves, never cut)
        when Array
          return card_table(row[1], row[2], inner) if row.first == :table

          left, right = row.map(&:to_s)
          return wrap(left, inner).split("\n") if right.empty?
          return ["#{left}#{' ' * (inner - visible(left) - visible(right))}#{right}"] if visible(left) + 2 + visible(right) <= inner

          wrap(left, inner).split("\n") + [pad(truncate(right, inner), inner, :r)]
        else []
        end
      end

      # A table in a card: when it is wider than the card, each column
      # becomes a line of its own ("Slash: damage 5-11, interval 2").
      def card_table(rows, headers, inner)
        cols = ([headers] + rows).map(&:size).max
        ws = (0...cols).map { |i| ([headers] + rows).map { |r| visible(r[i].to_s) }.max }
        gap = 3
        if ws.sum + (gap * (cols - 1)) <= inner
          ws[0] += inner - ws.sum - (gap * (cols - 1))
          fmt = ->(r, role) { (0...cols).map { |i| pad(role && i.positive? ? c(role, r[i].to_s) : r[i].to_s, ws[i], i.zero? ? :l : :r) }.join(" " * gap) }
          return [fmt.(headers, :label), c(:border, @glyph[:rule] * inner), *rows.map { |r| fmt.(r, nil) }]
        end
        (1...cols).flat_map do |i|
          wrap("#{c(:label, "#{headers[i]}:")} #{rows.filter_map { |r| "#{r[0].to_s.downcase} #{r[i]}" unless r[i].to_s.empty? }.join(', ')}", inner).split("\n")
        end
      end

      # The card for screen readers: no frame or alignment, each part titled.
      def card_plain(head, blocks)
        line = lambda do |r|
          case r
          when String then r
          when Array
            next r[1].map { |x| "#{x[0]}: #{x.drop(1).each_with_index.map { |v, i| "#{r[2][i + 1]} #{v}" }.join(', ')}" } if r.first == :table

            r[1].to_s.empty? ? r[0].to_s : "#{r[0]}: #{r[1]}"
          end
        end
        out = head.flat_map { |r| line.(r) }
        blocks.each { |t, rows| out += ["", *(t ? ["#{t}:"] : []), *rows.flat_map { |r| line.(r) }] }
        lines(*out)
      end

      # A signed amount in the positive or negative colour: "+2.5", "-1".
      def signed(n, unit = "")
        v = n.to_f
        text = "#{v.negative? ? '-' : '+'}#{fmt_num(v.abs)}#{unit}"
        return text if sr?

        c(v.negative? ? :negative : (v.zero? ? :dim : :positive), text)
      end

      # Text in a tier's colour (0 lowest .. 6 highest): rarity, ranks.
      def tier(text, n) = c("tier_#{n.to_i.clamp(0, Theme::TIERS - 1)}", text)

      # A ladder position as a tier: the i-th of n ranks.
      def tier_of(i, n)
        return 0 if n.to_i <= 1

        ((i.to_f / (n - 1)) * (Theme::TIERS - 1)).round.clamp(0, Theme::TIERS - 1)
      end

      # A comparison: [[label, current, other], ...] with the difference.
      # Numbers compare; anything else is shown side by side.
      def compare(rows, headers: %w[Current Other], higher: :better)
        out = rows.map do |label, a, b|
          na = Float(a.to_s, exception: false)
          nb = Float(b.to_s, exception: false)
          diff = ""
          if na && nb && (nb - na).abs > 1e-9
            d = nb - na
            better = higher == :worse ? d.negative? : d.positive?
            text = "#{d.negative? ? '-' : '+'}#{fmt_num(d.abs)}"
            diff = sr? ? "#{text} (#{better ? 'better' : 'worse'})" : c(better ? :positive : :negative, text)
          end
          [label, a.to_s, b.to_s, diff]
        end
        table(out, headers: ["", *headers, "Change"], align: %i[l r r r])
      end

      # Commands worth trying: "Try: look, inventory".
      def suggest(commands, lead: "Try")
        list = Array(commands).map { |x| command(x) }
        return nil if list.empty?

        fit("#{hint("#{lead}:")} #{list.join(hint(', '))}")
      end

      # One page of a long list: [items on the page, "Page 2 of 5 · 'more' for the next"].
      def paginate(items, page: 1, per: 20, more: nil)
        per = [per.to_i, 1].max
        total = [(items.size + per - 1) / per, 1].max
        page = page.to_i.clamp(1, total)
        slice = items[((page - 1) * per), per] || []
        foot = total > 1 ? hint("Page #{page} of #{total}#{more && page < total ? " #{separator.strip} #{more}" : ''}") : nil
        [slice, foot]
      end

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
