# frozen_string_literal: true

module YamiMUD
  # GMCP as it goes back and forth, shown to staff: the `gmcp`
  # command (docs/PROTOCOLS.md#watching-gmcp). For finding out what a client
  # sends and takes, not for reading what players write: passwords are never
  # shown, and of anything a person wrote only the length is.
  #
  # A connection nobody watches costs one nil check a message.
  class GmcpWatch
    MINUTES = 10
    MAX_MESSAGES = 500
    PER_SECOND = 20
    WIDTH = 300
    SECRET = /pass|secret|token|credential|auth/i
    WRITTEN = /\A(?:text|message|msg|subject|body|line|note|tell)\z/i

    # target: a connection id, or :new (every connection opened from now on).
    Watch = Struct.new(:watcher, :target, :conns, :ends, :left, :second, :shown, :skipped)

    def initialize(engine)
      @engine = engine
      @watches = {}.compare_by_identity # the watching session => Watch
    end

    def watching(session) = @watches[session]

    # May this session see that connection's messages? Their own; an
    # owner's staff see players, and nobody sees staff of their own rank.
    def allowed?(watcher, session)
      return false unless Permissions.allowed?(watcher.account&.role, "admin")
      return true if watcher.equal?(session) || session.account.nil?

      Permissions.can_manage?(watcher.account.role, session.account.role)
    end

    def start(watcher, target)
      stop(watcher)
      w = Watch.new(watcher, target.is_a?(Session) ? target.id : :new, {}, now + MINUTES * 60, MAX_MESSAGES, 0, 0, 0)
      @watches[watcher] = w
      follow(w, target) if target.is_a?(Session)
      w
    end

    def stop(watcher, why = nil)
      w = @watches.delete(watcher) or return false
      w.conns.each_key { |id| untap(id) }
      say(watcher, "[gmcp] No longer watching: #{why}.") if why
      true
    end

    # A connection opened (before anything is negotiated on it).
    def connected(session)
      return if @watches.empty?

      @watches.values.each { |w| follow(w, session) if w.target == :new && !w.watcher.equal?(session) }
    end

    def disconnected(session)
      return if @watches.empty?

      stop(session)
      @watches.values.each do |w|
        next unless w.conns.delete(session.id)

        if w.target == :new then say(w.watcher, "[gmcp #{label(session)}] disconnected")
        else stop(w.watcher, "#{label(session)} disconnected")
        end
      end
    end

    # What of a message's data may be shown.
    def self.shown(package, data)
      return "(hidden)" if package.to_s.match?(/\A(?:char\.login\.credentials|yami\.ui\.(?:hello|resume)\z)/i) # (keys to sign in with)
      return "(#{data.size} characters, not JSON)" if data.is_a?(String)

      data.nil? ? nil : JSON.generate(clean(data))
    end

    def self.clean(value, key = nil)
      case value
      when Hash then value.to_h { |k, v| [k, k.to_s.match?(SECRET) ? "(hidden)" : clean(v, k)] }
      when Array then value.map { |v| clean(v, key) }
      when String then key.to_s.match?(WRITTEN) ? "(#{value.size} characters)" : value
      else value
      end
    end

    private

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def follow(watch, session)
      watch.conns[session.id] = true
      session.protocols.gmcp_tap = ->(dir, package, data) { message(session, dir, package, data) } if session.protocols
      say(watch.watcher, "[gmcp #{label(session)}] connected") if watch.target == :new
    end

    def untap(id)
      return if @watches.values.any? { |w| w.conns.key?(id) }

      p = @engine.sessions[id]&.protocols
      p.gmcp_tap = nil if p
    end

    def message(session, dir, package, data)
      return if @busy

      @busy = true
      text = nil
      @watches.values.each do |w|
        next unless w.conns.key?(session.id)

        if w.watcher.closed? || !allowed?(w.watcher, session) # (somebody they may not see has logged in, or their own role was taken)
          w.conns.delete(session.id)
          untap(session.id)
          w.target == :new ? say(w.watcher, "[gmcp #{label(session)}] not shown from here on") : stop(w.watcher, "you may not watch #{label(session)}")
          next
        end
        next stop(w.watcher, "#{MINUTES} minutes are up") if now > w.ends
        next stop(w.watcher, "#{MAX_MESSAGES} messages shown") if w.left <= 0
        next unless room?(w)

        text ||= begin
          body = self.class.shown(package, data)
          body = "#{body[0, WIDTH]}... (#{body.size} characters)" if body && body.size > WIDTH
          "#{dir == :out ? 'sent' : 'received'} #{package}#{" #{body}" if body}"
        end
        w.left -= 1
        say(w.watcher, "[gmcp #{label(session)}] #{text}")
      end
    ensure
      @busy = false
    end

    # At most PER_SECOND lines a second; what is left out is counted.
    def room?(w)
      if w.second != now.to_i
        say(w.watcher, "[gmcp] #{w.skipped} more not shown") if w.skipped.positive?
        w.second = now.to_i
        w.shown = w.skipped = 0
      end
      return w.shown += 1 if w.shown < PER_SECOND

      w.skipped += 1
      false
    end

    def label(session) = session.character&.name || session.account&.name || "connection #{session.id}"

    def say(session, text) = (session.send_line("{cyan}#{ANSI.escape(text)}{x}") unless session.closed?)
  end
end
