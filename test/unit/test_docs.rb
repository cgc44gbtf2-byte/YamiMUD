# frozen_string_literal: true

require_relative "../test_helper"
require "open3"
require "yaml"

# The documentation stays true to the code (0.29.0): links resolve, every
# setting is in the annotated configuration file, every launcher option is
# in the operations guide, and the command reference is what the code has.
class TestDocs < Minitest::Test
  ROOT = YamiMUD::ROOT

  def markdown_files
    (Dir[File.join(ROOT, "docs", "**", "*.md")] + %w[README.md CHANGELOG.md].map { |f| File.join(ROOT, f) } +
     Dir[File.join(ROOT, "test", "fixtures", "**", "*.md")]).select { |f| File.file?(f) }
  end

  # GitHub's heading anchors: lower case, punctuation dropped, spaces to dashes.
  def slug(heading) = heading.gsub(/[`*]/, "").strip.downcase.gsub(/[^\p{Word}\- ]/u, "").tr(" ", "-")

  def test_every_link_and_anchor_resolves
    anchors = markdown_files.to_h { |f| [f, File.read(f, encoding: "utf-8").scan(/^#+\s+(.*)$/).flatten.map { |h| slug(h) }] }
    broken = []
    markdown_files.each do |f|
      text = File.read(f, encoding: "utf-8").gsub(/```.*?```/m, "") # (examples in code blocks are not links)
      text.scan(/\]\(([^)\s]+)\)/).flatten.each do |link|
        next if link.match?(%r{\A[a-z]+:}) # (http:, https:, mailto:)

        path, anchor = link.split("#", 2)
        target = path.empty? ? f : File.expand_path(path, File.dirname(f))
        if !path.empty? && !File.exist?(target)
          broken << "#{f.delete_prefix("#{ROOT}/")}: #{link} (no such file)"
        elsif anchor && target.end_with?(".md") && !anchors.fetch(target, []).include?(anchor)
          broken << "#{f.delete_prefix("#{ROOT}/")}: #{link} (no such heading)"
        end
      end
    end
    assert_empty broken, broken.join("\n")
  end

  # config/yamimud.yml is the annotated reference (OPERATIONS.md says every
  # key is documented there).
  def test_every_setting_is_in_the_annotated_configuration
    yml = YAML.safe_load(File.read(File.join(ROOT, "config", "yamimud.yml")))
    leaves = lambda do |h, path = []|
      h.flat_map { |k, v| v.is_a?(Hash) && !v.empty? ? leaves.(v, path + [k]) : [path + [k]] }
    end
    present = lambda do |path|
      node = yml
      path.all? { |k| node.is_a?(Hash) && node.key?(k) && (node = node[k]; true) }
    end
    missing = leaves.(YamiMUD::Config::DEFAULTS).reject { |p| present.(p) }.map { |p| p.join(".") }
    assert_empty missing, "settings with no entry in config/yamimud.yml: #{missing.join(', ')}"
  end

  def test_every_launcher_option_is_in_the_operations_guide
    ops = File.read(File.join(ROOT, "docs", "OPERATIONS.md"), encoding: "utf-8")
    opts = File.read(File.join(ROOT, "bin", "yamimud")).scan(/o\.on\([^"]*"(--[a-z-]+)/).flatten.uniq
    internal = %w[--copyover --version --config --root --port --repair --strict] # (shown alongside the options they go with)
    missing = (opts - internal).reject { |o| ops.include?(o) }
    assert_empty missing, "launcher options not in docs/OPERATIONS.md: #{missing.join(', ')}"
  end

  def test_the_readme_names_this_version
    readme = File.read(File.join(ROOT, "README.md"), encoding: "utf-8")
    assert_match(/\*\*Version:\*\* #{Regexp.escape(YamiMUD::VERSION)}\b/, readme, "README.md's version line")
    assert_match(/^## #{Regexp.escape(YamiMUD::VERSION)} /, File.read(File.join(ROOT, "CHANGELOG.md"), encoding: "utf-8"), "a CHANGELOG entry for #{YamiMUD::VERSION}")
  end

  # 1.0.0: the API and configuration references and the index are generated.
  def test_the_generated_references_are_current
    Dir.mktmpdir do |dir|
      log, st = Open3.capture2e({ "REFERENCE_OUT" => dir }, RbConfig.ruby, File.join(ROOT, "bin", "gen-reference"))
      assert st.success?, log
      %w[reference/API_REFERENCE.md reference/CONFIGURATION.md INDEX.md].each do |rel|
        assert File.read(File.join(dir, rel)) == File.read(File.join(ROOT, "docs", rel)), "docs/#{rel} is out of date: run rake docs:reference"
      end
    end
  end

  # 1.0.0: the documentation is organised into these guides and references.
  def test_the_guides_and_references_exist_and_are_linked
    index = File.read(File.join(ROOT, "docs", "README.md"), encoding: "utf-8")
    %w[guides/PLAYER_GUIDE.md guides/BUILDER_GUIDE.md guides/CONTENT_PACK_DEVELOPMENT.md guides/ENGINE_DEVELOPMENT.md
       guides/SERVER_ADMINISTRATION.md reference/API_REFERENCE.md reference/CONFIGURATION.md INDEX.md PRESENTATION.md HELP.md].each do |rel|
      assert File.exist?(File.join(ROOT, "docs", rel)), rel
      assert_includes index, "(#{rel})", "docs/README.md links #{rel}"
    end
  end

  def test_the_command_reference_is_current
    Dir.mktmpdir do |dir|
      out = File.join(dir, "COMMANDS.md")
      log, st = Open3.capture2e({ "COMMANDS_OUT" => out }, RbConfig.ruby, File.join(ROOT, "bin", "gen-command-docs"))
      assert st.success?, log
      assert File.read(out) == File.read(File.join(ROOT, "docs", "COMMANDS.md")),
             "docs/COMMANDS.md is out of date: run rake docs:commands"
    end
  end
end
