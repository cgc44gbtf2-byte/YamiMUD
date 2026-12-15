# frozen_string_literal: true

require_relative "support"
require "net/http"
require "open3"

# The Studio's Extraction tab and the room inspector's deposits panel in
# the real front end (studio.js in the harness).
class TestExtractionStudio < Minitest::Test
  include IntegrationHelpers

  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example worldkit rpg resources equipment extraction], "start_room" => "sanctum:hall", "strict_content" => true },
                                 "studio" => { "enabled" => true, "port" => 0 } }, {})
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def http(method, path, body = nil)
    net = Net::HTTP.new("127.0.0.1", @engine.studio.port)
    net.read_timeout = 60
    req = method == :get ? Net::HTTP::Get.new(path) : Net::HTTP::Post.new(path)
    req["Cookie"] = @cookie if @cookie
    if method == :post
      req["Content-Type"] = "application/json"
      req["X-CSRF-Token"] = @csrf.to_s
      req.body = JSON.generate(body || {})
    end
    res = net.request(req)
    data = JSON.parse(res.body) rescue res.body # rubocop:disable Style/RescueModifier
    if path == "/api/login" && res.code == "200"
      @cookie = res["set-cookie"].split(";").first
      @csrf = data["csrf"]
    end
    [res.code.to_i, data]
  end

  def ok(r)
    raise "#{r[0]}: #{r[1]}" unless r[0].between?(200, 299)

    r[1]
  end

  def login(name)
    @cookie = @csrf = nil
    ok(http(:post, "/api/login", { "account" => name, "password" => "secret123" }))
  end

  def front(steps)
    skip "Node.js is not installed" unless NODE
    env = { "STUDIO_BASE" => "http://127.0.0.1:#{@engine.studio.port}", "STUDIO_COOKIE" => @cookie.to_s, "STUDIO_CSRF" => @csrf.to_s }
    out, err, st = Open3.capture3(env, NODE, File.join(YamiMUD::ROOT, "test/studio_harness.js"), JSON.generate(steps),
                                  File.join(YamiMUD::ROOT, "public/studio/studio.js"))
    raise "harness failed: #{err}" unless st.success?

    r = JSON.parse(out)
    assert_empty r["errors"], "front-end errors"
    r
  end

  def step(r, name) = r["steps"].find { |x| x["name"] == name }

  def test_extraction_tab_and_room_deposits_in_the_real_front_end
    start_engine(@root, config) do |e|
      e.accounts.create("Ada", "secret123", role: "admin")
    end
    on_loop { @engine.extraction.withdraw("quarry_vein", 7, by: "test") }
    login("Ada")
    r = front([
                { "name" => "defs", "wait" => 800, "code" => "S.exView = 'definitions'; await viewExtraction();" },
                { "name" => "monitor", "wait" => 1200, "code" => "S.exView = 'monitor'; S.area = 'wilds'; await viewExtraction();" },
                { "name" => "sim", "wait" => 800, "code" => "S.exView = 'simulator'; await viewExtraction();" },
                { "name" => "admin", "wait" => 1200, "code" => "S.exView = 'admin'; await viewExtraction();" },
                { "name" => "room", "wait" => 1500, "code" => "S.area = 'wilds'; await selectRoom('wilds:quarry');" }
              ])
    d = step(r, "defs")["view"]
    assert_includes d, "Iron ore"
    assert_includes d, "Mining"
    assert_includes d, "steam_drill"
    m = step(r, "monitor")["view"]
    assert_includes m, "the rust-red vein"
    assert_includes m, "113/120", "the live amount"
    assert_includes step(r, "sim")["view"], "Nothing is extracted"
    assert_includes step(r, "admin")["view"], "clear effects"
    room = step(r, "room")
    inspector = room["inspector"] || room.to_s
    assert_includes inspector, "Resource deposits"
    assert_includes inspector, "the rust-red vein"
  end
end
