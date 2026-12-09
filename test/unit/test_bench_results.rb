# frozen_string_literal: true

require "test_helper"
require "json"

# Benchmark results say which code they measured: a file named for a
# release series ("vehicles-0.15-1000.json") must carry a version of that
# series, except the historical files documented in bench/results/README.md.
class TestBenchResults < Minitest::Test
  DIR = File.join(YamiMUD::ROOT, "bench", "results")

  # Measured during a series' development before its version bump; kept
  # as measured and listed in the README.
  HISTORICAL = %w[
    autonomy-0.11.json resources-0.12-unconnected.json
    stats-0.11.json stats-0.11-baseline.json stats-0.11-baseline-gc-tuned.json stats-0.11-gc-tuned.json stats-0.11-idle.json
    stats-0.12.json combat-scenarios-0.14.json
  ].freeze

  def test_versions_match_the_series_in_the_file_name
    files = Dir.glob(File.join(DIR, "*.json"))
    refute_empty files
    bad = files.filter_map do |f|
      name = File.basename(f)
      series = name[/-(\d+\.\d+)(?:-|\.json)/, 1] or next
      next if HISTORICAL.include?(name)

      v = JSON.parse(File.read(f))["version"].to_s
      "#{name}: version #{v.inspect}, series #{series}" unless v.start_with?("#{series}.")
    end
    assert_empty bad
  end

  def test_the_historical_exceptions_are_documented
    readme = File.read(File.join(DIR, "README.md"))
    HISTORICAL.each { |n| assert_includes readme, n }
  end
end
