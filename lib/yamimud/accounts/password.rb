# frozen_string_literal: true

module YamiMUD
  # Password hashing with per-password random salt and constant-time checks.
  #
  # Formats:
  #   scrypt$N$r$p$salt$hash            (default; memory-hard)
  #   pbkdf2-sha256$iterations$salt$hash (legacy; verified and upgraded)
  #
  # A Policy describes the current target; `needs_rehash?` tells the account
  # manager to upgrade a hash on the next successful login.
  module Password
    ALGORITHM = "pbkdf2-sha256"
    SCRYPT = "scrypt"
    MAX_LENGTH = 256

    # The configured hashing target.
    Policy = Struct.new(:algorithm, :scrypt_n, :scrypt_r, :scrypt_p, :pbkdf2_iterations, keyword_init: true) do
      def self.from_config(config)
        new(algorithm: config["security.password_algorithm"], scrypt_n: config["security.scrypt_n"],
            scrypt_r: config["security.scrypt_r"], scrypt_p: config["security.scrypt_p"],
            pbkdf2_iterations: config["security.pbkdf2_iterations"])
      end

      def to_h = super.transform_keys(&:to_s)
    end

    module_function

    def create(password, iterations: 120_000, algorithm: "pbkdf2", scrypt_n: 2**15, scrypt_r: 8, scrypt_p: 1)
      salt = SecureRandom.random_bytes(16)
      if algorithm.to_s == SCRYPT
        digest = OpenSSL::KDF.scrypt(password.to_s, salt: salt, N: scrypt_n, r: scrypt_r, p: scrypt_p, length: 32)
        [SCRYPT, scrypt_n, scrypt_r, scrypt_p, b64(salt), b64(digest)].join("$")
      else
        digest = derive(password, salt, iterations, 32)
        [ALGORITHM, iterations, b64(salt), b64(digest)].join("$")
      end
    end

    def create_with(policy, password)
      create(password, algorithm: policy.algorithm, iterations: policy.pbkdf2_iterations, scrypt_n: policy.scrypt_n,
                       scrypt_r: policy.scrypt_r, scrypt_p: policy.scrypt_p)
    end

    def verify(password, stored)
      return false if password.to_s.bytesize > MAX_LENGTH

      parts = stored.to_s.split("$")
      case parts.first
      when ALGORITHM
        _, iter, salt_b64, hash_b64 = parts
        return false unless iter.to_i.positive? && salt_b64 && hash_b64

        expected = hash_b64.unpack1("m0")
        actual = derive(password, salt_b64.unpack1("m0"), iter.to_i, expected.bytesize)
      when SCRYPT
        _, n, r, p, salt_b64, hash_b64 = parts
        return false unless n.to_i > 1 && r.to_i.positive? && p.to_i.positive? && salt_b64 && hash_b64
        return false if n.to_i > 2**20 || r.to_i > 32 || p.to_i > 16 # refuse absurd stored costs

        expected = hash_b64.unpack1("m0")
        actual = OpenSSL::KDF.scrypt(password.to_s, salt: salt_b64.unpack1("m0"), N: n.to_i, r: r.to_i, p: p.to_i,
                                                    length: expected.bytesize)
      else
        return false
      end
      return false unless actual.bytesize == expected.bytesize && !expected.empty?

      OpenSSL.fixed_length_secure_compare(actual, expected)
    rescue ArgumentError, OpenSSL::KDF::KDFError
      false
    end

    # Accepts a Policy or (legacy) a PBKDF2 iteration count.
    def needs_rehash?(stored, policy)
      parts = stored.to_s.split("$")
      return parts[1].to_i < policy if policy.is_a?(Integer)
      return true if parts.first != (policy.algorithm.to_s == SCRYPT ? SCRYPT : ALGORITHM)

      if parts.first == SCRYPT
        parts[1].to_i < policy.scrypt_n.to_i || parts[2].to_i < policy.scrypt_r.to_i
      else
        parts[1].to_i < policy.pbkdf2_iterations.to_i
      end
    end

    def derive(password, salt, iterations, length)
      OpenSSL::KDF.pbkdf2_hmac(password.to_s, salt: salt, iterations: iterations, length: length, hash: "sha256")
    end

    def b64(bytes) = [bytes].pack("m0")
  end
end
