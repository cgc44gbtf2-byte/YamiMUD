# frozen_string_literal: true

module YamiMUD
  module RPG
    # Inspecting and changing the statistics and resources of characters
    # who are not in the game (`engine.offline`).
    #
    # Safe against the two ways this could go wrong:
    #  - a conflicting online session: a character who is in the world
    #    (playing or link-dead, or being saved on logout) is refused here
    #    (use the live tools), and while an edit runs the character is locked:
    #    logging in waits until the edit is written or abandoned;
    #  - a stale write: the save file is read again just before writing and
    #    must be exactly what the edit was based on; otherwise nothing is
    #    written.
    #
    # Edits are one RPG transaction (all of them or none) and one storage
    # transaction (the whole file or nothing), audited with who made them.
    class Offline
      LOCK_SECONDS = 30 # a lock left by an edit that never finished expires

      def initialize(engine)
        @engine = engine
        @locks = {} # name (downcase) => [by, since]
      end

      def store = @engine.store
      def players = @engine.players
      def rpg = @engine.rpg

      def locked?(name)
        l = @locks[name.to_s.downcase] or return false
        return true if Process.clock_gettime(Process::CLOCK_MONOTONIC) - l[1] < LOCK_SECONDS

        @locks.delete(name.to_s.downcase)
        false
      end

      def locked_by(name) = locked?(name) ? @locks[name.to_s.downcase][0] : nil

      # The character as saved (read-only; nothing is locked).
      def inspect_character(name)
        name = name.to_s
        refuse_online!(name)
        char, = load!(name)
        char
      end

      # Loads, changes (the block gets the character and the library; use
      # rpg.transaction / rpg.atomic on it), checks the file did not change
      # meanwhile, and writes it. on_done gets (error or nil, the block's
      # result) once the write finished (or failed). Returns the result.
      def edit(name, by:, on_done: nil, &change)
        name = name.to_s
        key = name.downcase
        refuse_online!(name)
        raise ValidationError, "#{name.capitalize} is being changed by #{locked_by(name)}; try again in a moment" if locked?(name)

        @locks[key] = [by.to_s, Process.clock_gettime(Process::CLOCK_MONOTONIC)]
        begin
          char, raw = load!(name)
          result = change.call(char, rpg)
          doc = PlayerStore.document(char, char.persist_seq.to_i)
        rescue StandardError
          @locks.delete(key)
          raise
        end
        Log.audit("OFFLINE #{char.name} changed by #{by}")
        path = PlayerStore.path_for(name)
        tx = Store::Transaction.new(store)
        tx.write_json(path, doc)
        # Compare-and-swap: the file must still be what was loaded.
        unless store.read_json(path) == raw
          @locks.delete(key)
          raise ValidationError, "#{name.capitalize}'s save file changed while editing; nothing was written"
        end
        store.submit(tx.ops, label: "offline edit #{name}") do |error|
          @locks.delete(key)
          Log.exception(error, "offline edit of #{name}") if error
          on_done&.call(error, result)
        end
        result
      end

      # Synchronous form for scripts and tests: runs `edit` and returns the
      # block's result once written (raises if the write failed).
      def edit_now(name, by:, timeout: 10, &change)
        q = Queue.new
        edit(name, by: by, on_done: ->(err, res) { q << [err, res] }, &change)
        err, res = wait(q, timeout)
        raise StorageError, "offline edit not written: #{err.message}" if err

        res
      end

      private

      def wait(q, timeout)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        loop do
          return q.pop(true)
        rescue ThreadError
          raise StorageError, "offline edit timed out" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

          @engine.completions.drain # the write's callback arrives on this (the loop's) thread
        end
      end

      def refuse_online!(name)
        c = @engine.world.character(name.to_s.capitalize) || @engine.world.players.find { |p| p.name.casecmp?(name.to_s) }
        raise ValidationError, "#{c.name} is in the game: use the live tools" if c
        raise ValidationError, "no character #{name}" unless players.exists?(name.to_s)
      end

      def load!(name)
        raw = store.read_json(PlayerStore.path_for(name)) or raise ValidationError, "no character #{name}"
        char = players.load(name) or raise ValidationError, "#{name}'s save file cannot be read"
        # Brought up to now as a login would (offline recovery), so what is
        # shown or changed is the value the player would have now.
        rpg.offline_recovery(char) if rpg.resources?
        [char, raw]
      end
    end
  end
end
