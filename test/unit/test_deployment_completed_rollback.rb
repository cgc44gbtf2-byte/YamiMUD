# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../deployment_support"

# (1.0.3) Rollbacks after a completed deployment, and deployments whose
# finalization was interrupted after their verification passed.
#
#   - A rollback past completed deployments puts their content and pins
#     back with the code (copy mode: the pack files; release mode: the
#     pins, since the files follow the link), or is refused with the
#     reason; it never leaves old code with new content or packs that
#     don't match their pins. Last known good follows it.
#   - Once last known good names a deployment it is complete: a crash
#     after that point is finished at the next start, never rolled back.
class TestDeploymentCompletedRollback < Minitest::Test
  include DeploymentSupport

  PACK = ->(name, word) { "command(\"#{name}ver\") { |ctx| ctx.reply(\"#{name} #{word}\") }\n" }

  def setup
    super
    @root = tmpdir
  end

  def teardown
    @engine&.shutdown! if @engine&.state == :running
    super
  end

  def boot(overrides)
    @cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root, overrides))
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
    @layout = @dep.layout
  end

  def restart
    @engine.shutdown!
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
  end

  def copy_mode
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    %w[alpha beta].each do |p|
      FileUtils.mkdir_p(File.join(@root, "content", p))
      File.write(File.join(@root, "content", p, "pack.rb"), PACK.(p, "old"))
    end
    boot("game" => { "content_packs" => %w[example alpha beta] })
    pin_all(File.join(@root, "content"))
  end

  # game.content_dir inside `current`: the content follows the link.
  def release_mode
    cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root))
    layout = YamiMUD::Deployment::Layout.new(cfg)
    layout.ensure_directories!
    base = build_release(layout.release_path("base"), version: YamiMUD::VERSION,
                                                      edit: { "content/alpha/pack.rb" => PACK.("alpha", "old"), "content/beta/pack.rb" => PACK.("beta", "old") })
    act = YamiMUD::Deployment::Activator.new(cfg, layout)
    act.register!("base", YamiMUD::Deployment::Activator.release_facts(base).merge("release_id" => "base", "baseline" => true))
    layout.activate!("base")
    boot("game" => { "content_packs" => %w[example alpha beta], "content_dir" => File.join(@root, "current", "content") })
    pin_all(File.join(@root, "current", "content"))
  end

  def pin_all(dir)
    names = %w[example alpha beta]
    YamiMUD::Content::Pinning.pin!(@cfg, names, names.to_h { |n| [n, File.join(dir, n)] })
  end

  def say(cmd)
    out = []
    sess = Struct.new(:account, :lines) do
      def send_line(l) = lines << YamiMUD::ANSI.strip(l.to_s)
      def character = nil
      def gmcp(*) = nil
    end.new(nil, out)
    c = @engine.commands.find(cmd) or return nil
    ctx = YamiMUD::Commands::Context.new(engine: @engine, session: sess, actor: YamiMUD::Character.new(id: "c-x", name: "X", account_name: "x"),
                                         command: c, verb: cmd, args: "")
    c.handler.call(ctx)
    out.join
  end

  # A completed deployment of alpha/beta at `word`.
  def deploy(name, word)
    pump_until(@engine, timeout: 30) { !@dep.operations.busy? && @dep.journal.current.nil? }
    src = build_release(File.join(@root, "src-#{name}"), version: YamiMUD::VERSION,
                                                         edit: { "content/alpha/pack.rb" => PACK.("alpha", word), "content/beta/pack.rb" => PACK.("beta", word) })
    id = @dep.fetch(local_source: src, ref: name, by: "admin")["release_id"]
    val = @dep.validate(release_id: id, by: "admin")
    assert val["ok"], val["errors"].inspect
    @dep.apply(by: "admin", release_id: id, approve_content_pins: true, approval: val["digest"])
    settle(@engine)
    pump_until(@engine, timeout: 20) { @dep.journal.current.nil? }
    h = @dep.history(limit: 1).first
    assert_equal "healthy", h["state"], h["steps"].map { |s| s["detail"] }.join("\n")
    pump_until(@engine, timeout: 30) { !@dep.operations.busy? }
    id
  end

  def pin(name) = YamiMUD::Content::Pinning.read_lock(@cfg).dig("packs", name)
  def digest(dir) = YamiMUD::Content::Pinning.digest(dir).first

  def test_a_rollback_after_completed_deployments_puts_copy_mode_content_and_pins_back
    copy_mode
    p2 = deploy("p2", "new")
    pins_p2 = YamiMUD::Content::Pinning.read_lock(@cfg)["packs"]
    p3 = deploy("p3", "newer")
    assert_equal "alpha newer", say("alphaver")
    assert_equal p3, @dep.activator.last_known_good["release_id"]
    res = @dep.rollback(by: "admin")
    assert_equal p2, res["to"]
    pump_until(@engine, timeout: 20) { @dep.journal.current.nil? }
    h = @dep.history(limit: 1).first
    assert_equal "rolled_back", h["state"], h["steps"].map { |s| s["detail"] }.join("\n")
    assert_equal PACK.("alpha", "new"), File.read(File.join(@root, "content", "alpha", "pack.rb")), "p2's files are back with p2's code"
    assert_equal PACK.("beta", "new"), File.read(File.join(@root, "content", "beta", "pack.rb"))
    assert_equal pins_p2.slice("alpha", "beta"), YamiMUD::Content::Pinning.read_lock(@cfg)["packs"].slice("alpha", "beta"), "and its pins"
    assert_equal p2, @dep.activator.last_known_good["release_id"], "last known good follows the rollback (p2 was verified)"
    assert_nil YamiMUD::Deployment::ContentState.read(@layout), "the rollback's own content transaction is committed"
    restart
    assert_equal "alpha new", say("alphaver"), "the restarted server loads p2's packs, and they match their pins"
    # undone once: the next rollback can't trace p2's content back to
    # anything (no completed deployment led to p2 from an earlier release
    # with a different content)
    refute Dir.glob(File.join(@root, "content", "*.deploy-*")).any?
  end

  def test_a_rollback_after_a_completed_deployment_puts_release_mode_pins_back
    release_mode
    p2 = deploy("p2", "new")
    assert_equal "alpha new", say("alphaver")
    assert_equal digest(File.join(@layout.release_path(p2), "content", "alpha")), pin("alpha")["sha256"]
    res = @dep.rollback(by: "admin")
    assert_equal "base", res["to"]
    pump_until(@engine, timeout: 20) { @dep.journal.current.nil? }
    assert_equal "rolled_back", @dep.history(limit: 1).first["state"]
    assert_equal "base", @layout.current_release_id
    %w[alpha beta].each do |n|
      assert_equal digest(File.join(@layout.release_path("base"), "content", n)), pin(n)["sha256"], "#{n}: pinned as base's content again"
    end
    assert_equal "base", @dep.activator.last_known_good["release_id"], "the baseline counts as verified"
    restart
    assert_equal "alpha old", say("alphaver"), "base's packs load: they match their pins"
  end

  # (1.1.5) An older release without a pack that the configuration names would
  # not start with it: it is not gone back to, and the server runs on.
  def test_a_rollback_to_a_release_without_a_configured_pack_is_refused
    release_mode
    p2 = deploy("p2", "new")
    FileUtils.rm_rf(File.join(@layout.release_path("base"), "content", "beta"))
    e = assert_raises(YamiMUD::ValidationError) { @dep.rollback(by: "admin") }
    assert_match(/base does not have the content packs beta and would not start.*game\.content_packs/, e.message)
    assert_equal p2, @layout.current_release_id
    assert_nil @dep.journal.current
    assert_equal "alpha new", say("alphaver")
    @cfg["game"]["content_packs"] = %w[example alpha]
    assert_equal "base", @dep.rollback(by: "admin")["to"]
  end

  def test_a_rollback_that_would_overwrite_edits_or_lacks_its_undo_record_is_refused
    copy_mode
    deploy("p2", "new")
    p3 = deploy("p3", "newer")
    # a builder edits alpha after p3 was deployed
    edited = PACK.("alpha", "edited by hand")
    File.write(File.join(@root, "content", "alpha", "pack.rb"), edited)
    err = assert_raises(YamiMUD::ValidationError) { @dep.rollback(by: "admin") }
    assert_match(/alpha was changed since it was deployed .*not overwritten/, err.message)
    assert_equal edited, File.read(File.join(@root, "content", "alpha", "pack.rb")), "the edit is untouched"
    assert_equal p3, @layout.current_release_id, "nothing moved"
    assert_equal "failed", @dep.history(limit: 1).first["state"]
    File.write(File.join(@root, "content", "alpha", "pack.rb"), PACK.("alpha", "newer"))
    # the undo record pruned (retention)
    rec = YamiMUD::Deployment::ContentState.committed_records(@layout).find { |d| d["id"] == @dep.history(limit: 5).find { |h| h.dig("target", "release_id") == p3 }["id"] }
    FileUtils.rm_rf(rec.dig("undo", "packs", "alpha"))
    err = assert_raises(YamiMUD::ValidationError) { @dep.rollback(by: "admin") }
    assert_match(/alpha: the files .* replaced are missing from its undo record/, err.message)
    assert_equal p3, @layout.current_release_id
    assert_equal PACK.("beta", "newer"), File.read(File.join(@root, "content", "beta", "pack.rb")), "no partial rollback"
  end

  # -- interrupted manual rollbacks (1.0.4) -------------------------------------

  # p2 then p3 deployed (copy mode); a rollback to p2 runs exactly as
  # System#rollback does, up to `stage`, then the process dies.
  def interrupted_rollback(stage)
    copy_mode
    p2 = deploy("p2", "new")
    p3 = deploy("p3", "newer")
    pins_p2 = nil
    lock = YamiMUD::Content::Pinning.read_lock(@cfg)["packs"]
    dep = "rb-test-#{stage}"
    @dep.journal.start_transaction!(id: dep, target: { "release_id" => p2 }, previous_release: p3, by: "admin", category: "rollback")
    plan = YamiMUD::Deployment::ContentUndo.plan(config: @cfg, layout: @layout, journal: @dep.journal, from: p3, to: p2)
    assert plan["ok"], plan["problems"].inspect
    ok, detail = YamiMUD::Deployment::ContentUndo.apply!(config: @cfg, layout: @layout, plan: plan, id: dep)
    assert ok, detail
    pins_p2 = YamiMUD::Content::Pinning.read_lock(@cfg)["packs"]
    case stage
    when :moved then @dep.activator.rollback!(p2, deployment: dep, reason: "test")
    when :moving # the activator recorded the move, the link hasn't moved yet
      @dep.activator.write_pointer!(@dep.activator.pointer.merge("state" => "rolling_back", "rollback_to" => p2))
    end
    @engine.instance_variable_set(:@state, :running)
    @engine.shutdown! # (a crash: the rollback's callback never ran)
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
    [p2, p3, dep, lock, pins_p2]
  end

  def test_a_rollback_interrupted_after_the_link_moved_keeps_its_content
    p2, p3, dep, _before, pins_p2 = interrupted_rollback(:moved)
    assert_equal p2, @layout.current_release_id
    assert_equal PACK.("alpha", "new"), File.read(File.join(@root, "content", "alpha", "pack.rb")), "p2's content stays with p2's code"
    assert_equal pins_p2, YamiMUD::Content::Pinning.read_lock(@cfg)["packs"], "and its pins"
    assert_equal "alpha new", say("alphaver")
    assert_nil YamiMUD::Deployment::ContentState.read(@layout), "the rollback's content transaction was committed, not reverted"
    assert_nil @dep.journal.current
    h = @dep.history(limit: 1).first
    assert_equal [dep, "rolled_back"], [h["id"], h["state"]]
    assert_match(/interrupted after the link moved, completed at start/, h["steps"].last["detail"])
    assert_equal p2, @dep.activator.last_known_good["release_id"], "last known good follows it"
    rb = YamiMUD::Deployment::ContentState.committed_records(@layout).find { |d| d["id"] == dep }
    assert_equal "rollback", rb["kind"]
    # what it undid is never undone twice, even if the marks were lost (a
    # crash between its commit and marking them): its own record names them
    p3_rec = YamiMUD::Deployment::ContentState.committed_records(@layout).find { |d| Array(rb["undoes"]).include?(d["id"]) }
    File.write(p3_rec["_path"], JSON.generate(p3_rec.except("_path", "undone_by", "undone_at")))
    again = YamiMUD::Deployment::ContentUndo.plan(config: @cfg, layout: @layout, journal: @dep.journal, from: p3, to: p2)
    assert again["ok"], again["problems"].inspect
    assert_empty again["steps"]
  end

  def test_a_rollback_interrupted_while_the_link_was_moving_is_completed
    p2, = interrupted_rollback(:moving)
    assert_equal p2, @layout.current_release_id, "the move the activator recorded was completed first"
    assert_equal PACK.("alpha", "new"), File.read(File.join(@root, "content", "alpha", "pack.rb"))
    assert_equal "rolled_back", @dep.history(limit: 1).first["state"]
    assert_equal "alpha new", say("alphaver")
  end

  def test_a_rollback_interrupted_before_the_link_moved_is_undone
    _p2, p3, dep, before, = interrupted_rollback(:staged)
    assert_equal p3, @layout.current_release_id
    assert_equal PACK.("alpha", "newer"), File.read(File.join(@root, "content", "alpha", "pack.rb")), "p3's content is back with p3's code"
    assert_equal before, YamiMUD::Content::Pinning.read_lock(@cfg)["packs"], "and its pins"
    assert_equal "alpha newer", say("alphaver")
    h = @dep.history(limit: 1).first
    assert_equal [dep, "failed"], [h["id"], h["state"]]
    assert_match(/interrupted before the link moved; nothing changed/, h["steps"].last["detail"])
    assert_equal p3, @dep.activator.last_known_good["release_id"]
    # and the undo records it would have used are still there: the rollback can be done again
    res = @dep.rollback(by: "admin")
    pump_until(@engine, timeout: 20) { @dep.journal.current.nil? }
    assert_equal "rolled_back", @dep.history(limit: 1).first["state"], res.inspect
    assert_equal PACK.("alpha", "new"), File.read(File.join(@root, "content", "alpha", "pack.rb"))
  end

  def test_a_rollback_interrupted_with_the_link_elsewhere_stops_for_an_administrator
    copy_mode
    p2 = deploy("p2", "new")
    p3 = deploy("p3", "newer")
    dep = "rb-test-elsewhere"
    @dep.journal.start_transaction!(id: dep, target: { "release_id" => p2 }, previous_release: p3, by: "admin", category: "rollback")
    plan = YamiMUD::Deployment::ContentUndo.plan(config: @cfg, layout: @layout, journal: @dep.journal, from: p3, to: p2)
    YamiMUD::Deployment::ContentUndo.apply!(config: @cfg, layout: @layout, plan: plan, id: dep)
    FileUtils.rm_f(@layout.current_link) # (neither release: someone moved it)
    @engine.instance_variable_set(:@state, :running)
    @engine.shutdown!
    err = assert_raises(YamiMUD::Deployment::Migration::Blocked) { YamiMUD::Engine.new(@cfg).boot! }
    assert_match(/rollback #{dep} .* was interrupted with current at \(none\): an administrator must check/, err.message)
    @engine = nil
  end

  # -- the server waits for the supervisor to finish (1.0.4) -----------------------

  # Under a supervisor, last known good naming the deployment is the
  # supervisor's commit point, not the end of its work: the server keeps
  # the journal "confirming" until the supervisor has also committed the
  # content (and marked the record complete), so the journal never says
  # healthy while the deployment's content transaction is still open.
  def test_the_server_finalizes_only_after_the_supervisor_finished
    copy_mode
    @dep.define_singleton_method(:activation_mode) { "supervisor" }
    dep = "dep-wait"
    @dep.journal.start_transaction!(id: dep, target: { "release_id" => nil }, previous_release: nil, by: "admin", category: "content")
    @dep.journal.transition!("verifying")
    YamiMUD::Deployment::ContentState.write!(@layout, { "id" => dep, "state" => "applied", "mode" => "copy", "packs" => [],
                                                        "content_dir" => File.join(@root, "content"), "kind" => "deployment" })
    @dep.send(:verification_done, "healthy", { "checks" => [] })
    assert_equal "confirming", @dep.journal.current["state"]
    act = @dep.activator
    act.record_last_known_good!(release_id: nil, version: YamiMUD::VERSION, commit: nil, schema: YamiMUD::Migrator::CURRENT, deployment: dep)
    pump_for(1.5)
    assert_equal "confirming", @dep.journal.current&.dig("state"), "the commit point alone is not the end of the supervisor's work"
    assert act.mark_completed!(dep)
    pump_for(1.5)
    assert_equal "confirming", @dep.journal.current&.dig("state"), "nor a completion mark while the content transaction is still open"
    YamiMUD::Deployment::ContentState.commit!(@layout)
    pump_until(@engine, timeout: 10) { @dep.journal.current.nil? }
    h = @dep.history(limit: 1).first
    assert_equal [dep, "healthy"], [h["id"], h["state"]]
    assert_match(/confirmed by the supervisor/, h["steps"].last["detail"])
    # a restart while the supervisor is still finishing waits the same way
    @dep.journal.start_transaction!(id: "dep-wait2", target: { "release_id" => nil }, previous_release: nil, by: "admin", category: "content")
    @dep.journal.transition!("confirming")
    act.record_last_known_good!(release_id: nil, version: YamiMUD::VERSION, commit: nil, schema: YamiMUD::Migrator::CURRENT, deployment: "dep-wait2")
    assert_equal "confirming", @dep.send(:finish_confirmed!, @dep.journal.current)
    pump_for(1.5)
    assert_equal "confirming", @dep.journal.current&.dig("state")
    act.mark_completed!("dep-wait2")
    pump_until(@engine, timeout: 10) { @dep.journal.current.nil? }
    assert_equal "healthy", @dep.history(limit: 1).first["state"]
  end

  def pump_for(seconds)
    t = Time.now + seconds
    pump_until(@engine, timeout: seconds + 5) { Time.now > t }
  end

  # Verification passed and last known good was recorded; the process died
  # before its content commit and journal finalization. The next start
  # finishes the deployment: it is never rolled back, re-verified, or
  # recorded as failed.
  def test_an_interrupted_finalization_is_finished_at_start_not_rolled_back
    copy_mode
    deploy("p2", "new")
    pump_until(@engine, timeout: 30) { !@dep.operations.busy? }
    src = build_release(File.join(@root, "src-p3"), version: YamiMUD::VERSION,
                                                    edit: { "content/alpha/pack.rb" => PACK.("alpha", "newer"), "content/beta/pack.rb" => PACK.("beta", "newer") })
    id = @dep.fetch(local_source: src, ref: "p3", by: "admin")["release_id"]
    val = @dep.validate(release_id: id, by: "admin")
    stopped = false
    # the crash: right after the commit point (last known good), nothing after it runs
    @dep.define_singleton_method(:healthy_done) do |j, _report, confirmed:|
      ident = @health.running_identity
      @activator.record_last_known_good!(release_id: j.dig("target", "release_id"), version: ident["version"], commit: nil,
                                         schema: ident["schema"], deployment: j["id"])
      stopped = true
    end
    @dep.apply(by: "admin", release_id: id, approve_content_pins: true, approval: val["digest"])
    settle(@engine)
    pump_until(@engine, timeout: 20) { stopped }
    j = @dep.journal.current
    assert_equal "verifying", j["state"]
    assert_equal "applied", YamiMUD::Deployment::ContentState.read(@layout)["state"]
    @engine.instance_variable_set(:@state, :running)
    @engine.shutdown! # (a crash: nothing else finalized)
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
    assert_nil @dep.journal.current
    h = @dep.history(limit: 1).first
    assert_equal "healthy", h["state"], h["steps"].map { |s| s["detail"] }.join("\n")
    assert_match(/finalization was interrupted and was completed at start/, h["steps"].last["detail"])
    assert_equal id, @layout.current_release_id, "the verified release stays"
    assert_equal id, @dep.activator.last_known_good["release_id"]
    assert_nil YamiMUD::Deployment::ContentState.read(@layout), "its content transaction was committed, not reverted"
    assert_equal "committed", JSON.parse(File.read(File.join(@layout.content_tx_dir, j["id"], "record.json")))["state"]
    assert_equal "alpha newer", say("alphaver")
    assert_equal 0, @dep.attempts["failed"].to_i, "never counted as a failure"
  end
end
