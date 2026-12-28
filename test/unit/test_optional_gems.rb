# frozen_string_literal: true

require_relative "../test_helper"
require "open3"
require "yamimud/presentation/markdown"

# The gems YamiMUD can use and never needs (1.0.30, docs/DEVELOPMENT.md):
# with and without each. What needs one is skipped where it isn't installed.
class TestOptionalGems < Minitest::Test
  include YamiMUD

  MD = Presentation::Markdown

  def teardown
    OptionalGem.reset!
    super
  end

  def without(*gems) = gems.each { |g| OptionalGem.instance_variable_get(:@found)[g] = false }
  def needs(gem) = OptionalGem.available?(gem) || skip("#{gem} is not installed")

  def translated(locale, files)
    dir = tmpdir
    files.each { |f, text| File.write(File.join(dir, f), text) }
    l = Localization.new(locale)
    l.add("test", dir)
    l
  end

  # -- the server ----------------------------------------------------------------------------------

  def test_the_engine_loads_no_gem
    out, st = Open3.capture2e({ "RUBYOPT" => nil, "RUBYLIB" => nil }, RbConfig.ruby, "-I#{File.join(ROOT, 'lib')}", "-e", <<~RUBY)
      require "yamimud"
      YamiMUD::Localization.new("en")
      bad = $LOADED_FEATURES.grep(/simplecov|webmock|benchmark.ips|memory_profiler|kramdown|rouge|i18n|rdoc|bundler/)
      abort bad.first(3).join(" ") unless bad.empty?
    RUBY
    assert st.success?, out
  end

  # What a server downloads must not have a Gemfile: its update validation
  # would ask for every gem in it.
  def test_the_gemfile_stays_out_of_releases
    file = File.join(ROOT, ".gitattributes")
    skip "not a source tree" unless File.file?(file)
    %w[Gemfile Gemfile.lock].each { |f| assert_match(%r{^/#{Regexp.escape(f)} export-ignore$}, File.read(file)) }
  end

  # Nor the copy a server makes of itself the first time, or the next
  # content update would seem to change the engine.
  def test_the_first_release_copy_has_no_gemfile
    src = tmpdir
    %w[lib/yamimud bin content].each { |d| FileUtils.mkdir_p(File.join(src, d)) }
    FileUtils.cp(File.join(ROOT, "lib", "yamimud", "version.rb"), File.join(src, "lib", "yamimud"))
    FileUtils.mkdir_p(File.join(src, "lib", "yamimud", "storage"))
    FileUtils.cp(File.join(ROOT, "lib", "yamimud", "storage", "migrator.rb"), File.join(src, "lib", "yamimud", "storage"))
    %w[Gemfile Gemfile.lock Rakefile].each { |f| File.write(File.join(src, f), "# x\n") }
    { true => %w[Rakefile], false => %w[Gemfile Gemfile.lock Rakefile] }.each do |marked, there|
      marked ? File.write(File.join(src, ".gitattributes"), "/Gemfile export-ignore\n/Gemfile.lock export-ignore\n") : FileUtils.rm_f(File.join(src, ".gitattributes"))
      root = tmpdir
      cfg = build_config(root, "deployment" => { "enabled" => true, "base_dir" => root })
      layout = Deployment::Layout.new(cfg)
      id = Deployment::Activator.new(cfg, layout).register_baseline!(root: src)
      assert_equal there, Dir.children(layout.release_path(id)).select { |f| File.file?(File.join(layout.release_path(id), f)) }.sort - %w[VERSION]
      # nor is their absence from a release a change
      gone = Deployment::Classifier.diff_directories(src, layout.release_path(id))["removed"]
      assert_empty gone.grep(/Gemfile/)
      FileUtils.chmod_R("u+w", root)
    end
  end

  def test_a_missing_gem_is_named_with_how_to_install_it
    without("kramdown")
    err = assert_raises(LoadError) { OptionalGem.require!("kramdown", "rake docs:html") }
    assert_match(/rake docs:html needs the kramdown gem.*bundle config set --local with presentation/, err.message)
  end

  # -- translations --------------------------------------------------------------------------------

  def test_english_needs_nothing
    l = Localization.new
    assert_equal "Hello, Bo. %{other}", l.t("x.y", "Hello, %{name}. %{other}", name: "Bo")
    refute l.active?
    assert_equal "x.y", l.t("x.y"), "without English either, the key"
    assert_raises(ConfigError) { Localization.new("../../etc") }
  end

  def test_without_i18n_the_game_is_english
    without("i18n")
    l = Localization.new("es")
    refute l.active?
    assert_equal "That name is already taken.", l.t("yamimud.creation.taken", "That name is already taken.")
  end

  # The English in the code and the file translators start from agree.
  def test_the_english_file_matches_the_code
    file = YAML.safe_load_file(File.join(ROOT, "lib", "yamimud", "locales", "en.yml"))["en"]["yamimud"]["creation"]
    code = File.read(File.join(ROOT, "lib", "yamimud", "session", "handlers", "character_creation.rb"), encoding: "UTF-8")
    said = code.scan(/say\(session, "(\w+)", "((?:[^"\\]|\\.)*)"/).to_h
    assert_equal file, said
  end

  def test_translations_and_their_fallbacks
    needs("i18n")
    l = translated("pt-BR", "pt.yml" => "pt:\n  a:\n    hi: \"Olá, %{name}\"\n    two: \"dois\"\n", "pt-BR.yml" => "pt-BR:\n  a:\n    two: \"dois!\"\n",
                            "en.yml" => "en:\n  a:\n    only: \"English file\"\n    n:\n      one: \"%{count} coin\"\n      other: \"%{count} coins\"\n")
    assert_equal "Olá, Bo", l.t("a.hi", "Hi, %{name}", name: "Bo"), "the parent language"
    assert_equal "dois!", l.t("a.two", "two")
    assert_equal "English file", l.t("a.only", "code"), "then the English files"
    assert_equal "in the code", l.t("a.nowhere", "in the code"), "then the code"
    assert_equal "Hi", l.t("a.hi", "Hi"), "a value the translation names wasn't given: English"
    assert_equal ["1 coin", "3 coins"], [l.t("a.n", "?", count: 1), l.t("a.n", "?", count: 3)]
    assert_equal "Olá, Bo", l.t("a.hi", "x", locale: "pt", name: "Bo")
    assert_includes l.missing("pt"), "a.only"
    assert_equal "still", l.t("../../a b", "still")
    l.pack_unloaded("test")
    assert_equal "two", l.t("a.two", "two")
  end

  def test_a_packs_language_files
    needs("i18n")
    dir = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), dir)
    pack = File.join(dir, "content", "example", "locales")
    FileUtils.mkdir_p(pack)
    File.write(File.join(pack, "es.yml"), "es:\n  example:\n    hi: \"Hola\"\n  yamimud:\n    creation:\n      taken: \"Ese nombre ya existe.\"\n")
    e = Engine.new(build_config(dir, "game" => { "content_packs" => %w[example] }, "localization" => { "locale" => "es" }))
    e.boot!
    assert_equal "Hola", e.api.t("example.hi", "Hi")
    assert_equal "Ese nombre ya existe.", e.localization.t("yamimud.creation.taken", "That name is already taken.")
    File.write(File.join(pack, "es.yml"), "es:\n  example:\n    hi: [1]\n")
    assert_raises(ContentError) { e.loader.reload("example") }
    assert_equal "Hi", e.api.t("example.hi", "Hi") unless e.api.t("example.hi", "Hi") == "Hola" # (never the broken file)
  ensure
    e&.shutdown!
  end

  def test_files_that_are_wrong_say_so
    needs("i18n")
    { "es.yml" => "en:\n  a: \"x\"\n", "fr.yml" => "fr:\n  a: 5\n", "de.yml" => "de:\n  \"A b\": \"x\"\n", "it.yml" => "it: !ruby/object:Object {}\n",
      "x y.yml" => "x: {}\n" }.each do |f, text|
      err = assert_raises(ContentError, f) { translated("es", f => text) }
      assert_includes err.message, f
    end
  end

  # -- Markdown and code ---------------------------------------------------------------------------

  def test_without_kramdown_or_rouge_text_is_shown_as_it_is
    without("kramdown", "rouge")
    assert_equal "<pre># Hi &lt;b&gt;</pre>\n", MD.html("# Hi <b>")
    assert_equal %(<pre class="highlight"><code class="language-ruby">a &lt; b</code></pre>\n), MD.code("a < b", "dsl")
    assert_equal "", MD.stylesheet
  end

  def test_addresses
    good = %w[http://a.b https://a.b/c?d=e#f mailto:a@b docs/A.md #here ../x]
    good.each { |u| assert_equal u, MD.safe_url(u) }
    ["javascript:alert(1)", "JaVaScRiPt:alert(1)", "java\tscript:alert(1)", " javascript:alert(1)", "java&#115;cript:alert(1)", "data:text/html,x",
     "vbscript:x", "file:///etc/passwd", "//evil.example/x", "/\\evil.example"].each { |u| assert_nil MD.safe_url(u), u }
  end

  def test_markdown
    needs("kramdown")
    out = MD.html("# Title\n\nSome *words* and [a link](OTHER.md#x).\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```ruby\nputs 1 < 2\n```\n", links: ->(u) { u.sub(".md", ".html") })
    assert_match(%r{<h1 id="title">Title</h1>}, out)
    assert_includes out, "<em>words</em>"
    assert_includes out, %(<a href="OTHER.html#x">a link</a>)
    assert_match(%r{<td>1</td>}, out)
    assert_match(/<pre class="highlight"><code class="language-ruby">/, out)
    assert_includes out, "&lt;"
    refute_includes out, "```"
    many = MD.html("Type give <item> <player>. " * 200 + "`use <x>` <https://a.b>")
    assert_equal 200, many.scan("&lt;item&gt;").size, "placeholders are text, however many"
    assert_includes many, "<code>use &lt;x&gt;</code>"
    table = MD.html("| a |\n|---|\n" + "| `do <x> [<y>\\|<z>]` |\n" * 60)
    assert_equal 60, table.scan("<td><code>do &lt;x&gt;").size, "in tables too: #{table[0, 200]}"
    assert_includes many, %(<a href="https://a.b")
  end

  def test_nothing_in_markdown_gets_through
    needs("kramdown")
    ["<script>alert(1)</script>", "<img src=x onerror=alert(1)>", "text <b onclick=\"x()\">bold</b>", "<!-- <script>alert(1)</script> -->",
     "[x](javascript:alert(1))", "[x](JAVASCRIPT:alert(1))", "![x](javascript:alert(1))", "[x][y]\n\n[y]: javascript:alert(1)", "<javascript:alert(1)>",
     "words\n{: onclick=\"alert(1)\" style=\"position:fixed\"}", "[x](http://a.b){: onmouseover=\"alert(1)\"}", "# h\n{: onclick=\"alert(1)\"}",
     "{::nomarkdown}<script>alert(1)</script>{:/}", "{::nomarkdown type=\"html\"}<script>alert(1)</script>{:/}",
     "{::options template=\"string://<script>alert(1)</script>\" /}\n\nhi", "*[AB]: \"><script>alert(1)</script>\n{: onclick=\"alert(1)\"}\n\nAB",
     "[x](http://a.b \"t\\\" onclick=\\\"alert(1)\")", "~~~ ruby\" onclick=\"alert(1)\n</code><script>alert(1)</script>\n~~~",
     "$$<script>alert(1)</script>$$", "<svg/onload=alert(1)>", "note[^1]\n\n[^1]: <script>alert(1)</script>", "<?php evil ?>",
     "| <script>alert(1)</script> |\n|---|\n| [a](javascript:alert(1)) |"].each do |bad|
      out = MD.html(bad)
      tags = out.scan(/<[^>]*>/)
      refute(tags.any? { |t| t.match?(/<\/?(script|svg|b)\b|<\?|(href|src)="[^"]*javascript/i) }, "#{bad.inspect} gave #{out}")
      # the attributes by name, their (quoted, escaped) values set aside
      names = tags.flat_map { |t| t.gsub(/"[^"]*"/, "").scan(/\s([^\s=>\/]+)/).flatten }.uniq
      assert_empty names - %w[href title rel src alt id class role], "#{bad.inspect} gave #{out}"
    end
  end

  def test_coloured_code
    needs("rouge")
    assert_match(/<span class="k">def<\/span>/, MD.code("def a; end", "dsl"))
    assert_match(/<span class="nl">|<span class="s2">/, MD.code('{"hp": 1}', "gmcp"))
    assert_match(/<span/, MD.code("a: 1", "yml"))
    refute_includes MD.code("</code><script>", "ruby"), "<script>"
    assert_match(/\.highlight/, MD.stylesheet)
  end
end
