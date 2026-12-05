# frozen_string_literal: true

require_relative "../test_helper"

# Content DSL, loader, hot reload and behaviour isolation, exercised against
# a booted engine with networking on an ephemeral port.
class TestContent < Minitest::Test
  def setup
    @root = tmpdir
    @packs = File.join(@root, "content")
    FileUtils.mkdir_p(File.join(@packs, "demo"))
  end

  def teardown
    @engine&.shutdown! unless @engine.nil? || @engine.state == :stopped
    super
  end

  def write_pack(body, name: "demo")
    FileUtils.mkdir_p(File.join(@packs, name))
    File.write(File.join(@packs, name, "pack.rb"), body)
  end

  def boot(packs = ["demo"], strict: true)
    cfg = build_config(@root, "game" => { "content_packs" => packs, "strict_content" => strict })
    @engine = YamiMUD::Engine.new(cfg).boot!
  end

  def test_generic_definitions_and_custom_kinds
    write_pack(<<~RUBY)
      race :elf do
        name "Elf"
        traits :night_vision, :keen_ears
        modifiers dex: 2
        on_apply { |c| c[:elf] = true }
      end
      define_kind :spell
      spell :spark do
        cost 3
      end
      help_topic :lore, "Ancient things."
    RUBY
    boot
    elf = @engine.content.get(:race, :elf)
    assert_equal "Elf", elf[:name]
    assert_equal %i[night_vision keen_ears], elf[:traits]
    assert_equal({ dex: 2 }, elf[:modifiers])
    assert elf.hook?(:on_apply)
    assert elf.frozen?
    assert_equal 3, @engine.content.get(:spell, :spark)[:cost]
    assert_equal "Ancient things.", @engine.content.get(:help_topic, :lore)[:text]
  end

  def test_duplicate_definition_across_packs_fails_cleanly
    write_pack("trait(:brave) { name 'Brave' }\ncommand('alpha') { |c| c.reply('a') }")
    write_pack("trait(:brave) { name 'Also brave' }\ncommand('beta') { |c| c.reply('b') }", name: "other")
    boot(%w[demo other], strict: false)
    assert_equal "Brave", @engine.content.get(:trait, :brave)[:name]
    assert @engine.commands.find("alpha")
    assert_nil @engine.commands.find("beta"), "a failed pack must leave nothing registered"
  end

  def test_strict_mode_aborts_boot_on_syntax_error
    write_pack("trait :x do\n")
    assert_raises(YamiMUD::ContentError) { boot }
  end

  def test_reload_failure_keeps_previous_version
    write_pack("command('hello') { |c| c.reply('v1') }")
    boot
    v1 = @engine.commands.find("hello")
    write_pack("command('hello') { |c| c.reply('v2') }\nraise 'oops'")
    assert_raises(RuntimeError) { @engine.loader.reload("demo") }
    assert_same v1, @engine.commands.find("hello")

    write_pack("command('hello') { |c| c.reply('v2') }")
    @engine.loader.reload("demo")
    refute_same v1, @engine.commands.find("hello")
  end

  def test_pack_cannot_override_core_without_opt_in_and_unload_restores
    write_pack("command('look', override: true) { |c| c.reply('custom look') }")
    boot
    assert_equal "pack:demo", @engine.commands.find("look").owner
    @engine.loader.unload("demo")
    assert_equal :core, @engine.commands.find("look").owner

    write_pack("command('look') { |c| c.reply('x') }")
    assert_raises(YamiMUD::ContentError) { @engine.loader.load_pack("demo") }
  end

  def test_include_file_cannot_escape_pack
    File.write(File.join(@root, "evil.rb"), "raise 'should not load'")
    write_pack("include_file '../../evil.rb'")
    assert_raises(YamiMUD::ContentError) { boot }
  end

  def test_invalid_pack_names_rejected
    boot([])
    assert_raises(YamiMUD::ContentError) { @engine.loader.pack_dir("../etc") }
  end

  def test_behaviours_timers_events_and_isolation
    write_pack(<<~RUBY)
      behavior :counter do
        every 0.1 do |npc, api|
          npc.runtime[:ticks] = (npc.runtime[:ticks] || 0) + 1
        end
        on(:said) { |npc, event, api| npc.runtime[:heard] = event[:message] }
      end
      behavior :broken do
        every 0.1 do |npc, api|
          raise "behaviour bug"
        end
      end
    RUBY
    boot
    world = @engine.world
    area = world.areas["limbo"]
    world.create_prototype(area, "bot", "npc", "name" => "a bot", "behaviors" => %w[counter broken])
    npc = world.spawn("limbo:bot", into: world.room("limbo:void"))
    deadline = Time.now + 1.5
    @engine.loop_once while Time.now < deadline
    assert_operator npc.runtime[:ticks], :>=, 5
    assert_includes npc.runtime[:disabled_behaviors], :broken
    refute_includes npc.runtime[:disabled_behaviors], :counter

    @engine.events.publish(:said, actor: Object.new, room: npc.room, message: "hi bot")
    assert_equal "hi bot", npc.runtime[:heard]

    world.destroy(npc)
    assert_empty @engine.scheduler.tasks_for(npc)
  end

  def test_unknown_behaviour_is_warned_not_fatal
    boot([])
    world = @engine.world
    world.create_prototype(world.areas["limbo"], "ghost", "npc", "behaviors" => ["nope"])
    assert world.spawn("limbo:ghost", into: world.room("limbo:void"))
  end

  def test_example_pack_seeds_world
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content", "example"), @packs)
    cfg = build_config(@root, "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall", "strict_content" => true })
    @engine = YamiMUD::Engine.new(cfg).boot!
    hall = @engine.world.room("sanctum:hall")
    assert_equal ["the keeper"], hall.npcs.map(&:name)
    assert @engine.world.room("sanctum:hall").get_exit("north").closed?
    assert @engine.content.get(:behavior, :greeter)
  end
end
