# frozen_string_literal: true

require "json"
require "yaml"
require_relative "advancement_support"
require_relative "notes_support"

# Shared helpers for the Ashen Dominion tests (docs/games/ASHEN_DOMINION.md):
# the engine booted with all 24 bundled packs and the game, strict, on a
# copy of the content directory; characters made the way character
# creation makes them (choices in char["ad"], statistics from the
# starting_stats hook, setup on first entering the world).
module AshenDominionSupport
  include AdvancementSupport

  AD_PACKS = %w[example worldkit rpg resources equipment combat vehicles economy advancement appearance effects ranks skills
                skill_combat ascension companions parties notes extraction territory property warfare construction achievements
                ashen_dominion].freeze
  AD_DATA = File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data")

  def ad_data(name) = YAML.safe_load_file(File.join(AD_DATA, "#{name}.yml"), aliases: false)

  def ad_boot(config = {}, hot: false)
    cfg = Config.deep_merge({ "game" => { "content_packs" => AD_PACKS, "start_room" => "ad_meridian:hab_ring", "strict_content" => true },
                              "world" => { "currency" => "drams" } }, config)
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
    @api = @engine.api
    @c.use_clock!(-> { @t })
    @rpg.clock = -> { 1_800_000_000.0 + @t }
    @c.seed_source = ->(_id) { 4242 }
    @engine
  end

  # A character as creation leaves it: choices made, statistics from the
  # allocation, placed in the capital, then the first login.
  def ad_char(name, civ: "iron_dominion", profs: %w[swordsmanship engineering], companion: nil, heirloom: nil, stats: nil, login: true)
    civs = ad_data("civilizations")
    cdef = civs.fetch(civ)
    c = Character.new(id: "c-#{name.downcase}", name: name, account_name: name.downcase)
    c["ad"] = { "civ" => civ, "proficiencies" => profs, "stats" => stats || { "strength" => 5, "reflexes" => 5, "durability" => 5, "perception" => 5 },
                "companion" => companion || cdef["companions"].first, "heirloom" => heirloom || cdef["heirlooms"].first }
    c["home"] = cdef["home"]
    @world.place_character(c, @world.room(cdef["start"]))
    @rpg.ensure_stats(c, nil)
    heard = []
    c.define_singleton_method(:send_text) { |t| heard << ANSI.strip(t.to_s) }
    c.define_singleton_method(:heard) { heard }
    c.session = NotesSupport::Sess.new([], c, [], nil, [])
    @engine.events.publish(:character_login, character: c) if login
    c
  end

  # Saves everything and boots again: a restart, or (hot) a copyover.
  def ad_restart(hot: false)
    @engine.save_all!
    @engine.shutdown!
    ad_boot({}, hot: hot)
  end

  # A saved character back in the world, as a login brings them.
  def ad_load(name, room_id = nil)
    c = @engine.players.load(name)
    heard = []
    c.define_singleton_method(:send_text) { |t| heard << ANSI.strip(t.to_s) }
    c.define_singleton_method(:heard) { heard }
    @world.place_character(c, @world.room(room_id || c.room_id))
    c.session = NotesSupport::Sess.new([], c, [], nil, [])
    @engine.events.publish(:character_login, character: c, session: nil)
    c
  end

  def advance(dt)
    @t += dt
    @engine.scheduler.run_due
  end

  # An advanced character, as play makes one (docs/games/ASHEN_DOMINION.md#balance):
  # every statistic 22, 150 health, an ashsteel longsword in hand and
  # Dominion plate on. Only the player is changed: what they fight is the
  # game's own, at its configured difficulty.
  ADVANCED_STATS = %w[strength speed durability reflexes perception energy_control ability_output intelligence].freeze

  def prepare!(c)
    ADVANCED_STATS.each { |s| @rpg.set_base(c, s.to_sym, 22) }
    extra = 150 - @rpg.resource_max(c, :health).to_f
    @rpg.apply_modifier(c, target: "max", resource: :health, op: "add", value: extra, source: "test:advanced") if extra.positive?
    @rpg.set_resource(c, :health, @rpg.resource_max(c, :health))
    { "ad_catalog:ashsteel_longsword" => "wield longsword", "ad_catalog:dominion_plate" => "wear plate" }.each do |proto, cmd|
      @world.spawn(proto, into: c)
      @g.inventory_changed(c)
      act(c, cmd)
    end
    c["ad_newcomer_until"] = nil
    c
  end

  def ad_state(c) = c["ad"] || {}
  def drams(c) = c.balance("drams")
  def known?(c, t) = @rpg.technique_known?(c, t)
end
