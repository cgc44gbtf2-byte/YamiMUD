# frozen_string_literal: true

require "test_helper"
require_relative "../effects_support"
require_relative "../advancement_support"

# Fixes before the public 1.0.0 release, each with its regression tests:
#
#   1. effects staff tools use the shared ownership and staff rules
#   2. vehicleadmin spawn needs the prototype's area and the destination's
#   3. restores are staged, checked, rolled back and recovered
#   4. the prompt's target follows combat perception
#   5. prompt conditions use the combat system's vital resource
#   6. help overrides can't weaken permissions; the Studio index is filtered
class TestReleaseFixes < Minitest::Test
  include YamiMUD
  include TestSupport
  include EffectsSupport

  # (act and its fake session, from the advancement tests)
  FakeAccount = AdvancementSupport::FakeAccount
  FakeSession = AdvancementSupport::FakeSession
  def act(actor, line, role: "player")
    sess = FakeSession.new(actor, role)
    verb, args = line.split(" ", 2)
    command = @engine.commands.lookup(verb, role) or return "Huh?"
    ctx = Commands::Context.new(engine: @engine, session: sess, actor: actor, command: command, verb: verb, args: args.to_s)
    @engine.instance_variable_get(:@dispatcher).execute(ctx)
    sess.lines.join("\n")
  end

  P = YamiMUD::Presentation

  # -- 1. effects staff tools ------------------------------------------------------------------------

  def players_things
    fxboot(%w[companions])
    @world.areas["wardrobe"].builders << "bob"
    pia = person("Pia")
    bob = person("Bob")
    cub = @engine.companions.grant!(pia, "wolf_pup", room: @world.room("wardrobe:dressing"))
    ruby = @world.spawn("armory:ruby", into: @world.room("wardrobe:dressing")) # (on the ground, bound to Pia)
    @g.change_item(ruby) { |g| g["own"] = { "mode" => "character", "id" => "Pia" } }
    jeep = @world.spawn("motorpool:jeep", into: @world.room("wardrobe:dressing"))
    @vs.prepare(jeep)
    @vs.set_owner(jeep, pia, force: true)
    merc = @world.spawn("wardrobe:mercenary", into: @world.room("wardrobe:dressing"))
    [pia, bob, cub, ruby, jeep, merc]
  end

  def test_effects_staff_tools_protect_players_things_like_every_staff_command
    pia, bob, cub, ruby, jeep, merc = players_things
    refused = /Only admins may do that/
    { "cub" => cub, "ruby" => ruby, "jeep" => jeep, "pia" => pia }.each do |word, thing|
      out = act(bob, "effects staff apply starlight on #{word} 30", role: "builder")
      assert_match(refused, out, "a builder may not change #{thing.name}: #{out}")
      out = act(bob, "effects staff aura resonant aura on #{word} 30", role: "builder")
      assert_match(/Only admins|not permitted/i, out) unless word == "ruby"
    end
    refute_match(/Only admins|don't build/, act(bob, "effects staff apply starlight on mercenary 30", role: "builder"),
                 "an area's own NPC is its builders'")
    refute_match(/Only admins|don't build/, act(bob, "effects staff apply starlight on cub 30", role: "admin"), "admins may")
    @world.areas["wardrobe"].builders.delete("bob")
    assert_match(/don't build/, act(bob, "effects staff apply starlight on mercenary 30", role: "builder"))
  end

  def test_players_own_things_by_the_shared_ownership_answer
    pia, bob, cub, ruby, jeep, = players_things
    [cub, ruby, jeep, pia].each do |thing|
      assert Ownership.owned_by?(@engine, thing, pia), "#{thing.name} is Pia's"
      refute Ownership.owned_by?(@engine, thing, bob), "#{thing.name} is not Bob's"
      refute @a.owns?(bob, thing), "effects: #{thing.name} is not Bob's to change"
    end
    assert @a.owns?(pia, cub), "her companion's effects are hers to choose"
  end

  # -- 2. vehicle spawning -----------------------------------------------------------------------------

  def test_vehicle_spawning_needs_both_the_prototypes_area_and_the_rooms
    fxboot
    bob = person("Bob")
    here = @world.room("wardrobe:dressing")
    count = -> { here.contents.count { |e| e.respond_to?(:proto_id) && e.proto_id == "motorpool:jeep" } }
    @world.areas["wardrobe"].builders << "bob"
    assert_match(/don't build the area of motorpool:jeep/, act(bob, "vehicleadmin spawn motorpool:jeep", role: "builder"))
    @world.areas["motorpool"].builders << "bob"
    @world.areas["wardrobe"].builders.delete("bob")
    assert_match(/don't build this area/, act(bob, "vehicleadmin spawn motorpool:jeep", role: "builder"))
    assert_equal 0, count.()
    @world.areas["wardrobe"].builders << "bob"
    assert_match(/Spawned/, act(bob, "vehicleadmin spawn motorpool:jeep", role: "builder"))
    assert_equal 1, count.()
    assert_match(/not a vehicle/, act(bob, "vehicleadmin spawn wardrobe:iron_mask", role: "builder"))
    assert_match(/No such prototype/, act(bob, "vehicleadmin spawn motorpool:nothing", role: "builder"))
    assert_match(/Spawned/, act(bob, "vehicleadmin spawn motorpool:jeep", role: "admin"), "admins anywhere")
  end

  # -- 3. restores -------------------------------------------------------------------------------------

  def data_with(dir, marker)
    FileUtils.mkdir_p(File.join(dir, "players"))
    File.write(File.join(dir, "meta.json"), JSON.generate({ "schema" => Migrator::CURRENT, "snapshot_seq" => 1 }))
    File.write(File.join(dir, "players", "#{marker}.json"), JSON.generate({ "id" => "c-#{marker}", "name" => marker.capitalize, "snapshot" => 1 }))
  end

  def manager
    @data = File.join(@root, "data")
    @bk = File.join(@root, "backups")
    data_with(@data, "older")
    b = BackupManager.new(data_dir: @data, backup_dir: @bk)
    name = File.basename(b.snapshot!("test"))
    FileUtils.rm_rf(@data)
    data_with(@data, "current")
    [b, name]
  end

  def files(dir) = Dir.glob(File.join(dir, "**", "*")).map { |f| f.delete_prefix(dir) }.sort

  def test_a_restore_is_staged_checked_and_swapped_in
    b, name = manager
    aside = b.restore!(name)
    assert File.exist?(File.join(@data, "players", "older.json")), "the backup is in place"
    assert File.exist?(File.join(aside, "players", "current.json")), "the previous data kept aside"
    refute File.exist?(BackupManager.staging_path(@data))
    refute File.exist?(BackupManager.journal_path(@data))
  end

  def test_a_backup_that_fails_its_check_changes_nothing
    b, name = manager
    File.write(File.join(@bk, name, "players", "older.json"), "{ not json")
    before = files(@data)
    err = assert_raises(StorageError) { b.restore!(name) }
    assert_match(/failed its check.*nothing was changed/m, err.message)
    assert_equal before, files(@data)
    assert_empty Dir.glob("#{@data}.pre-restore-*")
    refute File.exist?(BackupManager.staging_path(@data)), "the staging copy is removed"
    File.write(File.join(@bk, name, "players", "older.json"), "42") # (valid JSON, not a player: a finding, never a crash)
    assert_match(/failed its check/, assert_raises(StorageError) { b.restore!(name) }.message)
    assert_equal before, files(@data)
  end

  def test_a_failure_while_swapping_is_rolled_back
    b, name = manager
    before = files(@data)
    b.swap_hook = -> { raise IOError, "disk full" }
    err = assert_raises(StorageError) { b.restore!(name) }
    assert_match(/rolled back: disk full/, err.message)
    assert_equal before, files(@data), "the previous data is back where it was"
    assert_empty Dir.glob("#{@data}.pre-restore-*")
    refute File.exist?(BackupManager.staging_path(@data))
    refute File.exist?(BackupManager.journal_path(@data))
  end

  def test_an_interrupted_restore_is_recovered_before_anything_opens_the_data
    b, name = manager
    before = files(@data)
    # killed between the two renames: the data aside, the copy staged, the journal written
    b.swap_hook = -> { raise Interrupt }
    b.define_singleton_method(:write_journal) { |path, h| File.write(path, JSON.generate(h)) }
    BackupManager.singleton_class.alias_method(:real_rollback!, :rollback!)
    BackupManager.define_singleton_method(:rollback!) { |*| nil } # (the process died: nothing rolled back)
    begin
      assert_raises(StorageError) { b.restore!(name) }
    ensure
      BackupManager.singleton_class.alias_method(:rollback!, :real_rollback!)
    end
    File.write(BackupManager.journal_path(@data), JSON.generate({ "backup" => name, "staging" => BackupManager.staging_path(@data),
                                                                   "aside" => Dir.glob("#{@data}.pre-restore-*").first, "state" => "swapping" }))
    refute File.directory?(@data), "the data directory is missing, as after a crash at that moment"
    assert_equal "rolled back", BackupManager.recover_interrupted!(@data)
    assert_equal before, files(@data)
    refute File.exist?(BackupManager.journal_path(@data))
    refute File.exist?(BackupManager.staging_path(@data))

    # both renames done, only the journal left: the restore stands
    b.swap_hook = nil
    b.restore!(name)
    File.write(BackupManager.journal_path(@data), JSON.generate({ "backup" => name, "state" => "swapping" }))
    assert_equal "completed", BackupManager.recover_interrupted!(@data)
    assert File.exist?(File.join(@data, "players", "older.json"))
  end

  def test_the_engine_recovers_an_interrupted_restore_at_start
    fxboot
    data = @engine.config.path_for("storage.data_dir")
    @engine.shutdown!
    File.write(File.join(data, "marker.txt"), "the world before the restore")
    aside = "#{data}.pre-restore-test"
    staging = BackupManager.staging_path(data)
    FileUtils.mkdir_p(staging)
    File.rename(data, aside) # (killed between the two renames)
    File.write(BackupManager.journal_path(data), JSON.generate({ "staging" => staging, "aside" => aside, "state" => "swapping" }))
    fxboot
    assert_equal "the world before the restore", File.read(File.join(data, "marker.txt")), "the previous data is back, not an empty new world"
    refute File.directory?(aside)
    refute File.exist?(BackupManager.journal_path(data))
    refute File.directory?(staging)
  end

  # -- 4. and 5. the prompt's target and conditions ------------------------------------------------------

  def fight
    fxboot(%w[companions])
    me = person("Pia", "arena:yard")
    @wolf = @world.spawn("arena:wolf", into: @world.room("arena:yard"))
    @c.engage(me, @wolf)
    @sess = Struct.new(:character).new(me)
    P::Prefs.set(@engine, me, "prompt", "detailed")
    me
  end

  def prompt = ANSI.strip(@engine.presentation.prompt(@sess))

  def test_the_prompt_shows_a_target_only_as_combat_lets_you_see_it
    me = fight
    assert_match(/\[fighting a grey wolf: unhurt\]/, prompt)
    @world.room("arena:yard").set_flag("dark")
    @a.instance_variable_set(:@desc_cache, nil) if @a.instance_variable_defined?(:@desc_cache)
    level = @c.target_view(me, me, @wolf, 0)
    refute_equal :full, level, "the dark hides it from combat too"
    p = prompt
    refute_includes p, "grey wolf", "no name the combat system wouldn't give: #{p}"
    refute_match(/unhurt|scratched|wounded|collapse/, p, "no condition without a full view")
    assert_match(/\[fighting (someone|an? [a-z ]+)\]/, p)
    @world.room("arena:yard").clear_flag("dark")
    assert_match(/grey wolf: unhurt/, prompt, "seen again")
    # the same rule as 'combat' for any level it gives: a glimpse is a shape, out of sight is someone
    @c.define_singleton_method(:target_view) { |*| :vague }
    p = prompt
    refute_match(/unhurt|scratched|wounded|collapse/, p, "a glimpse gives no condition: #{p}")
    refute_includes p, "grey wolf", "a glimpse names no one"
    @c.define_singleton_method(:target_view) { |*| :none }
    assert_match(/\[fighting someone\]/, prompt)
  end

  def test_prompt_conditions_use_the_combat_vital_resource
    pack("vital", "combat_policy vital: :stamina\n")
    fxboot(%w[companions vital])
    me = person("Pia", "arena:yard")
    wolf = @world.spawn("arena:wolf", into: @world.room("arena:yard"))
    cub = @engine.companions.grant!(me, "wolf_pup", room: @world.room("arena:yard"))
    assert_equal "stamina", @c.vital_id(wolf).to_s
    @rpg.atomic(reason: :test) { |x| x.on(wolf).consume(:stamina, @rpg.resource_max(wolf, :stamina) * 0.75) }
    @rpg.atomic(reason: :test) { |x| x.on(cub).consume(:stamina, @rpg.resource_max(cub, :stamina) * 0.5) }
    @c.engage(me, wolf)
    sess = Struct.new(:character).new(me)
    P::Prefs.set(@engine, me, "prompt", "detailed")
    p = ANSI.strip(@engine.presentation.prompt(sess))
    assert_match(/grey wolf: (badly wounded|near collapse)/, p, "the wolf's stamina, not its untouched health: #{p}")
    assert_match(/cub 50%/, p, "the companion's vital too")
  end

  # -- 6. help permissions ----------------------------------------------------------------------------

  def test_help_overrides_never_weaken_a_commands_permission
    pack("loose", "help_topic :shutdown, 'Turns the server off, gently.', summary: 'Server off.', permission: :play\n" \
                  "help_topic :saveall, 'Saves everything.', summary: 'Save.'\n")
    fxboot(%w[loose])
    h = @engine.presentation.help
    f = P::Format.plain(width: 80)
    assert_equal "admin", h.entries["shutdown"].permission, "the command's admin stands over the topic's play"
    assert_equal "admin", h.entries["saveall"].permission, "a topic with no permission takes the command's"
    assert_includes h.page(f, "shutdown", "player"), "No help found on 'shutdown'"
    assert_includes h.page(f, "shutdown", "admin"), "gently"
    refute(h.search("server off", "player").any? { |e| e.id == "shutdown" })
    @world.geography.records["help_topic"] = { "saveall" => { "text" => "Anyone may read this.", "permission" => "play" } }
    @engine.world_definitions_changed
    assert_equal "admin", h.entries["saveall"].permission, "nor a Studio record"
    @world.geography.records["help_topic"] = { "look" => { "text" => "Staff notes on looking.", "permission" => "admin" } }
    @engine.world_definitions_changed
    assert_equal "admin", h.entries["look"].permission, "a stricter override does apply"
  end

  StudioCtx = Struct.new(:role) do
    def can?(cap) = YamiMUD::Permissions.allowed?(role, cap)
    def require!(cap) = (raise YamiMUD::PermissionDenied, cap unless can?(cap))
  end

  def test_the_studio_help_index_and_previews_follow_the_role
    fxboot
    api = Studio::API.allocate
    api.instance_variable_set(:@engine, @engine)
    builder = api.presentation_defs(StudioCtx.new("builder"), {})
    ids = builder["help"].map { |e| e["id"] }
    assert_includes ids, "look"
    refute_includes ids, "shutdown", "builders don't see admins' commands"
    refute_includes builder["categories"].keys, "administration"
    admin = api.presentation_defs(StudioCtx.new("admin"), {})
    assert_includes admin["help"].map { |e| e["id"] }, "shutdown"
    r = api.presentation_preview(StudioCtx.new("builder"), { "kind" => "help", "query" => "shutdown" })
    assert_includes r["plain"], "No help found"
    r = api.presentation_preview(StudioCtx.new("builder"), { "kind" => "command", "command" => "help search shutdown" })
    refute_match(/^\s+shutdown\s/, r["plain"])
    r = api.presentation_preview(StudioCtx.new("builder"), { "kind" => "command", "command" => "commands" })
    refute_match(/\bshutdown\b/, r["plain"])
  end
end
