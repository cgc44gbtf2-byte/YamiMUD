# frozen_string_literal: true

require "json"
require_relative "advancement_support"

# Shared helpers for skills tests (docs/SKILLS.md): the engine with the
# example skills pack and a small test pack ("skx": an item that lends a
# skill, a transformation that does, a pack source, a custom practice
# event), characters who remember what they were told.
module SkillsSupport
  include AdvancementSupport

  SKX = <<~RUBY
    appearance_transformation :horse_form, name: "Horse form", skills: { riding: 120 }
    skill_source(:blessed) { |e, api| e["blessed"] ? { "restoration" => 75 } : nil }
    practice_event(:skx_meditated) { |x, api| { actor: x[:actor], target: x[:target], key: x[:n], attrs: {} } }
    configure_rpg_skill(:energy_manipulation) { practice on: :custom, event: "skx_meditated", xp: 10 }
  RUBY

  def setup
    super
    pack("skx", SKX)
    sword = JSON.parse(File.read(File.join(YamiMUD::ROOT, "content", "equipment", "world", "armory.json")))["prototypes"]
                .find { |p| p["id"] == "armory:steel_sword" }
    lent = JSON.parse(JSON.generate(sword))
    lent["id"] = "skx:riders_blade"
    lent["data"]["name"] = "a rider's blade"
    lent["data"]["keywords"] = %w[blade rider]
    lent["data"]["gear"]["skills"] = { "riding" => 150, "mounted_combat" => 0 }
    lent["data"]["gear"].delete("requires")
    area = { "format" => 2, "key" => "skx", "name" => "Skill tests", "builders" => [], "reset_interval" => 0, "flags" => [], "props" => {},
             "rooms" => [], "prototypes" => [lent], "resets" => [] }
    FileUtils.mkdir_p(File.join(@root, "content", "skx", "world"))
    File.write(File.join(@root, "content", "skx", "world", "skx.json"), JSON.generate(area))
  end

  def sboot(extra = [], config = {})
    adv_boot(%w[appearance achievements skills skill_combat skx] + extra, Config.deep_merge({ "game" => { "strict_content" => true } }, config))
  end

  def yard = @world.room("skills:yard")

  def pupil(name = "Ann", room_id = "skills:yard", stats: {})
    c = hero(name, room_id, stats: { strength: 40, reflexes: 30, durability: 30, energy_control: 40, intelligence: 30 }.merge(stats))
    money(c, 1000)
    c
  end

  def sv(c, id, kind = :effective) = @rpg.skill_value(c, id, kind)

  # Learns a skill (forced) and brings it to a value.
  def raise_skill(c, id, to)
    @rpg.learn_skill(c, id, force: true)
    cur = sv(c, id, :natural).to_f
    @rpg.transaction(c) { |t| t.progress(id, to - cur) } if to > cur
    @rpg.after_skill_change(c)
  end

  def npc_here(proto, room = yard) = room.contents.find { |m| m.is_a?(Mobile) && m.proto_id == proto }
end
