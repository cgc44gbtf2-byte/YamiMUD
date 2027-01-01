# frozen_string_literal: true

require "json"
require_relative "advancement_support"
require_relative "notes_support"

# Shared helpers for tests of the engine with everything on: all 24 bundled
# packs, strict, on a copy of the content directory and the test's clock;
# characters as a first login leaves them; and a small pack of the tests'
# own ("bundledtest") with a boss and a jackal.
module BundledSupport
  include AdvancementSupport

  ALL_PACKS = %w[example worldkit rpg resources equipment combat vehicles economy advancement appearance effects ranks skills
                 skill_combat ascension companions parties notes extraction territory property warfare construction achievements].freeze

  TEST_PACK = <<~RUBY
    combat_rank { |e| e.respond_to?(:proto_id) && e.proto_id == "bundledtest:grimjaw" ? "world_boss" : nil }
  RUBY

  def full_setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    @t = 0
  end

  # The tests' own creatures, made from the arena's.
  def own_pack!(source = TEST_PACK)
    pack("bundledtest", source)
    arena = JSON.parse(File.read(File.join(YamiMUD::ROOT, "content", "combat", "world", "arena.json")))["prototypes"]
    made = { "grimjaw" => ["Grimjaw", 4000], "jackal" => ["a sand jackal", 60] }.map do |id, (name, health)|
      m = JSON.parse(JSON.generate(arena.find { |p| p["id"] == "arena:wolf" }))
      m["id"] = "bundledtest:#{id}"
      m["data"]["name"] = name
      m["data"]["keywords"] = [id]
      m["data"]["resources"] = { "health" => { "max" => health } }
      m
    end
    area = { "format" => 2, "key" => "bundledtest", "name" => "Bundled tests", "builders" => [], "reset_interval" => 0, "flags" => [], "props" => {},
             "rooms" => [], "prototypes" => made, "resets" => [] }
    FileUtils.mkdir_p(File.join(@root, "content", "bundledtest", "world"))
    File.write(File.join(@root, "content", "bundledtest", "world", "bundledtest.json"), JSON.generate(area))
  end

  def full_boot(extra = [], config = {}, hot: false)
    @boot_extra = extra
    cfg = Config.deep_merge({ "game" => { "content_packs" => ALL_PACKS + extra, "start_room" => "sanctum:hall", "strict_content" => true } }, config)
    @engine = Engine.new(build_config(@root, cfg))
    @engine.define_singleton_method(:resuming_copyover?) { true } if hot
    @engine.scheduler.instance_variable_set(:@clock, -> { @t })
    @engine.extraction.clock = -> { 1_800_000_000.0 + @t }
    @engine.extraction.rng = Random.new(7)
    @engine.boot!
    @c = @engine.combat
    @rpg = @engine.rpg
    @g = @engine.gear
    @world = @engine.world
    @eco = @engine.economy
    @c.use_clock!(-> { @t })
    @rpg.clock = -> { 1_800_000_000.0 + @t }
    @c.seed_source = ->(_id) { 4242 }
    @engine
  end

  def listen!(c)
    heard = []
    c.define_singleton_method(:send_text) { |t| heard << ANSI.strip(t.to_s) }
    c.define_singleton_method(:heard) { heard }
    c.session = NotesSupport::Sess.new([], c, [], nil, [])
    c
  end

  def full_char(name, room_id = "sanctum:hall")
    c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    @world.place_character(c, @world.room(room_id))
    @rpg.ensure_stats(c, nil)
    listen!(c)
    @engine.events.publish(:character_login, character: c)
    c
  end

  STATS = %w[strength speed durability reflexes perception energy_control ability_output intelligence].freeze

  # A strong one: every statistic 22, 150 health, a steel sword in hand.
  def prepare!(c)
    STATS.each { |s| @rpg.set_base(c, s.to_sym, 22) }
    extra = 150 - @rpg.resource_max(c, :health).to_f
    @rpg.apply_modifier(c, target: "max", resource: :health, op: "add", value: extra, source: "test:strong") if extra.positive?
    @rpg.set_resource(c, :health, @rpg.resource_max(c, :health))
    @g.equip(c, @world.spawn("armory:steel_sword", into: c), force: true)
    c
  end

  # Saves everything and boots again: a restart, or (hot) a copyover.
  def full_restart(hot: false)
    @engine.save_all!
    @engine.shutdown!
    full_boot(@boot_extra, {}, hot: hot)
  end

  # A saved character back in the world, as a login brings them.
  def full_load(name, room_id = nil)
    c = @engine.players.load(name)
    @world.place_character(c, @world.room(room_id || c.room_id))
    listen!(c)
    @engine.events.publish(:character_login, character: c, session: nil)
    c
  end

  def advance(dt)
    @t += dt
    @engine.scheduler.run_due
  end

  def type(c, line)
    sess = AdvancementSupport::FakeSession.new(c, "player")
    @engine.dispatcher.dispatch(sess, line)
    ANSI.strip(sess.lines.join("\n"))
  end
end
