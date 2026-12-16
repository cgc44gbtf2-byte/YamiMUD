# frozen_string_literal: true

module YamiMUD
  module Deployment
    # Configuration helpers and credential protection for the deployment
    # subsystem. Secrets are never logged, returned by commands, or sent to
    # Studio.
    module ConfigHelpers
      REPO_SLUG_PATTERN = /\A[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\z/
      REF_PATTERN = /\A[A-Za-z0-9_.\/-]{1,128}\z/
      DEFAULT_ALLOWED_HOSTS = %w[
        api.github.com
        github.com
        codeload.github.com
        objects.githubusercontent.com
      ].freeze
      SECRET_KEYS = %w[token github_token webhook_secret auth_token password secret notify_url].freeze # (webhook URLs often embed a secret)

      module_function

      def valid_repo_slug?(repo)
        return false unless repo.is_a?(String)
        return false if repo.include?("..") || repo.start_with?(".") || repo.end_with?(".")

        REPO_SLUG_PATTERN.match?(repo)
      end

      def valid_ref?(ref)
        return false unless ref.is_a?(String)
        return false if ref.empty? || ref.include?("..") || ref.start_with?("-") || ref.start_with?("/")

        REF_PATTERN.match?(ref)
      end

      def allowed_hosts(config)
        extra = Array(config["deployment.allowed_hosts"]).map(&:to_s).reject(&:empty?)
        (DEFAULT_ALLOWED_HOSTS + extra).uniq
      end

      def validate_url!(url, config)
        uri = URI.parse(url.to_s)
        raise ValidationError, "deployment URL must use https: #{redact_text(url.to_s)}" unless uri.is_a?(URI::HTTPS)

        hosts = allowed_hosts(config)
        unless hosts.include?(uri.host.to_s.downcase)
          raise ValidationError, "unapproved repository/artifact host: #{uri.host}"
        end

        uri
      rescue URI::InvalidURIError => e
        raise ValidationError, "invalid deployment URL: #{e.message}"
      end

      # Resolves the GitHub API token from the configured environment variable
      # or a 0600-protected file under shared/secrets/. Never stored in config.
      def resolve_token(config, layout: nil)
        env_name = config["deployment.token_env"].to_s.strip
        if !env_name.empty? && ENV[env_name] && !ENV[env_name].strip.empty?
          return ENV[env_name].strip
        end

        token_file = config["deployment.token_file"].to_s.strip
        return nil if token_file.empty?

        path = if layout && !token_file.start_with?("/")
                 layout.safe_join!(layout.secrets_dir, token_file)
               else
                 File.expand_path(token_file, config.root)
               end
        return nil unless File.file?(path)

        if config["security.restrict_permissions"] && (File.stat(path).mode & 0o077).positive?
          raise ValidationError, "deployment token file #{File.basename(path)} has insecure permissions (must be 0600)"
        end

        val = File.read(path).strip
        val.empty? ? nil : val
      end

      def token_configured?(config, layout: nil)
        !resolve_token(config, layout: layout).nil?
      rescue ValidationError
        false
      end

      # Returns a safe copy of deployment config with all secret values
      # redacted and only credential status reported.
      def redacted_config(config, layout: nil)
        raw = config["deployment"]
        copy = deep_redact(raw.is_a?(Hash) ? raw : {})
        copy["token_configured"] = token_configured?(config, layout: layout)
        copy
      end

      def deep_redact(obj)
        case obj
        when Hash
          obj.each_with_object({}) do |(k, v), out|
            key = k.to_s
            if SECRET_KEYS.any? { |sk| key.downcase.include?(sk) && !key.end_with?("_env", "_file", "_configured") }
              out[key] = v.nil? || v.to_s.empty? ? nil : "[REDACTED]"
            else
              out[key] = deep_redact(v)
            end
          end
        when Array
          obj.map { |v| deep_redact(v) }
        else
          obj
        end
      end

      # A configuration a background worker can load: every value whose key
      # names a secret outright is dropped (nil). Unlike deep_redact it
      # keeps settings that merely mention one ("password_algorithm").
      def strip_secrets(obj)
        case obj
        when Hash then obj.to_h { |k, v| [k, SECRET_KEYS.include?(k.to_s.downcase) ? nil : strip_secrets(v)] }
        when Array then obj.map { |v| strip_secrets(v) }
        else obj
        end
      end

      def redact_text(text, secrets = [])
        s = text.to_s.dup
        Array(secrets).compact.reject(&:empty?).each { |sec| s.gsub!(sec, "[REDACTED]") }
        s.gsub!(/(gh[pousr]_[A-Za-z0-9_]{12,}|github_pat_[A-Za-z0-9_]{12,})/, "[REDACTED]")
        s.gsub!(/(Bearer\s+)[A-Za-z0-9._-]+/i, '\1[REDACTED]')
        s
      end

      def running_as_root?
        Process.euid.zero?
      rescue StandardError
        false
      end
    end
  end
end
