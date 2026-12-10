# frozen_string_literal: true

# The economy at scale (0.20.0), comparable with earlier versions.
#
#   ruby bench/economy.rb --size small|medium|large [--seconds 20] [--economy] [--out FILE]
#
# Runs unchanged on 0.15.8 (no economy) and on 0.20.0, so the same world
# and the same trading can be compared:
#
#   world      a generated market: 20 shop rooms, each with a shop (stock,
#              restocking, its own money) and 10 goods; the default packs
#   players    small 20, medium 200, large 2,000 characters with money
#   trading    every player does something every 2 seconds on average:
#              buys from a shop, sells to one, or pays another player
#              (0.15.8: purse counters; 0.20.0: ledger transactions)
#   history    small 2,000, medium 20,000, large 200,000 transactions
#              made before measuring (a ledger with a past), then saved
#
# With --economy (0.20.0 only) the "economy" pack is loaded too (currencies,
# banks, regions, taxes, marketplaces, production, caravans, dynamic prices
# in its market), small 50 / medium 500 / large 5,000 marketplace listings
# are open, and a tenth of the trading is marketplace business (listing,
# buying, bidding).
#
# Measured: boot; transaction throughput (payments a second, in a tight
# loop); then the steady game pulse (scheduler and combat timeline every
# 20 ms, the trading spread over the pulses) for --seconds: P50/P95/P99/max,
# CPU, GC, RSS; a full snapshot. Results go to bench/results.

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "optparse"
require "etc"
require "tmpdir"
require "fileutils"
require "json"
require "yamimud"

SIZES = { "small" => [20, 2_000, 50], "medium" => [200, 20_000, 500], "large" => [2_000, 200_000, 5_000] }.freeze
opts = { size: "small", seconds: 20, economy: false, out: nil }
OptionParser.new do |o|
  o.on("--size S", SIZES.keys) { |v| opts[:size] = v }
  o.on("--seconds N", Integer) { |v| opts[:seconds] = v }
  o.on("--economy") { opts[:economy] = true }
  o.on("--out FILE") { |v| opts[:out] = v }
end.parse!

include YamiMUD # rubocop:disable Style/MixinUsage
$stdout.sync = true
def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
def rss_mb = (File.read("/proc/self/status")[/VmRSS:\s+(\d+)/, 1].to_i / 1024.0).round(1)
def cpu = Process.clock_gettime(Process::CLOCK_PROCESS_CPUTIME_ID)
def pct(list, p) = list.empty? ? 0 : list.sort[((list.size - 1) * p).round]
def ms(x) = (x * 1000).round(3)

players_n, history_n, listings_n = SIZES.fetch(opts[:size])
root = Dir.mktmpdir("yami-ebench")
FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)

# -- the generated market -----------------------------------------------------------------------------
shops = 20
goods = 10
rooms = Array.new(shops) do |i|
  ex = []
  ex << { "direction" => "east", "to" => "bmkt:s#{i + 1}", "flags" => [] } if i < shops - 1
  ex << { "direction" => "west", "to" => "bmkt:s#{i - 1}", "flags" => [] } if i.positive?
  { "kind" => "room", "id" => "bmkt:s#{i}", "name" => "Stall #{i}", "description" => "A stall.", "keywords" => [], "flags" => [], "props" => {}, "exits" => ex }
end
protos = Array.new(goods) do |j|
  { "id" => "bmkt:g#{j}", "kind" => "item", "data" => { "name" => "a good #{j}", "keywords" => ["good", "g#{j}"], "description" => "A good.", "value" => 10 + (j * 7) } }
end
shop_recs = Array.new(shops).each_with_index.to_h do |_, i|
  mine = Array.new(5) { |k| "bmkt:g#{(i + k) % goods}" }
  ["s#{i}", { "name" => "Stall #{i}", "room" => "bmkt:s#{i}", "sells" => mine, "buys" => mine, "stock" => mine.to_h { |g| [g, 50] },
              "max_stock" => 100, "restock_every" => 60, "restock_amount" => 5, "wallet" => 1_000_000, "currency" => "coins" }]
end
FileUtils.mkdir_p(File.join(root, "content", "benchmarket", "world"))
File.write(File.join(root, "content", "benchmarket", "pack.rb"), "# generated market\n")
File.write(File.join(root, "content", "benchmarket", "world", "bmkt.json"),
           JSON.generate({ "format" => 2, "key" => "bmkt", "name" => "Bench market", "builders" => [], "reset_interval" => 0, "flags" => [],
                           "props" => {}, "rooms" => rooms, "prototypes" => protos, "resets" => [], "records" => { "shop" => shop_recs } }))

packs = %w[example worldkit rpg resources equipment combat] + (opts[:economy] ? %w[economy] : []) + %w[benchmarket]
cfg = Config.load(nil, root: root, overrides: {
                    "game" => { "content_packs" => packs, "start_room" => "sanctum:hall" },
                    "network" => { "host" => "127.0.0.1", "port" => 0 },
                    "storage" => { "fsync" => false, "autosave_interval" => 100_000, "backup_interval" => 100_000 },
                    "logging" => { "enabled" => false }, "ai" => { "enabled" => false },
                    "security" => { "landlock" => "off" }, "world" => { "currency" => "coins" }
                  })
t0 = now
engine = Engine.new(cfg).boot!
boot_ms = ms(now - t0)
w = engine.world
gp = engine.gameplay
eco = engine.respond_to?(:economy) ? engine.economy : nil
cur = "coins"
result = { "version" => YamiMUD::VERSION, "ruby" => RUBY_VERSION, "cpus" => Etc.nprocessors, "size" => opts[:size],
           "economy_pack" => opts[:economy], "ledger" => !eco.nil?, "players" => players_n, "history" => history_n,
           "boot_ms" => boot_ms, "rss_mb_booted" => rss_mb }
puts "#{YamiMUD::VERSION}: booted in #{boot_ms} ms (#{opts[:size]}, economy pack #{opts[:economy] ? 'on' : 'off'})"

rng = Random.new(42)
people = Array.new(players_n) do |i|
  c = Character.new(id: "c-b#{i}", name: "B#{i}", account_name: "b#{i}")
  w.place_character(c, w.room("bmkt:s#{i % shops}"))
  c.define_singleton_method(:send_text) { |_t| nil }
  c.adjust_balance(cur, 1_000_000)
  c
end
shop_list = Array.new(shops) { |i| gp.index.get("shop", "bmkt:s#{i}") }

pay = if eco
        ->(a, b, n) { eco.pay(from: a, to: b, cur: cur, amount: n) }
      else
        lambda do |a, b, n|
          a.adjust_balance(cur, -n)
          b.adjust_balance(cur, n)
        end
      end

# -- history ------------------------------------------------------------------------------------------
t = now
history_n.times { pay.(people.sample(random: rng), people.sample(random: rng), 1 + rng.rand(50)) }
result["history_ms"] = ms(now - t)
engine.save_all! # (as autosave would have: what waits for the snapshot is written)
result["rss_mb_with_history"] = rss_mb

# -- throughput -----------------------------------------------------------------------------------------
n = 5_000
t = now
n.times { pay.(people.sample(random: rng), people.sample(random: rng), 1 + rng.rand(50)) }
result["payments_per_s"] = (n / (now - t)).round
c = people.first
s0 = shop_list.first
offers = gp.commerce.offers(s0, c)
m = 2_000
t = now
m.times do
  items, = gp.commerce.buy(c, s0, offers[rng.rand(offers.size)], 1)
  gp.commerce.sell(c, s0, items.first)
end
result["shop_round_trips_per_s"] = (m / (now - t)).round
puts "throughput: #{result['payments_per_s']} payments/s, #{result['shop_round_trips_per_s']} buy+sell/s"

# -- marketplace listings (economy pack) ----------------------------------------------------------------
market_room = nil
if opts[:economy] && eco
  market_room = w.room("market:square")
  sellers = people.first([listings_n, players_n].min)
  sellers.each { |p| w.move_actor(p, market_room) }
  sq = eco.markets.market("square")
  listings_n.times do |i|
    p = sellers[i % sellers.size]
    eco.issue(to: p, cur: "crowns", amount: 100_000, source: "bench") if (i % sellers.size).zero? || i < sellers.size
    item = w.spawn("market:loaf", into: p)
    i.even? ? eco.markets.sell(p, sq, item, price: 30 + rng.rand(50), cur: "crowns", hours: 300) : eco.markets.auction(p, sq, item, start: 10, cur: "crowns", hours: 300)
  rescue ValidationError
    nil
  end
  result["listings_open"] = eco.markets.listings.size
end

# -- steady state ----------------------------------------------------------------------------------------
ops_per_s = players_n * 0.5
per_pulse = ops_per_s * 0.02
done = Hash.new(0)
fails = 0
GC.start
YamiSampler.reset! if defined?(YamiSampler) # (bench/sampler.rb: profile the steady phase only)
gc0 = GC.stat
lat = []
c0 = cpu
t_start = now
t_end = t_start + opts[:seconds]
carry = 0.0
cmb = engine.combat
while now < t_end
  t = now
  engine.scheduler.run_due
  cmb.run_timeline(cmb.send(:now)) if cmb.enabled?
  carry += per_pulse
  while carry >= 1
    carry -= 1
    a = people.sample(random: rng)
    begin
      r = rng.rand
      if market_room && r < 0.1
        list = eco.markets.listings.values
        l = list.sample(random: rng)
        if l.nil? || rng.rand < 0.3
          w.move_actor(a, market_room) unless a.room.equal?(market_room)
          eco.issue(to: a, cur: "crowns", amount: 1_000, source: "bench") if a.balance("crowns") < 500
          eco.markets.sell(a, eco.markets.market("square"), w.spawn("market:loaf", into: a), price: 40, cur: "crowns", hours: 300)
          done[:list] += 1
        else
          w.move_actor(a, market_room) unless a.room.equal?(market_room)
          eco.issue(to: a, cur: "crowns", amount: 1_000, source: "bench") if a.balance("crowns") < 500
          l["kind"] == "auction" ? eco.markets.bid(a, l["id"], eco.markets.min_bid(eco.markets.market(l["market"]), l)) : eco.markets.buy(a, l["id"], qty: 1)
          done[:market] += 1
        end
      elsif r < 0.45
        s = shop_list.sample(random: rng)
        w.move_actor(a, w.room(s["room"])) unless a.room&.id == s["room"]
        o = gp.commerce.offers(s, a).sample(random: rng)
        gp.commerce.buy(a, s, o, 1) if o
        done[:buy] += 1
      elsif r < 0.75
        it = a.items.find { |i| i.proto_id.to_s.start_with?("bmkt:") }
        s = shop_list.find { |x| x["room"] == a.room&.id }
        if it && s
          gp.commerce.sell(a, s, it)
          done[:sell] += 1
        else
          pay.(a, people.sample(random: rng), 1 + rng.rand(30))
          done[:pay] += 1
        end
      else
        pay.(a, people.sample(random: rng), 1 + rng.rand(30))
        done[:pay] += 1
      end
    rescue ValidationError
      fails += 1
    end
  end
  lat << now - t
  sleep [0.02 - (now - t), 0.001].max
end
wall = now - t_start
gc1 = GC.stat
result["steady"] = {
  "seconds" => wall.round(1), "pulses" => lat.size,
  "pulse_ms" => { "p50" => ms(pct(lat, 0.5)), "p95" => ms(pct(lat, 0.95)), "p99" => ms(pct(lat, 0.99)), "max" => ms(lat.max) },
  "cpu_pct" => ((cpu - c0) / wall * 100).round(1), "ops_per_s" => (done.values.sum / wall).round(1), "ops" => done.transform_keys(&:to_s),
  "refused" => fails, "gc_runs" => gc1[:count] - gc0[:count], "gc_ms" => (gc1[:time] - gc0[:time]), "rss_mb" => rss_mb
}
puts "steady: #{result['steady']}"

# -- persistence -------------------------------------------------------------------------------------------
t = now
engine.save_all!
result["snapshot_ms"] = ms(now - t)
if eco
  result["ledger"] = { "accounts" => eco.ledger.accounts.size, "audit_problems" => eco.ledger.audit.size }
  t = now
  eco.ledger.audit
  result["audit_ms"] = ms(now - t)
end
engine.shutdown!
puts JSON.pretty_generate(result.slice("snapshot_ms", "audit_ms", "ledger"))
File.write(opts[:out], JSON.pretty_generate(result)) if opts[:out]
FileUtils.rm_rf(root)
