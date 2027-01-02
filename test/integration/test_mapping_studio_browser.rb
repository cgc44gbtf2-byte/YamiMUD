# frozen_string_literal: true

require_relative "support"
require "open3"

# (1.1.4) The Studio's map tools in a real browser (test/webclient/studio_map.js):
# linking, painting, moving, markers, dialogs, copying a floor and taking it
# all back. Needs Node.js and Playwright with Chromium; skipped, and said to
# be, where they are not installed.
class TestMappingStudioBrowser < Minitest::Test
  include IntegrationHelpers

  SCRIPT = File.join(YamiMUD::ROOT, "test", "webclient", "studio_map.js")
  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }
  ENVIRONMENT = { "NODE_PATH" => [ENV["NODE_PATH"], NODE && `npm root -g 2>/dev/null`.strip, "/opt/npm-tools/node_modules"].compact.reject(&:empty?).join(":") }.freeze

  def test_the_map_in_a_browser
    skip "Node.js with Playwright is not installed" unless NODE && Open3.capture2(ENVIRONMENT, NODE, SCRIPT, "available").first == "yes"

    root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), root)
    start_engine(root, { "game" => { "content_packs" => %w[example worldkit], "start_room" => "sanctum:hall" }, "studio" => { "enabled" => true, "port" => 0 } }) do |e|
      e.accounts.create("Owner", "secret123", role: "owner")
      w = e.world
      v = w.create_area("vale", "Vale")
      a, b, c, d = %w[a b c d].map { |k| w.create_room(v, k, k.upcase) }
      [[a, [0, 0, 0]], [b, [1, 0, 0]], [c, [2, 0, 0]], [d, [3, 0, 0]]].each { |r, at| r.coords = at }
      [[a, b], [b, c]].each { |x, y| w.link(x, "east", y) && w.link(y, "west", x) }
    end
    out, err, st = Open3.capture3(ENVIRONMENT, NODE, SCRIPT, "run", "http://127.0.0.1:#{@engine.studio.port}/")
    skip "Playwright has no browser installed" if err.include?("Executable doesn't exist")
    assert st.success?, err
    r = JSON.parse(out)
    assert_empty r["errors"]
    assert r["fits"], "the map fits into the window"
    assert_equal %w[east>d west>b], r["linked"]["c"]["exits"], "dragged onto a room: a way there"
    assert_equal %w[west>c], r["linked"]["d"]["exits"], "and back"
    assert_equal 5, r["grown"].size, "dragged to an empty place: a new room"
    fresh = (r["grown"].keys - %w[a b c d]).first
    assert_equal [2, 1], r["grown"][fresh]["at"]
    assert_equal ["south>c"], r["grown"][fresh]["exits"]
    assert_equal %w[underwater underwater underwater surface], r["painted"].values_at("a", "b", "c", "d").map { |x| x["layer"] }
    assert_equal %w[vale:a vale:b], r["selected"]
    assert_equal [[0, -2], [1, -2], [2, 0]], r["moved"].values_at("a", "b", "c").map { |x| x["at"] }, "both of them, and not the others"
    assert_equal r["painted"]["a"]["exits"], r["moved"]["a"]["exits"]
    assert_equal 1, r["asked"], "one room onto another: asked first"
    assert_equal r["moved"], r["kept"]
    assert_equal [["The Oak", "landmark", "vale:c"]], r["markers"]
    assert_equal 1, r["drawn"]
    assert_match(/do not lead exactly|Nothing to say|separate/, r["check"])
    assert_match(/Out of vale/, r["ways"])
    assert_match(/map of its own/, r["spaces"])
    assert_equal "1", r["floor"][0]
    assert_equal 5, r["floor"][1].size
    assert_operator r["undone"], :>=, 6
    assert_equal r["start"], r["end"], "all of it undone"
  end
end
