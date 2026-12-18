# frozen_string_literal: true

module YamiMUD
  # Fault injection points for tests. Production code calls
  # `Faults.check!(:point, **context)` at places where real-world failures
  # can happen (disk writes, journal appends, content registration...).
  # With nothing registered the check is a single hash lookup.
  #
  #   YamiMUD::Faults.inject(:journal_append) { raise Errno::ENOSPC }
  #   ...
  #   YamiMUD::Faults.clear!
  module Faults
    POINTS = %i[atomic_write atomic_rename journal_append adoption_rename expansion_apply apply_op writer_job loader_apply hash_worker
                content_transaction deployment_activation deployment_copyover content_swap content_pins
                migration_state].freeze
    # (real-process tests) YAMIMUD_TEST_CRASH_AT=<point> makes the process
    # kill itself with SIGKILL at that point: a power loss, no cleanup.
    CRASH_ENV = "YAMIMUD_TEST_CRASH_AT"
    DELAY_ENV = "YAMIMUD_TEST_DELAY_AT"

    @handlers = {}
    @mutex = Mutex.new

    class << self
      def inject(point, times: nil, &block)
        raise ArgumentError, "unknown fault point #{point}" unless POINTS.include?(point)

        @mutex.synchronize { @handlers[point] = { block: block, remaining: times } }
      end

      def clear!(point = nil)
        @mutex.synchronize { point ? @handlers.delete(point) : @handlers.clear }
      end

      def active? = !@handlers.empty?

      def crash_point!(name)
        return unless ENV[CRASH_ENV] && ENV[CRASH_ENV] == name.to_s

        $stderr.puts("[faults] crashing at #{name} (#{CRASH_ENV})")
        kill = -> { Process.kill("KILL", Process.pid) }
        defined?(Security::Guard) ? Security::Guard.privileged(&kill) : kill.call
        sleep 10
      end

      # Test-only: YAMIMUD_TEST_DELAY_AT="<name>=<seconds>" makes the
      # process pause there (a slow step, e.g. a slow boot). Never set in
      # production; a no-op without the variable.
      def delay_point!(name)
        spec = ENV[DELAY_ENV]
        return unless spec

        want, secs = spec.split("=", 2)
        return unless want == name.to_s && secs.to_f.positive?

        $stderr.puts("[faults] pausing #{secs.to_f}s at #{name} (#{DELAY_ENV})")
        sleep secs.to_f.clamp(0, 600)
      end

      def check!(point, **context)
        return if @handlers.empty?

        handler = @mutex.synchronize do
          h = @handlers[point]
          if h && h[:remaining]
            h[:remaining] -= 1
            @handlers.delete(point) if h[:remaining] <= 0
          end
          h
        end
        handler&.dig(:block)&.call(**context)
      end
    end
  end
end
