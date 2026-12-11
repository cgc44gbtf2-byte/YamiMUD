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

  # Content code raised something no boundary expects: a bare Exception,
  # Interrupt or another SignalException (the engine traps its own signals,
  # so inside content these come from code), NoMemoryError, SecurityError.
  # Guard.section turns them into this, so they are contained like any
  # other content failure instead of stopping the game loop. The original
  # is its cause.
  class ContentFailure < Error; end
end

module YamiMUD
  # Runs a step that may fail without stopping its caller (cleanup, a
  # side effect after the main change). An engine refusal (a
  # YamiMUD::Error: "you can't unequip that now") is expected and ignored;
  # anything else is a bug, logged with its backtrace (at most a few
  # times per step, so a hot path can't flood the log) and then ignored
  # too. Returns the block's value, or nil if it failed.
  # Forgets how often each step failed (tests: so one test's failures
  # can't use up the logging of the next one's).
  def self.reset_best_effort! = @best_effort_seen = nil

  def self.best_effort(what)
    yield
  rescue Error
    nil
  rescue StandardError => e
    @best_effort_seen ||= Hash.new(0)
    key = "#{what}|#{e.class}"
    n = (@best_effort_seen[key] += 1)
    Log.exception(e, "#{what} (ignored)") if n <= 3 || (n & (n - 1)).zero? # 1, 2, 3, 4, 8, 16, ...
    nil
  end
end
