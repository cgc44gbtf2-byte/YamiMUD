# frozen_string_literal: true

module YamiMUD
  class Connection
    # The output pipeline: queueing, durable-acknowledgement barriers,
    # out-of-band notices, MCCP compression at release time, and flushing.
    #
    # Output is queued uncompressed in @out_buf (positions count raw bytes,
    # so barriers and notices can be placed exactly) and moved to @wire,
    # compressed where MCCP was active, as it is released.
    module Output
      def transmit(bytes)
        return if @closed

        touched = Thread.current[:yamimud_touched]
        touched << self if touched
        @activity&.output!(self)
        @out_buf << bytes
        @queued_total += bytes.bytesize
        waiting = @out_buf.bytesize + @wire.bytesize
        @most_waiting = waiting if waiting > @most_waiting
        if waiting > @max_output
          @out_buf.clear
          @wire.clear
          close("output buffer overflow")
          return
        end
        flush unless @deferred_flush
      end

      # -- durable acknowledgement ----------------------------------------------
      #
      # Output queued so far may describe changes that are not on disk yet. A
      # barrier holds every byte queued before it until `release_barriers`
      # reports that the snapshot with that epoch was written. Later output
      # waits behind it, so the player sees events in order and never sees a
      # result the server could forget in a crash.
      def hold_output(epoch)
        return if @out_buf.empty? && @barriers.empty?

        @barriers << [epoch, @queued_total] unless @barriers.last&.last == @queued_total && @barriers.last.first >= epoch
      end

      def release_barriers(committed_epoch)
        released = false
        while @barriers.first && @barriers.first.first <= committed_epoch
          @released_pos = @barriers.shift.last
          released = true
        end
        @activity&.output!(self) if released
      end

      def held_bytes = @out_buf.bytesize - sendable_bytes

      # Inserts already-rendered text ahead of held output so the player sees
      # it now (e.g. "your action is pending"). Works under MCCP too, because
      # held output is still uncompressed.
      def urgent_write(text)
        return false if @closed

        str = text.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace).gsub(/\r?\n/, "\r\n")
        bytes = telnet_mode? ? Telnet.escape(str) : str.b
        bytes = WebSocket.frame(@ws.mode == :plain ? WebSocket::TEXT : WebSocket::BINARY, bytes) if @ws&.open?
        base = @queued_total - @out_buf.bytesize # raw position of @out_buf[0]
        @released_pos = base if @released_pos < base # everything before base has been released
        at = @barriers.empty? ? @out_buf.bytesize : @released_pos - base
        @out_buf.insert(at, bytes)
        len = bytes.bytesize
        @queued_total += len
        @released_pos += len
        abs = base + at # raw stream position of the insert
        @barriers.map! { |epoch, pos| [epoch, pos + len] }
        @mccp_switches.map! { |pos, kind| [pos > abs ? pos + len : pos, kind] }
        flush
        true
      end

      # Bytes covered by a pending barrier (and everything after them) wait;
      # only output released by committed snapshots may be sent.
      # Numbers about the traffic, for `netdiag`: bytes in and out, what
      # waits to go out (and the most that ever did), since when the client
      # has taken nothing of it.
      def traffic
        { "received" => @received, "sent" => @sent, "waiting" => @out_buf.bytesize + @wire.bytesize, "most_waiting" => @most_waiting,
          "held" => held_bytes, "input_waiting" => @in_buf.bytesize, "lines_waiting" => @lines.size, "dropped_lines" => @dropped_lines,
          "stuck_for" => @stuck_since ? (Time.now - @stuck_since).round(1) : 0 }
      end

      def sendable_bytes
        return @out_buf.bytesize if @barriers.empty?

        [@released_pos - (@queued_total - @out_buf.bytesize), 0].max
      end

      # -- MCCP2 ---------------------------------------------------------------
      # Everything queued from now on is compressed.
      def start_compression!
        return if @mccp

        @mccp = true
        @mccp_switches << [@queued_total, :on]
      end

      # Ends the compressed stream cleanly; the client returns to plain data.
      def stop_compression!
        return unless @mccp

        @mccp = false
        @mccp_switches << [@queued_total, :off]
        flush
      end

      def flush
        return if @closed
        return continue_handshake if @handshaking

        release_to_wire(sendable_bytes)
        return if @wire.empty?

        n = @stream.write_nonblock(@wire, exception: false)
        if n == :wait_writable || n == :wait_readable
          @stuck_since ||= Time.now
          return
        end

        @sent += n
        @stuck_since = nil
        @wire = @wire.byteslice(n..) || String.new(encoding: Encoding::BINARY)
        close(@close_after_flush) if @close_after_flush && @wire.empty? && sendable_bytes.zero? # (1.0.12: all of it out, then closed)
      rescue IOError, SystemCallError, OpenSSL::SSL::SSLError => e
        @out_buf.clear
        @wire.clear
        close("write error: #{e.class.name}")
      end

      # Moves `limit` raw bytes from the front of @out_buf to @wire, applying
      # MCCP compression for the parts of the stream where it was active.
      def release_to_wire(limit)
        base = @queued_total - @out_buf.bytesize
        stop = base + limit
        pos = base
        loop do
          while (sw = @mccp_switches.first) && sw[0] <= pos
            @mccp_switches.shift
            apply_mccp_switch(sw[1])
          end
          break if pos >= stop

          nxt = @mccp_switches.first&.first
          seg_end = nxt && nxt < stop ? nxt : stop
          seg = @out_buf.byteslice(pos - base, seg_end - pos)
          @wire << (@zstream ? @zstream.deflate(seg, Zlib::SYNC_FLUSH) : seg)
          pos = seg_end
        end
        return if limit.zero?

        @out_buf = @out_buf.byteslice(limit..) || String.new(encoding: Encoding::BINARY)
      end

      def apply_mccp_switch(kind)
        if kind == :on
          @zstream ||= Zlib::Deflate.new(Zlib::DEFAULT_COMPRESSION)
        elsif @zstream
          @wire << @zstream.finish
          @zstream.close
          @zstream = nil
        end
      end

      # Blocks (up to `timeout`) until the output buffer is empty. Used only
      # before a copyover, when every byte must reach the client.
      def drain!(timeout = 2)
        deadline = Time.now + timeout
        @barriers.clear
        until @closed || (@out_buf.empty? && @wire.empty?) || Time.now > deadline
          flush
          @tcp.wait_writable(0.05) unless @out_buf.empty? && @wire.empty?
        end
        @out_buf.empty? && @wire.empty?
      end
    end
  end
end
