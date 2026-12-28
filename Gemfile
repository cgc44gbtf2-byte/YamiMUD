# frozen_string_literal: true

# Gems for working ON YamiMUD (docs/DEVELOPMENT.md). Running it needs none:
# the server is Ruby's standard library alone, and starts, reloads, reboots
# hot and updates without Bundler.
#
# Neither this file nor Gemfile.lock is in a release a server downloads
# (.gitattributes, export-ignore): a server's update validation asks for
# every locked gem to be installed, and it needs none of these.
source "https://rubygems.org"

ruby ">= 3.1"

# Runtime: nothing.

# Optional, off unless asked for:
#   bundle config set --local with "presentation localization"
group :presentation, optional: true do
  gem "kramdown", "~> 2.5"  # Markdown as HTML (rake docs:html)
  gem "rouge", "~> 4.5"     # coloured code in it
end

group :localization, optional: true do
  gem "i18n", "~> 1.14"     # localization.locale other than en
end

group :development, :test do
  gem "rake", "~> 13.1"
end

group :development do
  gem "benchmark-ips", "~> 2.14"  # rake bench:ips
  gem "bundler-audit", "~> 0.9.2" # rake audit
  gem "memory_profiler", "~> 1.1" # rake bench:memory
  gem "rdoc", "~> 6.6"            # rake docs:api
end

group :test do
  gem "minitest", "~> 5.15"  # (Ruby brings one)
  gem "simplecov", "~> 0.22", require: false # rake test:coverage
  gem "webmock", "~> 3.23", require: false   # test/unit/test_external_http.rb
end
