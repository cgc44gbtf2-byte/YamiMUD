# frozen_string_literal: true

module YamiMUD
  class Engine
    # Persists login rate-limit state (lockouts, blocks) across restarts
    # and copyovers as remaining times.
    module RateLimitState
      def rate_limit_doc = { "saved_at" => Time.now.to_f, "state" => @rate_limiter.to_h }

      private

      def load_rate_limits
        doc = @store.read_json(RATE_LIMITS) or return
        @rate_limiter.restore(doc["state"] || {}, elapsed: [Time.now.to_f - doc["saved_at"].to_f, 0].max)
      rescue StorageError => e
        Log.warn("rate limit state unreadable (#{e.message}); starting fresh")
      end

      def save_rate_limits_async
        @store.transaction_async(label: "rate limits") { |tx| tx.write_json(RATE_LIMITS, rate_limit_doc) }
      end
    end
  end
end
