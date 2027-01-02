# frozen_string_literal: true

# The web client and the Studio in a browser as people have it, against a real
# server: Firefox, Safari, Chrome, and the ones on telephones. Other than the
# tests with Playwright, this needs only the browser and its driver, which
# speak W3C WebDriver; nothing of it is needed to run or test the engine.
#
#   ruby test/webclient/real.rb firefox          geckodriver in the PATH
#   ruby test/webclient/real.rb safari           on a Mac, once: sudo safaridriver --enable
#   ruby test/webclient/real.rb chrome [phone]   chromedriver in the PATH; phone: dressed up as one
#   ruby test/webclient/real.rb iphone           Safari in Xcode's simulator, which is running
#   ruby test/webclient/real.rb ipad             the same
#   ruby test/webclient/real.rb android-chrome   a running emulator or a phone on adb
#   ruby test/webclient/real.rb android-firefox  the same
#   ruby test/webclient/real.rb android-duckduckgo  the same, on an emulator (an app's pages can be looked into only there)
#
# Prints a line for everything looked at and leaves pictures in results/.
# Exit 0 when all of it is as it should be.

require "json"
require "net/http"
require "socket"
require "base64"
require "tmpdir"
require "fileutils"
require "yaml"

ROOT = File.expand_path("../..", __dir__)

# As much of W3C WebDriver as is used here.
class Driver
  class Failed < StandardError; end
  ELEMENT = "element-6066-11e4-a52e-4f735466cecf"

  def initialize(command, port, capabilities)
    @port = port
    @pid = Process.spawn(*command, out: File.join(OUT, "driver.log"), err: %i[child out])
    100.times { break if ready?; sleep 0.2 }
    begin
      answer = post("/session", { "capabilities" => { "alwaysMatch" => capabilities } }, 300)
    rescue Failed => e # (a telephone that has just been started takes its time)
      tries = tries.to_i + 1
      raise unless tries < 4 && e.message.match?(/timed out|not created/)

      sleep 10
      retry
    end
    @session = answer["sessionId"]
    @about = answer["capabilities"]
  end
  attr_reader :about

  def ready?
    call(:Get, "/status", nil, 5)["ready"] != false
  rescue StandardError
    false
  end

  def call(verb, path, body, wait = 90)
    http = Net::HTTP.new("127.0.0.1", @port, nil)
    http.read_timeout = wait
    req = Net::HTTP.const_get(verb).new(path, "Content-Type" => "application/json; charset=utf-8")
    req.body = JSON.generate(body) if body
    value = JSON.parse(http.request(req).body)["value"]
    raise Failed, "#{value['error']}: #{value['message'].to_s[0, 400]}" if value.is_a?(Hash) && value["error"]

    value
  end

  def post(path, body = {}, wait = 90) = call(:Post, path, body, wait)
  def s(path) = "/session/#{@session}#{path}"

  def open(url) = post(s("/url"), { "url" => url })
  def js(code, *args) = post(s("/execute/sync"), { "script" => code, "args" => args })
  def shot(name) = File.binwrite(File.join(OUT, "#{name}.png"), Base64.decode64(call(:Get, s("/screenshot"), nil)))
  def find(css) = post(s("/element"), { "using" => "css selector", "value" => css })[ELEMENT]
  def click(css)
    return js("const e = document.querySelector(arguments[0]); e.focus({ preventScroll: true }); e.click();", css) if @by_script

    post(s("/element/#{find(css)}/click"))
  end
  def click_on(found) = @by_script ? js("arguments[0].click();", found) : post(s("/element/#{found[ELEMENT]}/click"))
  # The driver of Apple's simulator loses letters and holds a tap for so long
  # that it is another gesture. There the page is told by a script what a
  # finger and a keyboard would tell it.
  attr_accessor :by_script

  def type(css, text)
    return post(s("/element/#{find(css)}/value"), { "text" => text }) unless @by_script

    js(<<~JS, css, text.delete("\uE007"), text.end_with?("\uE007"))
      const e = document.querySelector(arguments[0]); e.focus({ preventScroll: true });
      e.value += arguments[1]; e.selectionStart = e.selectionEnd = e.value.length; e.dispatchEvent(new InputEvent("input", { bubbles: true, data: arguments[1] }));
      if (arguments[2]) { if (e.tagName === "TEXTAREA") e.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", bubbles: true, cancelable: true })); else e.form.requestSubmit(); }
    JS
  end
  def empty(css) = @by_script ? js("document.querySelector(arguments[0]).value = '';", css) : post(s("/element/#{find(css)}/clear"))
  def size(w, h) = post(s("/window/rect"), { "x" => 0, "y" => 0, "width" => w, "height" => h })
  def reload = post(s("/refresh"))

  def keys(*list)
    acts = list.flat_map { |k| [{ "type" => "keyDown", "value" => k }, { "type" => "keyUp", "value" => k }] }
    post(s("/actions"), { "actions" => [{ "type" => "key", "id" => "keys", "actions" => acts }] })
  end

  # A way for the mouse or a finger: points in the window.
  def drag(points, touch: false, hold: 120)
    steps = points.each_with_index.flat_map do |(x, y), i|
      move = { "type" => "pointerMove", "duration" => i.zero? ? 0 : 60, "x" => x.round, "y" => y.round, "origin" => "viewport" }
      i.zero? ? [move, { "type" => "pointerDown", "button" => 0 }, { "type" => "pause", "duration" => hold }] : [move]
    end
    steps += [{ "type" => "pause", "duration" => 80 }, { "type" => "pointerUp", "button" => 0 }]
    post(s("/actions"), { "actions" => [{ "type" => "pointer", "id" => touch ? "finger" : "mouse", "parameters" => { "pointerType" => touch ? "touch" : "mouse" }, "actions" => steps }] })
    begin
      call(:Delete, s("/actions"), nil)
    rescue Failed
      nil # (Safari has no such command in some versions)
    end
  end

  def quit
    call(:Delete, s(""), nil, 30) if @session
  rescue StandardError
    nil
  ensure
    begin
      Process.kill("TERM", @pid)
      Process.wait(@pid)
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end
  end
end

# The engine as it is delivered, in a folder of its own, for this machine only.
class Game
  attr_reader :web, :studio

  def initialize
    @dir = Dir.mktmpdir("real")
    %w[bin lib config content public docs VERSION].each { |f| FileUtils.cp_r(File.join(ROOT, f), @dir) }
    c = YAML.load_file(File.join(@dir, "config/yamimud.yml"))
    telnet, tls, @web, @studio = ports(4)
    c["network"].merge!("host" => "127.0.0.1", "port" => telnet)
    c["tls"]["port"] = tls
    c["websocket"]["port"] = @web
    c["studio"]["port"] = @studio
    c["deployment"]["enabled"] = false
    c["security"]["dev_first_account_owner"] = true
    File.write(File.join(@dir, "config/yamimud.yml"), YAML.dump(c))
    @pid = Process.spawn(RbConfig.ruby, "bin/yamimud", chdir: @dir, out: File.join(OUT, "server.log"), err: %i[child out])
    300.times do
      TCPSocket.new("127.0.0.1", @web).close
      break
    rescue SystemCallError
      sleep 0.2
    end
  end

  def ports(n)
    taken = Array.new(n) { TCPServer.new("127.0.0.1", 0) }
    taken.map { |t| t.addr[1] }
  ensure
    taken.each(&:close)
  end

  def errors = File.read(File.join(OUT, "server.log")).scan(/^.*ERROR.*$/).first(5)

  def stop
    Process.kill("TERM", @pid)
    Process.wait(@pid)
  rescue Errno::ESRCH, Errno::ECHILD
    nil
  ensure
    FileUtils.rm_rf(@dir)
  end
end

class Look
  ENTER = "\uE007"
  ESCAPE = "\uE00C"
  TAB = "\uE004"
  UP = "\uE013"

  def initialize(driver, game, kind, phone)
    @d = driver
    @game = game
    @kind = kind
    @phone = phone
    @bad = []
  end
  attr_reader :bad

  def see(what, good, more = nil)
    puts "#{good ? 'ok  ' : 'FAIL'} #{what}#{" (#{more.to_s[0, 400]})" unless more.nil? || more == ''}"
    $stdout.flush
    @bad << what unless good
    good
  end

  # Something that goes wrong keeps nothing else from being looked at.
  def part(name)
    yield
  rescue Driver::Failed, JSON::ParserError, SystemCallError, Net::ReadTimeout, EOFError => e
    see(name, false, "#{e.class}: #{e.message}")
    begin
      @d.shot("failed-#{name.tr(' ', '-')}")
    rescue StandardError
      nil
    end
  end

  def until?(seconds = 15)
    stop = Time.now + seconds
    loop do
      r = yield
      return r if r
      return nil if Time.now > stop

      sleep 0.2
    end
  end

  def js(...) = @d.js(...)
  def text(css = "#out") = js("const e = document.querySelector(arguments[0]); return e ? e.textContent : '';", css).to_s
  def shown?(css) = js("const e = document.querySelector(arguments[0]); if (!e) return false; const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0 && getComputedStyle(e).visibility !== 'hidden';", css)
  def middle(css) = js("const e = document.querySelector(arguments[0]); if (!e) return null; const r = e.getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2];", css)
  def listen = js("if (!window.__bad) { window.__bad = []; addEventListener('error', (e) => window.__bad.push(String(e.message || e.target && e.target.src))); addEventListener('unhandledrejection', (e) => window.__bad.push(String(e.reason))); }")
  def errors(where) = see("no script error #{where}", (e = js("return window.__bad || [];")).empty?, e.first(3).join(" | "))

  def say(line, wait_for = nil, seconds: 15)
    before = text.size
    @d.type("#cmd", line + ENTER)
    return sleep(0.4) unless wait_for

    until?(seconds) { text[before..].to_s.match?(wait_for) }
  end

  # (Safari loses the first letter when the field gets the focus meanwhile)
  def fill(css, word)
    3.times do
      @d.type(css, word)
      return if js("return document.querySelector(arguments[0]).value;", css) == word

      sleep 0.5
      @d.empty(css)
    end
    see("#{css} can be filled in", false, js("return document.querySelector(arguments[0]).value.length;", css))
  end

  def secret(word)
    until?(10) { shown?("#secret") } or raise Driver::Failed, "no field for a password"
    @d.type("#secret", word + ENTER)
  end

  def run
    part("the page") { open_page }
    part("a new account") { new_account }
    part("the game") { playing }
    @phone ? part("a telephone") { on_a_phone } : part("the desktop") { at_a_desk }
    part("the map") { atlas }
    part("settings") { settings }
    part("coming back") { again }
    part("the Studio") { studio }
    see("nothing went wrong in the server", @game.errors.empty?, @game.errors.join(" | "))
  end

  # A canvas that has nothing to do with the client: some machines without a
  # graphics card (the Macs that GitHub lends) give Safari none that works.
  CANVAS = <<~JS
    try {
      const c = document.createElement('canvas'); c.width = 300; c.height = 200; c.style.cssText = 'position:fixed;left:0;top:0'; document.body.append(c);
      const g = c.getContext('2d'); if (!g) return 'no context'; g.fillStyle = '#f00'; g.fillRect(10, 10, 100, 100);
      const d = g.getImageData(20, 20, 1, 1).data; c.remove(); return d[0] > 200 ? 'works' : 'draws nothing: ' + [...d].join(' ');
    } catch (e) { return e.name + ': ' + e.message; }
  JS

  def open_page
    @d.size(1440, 900) unless @phone
    @d.open("http://127.0.0.1:#{@game.web}/client/client.css")
    plain = js(CANVAS)
    @canvas = plain == "works"
    puts "     a canvas on an empty page: #{plain}#{"; maps cannot be looked at here" unless @canvas}"
    @d.open("http://127.0.0.1:#{@game.web}/")
    listen
    see("the sign-in page", until? { shown?("#signin-form") })
    sleep 1
    see("the game's name and logo", js("return document.title;") == "YamiMUD" && shown?("#signin .logo.word"), js("return document.title;"))
    faces = js("return [...document.fonts].map((f) => f.family.replace(/\"/g, '') + ':' + f.status);")
    see("the fonts are loaded", until?(8) { js("return [...document.fonts].some((f) => f.status === 'loaded');") }, faces.uniq.join(", "))
    fits("the sign-in page")
    @d.shot("1-sign-in")
  end

  # Nothing is wider than the window.
  def fits(what)
    w = js("return [document.documentElement.scrollWidth, window.innerWidth, [...document.querySelectorAll('body *')].filter((e) => e.offsetParent && !e.closest('.scroll, .hear, svg, dialog, #hot-pages') && e.getBoundingClientRect().right > innerWidth + 1).slice(0, 4).map((e) => e.id || e.className || e.tagName)];")
    see("#{what} fits the window", w[0] <= w[1] + 1 && w[2].empty?, w.join(" "))
  end

  def new_account
    @d.click("#signin-terminal")
    see("a new account is made in the terminal", until? { !shown?("#signin") && text.include?("Account name") })
    say("Realone", /y\/n/) or raise Driver::Failed, "no question: #{text[-200..]}"
    say("y", /password/i)
    secret("secret12345")
    see("a password is typed into a masked field and not shown", until? { text =~ /again|Repeat/i } && !text.include?("secret12345"))
    sleep 0.4
    secret("secret12345")
    until? { text =~ /Choice|new/ }
    sleep 0.5
    say("new", /name/i)
    say("Realia")
    see("in the game", until?(20) { text.include?("Exits:") && shown?("#hotbar") || text =~ /Hall of Arrival/ }, text[-120..])
  end

  def playing
    sleep 1.5
    fits("the game")
    see("a command and its answer", say("look", /Exits:/))
    see("the line is empty again", js("return document.getElementById('cmd').value;") == "")
    see("the health bar", js("return document.querySelectorAll('#strip > *').length;").positive?, text("#strip"))
    colors = js("const s = new Set(); document.querySelectorAll('#out span').forEach((e) => s.add(getComputedStyle(e).color)); return [...s];")
    see("colored text", colors.size > 2, colors.size)
    see("the text is scrolled to its end", js("const o = document.getElementById('out'); return o.scrollHeight - o.scrollTop - o.clientHeight < 40;"))
    say("spawn armory:steel_sword")
    say("get steel sword")
    @d.shot("2-game")
  end

  def at_a_desk
    panels = js("return [...document.querySelectorAll('#left > .panel, #right > .panel')].filter((e) => e.offsetParent).map((e) => e.dataset.panel);")
    see("panels on both sides", panels.size >= 4, panels.join(", "))
    see("the small map is drawn", until?(8) { drawn?("#map-canvas") }) if @canvas
    # by mouse: an item to the hotbar, a slot to another, a panel by its title
    item = "#body-inventory .item"
    until?(8) { shown?(item) } or raise Driver::Failed, "no item in the inventory: #{text('#body-inventory')}"
    slots = "return [...document.querySelectorAll('#hotbar .hot')].filter((e) => e.offsetParent).slice(0, 10).map((e) => e.textContent.trim());"
    before = js(slots)
    carry(item, nth("#hotbar .hot", 7))
    after = js(slots)
    see("an item is dragged to the hotbar", until?(3) { js(slots) != before }, "#{before[7]} -> #{after[7]}")
    was = text.size
    click_at(nth("#hotbar .hot", 7))
    see("a click on it does what it says", until?(8) { text.size > was }, text[was..].to_s.strip[0, 80])
    order = "return [...document.querySelectorAll('#left > .panel, #right > .panel')].map((e) => e.parentNode.id + ':' + e.dataset.panel);"
    was = js(order)
    carry("#left > .panel .fold", middle("#right > .panel .fold"))
    see("a panel is dragged to the other side", until?(3) { js(order) != was })
    see("nothing is left of the dragging", js("return document.querySelectorAll('.ghost, .over, .lifted').length;").zero?)
    # the keyboard
    @d.click("#cmd")
    @d.keys(UP)
    see("the arrow brings an earlier command back", until?(3) { !js("return document.getElementById('cmd').value;").empty? }, js("return document.getElementById('cmd').value;"))
    js("document.getElementById('cmd').value = '';")
    @d.type("#cmd", "invent")
    see("suggestions while typing", until?(4) { shown?("#suggest") }, text("#suggest")[0, 80])
    @d.keys(TAB, ENTER)
    see("Tab chooses one and Enter takes it", until?(3) { js("return document.getElementById('cmd').value;").start_with?("inventory") }, js("return document.getElementById('cmd').value;"))
    js("document.getElementById('cmd').value = '';")
    @d.keys(ESCAPE)
    # a smaller window, as on half of a screen
    @d.size(900, 800)
    sleep 0.6
    fits("a small window")
    @d.shot("3-small-window")
    @d.size(1440, 900)
    sleep 0.4
    errors("in the game")
  end

  def nth(css, n) = js("const e = [...document.querySelectorAll(arguments[0])].filter((x) => x.offsetParent)[arguments[1]]; if (!e) return null; const r = e.getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2];", css, n)

  def carry(from, to)
    a = from.is_a?(Array) ? from : middle(from)
    b = to.is_a?(Array) ? to : middle(to)
    raise Driver::Failed, "nothing to drag: #{from} #{to}" unless a && b

    @d.drag([a, [a[0] + 9, a[1] + 3], [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2], [b[0] - 2, b[1] - 2], b])
    sleep 0.4
  end

  def click_at(at, touch: false) = @d.drag([at], touch: touch, hold: 40)

  def drawn?(css)
    js(<<~JS, css)
      const c = document.querySelector(arguments[0]); if (!c || !c.width || !c.height) return false;
      const d = c.getContext('2d').getImageData(0, 0, c.width, c.height).data; let k = 0;
      for (let i = 3; i < d.length; i += 40) if (d[i]) k += 1; return k > 20;
    JS
  end

  def on_a_phone
    view = js("return { w: innerWidth, h: innerHeight, ratio: devicePixelRatio, touch: navigator.maxTouchPoints, coarse: matchMedia('(pointer: coarse)').matches };")
    see("it is a small screen that is touched", view["w"] < 1100 && (view["coarse"] || view["touch"].positive?), view.to_json)
    small = @kind != "ipad"
    # (with the keyboard open the page makes room for it, and the views are not shown)
    js("document.activeElement.blur();")
    until?(6) { shown?("#nav") } if small
    sleep 0.6
    if small
      see("the views are at the bottom", shown?("#nav") && js("const r = document.getElementById('nav').getBoundingClientRect(); return r.bottom <= innerHeight + 1 && r.height > 30;"))
      %w[character map people chat game].each do |v|
        @d.click("#nav [data-view=#{v}]")
        see("view: #{v}", until?(4) { js("return document.getElementById('app').dataset.view;") == v })
        sleep 0.5
        fits("view #{v}")
        see("the small map is drawn", until?(8) { drawn?("#map-canvas") }) if v == "map" && @canvas
        @d.shot("3-view-#{v}")
      end
    end
    fields = js("return [...document.querySelectorAll('input:not([type=checkbox]), textarea, select')].filter((e) => e.offsetParent).map((e) => [e.id, parseFloat(getComputedStyle(e).fontSize)]);")
    see("fields have text of 16 px, so that the page is not enlarged", fields.all? { |_, px| px >= 16 }, fields.inspect)
    @d.click("#cmd")
    sleep 1.2
    see("it is not enlarged when one types", (js("return window.visualViewport ? visualViewport.scale : 1;") - 1).abs < 0.02, js("return window.visualViewport ? visualViewport.scale : 1;"))
    see("what one types stays in sight", js("const r = document.getElementById('cmd').getBoundingClientRect(); const v = window.visualViewport || { offsetTop: 0, height: innerHeight }; return r.top >= v.offsetTop - 1 && r.bottom <= v.offsetTop + v.height + 1;"),
        js("const r = document.getElementById('cmd').getBoundingClientRect(); const v = visualViewport; return [r.top, r.bottom, v.offsetTop, v.height].map(Math.round).join(' ');"))
    @d.shot("4-typing")
    see("a command from there", say("say hello", /hello/))
    js("document.activeElement.blur();")
    sleep 0.6
    low = js("return [...document.querySelectorAll('button')].filter((e) => e.offsetParent && !e.closest('dialog') && (e.offsetHeight < 34 || e.offsetWidth < 28) && !e.classList.contains('dot') && !e.classList.contains('mini')).map((e) => (e.id || e.className) + ' ' + e.offsetWidth + 'x' + e.offsetHeight);")
    see("buttons are large enough for a finger", low.empty?, low.first(4).join(", "))
    was = text.size
    pad = js("return [...document.querySelectorAll('#movepad button')].find((b) => b.offsetParent && !b.disabled && getComputedStyle(b).visibility === 'visible' && parseFloat(getComputedStyle(b).opacity) > 0) || null;")
    if pad
      @d.click_on(pad)
      see("a touch on the movement pad", until?(8) { text.size > was }, text[was..].to_s.strip[0, 60])
    end
    # What the driver of Firefox on Android does with a finger scrolls no page, and Apple's never comes back from it.
    return errors("in the game") if %w[android-firefox iphone ipad].include?(@kind)

    # a finger scrolls the text
    say("help skills", /skill/i)
    say("help combat", /combat/i)
    js("document.activeElement.blur();")
    sleep 0.5
    at = js("const r = document.getElementById('out').getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height * 0.3, r.top + r.height * 0.8];")
    top = js("return document.getElementById('out').scrollTop;")
    @d.drag([[at[0], at[1]], [at[0], (at[1] + at[2]) / 2], [at[0], at[2]]], touch: true, hold: 20)
    see("a finger scrolls the text", until?(3) { js("return document.getElementById('out').scrollTop;") < top - 20 }, "#{top.round} -> #{js("return document.getElementById('out').scrollTop;").round}")
    errors("in the game")
  end

  def atlas
    @d.click("#nav [data-view=map]") if @phone && shown?("#nav")
    js("[...document.querySelectorAll('#body-map button')].find((b) => b.textContent.trim() === 'Atlas').click();")
    see("the atlas opens", until?(5) { shown?(".atlas") })
    see("and is drawn", until?(8) { drawn?("#atlas-canvas") }) if @canvas
    fits("the atlas")
    @d.shot("5-atlas")
    at = middle("#atlas-canvas")
    before = js("return document.getElementById('atlas-canvas').toDataURL().length + ':' + document.getElementById('atlas-canvas').toDataURL().slice(-400);")
    @d.drag([at, [at[0] + 30, at[1] + 20], [at[0] + 90, at[1] + 60]], touch: @phone)
    see("it is moved by dragging", !@canvas || until?(3) { js("return document.getElementById('atlas-canvas').toDataURL().length + ':' + document.getElementById('atlas-canvas').toDataURL().slice(-400);") != before })
    js("document.querySelector('.atlas').close ? document.querySelector('.atlas').close() : document.querySelector('.atlas').closest('dialog').close();")
    see("and closes", until?(3) { !shown?(".atlas") })
    @d.click("#nav [data-view=game]") if @phone && shown?("#nav")
    errors("in the atlas")
  end

  def settings
    @d.click("#open-settings")
    see("the settings open", until?(4) { shown?(".pref-body") })
    sleep 0.3
    fits("the settings")
    @d.shot("6-settings")
    @theme = js("const s = document.querySelector('.pref-body select'); const o = [...s.options].find((x) => x.value === 'minimalist') || s.options[1]; s.value = o.value; s.dispatchEvent(new Event('change', { bubbles: true })); return o.value;")
    see("another look", until?(3) { js("return document.documentElement.dataset.theme;") == @theme }, @theme)
    js("document.querySelector('.pref-body').closest('dialog').close();")
    @d.shot("7-other-look")
    sleep 1
  end

  def again
    @d.reload
    listen
    see("after a reload one is back in the game, or asked to sign in", until?(15) { shown?("#signin-form") || text.include?("Exits:") || text =~ /Welcome back|resumed/i })
    sleep 1
    if shown?("#signin-form")
      fill("#si-name", "Realone")
      fill("#si-pass", "secret12345")
      @d.click("#signin-form button[type=submit]")
      if until?(10) { shown?("#signin-names button") }
        @d.click("#signin-names button")
      end
      see("signed in by the form", until?(15) { !shown?("#signin") })
    end
    see("the look is still the chosen one", until?(8) { js("return document.documentElement.dataset.theme;") == @theme }, js("return document.documentElement.dataset.theme;"))
    see("and the game answers", say("look", /Exits:/))
    errors("after coming back")
    @d.shot("8-again")
  end

  def studio
    @d.open("http://127.0.0.1:#{@game.studio}/")
    listen
    see("the Studio asks who it is", until?(10) { shown?("#login-form") })
    fill("#login-account", "Realone")
    fill("#login-password", "secret12345")
    @d.click("#login-submit")
    see("and lets the owner in", until?(15) { js("return document.querySelectorAll('#tree .area, #tree li').length;").positive? })
    js("openArea('sanctum');")
    see("the map of an area", until?(15) { js("return document.querySelectorAll('g.room').length;") >= 3 }, js("return document.querySelectorAll('g.room').length;"))
    sleep 0.8
    unless @phone
      # one of its rooms, by the mouse, to beside where it was (by what is on the screen: Firefox shows a driver nothing else)
      where = "return [...document.querySelectorAll('g.room')].map((g) => { const r = (g.querySelector('rect') || g).getBoundingClientRect(); return [g.getAttribute('data-id'), r.left + r.width / 2, r.top + r.height / 2, r.width]; });"
      rooms = nil
      until?(8) { (now = js(where)) == rooms || (rooms = now) && sleep(0.7) && nil } # (until the panels beside it have come, and it stands still)
      apart = ->(list) { list.sort_by(&:first).then { |l| l.map { |_, x, y, w| [((x - l[0][1]) / w).round(1), ((y - l[0][2]) / w).round(1)] } } }
      box = js("const r = document.getElementById('mapsvg').getBoundingClientRect(); return [r.left, r.top, r.right, r.bottom];")
      step = rooms.combination(2).map { |m, n| Math.hypot(m[1] - n[1], m[2] - n[2]) }.min
      one, to = rooms.product([[1, 1], [1, -1], [-1, 1], [-1, -1], [1, 0], [0, 1], [-1, 0], [0, -1]]).map { |r, (x, y)| [r, [r[1] + (x * step), r[2] + (y * step)]] }.find do |from, (x, y)|
        x.between?(box[0] + 30, box[2] - 30) && y.between?(box[1] + 30, box[3] - 30) && rooms.none? { |_, u, v, _| Math.hypot(u - x, v - y) < step / 2 } &&
          js("const on = (x, y) => document.elementFromPoint(x, y); const a = on(arguments[0], arguments[1]), b = on(arguments[2], arguments[3]); return !!(a && a.closest('g.room') && b && b.closest('#mapsvg'));", from[1], from[2], x, y) # (the legend may lie over one)
      end
      @d.drag([one[1, 2], [one[1] + 8, one[2] + 5], [(one[1] + to[0]) / 2, (one[2] + to[1]) / 2], to])
      see("a room is moved with the mouse", until?(6) { apart.(js(where)) != apart.(rooms) }, "#{one.inspect} to #{to.map(&:round).inspect}: #{apart.(rooms).inspect} -> #{apart.(js(where)).inspect}")
    end
    @d.shot("9-studio")
    errors("in the Studio")
  end
end

# An app on adb that is no browser for a driver to start: started by hand, and
# led through what it asks when it is new.
def start_duckduckgo(url)
  app = "com.duckduckgo.mobile.android"
  system("adb", "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", url, "-p", app, out: File::NULL)
  14.times do |i|
    sleep 4
    File.binwrite(File.join(OUT, "app-#{i}.png"), `adb exec-out screencap -p`)
    page = `adb exec-out uiautomator dump /dev/tty 2>/dev/null`
    buttons = page.scan(/text="([^"]*)"[^>]*?bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"/)
    next_ = buttons.find { |t, *| t =~ /\A(Let.s Do It!?|Skip|Skip Onboarding|Start Browsing|Not Now|Maybe Later|Cancel|No Thanks|Got It!?|Next|Dismiss|I.ve been here before|Phew!?|High Five!?|Don.t allow)\z/i }
    break if next_.nil? && page.include?("127.0.0.1") && i > 3
    next unless next_

    puts "     DuckDuckGo: #{next_[0]}"
    system("adb", "shell", "input", "tap", ((next_[1].to_i + next_[3].to_i) / 2).to_s, ((next_[2].to_i + next_[4].to_i) / 2).to_s)
  end
  system("adb", "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", url, "-p", app, out: File::NULL)
  sleep 5
  File.binwrite(File.join(OUT, "app-last.png"), `adb exec-out screencap -p`)
  pid = `adb shell pidof #{app}`.split.first
  sockets = `adb shell cat /proc/net/unix`.scan(/webview_devtools_remote_\d+/).uniq
  puts "     DuckDuckGo #{`adb shell dumpsys package #{app}`[/versionName=(\S+)/, 1]}, process #{pid}, pages #{sockets.join(', ')}"
  { "androidPackage" => app, "androidUseRunningApp" => true, "androidDeviceSocket" => sockets.find { |s| s.end_with?("_#{pid}") } || sockets.first }.compact
end

kind = ARGV[0] or abort File.readlines(__FILE__).drop(2).take_while { |l| l.start_with?("#") }.map { |l| l.sub(/\A# ?/, "") }.join
OUT = File.expand_path(ENV["RESULTS"] || "results")
FileUtils.mkdir_p(OUT)
phone = ARGV[1] == "phone" || kind =~ /iphone|ipad|android/
port = TCPServer.new("127.0.0.1", 0).then { |s| s.addr[1].tap { s.close } }
gecko = %W[geckodriver --port #{port}]
chrome = %W[chromedriver --port=#{port}]
args = (ENV["CHROME_ARGS"] || "").split
args << "--headless=new" unless ENV["SHOW"]
command, caps =
  case kind
  when "firefox" then [gecko, { "browserName" => "firefox", "moz:firefoxOptions" => { "args" => ENV["SHOW"] ? [] : ["-headless"] } }]
  when "safari" then [%W[safaridriver --port #{port}], { "browserName" => "safari" }]
  when "iphone", "ipad"
    [%W[safaridriver --port #{port}], { "browserName" => "safari", "platformName" => "iOS", "safari:useSimulator" => true, "safari:deviceType" => kind == "ipad" ? "iPad" : "iPhone" }]
  when "chrome"
    o = { "args" => args }
    o["binary"] = ENV["CHROME"] if ENV["CHROME"]
    o["mobileEmulation"] = { "deviceMetrics" => { "width" => 390, "height" => 844, "pixelRatio" => 3, "touch" => true }, "userAgent" => "Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Mobile Safari/537.36" } if phone
    [chrome, { "browserName" => "chrome", "goog:chromeOptions" => o }]
  when "android-duckduckgo" then [chrome, nil] # (started below)
  when "android-chrome" then [chrome, { "browserName" => "chrome", "goog:chromeOptions" => { "androidPackage" => "com.android.chrome" } }]
  when "android-firefox" then [gecko, { "browserName" => "firefox", "moz:firefoxOptions" => { "androidPackage" => ENV["FIREFOX_PACKAGE"] || "org.mozilla.firefox", # (the last words: without its welcome pages)
                                                                                                "androidIntentArguments" => %w[-a android.intent.action.VIEW -d about:blank --ez performancetest true] } }]
  else abort "unknown: #{kind}"
  end

game = Game.new
[game.web, game.studio].each { |p| system("adb", "reverse", "tcp:#{p}", "tcp:#{p}", out: File::NULL) } if kind.start_with?("android")
driver = nil
code = 1
begin
  caps ||= { "goog:chromeOptions" => start_duckduckgo("http://127.0.0.1:#{game.web}/") }
  driver = Driver.new(command, port, caps)
  about = driver.about
  puts "     #{about['browserName']} #{about['browserVersion']} on #{about['platformName']} #{about['safari:platformVersion'] || about['moz:platformVersion']} #{about['safari:deviceName']}"
  driver.by_script = %w[iphone ipad].include?(kind)
  look = Look.new(driver, game, kind, phone)
  look.run
  code = look.bad.empty? ? 0 : 1
  puts look.bad.empty? ? "ALL OK" : "NOT AS IT SHOULD BE: #{look.bad.join('; ')}"
rescue Driver::Failed, SystemCallError => e
  puts "FAIL the browser did not start: #{e.class} #{e.message}"
ensure
  driver&.quit
  game.stop
end
exit code
