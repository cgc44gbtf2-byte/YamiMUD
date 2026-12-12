# frozen_string_literal: true

module YamiMUD
  # Versioned, transactional upgrades of the data directory layout.
  #
  # data/meta.json records {"schema": N, "snapshot_seq": S}. A data directory
  # without meta.json but with game data is schema 1 (YamiMUD 0.1/0.2). On
  # boot every pending step runs in order, each as one journalled transaction,
  # after a "pre-migration" backup. Data written by a newer engine (schema
  # higher than CURRENT) is refused, so a downgrade can never corrupt it.
  #
  # Adding a migration: register `MIGRATIONS[n] = ->(store, tx, meta) { ... }`
  # upgrading schema n to n+1, bump CURRENT, and add a test.
  class Migrator
    CURRENT = 10
    META = "meta.json"

    MIGRATIONS = {
      # 1 -> 2: world/state.json split into world/state/<area>.json with
      # snapshot sequence numbers (consistent-snapshot persistence).
      1 => lambda do |store, tx, meta|
        legacy = store.read_json("world/state.json") || {}
        by_area = Hash.new { |h, k| h[k] = {} }
        (legacy["rooms"] || {}).each { |room_id, items| by_area[room_id.split(":", 2).first][room_id] = items }
        by_area.each do |area, rooms|
          tx.write_json("world/state/#{area}.json",
                        { "format" => 2, "area" => area, "snapshot" => meta["snapshot_seq"], "rooms" => rooms })
        end
        tx.delete("world/state.json") if store.exist?("world/state.json")
      end,
      # 2 -> 3: area state rooms hold {"items", "npcs"} objects (persistent
      # NPCs). The reader accepts both shapes, so no data is rewritten; the
      # version bump stops older engines from misreading new files.
      2 => ->(_store, _tx, _meta) {},
      # 3 -> 4: world building (0.7.0). Area files gain optional format-2
      # fields (parent zone, environment, rules, records, ...) and rooms
      # gain attributes and coordinates; all are optional, so old area files
      # load unchanged. Adds an empty world/geography.json. The bump stops
      # older engines from loading (and silently dropping) the new fields.
      3 => lambda do |store, tx, _meta|
        unless store.exist?("world/geography.json")
          tx.write_json("world/geography.json", { "format" => 1, "levels" => %w[universe world continent region],
                                                  "zones" => [], "terrains" => {}, "records" => {} })
        end
      end,
      # 4 -> 5: statistics (0.11.0). Characters and NPCs may carry an optional
      # "stats" object and prototypes a "stats" field; nothing is rewritten
      # (entities without statistics stay as they are, and each block carries
      # its own format version "v" for later per-entity migrations). The bump
      # stops older engines from loading the files and dropping statistics
      # when they save.
      4 => ->(_store, _tx, _meta) {},
      # 5 -> 6: equipment and crafting (0.13.0). Items may carry a "gear"
      # object (their own overrides, quantity, durability, what they are
      # worn on, binding, enhancements, sockets, components, history),
      # characters and NPCs a "crafting" object (running jobs, known
      # recipes), prototypes the fields "gear", "layout", "loot" and
      # "equip". Items without them behave exactly as before, so nothing is
      # rewritten; the bump stops older engines from loading these files
      # and dropping the new fields (and with them reserved materials and
      # running jobs) when they save.
      5 => ->(_store, _tx, _meta) {},
      # 6 -> 7: combat (0.14.0). Characters and NPCs may carry a "combat"
      # object (injuries, timed states, cooldowns, a pending defeat, stance,
      # lost body parts), items a "corpse" property and an "ld" (loaded
      # ammunition) gear field, prototypes a "combat" field, exits the flags
      # window, barrier, opaque, nofire and low, and the geography the
      # combat_* records. Nothing is rewritten; the bump stops older engines
      # from loading these files and dropping injuries and pending defeats
      # when they save.
      6 => ->(_store, _tx, _meta) {},
      # 7 -> 8: mounts and vehicles (0.15.0). Area state rooms may list
      # "vehicles" (independent vehicle entities with their components,
      # cargo, statistics, resources, ownership, occupants and history);
      # characters and NPCs may carry "aboard" and NPCs "vehicle"; vehicle
      # interiors are ordinary areas named after their vehicle. Nothing
      # older is rewritten; the bump stops older engines from loading these
      # files and silently dropping vehicles (and everything inside them).
      7 => ->(_store, _tx, _meta) {},
      # 8 -> 9: equipment advancement (0.23.0). Items may carry "advr"
      # (progression resources stored in them) and characters, NPCs and
      # vehicles "crafting.advr" (their balances). Nothing is rewritten: data
      # without them behaves as before. The bump stops an older engine from
      # loading this data and silently dropping stored resources.
      8 => ->(_store, _tx, _meta) {},
      # 9 -> 10: companions (0.26.0), recorded at 0.29.0. NPCs and vehicles
      # (mounts) may carry a "companion" object: template, owner, status,
      # mode, bond, level, growth, abilities, evolution, synchronization.
      # 0.26.0-0.28.0 wrote it under schema 9, which 0.23.0-0.25.x also
      # accept: one of those would have loaded such data and dropped every
      # companion's record at its next save (the NPCs stay, as plain NPCs).
      # Nothing is rewritten; the bump stops them. From 0.29.0 the saved
      # fields of each kind of entity are pinned to the schema by
      # test/unit/test_save_format.rb.
      9 => ->(_store, _tx, _meta) {}
    }.freeze

    def initialize(store, backups: nil)
      @store = store
      @backups = backups
    end

    def meta = @store.read_json(META) || {}

    def schema
      m = meta
      return m["schema"].to_i if m["schema"]

      legacy_data? ? 1 : CURRENT
    end

    def legacy_data?
      @store.exist?("world/state.json") || !@store.list("world/areas").empty? ||
        !@store.list("players").empty? || !@store.list("accounts").empty?
    end

    # Returns the list of steps applied.
    def migrate!
      current = schema
      raise StorageError, "data directory uses schema #{current}, newer than this engine supports (#{CURRENT}); refusing to start" if current > CURRENT

      steps = []
      if current < CURRENT && @backups
        path = @backups.snapshot!("pre-migration-v#{current}")
        Log.warn("schema migration #{current} -> #{CURRENT}; backup at #{path}")
      end
      while current < CURRENT
        step = MIGRATIONS.fetch(current) { raise StorageError, "no migration from schema #{current}" }
        m = meta
        m["snapshot_seq"] ||= 1
        @store.transaction do |tx|
          step.call(@store, tx, m)
          tx.write_json(META, m.merge("schema" => current + 1, "migrated_at" => Time.now.utc.iso8601))
        end
        Log.info("migrated data schema #{current} -> #{current + 1}")
        steps << current
        current += 1
      end
      @store.write_json(META, { "schema" => CURRENT, "snapshot_seq" => 0 }) unless @store.exist?(META)
      steps
    end
  end
end
