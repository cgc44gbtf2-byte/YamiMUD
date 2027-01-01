# frozen_string_literal: true

require_relative "webui_support"

# (1.1.5) Browsers differ in how they ask for the page and open its
# connection, and in what a script or a style sheet may use. The first is
# tried here with the requests they send, the second looked for in the files.
# What a page does in a real browser: test_webclient_browser.rb.
class TestBrowsers < Minitest::Test
  include WebUIHelpers

  # The headers of a WebSocket request, in the browser's order. Firefox lists
  # two things under Connection; all but the plain ones offer compression.
  GECKO = [["Accept", "*/*"], ["Accept-Language", "en-US,en;q=0.5"], ["Accept-Encoding", "gzip, deflate, br, zstd"], ["Sec-WebSocket-Version", "13"], ["Sec-WebSocket-Protocol", "gmcp.mudstandards.org"],
           ["Sec-WebSocket-Extensions", "permessage-deflate"], ["Sec-GPC", "1"], ["Connection", "keep-alive, Upgrade"], ["Sec-Fetch-Dest", "empty"], ["Sec-Fetch-Mode", "websocket"], ["Sec-Fetch-Site", "same-origin"],
           ["Pragma", "no-cache"], ["Cache-Control", "no-cache"], ["Upgrade", "websocket"]].freeze
  BLINK = [["Connection", "Upgrade"], ["Pragma", "no-cache"], ["Cache-Control", "no-cache"], ["Upgrade", "websocket"], ["Sec-WebSocket-Version", "13"], ["Accept-Encoding", "gzip, deflate, br, zstd"],
           ["Accept-Language", "en-US,en;q=0.9"], ["Sec-GPC", "1"], ["Sec-WebSocket-Extensions", "permessage-deflate; client_max_window_bits"], ["Sec-WebSocket-Protocol", "gmcp.mudstandards.org"]].freeze
  WEBKIT = [["Pragma", "no-cache"], ["Accept", "*/*"], ["Upgrade", "websocket"], ["Sec-WebSocket-Version", "13"], ["Sec-Fetch-Mode", "websocket"], ["Sec-Fetch-Site", "same-origin"],
            ["Sec-WebSocket-Protocol", "gmcp.mudstandards.org"], ["Sec-WebSocket-Extensions", "permessage-deflate"], ["Cache-Control", "no-cache"], ["Accept-Language", "en-US,en;q=0.9"],
            ["Accept-Encoding", "gzip, deflate"], ["Connection", "Upgrade"], ["Sec-Fetch-Dest", "websocket"]].freeze
  BROWSERS = {
    "Firefox" => ["Mozilla/5.0 (Windows NT 10.0; Win64; x64; rv:155.0) Gecko/20100101 Firefox/155.0", GECKO],
    "Firefox for Android" => ["Mozilla/5.0 (Android 15; Mobile; rv:155.0) Gecko/155.0 Firefox/155.0", GECKO],
    "DuckDuckGo on Android" => ["Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/159.0.0.0 Mobile Safari/537.36 DuckDuckGo/5 Ddg/17.4", BLINK],
    "DuckDuckGo on Windows" => ["Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Safari/537.36 Ddg/159.0.0.0", BLINK],
    "DuckDuckGo on iPhone" => ["Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 DuckDuckGo/7 Safari/605.1.15 Ddg/18.6", WEBKIT],
    "DuckDuckGo on a Mac" => ["Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Safari/605.1.15 Ddg/18.6", WEBKIT]
  }.freeze

  def ask(port, path, headers)
    s = TCPSocket.new("127.0.0.1", port)
    s.write("GET #{path} HTTP/1.1\r\nHost: localhost:#{port}\r\n#{headers.map { |k, v| "#{k}: #{v}\r\n" }.join}\r\n")
    out = +"".b
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    until out.include?("\r\n\r\n") && (yield(out) || s.closed?)
      raise "no answer: #{out[0, 200]}" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      next unless s.wait_readable(0.1)

      begin
        out << s.readpartial(65_536)
      rescue EOFError
        break
      end
    end
    out
  ensure
    s&.close
  end

  def test_every_browser_gets_the_page_and_its_connection
    boot({}, packs: %w[example])
    port = @engine.server.port("websocket")
    key = ["0123456789abcdef"].pack("m0")
    BROWSERS.each do |name, (agent, headers)|
      page = ask(port, "/", [["User-Agent", agent], ["Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"], ["Accept-Encoding", "gzip, deflate, br, zstd"], ["Sec-GPC", "1"], ["Upgrade-Insecure-Requests", "1"], ["Connection", "keep-alive"]]) { |o| o.include?("</html>") }
      assert_match(%r{\AHTTP/1.1 200}, page, name)
      assert_match(%r{^content-type: text/html; charset=utf-8}i, page, name)
      # (older WebKit does not take 'self' for a WebSocket of the same address)
      assert_match(/connect-src 'self' [^;]*ws:/, page, name)
      { %r{src="([^"]+\.js[^"]*)"} => "text/javascript", %r{href="([^"]+\.css[^"]*)"} => "text/css" }.each do |re, type|
        path = page[re, 1].sub(%r{\A(?!/)}, "/")
        file = ask(port, path, [["User-Agent", agent], ["Accept", "*/*"], ["Connection", "keep-alive"]]) { |o| o.bytesize >= o[/content-length: (\d+)/i, 1].to_i }
        assert_match(%r{\AHTTP/1.1 200}, file, "#{name}: #{path}")
        assert_match(/^content-type: #{type}/i, file, "#{name}: with nosniff the type has to be right")
      end
      all = [["User-Agent", agent], ["Origin", "http://localhost:#{port}"], ["Sec-WebSocket-Key", key], *headers]
      up = ask(port, "/", all) { true }
      assert_match(%r{\AHTTP/1.1 101}, up, name)
      assert_match(/^sec-websocket-protocol: gmcp\.mudstandards\.org\r$/i, up, name)
      refute_match(/^sec-websocket-extensions/i, up, "#{name}: nothing is agreed on that the server does not do")
    end
  end

  # -- what the files may use ------------------------------------------------------------------------------

  JS = Dir[File.join(YamiMUD::ROOT, "public/{client/js,studio}/*.js")].freeze
  CSS = %w[public/client/client.css public/studio/studio.css].map { |f| File.join(YamiMUD::ROOT, f) }.freeze
  # Only some browsers have these, or they do something else elsewhere.
  ONE_BROWSER = {
    /scrollIntoViewIfNeeded|caretRangeFromPoint|userAgentData|\bwebkitRequest|\bwindow\.chrome\b|showOpenFilePicker|showSaveFilePicker|documentPictureInPicture|deviceMemory|virtualKeyboard/ => "Chromium only",
    /\b(?:e|ev|event)\.path\b|\bwindow\.event\b|srcElement|\binnerHTML\s*=/ => "not everywhere (and no markup from text)",
    /\.draggable\s*=|draggable:/ => "Firefox does not drag buttons: Drag in core.js",
    /\(\?<[=!]/ => "WebKit before 16.4 does not start a script with a lookbehind",
    /new Date\("\d{4}-\d\d-\d\d \d/ => "WebKit reads no such date"
  }.freeze

  def test_the_scripts_use_what_all_of_them_have
    refute_empty JS
    JS.each do |f|
      File.read(f, encoding: "UTF-8").each_line.with_index(1) do |line, n|
        next if line.lstrip.start_with?("//")

        ONE_BROWSER.each { |re, why| refute_match re, line, "#{File.basename(f)}:#{n}: #{why}" }
        assert_match(/"Notification" in window/, line, "#{File.basename(f)}:#{n}: WebViews (DuckDuckGo's app) have none") if line.match?(/[^"]Notification\.permission|Notification\.request/)
      end
    end
  end

  def test_the_style_sheets_do_too
    CSS.each do |f|
      text = File.read(f, encoding: "UTF-8").gsub(%r{/\*.*?\*/}m, "")
      name = File.basename(f)
      text.scan(/([^{}]+)\{([^{}]*)\}/).each do |selector, rules|
        # a browser without :has() drops every selector of the same rule
        refute(selector.include?(":has(") && selector.gsub(/\([^)]*\)/, "").include?(","), "#{name}: a rule of its own for #{selector.strip}")
        next unless rules.match?(/(?<!-)\buser-select:/)

        assert_match(/-webkit-user-select:/, rules, "#{name}: WebKit needs its own word: #{selector.strip}")
      end
      assert_match(/@media \(hover: none\) and \(pointer: coarse\) \{ input, select, textarea \{ font-size: max\(16px/, text, "#{name}: an iPhone enlarges the page for smaller fields")
      refute_match(/overflow:\s*overlay|\bzoom:/, text, name)
    end
  end
end
