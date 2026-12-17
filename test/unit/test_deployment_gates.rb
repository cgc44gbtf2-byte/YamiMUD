# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../deployment_support"

# (1.0.3) The two gates in front of a deployment:
#
#   - candidate isolation: "required" refuses to run candidates unless the
#     whole configured isolation (filesystem jail and, when configured, the
#     network restriction) can be established, and a validation only
#     counts for an apply if it ran under the isolation required now;
#   - CI: wherever CI is required (automatic deployments, and manual ones
#     with deployment.ci.require_for_manual), a missing, failed,
#     unavailable, incomplete or mismatched CI record is never a pass;
#     check runs (every page) and commit statuses both count.
class TestDeploymentGates < Minitest::Test
  include DeploymentSupport

  S = YamiMUD::Deployment::Sandbox
  SHA = "abc1234#{'0' * 33}".freeze

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def teardown
    @engine&.shutdown! if @engine&.state == :running
    super
  end

  def boot(extra = {})
    @cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root, extra))
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
    @layout = @dep.layout
  end

  def with_abi(n)
    k = YamiMUD::Security::Landlock.singleton_class
    k.alias_method(:__real_abi, :abi)
    k.define_method(:abi) { n }
    yield
  ensure
    k.alias_method(:abi, :__real_abi)
    k.remove_method(:__real_abi)
  end

  def staged(name)
    @dep.fetch(local_source: build_release(File.join(@root, "src-#{name}"), version: "1.0.9"), ref: name, by: "admin")["release_id"]
  end

  # -- isolation ----------------------------------------------------------------

  def test_required_isolation_refuses_when_the_configured_network_restriction_is_impossible
    iso = with_abi(3) { S.isolation("required", deny_network: true) }
    refute iso["ok"], "a jail without the configured network restriction is not the required isolation"
    assert_equal ["network restriction"], iso["required_missing"]
    assert_match(/required isolation can't be established \(missing: network restriction\)/, iso["limitations"].join)
    assert with_abi(3) { S.isolation("required", deny_network: false) }["ok"], "network allowed by configuration: the jail is enough"
    assert with_abi(3) { S.isolation("automatic", deny_network: true) }["ok"], "automatic runs, and reports the limitation"
    assert with_abi(4) { S.isolation("required", deny_network: true) }["ok"]
    err = assert_raises(S::IsolationUnavailable) do
      with_abi(3) do
        S.run([RbConfig.ruby, "-e", "exit 0"], chdir: @root, timeout: 10, jail: { @root => :write },
                                              isolation: S.isolation("required", deny_network: true))
      end
    end
    assert_match(/network restriction/, err.message)

    boot("deployment" => { "validation" => { "isolation" => "required" } })
    id = staged("r1")
    res = with_abi(3) { @dep.validate(release_id: id, by: "admin") }
    refute res["ok"]
    chk = res["checks"].find { |c| c["name"] == "candidate_isolation" }
    refute chk["ok"]
    assert_match(/required isolation unavailable, candidate code not run.*missing: network restriction/, chk["detail"])
    refute(res["checks"].any? { |c| c["name"] == "candidate_config" }, "no candidate code ran")
    assert_match(/not run/, res["checks"].find { |c| c["name"] == "automated_tests" }["detail"])
  end

  def test_only_a_validation_under_the_required_isolation_counts_for_an_apply
    boot
    id = staged("r2")
    res = with_abi(0) { @dep.validate(release_id: id, by: "admin") } # (automatic, no Landlock: ran unisolated)
    assert res["ok"], res["errors"].inspect
    assert_equal "none", res.dig("isolation", "level")
    @cfg.data["deployment"]["validation"] = { "isolation" => "required" }
    err = assert_raises(YamiMUD::ValidationError) { @dep.apply(by: "admin", release_id: id, skip_exec: true) }
    assert_match(/was not validated under the required candidate isolation \(none, policy automatic\): validate it again/, err.message)
    skip "Landlock (ABI 4+) is not available on this kernel" unless YamiMUD::Security::Landlock.abi >= 4

    res = @dep.validate(release_id: id, by: "admin")
    assert res["ok"], res["errors"].inspect
    assert_equal "required", res.dig("isolation", "policy")
    @dep.send(:approved_release!, id, nil, by: "admin") # (accepted now)
  end

  # -- CI -------------------------------------------------------------------------

  def client(routes)
    cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root))
    YamiMUD::Deployment::GitHubClient.new(cfg, transport: lambda do |_m, url, _h, _b|
      key = routes.keys.find { |k| url.include?(k) }
      key ? [200, {}, JSON.generate(routes[key])] : [404, {}, "{}"]
    end)
  end

  def run_(name, conclusion = "success") = { "name" => name, "status" => "completed", "conclusion" => conclusion }

  def test_ci_counts_every_page_of_check_runs_and_commit_statuses_and_fails_closed
    green = { "/status" => { "state" => "success", "total_count" => 0, "statuses" => [] } }
    page1 = { "total_count" => 101, "check_runs" => Array.new(100) { |i| run_("unit-#{i}") } }
    page2 = { "total_count" => 101, "check_runs" => [run_("integration", "failure")] }
    c = client(green.merge("&page=1" => page1, "&page=2" => page2))
    res = c.ci_status(SHA)
    refute res["ok"], "a failure on the second page is a failure"
    assert_match(/check\(s\) not passed: integration/, res["detail"])

    huge = { "total_count" => 5000, "check_runs" => Array.new(100) { |i| run_("unit-#{i}") } }
    res = client(green.merge("check-runs" => huge)).ci_status(SHA)
    refute res["ok"]
    assert_match(/more CI results than can be read/, res["detail"])

    runs_ok = { "total_count" => 1, "check_runs" => [run_("unit")] }
    st = ->(state) { { "state" => state, "total_count" => 1, "statuses" => [{ "context" => "ci/jenkins", "state" => state }] } }
    refute client("check-runs" => runs_ok, "/status" => st.("failure")).ci_status(SHA)["ok"], "a failing commit status fails CI"
    pending = client("check-runs" => runs_ok, "/status" => st.("pending")).ci_status(SHA)
    refute pending["ok"], "a pending status has not passed"
    assert_match(%r{ci/jenkins}, pending["detail"])
    assert client("check-runs" => runs_ok, "/status" => st.("success")).ci_status(SHA)["ok"]
    only_status = client("check-runs" => { "total_count" => 0, "check_runs" => [] }, "/status" => st.("success"))
    assert only_status.ci_status(SHA, required: ["ci/jenkins"])["ok"], "a required context can be a commit status"
    refute only_status.ci_status(SHA, required: ["ci/jenkins", "unit"])["ok"]
    refute client("check-runs" => { "total_count" => 0, "check_runs" => [] }).ci_status(SHA)["ok"], "nothing reported is not a pass"
  end

  def write_meta(id, changes)
    path = File.join(@layout.staging_dir, "#{id}.meta.json")
    File.write(path, JSON.generate(JSON.parse(File.read(path)).merge(changes)))
  end

  def test_required_ci_is_enforced_when_it_is_missing_failed_or_for_another_commit
    boot("deployment" => { "ci" => { "require_for_manual" => true } })
    id = staged("c1")
    assert @dep.validate(release_id: id, by: "admin")["ok"]
    err = assert_raises(YamiMUD::ValidationError) { @dep.apply(by: "admin", release_id: id, skip_exec: true) }
    assert_match(/CI has not passed for #{id}: it has no commit to check \(local source\)\. deployment.ci.require_for_manual is on/, err.message)
    write_meta(id, "source" => "github", "commit" => SHA, "ci" => nil)
    err = assert_raises(YamiMUD::ValidationError) { @dep.send(:approved_release!, id, nil, by: "admin") }
    assert_match(/no CI status was recorded/, err.message)
    write_meta(id, "ci" => { "ok" => true, "detail" => "1 check(s) passed", "commit" => "f" * 40 })
    err = assert_raises(YamiMUD::ValidationError) { @dep.send(:approved_release!, id, nil, by: "admin") }
    assert_match(/recorded is for another commit/, err.message)
    write_meta(id, "ci" => { "ok" => false, "detail" => "check(s) not passed: unit", "commit" => SHA })
    err = assert_raises(YamiMUD::ValidationError) { @dep.send(:approved_release!, id, nil, by: "admin") }
    assert_match(/check\(s\) not passed: unit/, err.message)
    write_meta(id, "ci" => { "ok" => true, "detail" => "1 check(s) passed", "commit" => SHA })
    @dep.send(:approved_release!, id, nil, by: "admin")

    # automatic deployments (and their scheduled apply) need passing CI
    # even when manual ones don't
    @cfg.data["deployment"]["ci"]["require_for_manual"] = false
    write_meta(id, "ci" => { "ok" => false, "detail" => "check(s) not passed: unit", "commit" => SHA })
    @dep.send(:approved_release!, id, nil, by: "admin")
    %w[auto scheduled:auto].each do |by|
      err = assert_raises(YamiMUD::ValidationError) { @dep.send(:approved_release!, id, nil, by: by) }
      assert_match(/deployment.ci.require_for_automatic is on/, err.message)
    end
    err = assert_raises(YamiMUD::ValidationError) { @dep.schedule(delay_seconds: 60, by: "auto", release_id: id) }
    assert_match(/CI has not passed/, err.message)
    assert_nil @dep.instance_variable_get(:@scheduled)
  end
end
