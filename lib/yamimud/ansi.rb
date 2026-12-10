# frozen_string_literal: true

module YamiMUD
  # Colour and link markup.
  #
  # Text uses brace tags, rendered per client capability:
  #
  #   {red} {green} ... {bred} {bgreen} ...   16 standard/bright colours
  #   {bg_red} ...                             backgrounds
  #   {c208} {bgc208}                          xterm-256 palette index
  #   {#ff8800} {bg#003366}                    24-bit colour
  #   {bold} {dim} {italic} {underline} {reverse} {x}/{reset}
  #   {send:look north}north{/send}            MXP clickable link
  #   {{                                       literal brace
  #
  # Render modes: :none, :ansi (16 colours), :xterm256, :truecolor. Richer
  # colours are converted down to what the client supports. Links become MXP
  # <send> tags when the client negotiated MXP, otherwise plain text.
  module ANSI
    BASE = %w[black red green yellow blue magenta cyan white].freeze
    MODES = %i[none ansi xterm256 truecolor].freeze

    CODES = begin
      codes = {
        "x" => "0", "reset" => "0", "bold" => "1", "dim" => "2", "italic" => "3",
        "underline" => "4", "u" => "4", "blink" => "5", "reverse" => "7"
      }
      BASE.each_with_index do |c, i|
        codes[c] = (30 + i).to_s
        codes["b#{c}"] = (90 + i).to_s
        codes["bg_#{c}"] = (40 + i).to_s
      end
      codes.freeze
    end

    # Approximate RGB of the 16 ANSI colours (xterm defaults).
    PALETTE16 = [
      [0, 0, 0], [205, 0, 0], [0, 205, 0], [205, 205, 0], [0, 0, 238], [205, 0, 205], [0, 205, 205], [229, 229, 229],
      [127, 127, 127], [255, 0, 0], [0, 255, 0], [255, 255, 0], [92, 92, 255], [255, 0, 255], [0, 255, 255], [255, 255, 255]
    ].freeze
    CUBE = [0, 95, 135, 175, 215, 255].freeze

    TAG = %r{\{\{|\{(bg)?#([0-9a-fA-F]{6})\}|\{(bg)?c(\d{1,3})\}|\{send:([^{}\n]{1,200})\}|\{/send\}|\{([a-z_]+)\}}
    CONTROL = /[\x00-\x08\x0B-\x1F\x7F\u0080-\u009F]/

    module_function

    RENDER_CACHE = {} # [text, mode, mxp] => rendered (frozen); bounded
    RENDER_CACHE_MAX = 1024
    RENDER_CACHE_TEXT = 4096
    RENDER_LOCK = Mutex.new
    # Translation of each distinct tag string, per colour mode and MXP flag.
    # Bounded: tag strings come from a small grammar ({send:...} excluded).
    TAG_CACHE = MODES.to_h do |mode|
      [mode, [false, true].to_h do |mxp|
        [mxp, Hash.new do |h, tag_text|
          h.clear if h.size > 4096
          h[tag_text] = tag(TAG.match(tag_text), mode, mxp).freeze
        end]
      end]
    end.freeze

    # Renders colour tags for a client's colour mode. Results are frozen and
    # cached: a room broadcast renders the same text for every recipient.
    def render(text, enabled: true, mode: nil, mxp: false)
      mode ||= enabled ? :ansi : :none
      text = text.to_s
      return text.frozen? ? text : text.dup.freeze unless text.include?("{")
      return render_uncached(text, mode, mxp) if text.bytesize > RENDER_CACHE_TEXT

      key = [text, mode, mxp]
      RENDER_LOCK.synchronize do
        RENDER_CACHE[key] ||= begin
          RENDER_CACHE.clear if RENDER_CACHE.size >= RENDER_CACHE_MAX
          render_uncached(text, mode, mxp).freeze
        end
      end
    end

    def render_uncached(text, mode, mxp)
      # MXP link lines need per-line secure-mode handling; everything else
      # is a single substitution pass.
      return render_lines(text, mode, mxp) if mxp && text.include?("{send:")

      used = false
      tags = TAG_CACHE[mode][mxp]
      out = text.gsub(TAG) do |m|
        piece, colour = m.start_with?("{send:") ? tag(Regexp.last_match, mode, mxp) : tags[m]
        used ||= colour
        piece
      end
      out << "\e[0m" if used && mode != :none
      out
    end

    def render_lines(text, mode, mxp)
      used = false
      out = +""
      text.to_s.split(/(?<=\n)/).each do |line|
        secure = mxp && line.include?("{send:")
        out << "\e[1z" if secure
        pos = 0
        line.scan(TAG) do
          m = Regexp.last_match
          out << literal(line[pos...m.begin(0)], secure)
          pos = m.end(0)
          piece, colour = tag(m, mode, mxp)
          used ||= colour
          out << piece
        end
        out << literal(line[pos..], secure)
      end
      out << "\e[0m" if used && mode != :none
      out
    end

    def strip(text) = render(text, mode: :none)

    # Makes untrusted text display literally (no colour or link tags).
    def escape(text) = text.to_s.gsub("{", "{{")

    # Neutralises link tags only (players may use colours but not links).
    def escape_links(text) = text.to_s.gsub(%r{\{(/?send)}i, '{{\1')

    def visible_length(text) = strip(text).length

    # Normalises raw player input: valid UTF-8, no control characters
    # (which also removes any raw escape sequences), no trailing whitespace.
    def clean_input(str)
      s = str.to_s.dup.force_encoding(Encoding::UTF_8)
      s = s.scrub("?") unless s.valid_encoding?
      # (the private-use characters of person references: players can't
      # forge one to learn who someone is; see Appearance::Identity)
      s.gsub(CONTROL, "").delete("\uE000\uE001").rstrip
    end

    # -- colour conversion --------------------------------------------------

    def xterm_to_rgb(n)
      n = n.clamp(0, 255)
      return PALETTE16[n] if n < 16

      if n < 232
        i = n - 16
        [CUBE[i / 36], CUBE[(i / 6) % 6], CUBE[i % 6]]
      else
        g = 8 + ((n - 232) * 10)
        [g, g, g]
      end
    end

    def rgb_to_xterm(r, g, b)
      cube = ->(v) { v < 48 ? 0 : (v < 115 ? 1 : (v - 35) / 40) }
      ci = 16 + (36 * cube.(r)) + (6 * cube.(g)) + cube.(b)
      cr, cg, cb = xterm_to_rgb(ci)
      gray = ((r + g + b) / 3.0).round
      gi = gray > 238 ? 255 : 232 + [((gray - 8) / 10.0).round, 0].max.clamp(0, 23)
      gr, = xterm_to_rgb(gi)
      dist(r, g, b, cr, cg, cb) <= dist(r, g, b, gr, gr, gr) ? ci : gi
    end

    def rgb_to_16(r, g, b) = PALETTE16.each_index.min_by { |i| dist(r, g, b, *PALETTE16[i]) }

    def dist(r1, g1, b1, r2, g2, b2) = ((r1 - r2)**2) + ((g1 - g2)**2) + ((b1 - b2)**2)

    def colour(rgb, xterm, bg, mode)
      case mode
      when :none then ""
      when :truecolor
        rgb ? "\e[#{bg ? 48 : 38};2;#{rgb.join(';')}m" : "\e[#{bg ? 48 : 38};5;#{xterm}m"
      when :xterm256
        "\e[#{bg ? 48 : 38};5;#{xterm || rgb_to_xterm(*rgb)}m"
      else
        idx = rgb_to_16(*(rgb || xterm_to_rgb(xterm)))
        base = idx < 8 ? 30 + idx : 82 + idx
        "\e[#{bg ? base + 10 : base}m"
      end
    end

    # Returns [replacement, colour_used?]
    def tag(m, mode, mxp)
      return ["{", false] if m[0] == "{{"

      if m[2]
        hex = m[2]
        [colour([hex[0, 2].hex, hex[2, 2].hex, hex[4, 2].hex], nil, m[1], mode), mode != :none]
      elsif m[4]
        [colour(nil, m[4].to_i.clamp(0, 255), m[3], mode), mode != :none]
      elsif m[5]
        cmd = m[5].strip
        [mxp ? %(<send href="#{mxp_attr(cmd)}" hint="#{mxp_attr(cmd)}">) : "", false]
      elsif m[0] == "{/send}"
        [mxp ? "</send>" : "", false]
      elsif (code = CODES[m[6]])
        [mode == :none ? "" : "\e[#{code}m", mode != :none]
      else
        [m[0], false]
      end
    end

    def literal(text, secure)
      return text.to_s unless secure

      text.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
    end

    def mxp_attr(text) = literal(text, true).gsub('"', "&quot;")
  end
end
