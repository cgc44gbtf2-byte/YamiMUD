# frozen_string_literal: true

# CI: every Ruby file (and every executable Ruby script in bin/) must
# compile. Prints each failure; exits 1 if there is any.
root = File.expand_path("../..", __dir__)
files = Dir.glob(File.join(root, "{lib,bin,content,test,bench,contrib,examples}", "**", "*.rb"))
files += Dir.glob(File.join(root, "bin", "*")).select { |f| File.file?(f) && File.read(f, 64).to_s.start_with?("#!/usr/bin/env ruby") }
bad = files.sort.filter_map do |f|
  RubyVM::InstructionSequence.compile_file(f)
  nil
rescue SyntaxError => e
  "#{f.delete_prefix("#{root}/")}: #{e.message.lines.first.strip}"
end
puts "#{files.size} Ruby files checked"
bad.each { |b| warn b }
exit(bad.empty? ? 0 : 1)
