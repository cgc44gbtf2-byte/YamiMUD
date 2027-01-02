# frozen_string_literal: true

module YamiMUD
  # Per-connection state: the account/character attached to it, colour
  # preference, a stack of input handlers (login, menu, playing, editor...)
  # and a token bucket limiting how fast commands are processed.
  class Session
    COLOR_SETTINGS = %w[auto off 16 256 truecolor].freeze

    attr_reader :connection, :engine, :color_setting
    attr_accessor :account, :character
    # Area key whose draft this builder is editing (nil = live world).
    attr_accessor :draft_area
    # Room id in that draft that "here" means for building commands.
    attr_accessor :draft_cursor
    # Geography edits (zones, terrains, global records) go to the geography draft.
    attr_accessor :draft_geo
    # What a web client was last sent (WebUI::System::State); nil for others.
    attr_accessor :web_ui
    # While true (waiting for a password hash or a save), further input stays
    # queued instead of racing the pending result.
    attr_reader :busy

    # A pack that greets a new character itself says so, and this
    # login goes without the message of the day (Engine#enter_game).
    def skip_motd! = @skip_motd = true
    def take_motd_skip = @skip_motd.tap { @skip_motd = false }

    def busy=(value)
      @busy = value
      needs_prompt! unless value
    end

    def initialize(engine, connection)
      @engine = engine
      @connection = connection
      @handlers = []
      @color_setting = "auto"
      @skip_motd = false
      @at_prompt = false
      @needs_prompt = false
      @asked = false # input since the last prompt: the reply is prompted at once
      @quiet_since = nil
      @held_since = nil
      # Engine-wide set of sessions that may need a prompt this iteration,
      # so the loop does not ask every session.
      @prompt_queue = engine.respond_to?(:prompt_queue) ? engine.prompt_queue : nil
      @rate = engine.config["network.commands_per_second"].to_f
      @burst = engine.config["network.command_burst"].to_f
      @tokens = @burst
      @last_refill = engine.scheduler.now
      connection.session = self
    end

    def id = connection.id
    def protocols = connection.protocols

    # Colour preference: "auto" (detect from client), "off", "16", "256",
    # "truecolor". Legacy booleans map to auto/off.
    def color_setting=(value)
      value = "auto" if value == true || value.nil?
      value = "off" if value == false
      @color_setting = COLOR_SETTINGS.include?(value.to_s) ? value.to_s : "auto"
    end

    def color = color_mode != :none
    def color=(bool)
      self.color_setting = bool
    end

    def color_mode
      mode = case @color_setting
             when "off" then :none
             when "16" then :ansi
             when "256" then :xterm256
             when "truecolor" then :truecolor
             else protocols ? protocols.color_depth : :ansi
             end
      # a theme without colour (monochrome): attributes only, for
      # everything this player sees, whatever wrote the colour
      mode == :none || !character || !colourless_theme? ? mode : :mono
    end

    def colourless_theme?
      p = engine&.presentation or return false
      p.theme_of(character)["style.colour"] == "none"
    rescue StandardError
      false
    end

    # What the plain colours look like in this player's theme (nil: as their
    # client has them). The web client's own theme says that for itself.
    def palette
      return nil if @web_ui

      engine&.presentation&.theme_of(character)&.[]("palette")
    rescue StandardError
      nil
    end

    def mxp? = !!protocols&.mxp?
    def secure? = connection.tls?

    def gmcp(package, data = nil)
      return unless gmcp?(package) # (0.28.0: checked before the payload is resolved, not after)

      data = appearance_resolver.resolve_data(data, character) if data && appearance_resolver&.active?
      protocols.gmcp_send(package, data)
    end

    # Would this client receive the package? Cheap: callers ask before
    # building a payload nobody will read (0.28.0).
    def gmcp?(package)
      p = protocols
      !p.nil? && p.gmcp? && p.gmcp_supports?(package)
    end

    # The same question of any session-like object: test doubles and
    # sessions without the method are asked to receive everything.
    def self.wants_gmcp?(session, package)
      return false if session.nil?

      session.respond_to?(:gmcp?) ? session.gmcp?(package) : true
    end

    def host = connection.remote_host
    def closed? = connection.closed?
    def handler = @handlers.last
    def state_name = handler ? handler.class.name.split("::").last.downcase : "none"

    def push_handler(h)
      @handlers.push(h)
      h.enter(self) if h.respond_to?(:enter)
      needs_prompt!
    end

    def pop_handler
      h = @handlers.pop
      h.leave(self) if h.respond_to?(:leave)
      handler.resume(self) if handler.respond_to?(:resume)
      needs_prompt!
      h
    end

    def replace_handler(h)
      @handlers.each { |old| old.leave(self) if old.respond_to?(:leave) }
      @handlers.clear
      push_handler(h)
    end

    # Processes one line of input through the active handler. Failures are
    # contained here so a broken handler only affects this session.
    def receive(line)
      @at_prompt = false
      @asked = true
      needs_prompt!
      line = ANSI.clean_input(line)
      # Players may use colour tags but not MXP links (no clickable traps).
      line = ANSI.escape_links(line) if character && !account&.allowed?("build")
      Security::Guard.section("input (#{state_name})") { handler&.handle(self, line) }
    rescue StandardError, ScriptError, SystemStackError, SystemExit, ScriptTimeout => e
      incident = Log.exception(e, "session ##{id} (#{state_name})")
      send_line("{red}An internal error occurred (incident #{incident}).{x}")
    end

    def write(text)
      return if closed?

      text = text.to_s
      text = appearance_resolver.resolve(text, character) if text.include?(Appearance::MARK_OPEN) && appearance_resolver
      # (a web client shows the prompt in a place of its own)
      text = "\n#{text}" if @at_prompt && !@web_ui
      label_line if line_labels?
      connection.write(ANSI.render(text, mode: color_mode, mxp: mxp?, palette: palette))
      @at_prompt = false
      unless text.empty?
        @output_since_prompt = true
        @quiet_since = now
        @held_since ||= now
      end
      needs_prompt!
    end

    def send_line(text = "") = write("#{text}\n")

    # Does this client want to know what a line is about before it comes? The
    # web client always; others when they say so (GMCP "Yami.Line 1").
    def line_labels? = !@web_ui.nil? || protocols&.line_labels? == true

    def label_line
      tag = @line_tag || Presentation::Categories.tag_for(character)
      if @web_ui then tag && gmcp("Yami.UI.Line", tag)
      elsif tag || @labelled # (an unlabelled line after labelled ones says so)
        @labelled = !tag.nil?
        gmcp("Yami.Line", tag ? Presentation::Categories.gmcp(tag) : { "category" => "" })
      end
    end

    # What is written inside the block is of one kind ({"c" => "combat",
    # "k" => "you_hit"}): a web client is told so before each text, so that
    # it can sort and style lines without reading them. Nothing for others.
    def tagged(tag)
      return yield unless line_labels?

      was = @line_tag
      @line_tag = tag
      begin
        yield
      ensure
        @line_tag = was
      end
    end

    # Person references in text resolve for this session's character (or,
    # before one is chosen, to plain names).
    def appearance_resolver = character&.world&.appearance

    def needs_prompt!
      @needs_prompt = true
      @prompt_queue[self] = true if @prompt_queue
    end

    def needs_prompt? = @needs_prompt

    # Output nobody asked for (a fight, a tell, the weather) that
    # comes in a run shares one prompt: it follows once the run has been
    # quiet for `server.prompt_quiet` seconds (default 0.8), and at least
    # every `server.prompt_hold` (default 3) while it goes on. Before, every
    # blow of a fight reprinted the prompt with a blank line around it.
    # The reply to something typed is prompted at once, as ever; 0 turns it off.
    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def prompt_wait
      # nothing to wait for before the game: the login screen and
      # its "Account name:" arrive together
      return 0 if @asked || !@quiet_since || @character.nil?

      quiet = (@engine.config["server.prompt_quiet"] || 0.8).to_f
      return 0 unless quiet.positive?

      hold = (@engine.config["server.prompt_hold"] || 3).to_f
      t = now
      [quiet - (t - @quiet_since), hold - (t - (@held_since || t))].min
    end

    def prompt_if_needed
      return unless @needs_prompt && !closed? && handler && !@busy

      if prompt_wait.positive?
        @prompt_queue[self] = true if @prompt_queue # (asked again next time round)
        return
      end
      asked = @asked
      @needs_prompt = false
      @asked = false
      @quiet_since = @held_since = nil
      text = handler.respond_to?(:prompt) ? handler.prompt(self) : nil
      return unless text

      # (1.0.14: the gap only after a reply, never inside a run of a fight's lines)
      text = "\n#{text}" if asked && @output_since_prompt && handler.respond_to?(:prompt_gap?) && handler.prompt_gap?(self)
      @output_since_prompt = false

      # The prompt of the game has a place of its own in the web client, which
      # shows the same in its panels. What anything else asks (a new account's
      # password, a name, an editor's next line) has to be read.
      gmcp("Yami.UI.Line", { "c" => handler.is_a?(Handlers::Playing) ? "prompt" : "ask" }) if @web_ui
      connection.write(ANSI.render(text, mode: color_mode, mxp: mxp?, palette: palette))
      protocols&.prompt_end
      @at_prompt = true
    rescue StandardError => e
      Log.exception(e, "prompt for session ##{id}")
    end

    def echo_off! = protocols ? protocols.echo(false) : connection.telnet.echo_off!
    def echo_on! = protocols ? protocols.echo(true) : connection.telnet.echo_on!

    def close(message = nil)
      send_line(message) if message
      engine.webui.closing(self, message) if @web_ui
      connection.close("session closed")
    end

    # Token bucket: returns true if a command may run now.
    def take_token(now)
      @tokens = [@burst, @tokens + ((now - @last_refill) * @rate)].min
      @last_refill = now
      return false if @tokens < 1

      @tokens -= 1
      true
    end

    def idle_seconds = Time.now - connection.last_input_at
  end
end
