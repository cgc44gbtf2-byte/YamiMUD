# frozen_string_literal: true

require "net/http"
require "open3"

# Shared by the Studio front-end tests (test_studio_workspace.rb,
# test_studio_hardening.rb): a real server over HTTP and the real front end
# under Node (test/studio_harness.js).
module StudioFrontHelpers
  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }
  PACKS = %w[example worldkit rpg resources equipment economy territory property extraction].freeze

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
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
    @last = res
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

  def boot_studio(packs = PACKS)
    cfg = YamiMUD::Config.deep_merge({ "game" => { "content_packs" => packs, "start_room" => "sanctum:hall", "strict_content" => false },
                                       "studio" => { "enabled" => true, "port" => 0 } }, {})
    start_engine(@root, cfg) do |e|
      e.accounts.create("Owner", "secret123", role: "owner")
      e.accounts.create("Bob", "secret123", role: "builder")
    end
  end

  def front(steps, errors_ok: false)
    skip "Node.js is not installed" unless NODE
    env = { "STUDIO_BASE" => "http://127.0.0.1:#{@engine.studio.port}", "STUDIO_COOKIE" => @cookie.to_s, "STUDIO_CSRF" => @csrf.to_s }
    out, err, st = Open3.capture3(env, NODE, File.join(YamiMUD::ROOT, "test/studio_harness.js"), JSON.generate(steps),
                                  File.join(YamiMUD::ROOT, "public/studio/studio.js"), chdir: YamiMUD::ROOT)
    raise "harness failed: #{err}" unless st.success?

    r = JSON.parse(out)
    assert_empty r["errors"], "front-end errors" unless errors_ok
    r
  end

  def step(r, name) = r["steps"].find { |x| x["name"] == name }
  def field(list, name) = list.find { |f| f["name"] == name }

end
