# frozen_string_literal: true

module YamiMUD
  module WebUI
    # The server's side of the web client (docs/WEB_CLIENT.md).
    #
    # The client draws what the server tells it. Most of that is the GMCP
    # every client gets (Char.*, Room.*, Party.*, Companion.*, ...); the
    # Yami.UI.* messages here add what a graphical client needs besides:
    # what a line of text is, who and what is here with the commands that
    # work on it, item details, quests, the explored map, routes. They go
    # only to clients that ask for them (Yami.UI.Hello), so Telnet, Mudlet
    # and other clients see no difference.
    #
    # Rules kept throughout:
    #
    # * Everything is built for the receiving character from the functions
    #   its text comes from (visible exits, explored rooms, what it
    #   perceives), so a client is never told more than its player.
    # * Nothing is acted on here. A client plays by sending command lines,
    #   which go through the dispatcher like typed ones.
    # * Requests are few, checked and rate limited.
    class System
      OWNER = :webui
      TICK = 0.1
      # One tick refreshes clients for at most this long (seconds), the
      # longest waiting first; the rest have their turn at the next.
      BUDGET = 0.008
      RESUME_BYTES = 32

      # What was last sent to one client, so that only changes are.
      class State
        attr_accessor :areas, :next_at, :sent, :items, :tokens, :refilled, :resume, :slow_at, :here, :contents, :room_at, :room_due

        def initialize(now)
          @tokens = 20.0
          @refilled = now
          reset!
        end

        def reset!
          @sent = {}
          @items = {}
          @next_at = 0
          @slow_at = 0
          @room_at = -1000
          @room_due = true
          @here = nil
          @areas = nil
        end

        # Something was typed: look again at the next tick.
        def dirty!
          @next_at = 0
          @slow_at = 0
        end

        # Would this message be news? (kept by package)
        def news?(package, data)
          h = data.hash
          return false if @sent[package] == h

          @sent[package] = h
          true
        end
      end

      Resume = Struct.new(:account, :character, :secret, :session, :until)

      attr_reader :stats

      def initialize(engine)
        @engine = engine
        @live = {}.compare_by_identity
        @resumes = {}
        @stats = Hash.new(0)
        @rooms = RoomView.new(engine)
        @items = ItemView.new(engine)
        @maps = MapView.new(engine)
        @views = StateView.new(engine)
      end

      attr_reader :maps, :rooms, :items, :views

      def config(key, default = nil)
        v = @engine.config["webclient.#{key}"]
        v.nil? ? default : v
      end

      def install
        ev = @engine.events
        ev.unsubscribe_owner(OWNER)
        ev.subscribe(:gmcp, owner: OWNER) { |e| received(e[:session], e[:package], e[:data]) if e[:package].to_s.downcase.start_with?("yami.ui.") }
        ev.subscribe(:actor_entered, owner: OWNER, priority: -90) do |e|
          s = e[:actor].is_a?(Character) && e[:actor].session
          s.web_ui.dirty! if s && s.web_ui
        end
        @engine.scheduler.cancel_owner(OWNER)
        @engine.scheduler.every(TICK, owner: OWNER, name: "web client") { tick }
      end

      def now = @engine.scheduler.now

      # Is this session a client that takes Yami.UI messages?
      def client?(session) = !session.nil? && !session.web_ui.nil?

      # -- what comes in ----------------------------------------------------------------------------

      def received(session, package, data)
        name = package.to_s.downcase.delete_prefix("yami.ui.")
        data = {} unless data.is_a?(Hash)
        if name == "hello"
          hello(session, data)
        elsif name == "size" # (at the sign-in too, and cheap)
          size(session, data) if client?(session) && allowed?(session, 0.5)
        elsif client?(session) && allowed?(session, name == "sync" ? 8 : @maps.cost(name))
          YamiMUD.best_effort("web client: #{name[0, 24]}") { request(session, name, data) }
        end
      end

      # A request more than `webclient.requests_per_second` allows is
      # dropped (the client asks again when it needs to).
      # Asking for everything again counts as several.
      def allowed?(session, cost = 1)
        st = session.web_ui
        t = now
        rate = config("requests_per_second", 5).to_f
        st.tokens = [20.0, st.tokens + ((t - st.refilled) * rate)].min
        st.refilled = t
        if st.tokens < cost
          @stats[:refused] += 1
          return false
        end
        st.tokens -= cost
        true
      end

      def hello(session, data)
        first = session.web_ui.nil?
        return if !first && !allowed?(session, 8)

        attach(session)
        size(session, data)
        push(session, "Welcome", @views.welcome)
        if session.character
          entering(session, session.character)
          entered(session)
        elsif session.account.nil?
          resume(session, data["resume"]) if data["resume"].is_a?(String)
        else
          characters(session)
        end
      end

      # How many characters fit on a line of its text: pages with columns,
      # rules and bars are made for that (a telephone has about 40).
      def size(session, data)
        n = data["cols"]
        session.protocols.columns = n if n.is_a?(Integer) && n.between?(10, 1000)
      end

      def request(session, name, data)
        char = session.character or return
        case name
        when *MapView::REQUESTS then @maps.answer(session, name, data) { |pkg, d| push(session, pkg, d) unless session.closed? }
        when "sync"
          session.web_ui.reset!
          entered(session)
        end
      end

      # -- sessions ---------------------------------------------------------------------------------

      def attach(session)
        session.web_ui ||= State.new(now)
        @live[session] = session.web_ui
      end

      # A character is about to be attached: the client forgets the one
      # before. (Also after a copyover, where the session is a new object
      # but the client the same one.)
      def entering(session, char)
        attach(session) if session.web_ui.nil? && declared?(session)
        return unless client?(session)

        session.web_ui.reset!
        push(session, "Character", { "name" => char.name, "key" => char.name.downcase, "game" => @views.game_key })
      end

      def declared?(session) = session.protocols&.gmcp_supports&.key?("yami.ui") || false

      # Everything a client shows, sent anew: on entering the game, after a
      # reconnection or a copyover, and when a client asks ("sync").
      def entered(session)
        return unless client?(session) && (char = session.character)

        push(session, "Commands", @views.commands(session))
        push(session, "Controls", @views.controls(session))
        push(session, "Areas", @maps.areas(char))
        push(session, "Places", @engine.mapping.places(char))
        push(session, "Travel", @engine.mapping.travel_payload(char))
        resync(session, char)
        issue_resume(session, char)
        session.web_ui.dirty!
        refresh(session, session.web_ui, now)
      end

      def characters(session)
        return unless client?(session) && session.account

        push(session, "Characters", { "account" => session.account.name, "names" => session.account.characters.dup })
      end

      # The packages other systems send, asked to send them now. (Each
      # normally sends only what changed since the last connection.)
      def resync(session, char)
        try("statistics") { @engine.rpg.send_gmcp(session, force: true) } if @engine.rpg.enabled?
        try("resources") { @engine.rpg.send_vitals(session, force: true) } if @engine.rpg.enabled?
        try("skills") { session.gmcp("Char.Skills", @engine.rpg.skills_payload(char)) } if @engine.rpg.enabled? && @engine.rpg.skills?
        try("gear") { @engine.gear.send_all(session, force: true) } if @engine.gear.enabled?
        try("combat") { @engine.combat.send_combat(session, force: true) } if @engine.combat.enabled?
        try("techniques") { @engine.autotech.send_techniques(char); @engine.autotech.send_protocol(char, force: true) } if @engine.combat.enabled?
        try("money") { session.gmcp("Char.Wallet", @engine.economy.wallet_payload(char)) } if @engine.economy.defs.currencies.any?
        try("vehicle") { @engine.vehicles.send_vehicle(session, force: true) } if @engine.vehicles.enabled?
        try("environment") { @engine.environs.send_environment(session, force: true) } if @engine.environs.active?
        try("companions") { @engine.companions.send_protocol(char, force: true) } if @engine.companions.active?
        try("party") { @engine.parties.send_protocol(char, force: true) } if @engine.parties.active?
        try("achievements") { @engine.achievements.refresh_protocol(char) } if @engine.achievements.active?
        try("notes") { @engine.notes.send_unread(char) } if @engine.notes.active?
        try("occupants") { @engine.appearance.send_occupants(char, now: true) } if @engine.appearance.active?
      end

      def try(what, &) = YamiMUD.best_effort("web client: #{what}", &)

      # A session that the server closes on purpose (quit, kicked, taken
      # over, shutdown): it can't be resumed, and the client is told so
      # that it does not try.
      def closing(session, message)
        return unless client?(session)

        forget(session)
        push(session, "Closed", { "reason" => ANSI.strip(message.to_s)[0, 200] })
      end

      def disconnected(session)
        st = @live.delete(session) or return
        r = st.resume && @resumes[st.resume] or return
        r.session = nil
        r.until = now + (config("resume_minutes", 15).to_f * 60)
      end

      def forget(session)
        st = session.web_ui
        @resumes.delete(st.resume) if st&.resume
        st&.resume = nil
      end

      # -- resuming after a lost connection ---------------------------------------------------------

      # A random key the client keeps in memory (never stored, never
      # logged) and may show once, after losing its connection, instead of
      # the password. The server keeps only its digest. It is valid while
      # the session it was given to lives and `webclient.resume_minutes`
      # after; not after quitting, being kicked, or a change of password.
      def issue_resume(session, char)
        return if config("resume_minutes", 15).to_f <= 0 || session.account.nil?

        forget(session)
        key = SecureRandom.urlsafe_base64(RESUME_BYTES)
        digest = Digest::SHA256.hexdigest(key)
        @resumes[digest] = Resume.new(session.account.name, char.name, secret_of(session.account), session, nil)
        session.web_ui.resume = digest
        push(session, "Resume", { "key" => key })
      end

      def secret_of(account) = Digest::SHA256.hexdigest("web|#{account.password_hash}")

      def resume(session, key)
        r = key.bytesize <= 128 ? @resumes.delete(Digest::SHA256.hexdigest(key)) : nil
        account = r && (r.until.nil? || r.until > now) ? @engine.accounts.find(r.account) : nil
        ok = account && !account.banned && secret_of(account) == r.secret &&
             (session.secure? || @engine.config["security.allow_plaintext_login"]) && session.handler.respond_to?(:resume_login)
        unless ok
          @stats[:resume_refused] += 1
          return push(session, "Resumed", { "ok" => false })
        end
        @stats[:resumed] += 1
        push(session, "Resumed", { "ok" => true, "name" => r.character })
        session.handler.resume_login(session, account, r.character)
      end

      # -- what goes out ----------------------------------------------------------------------------

      def push(session, name, data)
        @stats[:sent] += 1
        session.gmcp("Yami.UI.#{name}", data)
      end

      def send_if_new(session, state, name, data)
        push(session, name, data) if !data.nil? && state.news?(name, data)
      end

      # A message that says how something stands: sent when it is news.
      def push_new(session, name, data)
        send_if_new(session, session.web_ui, name, data) if client?(session)
      end

      def tick
        t = now
        sweep(t) if t >= (@sweep_at ||= t + 30)
        return if @live.empty?

        due = @live.select { |s, st| st.next_at <= t && s.character && !s.closed? }
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        due.sort_by { |_, st| st.next_at }.each do |s, st|
          refresh(s, st, t)
          break if Process.clock_gettime(Process::CLOCK_MONOTONIC) - started > BUDGET
        end
      end

      def sweep(t)
        @sweep_at = t + 30
        @live.delete_if { |s, _| s.closed? }
        @resumes.delete_if { |_, r| r.until && r.until <= t }
      end

      # Looks at what the player's client shows and sends what differs.
      # Polled, not driven by events: whatever changed it (light, a
      # disguise, a door, another pack's code), the client is right within
      # `webclient.refresh` seconds, at once after its own commands.
      def refresh(session, st, t)
        st.next_at = t + config("refresh", 1.0).to_f.clamp(0.25, 60)
        char = session.character
        return unless char&.room

        try("here") { here(session, st, char) }
        try("room") { send_if_new(session, st, "Room", @rooms.payload(char)) if @rooms.changed?(char, st, t) }
        try("items") { items_changed(session, st, char) }
        try("effects") { send_if_new(session, st, "Effects", @views.effects(char)) }
        return if t < st.slow_at

        st.slow_at = t + 3
        try("quests") { send_if_new(session, st, "Quests", @views.quests(char)) }
        try("techniques") { send_if_new(session, st, "Techniques", @views.techniques(char)) }
        try("vehicle") { send_if_new(session, st, "Vehicle", @views.vehicle(char)) }
        try("others") { send_if_new(session, st, "Others", @engine.mapping.others_payload(char)) }
      end

      def here(session, st, char)
        data = @maps.here(char)
        return unless st.news?("Here", data)

        # the whole area the first time, then rooms as they are found
        if st.here != data["area"]
          # (an area new to the map: the list of areas has changed)
          push(session, "Areas", @maps.areas(char)) if st.here && st.areas != (st.areas = char.explored.size)
          st.here = data["area"]
          @maps.send_area(char, data["area"]) { |pkg, d| push(session, pkg, d) }
        end
        push(session, "Here", data)
      end

      def items_changed(session, st, char)
        set, gone = @items.changes(char, st.items)
        return if set.empty? && gone.empty?

        set.each_slice(50).with_index { |part, i| push(session, "Items", { "set" => part, "del" => i.zero? ? gone : [] }) }
        push(session, "Items", { "set" => [], "del" => gone }) if set.empty?
      end

      # -- lines of text ----------------------------------------------------------------------------

      # The announcement before a line of text to a web client: what the
      # line is ({"c": "combat", "k": "you_hit"}). The client needs it to
      # sort and colour lines; it never has to read them.
      def announce(session, tag) = session.gmcp("Yami.UI.Line", tag)
    end
  end
end
