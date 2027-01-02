# frozen_string_literal: true

module YamiMUD
  module Protocols
    # Per-connection client protocol manager. Acts as the Telnet delegate and
    # implements:
    #
    #   TTYPE/MTTS   client name, terminal type and capability bits
    #   NAWS         window size
    #   NEW-ENVIRON  MNES variables (CLIENT_NAME, CLIENT_VERSION, CHARSET, MTTS...)
    #   CHARSET      UTF-8 negotiation (falls back to ASCII if rejected)
    #   EOR / GA     prompt markers (Mudlet uses these to detect prompts)
    #   MCCP2        zlib output compression
    #   GMCP         JSON out-of-band messages (Core.* handled here)
    #   MSDP         variable reporting
    #   MSSP         server status for crawlers and listings
    #   MXP          clickable links (locked mode by default, secure lines for links)
    #
    # The `provider` (the Engine) supplies data and receives client messages:
    #   provider.mssp_variables
    #   provider.gmcp_received(connection, package, data)
    #   provider.msdp_variable_names / provider.msdp_value(connection, name)
    #   provider.protocol_ready(connection, name)
    class Client
      T = Telnet
      MTTS_FLAGS = {
        ansi: 1, vt100: 2, utf8: 4, xterm256: 8, mouse: 16, osc_color: 32, screen_reader: 64,
        proxy: 128, truecolor: 256, mnes: 512, mslp: 1024, tls: 2048
      }.freeze
      GMCP_PACKAGE = /\A[A-Za-z][A-Za-z0-9_.\-]{0,63}\z/
      MNES_VARS = %w[CLIENT_NAME CLIENT_VERSION CHARSET MTTS TERMINAL_TYPE].freeze
      MSDP_COMMANDS = %w[LIST REPORT RESET SEND UNREPORT].freeze
      MSDP_LISTS = %w[COMMANDS LISTS CONFIGURABLE_VARIABLES REPORTABLE_VARIABLES REPORTED_VARIABLES
                      SENDABLE_VARIABLES].freeze
      ALL = %w[gmcp msdp mssp mccp mxp charset eor mtts naws new_environ].freeze

      attr_reader :client_name, :client_version, :terminal_type, :mtts, :width, :height, :environ,
                  :gmcp_supports, :charset, :ttype_values, :msdp_reported

      # Called with (:out or :in, package, data) for each GMCP
      # message while staff watch this connection (GmcpWatch); nil otherwise.
      attr_accessor :gmcp_tap

      def initialize(connection, provider, enabled: ALL, strict_supports: false)
        @strict_supports = strict_supports
        @conn = connection
        @provider = provider
        @enabled = enabled.map(&:to_s)
        @telnet = connection.telnet
        @telnet.delegate = self
        @ttype_values = []
        @environ = {}
        @gmcp_supports = {}
        @msdp_reported = {}
        @msdp_last = {}
        @mxp = false
        @mtts = nil
      end

      def enabled?(name) = @enabled.include?(name.to_s)

      def ws_mode = @conn.ws_mode
      def telnet? = @conn.telnet_mode?

      # Initial offers, sent on connect.
      def start!
        unless telnet?
          @provider.protocol_ready(@conn, :gmcp) if ws_mode == :gmcp
          return
        end
        @telnet.offer(T::GMCP) if enabled?(:gmcp)
        @telnet.offer(T::MSDP) if enabled?(:msdp)
        @telnet.offer(T::MSSP) if enabled?(:mssp)
        @telnet.offer(T::MCCP2) if enabled?(:mccp)
        @telnet.offer(T::EOR) if enabled?(:eor)
        @telnet.offer(T::CHARSET) if enabled?(:charset)
        @telnet.offer(T::MXP) if enabled?(:mxp)
        @telnet.request(T::NAWS) if enabled?(:naws)
        @telnet.request(T::TTYPE) if enabled?(:mtts)
        @telnet.request(T::NEW_ENVIRON) if enabled?(:new_environ)
      end

      # -- capability queries ------------------------------------------------

      # (1.2.0) The width of a window that is told of another way than NAWS
      # (the web client's text area). Nothing narrower than 40 columns is laid
      # out for: a narrower one is given that.
      def columns=(n)
        @width = n.to_i.clamp(40, 250)
      end

      def gmcp? = ws_mode == :gmcp || @telnet.local_enabled?(T::GMCP)
      def msdp? = @telnet.local_enabled?(T::MSDP)
      def mccp? = @conn.compressing?
      def mxp? = @mxp
      def eor? = @telnet.local_enabled?(T::EOR)
      def mtts?(flag) = !@mtts.nil? && (@mtts & MTTS_FLAGS.fetch(flag)).positive?
      def screen_reader? = mtts?(:screen_reader)
      def utf8? = @charset != "ASCII"

      # Cached; recomputed when what it depends on changes.
      def color_depth
        key = [@ttype_values.size, @environ.size, @environ["TERMINAL_TYPE"], @environ["TRUECOLOR"], @mtts, telnet?]
        return @color_depth if @color_depth_key == key

        @color_depth_key = key
        @color_depth = compute_color_depth
      end

      def compute_color_depth
        return :truecolor unless telnet? # browsers render 24-bit colour

        term = (@ttype_values + [@environ["TERMINAL_TYPE"].to_s]).join(" ").upcase
        return :truecolor if mtts?(:truecolor) || term.include?("TRUECOLOR") || @environ["TRUECOLOR"] == "1"
        return :xterm256 if mtts?(:xterm256) || term.include?("256")

        :ansi
      end

      def info
        {
          client: [@client_name, @client_version].compact.join(" ").then { |s| s.empty? ? "unknown" : s },
          transport: @conn.websocket? ? "websocket#{"/#{@conn.ws_state['subprotocol']}" if @conn.ws_state['subprotocol']}" : "telnet",
          terminal: @terminal_type, mtts: @mtts, size: @width ? "#{@width}x#{@height}" : nil,
          charset: @charset || "UTF-8 (assumed)", color: color_depth, tls: @conn.tls?,
          gmcp: gmcp?, msdp: msdp?, mccp: mccp?, mxp: mxp?, eor: eor?,
          options: @telnet.describe
        }
      end

      # -- Telnet delegate ---------------------------------------------------

      def telnet_option(side, opt, enabled)
        if side == :local
          case opt
          when T::MCCP2 then enabled ? start_mccp : @conn.stop_compression!
          when T::MSSP then send_mssp if enabled
          when T::CHARSET then @telnet.send_subneg(T::CHARSET, "\x01;UTF-8".b) if enabled
          when T::MXP then start_mxp if enabled
          when T::GMCP, T::MSDP then @provider.protocol_ready(@conn, opt == T::GMCP ? :gmcp : :msdp) if enabled
          end
        else
          case opt
          when T::TTYPE then @telnet.send_subneg(T::TTYPE, "\x01".b) if enabled
          when T::NEW_ENVIRON then request_environ if enabled
          end
        end
      end

      def telnet_subneg(opt, data)
        case opt
        when T::NAWS then handle_naws(data)
        when T::TTYPE then handle_ttype(data)
        when T::NEW_ENVIRON then handle_environ(data)
        when T::CHARSET then handle_charset(data)
        when T::GMCP then handle_gmcp(data)
        when T::MSDP then handle_msdp(data)
        end
      end

      # -- output helpers ----------------------------------------------------

      def gmcp_send(package, data = nil)
        return false unless gmcp?

        payload = data.nil? ? package.to_s : "#{package} #{JSON.generate(data)}"
        if ws_mode == :gmcp
          @conn.ws_text(payload)
        else
          @telnet.send_subneg(T::GMCP, payload.encode(Encoding::UTF_8).b)
        end
        @gmcp_tap&.call(:out, package, data)
        true
      end

      # GMCP received as a WebSocket TEXT frame.
      def gmcp_text(payload) = handle_gmcp(payload.to_s.b[0, Telnet::MAX_SUBNEG])

      ALWAYS_ALLOWED = %w[core client external char.login].freeze

      # With strict support checking enabled, true only if the client declared
      # the package's module (or declared nothing). Core.*, Client.*,
      # External.* and Char.Login.* are always allowed (Mudlet handles them
      # without declaring them).
      def gmcp_supports?(package)
        return true unless @strict_supports
        return true if @gmcp_supports.empty?

        parts = package.to_s.downcase.split(".")
        return true if ALWAYS_ALLOWED.any? { |a| parts.first(a.count(".") + 1).join(".") == a }

        (1..parts.size).any? { |n| @gmcp_supports.key?(parts.first(n).join(".")) }
      end

      # Has the client asked for labels on lines ("Yami.Line 1")? Asked for
      # by name only: a client that declares nothing is not sent them.
      def line_labels? = gmcp? && @gmcp_supports.key?("yami.line")

      def msdp_send(pairs)
        return false unless msdp?

        @telnet.send_subneg(T::MSDP, MSDP.encode(pairs))
        true
      end

      # Sends reported MSDP variables whose values changed.
      def msdp_update!
        return unless msdp? && !@msdp_reported.empty?

        changed = []
        @msdp_reported.each_key do |name|
          value = @provider.msdp_value(@conn, name)
          next if @msdp_last.key?(name) && @msdp_last[name] == value

          @msdp_last[name] = value
          changed << [name, value]
        end
        msdp_send(changed) unless changed.empty?
      end

      # Hides (false) or shows (true) the player's typing, e.g. for passwords.
      def echo(visible)
        return visible ? @telnet.echo_on! : @telnet.echo_off! if telnet?

        # Web clients: a YamiMUD-specific GMCP hint to mask the input field.
        gmcp_send("Yami.Input", { "masked" => !visible }) if ws_mode == :gmcp
      end

      def prompt_end
        return unless telnet?

        if eor?
          @telnet.send_command(T::EOR_CMD)
        elsif !@telnet.local_enabled?(T::SGA)
          @telnet.send_command(T::GA)
        end
      end

      def send_mssp
        @telnet.send_subneg(T::MSSP, MSSP.telnet_payload(@provider.mssp_variables))
      end

      # -- persistence across copyover ---------------------------------------

      def to_h
        {
          "telnet" => @telnet.state, "client_name" => @client_name, "client_version" => @client_version,
          "terminal_type" => @terminal_type, "ttype_values" => @ttype_values, "mtts" => @mtts,
          "width" => @width, "height" => @height, "environ" => @environ, "gmcp_supports" => @gmcp_supports,
          "charset" => @charset, "msdp_reported" => @msdp_reported.keys, "mxp" => @mxp
        }
      end

      def restore(h)
        @telnet.restore(h["telnet"] || {})
        @client_name = h["client_name"]
        @client_version = h["client_version"]
        @terminal_type = h["terminal_type"]
        @ttype_values = Array(h["ttype_values"])
        @ttype_done = true
        @mtts = h["mtts"]
        @width = h["width"]
        @height = h["height"]
        @environ = h["environ"] || {}
        @gmcp_supports = h["gmcp_supports"] || {}
        @charset = h["charset"]
        @conn.ascii_only = @charset == "ASCII"
        Array(h["msdp_reported"]).each { |n| @msdp_reported[n] = true }
        @mxp = h["mxp"] ? true : false
        # The compression stream was finished before the restart; renegotiate.
        @telnet.reset_local(T::MCCP2)
        @telnet.offer(T::MCCP2) if enabled?(:mccp)
      end

      private

      def start_mccp
        @telnet.send_subneg(T::MCCP2)
        @conn.start_compression!
      end

      def start_mxp
        @telnet.send_subneg(T::MXP)
        @conn.raw_write("\e[7z".b) # default to locked mode; links use secure lines
        @mxp = true
      end

      def handle_naws(data)
        return unless data.bytesize >= 4

        w, h = data.byteslice(0, 4).unpack("nn")
        @width = w.clamp(0, 1000)
        @height = h.clamp(0, 1000)
      end

      def handle_ttype(data)
        return unless data.getbyte(0).zero? && !@ttype_done

        value = text(data.byteslice(1..))[0, 64]
        repeat = @ttype_values.last == value
        @ttype_values << value unless repeat
        if (m = value.match(/\AMTTS (\d+)\z/i))
          @mtts = m[1].to_i
          @ttype_done = true
        elsif @ttype_values.size == 1
          @client_name ||= value.split.first&.capitalize
          @client_version ||= value.split[1]
        else
          @terminal_type = value
        end
        @ttype_done = true if repeat || @ttype_values.size >= 4
        @telnet.send_subneg(T::TTYPE, "\x01".b) unless @ttype_done
      end

      def request_environ
        payload = String.new("\x01", encoding: Encoding::BINARY)
        MNES_VARS.each { |v| payload << "\x00".b << v.b }
        @telnet.send_subneg(T::NEW_ENVIRON, payload)
      end

      def handle_environ(data)
        cmd = data.getbyte(0)
        return unless [0, 2].include?(cmd) # IS / INFO

        bytes = data.byteslice(1..).bytes
        name = nil
        buf = []
        mode = nil
        flush = lambda do
          if mode == :name
            name = text(buf.pack("C*"))
          elsif mode == :value && name
            @environ[name.upcase[0, 32]] = text(buf.pack("C*"))[0, 128] if @environ.size < 32
            name = nil
          end
          buf = []
        end
        i = 0
        while i < bytes.size
          b = bytes[i]
          case b
          when 0, 3
            flush.call
            mode = :name
          when 1
            flush.call
            mode = :value
          when 2
            i += 1
            buf << bytes[i] if i < bytes.size
          else buf << b
          end
          i += 1
        end
        flush.call
        @client_name = @environ["CLIENT_NAME"] if @environ["CLIENT_NAME"]
        @client_version = @environ["CLIENT_VERSION"] if @environ["CLIENT_VERSION"]
        @mtts ||= Integer(@environ["MTTS"], exception: false) if @environ["MTTS"]
        @terminal_type ||= @environ["TERMINAL_TYPE"]
      end

      def handle_charset(data)
        case data.getbyte(0)
        when 2 # ACCEPTED
          @charset = text(data.byteslice(1..)).strip.upcase
          @conn.ascii_only = false
        when 3 # REJECTED
          @charset = "ASCII"
          @conn.ascii_only = true
        when 1 # client REQUEST
          sep = data.byteslice(1, 1)
          names = text(data.byteslice(2..).to_s).split(sep.to_s).map { |n| n.strip.upcase }
          if names.include?("UTF-8")
            @charset = "UTF-8"
            @conn.ascii_only = false
            @telnet.send_subneg(T::CHARSET, "\x02UTF-8".b)
          else
            @telnet.send_subneg(T::CHARSET, "\x03".b)
          end
        end
      end

      def handle_gmcp(data)
        raw = text(data)
        package, json = raw.split(/\s+/, 2)
        unless package&.match?(GMCP_PACKAGE)
          @telnet.note_trouble("GMCP message without a package name")
          return
        end

        payload = nil
        if json && !json.strip.empty?
          payload = begin
            JSON.parse(json, max_nesting: 16)
          rescue JSON::ParserError
            # (a bare word is allowed by custom; what begins like JSON is broken JSON)
            @telnet.note_trouble("GMCP message that is not valid JSON") if json.lstrip.start_with?("{", "[", '"')
            json.strip
          end
        end
        @gmcp_tap&.call(:in, package, payload)
        case package.downcase
        when "core.hello"
          if payload.is_a?(Hash)
            @client_name = payload["client"].to_s[0, 40] if payload["client"]
            @client_version = payload["version"].to_s[0, 40] if payload["version"]
          end
        when "core.supports.set"
          @gmcp_supports = parse_supports(payload)
        when "core.supports.add"
          @gmcp_supports.merge!(parse_supports(payload))
        when "core.supports.remove"
          parse_supports(payload).each_key { |k| @gmcp_supports.delete(k) }
        when "core.ping"
          gmcp_send("Core.Ping")
        end
        @provider.gmcp_received(@conn, package, payload)
      end

      def parse_supports(payload)
        Array(payload).first(64).each_with_object({}) do |entry, h|
          mod, ver = entry.to_s.split
          h[mod.downcase] = ver.to_i if mod
        end
      end

      def handle_msdp(data)
        MSDP.decode(data).each do |name, value|
          values = Array(value).map(&:to_s)
          case name.upcase
          when "LIST" then values.each { |v| msdp_list(v.upcase) }
          when "REPORT"
            known = @provider.msdp_variable_names
            report = values.select { |v| known.include?(v) }
            report.each do |v|
              @msdp_reported[v] = true
              @msdp_last.delete(v)
            end
            msdp_update!
          when "UNREPORT" then values.each { |v| @msdp_reported.delete(v) }
          when "SEND"
            known = @provider.msdp_variable_names
            msdp_send(values.select { |v| known.include?(v) }.map { |v| [v, @provider.msdp_value(@conn, v)] })
          when "RESET"
            if (values & %w[REPORTABLE_VARIABLES REPORTED_VARIABLES]).any?
              @msdp_reported.clear
              @msdp_last.clear
            end
          when "CLIENT_NAME" then @client_name ||= values.first.to_s[0, 40]
          when "CLIENT_VERSION" then @client_version ||= values.first.to_s[0, 40]
          end
        end
      end

      def msdp_list(which)
        list = case which
               when "COMMANDS" then MSDP_COMMANDS
               when "LISTS" then MSDP_LISTS
               when "REPORTABLE_VARIABLES", "SENDABLE_VARIABLES" then @provider.msdp_variable_names
               when "REPORTED_VARIABLES" then @msdp_reported.keys
               when "CONFIGURABLE_VARIABLES" then %w[CLIENT_NAME CLIENT_VERSION]
               end
        msdp_send([[which, list]]) if list
      end

      def text(bytes) = bytes.to_s.dup.force_encoding(Encoding::UTF_8).scrub("?").delete("\x00")
    end
  end
end
