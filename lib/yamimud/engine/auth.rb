# frozen_string_literal: true

module YamiMUD
  class Engine
    # Asynchronous authentication: password hashing runs in worker
    # processes, rate limits apply across reconnects, and results come back
    # on the game loop. The session is marked busy meanwhile, so its further
    # input waits in the queue instead of racing the result.
    module Auth
      # Yields the account or nil. Never reveals which check failed.
      def authenticate(session, name, password, &callback)
        if (wait = @rate_limiter.login_blocked(ip: session.host, account: name))
          @metrics.increment("auth.blocked")
          Log.warn("login for #{name} from #{session.host} refused: rate limited (#{wait}s)")
          return callback.call(nil, :blocked)
        end
        account = begin
          @accounts.find(name)
        rescue StorageError => e
          Log.exception(e, "loading account #{name}")
          nil
        end
        stored = account&.password_hash || @accounts.dummy_hash
        session.busy = true
        @hash_pool.verify(password, stored) do |ok|
          session.busy = false
          next if session.closed?

          if ok && account
            @rate_limiter.login_succeeded(ip: session.host, account: name)
            @metrics.increment("auth.success")
            rehash(account, password) if Password.needs_rehash?(account.password_hash, @password_policy)
            callback.call(account, nil)
          else
            @rate_limiter.login_failed(ip: session.host, account: name)
            @metrics.increment("auth.failures")
            callback.call(nil, :invalid)
          end
        end
      end

      # Yields [account, nil] or [nil, error_message].
      def create_account(session, name, password, &callback)
        @accounts.validate_new!(name, password)
        session.busy = true
        @hash_pool.hash(password, @password_policy) do |digest|
          session.busy = false
          next if session.closed?

          account = begin
            @accounts.build(name, digest)
          rescue ValidationError => e
            next callback.call(nil, e.message)
          end
          session.busy = true
          @store.transaction_async(label: "create account #{name}", callback: lambda { |error|
            session.busy = false
            if error
              callback.call(nil, "Your account could not be saved; please try again later.")
            else
              callback.call(@accounts.register(account), nil)
            end
          }) { |tx| @accounts.save(account, tx) }
        end
      rescue ValidationError => e
        callback.call(nil, e.message)
      end

      def change_password(session, account, new_password, &callback)
        @accounts.validate_password!(new_password, account.name)
        session.busy = true
        @hash_pool.hash(new_password, @password_policy) do |digest|
          session.busy = false
          previous = account.password_hash
          account.password_hash = digest
          @store.transaction_async(label: "password #{account.name}", callback: lambda { |error|
            if error
              account.password_hash = previous
              callback.call("the change could not be saved")
            else
              Log.audit("password changed for #{account.name} from #{session.host}")
              callback.call(nil)
            end
          }) { |tx| @accounts.save(account, tx) }
        end
      rescue ValidationError => e
        callback.call(e.message)
      end

      def verify_password(session, account, password, &callback)
        session.busy = true
        @hash_pool.verify(password, account.password_hash) do |ok|
          session.busy = false
          callback.call(ok)
        end
      end

      # In-game owner bootstrap with the one-time token.
      def claim_bootstrap(session, token)
        account = session.account or return false
        return false unless @bootstrap.valid?(token)

        account.role = "owner"
        @accounts.save(account)
        @bootstrap.consume!
        Log.audit("BOOTSTRAP #{account.name} claimed the owner role from #{session.host}")
        true
      end

      private

      def rehash(account, password)
        @hash_pool.hash(password, @password_policy) do |digest|
          account.password_hash = digest
          @store.transaction_async(label: "rehash #{account.name}") { |tx| @accounts.save(account, tx) }
          Log.info("upgraded password hash for #{account.name}")
        end
      end

      def setup_bootstrap
        @bootstrap = Security::Bootstrap.new(store: @store, data_dir: @data_dir)
        if @accounts.any_owner?
          @bootstrap.consume! if @bootstrap.active?
          return
        end
        token = @bootstrap.ensure_token!
        msg = if token
                "No owner account exists. Log in and type:  bootstrap #{token}   " \
                  "(also saved in #{@bootstrap.token_path}; or use bin/yamimud --create-owner NAME)"
              else
                "No owner account exists. The bootstrap token is in #{@bootstrap.token_path}"
              end
        Log.warn(msg)
        warn("[YamiMUD] #{msg}") unless config["logging.stdout"]
      end
    end
  end
end
