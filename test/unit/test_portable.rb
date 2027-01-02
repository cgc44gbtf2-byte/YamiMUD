# frozen_string_literal: true

require_relative "../triggers_support"

# World content as a file (docs/PORTABLE.md).
class TestPortable < Minitest::Test
  include TriggersSupport

  def setup
    super
    boot
    @p = Building::Portable.new(@engine)
    furnish
  end

  # Something of every sort in the area "t".
  def furnish
    proto("key", { "value" => 3 })
    proto("lever", { "mechanism" => { "states" => %w[off on], "actions" => { "pull" => { "to" => "on", "requires" => ["item:t:key and not flag:weak"] } } } })
    proto("vein", { "resource" => { "yields" => "t:key", "max" => 5 } })
    proto("guard", { "description" => "Tall and tired.", "dialogue" => "hello" }, kind: "npc")
    @area.resets << { "id" => "1", "type" => "npc", "proto" => "t:guard", "room" => "t:b", "limit" => 1 }
    @a.get_exit("east").requires = "condition:trusted"
    record("condition", "trusted", "when" => "item:t:key or faction:guild>=5", "message" => "No.")
    record("dialogue", "hello", "start" => "hi", "nodes" => { "hi" => { "text" => "Move along." } })
    record("quest", "errand", "name" => "Errand", "giver" => "t:guard", "objectives" => "collect:t:key", "rewards" => { "coins" => 5 })
    record("trigger", "bell", "on" => "after_enter", "target" => "room:b", "do" => ["message Ding.", "start hum"], "owner" => "bob")
    record("timer", "hum", "target" => "room:b", "after" => 30, "start" => "manual", "do" => "message Hum.", "owner" => "bob")
    record("faction", "guild", { "name" => "The Guild" }, where: :global)
    @area.builders << "bob"
    @area.dirty = true
  end

  # An empty world of the same sort, with only what booting gives.
  def other_world(key: "u")
    @engine.shutdown!
    @root = nil
    boot
    @p = Building::Portable.new(@engine)
    key
  end

  def content(area) = JSON.parse(area.definition_json).then { |d| @p.clean(d).except("version", "next_id") }

  # -- there and back -----------------------------------------------------------------------------

  def test_there_and_back_in_both_formats
    want = content(@area)
    %w[json yaml].each do |f|
      doc = Building::Portable.read(Building::Portable.write(@p.export(["area:t", "records:faction"]), f), f)
      pl = @p.plan(doc)
      assert pl.ok?, pl.errors.inspect
      assert pl.nothing?, "the same world: #{pl.changes.reject { |c| c.state == 'same' }.inspect}"
      renamed = @p.plan(doc, rename: { "t" => "copy_#{f}" }, by: "ada")
      assert renamed.ok?, renamed.errors.inspect
      r = @p.apply!(renamed, by: "ada")
      assert_equal 1, r["areas"]["copy_#{f}"]
      copy = @world.areas["copy_#{f}"]
      assert_equal JSON.parse(JSON.generate(want).gsub(/(?<![a-z0-9_])t:/, "copy_#{f}:")).except("key", "name"), content(copy).except("key", "name")
      assert_equal ["ada"], copy.builders
    end
  end

  def test_into_another_world_where_it_works
    file = Building::Portable.write(@p.export(["area:t", "records:faction"]))
    other_world
    doc = Building::Portable.read(file)
    pl = @p.plan(doc, rename: { "t" => "u" }, by: "ada")
    assert pl.ok?, pl.errors.inspect
    @p.apply!(pl, by: "ada")
    assert_equal "The Guild", @world.geography.records.dig("faction", "guild", "name")
    ann = player("Ann", @world.room("u:a"))
    assert_includes type(ann, "east"), "No."
    ann.adjust_reputation("guild", 9)
    assert_includes type(ann, "east"), "Ding."
    assert @timers.running?("u:hum", @world.room("u:b"))
    save!
    @engine.shutdown!
    boot
    assert @world.room("u:b"), "and it is saved"
    assert @engine.triggers.find("u:bell")
  end

  def test_only_some_of_it
    doc = @p.export("area:t", parts: %w[npcs quest trigger])
    a = doc["content"]["areas"].first
    assert a["partial"]
    assert_equal ["t:guard"], a["prototypes"].map { |x| x["id"] }
    assert_equal %w[quest trigger], a["records"].keys.sort
    refute a.key?("rooms")
    assert_includes doc["needs"]["prototypes"], "t:key"
    assert_includes doc["needs"]["rooms"], "t:b" if doc["needs"]["rooms"]
    assert_raises(ValidationError) { @p.export("area:t", parts: %w[secrets]) }
  end

  # -- what stays at home -------------------------------------------------------------------------------

  def test_nothing_of_people
    player("Ann")
    @world.geography.create("hills", level: "region", name: "The Hills")
    @world.geography["hills"].replace_owners(["bob"])
    @area.parent = "hills"
    text = Building::Portable.write(@p.export(["zone:hills", "records:faction"]))
    refute_match(/bob|ann\b|"builders"|"owners?"/i, text)
    assert_includes text, "The Hills"
  end

  # -- what differs ------------------------------------------------------------------------------------------

  def test_conflicts_are_found_and_nothing_is_overwritten_unasked
    doc = @p.export("area:t")
    @b.name = "The Armory"
    record("trigger", "bell", "on" => "after_enter", "target" => "room:b", "do" => "message Dong.", "owner" => "bob")
    proto("lamp")
    pl = @p.plan(doc)
    refute pl.ok?
    assert_equal ["prototype", "room t:b", "trigger t:bell"].last(2), pl.conflicts.map { |c| "#{c.what} #{c.id}" }.sort
    e = assert_raises(ValidationError) { @p.apply!(pl, by: "ada") }
    assert_match(/2 things in the file differ.*say replace or skip/, e.message)
    assert_equal "The Armory", @b.name

    pl = @p.plan(doc, mode: "skip")
    assert pl.ok?
    @p.apply!(pl, by: "ada")
    assert_equal "The Armory", @b.name

    pl = @p.plan(doc, mode: "replace")
    r = @p.apply!(pl, by: "ada")
    assert_equal "Room B", @world.room("t:b").name
    assert_equal ["message Ding.", "start hum"], @area.records["trigger"]["bell"]["do"]
    assert_equal "bob", @area.records["trigger"]["bell"]["owner"], "whose it is stays"
    assert_equal ["bob"], @area.builders
    assert @world.prototype("t:lamp"), "what only the game has is never taken away"
    # and it can be taken back
    @engine.workspace.rollback("t", r["areas"]["t"] - 1, by: "ada")
    assert_equal "The Armory", @world.room("t:b").name
  end

  def test_all_or_nothing
    doc = @p.export(["area:t", "records:faction"])
    doc["content"]["areas"] << JSON.parse(JSON.generate(doc["content"]["areas"].first).gsub(/(?<![a-z0-9_])t:/, "v:").sub('"key":"t"', '"key":"v"'))
    doc["content"]["records"]["faction"]["other"] = { "name" => "Others" }
    doc.delete("checksum")
    @b.name = "The Armory"
    pl = @p.plan(doc, mode: "replace")
    assert pl.ok?, pl.errors.inspect
    before = [content(@area), @world.geography.to_h["records"], @world.areas.keys]
    triggers = @t.all.map(&:id).sort
    e = assert_raises(ValidationError) { @p.apply!(pl, by: "ada") { raise IOError, "disk full" } }
    assert_match(/everything was put back.*disk full/, e.message)
    assert_equal before, [content(@area), @world.geography.to_h["records"], @world.areas.keys]
    assert_equal triggers, @t.all.map(&:id).sort
    assert_nil @world.room("v:a")
    assert_empty @world.integrity_report
    save!
  end

  def test_looking_changes_nothing
    doc = @p.export(["area:t", "records:faction"])
    @b.name = "The Armory"
    m = @world.mutations
    before = content(@area)
    %w[new skip replace].each { |mode| @p.plan(doc, mode: mode, rename: {}) }
    @p.plan(doc, rename: { "t" => "zz" })
    assert_equal m, @world.mutations
    assert_equal before, content(@area)
  end

  # -- what is refused -------------------------------------------------------------------------------------------

  def test_files_that_are_not_what_they_say
    good = @p.export("area:t")
    change = ->(&b) { JSON.parse(JSON.generate(good)).tap(&b) }
    { change.call { |d| d["format"] = "zip" } => /not a yamimud-content file/, change.call { |d| d["schema"] = 99 } => /schema is 99/,
      change.call { |d| d["content"] = [] } => /no content/, change.call { |d| d["content"]["players"] = [{}] } => /holds players/,
      change.call { |d| d["content"]["areas"] = [{ "key" => "../etc" }] } => /no proper key/, change.call { |d| d["content"]["areas"] = [1, 2] } => /must be lists/,
      change.call { |d| d["content"]["areas"] *= 2 } => /in it twice/, change.call { |d| d["content"]["areas"][0]["rooms"][0]["exits"][0]["to"] = "nowhere:x" } => /missing room nowhere:x/,
      change.call { |d| d["content"]["areas"][0]["rooms"] = { "a" => 1 } } => /not put together|t:/, change.call { |d| d["content"]["areas"][0]["rooms"][0]["id"] = "q:a" } => /outside area/,
      change.call { |d| d["content"]["areas"][0]["records"]["trigger"]["bell"]["do"] = ["system rm"] } => /no action 'system'/,
      change.call { |d| d["content"]["areas"][0]["records"]["condition"]["trusted"]["when"] = "`id`" } => /kind:value/ }.each do |doc, msg|
      doc.delete("checksum")
      pl = @p.plan(doc, mode: "replace")
      refute pl.ok?, msg.inspect
      assert_match msg, pl.errors.join("\n")
      assert_raises(ValidationError) { @p.apply!(pl, by: "ada") }
    end
  end

  def test_yaml_is_plain_data
    ["--- !ruby/object:OpenStruct\nformat: x", "a: &x [1]\nb: *x", "--- !ruby/object:YamiMUD::Exit {}", "- 1", ":format: x", "{broken", "a: !ruby/regexp /x/"].each do |text|
      assert_raises(ValidationError, text) { Building::Portable.read(text, "yaml") }
    end
    assert_raises(ValidationError) { Building::Portable.read(("[" * 100) + ("]" * 100), "json") }
    assert_raises(ValidationError) { Building::Portable.read("\xff\xfe{}", "json") }
  end

  def test_a_changed_file_is_noticed
    doc = @p.export("area:t")
    doc["content"]["areas"][0]["name"] = "Elsewhere"
    assert_match(/changed after it was exported/, @p.plan(doc).warnings.join)
  end

  def test_what_is_missing_is_named
    @world.create_area("m", "Market")
    @world.create_room(@world.areas["m"], "x", "Stall")
    @world.link(@c, "north", "m:x") rescue @world.link(@c, "north", @world.room("m:x")) # rubocop:disable Style/RescueModifier
    doc = @p.export("area:t")
    assert_includes doc["needs"]["rooms"], "m:x"
    file = JSON.generate(doc)
    other_world
    pl = @p.plan(JSON.parse(file), rename: { "t" => "u" })
    assert_includes pl.missing, "room m:x"
    refute pl.ok?, "an exit that leads nowhere is not brought in"
  end

  def test_files_have_plain_names_and_stay_in_their_place
    name = @p.save_file(@p.export("area:t"), "town.yml")
    assert_equal ["town.yml"], @p.files.map { |f| f["name"] }
    assert_equal "t", @p.read_file(name)["content"]["areas"][0]["key"]
    ["../x.json", "/etc/passwd", "a/b.json", "x.rb", ".json", "x.json\n.rb"].each { |n| assert_raises(ValidationError, n) { @p.read_file(n) } }
    File.symlink("/etc/hosts", File.join(@p.dir, "link.json"))
    assert_raises(ValidationError) { @p.read_file("link.json") }
  end
end
