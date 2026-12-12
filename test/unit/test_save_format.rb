# frozen_string_literal: true

require_relative "../test_helper"

# The saved fields of each kind of entity, pinned to the data schema
# (0.29.0). The data schema is what stops an older engine from loading data
# it would silently lose fields of when it saves (Storage::Migrator). From
# 0.24 to 0.26 fields were added without a bump, and only companions (0.26.0)
# turned out to matter: schema 10 was added for them at 0.29.0. This test
# makes that impossible to miss again.
#
# The keys are read from the to_h methods' source, so a new field is seen
# the moment it is written, whether or not any test data has it.
#
# When this fails because you added a field: add a migration (MIGRATIONS[n]
# upgrading n to n + 1; usually a no-op with a comment saying what it
# protects), bump Migrator::CURRENT, and add a row for the new schema here.
class TestSaveFormat < Minitest::Test
  FILES = {
    "entity" => "world/entity.rb",
    "item" => "world/item.rb",
    "npc" => "world/mobile.rb",
    "character" => "world/character.rb",
    "vehicle" => "world/vehicle.rb"
  }.freeze

  SAVED = {
    10 => {
      "entity" => %w[description flags id keywords kind name props stats],
      "item" => %w[capacity contents gear key proto_id spawned_by],
      "npc" => %w[aboard appearance behaviors combat companion contents crafting home_id mind proto_id spawned_by vehicle wallet],
      "character" => %w[aboard account_name appearance combat contents conversations crafting created_at discovered explored last_login
                        quests reputation room_id settings wallet],
      "vehicle" => %w[appearance capacity combat companion contents crafting home_id proto_id spawned_by vehicle]
    }
  }.freeze

  # The keys a to_h method writes (`"key" =>` in its hash, `h["key"] =`),
  # with those of the *_h helpers of the same file it merges in
  # (Character#gameplay_h).
  def keys_in(file)
    src = File.read(File.join(YamiMUD::ROOT, "lib", "yamimud", file))
    bodies = src.scan(/^ *def (?:to_h|[a-z]+_h) = [^\n]*$|^ *def (?:to_h|[a-z]+_h)\b(?![^\n]*=)(?:.|\n)*?^ {4}end\b/)
    flunk("no to_h in #{file}") unless src.match?(/def to_h\b/)
    bodies.flat_map { |b| b.scan(/"([a-z0-9_]+)" =>/) + b.scan(/h\["([a-z0-9_]+)"\] *=/) }.flatten.uniq.sort
  end

  def test_the_pinned_fields_are_for_the_current_schema
    assert_equal YamiMUD::Migrator::CURRENT, SAVED.keys.max,
                 "Migrator::CURRENT is #{YamiMUD::Migrator::CURRENT}: add its row to SAVED (the fields it saves)"
  end

  def test_no_saved_field_is_added_without_a_schema_bump
    pinned = SAVED.fetch(YamiMUD::Migrator::CURRENT)
    FILES.each do |kind, file|
      found = keys_in(file)
      added = found - pinned.fetch(kind)
      assert_empty added, "#{kind} (#{file}) saves #{added.inspect}, not in schema #{YamiMUD::Migrator::CURRENT}. " \
                          "An older engine on this schema would drop it on save: add a migration and bump the schema " \
                          "(see the comment at the top of this test)"
      gone = pinned.fetch(kind) - found
      assert_empty gone, "#{kind} no longer writes #{gone.inspect}: update SAVED (old data with it must still load)"
    end
  end

  def test_newer_data_is_refused
    Dir.mktmpdir do |dir|
      store = YamiMUD::Store.new(dir, fsync: false)
      store.write_json("meta.json", { "schema" => YamiMUD::Migrator::CURRENT + 1, "snapshot_seq" => 0 })
      err = assert_raises(YamiMUD::StorageError) { YamiMUD::Migrator.new(store, backups: nil).migrate! }
      assert_match(/newer than this engine supports/, err.message)
    end
  end
end
