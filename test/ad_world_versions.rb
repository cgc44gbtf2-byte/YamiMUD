# frozen_string_literal: true

require "zlib"
require "json"

# (1.0.10) Turns a played Ashen Dominion world back into the world an
# earlier release had seeded: the stored areas become exactly what that
# release shipped (test/fixtures/ad_seeds/<release>.json.gz, its own seed
# files), areas it didn't have are removed (with their contents), and the
# seeded list and expansion ledger are as that release left them. The
# characters, accounts, economy, structures, territories and properties
# are kept: that is what an upgrade must preserve.
module AdWorldVersions
  def self.seeds(release)
    path = File.join(__dir__, "fixtures", "ad_seeds", "#{release}.json.gz")
    JSON.parse(Zlib::GzipReader.open(path, &:read))["areas"]
  end

  def self.downgrade!(data_dir, release)
    store = YamiMUD::Store.new(data_dir, fsync: false)
    old = seeds(release)
    seed_keys = Dir[File.join(YamiMUD::ROOT, "content", "ashen_dominion", "world", "*.json")].map { |f| File.basename(f, ".json") }
    stored = store.list("world/areas").map { |rel| File.basename(rel, ".json") }.select { |k| seed_keys.include?(k) }
    kept_rooms = old.values.flat_map { |a| a["rooms"].map { |r| r["id"] } }.to_set
    current = stored.to_h { |k| [k, store.read_json("world/areas/#{k}.json")] }
    (stored - old.keys).each do |k|
      store.delete("world/areas/#{k}.json")
      store.delete("world/state/#{k}.json") if store.exist?("world/state/#{k}.json")
    end
    # exits players' structures added to seeded rooms stay (they are the
    # world's, not the release's)
    shipped = seed_keys.flat_map do |k|
      Array(JSON.parse(File.read(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "world", "#{k}.json")))["rooms"]).map { |r| r["id"] }
    end.to_set
    seed_rooms = shipped | kept_rooms
    old.each do |k, doc|
      doc = JSON.parse(JSON.generate(doc))
      now = Array(current.dig(k, "rooms")).to_h { |r| [r["id"], r] }
      doc["rooms"].each do |r|
        extra = Array(now.dig(r["id"], "exits")).reject { |e| seed_rooms.include?(e["to"]) }
        r["exits"] = r["exits"] + extra.reject { |e| r["exits"].any? { |x| x["direction"] == e["direction"] } }
      end
      # rooms players built inside the area (structures) stay too
      doc["rooms"] += Array(current.dig(k, "rooms")).reject { |r| seed_rooms.include?(r["id"]) }
      store.write_json("world/areas/#{k}.json", doc)
    end
    Dir[File.join(data_dir, "world", "state", "ad_*.json")].each do |f|
      st = JSON.parse(File.read(f))
      st["rooms"]&.select! { |id, _| kept_rooms.include?(id) }
      File.write(f, JSON.generate(st))
    end
    seeded = store.read_json("world/seeded.json") || {}
    seeded.reject! { |k, _| k.start_with?("ad_") && !old.key?(k) }
    old.each_key { |k| seeded[k] ||= { "pack" => "ashen_dominion", "at" => "2026-11-01T00:00:00Z" } }
    store.write_json("world/seeded.json", seeded)
    if release == "1.0.8"
      store.delete("world/expansions.json") if store.exist?("world/expansions.json")
    elsif release == "1.0.12"
      # (1.0.13) as a 1.0.12 server recorded it: 1.0.9 seeded, 1.0.10 to 1.0.12 applied
      at = "2026-12-19T00:00:00Z"
      store.write_json("world/expansions.json", { "ashen_dominion:1.0.9" => { "at" => at, "seeded" => true },
                                                  "ashen_dominion:1.0.10" => { "state" => "applied", "at" => at, "items" => {} },
                                                  "ashen_dominion:1.0.11" => { "state" => "applied", "at" => at, "items" => {} },
                                                  "ashen_dominion:1.0.12" => { "state" => "applied", "at" => at, "items" => {} } })
    elsif release == "1.0.11"
      # (1.0.12) as a 1.0.11 server recorded it: 1.0.9 seeded, 1.0.10 and 1.0.11 applied
      at = "2026-12-10T00:00:00Z"
      store.write_json("world/expansions.json", { "ashen_dominion:1.0.9" => { "at" => at, "seeded" => true },
                                                  "ashen_dominion:1.0.10" => { "state" => "applied", "at" => at, "items" => {} },
                                                  "ashen_dominion:1.0.11" => { "state" => "applied", "at" => at, "items" => {} } })
    else
      # as 1.0.9 recorded it (no state field)
      store.write_json("world/expansions.json", { "ashen_dominion:1.0.9" => { "at" => "2026-12-01T00:00:00Z", "seeded" => true } })
    end
    store.delete("world/respawns.json") if store.exist?("world/respawns.json")
    kept_rooms
  end
end
