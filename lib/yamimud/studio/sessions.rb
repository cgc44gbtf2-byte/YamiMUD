# frozen_string_literal: true

module YamiMUD
  module Studio
    # Studio logins: an unguessable token in an HttpOnly, SameSite=Strict
    # cookie, plus a separate CSRF token the page sends back in a header.
    # Sessions live in memory only (a restart logs everyone out), expire
    # after studio.session_idle seconds without use and studio.session_max
    # seconds in all. The account's role is re-read on every request, so a
    # demotion takes effect at once.
    class Sessions
      COOKIE = "yamimud_studio"

      # The per-login state. It also stands in for a game session where the
      # building helpers expect one (draft_area, draft_cursor, draft_geo).
      class Session
        attr_reader :token, :csrf, :account_name, :created_at, :host
        attr_accessor :seen_at, :draft_area, :draft_cursor, :draft_geo

        def initialize(account_name, host)
          @token = SecureRandom.urlsafe_base64(32)
          @csrf = SecureRandom.urlsafe_base64(24)
          @account_name = account_name.downcase
          @host = host
          @created_at = @seen_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end
      end

      def initialize(engine)
        @engine = engine
        @by_token = {}
      end

      def idle = (@engine.config["studio.session_idle"] || 1800).to_f
      def max_age = (@engine.config["studio.session_max"] || 43_200).to_f
      def size = @by_token.size

      def create(account, host)
        mine = @by_token.values.select { |s| s.account_name == account.name.downcase }.sort_by(&:seen_at)
        mine.first([mine.size - 9, 0].max).each { |s| @by_token.delete(s.token) } # at most 10 per account
        s = Session.new(account.name, host)
        @by_token[s.token] = s
        s
      end

      def find(token)
        return nil unless token.is_a?(String) && token.bytesize.between?(20, 100)

        s = @by_token[token] or return nil
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        if now - s.seen_at > idle || now - s.created_at > max_age
          @by_token.delete(token)
          return nil
        end
        s.seen_at = now
        s
      end

      def delete(token) = @by_token.delete(token)

      def expire!
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        return if @last_sweep && now - @last_sweep < 30

        @last_sweep = now
        @by_token.delete_if { |_, s| now - s.seen_at > idle || now - s.created_at > max_age }
      end

      def csrf_ok?(session, given)
        given.is_a?(String) && given.bytesize == session.csrf.bytesize &&
          OpenSSL.fixed_length_secure_compare(given, session.csrf)
      end
    end
  end
end
