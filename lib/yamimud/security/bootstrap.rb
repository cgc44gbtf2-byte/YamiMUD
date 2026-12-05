# frozen_string_literal: true

module YamiMUD
  module Security
    # Secure first-owner setup.
    #
    # While no account holds the owner role, the engine creates a one-time
    # token, stores only its SHA-256 in data/bootstrap.json and shows the
    # token to the operator (server console/log and data/bootstrap_token,
    # both readable only by the server's user). Someone with shell access
    # claims ownership in game with `bootstrap <token>`; the token is then
    # destroyed. Alternatively an owner can be created offline with
    # `bin/yamimud --create-owner NAME`.
    #
    # Unlike "first account becomes owner", nobody who merely connects first
    # to a fresh server can take it over.
    class Bootstrap
      STATE = "bootstrap.json"
      TOKEN_FILE = "bootstrap_token"
      TTL = 7 * 86_400

      def initialize(store:, data_dir:)
        @store = store
        @data_dir = data_dir
      end

      def token_path = File.join(@data_dir, TOKEN_FILE)
      def active? = !@store.read_json(STATE).nil?

      # Issues a token if none is active; returns the plaintext token when a
      # new one was created (nil otherwise).
      def ensure_token!
        state = @store.read_json(STATE)
        return nil if state && Time.now.to_i < state["expires_at"].to_i

        token = SecureRandom.alphanumeric(24)
        @store.write_json(STATE, { "sha256" => OpenSSL::Digest::SHA256.hexdigest(token),
                                   "created_at" => Time.now.utc.iso8601, "expires_at" => Time.now.to_i + TTL })
        AtomicFile.write(token_path, "#{token}\n", keep_previous: false)
        File.chmod(0o600, token_path)
        token
      end

      def valid?(token)
        state = @store.read_json(STATE) or return false
        return false if Time.now.to_i >= state["expires_at"].to_i

        expected = state["sha256"].to_s
        actual = OpenSSL::Digest::SHA256.hexdigest(token.to_s.strip)
        expected.bytesize == actual.bytesize && OpenSSL.fixed_length_secure_compare(actual, expected)
      end

      def consume!
        @store.delete(STATE) if @store.exist?(STATE)
        FileUtils.rm_f(token_path)
      end
    end
  end
end
