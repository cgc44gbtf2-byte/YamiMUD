# frozen_string_literal: true

module YamiMUD
  # Base class for all engine errors.
  class Error < StandardError; end

  # Invalid or missing configuration.
  class ConfigError < Error; end

  # Persistence failures (I/O errors, corrupt files, invalid paths).
  class StorageError < Error; end

  # An actor attempted something its role does not allow.
  class PermissionDenied < Error; end

  # A user-facing command failure. The message is shown to the player verbatim.
  class CommandError < Error; end

  # Invalid data supplied by a builder, player or content pack.
  class ValidationError < Error; end

  # Content pack failed to load or is inconsistent.
  class ContentError < Error; end

  # Content code attempted a restricted operation (shell, fork, exec...).
  # A StandardError on purpose, so every isolation boundary contains it.
  class ContentSecurityError < Error; end
end
