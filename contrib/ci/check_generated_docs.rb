# frozen_string_literal: true

# CI: the generated pages exist, their links lead somewhere, and nothing
# private is among them (docs/DEVELOPMENT.md#documentation).
#
#   ruby contrib/ci/check_generated_docs.rb      # after rake docs:all
require "cgi"
root = File.expand_path("../../docs/generated", __dir__)
problems = []
%w[api site].each do |part|
  dir = File.join(root, part)
  next problems << "#{part}: not made" unless File.file?(File.join(dir, "index.html"))

  pages = Dir[File.join(dir, "**", "*.html")]
  there = Dir[File.join(dir, "**", "*")].to_h { |f| [f, true] }
  broken = Hash.new(0)
  pages.each do |f|
    text = File.read(f, encoding: "UTF-8")
    text.scan(/(?:href|src)="([^"#?]+)[^"]*"/).flatten.uniq.each do |link|
      next if link.match?(/\A(?:[a-z][a-z0-9+.-]*:|\/\/)/i)

      broken["#{f.delete_prefix("#{dir}/")} -> #{link}"] += 1 unless there[File.expand_path(CGI.unescape(CGI.unescapeHTML(link)), File.dirname(f))]
    end
  end
  problems << "#{part}: #{pages.size} pages only" if pages.size < 20
  puts "#{part}: #{pages.size} pages, #{broken.size} links that lead nowhere"
  puts broken.keys.first(15)
  problems << "site: broken links" if part == "site" && broken.any?
  names = there.keys.map { |f| f.delete_prefix("#{dir}/") }
  private_names = names.grep(%r{(\A|/)(ASHEN_DOMINION|content|data|config|log|backups|reports)([_./]|\z)}).reject { |n| n.start_with?("YamiMUD/") }
  problems << "#{part}: private pages: #{private_names.first(5).join(', ')}" if private_names.any?
end
problems.each { |p| warn p }
exit(problems.empty? ? 0 : 1)
