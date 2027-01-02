# frozen_string_literal: true

module YamiMUD
  class Engine
    # Snapshot persistence and the character lifecycle around it.
    #
    # * Every write is a consistent snapshot (see World): all dirty owners in
    #   one journalled transaction, serialised on the game loop, written by
    #   the background writer.
    # * Item transfers schedule a snapshot shortly afterwards ("group commit"),
    #   so ownership changes reach disk within `storage.snapshot_delay`.
    # * A character is only removed from the world after a snapshot holding
    #   it has been durably written. If saving fails, the character stays in
    #   the world (link-dead if disconnected), the player and staff are told,
    #   and the save is retried with back-off. Nothing ever claims "saved"
    #   unless the write succeeded.
    module Persistence
      RETRY_DELAYS = [5, 15, 30, 60, 120, 300].freeze

      # Asynchronous consistent snapshot of everything dirty (or everything
      # with full: true). The callback gets nil on success or the error.
      def snapshot(reason:, full: false, refresh: full, &callback)
        info = nil
        tx = Store::Transaction.new(@store)
        begin
          @economy&.before_snapshot # coins that appeared or vanished: in the ledger before it is written
          info = @world.write_snapshot(tx, full: full, refresh: refresh)
        rescue StandardError => e
          Log.exception(e, "serialising snapshot (#{reason})")
          @world.remark_dirty(info) if info
          return callback&.call(e)
        end
        @metrics.increment("snapshots.requested")
        @store.submit(tx.ops, label: "snapshot (#{reason})") do |error|
          if error
            @world.remark_dirty(info)
            @metrics.increment("snapshots.failed")
            alert_staff("{bred}Persistence failure (#{reason}): #{ANSI.escape(error.message)}{x}")
          else
            @metrics.increment("snapshots.ok")
          end
          callback&.call(error)
        end
      end

      # A full snapshot for whoever is about to be told "Saved.", or
      # a backup taken from it: the systems that keep their own files (notes,
      # parties, rankings) or batch changes write them first, as before a
      # restart, and one that couldn't is a failure. The callback is
      # snapshot's.
      def snapshot_everything(reason:, &callback)
        @writer&.flush
        safely("before saving") { @events.publish(:saving_all, full: true) }
        snapshot(reason: reason, full: true) do |error|
          unsaved = error ? [] : system_save_failures
          error ||= StorageError.new("saved the world, but not #{unsaved.map { |name, why| "#{name} (#{why})" }.join(', ')}") unless unsaved.empty?
          callback&.call(error)
        end
      end

      # -- durable acknowledgement ------------------------------------------
      #
      # Work is processed in units (one command, the task phase, a batch of
      # completions, a network poll). If a unit made a hard change, only the
      # connections that received output during that unit are held until the
      # snapshot containing the change is on disk. Unrelated players are not
      # delayed. Output to a held connection queues behind its barrier, so
      # ordering is preserved.
      #
      # storage.failure_policy:
      #   "hold"    (default) - if a commit fails, held output stays held and
      #                         commits are retried with back-off; affected
      #                         players get an out-of-band notice. Nothing
      #                         unsaved is ever acknowledged. Admins can
      #                         `storage release` to choose availability.
      #   "release"           - release output on failure (availability first).
      def unit
        touched = []
        Thread.current[:yamimud_touched] = touched
        mutations = @world.mutations
        dirty_areas = World.dirty_marks # (0.28.0: a counter, not a walk over every area per unit)
        yield
      ensure
        Thread.current[:yamimud_touched] = nil
        if mutations && (@world.mutations != mutations || World.dirty_marks != dirty_areas)
          touched&.each { |c| @held_connections[c.id] = c }
        end
      end

      def durability_barrier
        held = @held_connections
        @held_connections = {}
        retry_commit_if_due
        return if held.empty?

        if @commit_retry_at && release_on_failure?
          @metrics.increment("durability.unacknowledged_units")
          return
        end
        epoch = @epoch + 1
        held.each_value { |c| c.hold_output(epoch) unless c.closed? }
        if @commit_in_flight || @commit_retry_at
          @commit_pending = true
        else
          start_commit
        end
      end

      def release_on_failure? = config["storage.failure_policy"] == "release" || @force_release

      def retry_commit_if_due
        return unless @commit_pending && !@commit_in_flight
        return if @commit_retry_at && clock < @commit_retry_at

        @commit_pending = false
        start_commit
      end

      def start_commit
        epoch = (@epoch += 1)
        @commit_in_flight = epoch
        started = clock
        snapshot(reason: "commit") do |error|
          @commit_in_flight = nil
          @metrics.observe("durability.ack_delay_ms", (clock - started) * 1000.0)
          if error
            commit_failed(epoch)
          else
            waiting = @server.connections.values.select { |c| c.held_bytes.positive? } if @commit_failures.positive?
            release_through(epoch)
            if waiting
              Log.warn("storage recovered after #{@commit_failures} failed commit(s); held output released")
              waiting.each { |c| c.session&.send_line("{bgreen}[Storage recovered: your actions are saved.]{x}") }
            end
            @commit_failures = 0
            @commit_retry_at = nil
            @force_release = false
          end
          retry_commit_if_due
          @server.flush_all
        end
        epoch
      end

      def commit_failed(epoch)
        @commit_failures += 1
        @commit_retry_at = clock + [2**(@commit_failures - 1), 30].min
        @commit_pending = true # the remarked dirt must still be written
        @metrics.increment("durability.commit_failures")
        if release_on_failure?
          release_through(epoch + 1)
        elsif @commit_failures == 1
          notify_held("{byellow}[The server cannot save right now. Your last action is pending and " \
                      "will be confirmed as soon as it is saved.]{x}")
        end
      end

      def release_through(epoch)
        @server.connections.each_value { |c| c.release_barriers(epoch) }
      end

      # Out-of-band message to players whose output is being held.
      def notify_held(text)
        @server.connections.each_value do |c|
          next unless c.held_bytes.positive?

          c.urgent_write(ANSI.render("\n#{text}\n", mode: c.session&.color_mode || :ansi, palette: c.session&.palette))
        end
      end

      # Admin override for "hold": acknowledge without durability until the
      # next successful commit.
      def force_release!
        @force_release = true
        release_through(@epoch + 1)
        @server.flush_all
      end

      def durability_status
        held = @server.connections.values.sum(&:held_bytes)
        { "policy" => release_on_failure? ? "release" : "hold", "failures" => @commit_failures,
          "commit_in_flight" => !@commit_in_flight.nil?, "held_bytes" => held,
          "held_connections" => @server.connections.values.count { |c| c.held_bytes.positive? },
          "fallback_active" => @store.fallback_active? }
      end

      # Group commit after ownership changes (when durable_ack is off).
      def schedule_snapshot
        return if config["storage.durable_ack"]
        return if @snapshot_task && !@snapshot_task.cancelled?

        delay = config["storage.snapshot_delay"].to_f
        @snapshot_task = @scheduler.after(delay, name: "snapshot (transfers)") do
          @snapshot_task = nil
          snapshot(reason: "transfers")
        end
      end

      # Synchronous snapshot for shutdown and copyover. Because every change
      # is already tracked, only dirty owners are written (pass full: true to
      # rewrite everything). Raises on failure.
      def save_all!(full: false)
        safely("finishing background jobs") { @jobs.drain! } if @jobs&.pending?
        @writer&.flush
        @completions&.drain
        # Systems that batch changes in memory put them into the world first
        # (combat's pending equipment wear), so a full save misses nothing.
        safely("before saving") { @events.publish(:saving_all, full: full) }
        count = 0
        info = nil
        begin
          @store.transaction do |tx|
            info = @world.write_snapshot(tx, full: full)
            count = tx.ops.size
          end
        rescue StandardError
          @world.remark_dirty(info) if info
          raise
        end
        @metrics.increment("snapshots.ok")
        unsaved = system_save_failures
        unless unsaved.empty?
          # the world is saved, but not everything: never report success
          @metrics.increment("snapshots.incomplete")
          raise StorageError, "saved the world, but not #{unsaved.map { |name, why| "#{name} (#{why})" }.join(', ')}"
        end
        count
      end

      # Systems that keep their own files and could not write them when
      # asked to before saving (saving_all): [[name, why], ...]. Only
      # systems already running are asked.
      def system_save_failures
        out = []
        why = @notes && YamiMUD.best_effort("notes save state") { @notes.save_failure }
        out << ["notes", why] if why
        out
      end

      # Saves (asynchronously) everything dirty plus this character.
      # The block receives true/false.
      def save_character(char, &callback)
        @world.mark_dirty(char, counted: false)
        snapshot(reason: "save #{char.name}") do |error|
          if error
            incident = Log.exception(error, "saving #{char.name}")
            char.send_text("{red}Your character could not be saved (incident #{incident}). Staff have been notified.{x}")
          end
          callback&.call(error.nil?)
        end
      end

      def quit(session)
        char = session.character
        return session.close("Goodbye.") unless char
        return session.send_line("Your character is already being saved...") if char.leaving

        # Content (combat) may refuse a quit: not in the middle of a fight.
        ev = @events.publish(:before_quit, character: char, session: session)
        return session.send_line(ev.cancel_reason || "You can't leave right now.") if ev.cancelled?

        char.leaving = true
        session.busy = true
        session.send_line("Saving your character...")
        remove_character(char, "has left the game.") do |ok|
          session.busy = false
          if ok
            session.character = nil
            session.gmcp("Core.Goodbye", "Goodbye! Your character has been saved.")
            session.close("Goodbye! Your character has been saved.")
          else
            session.send_line("{red}Your character could NOT be saved, so you have not been logged out. " \
                              "Please try again shortly; staff have been alerted.{x}")
          end
        end
      end

      # Saves and removes a character whether or not it is connected.
      def force_quit(char, message = nil)
        session = char.session
        remove_character(char, "has left the game.") do |ok|
          next unless ok && session

          session.character = nil
          session.close(message)
        end
      end

      # Persists, then removes. On failure the character stays in the world
      # and a retry is scheduled. Block receives true/false.
      def remove_character(char, departure, attempt: 0, &after)
        @scheduler.cancel(char.linkdead_task)
        char.linkdead_task = nil
        char.leaving = true
        owner = char.session
        @events.publish(:character_leaving, character: char) if attempt.zero?
        @world.mark_dirty(char, counted: false)
        snapshot(reason: "logout #{char.name}") do |error|
          char.leaving = false
          if error
            incident = Log.exception(error, "logout save for #{char.name}")
            @metrics.increment("characters.save_failures")
            alert_staff("{bred}Could not save #{char.name} on logout (incident #{incident}); keeping them in the world.{x}")
            schedule_removal_retry(char, departure, attempt) if char.session.nil?
            after&.call(false)
          elsif char.world && char.session.equal?(owner)
            finish_removal(char, departure)
            after&.call(true)
          else
            after&.call(true)
          end
        end
      end

      def finish_removal(char, departure)
        char.room&.broadcast("#{char.pn} #{departure}", except: char)
        @events.publish(:character_logout, character: char)
        @world.extract_character(char)
        char.session = nil
        Log.info("#{char.name} left the game")
      end

      def schedule_removal_retry(char, departure, attempt)
        delay = RETRY_DELAYS[[attempt, RETRY_DELAYS.size - 1].min]
        char.linkdead_task = @scheduler.after(delay, name: "retry save #{char.name}") do
          remove_character(char, departure, attempt: attempt + 1) if char.world && char.session.nil?
        end
      end

      def alert_staff(message)
        Log.error(ANSI.strip(message))
        @world&.players&.each do |c|
          account = c.session&.account
          c.send_text("[Staff alert] #{message}") if account&.allowed?("admin")
        end
      end
    end
  end
end
