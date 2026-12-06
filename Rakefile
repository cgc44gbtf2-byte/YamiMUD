# frozen_string_literal: true

require "rake/testtask"

Rake::TestTask.new(:test) do |t|
  t.libs << "lib" << "test"
  t.test_files = FileList["test/unit/test_*.rb", "test/integration/test_*.rb"]
  t.warning = false
end

Rake::TestTask.new("test:unit") do |t|
  t.libs << "lib" << "test"
  t.test_files = FileList["test/unit/test_*.rb"]
end

Rake::TestTask.new("test:integration") do |t|
  t.libs << "lib" << "test"
  t.test_files = FileList["test/integration/test_*.rb"]
end

desc "Start the server"
task :run do
  ruby "bin/yamimud"
end

task default: :test

desc "Regenerate docs/COMMANDS.md from the command registry"
task "docs:commands" do
  ruby "bin/gen-command-docs"
end
