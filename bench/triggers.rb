# frozen_string_literal: true

# What conditions, triggers and timers cost (docs/TRIGGERS.md#measured): a
# step from room to room without any, with thousands elsewhere, and with
# some on every room; one condition; and thousands of timers running.
#
#   ruby bench/triggers.rb [--rooms 2000] [--triggers 5000] [--timers 10000] [--steps 20000]

$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "optparse"
require "tmpdir"
require "yamimud"

opts = { rooms: 2000, triggers: 5000, timers: 10_000, steps: 20_000 }
OptionParser.new { |o| opts.each_key { |k| o.on("--#{k} N", Integer) { |v| opts[k] = v } } }.parse!

include YamiMUD # rubocop:disable Style/MixinUsage

def rss_mb = (File.foreach("/proc/self/status").find { |l| l.start_with?("VmRSS:") }.split[1].to_i / 1024.0).round(1)
def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
def row(what, value) = puts("#{what.ljust(58)} #{value}")

$stdout.sync = true
Log.null!
Dir.mktmpdir("trigger-bench") do |root|
  FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)
  config = Config.load(nil, root: root, overrides: {
    "network" => { "host" => "127.0.0.1", "port" => 0 }, "storage" => { "fsync" => false }, "ai" => { "enabled" => false }, "logging" => { "enabled" => false },
    "game" => { "content_packs" => %w[example worldkit rpg resources equipment combat skills], "start_room" => "sanctum:hall" },
    "security" => { "landlock" => "off", "hash_workers" => 0 }
  })
  engine = Engine.new(config)
  engine.boot!
  world = engine.world
  area = world.create_area("b", "Bench")
  rooms = Array.new(opts[:rooms]) { |i| world.create_room(area, "r#{i}", "Room #{i}") }
  rooms.each_cons(2) { |a, b| world.link(a, "east", b) && world.link(b, "west", a) }
  world.geo_changed!
  me = Character.new(id: "c-bench", name: "Bench", account_name: "bench")
  world.place_character(me, rooms.first)

  walk = lambda do |label|
    best = 3.times.map do
      world.place_character(me, rooms.first)
      dir = "east"
      t = now
      opts[:steps].times do
        dir = dir == "east" ? "west" : "east" unless me.room.get_exit(dir)
        engine.api.move(me, dir)
      end
      (now - t) / opts[:steps] * 1_000_000
    end.min
    row(label, "#{best.round(1)} us a step")
  end
  put = lambda do |type, list|
    area.records[type] = list
    engine.world_definitions_changed
  end

  walk.("no triggers at all")
  elsewhere = (1..opts[:triggers]).to_h { |i| ["x#{i}", { "target" => "room:b:r#{i % (opts[:rooms] / 2) + opts[:rooms] / 2}", "on" => "talk", "do" => ["message Hello."] }] }
  t = now
  put.("trigger", elsewhere)
  row("taking up #{opts[:triggers]} triggers", "#{((now - t) * 1000).round} ms")
  walk.("#{opts[:triggers]} triggers on other events")
  put.("trigger", (1..opts[:triggers]).to_h { |i| ["x#{i}", { "target" => "room:b:r#{i % opts[:rooms]}", "on" => "after_enter", "if" => "flag:nobody and time:night", "do" => ["message Hello."] }] })
  walk.("#{(opts[:triggers].to_f / opts[:rooms]).round(1)} on every room, their condition not met")
  put.("trigger", rooms.each_index.to_h { |i| ["x#{i}", { "target" => "room:b:r#{i}", "on" => "after_enter", "do" => ["flag seen"] }] })
  walk.("one on every room that does something")
  put.("trigger", {})
  walk.("none again")

  cond = Conditions.compile("(item:b:card and flag:clerk) or time:night or not indoors")
  n = 50_000
  t = now
  n.times { engine.conditions.met?(cond, actor: me) }
  row("a condition with four questions", "#{((now - t) / n * 1_000_000).round(1)} us")

  GC.start
  before = rss_mb
  t = now
  put.("timer", (1..opts[:timers]).to_h { |i| ["t#{i}", { "target" => "room:b:r#{i % opts[:rooms]}", "every" => 600 + i % 600, "do" => ["condition damp 60"] }] })
  row("starting #{opts[:timers]} timers", "#{((now - t) * 1000).round} ms, #{(rss_mb - before).round(1)} MB")
  engine.shutdown!
end
