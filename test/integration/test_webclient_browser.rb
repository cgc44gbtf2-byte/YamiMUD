# frozen_string_literal: true

require_relative "webui_support"
require "open3"

# The web client in a real browser (test/webclient/browser.js): what it
# shows for the messages a server sends, what it sends for what a player
# does, small screens, the keyboard, and that nothing sent to it can run.
# Needs Node.js and Playwright with Chromium (never needed to run a game);
# skipped, and said to be, where they are not installed.
class TestWebclientBrowser < Minitest::Test
  include WebUIHelpers

  SCRIPT = File.join(YamiMUD::ROOT, "test", "webclient", "browser.js")
  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

  def self.env
    @env ||= begin
      roots = [ENV["NODE_PATH"], `npm root -g 2>/dev/null`.strip, "/opt/npm-tools/node_modules"].compact.reject(&:empty?)
      { "NODE_PATH" => roots.join(":") }
    rescue Errno::ENOENT
      {}
    end
  end

  def self.available?
    return @available unless @available.nil?

    @available = NODE && Open3.capture2(env, NODE, SCRIPT, "available").first == "yes"
  end

  # One run of the browser for all of it (about half a minute).
  def test_the_client_in_a_browser
    skip "Node.js with Playwright is not installed" unless self.class.available?

    boot({}, packs: %w[example])
    out, err, st = Open3.capture3(self.class.env, NODE, SCRIPT, "run", "http://127.0.0.1:#{@engine.server.port('websocket')}/")
    skip "Playwright has no browser installed" if err.include?("Executable doesn't exist")
    assert st.success?, err
    @r = JSON.parse(out)
    check_errors
    check_signing_in
    check_what_is_shown
    check_places
    check_injection
    check_fights
    check_feeds
    check_dragging_and_other_browsers
    check_command_line
    check_map
    check_settings
    check_connection
    check_long_session
    check_small_screens
    check_access
  end

  def check_errors
    @r.select { |k, _| k.end_with?("_errors") }.each { |k, v| assert_empty v, k }
  end

  def check_signing_in
    assert_operator @r["cols"], :>, 60, "how wide its text area is"
    assert_equal [true, true], @r["cols_fit"], "exactly so many characters fit on a line"
    l = @r["late"]
    assert_operator l["files"], :>=, 1, "the typeface was held back"
    assert_equal [true, true], l["fit"], "told again once the typeface is there: #{l}"
    refute_match(/\A(rgba\(0, 0, 0, 0\)|transparent)\z/, @r["send_back"], "a theme without a button color still has buttons")
    b = @r["brand"]
    assert_equal({ "logo" => true, "gem" => true, "theme" => "yamimud", "icon" => true }, b["own"].except("title"))
    assert_equal [false, true, "YamiMUD II"], b["longer"].values_at("logo", "gem", "title")
    assert_equal [false, false, "dark_fantasy", "Test Game"], b["game"].values_at("logo", "gem", "theme", "title"), "another game shows nothing of the engine's"
    assert @r["signin_shown"]
    assert_equal "si-name", @r["signin_focus"]
    assert_equal({ "account" => "mira", "password" => "hunter22" }, JSON.parse(@r["credentials"].split(" ", 2).last))
    assert_equal "", @r["pass_left"], "the password is gone from the page once sent"
    assert_equal "Invalid credentials", @r["signin_error"]
    assert_equal ["Orin"], @r["character_chosen"]
    assert_equal ["Choose a password: ", true], @r["asked"], "a question is seen, where the prompt of the game is not"
    assert_equal ["<HP 20/100>", false], @r["prompted"]
    assert_equal ["password", ["topsecret1"]], @r.values_at("masked_field", "masked_sent")
    assert_equal({ "text" => false, "stored" => false }, @r["after_mask"], "never shown, never stored")
  end

  def check_what_is_shown
    ["Test Game", "Mira", "Hall", "Keep"].each { |t| assert_includes @r["top"], t }
    assert_equal "Test Game", @r["title"]
    assert_includes @r["resources"], "Resolve | 3 / 3", "whatever resources the game has"
    assert_includes @r["plain_bars"], "Health | 20 / 100 ▲ low | Energy"
    assert_match(/Health \| 20 \/ 100 · 20% ▲ low/, @r["resources"], "recovering and low, in signs and words")
    assert_equal "Might | D | 12 (+2)", @r["stats"], "the game's own name for a statistic, its rank and what changed it"
    assert_equal({ "now" => "20", "max" => "100", "text" => "20 of 100, 20 percent, low, recovering", "label" => "Health" }, @r["meter"])
    assert_equal ["Satchel", "#66ccff"], @r.values_at("term", "accent"), "the game's word and theme"
    refute_match(/javascript/, @r["panel"])
  end

  # (1.1.5) Only what matters where the character is.
  def check_places
    e = @r["env"]
    assert_equal [false, true, false], e.values_at("plain", "shown", "again"), "an ordinary place has no panel"
    assert_match(/Under water \| Air: an air tank \| 5m 0s/, e["deep"])
    assert_match(/Cold water \| strong.*Radiation \| level 12, wearing off/, e["deep"])
    assert_match(/Depth \| 31 m.*Pressure \| 4.1 atm.*Current \| 3 east/, e["deep"])
    assert_match(/You can \| diving\z/, e["deep"])
    refute_match(/Gravity|Altitude|Oxygen/, e["deep"], "nothing about what is as usual")
    assert_match(/In <b>space<\/b>.*You cannot breathe here.*Gravity \| 0 g/, e["space"])
    assert_match(/Outside \| Underwater, 120 m deep.*Heading \| north.*Life support \| reserve, 4m 0s.*Water in it \| 13%, leaning 6°.*engine room: breached, 40% water, oxygen 80%.*Drive \| Jump drive/, e["vessel"])
    refute_match(/Life support|Outside|Heading/, e["jeep"], "a car has none of it")
    assert_equal "left", e["old"].to_s
  end

  def check_injection
    i = @r["injection"]
    assert_nil i["hit"]
    assert_nil i["polluted"]
    assert_equal 0, i["images"]
    assert i["shown"], "markup is shown as the text it is"
    assert_equal "<img src=x onerror=window.hit=1><script>window.hit=2</script> link red txet", i["line"]
    assert_equal ["look @cccccccccccc quit"], @r["act_one_line"], "one button, one line"
  end

  def check_fights
    refute @r["fight_before"]
    ["ROUND 12", "Current action | Heavy Strike", "Stage | Preparation 1/2", "Next action | Shield Bash", "Reaction | Parry", "A bandit | wounded"].each { |t| assert_includes @r["fight"], t }
    refute_match(/\d+ \/ 100/, @r["target"], "no number for an ordinary foe")
    ["BOSS: Grimjaw · phase 2 | 40 / 100", "ROUND 13"].each { |t| assert_includes @r["boss"], t }
    assert_includes @r["boss_target"], "Phase 2: Enraged · Attacking Mira · Stronger at night"
    assert_match(/Heavy Strike; not enough: Energy 10; costs 10 energy; key 1/, @r["hot"][0])
    assert_match(/Shield Bash; ready in \d+ seconds; key 2/, @r["hot"][1])
    signs = @r["marks"].map(&:first)
    assert_equal signs.size, signs.uniq.size, "each kind of line has a sign of its own, not only a colour"
    assert_equal 11, @r["combat_tab"]
    assert_equal({ "sent" => [], "field" => "123" }, @r["typing_keys"], "typing is typing")
    assert_equal ["perform heavy strike"], @r["free_keys"]
    assert_equal ["perform heavy strike"], @r["hot_click"]
    assert_equal ["perform heavy strike @aaaaaaaaaaaa"], @r["aimed"]
    refute @r["fight_after"]
  end

  # (1.3.0) What a line is about: tabs, and the running text.
  def check_feeds
    f = @r["feeds"]
    assert_equal [true, true, true], f["both"], "at first everything is in the text, as it was"
    assert_equal ["The quest log turns a page."], f["quests"]
    assert_equal ["Rain begins to fall."], f["world"]
    assert_equal ["The quest log turns a page.", "Rain begins to fall.", "Plain words."], f["gameplay"]
    assert_equal [false, true, true], f["apart"], "quests only in their tab; an answer to one's own command and the weather are always in the text"
    assert_equal ["The quest log turns a page.", "A second page.", "Your quests: none."], f["quests_after"]
    assert_equal "1", f["unread"]
  end

  # (1.1.5) The same with a mouse in Chromium, as DuckDuckGo's app has it on
  # Android and Windows (Chromium's engine without notifications), without what
  # only Chromium has and with buttons that cannot be dragged (as in Firefox),
  # and where nothing may be stored. YAMIMUD_BROWSER=firefox runs all of this
  # file in Playwright's Firefox, webkit in its WebKit, where installed.
  def check_dragging_and_other_browsers
    refute_empty @r["others"]
    @r["others"].each do |as, o|
      first = o["before"].first(2)
      row = ->(at) { [*first, *([""] * 7)].tap { |l| l[at] = "steel sword" } }
      assert_equal [1, 1], o["seen"], "#{as}: a label follows the mouse, and one place is marked"
      assert_equal row[6], o["item"], "#{as}: an item from the panel to the hotbar"
      assert_empty o["clicked"], "#{as}: which is no click"
      assert_equal [row[4]] * 3, o.values_at("moved", "escaped", "nowhere"), "#{as}: to another place; Escape and an empty place change nothing"
      assert_equal ["wear sword"], o["works"], as
      assert_equal ["left:stats", "right:stats", 1], o["panel"], "#{as}: a panel by its title, to before the map"
      assert_equal ["true", 0, "minimalist", true, ["look"], true], o.values_at("folded", "ghosts", "theme", "atlas", "after", "signin"), as
      assert_equal as != "duckduckgo", o["desktop"], "#{as}: messages on the desktop are offered only where there are such"
      assert_equal "nebula", o["again"], "#{as}: with nothing kept, the game's own look"
    end
  end

  def check_command_line
    assert_match(/one word/, @r["bad_alias"])
    assert_equal ["say one now", "look", "gg", "loop"], @r["alias"], "an alias inside an alias is not run again"
    assert_equal "inspect sword ", @r["completed"]
    assert_empty @r["multi_enter"], "Enter doesn't send half a text"
    assert_equal %w[second], @r["multi_sent"].last(1)
    assert_operator @r["flood"], :<=, 45, "of eighty at once"
  end

  # Travel is the server's (Mapping::Travel: test_mapping_travel.rb): the
  # client asks for it with one command and shows how it goes.
  def check_map
    assert_equal ["travel #2"], @r["travel_ask"], "one command, and nothing of its own"
    assert_match(/Traveling to Tower: 3 rooms to go/, @r["travel_shown"])
    assert_equal %w[portal up], @r["travel_left"], "the way that is left"
    assert_empty @r["travel_quiet"], "it never walks by itself, wherever the character is"
    assert_match(/Paused on the way to Tower: you are in a fight/, @r["travel_paused"])
    assert_equal ["travel resume", "travel stop"], @r["travel_buttons"]
    assert_match(/You are in Hall\. Exits: north, east/, @r["map_label"])
    check_placing
    check_atlas
  end

  def check_placing
    x = @r["placing"]
    assert_equal 11, x["all"], "every room of the space is placed"
    assert_equal 11, x["apart"], "each in a spot of its own"
    assert_equal "0,0,0", x["fixed"], "coordinates win"
    assert_equal "0,0,0", x["deep"], "another space has its own coordinates"
    assert x["kept"], "rooms found later move none"
    assert_equal 1, x["grown"], "and go next to those they lead to"
  end

  def check_atlas
    assert @r["atlas_open"]
    @r["atlas"].each { |mode, d| assert d["drawn"], "#{mode} draws something" }
    assert_equal 2, @r["atlas"]["area"]["rooms"]
    assert_equal 3, @r["atlas"]["world"]["rooms"], "every known area"
    assert_equal 2, @r["atlas"]["region"]["rooms"], "those of the region"
    assert_match(/World.*The Vale.*Keep/, @r["atlas"]["area"]["crumbs"])
    assert_includes @r["atlas_asked"], "Yami.UI.Transport"
    assert_includes @r["atlas_asked"], 'Yami.UI.Overlay {"overlay":"territory","area":"keep"}'
    assert_match(/Tower.*Bank: The Bank.*Your marker: my <b>tower<\/b>.*windy/, @r["atlas_room"])
    assert_equal 'Yami.UI.Route {"to":2,"mode":"safe","pay":false}', @r["route_ask"]
    assert_match(/Rooms \| 1 .*4 seconds.*1 stamina.*2 crowns.*Tower: thorns/, @r["route_shown"], "the newest answer")
    assert_equal ["travel #2 safe"], @r["atlas_travel"]
    assert_equal 'Yami.UI.Overlay {"overlay":"danger","area":"keep"}', @r["overlay_ask"]
    assert_match(/Dangers \| thorns/, @r["legend"])
    assert_match(/Found: tow \| Tower/, @r["found"])
    assert_equal [nil, nil, 0], @r["forgotten"], "a place no longer allowed is gone from every room's ways"
    assert_equal 0, @r["atlas_injected"], "names are text"
    assert @r["atlas_closed"]
    m = @r["moves"]
    assert m["pinched"], "two fingers zoom"
    assert_equal [60, 30], m["moved"]
    assert_equal 40, m["key"]
    assert_equal 3000, @r["big_map"]["rooms"]
    assert_operator @r["big_map"]["each"], :<, 60, "3,000 rooms are drawn fast enough to be dragged: #{@r['big_map']}"
  end

  def check_settings
    assert_equal ["Nebula", "YamiMUD", "Dark Fantasy", "Classic Terminal", "High Contrast", "Science Fiction", "Minimalist"], @r["themes"]
    assert_equal ["rgb(112, 224, 240)", "rgb(255, 225, 77)"], @r["inks"], "plain colours are the theme's, and change with it"
    assert_equal %w[high_contrast high_contrast], @r.values_at("theme_a", "theme_back"), "each character keeps its own"
    assert_equal({ "who" => "Orin", "left" => nil, "vehicle" => false }, @r["switched"], "nothing of the last character is left")
    assert @r["vehicle_shown"]
    refute @r["hidden"]
    assert_equal "right", @r["moved"]
    assert_equal({ "theme" => "nebula", "map" => true, "stats" => "left" }, @r["reset"])
  end

  def check_connection
    assert_match(/Connection lost; trying again/, @r["cut"])
    assert_equal "quit", @r["kept"], "what was typed meanwhile stays, unsent"
    assert_equal 2, @r["reopened"]
    assert_empty @r["replayed"], "nothing is sent again"
    assert_includes @r["hello"], "K" * 43
    refute @r["key_stored"]
    assert_equal({ "menu" => false, "before" => 1, "people" => 1, "who" => "Mira" }, @r["back"])
    assert_equal({ "again" => 0, "note" => "Taken over by another connection.", "who" => "" }, @r["closed"])
  end

  def check_long_session
    l = @r["long"]
    assert_equal 3000, l["lines"], "twenty thousand lines, the last three thousand kept"
    assert_operator l["chat"], :<=, 400
    assert l["same_bar"], "a bar is changed, not made again"
    assert_equal 0, l["stats_touched"], "a panel nothing was said about is not touched"
    assert_operator l["ms"], :<, 60_000
    assert_equal 100, l["items_drawn"], "a large pack is drawn a part at a time"
  end

  def check_small_screens
    assert_equal({ "wide" => true, "input" => true, "width" => true }, @r["phone"].except("text"))
    assert_operator @r["phone"]["text"], :>=, 250
    assert_empty @r["phone_small"], "buttons large enough for a finger"
    assert_equal ["north"], @r["pad"]
    assert_equal "West: no way there", @r["pad_shut"]
    @r["views"].each { |k, v| assert v["wide"] && v["input"], k }
    assert_equal %w[equipment inventory], @r["views"]["items"]["panels"]
    assert @r["views"]["chat"]["chat"]
    assert_equal 1, @r["swiped"]
    k = @r["keyboard"]
    assert k["input"] && k["newest"], "with the keyboard up, the line and the newest text can be seen"
    assert_operator k["text"], :>=, 150
  end

  def check_access
    @r["tiny_fields"].each { |k, v| assert_empty v, "#{k}: fields with text too small" unless v == "not touched" }
    t = @r["tab"]
    assert t["cmd"]
    %w[top panel-stats cmdform panel-map chat].each { |x| assert_includes t["reached"], x }
    assert_empty t["rings"], "where the keyboard is can be seen"
    assert_empty @r["unnamed"], "every control has a name"
    @r["contrast"].each { |k, v| assert_operator v, :>=, 4.5, k }
    assert_operator @r["contrast"]["high_contrast"], :>=, 7
    assert_match(/\A0s|none/, @r["motion"])
    assert_equal %w[log assertive], @r["live"]
  end
end
