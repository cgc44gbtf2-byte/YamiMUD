# frozen_string_literal: true

require_relative "../test_helper"

# The web client's files as the server hands them out, and the rules they
# keep: nothing from anywhere else, no text turned into markup, no script
# but the client's own.
class TestWebUIAssets < Minitest::Test
  WS = YamiMUD::WebSocket
  A = YamiMUD::WebUI::Assets

  def get(path, target_path: "/", headers: {}, **over)
    o = WS::Options.new(path: target_path, allowed_origins: [], max_frame: 1024, max_message: 4096, client_html: nil, trusted_proxies: [],
                        assets: A.new(path: target_path), **over)
    c = WS::Codec.new(o)
    ev = c.feed("GET #{path} HTTP/1.1\r\nHost: play.example.org:4080\r\n#{headers.map { |k, v| "#{k}: #{v}\r\n" }.join}\r\n")
    assert ev.assoc(:close)
    head, body = ev.assoc(:write)[1].split("\r\n\r\n", 2)
    [head, body.to_s.dup.force_encoding("UTF-8")]
  end

  def sources = Dir[File.join(A::DIR, "**", "*.{js,html,css}")].to_h { |f| [File.basename(f), File.read(f, encoding: "UTF-8")] }

  def test_the_page_and_its_two_files
    head, page = get("/")
    assert_match(/\AHTTP\/1.1 200/, head)
    policy = head[/Content-Security-Policy: (.*)/, 1]
    ["default-src 'none'", "script-src 'self'", "style-src 'self'", "base-uri 'none'", "form-action 'none'", "frame-ancestors 'none'",
     "ws://play.example.org:4080"].each { |x| assert_includes policy, x }
    refute_match(/unsafe|\*|https?:/, policy)
    files = page.scan(/(?:src|href)="(client\/[^"]+)"/).flatten
    assert_equal 2, files.size, "a page takes three requests"
    files.each do |f|
      h, body = get("/#{f}")
      assert_match(/\AHTTP\/1.1 200/, h)
      assert_match(/immutable/, h, "asked for by its version, it is kept")
      assert_match(/Content-Length: #{body.bytesize}\r/, "#{h}\r")
      assert_includes h, "nosniff"
    end
    refute_match(/\{\{/, page)
    A::SCRIPTS.each { |n| assert_includes A.script, "// -- #{n}.js" }
    assert_equal A::SCRIPTS.sort, Dir[File.join(A::DIR, "js", "*.js")].map { |f| File.basename(f, ".js") }.sort
  end

  # The typefaces come from the engine, with the licence they are under.
  def test_the_typefaces
    css = sources["client.css"]
    asked = css.scan(%r{url\("(fonts/[^"]+)"\)}).flatten
    assert_equal A::FONTS.map { |f| "fonts/#{f}.woff?v1" }.sort, asked.sort
    asked.each do |f|
      head, body = get("/client/#{f}")
      assert_match(%r{Content-Type: font/woff\r}, "#{head}\r")
      assert_match(/immutable/, head)
      assert body.b.start_with?("wOFF")
      assert_path_exists File.join(A::DIR, "fonts", "#{File.basename(f)[/\A[A-Za-z]+/]}-OFL.txt")
    end
    assert_includes get("/")[0], "font-src 'self'"
  end

  def test_an_unchanged_file_is_not_sent_again
    tag = get("/client/client.css")[0][/ETag: (\S+)/, 1]
    head, body = get("/client/client.css", headers: { "If-None-Match" => "\"x\", W/#{tag}" })
    assert_match(/\AHTTP\/1.1 304/, head)
    assert_empty body
  end

  def test_only_what_is_listed_can_be_fetched
    %w[/client/ /client/js/core.js /client/../index.html /client/%2e%2e/webclient.html /../../etc/passwd /client/client.js/ //client/client.js /README.md /Client/client.js].each do |p|
      assert_match(/\AHTTP\/1.1 426/, get(p)[0], p)
    end
  end

  def test_another_path_and_a_page_of_the_games_own
    _, page = get("/play", target_path: "/play")
    f = page[/src="([^"]+)"/, 1]
    assert f.start_with?("play/client/"), "found from the page's own address: #{f}"
    assert_match(/200 OK/, get("/#{f}", target_path: "/play")[0])
    root = tmpdir
    File.write(File.join(root, "own.html"), "<p>ours</p>")
    cfg = build_config(root, "websocket" => { "serve_client" => true, "client_file" => "own.html" })
    o = WS::Options.from_config(cfg)
    assert_nil o.assets
    assert_equal "<p>ours</p>", o.client_html
    off = WS::Options.from_config(build_config(root, "websocket" => { "serve_client" => false }))
    assert_nil off.assets
    assert_nil off.client_html
  end

  def test_the_classic_client_is_kept
    head, page = get("/classic")
    assert_match(/200 OK/, head)
    assert_includes page, "YamiMUD web client"
  end

  def test_a_host_header_cant_change_the_policy
    ["x; script-src *", "a b", "evil'\"", "", "x" * 400, "a\\b"].each do |h|
      p = A.policy(:strict, h)
      assert_includes p, "connect-src 'self' ws: wss:;", h
      refute_includes p, "script-src *"
    end
    assert_includes A.policy(:strict, "[::1]:4080"), "ws://[::1]:4080"
  end

  # Text never becomes markup or code, and nothing is loaded from elsewhere.
  def test_the_sources_keep_the_rules
    sources.each do |name, text|
      refute_match(/https?:\/\/(?!www\.w3\.org)/, text, "#{name}: an outside address")
      refute_match(%r{@import|url\((?!"fonts/[A-Za-z-]+\.woff\?v1"\))}, text, name) if name.end_with?(".css")
      next unless name.end_with?(".js")

      code = text.gsub(%r{^\s*//.*$}, "")
      refute_match(/innerHTML|outerHTML|insertAdjacentHTML|document\.write|\beval\s*\(|new Function|DOMParser|createContextualFragment|srcdoc\s*=|setTimeout\(\s*["'`]|importScripts|\bimport\s*\(/, code, name)
      refute_match(/\bfetch\s*\(|XMLHttpRequest|sendBeacon|new Image|new Worker/, code, "#{name}: talks only over its one connection")
    end
    page = sources["index.html"]
    refute_match(/\son\w+=|style=|<script>|javascript:/, page)
  end

  def test_nothing_secret_is_stored_or_logged_by_the_sources
    all = sources.select { |n, _| n.end_with?(".js") }.values.join
    refute_match(/Box\.set\([^)]*(resume|pass|secret)/i, all)
    assert_equal 1, all.scan("Char.Login.Credentials").size
  end

  def test_every_control_in_the_page_has_a_name
    page = sources["index.html"]
    page.scan(/<(button|input|textarea|select)\b([^>]*)>([^<]*(?:<(?:span|svg|path|b)\b[^>]*>[^<]*(?:<\/\w+>)?)*)/m).each do |tag, attrs, inner|
      next if attrs.include?("aria-label") || !inner.gsub(/<[^>]*>|\s/, "").empty? || attrs.match?(/id="(newer|si-name|si-pass)"/)

      flunk "<#{tag}#{attrs}> has no label"
    end
  end
end

# Opening the client takes a few connections that never play: they leave
# the limit on new connections to those that do.
class TestPagesAndTheConnectionLimit < Minitest::Test
  def test_page_fetches_do_not_use_up_the_limit_but_have_one_of_their_own
    now = 0.0
    rl = YamiMUD::Security::RateLimiter.new(clock: -> { now }, connections_per_minute: 5)
    served = 0
    served += 1 while rl.allow_connection?("1.1.1.1") && (rl.page_served("1.1.1.1") || true) && served < 1000
    assert_equal (5 * YamiMUD::Security::RateLimiter::PAGES) + 5, served
    refute rl.allow_connection?("1.1.1.1")
    assert rl.allow_connection?("2.2.2.2")
    now = 61.0
    rl.prune!
    assert rl.allow_connection?("1.1.1.1")
  end
end
