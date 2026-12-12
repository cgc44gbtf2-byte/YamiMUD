# frozen_string_literal: true

require_relative "../test_helper"
require "open3"

# The offline content checker (0.29.0): `bin/yamimud --check-content`.
class TestContentChecker < Minitest::Test
  ALL = %w[example worldkit rpg resources equipment advancement combat appearance effects vehicles economy companions].freeze

  def config_for(root, packs)
    YamiMUD::Config.load(nil, root: root, overrides: { "game" => { "content_packs" => packs, "start_room" => "sanctum:hall" },
                                                         "logging" => { "enabled" => false } })
  end

  # The packs shipped with the engine stay clean: a pack change that
  # breaks something, or a system that stops declaring a flag it reads,
  # fails here.
  def test_the_shipped_packs_have_no_problems
    c = YamiMUD::Content::Checker.new(config_for(YamiMUD::ROOT, ALL)).run
    assert c.ok?(strict: true), c.report
    assert_equal 9, c.areas
  end

  # Two packs with mistakes of each kind the checker looks for: one whose
  # code fails (it is skipped, as a server would skip it), and one whose
  # world is wrong.
  def broken_pack(root)
    code = File.join(root, "content", "badcode")
    FileUtils.mkdir_p(code)
    File.write(File.join(code, "pack.rb"), <<~RUBY)
      command :frobnicate, wobble: true do |ctx|
        ctx.reply("hi")
      end
    RUBY
    dir = File.join(root, "content", "broken")
    FileUtils.mkdir_p(File.join(dir, "world"))
    File.write(File.join(dir, "pack.rb"), "# a world, no code\n")
    area = {
      "format" => 1, "key" => "broken", "name" => "Broken",
      "rooms" => [
        { "kind" => "room", "id" => "broken:a", "name" => "A", "description" => "A.", "flags" => %w[sparkly],
          "exits" => [{ "direction" => "north", "to" => "broken:nowhere", "flags" => [] }] },
        { "kind" => "room", "id" => "broken:b", "name" => "B", "description" => "B.", "exits" => [] }
      ],
      "prototypes" => [{ "id" => "broken:guard", "kind" => "npc", "data" => { "name" => "a guard", "behaviors" => ["patrol_nowhere"] } }],
      "resets" => [{ "id" => "r1", "type" => "npc", "proto" => "broken:ghost", "room" => "broken:a", "limit" => 1 },
                   { "id" => "r2", "type" => "npc", "proto" => "broken:guard", "room" => "broken:a", "limit" => 1 }]
    }
    File.write(File.join(dir, "world", "broken.json"), JSON.pretty_generate(area))
  end

  def test_mistakes_in_a_pack_are_reported
    Dir.mktmpdir do |root|
      FileUtils.cp_r(File.join(YamiMUD::ROOT, "content", "example"), File.join(root, "content", "example").tap { |d| FileUtils.mkdir_p(File.dirname(d)) })
      broken_pack(root)
      c = YamiMUD::Content::Checker.new(config_for(root, %w[example badcode broken])).run
      text = c.report
      refute c.ok?, text
      assert_match(/badcode failed validation: command 'frobnicate': unknown options wobble/, text, "a command option that does not exist")
      assert_match(/content pack badcode skipped/, text, "and that the pack was skipped")
      assert_match(/broken:nowhere/, text, "an exit to a room that does not exist")
      assert_match(/broken:ghost/, text, "a reset of a prototype that does not exist")
      assert_match(/sparkly/, text, "an unknown room flag")
      assert_match(/broken:b/, text, "a room nothing leads to")
    end
  end

  def test_the_launcher_exits_1_on_errors_and_0_when_clean
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "content"))
      FileUtils.cp_r(File.join(YamiMUD::ROOT, "content", "example"), File.join(root, "content"))
      broken_pack(root)
      cfg = File.join(root, "yamimud.yml")
      File.write(cfg, YAML.dump({ "game" => { "content_packs" => %w[example], "start_room" => "sanctum:hall" } }))
      bin = File.join(YamiMUD::ROOT, "bin", "yamimud")
      out, st = Open3.capture2e(RbConfig.ruby, bin, "--config", cfg, "--root", root, "--check-content")
      assert_equal 0, st.exitstatus, out
      assert_match(/0 errors, 0 warnings/, out)
      out, st = Open3.capture2e(RbConfig.ruby, bin, "--config", cfg, "--root", root, "--check-content", "example,badcode,broken")
      assert_equal 1, st.exitstatus, out
      refute File.exist?(File.join(root, "data")), "the configured data directory is never touched"
    end
  end
end
