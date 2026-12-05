# frozen_string_literal: true

# Measures how long common persistence and authentication operations block
# the game loop, using a synthetic world (500 rooms, 2,000 floor items,
# 100 online characters carrying 30 items each).
#
#   ruby bench/profile.rb
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "yamimud"
require "tmpdir"
require "benchmark"

YamiMUD::Log.null!
ms = ->(t) { format("%7.1f ms", t * 1000) }

Dir.mktmpdir do |root|
  cfg = YamiMUD::Config.load(nil, root: root, overrides: {
                               "network" => { "port" => 0, "host" => "127.0.0.1" }, "logging" => { "enabled" => false },
                               "security" => { "hash_workers" => 2 }
                             })
  e = YamiMUD::Engine.new(cfg).boot!
  w = e.world
  area = w.areas["limbo"]
  w.create_prototype(area, "gem", "item", "name" => "a gem", "props" => { "value" => 10, "tags" => %w[a b c] })
  rooms = (1..500).map { |i| w.create_room(area, "r#{i}", "Room #{i}", description: "x" * 300) }
  2000.times { |i| w.spawn("limbo:gem", into: rooms[i % 500]) }
  chars = (0...100).map do |i|
    c = YamiMUD::Character.new(id: YamiMUD::ID.generate("c"), name: "P#{(0...4).map { |k| ('a'.ord + ((i / (26**k)) % 26)).chr }.join}",
                               account_name: "acct")
    w.place_character(c, rooms[i])
    30.times { w.spawn("limbo:gem", into: c) }
    c
  end
  e.save_all!

  puts "Game-loop blocking time (YamiMUD #{YamiMUD::VERSION}, Ruby #{RUBY_VERSION})"
  t = Benchmark.realtime { e.snapshot(reason: "bench", full: true) }
  e.writer.flush
  e.completions.drain
  puts "full snapshot (autosave), loop share      #{ms.(t)}   (writes happen on the writer thread)"
  gem = rooms[0].items.first
  w.transfer(gem, chars[0])
  t = Benchmark.realtime { e.snapshot(reason: "bench") }
  e.writer.flush
  e.completions.drain
  puts "incremental snapshot after a transfer     #{ms.(t)}"
  t = Benchmark.realtime { e.save_all! }
  puts "shutdown/copyover save (dirty only)       #{ms.(t)}"
  t = Benchmark.realtime { e.save_all!(full: true) }
  puts "forced full synchronous save              #{ms.(t)}"
  t = Benchmark.realtime { e.writer.enqueue(label: "backup") { e.backups.snapshot!("bench") } }
  e.writer.flush
  puts "backup, loop share                        #{ms.(t)}"
  policy = e.password_policy
  t = Benchmark.realtime { YamiMUD::Password.create_with(policy, "password123") }
  puts "password hash if run on the loop          #{ms.(t)}   (#{policy.algorithm}, N=#{policy.scrypt_n})"
  done = false
  t = Benchmark.realtime { e.hash_pool.hash("password123", policy) { done = true } }
  e.completions.io.wait_readable(5) until (e.completions.drain && done)
  puts "password hash via worker pool, loop share #{ms.(t)}"
  puts "storage commit latency (writer thread)    #{e.metrics.histogram('storage.commit_ms')}"
  e.shutdown!
end
