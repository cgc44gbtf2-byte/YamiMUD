# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../deployment_support"

# Content deployments across several packs, all or nothing
# (docs/DEPLOYMENT.md#content-updates): staged and validated together,
# reloaded in load order, every changed pack restored if one fails, pins
# approved and written with the swap, conflicts refused.
class TestDeploymentContent < Minitest::Test
  include DeploymentSupport

  PACK = ->(name, word) { "command(\"#{name}ver\") { |ctx| ctx.reply(\"#{name} #{word}\") }\n" }

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    %w[alpha beta].each do |p|
      FileUtils.mkdir_p(File.join(@root, "content", p))
      File.write(File.join(@root, "content", p, "pack.rb"), PACK.(p, "old"))
    end
    @cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root, "game" => { "content_packs" => %w[example alpha beta] }))
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
  end

  def teardown
    YamiMUD::Faults.clear!
    @engine&.shutdown!
    super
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

  def content_release(name, alpha: "new", beta: "new", edit: {})
    files = { "content/alpha/pack.rb" => PACK.("alpha", alpha), "content/beta/pack.rb" => PACK.("beta", beta) }.merge(edit)
    id = @dep.fetch(local_source: build_release(File.join(@root, "src-#{name}"), version: YamiMUD::VERSION, edit: files), ref: name, by: "admin")["release_id"]
    res = @dep.validate(release_id: id, by: "admin")
    assert res["ok"], res["errors"].inspect
    id
  end

  def test_a_multi_pack_update_reloads_every_pack_or_none
    id = content_release("c1")
    assert_equal "content", @dep.diff(release_id: id).dig("classification", "category")
    YamiMUD::Faults.inject(:content_transaction) { |pack:| raise YamiMUD::ContentError, "beta exploded (injected)" if pack == "beta" }
    @dep.apply(by: "admin", release_id: id)
    settle(@engine)
    assert_match(/rolled back \(restored alpha\): beta exploded/, detail_of(outcome(@engine)))
    YamiMUD::Faults.clear!
    assert_equal "alpha old", say("alphaver"), "alpha, already reloaded, is back to its previous version"
    assert_equal "beta old", say("betaver")
    assert_equal PACK.("alpha", "old"), File.read(File.join(@root, "content", "alpha", "pack.rb")), "the files are back"
    refute Dir.glob(File.join(@root, "content", "*.deploy-*")).any?
    assert_nil @dep.layout.current_release_id, "the release link is back too"
    assert_equal "failed", @dep.history(limit: 1).first["state"]
    @dep.reset_attempts!

    id = content_release("c2")
    @dep.apply(by: "admin", release_id: id)
    settle(@engine)
    assert_equal %w[alpha beta], @dep.journal.current&.dig("content", "reloaded"), detail_of(outcome(@engine))
    assert_equal "applied", YamiMUD::Deployment::ContentState.read(@dep.layout)["state"], "rollback material kept until verified"
    assert_equal "alpha new", say("alphaver")
    assert_equal "beta new", say("betaver")
    pump_until(@engine, timeout: 15) { @dep.journal.current.nil? }
    h = @dep.history(limit: 1).first
    assert_equal "healthy", h["state"], h["steps"].map { |x| x["detail"] }.join("\n")
    assert_equal id, @dep.activator.last_known_good["release_id"], "content updates record the release whose content runs"
    assert_nil YamiMUD::Deployment::ContentState.read(@dep.layout), "committed after the whole window"
  end

  def test_pins_need_approval_and_move_with_the_update
    dirs = %w[example alpha beta].to_h { |n| [n, File.join(@root, "content", n)] }
    YamiMUD::Content::Pinning.pin!(@cfg, dirs.keys, dirs)
    id = content_release("p1")
    err = assert_raises(YamiMUD::ValidationError) { @dep.apply(by: "admin", release_id: id) }
    assert_match(/content pinning is enforced: approve the new digests of alpha, beta/, err.message)
    before = File.read(YamiMUD::Content::Pinning.lock_path(@cfg))
    err = assert_raises(YamiMUD::ValidationError) { @dep.apply(by: "admin", release_id: id, approve_content_pins: true) }
    assert_match(/bound to one validated release/, err.message, "a pin approval names the exact release")
    err = assert_raises(YamiMUD::ValidationError) { @dep.apply(by: "admin", release_id: id, approve_content_pins: true, approval: "f" * 64) }
    assert_match(/approval was given for ffffffffffff/, err.message)
    digest = @dep.pipeline.validation_for(id)["digest"]
    YamiMUD::Faults.inject(:content_transaction) { |pack:| raise YamiMUD::ContentError, "boom" if pack == "beta" }
    @dep.apply(by: "admin", release_id: id, approve_content_pins: true, approval: digest)
    settle(@engine)
    assert_equal "failed", outcome(@engine)["state"]
    YamiMUD::Faults.clear!
    assert_equal before, File.read(YamiMUD::Content::Pinning.lock_path(@cfg)), "a failed update puts the pins back"
    assert_equal "alpha old", say("alphaver")
    @dep.reset_attempts!
    id = content_release("p2")
    digest = @dep.pipeline.validation_for(id)["digest"]
    @dep.apply(by: "admin", release_id: id, approve_content_pins: true, approval: digest)
    settle(@engine)
    lock = YamiMUD::Content::Pinning.read_lock(@cfg)
    assert_equal YamiMUD::Content::Pinning.digest(File.join(@root, "content", "alpha")).first, lock.dig("packs", "alpha", "sha256")
    assert_equal "#{id}@#{digest[0, 12]}", lock.dig("packs", "alpha", "approved_for"), "bound to the validated release"
    assert_equal "alpha new", say("alphaver"), "pinning still enforced, now for the approved digest"
  end

  def test_conflicts_are_refused_instead_of_resolved_silently
    # a configured pack the release removes
    files = { "content/alpha/pack.rb" => PACK.("alpha", "new") }
    src = build_release(File.join(@root, "src-rm"), version: YamiMUD::VERSION, edit: files)
    FileUtils.cp_r(File.join(@root, "content", "beta"), File.join(src, "content")) # same beta
    id = @dep.fetch(local_source: src, ref: "rm", by: "admin")["release_id"]
    FileUtils.rm_rf(File.join(@dep.layout.staged_path(id), "content", "beta"))
    meta = @dep.pipeline.staged_meta(id)
    meta["classification"]["pack_changes"] = YamiMUD::Deployment::Classifier.pack_changes(File.join(@root, "content"), @dep.layout.staged_path(id), %w[example alpha beta])
    t = YamiMUD::Content::Transaction.new(@engine, new_root: @dep.layout.staged_path(id), changes: meta.dig("classification", "pack_changes"))
    assert_match(/removes configured pack\(s\) beta/, t.conflicts.join)
    # unpublished Studio drafts while seed areas change
    seeded = content_release("seed", edit: { "content/alpha/world/a.json" => JSON.generate({ "format" => 2, "key" => "alphaland", "name" => "Alphaland", "builders" => [],
                                                                                                    "reset_interval" => 0, "flags" => [], "props" => {}, "prototypes" => [], "resets" => [],
                                                                                                    "rooms" => [{ "kind" => "room", "id" => "alphaland:a", "name" => "A", "description" => "A room.",
                                                                                                                  "keywords" => [], "flags" => [], "props" => {}, "exits" => [] }] }) })
    @engine.workspace.define_singleton_method(:draft_count) { 1 }
    err = assert_raises(YamiMUD::ValidationError) { @dep.apply(by: "admin", release_id: seeded) }
    assert_match(/Studio has unpublished drafts and alpha change seed areas/, err.message)
    # a pack the release adds is reported, never loaded behind the configuration's back
    t2 = YamiMUD::Content::Transaction.new(@engine, new_root: @root, changes: { "added" => ["gamma"], "changed" => [] })
    assert_equal ["gamma"], t2.report["added_not_loaded"]
  end
end
