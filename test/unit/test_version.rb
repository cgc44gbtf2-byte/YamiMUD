# frozen_string_literal: true

require_relative "../test_helper"

# (1.1.5) The number of a release is in three places: the code's, the file that
# the start guard and the update compare, and the README (test_docs).
class TestVersion < Minitest::Test
  def test_the_version_file_says_what_the_code_says
    assert_equal "#{YamiMUD::VERSION}\n", File.read(File.join(YamiMUD::ROOT, "VERSION"))
  end

  # An update that changes no data format can be hot-booted from 1.1.3 and
  # 1.1.4. Their classifiers take a change of these files for a data migration.
  def test_the_files_that_mean_a_data_migration_are_those_of_1_1_4
    sums = { "lib/yamimud/storage/migrator.rb" => "079437cdf3201e4c", "lib/yamimud/storage/store.rb" => "30d8e3f641836432", "lib/yamimud/storage/journal.rb" => "9560f59c413c0ff9",
             "lib/yamimud/world/persistence.rb" => "a84617bac24b6412", "lib/yamimud/accounts/player_store.rb" => "b9a9585c02531f5f" }
    sums.each { |f, sum| assert_equal sum, Digest::SHA256.file(File.join(YamiMUD::ROOT, f)).hexdigest[0, 16], "#{f}: a data migration, or put the change elsewhere (Deployment::Classifier)" }
  end
end
