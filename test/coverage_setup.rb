# frozen_string_literal: true

# Test coverage (1.0.30), only when asked for: COVERAGE=1, which
# `rake test:coverage` sets. test_helper.rb loads this before the engine.
# Never part of a running server: nothing under lib/ knows of it.
#
# Each worker process writes its own result; the Rake task puts them
# together under coverage/. Servers that tests start as separate processes
# (copyover, crash and supervisor tests) are not counted.
begin
  require "simplecov"
rescue LoadError
  abort "COVERAGE=1 needs the simplecov gem: bundle install (docs/DEVELOPMENT.md)"
end

module CoverageSetup
  ROOT = File.expand_path("..", __dir__)

  GROUPS = {
    "Combat" => %r{/lib/yamimud/combat}, "Statistics and skills" => %r{/lib/yamimud/rpg},
    "Equipment" => %r{/lib/yamimud/gear}, "Companions" => %r{/lib/yamimud/companions},
    "Economy" => %r{/lib/yamimud/economy}, "Vehicles" => %r{/lib/yamimud/vehicles},
    "Extraction" => %r{/lib/yamimud/extraction}, "Territory, property, war" => %r{/lib/yamimud/(territory|property|warfare|construction)},
    "NPCs" => %r{/lib/yamimud/(ai|interact)}, "Persistence" => %r{/lib/yamimud/(storage/|engine/persistence|world/persistence)},
    "Networking" => %r{/lib/yamimud/net/}, "Permissions and security" => %r{/lib/yamimud/(security/|permissions|ownership|accounts/)},
    "Deployment" => %r{/lib/yamimud/deployment}, "Content-pack APIs" => %r{/lib/yamimud/content/},
    "Ashen Dominion" => %r{/content/ashen_dominion/}, "Bundled packs" => %r{/content/(?!ashen_dominion)}
  }.freeze

  # Most tests load the packs from a copy of content/ in a temporary
  # directory: what ran there counts for the file it is a copy of. A file
  # loaded many times has its counts added up.
  module ContentCopies
    def result(...)
      super.each_with_object({}) do |(path, data), out|
        path = File.join(ROOT, "content", Regexp.last_match(1)) if path =~ %r{\A(?!#{Regexp.escape(ROOT)}/).*?/content/(\w+/.+\.rb)\z}
        next unless path.start_with?("#{ROOT}/") && File.file?(path)

        lines = data.is_a?(Hash) ? data[:lines] : data
        out[path] = out[path] ? { lines: add(out[path][:lines], lines) } : { lines: lines }
      end
    end

    private

    def add(a, b) = Array.new([a.size, b.size].max) { |i| a[i].nil? && b[i].nil? ? nil : a[i].to_i + b[i].to_i }
  end

  def self.start!
    require "coverage"
    Coverage.singleton_class.prepend(ContentCopies)
    configure
    SimpleCov.command_name(ENV["COVERAGE_WORKER"] || "tests")
    SimpleCov.enable_coverage_for_eval if SimpleCov.respond_to?(:enable_coverage_for_eval) && SimpleCov.coverage_for_eval_supported?
    SimpleCov.coverage_dir(File.join("coverage", "workers", (ENV["COVERAGE_WORKER"] || "tests").gsub(/\W/, "_"))) if ENV["COVERAGE_WORKER"]
    SimpleCov.start
  end

  def self.configure
    SimpleCov.root(ROOT)
    SimpleCov.configure do
      filters.clear
      add_filter { |f| !f.filename.start_with?("#{ROOT}/lib/", "#{ROOT}/content/") }
      GROUPS.each { |name, re| add_group(name, re) }
      merge_timeout 86_400
    end
  end

  # All workers' results as one report. Returns SimpleCov's result.
  def self.collate!
    files = Dir[File.join(ROOT, "coverage", "workers", "*", ".resultset.json")]
    abort "no coverage results under coverage/workers" if files.empty?
    configure
    SimpleCov.coverage_dir("coverage")
    SimpleCov.collate(files) { formatter SimpleCov::Formatter::HTMLFormatter }
    SimpleCov.result
  end
end
CoverageSetup.start! unless ENV["COVERAGE_COLLATE"]
