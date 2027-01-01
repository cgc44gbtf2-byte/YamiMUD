# frozen_string_literal: true

require_relative "../test_helper"

# (1.1.2) Every engine pack by itself with only what it needs (docs/PACKS.md),
# the smallest server, all of them, and the optional showcase: each clean
# under the strict content check, and each booting.
class TestPackLoading < Minitest::Test
  NEEDS = {
    "example" => %w[], "worldkit" => %w[], "rpg" => %w[], "resources" => %w[], "equipment" => %w[],
    "combat" => %w[rpg resources equipment],
    "vehicles" => %w[worldkit rpg resources equipment],
    "economy" => %w[equipment], "advancement" => %w[equipment], "appearance" => %w[equipment],
    "effects" => %w[equipment appearance],
    "ranks" => %w[equipment advancement],
    "skills" => %w[rpg resources equipment combat skill_combat],
    "skill_combat" => %w[rpg resources equipment combat],
    "ascension" => %w[equipment advancement appearance effects],
    "companions" => %w[worldkit rpg resources equipment vehicles],
    "parties" => %w[], "notes" => %w[],
    "extraction" => %w[worldkit equipment],
    "territory" => %w[worldkit], "property" => %w[equipment],
    "warfare" => %w[], "construction" => %w[], "achievements" => %w[],
    # (1.1.5) optional: water, air and space. Each of the three by itself.
    "environments" => %w[rpg resources],
    "aquatic" => %w[worldkit rpg resources equipment combat vehicles environments],
    "aviation" => %w[worldkit rpg resources equipment combat vehicles environments],
    "space" => %w[worldkit rpg resources equipment combat vehicles environments]
  }.freeze
  ENVIRONMENTS = %w[environments aquatic aviation space].freeze
  # (1.2.0) The engine's own example world; config/yamimud.yml is the game's.
  CONFIGURED = YAML.load_file(File.join(YamiMUD::ROOT, "config", "showcase.yml"))["game"]["content_packs"].freeze
  GAME = "ashen_dominion"

  def in_order(packs) = CONFIGURED & packs

  def check!(packs)
    cfg = YamiMUD::Config.load(nil, root: YamiMUD::ROOT, overrides: { "game" => { "content_packs" => packs, "start_room" => "sanctum:hall" },
                                                                        "logging" => { "enabled" => false } })
    c = YamiMUD::Content::Checker.new(cfg).run
    assert c.ok?(strict: true), "#{packs.join(', ')}:\n#{c.report}"
  end

  def boot!(packs)
    root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)
    engine = YamiMUD::Engine.new(build_config(root, "game" => { "content_packs" => packs, "start_room" => "sanctum:hall", "strict_content" => true }))
    engine.boot!
    assert engine.world.room("sanctum:hall")
    yield engine if block_given?
  ensure
    engine&.shutdown!
  end

  def test_there_are_twenty_four_engine_packs_four_for_environments_and_the_showcase
    assert_equal 24, (NEEDS.keys - ENVIRONMENTS).size
    assert_equal ENVIRONMENTS, CONFIGURED.last(5)[0, 4]
    assert_equal NEEDS.keys.sort + %w[showcase], CONFIGURED[..-2].sort + [CONFIGURED.last]
    assert_equal (CONFIGURED + [GAME]).sort, Dir.children(File.join(YamiMUD::ROOT, "content")).sort
  end

  def test_each_pack_with_only_what_it_needs
    NEEDS.each { |pack, needs| check!(in_order([pack, *needs])) }
  end

  def test_each_pack_boots_beside_the_example
    NEEDS.each { |pack, needs| boot!(in_order(["example", pack, *needs])) }
  end

  # (1.1.5) What a pack says it needs is what it needs, and a server without
  # it is told so by name.
  def test_dependencies_are_written_down
    ENVIRONMENTS.drop(1).each do |pack|
      said = File.read(File.join(YamiMUD::ROOT, "content", pack, "pack.rb"))[/^depends_on (.*)$/, 1].scan(/"(\w+)"/).flatten
      assert_empty said - NEEDS[pack], pack
      cfg = YamiMUD::Config.load(nil, root: YamiMUD::ROOT, overrides: { "game" => { "content_packs" => in_order(["example", pack, *NEEDS[pack]]) - %w[environments] }, "logging" => { "enabled" => false } })
      assert_match(/#{pack}.*environments/m, YamiMUD::Content::Checker.new(cfg).run.report)
    end
  end

  def test_no_engine_pack_needs_the_showcase
    check!(CONFIGURED - %w[showcase])
    files = Dir[File.join(YamiMUD::ROOT, "{lib,content}", "**", "*.{rb,json}")].reject { |f| f.include?("/content/showcase/") }
    files.each { |f| refute_match(/showcase/, File.read(f, encoding: "utf-8"), f) }
  end

  # (1.2.0) The engine packs in the order of the showcase's configuration,
  # then the game; water, air and space and the showcase are not in it.
  def test_the_game_runs_on_the_twenty_four_engine_packs
    %w[yamimud ashen_dominion].each do |c|
      game = YAML.load_file(File.join(YamiMUD::ROOT, "config", "#{c}.yml"))["game"]
      assert_equal CONFIGURED - ENVIRONMENTS - %w[showcase] + [GAME], game["content_packs"], c
    end
  end

  def test_the_showcase_with_any_of_them
    check!(CONFIGURED)
    NEEDS.each { |pack, needs| check!(in_order(["example", "showcase", pack, *needs])) }
  end

  def test_the_example_alone_is_a_server
    boot!(%w[example]) do |e|
      assert_equal %w[sanctum:garden sanctum:hall sanctum:library], e.world.areas.values.flat_map { |a| a.rooms.keys }.sort
    end
  end

  def test_the_ready_made_configuration_is_strict_and_boots
    raw = YAML.load_file(File.join(YamiMUD::ROOT, "config", "showcase.yml"))
    assert_equal true, raw["game"]["strict_content"]
    assert_equal "rounds", raw["combat"]["mode"]
    assert_equal [true, "127.0.0.1", false], [raw["studio"]["enabled"], raw["studio"]["host"], raw["studio"]["allow_remote"]]
    assert_equal [true, nil, false], raw["deployment"].values_at("enabled", "repository", "automatic_deploy")
    boot!(CONFIGURED) { |e| assert e.combat.enabled? }
  end
end
