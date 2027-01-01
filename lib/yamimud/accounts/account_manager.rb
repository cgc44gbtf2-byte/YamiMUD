# frozen_string_literal: true

module YamiMUD
  # Loads, caches, creates and authenticates accounts (accounts/<name>.json).
  class AccountManager
    DIR = "accounts"
    RESERVED = %w[new quit exit system yami yamimud everyone someone nobody].freeze

    def initialize(store:, config:)
      @store = store
      @config = config
      @cache = {}
    end

    def path(name) = "#{DIR}/#{name.to_s.downcase}.json"

    def valid_name?(name) = Account.valid_name?(name) && !RESERVED.include?(name.to_s.downcase)

    def exists?(name) = valid_name?(name) && (@cache.key?(name.downcase) || @store.exist?(path(name)))

    def find(name)
      return nil unless valid_name?(name)

      key = name.downcase
      return @cache[key] if @cache[key]

      # Only accounts that exist are cached: a miss must not make the name
      # look taken to #exists? (a mistyped login, then creating it).
      h = @store.read_json(path(name))
      h && (@cache[key] = Account.from_h(h))
    end

    def any? = !@cache.empty? || !@store.list(DIR).empty?

    def validate_new!(name, password)
      raise ValidationError, "Account names are 3-20 letters or digits, starting with a letter." unless valid_name?(name)
      raise ValidationError, "That account name is taken." if exists?(name)

      validate_password!(password, name)
    end

    # Synchronous creation (CLI tools and tests; the server hashes in workers).
    def create(name, password, role: nil)
      validate_new!(name, password)
      create_with_hash(name, Password.create_with(policy, password), role: role)
    end

    # New accounts are players. The only exception is the development-only
    # `security.dev_first_account_owner`, which config validation restricts
    # to servers listening on loopback addresses. Owners are otherwise made
    # with the bootstrap token or `bin/yamimud --create-owner`.
    def create_with_hash(name, digest, role: nil)
      account = build(name, digest, role: role)
      save(account)
      register(account)
    end

    # Validates and builds a new account without writing it.
    def build(name, digest, role: nil)
      raise ValidationError, "That account name is taken." if exists?(name)

      role ||= dev_owner_bootstrap? && !any? ? "owner" : "player"
      Account.new(name: name, password_hash: digest, role: role)
    end

    # Makes a freshly persisted account known (cache, logs).
    def register(account)
      name = account.name
      role = account.role
      @cache[account.key] = account
      Log.info("account created: #{name} (role #{role})")
      Log.audit("account #{name} created with role #{role}") unless role == "player"
      account
    end

    def dev_owner_bootstrap? = @config["security.dev_first_account_owner"] || @config["security.first_account_owner"]

    def each_account
      return enum_for(:each_account) unless block_given?

      @store.list(DIR).each do |rel|
        h = @store.read_json(rel)
        yield(@cache[h["name"].to_s.downcase] || Account.from_h(h)) if h
      rescue StorageError => e
        Log.error("#{rel}: #{e.message}")
      end
    end

    # Accounts with a role above player, the highest first. All accounts are
    # read once, the first time somebody asks; after that every account saved
    # is looked at, so that who is promoted or demoted is there or gone at once.
    # (reading many of them: in a job, which takes turns with the game)
    def staff
      @staff ||= {}
      unless @staff_known
        each_account do |a|
          Jobs.checkpoint
          @staff[a.key] = true unless a.role == "player"
        end
        @staff_known = true
      end
      list = @staff.keys.filter_map { |k| find(k) }.reject { |a| a.role == "player" || a.banned }
      list.sort_by { |a| [-Permissions.rank(a.role), a.name.downcase] }
    end

    def staff_known? = @staff_known == true

    def any_owner? = each_account.any? { |a| a.role == "owner" }

    def policy = (@policy ||= Password::Policy.from_config(@config))

    # Returns the account on success, nil otherwise (never reveals which part failed).
    def authenticate(name, password)
      account = find(name)
      unless account && Password.verify(password, account.password_hash)
        Password.verify(password, dummy_hash) unless account # keep timing similar
        return nil
      end
      if Password.needs_rehash?(account.password_hash, policy)
        account.password_hash = Password.create_with(policy, password)
        save(account)
      end
      account
    end

    def change_password(account, new_password)
      validate_password!(new_password, account.name)
      account.password_hash = Password.create_with(policy, new_password)
      save(account)
    end

    # A real hash of a random password, verified when the account does not
    # exist so responses take the same time either way.
    def dummy_hash = (@dummy_hash ||= Password.create_with(policy, SecureRandom.hex(8)))

    def validate_password!(password, name)
      min = @config["security.min_password_length"]
      raise ValidationError, "Passwords must be at least #{min} characters." if password.to_s.length < min
      raise ValidationError, "That password is too long." if password.to_s.bytesize > Password::MAX_LENGTH
      raise ValidationError, "Your password must differ from your account name." if password.to_s.casecmp?(name.to_s)
    end

    def save(account, tx = nil)
      @staff[account.key] = true if @staff && account.role != "player"
      if tx
        tx.write_json(path(account.name), account.to_h)
      else
        @store.write_json(path(account.name), account.to_h)
      end
    end

  end
end
