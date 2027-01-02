# frozen_string_literal: true

require "cgi"

module YamiMUD
  module Presentation
    # Text with colour tags as HTML (1.0.0): the Studio's live previews
    # show exactly what a truecolor client would. Tags are rendered by ANSI
    # first, so the result matches the game, then SGR codes become spans.
    module HTML
      SGR = /\e\[([0-9;]*)m/

      module_function

      # mode: :truecolor, or :mono for themes without colour (as the
      # game sends them): previews show what players get.
      def from_tags(text, mode: :truecolor, palette: nil) = from_ansi(ANSI.render(text.to_s, mode: mode, palette: palette))

      # The mode a format's theme renders in: :mono when its style says
      # colour none (monochrome), otherwise full colour.
      def mode_for(f) = theme_in(f)["style.colour"] == "none" ? :mono : :truecolor

      # What the plain colours look like in a format's theme (1.1.3).
      def palette_for(f) = theme_in(f)["palette"]

      def theme_in(f)
        theme = f.respond_to?(:style) && f.style.respond_to?(:theme) ? f.style.theme : nil
        theme.is_a?(Hash) ? theme : {}
      end

      def from_ansi(text)
        segments_of(text).map { |t, css| css ? %(<span style="#{css}">#{CGI.escapeHTML(t)}</span>) : CGI.escapeHTML(t) }.join
      end

      # [[text, css or nil], ...]: for pages that build their own nodes (the
      # Studio never inserts HTML).
      def segments(text, mode: :truecolor, palette: nil) = segments_of(ANSI.render(text.to_s, mode: mode, palette: palette))

      def segments_of(ansi)
        st = { fg: nil, bg: nil, bold: false, dim: false, under: false }
        out = []
        ansi.to_s.split(SGR, -1).each_with_index do |part, i|
          if i.odd?
            apply(st, part)
          elsif !part.empty?
            css = style(st)
            if out.last && out.last[1] == css
              out.last[0] += part
            else
              out << [+part, css]
            end
          end
        end
        out
      end

      def style(st)
        css = []
        fg = st[:fg]
        fg = brighten(fg) if st[:bold] && fg.is_a?(Integer) && fg < 8
        css << "color:#{css_colour(fg)}" if fg
        css << "background:#{css_colour(st[:bg])}" if st[:bg]
        css << "font-weight:bold" if st[:bold]
        css << "opacity:0.66" if st[:dim]
        css << "text-decoration:underline" if st[:under]
        css.empty? ? nil : css.join(";")
      end

      def brighten(n) = n + 8

      def css_colour(c)
        rgb = c.is_a?(Array) ? c : ANSI.xterm_to_rgb(c)
        format("#%02x%02x%02x", *rgb)
      end

      def apply(st, codes)
        list = codes.split(";").map(&:to_i)
        list = [0] if list.empty?
        until list.empty?
          c = list.shift
          case c
          when 0 then st.merge!(fg: nil, bg: nil, bold: false, dim: false, under: false)
          when 1 then st[:bold] = true
          when 2 then st[:dim] = true
          when 4 then st[:under] = true
          when 22 then st[:bold] = st[:dim] = false
          when 24 then st[:under] = false
          when 30..37 then st[:fg] = c - 30
          when 39 then st[:fg] = nil
          when 40..47 then st[:bg] = c - 40
          when 49 then st[:bg] = nil
          when 90..97 then st[:fg] = c - 82
          when 100..107 then st[:bg] = c - 92
          when 38, 48
            key = c == 38 ? :fg : :bg
            mode = list.shift
            st[key] = mode == 5 ? list.shift.to_i : list.shift(3).map(&:to_i)
          end
        end
      end
    end
  end
end
