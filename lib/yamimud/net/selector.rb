# frozen_string_literal: true

require "fiddle"
require "rbconfig"

module YamiMUD
  # Readiness notification for the reactor.
  #
  # IO.select hands the kernel every socket on every call, so its cost grows
  # with the number of connections (about 250 us per call at 2,000 sockets,
  # paid on every loop iteration). On Linux, EpollSelector keeps the
  # interest list in the kernel and pays only for sockets that are ready
  # (about 3 us per call), through Fiddle, without a compiled extension.
  # The wait releases Ruby's global lock and is interrupted by signals.
  #
  # network.selector: auto (epoll where available) | epoll | select
  module Selector
    def self.create(mode)
      mode = mode.to_s
      return nil if mode == "select"

      EpollSelector.new
    rescue Unavailable, Fiddle::DLError, NameError => e
      raise ConfigError, "network.selector is 'epoll' but it is unavailable: #{e.message}" if mode == "epoll"

      nil
    end

    class Unavailable < Error; end

    class EpollSelector
      IN = 0x001
      OUT = 0x004
      ERR = 0x008
      HUP = 0x010
      CLOEXEC = 0x80000
      CTL_ADD = 1
      CTL_DEL = 2
      CTL_MOD = 3
      EINTR = 4
      ENOENT = 2
      EEXIST = 17
      MAX_EVENTS = 1024
      # struct epoll_event is packed on x86 (12 bytes) and padded elsewhere.
      PACKED = RbConfig::CONFIG["host_cpu"].to_s.match?(/x86_64|amd64|i[3-6]86/)
      EVENT_SIZE = PACKED ? 12 : 16
      EVENT_FORMAT = PACKED ? "LQ" : "Lx4Q"

      def initialize
        raise Unavailable, "epoll is Linux-only" unless RUBY_PLATFORM.include?("linux")

        libc = Fiddle.dlopen(nil)
        @create = Fiddle::Function.new(libc["epoll_create1"], [Fiddle::TYPE_INT], Fiddle::TYPE_INT)
        @ctl = Fiddle::Function.new(libc["epoll_ctl"],
                                    [Fiddle::TYPE_INT, Fiddle::TYPE_INT, Fiddle::TYPE_INT, Fiddle::TYPE_VOIDP],
                                    Fiddle::TYPE_INT)
        @wait = Fiddle::Function.new(libc["epoll_wait"],
                                     [Fiddle::TYPE_INT, Fiddle::TYPE_VOIDP, Fiddle::TYPE_INT, Fiddle::TYPE_INT],
                                     Fiddle::TYPE_INT)
        @epfd = @create.call(CLOEXEC)
        raise Unavailable, "epoll_create1 failed (errno #{Fiddle.last_error})" if @epfd.negative?

        @events = Fiddle::Pointer.malloc(EVENT_SIZE * MAX_EVENTS, Fiddle::RUBY_FREE)
        @event = Fiddle::Pointer.malloc(EVENT_SIZE, Fiddle::RUBY_FREE)
        @reg = {}                                  # fd => [io, mask] as registered in the kernel
        @persistent = {}.compare_by_identity       # io => true: always watched for reading
        @transient = {}.compare_by_identity        # io => mask for this poll (extras, writers)
      end

      def name = "epoll"

      # Watches io for reading until remove (listeners, connections).
      def add(io)
        @persistent[io] = true
        apply(io)
      end

      # Must be called before io is closed: a registration for a closed
      # descriptor that is still open elsewhere would keep reporting events.
      def remove(io)
        @persistent.delete(io)
        @transient.delete(io)
        fd = fileno(io) or return
        entry = @reg[fd]
        return unless entry && entry[0].equal?(io)

        @reg.delete(fd)
        @ctl.call(@epfd, CTL_DEL, fd, nil)
      end

      # Like IO.select(persistent + extra_readers, writers, nil, timeout).
      def select(extra_readers, writers, timeout)
        sync_transient(extra_readers, writers)
        ms = timeout.nil? ? -1 : (timeout * 1000.0).ceil
        n = @wait.call(@epfd, @events, MAX_EVENTS, ms)
        return nil if n <= 0 # timeout, or EINTR (a signal handler will run)

        readable = []
        writable = []
        data = @events.to_s(EVENT_SIZE * n).unpack(EVENT_FORMAT * n)
        i = 0
        while i < data.size
          ev = data[i]
          entry = @reg[data[i + 1]]
          i += 2
          next unless entry

          io, mask = entry
          next if io.closed?

          failed = ev.anybits?(ERR | HUP)
          readable << io if mask.anybits?(IN) && (ev.anybits?(IN) || failed)
          writable << io if mask.anybits?(OUT) && (ev.anybits?(OUT) || failed)
        end
        [readable, writable]
      end

      def close
        IO.for_fd(@epfd).close
      rescue SystemCallError, IOError
        nil
      end

      private

      def sync_transient(extra_readers, writers)
        return if extra_readers.empty? && writers.empty? && @transient.empty?

        desired = {}.compare_by_identity
        extra_readers.each { |io| desired[io] = (desired[io] || 0) | IN }
        writers.each { |io| desired[io] = (desired[io] || 0) | OUT }
        old = @transient
        @transient = desired
        old.each_key { |io| apply(io) unless desired.key?(io) }
        desired.each { |io, m| apply(io) unless old[io] == m }
      end

      def apply(io)
        fd = fileno(io) or return
        mask = (@persistent[io] ? IN : 0) | (@transient[io] || 0)
        entry = @reg[fd]
        mine = entry && entry[0].equal?(io)
        if mask.zero?
          if mine
            @reg.delete(fd)
            @ctl.call(@epfd, CTL_DEL, fd, nil)
          end
          return
        end
        return if mine && entry[1] == mask

        @event[0, EVENT_SIZE] = [mask, fd].pack(EVENT_FORMAT)
        rc = @ctl.call(@epfd, mine ? CTL_MOD : CTL_ADD, fd, @event)
        if rc.negative?
          err = Fiddle.last_error
          retry_op = { EEXIST => CTL_MOD, ENOENT => CTL_ADD }[err]
          rc = @ctl.call(@epfd, retry_op, fd, @event) if retry_op
          if rc.negative?
            Log.warn("epoll_ctl failed for fd #{fd} (errno #{Fiddle.last_error})")
            return
          end
        end
        @reg[fd] = [io, mask]
      end

      def fileno(io)
        io.closed? ? nil : io.fileno
      rescue IOError
        nil
      end
    end
  end
end
