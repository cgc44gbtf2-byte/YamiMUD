# frozen_string_literal: true

require_relative "support"
require_relative "../deployment_support"
require "net/http"
require "open3"

# The Studio's Updates & Deployment view (the real studio.js in the
# harness): long work runs as background operations the view follows to
# the end, validation can record a test exception, and Apply sends the
# approval of the exact validated tree (its digest).
class TestDeploymentStudio < Minitest::Test
  include IntegrationHelpers
  include DeploymentSupport

  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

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
    data = JSON.parse(res.body) rescue res.body # rubocop:disable Style/RescueModifier
    if path == "/api/login" && res.code == "200"
      @cookie = res["set-cookie"].split(";").first
      @csrf = data["csrf"]
    end
    [res.code.to_i, data]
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

  # Clicks a button in the view, then waits (up to 60s) for `text` in it.
  def click_until(label, text, before: "")
    <<~JS
      S.tab = "deployment"; await viewDeployment(); #{before}
      findNode($("view"), (n) => n.tagName === "button" && n.textContent.trim() === #{label.to_json}).click();
      for (let i = 0; i < 600 && !$("view").textContent.includes(#{text.to_json}); i++) await new Promise((r) => setTimeout(r, 100));
    JS
  end

  def test_the_view_follows_operations_and_binds_apply_to_the_validated_digest
    src = build_release(File.join(@root, "src"), version: "1.0.1")
    tar = tar_dir(src, wrapper: "acme-YamiMUD-abc1234")
    cfg = deployment_config(@root, { "studio" => { "enabled" => true, "port" => 0 } })
    start_engine(@root, cfg) do |e|
      e.accounts.create("Ada", "secret123", role: "admin")
      transport = github_transport(tarball: tar, tag: "v1.0.1", commit: "abc1234#{'0' * 33}")
      e.deployment.instance_variable_set(:@client, YamiMUD::Deployment::GitHubClient.new(e.config, layout: e.deployment.layout, transport: transport))
    end
    assert_equal 200, http(:post, "/api/login", { "account" => "Ada", "password" => "secret123" })[0]

    skip_tests = <<~JS
      findNode($("view"), (n) => n.attributes["aria-label"] === "Skip the automated tests").checked = true;
      findNode($("view"), (n) => n.attributes["aria-label"] === "Test exception reason").value = "ran in CI build 77";
    JS
    r = front([
                { "name" => "view", "code" => "S.tab = 'deployment'; await viewDeployment();" },
                { "name" => "check", "code" => click_until("Check GitHub", "Available Update") },
                { "name" => "stage", "code" => click_until("Stage Update", "Staged Release: v1.0.1") },
                { "name" => "validate", "code" => click_until("Validate Staged", "Validation: PASSED", before: skip_tests) },
                { "name" => "apply", "wait" => 1500, "code" => click_until("Apply", "Active Deployment Progress") }
              ])
    v = step(r, "view")["view"]
    assert_includes v, "Activation"
    assert_includes v, "in_process"
    assert_includes v, "Failed attempts"
    %w[Transactions\ &\ Recovery Candidate\ isolation Pending\ recovery Heartbeat Migration Backup\ verification].each { |t| assert_includes v, t }
    assert_includes step(r, "check")["view"], "Available Update"
    assert(step(r, "check")["requests"].any? { |q| q["path"].start_with?("/api/deployment/operation?id=") }, "the view followed the operation")
    assert_includes step(r, "stage")["view"], "Staged Release: v1.0.1"
    val = step(r, "validate")
    assert_includes val["view"], "Validation: PASSED"
    sent = val["requests"].find { |q| q["path"] == "/api/deployment/validate" }
    assert_equal({ "run_tests" => false, "test_exception" => "ran in CI build 77" }, sent["body"])
    assert_includes val["view"], "tests", "the checks are listed"

    digest = @engine.deployment.pipeline.validation_for("v1.0.1")["digest"]
    applied = step(r, "apply")["requests"].find { |q| q["path"] == "/api/deployment/apply" }
    assert_equal digest, applied["body"]["approval"], "Apply approves exactly the validated tree"
    assert_equal false, applied["body"]["approve_content_pins"]
    assert_equal "v1.0.1", @engine.deployment.journal.current.dig("target", "release_id")
  end
end
