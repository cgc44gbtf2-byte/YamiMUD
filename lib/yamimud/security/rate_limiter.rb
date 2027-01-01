# frozen_string_literal: true

module YamiMUD
  module Security
    # In-memory abuse limits that survive reconnecting:
    #
    # * new connections per IP per minute;
    # * failed logins per IP in a sliding window (then the IP is blocked);
    # * consecutive failed logins per account (then the account is locked
    #   with exponential back-off). Locks are temporary so an attacker cannot
    #   permanently lock a victim out, and messages never reveal which limit
    #   applied or whether an account exists.
    class RateLimiter
      def initialize(clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, connections_per_minute: 30,
                     ip_failures: 10, ip_window: 600, ip_block: 900, account_failures: 5,
                     account_lock_base: 30, account_lock_max: 3600)
        @clock = clock
        @conn_limit = connections_per_minute
        @ip_failures = ip_failures
        @ip_window = ip_window
        @ip_block = ip_block
        @account_failures = account_failures
        @lock_base = account_lock_base
        @lock_max = account_lock_max
        @connections = Hash.new { |h, k| h[k] = [] }
        @ip_fail = Hash.new { |h, k| h[k] = [] }
        @ip_blocked_until = {}
        @acct_fail = Hash.new(0)
        @acct_locked_until = {}
      end

      def self.from_config(config)
        new(connections_per_minute: config["security.connections_per_minute"],
            ip_failures: config["security.ip_failure_limit"], account_failures: config["security.account_failure_limit"])
      end

      def allow_connection?(ip)
        now = @clock.call
        list = @connections[ip]
        list.shift while list.first && list.first < now - 60
        return false if list.size >= @conn_limit

        list << now
        true
      end

      # A connection that only fetched a page of the web client is not one to
      # play with, and does not count against the limit; up to PAGES times
      # as many of them a minute, after which they do.
      PAGES = 6

      def page_served(ip)
        now = @clock.call
        list = (@pages ||= Hash.new { |h, k| h[k] = [] })[ip]
        list.shift while list.first && list.first < now - 60
        return if list.size >= @conn_limit * PAGES

        list << now
        @connections[ip].pop if @connections.key?(ip)
      end

      # Seconds until a login attempt is allowed, or nil if allowed now.
      def login_blocked(ip:, account:)
        now = @clock.call
        waits = []
        waits << (@ip_blocked_until[ip] - now) if @ip_blocked_until[ip] && @ip_blocked_until[ip] > now
        key = account.to_s.downcase
        waits << (@acct_locked_until[key] - now) if @acct_locked_until[key] && @acct_locked_until[key] > now
        waits.empty? ? nil : waits.max.ceil
      end

      def login_failed(ip:, account:)
        now = @clock.call
        list = @ip_fail[ip]
        list.shift while list.first && list.first < now - @ip_window
        list << now
        if list.size >= @ip_failures
          @ip_blocked_until[ip] = now + @ip_block
          Log.warn("login: blocking #{ip} for #{@ip_block}s after #{list.size} failures")
        end
        key = account.to_s.downcase
        n = (@acct_fail[key] += 1)
        return unless n >= @account_failures

        lock = [@lock_base * (2**(n - @account_failures)), @lock_max].min
        @acct_locked_until[key] = now + lock
        Log.warn("login: account #{key} locked for #{lock}s after #{n} consecutive failures")
      end

      def login_succeeded(ip:, account:)
        @acct_fail.delete(account.to_s.downcase)
        @acct_locked_until.delete(account.to_s.downcase)
        @ip_fail.delete(ip)
      end

      # Serialisable state (relative times, so it survives a restart).
      def to_h
        now = @clock.call
        {
          "ip_blocked" => @ip_blocked_until.transform_values { |t| (t - now).round(1) }.select { |_, v| v.positive? },
          "account_locked" => @acct_locked_until.transform_values { |t| (t - now).round(1) }.select { |_, v| v.positive? },
          "account_failures" => @acct_fail.dup,
          "ip_failures" => @ip_fail.transform_values { |l| l.map { |t| (now - t).round(1) } }.reject { |_, v| v.empty? }
        }
      end

      # `elapsed`: wall-clock seconds since the state was saved.
      def restore(h, elapsed: 0)
        now = @clock.call
        (h["ip_blocked"] || {}).each { |k, v| @ip_blocked_until[k] = now + v - elapsed if v - elapsed > 0 }
        (h["account_locked"] || {}).each { |k, v| @acct_locked_until[k] = now + v - elapsed if v - elapsed > 0 }
        (h["account_failures"] || {}).each { |k, v| @acct_fail[k] = v.to_i }
        (h["ip_failures"] || {}).each do |k, ages|
          kept = ages.map { |a| a + elapsed }.select { |a| a < @ip_window }
          @ip_fail[k] = kept.map { |a| now - a }.sort unless kept.empty?
        end
        self
      end

      # Drops stale entries (called periodically).
      def prune!
        now = @clock.call
        @connections.delete_if { |_, l| l.empty? || l.last < now - 60 }
        @pages&.delete_if { |_, l| l.empty? || l.last < now - 60 }
        @ip_fail.delete_if { |_, l| l.empty? || l.last < now - @ip_window }
        @ip_blocked_until.delete_if { |_, t| t < now }
        @acct_locked_until.delete_if { |_, t| t < now }
      end
    end
  end
end
