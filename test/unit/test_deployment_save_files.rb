# frozen_string_literal: true

require_relative "../test_helper"
require "digest"

# (1.0.41) A release that touches one of the files that read and write
# saved data is a migration for every server it reaches: it can't be
# hot-booted, needs the supervisor, a stop and the administrator's explicit
# approval. 1.0.37 changed a log message in one of them, and nobody noticed
# until an update was refused.
#
# If this fails, move the change to another file, or, when the saved data
# really must be read or written differently, record the new digest here and
# say in the CHANGELOG that the update needs
# `update apply <release> --approve-migration`.
class TestDeploymentSaveFiles < Minitest::Test
  SAVE_FILES = {
    "lib/yamimud/accounts/player_store.rb" => "b9a9585c02531f5fcff114a263223a4a43ff5e878e2b4a1e740f1b52ccb1a782",
    "lib/yamimud/storage/journal.rb" => "9560f59c413c0ff922e8b1be9e76c03b2609bb06c4eac897a6f5c12b4aaff02b",
    "lib/yamimud/storage/migrator.rb" => "079437cdf3201e4c4845eccaa3f775fdca5321b720298c6200412a42a86ca758",
    "lib/yamimud/storage/store.rb" => "30d8e3f6418364322e05573c18ae2254b060c19bf6060e19dd881058f34afc65",
    "lib/yamimud/world/persistence.rb" => "a84617bac24b6412b589e1d27a7085412906e8d19f8ee044d4f0fdbf958518d0"
  }.freeze

  def test_no_release_becomes_a_migration_unnoticed
    root = YamiMUD::ROOT
    patterns = YamiMUD::Deployment::Classifier::MIGRATION_PATTERNS
    files = Dir.glob("lib/**/*.rb", base: root).select { |f| patterns.any? { |re| re.match?(f) } }.sort
    assert_equal SAVE_FILES.keys, files, "every file that makes a release a migration is listed"
    now = files.to_h { |f| [f, Digest::SHA256.file(File.join(root, f)).hexdigest] }
    assert_equal SAVE_FILES, now, "this change makes the release a migration for every server: see the top of this file"
  end

  def test_the_refusal_names_the_file
    c = YamiMUD::Deployment::Classifier.classify(files: ["lib/yamimud/world/persistence.rb", "lib/yamimud/ansi.rb"])
    assert_equal ["migration", ["persistence/schema files modified (1): lib/yamimud/world/persistence.rb"]], c.values_at("category", "reasons")
  end
end
