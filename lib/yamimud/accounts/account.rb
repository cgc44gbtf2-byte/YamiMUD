# frozen_string_literal: true

module YamiMUD
  # A login identity. Holds credentials, role and the names of its characters.
  class Account
    NAME_PATTERN = /\A[A-Za-z][A-Za-z0-9]{2,19}\z/

    attr_reader :name, :created_at
    attr_accessor :password_hash, :role, :characters, :banned, :last_login, :last_host, :settings

    def self.valid_name?(name) = NAME_PATTERN.match?(name.to_s)

    def self.from_h(h)
      new(name: h.fetch("name"), password_hash: h.fetch("password_hash"), role: h["role"] || "player",
          characters: h["characters"] || [], banned: h["banned"] || false, created_at: h["created_at"],
          last_login: h["last_login"], last_host: h["last_host"], settings: h["settings"] || {})
    end

    def initialize(name:, password_hash:, role: "player", characters: [], banned: false, created_at: nil,
                   last_login: nil, last_host: nil, settings: {})
      @name = name
      @password_hash = password_hash
      @role = Permissions.valid_role?(role) ? role : "player"
      @characters = characters
      @banned = banned
      @created_at = created_at || Time.now.utc.iso8601
      @last_login = last_login
      @last_host = last_host
      @settings = settings
    end

    def key = name.downcase
    def allowed?(capability) = Permissions.allowed?(role, capability)
    def owns_character?(char_name) = characters.any? { |c| c.casecmp?(char_name.to_s) }

    def to_h
      {
        "name" => name, "password_hash" => password_hash, "role" => role, "characters" => characters,
        "banned" => banned, "created_at" => created_at, "last_login" => last_login,
        "last_host" => last_host, "settings" => settings
      }
    end
  end
end
