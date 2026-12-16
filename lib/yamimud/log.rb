# frozen_string_literal: true

module YamiMUD
  # Process-wide logging facade. Every exception swallowed by an isolation
  # boundary is logged here with a short incident id that is also shown to the
  # affected player, so reports can be matched to log entries.
  module Log
    FORMATTER = proc do |severity, time, _prog, msg|
      "#{time.utc.strftime('%Y-%m-%dT%H:%M:%S.%3NZ')} #{severity.ljust(5)} #{msg}\n"
    end

    LEVELS = %w[debug info warn error fatal].freeze

    # Fans log writes out to several IO targets.
    class MultiIO
      def initialize(*targets)
        @targets = targets
      end

      def write(*args)
        @targets.each do |t|
          t.write(*args)
        rescue IOError, SystemCallError
          nil
        end
      end

      def close
        @targets.each do |t|
          next if t == $stdout || t == $stderr

          t.close
        rescue IOError
          nil
        end
      end
    end

    class << self
      attr_writer :logger

      def logger
        @logger ||= ::Logger.new($stdout).tap { |l| l.formatter = FORMATTER }
      end

      def setup(level: "info", file: nil, stdout: true)
        targets = []
        targets << $stdout if stdout
        if file
          FileUtils.mkdir_p(File.dirname(file))
          f = File.open(file, File::WRONLY | File::APPEND | File::CREAT, 0o600)
          f.sync = true
          targets << f
        end
        io = targets.empty? ? File.open(File::NULL, "w") : MultiIO.new(*targets)
        l = ::Logger.new(io)
        l.level = LEVELS.include?(level.to_s) ? level.to_s : "info"
        l.formatter = FORMATTER
        @logger = l
      end

      def null!
        @logger = ::Logger.new(File::NULL)
        @audit = nil
      end

      # Security-relevant actions (role changes, bans, kicks, bootstrap,
      # copyovers, reloads, shutdowns) go to a separate append-only file as
      # well as the main log.
      def setup_audit(file)
        FileUtils.mkdir_p(File.dirname(file), mode: 0o700)
        f = File.open(file, File::WRONLY | File::APPEND | File::CREAT, 0o600)
        f.sync = true
        @audit = ::Logger.new(f)
        @audit.formatter = FORMATTER
      end

      def audit(msg)
        logger.info("AUDIT #{msg}")
        @audit&.info(msg)
      end

      def debug(msg) = logger.debug(msg)
      def info(msg) = logger.info(msg)
      def warn(msg) = logger.warn(msg)
      def error(msg)
        @error_count = error_count + 1
        logger.error(msg)
      end

      def fatal(msg)
        @error_count = error_count + 1
        logger.fatal(msg)
      end

      # Errors and exceptions logged by this process (a deployment's health
      # check compares it with the count when the engine was created).
      def error_count = @error_count || 0

      # Logs an exception with backtrace and returns a short incident id.
      def exception(error, context = nil)
        incident = SecureRandom.hex(4)
        @error_count = error_count + 1
        trace = (error.backtrace || []).first(20).join("\n    ")
        prefix = context ? "#{context}: " : ""
        logger.error("[incident #{incident}] #{prefix}#{error.class}: #{error.message}\n    #{trace}")
        incident
      rescue StandardError
        incident
      end
    end
  end
end
