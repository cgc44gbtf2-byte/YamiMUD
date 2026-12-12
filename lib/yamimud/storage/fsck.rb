# frozen_string_literal: true

module YamiMUD
  # Offline consistency check (and optional repair) of a data directory,
  # for after hand edits, restored files or disk trouble:
  #
  #   bin/yamimud --fsck            report only
  #   bin/yamimud --fsck --repair   fix what can be fixed, in one transaction
  #
  # Checks: unreadable files, documents from a newer engine, missing
  # snapshot numbers, the same entity id in two places (items and persisted
  # NPCs, across players and area states), items in rooms that no longer
  # exist, characters without an account, accounts listing missing
  # characters.
  #
  # Repairs: missing snapshot numbers get the current sequence (so they rank
  # as "current" rather than "oldest"); duplicates keep the copy from the
  # newest snapshot (ties: the player-held copy) and drop the others;
  # orphaned room entries are dropped; accounts lose names of missing
  # characters. Nothing is written without --repair.
  class Fsck
    Finding = Struct.new(:severity, :file, :message)
    Location = Struct.new(:file, :seq, :owner, :path)

    attr_reader :findings

    def initialize(store)
      @store = store
      @findings = []
    end

    def run(repair: false)
      @findings.clear
      @repair = repair
      @changed = {}
      meta = read_object("meta.json") || {}
      @seq = meta["snapshot_seq"].to_i
      if meta["schema"].to_i > Migrator::CURRENT
        add(:error, "meta.json", "schema #{meta['schema']} is newer than this engine (#{Migrator::CURRENT})")
        return self
      end
      areas = load_areas
      players = load_docs(PlayerStore::DIR)
      states = load_docs(World::STATE_DIR)
      accounts = load_docs(AccountManager::DIR)
      check_snapshot_numbers(players.merge(states))
      check_rooms(states, areas)
      check_duplicates(players, states)
      check_ownership(players, accounts)
      commit if @repair && !@changed.empty?
      self
    end

    def errors = @findings.count { |f| f.severity == :error }
    def ok? = @findings.none? { |f| %i[error warning].include?(f.severity) }

    def report
      return "Data directory is consistent." if @findings.empty?

      @findings.map { |f| "#{f.severity.to_s.upcase.ljust(7)} #{f.file}: #{f.message}" }.join("\n")
    end

    private

    def add(severity, file, message) = @findings << Finding.new(severity, file, message)

    def read(rel)
      @store.read_json(rel)
    rescue StorageError => e
      add(:error, rel, e.message)
      nil
    end

    # (1.0.0) A document that must be a JSON object: one that is null, a
    # list, a string or a number is an error (reported, never a crash, never
    # skipped as if missing). A missing file is nil, as before.
    def read_object(rel)
      before = @findings.size
      doc = read(rel)
      return nil if @findings.size > before # (unreadable: already reported)
      return doc if doc.is_a?(Hash)
      return nil if doc.nil? && !@store.exist?(rel)

      add(:error, rel, "not a JSON object (#{doc.nil? ? 'null' : doc.class.name.downcase})")
      nil
    end

    def load_docs(dir) = @store.list(dir).to_h { |rel| [rel, read_object(rel)] }.compact

    def load_areas
      @store.list(World::AREA_DIR).filter_map { |rel| (a = read_object(rel)) && [rel, a] }.flat_map do |rel, a|
        rooms = a["rooms"]
        unless rooms.nil? || rooms.is_a?(Array)
          add(:error, rel, "rooms is not a list")
          next []
        end
        Array(rooms).filter_map do |r|
          next r["id"] if r.is_a?(Hash)

          add(:error, rel, "a room that is not a JSON object (#{r.nil? ? 'null' : r.class.name.downcase})")
          nil
        end
      end.to_set
    end

    def check_snapshot_numbers(docs)
      docs.each do |rel, doc|
        next if doc.key?("snapshot")

        add(:warning, rel, "no snapshot number (would rank as oldest on duplicate resolution)")
        changed(rel, doc).store("snapshot", @seq) if @repair
      end
    end

    def check_rooms(states, rooms)
      states.each do |rel, doc|
        (doc["rooms"] || {}).each_key do |room_id|
          next if rooms.include?(room_id)

          add(:warning, rel, "contents for missing room #{room_id}")
          changed(rel, doc)["rooms"].delete(room_id) if @repair
        end
      end
    end

    # Walks every persisted entity, recording where each id appears.
    def duplicate_index(players, states)
      index = Hash.new { |h, k| h[k] = [] }
      walk = lambda do |list, loc|
        Array(list).each_with_index do |e, i|
          index[e["id"]] << Location.new(loc.file, loc.seq, loc.owner, loc.path + [i])
          walk.(e["contents"], Location.new(loc.file, loc.seq, loc.owner, loc.path + [i, "contents"]))
        end
      end
      players.each { |rel, doc| walk.(doc["contents"], Location.new(rel, doc["snapshot"].to_i, :player, ["contents"])) }
      states.each do |rel, doc|
        (doc["rooms"] || {}).each do |room_id, entry|
          entry = { "items" => entry } if entry.is_a?(Array)
          %w[items npcs].each do |k|
            base = doc["rooms"][room_id].is_a?(Array) ? ["rooms", room_id] : ["rooms", room_id, k]
            walk.(entry[k], Location.new(rel, doc["snapshot"].to_i, :room, base))
          end
        end
      end
      index
    end

    def check_duplicates(players, states)
      docs = players.merge(states)
      index = duplicate_index(players, states)
      removals = []
      index.each do |id, locs|
        next if locs.size < 2

        keep = locs.max_by { |l| [l.seq, l.owner == :player ? 1 : 0] }
        add(:error, keep.file, "entity #{id} appears #{locs.size} times (#{locs.map(&:file).uniq.join(', ')}); " \
                               "#{@repair ? 'kept' : 'would keep'} the copy from snapshot #{keep.seq}")
        removals.concat(locs.reject { |l| l.equal?(keep) }) if @repair
      end
      # Remove from the deepest/highest indexes first so paths stay valid.
      removals.sort_by { |l| [l.file, -l.path.size, l.path[0...-1].join('/'), -l.path.last.to_i] }.each do |l|
        container = changed(l.file, docs[l.file]).dig(*l.path[0...-1])
        container&.delete_at(l.path.last)
      end
    end

    def check_ownership(players, accounts)
      owners = accounts.to_h { |rel, a| [a["name"].to_s.downcase, [rel, a]] }
      players.each do |rel, doc|
        acct = owners[doc["account_name"].to_s.downcase]
        add(:warning, rel, "account #{doc['account_name']} does not exist") unless acct
      end
      accounts.each do |rel, a|
        missing = Array(a["characters"]).reject { |c| players.key?(PlayerStore.path_for(c)) }
        next if missing.empty?

        add(:warning, rel, "lists missing character(s) #{missing.join(', ')}")
        changed(rel, a)["characters"] = Array(a["characters"]) - missing if @repair
      end
    end

    def changed(rel, doc) = (@changed[rel] ||= doc)

    def commit
      @store.transaction { |tx| @changed.each { |rel, doc| tx.write_json(rel, doc) } }
      add(:info, "-", "repaired #{@changed.size} file(s)")
    end
  end
end
