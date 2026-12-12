# frozen_string_literal: true

require_relative "../test_helper"
require "yamimud/api_surface"

# The 1.0 public surface stays (docs/STABILITY.md). test/fixtures/api.json
# records it: the pack DSL, the script API (and the documented methods of
# api.rpg, api.combat, ...), the events packs subscribe to, the GMCP
# packages clients read, the settings, the launcher's options and every
# command and alias.
#
# Removing or renaming anything there is a breaking change: not in 1.x.
# Adding is fine, but run bin/gen-api-manifest so the record stays
# complete (this test fails until you do, so nothing is added unnoticed).
class TestPublicAPI < Minitest::Test
  MANIFEST = File.join(YamiMUD::ROOT, "test", "fixtures", "api.json")

  def setup
    @was = JSON.parse(File.read(MANIFEST))
    @now = self.class.surface
  end

  # (extracted once: it boots an engine for the command list)
  def self.surface = (@surface ||= YamiMUD::APISurface.extract)

  def diff = YamiMUD::APISurface.compare(@was.except("version", "schema"), @now.except("version", "schema"))

  def test_nothing_public_is_removed_or_renamed
    removed = diff.select { |_, d| d["removed"].any? }.transform_values { |d| d["removed"] }
    assert_empty removed, "removed from the 1.0 public surface (a breaking change, not allowed in 1.x; " \
                          "deprecate instead, see docs/STABILITY.md):\n#{removed.map { |s, l| "  #{s}: #{l.join(', ')}" }.join("\n")}"
  end

  def test_additions_are_recorded
    added = diff.select { |_, d| d["added"].any? }.transform_values { |d| d["added"] }
    assert_empty added, "new public surface, not yet recorded: run bin/gen-api-manifest\n" \
                        "#{added.map { |s, l| "  #{s}: #{l.join(', ')}" }.join("\n")}"
  end

  # A deprecated setting still works, and says what replaces it.
  def test_deprecated_settings_still_work_and_warn
    log = StringIO.new
    previous = YamiMUD::Log.logger
    YamiMUD::Log.logger = ::Logger.new(log)
    loopback = { "host" => "127.0.0.1" }
    cfg = YamiMUD::Config.load(nil, root: Dir.tmpdir, overrides: { "security" => { "first_account_owner" => true },
                                                                    "network" => loopback, "tls" => loopback, "websocket" => loopback })
    assert_equal({ "security.first_account_owner" => "security.dev_first_account_owner" }, cfg.deprecated_in_use)
    assert_match(/first_account_owner is deprecated; use security.dev_first_account_owner/, log.string)
    assert YamiMUD::AccountManager.allocate.tap { |m| m.instance_variable_set(:@config, cfg) }.dev_owner_bootstrap?, "and still works"
  ensure
    YamiMUD::Log.logger = previous
  end

  # (found by this test in the full suite) The content guard's
  # restrictions made Kernel's private methods public on every object.
  def test_the_content_guard_keeps_kernel_methods_private
    YamiMUD::Security::Restrictions.install!
    %i[system spawn fork exec abort open].each do |m|
      refute Object.public_method_defined?(m), "#{m} is public on every object"
      assert Object.private_method_defined?(m), "#{m} still exists"
    end
    refute Object.new.respond_to?(:system)
    %i[system spawn exec].each { |m| assert Kernel.respond_to?(m), "Kernel.#{m} stays callable (module function)" }
    assert_includes YamiMUD::APISurface.script_api, "spawn", "ScriptAPI#spawn stays public"
  end

  def test_the_data_schema_only_grows
    assert_operator @now["schema"], :>=, @was["schema"], "the data schema went backwards"
  end

  def test_the_surface_is_what_the_documents_say
    assert_operator @was["pack_dsl"].size, :>, 300
    %w[on command help_topic rpg_resource statistic combat_action companion_template].each { |m| assert_includes @was["pack_dsl"], m }
    %w[tell say move spawn gmcp rpg].each { |m| assert_includes @was["script_api"], m }
    %w[after_move character_login combat_action_completed companion_acquired].each { |e| assert_includes @was["events"], e }
    %w[Char.Vitals Room.Info Room.Occupants Companion.List].each { |p| assert_includes @was["gmcp"], p }
  end
end
