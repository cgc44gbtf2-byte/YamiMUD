# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../deployment_support"

# Releases from this machine (1.1.0, docs/DEPLOYMENT.md#local-releases):
# ZIP, TAR and directories, what is refused in each, the approved
# directories and nothing outside them, checksums, names, permissions; and
# that none of it touches a network.
class TestLocalImport < Minitest::Test
  include DeploymentSupport

  Archive = YamiMUD::Deployment::Archive

  def setup
    super
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def teardown
    @engine&.shutdown!
    super
  end

  # (zlib 1.2.11 raises when one that was never used is closed)
  def deflated(body)
    z = Zlib::Deflate.new(9, -Zlib::MAX_WBITS)
    z.deflate(body, Zlib::FINISH)
  ensure
    z&.close
  end

  # A ZIP, byte by byte. files: {name => content | {content:, mode:, method:,
  # flags:, crc:, size:, local_name:}}
  def zip(files, comment: "", tail: "")
    out = "".b
    dir = "".b
    files.each do |name, spec|
      spec = { content: spec } unless spec.is_a?(Hash)
      body = spec[:content].to_s.b
      method = spec[:method] || 8
      packed = method == 8 ? deflated(body) : body
      crc = spec[:crc] || Zlib.crc32(body)
      size = spec[:size] || body.bytesize
      at = spec[:at] || out.bytesize
      local = (spec[:local_name] || name).b
      out << ["PK\x03\x04", 20, spec[:flags] || 0, method, 0, 0, crc, packed.bytesize, size, local.bytesize, 0].pack("a4vvvvvVVVvv") << local << packed unless spec[:at]
      dir << ["PK\x01\x02", (3 << 8) | 20, 20, spec[:flags] || 0, method, 0, 0, crc, packed.bytesize, size, name.bytesize, 0, 0, 0, 0,
              (spec[:mode] || 0o100644) << 16, at].pack("a4vvvvvvVVVvvvvvVV") << name.b
    end
    start = out.bytesize
    out << dir << ["PK\x05\x06", 0, 0, files.size, files.size, dir.bytesize, start, comment.bytesize].pack("a4vvvvVVv") << comment << tail
  end

  def write(name, bytes)
    path = File.join(@root, name)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, bytes)
    path
  end

  def extract(path, limits = {})
    dest = File.join(@root, "out-#{SecureRandom.hex(3)}")
    [Archive.new(limits).extract!(path, dest), dest]
  end

  def assert_refused(pattern, bytes, limits = {})
    before = Dir.glob(File.join(@root, "out-*"))
    err = assert_raises(YamiMUD::ValidationError) { extract(write("bad.zip", bytes), limits) }
    assert_match(pattern, err.message)
    assert_equal before, Dir.glob(File.join(@root, "out-*")), "nothing is left behind"
  end

  # -- archives ------------------------------------------------------------------------------------

  def test_a_zip_is_extracted_as_a_tarball_is
    big = Random.new(1).bytes(300_000)
    res, dest = extract(write("r.zip", zip({ "YamiMUD/" => { content: "", method: 0, mode: 0o040755 }, "YamiMUD/bin/yamimud" => { content: "#!ruby\n", mode: 0o100755 },
                                             "YamiMUD/lib/a.rb" => "x = 1\n" * 500, "YamiMUD/big.bin" => { content: big, method: 0 },
                                             "YamiMUD/leeg.txt" => "" }, comment: "a comment")))
    assert_equal 4, res["files"]
    assert_equal "YamiMUD", res["wrapper"]
    assert_equal "x = 1\n" * 500, File.read(File.join(dest, "lib/a.rb"))
    assert_equal big, File.binread(File.join(dest, "big.bin"))
    assert_equal "", File.read(File.join(dest, "leeg.txt"))
    assert File.executable?(File.join(dest, "bin/yamimud"))
    refute File.executable?(File.join(dest, "lib/a.rb"))
  end

  def test_an_uncompressed_tar
    tar = Zlib::GzipReader.new(StringIO.new(tar_gz({ "bin/yamimud" => "#!ruby\n", "lib/a.rb" => "x = 1\n" }))).read
    _, dest = extract(write("r.tar", tar))
    assert_equal "x = 1\n", File.read(File.join(dest, "lib/a.rb"))
    err = assert_raises(YamiMUD::ValidationError) { extract(write("cut.tar", tar_gz({ "a" => "x" * 5000 }).then { |g| Zlib.gunzip(g) }[0, 2000])) }
    assert_match(/corrupt|cut short/, err.message)
  end

  def test_unsafe_zips_are_refused
    assert_refused(/traversal/, zip({ "../evil.rb" => "1" }))
    assert_refused(/traversal/, zip({ "w/lib/../../../evil.rb" => "1" }))
    assert_refused(/absolute/, zip({ "/etc/evil" => "1" }))
    assert_refused(/unsafe name/, zip({ "w\\evil.rb" => "1" }))
    assert_refused(/symlink/, zip({ "w/a" => "1", "w/link" => { content: "/etc/passwd", mode: 0o120777 } }))
    assert_refused(/unsupported type/, zip({ "w/pipe" => { content: "", mode: 0o010644 } }))
    assert_refused(/encrypted/, zip({ "w/a" => { content: "1", flags: 1 } }))
    assert_refused(/compression method/, zip({ "w/a" => { content: "1", method: 12 } }))
    assert_refused(/something else in its own header/, zip({ "w/a.rb" => { content: "1", local_name: "w/b.rb" } }))
    assert_refused(/duplicate|overlaps/, zip({ "w/a" => "1", "w/b" => { content: "1", at: 0 } }).sub("w/b".b, "w/a".b))
    assert_refused(/checksum/, zip({ "w/a" => { content: "hello", crc: 1 } }))
    assert_refused(/larger than its header/, zip({ "w/a" => { content: "x" * 100_000, size: 10 } }))
    assert_refused(/cut short/, zip({ "w/a" => { content: "x" * 10, size: 100 } }))
    assert_refused(/no ZIP directory/, zip({ "w/a" => "1" })[0..-10])
    assert_refused(/empty/, zip({}))
  end

  def test_zip_limits
    assert_refused(/too many files/, zip((1..5).to_h { |i| ["w/#{i}", "x"] }), "max_files" => 4)
    assert_refused(/too large/, zip({ "w/a" => "x" * 2000 }), "max_file_bytes" => 1000)
    assert_refused(/too large uncompressed/, zip({ "w/a" => "x" * 800, "w/b" => "x" * 800 }), "max_bytes" => 1000)
    assert_refused(/nested too deeply/, zip({ "w/#{'d/' * 30}a" => "x", "w/b" => "x" }))
  end

  # Whatever a byte of a ZIP is changed to, it is extracted or refused:
  # nothing else happens, and nothing lands outside.
  def test_damaged_zips_never_do_anything_else
    good = zip({ "w/bin/a" => "x = 1\n" * 50, "w/lib/b.rb" => { content: "stored", method: 0 } })
    rng = Random.new(11)
    400.times do |i|
      bad = good.dup
      rng.rand(1..3).times { bad.setbyte(rng.rand(bad.bytesize), rng.rand(256)) }
      begin
        extract(write("fuzz.zip", bad))
      rescue YamiMUD::ValidationError
        nil
      end
      assert_empty Dir.children(@root) - %w[content fuzz.zip] - Dir.children(@root).grep(/\Aout-/), "round #{i}"
    end
  end

  # -- importing -----------------------------------------------------------------------------------

  def boot(extra = {})
    over = YamiMUD::Config.deep_merge(deployment_config(@root), { "deployment" => { "repository" => nil } })
    @cfg = YamiMUD::Config.load(nil, root: @root, overrides: YamiMUD::Config.deep_merge(over, { "deployment" => extra }))
    @engine = YamiMUD::Engine.new(@cfg).boot!
    @dep = @engine.deployment
    @dep.client.define_singleton_method(:request) { |*| raise "the network was asked" } if @dep.client.respond_to?(:request, true)
    @dep.layout.ensure_engine_directories!
    @inbox = @dep.layout.inbox_dir
  end

  def finish(op, timeout: 120)
    deadline = Time.now + timeout
    while @dep.operations.busy?
      flunk "timed out" if Time.now > deadline
      @engine.completions.drain
      @engine.scheduler.run_due
      sleep 0.02
    end
    @dep.operation(op["id"])
  end

  def small_release(dir = File.join(@root, "rel"), version: "1.2.0")
    FileUtils.mkdir_p(File.join(dir, "lib", "yamimud"))
    FileUtils.mkdir_p(File.join(dir, "bin"))
    File.write(File.join(dir, "lib", "yamimud", "version.rb"), "module YamiMUD\n  VERSION = \"#{version}\"\nend\n")
    File.write(File.join(dir, "bin", "yamimud"), "#!ruby\n")
    dir
  end

  def zip_of(dir, wrapper: "YamiMUD")
    zip(Dir.glob("**/*", base: dir).select { |f| File.file?(File.join(dir, f)) }.sort.to_h do |f|
      ["#{wrapper}/#{f}", { content: File.binread(File.join(dir, f)), mode: 0o100000 | (File.stat(File.join(dir, f)).mode & 0o777) }]
    end)
  end

  # A whole release as a ZIP: imported, named by its version, validated
  # (its tests run on a snapshot), without a repository or a network.
  def test_a_zip_release_is_imported_and_validated
    boot
    src = build_release(File.join(@root, "src"), version: "1.2.0", edit: { "content/example/note.txt" => "new\n" })
    File.binwrite(File.join(@inbox, "YamiMUD-Engine-v1.2.0.zip"), zip_of(src))
    op = finish(@dep.import_async("YamiMUD-Engine-v1.2.0.zip", by: "Yami"))
    assert_equal "done", op["state"], op["error"]
    assert_equal "v1.2.0", op.dig("result", "release_id")
    assert_equal "local", op.dig("result", "source")
    assert_empty Dir.glob(File.join(@dep.layout.staging_dir, ".incoming-*"), File::FNM_DOTMATCH)
    v = finish(@dep.validate_async(release_id: "1.2.0", by: "Yami"))
    assert v.dig("result", "ok"), v.inspect
    assert @dep.pipeline.validation_for("v1.2.0")["ok"], "'update validate 1.2.0' is v1.2.0"
    # the same tree as a directory and as a tarball is the same release
    digest = op.dig("result", "digest")
    FileUtils.cp_r(src, File.join(@inbox, "folder"))
    assert_equal digest, finish(@dep.import_async("folder", by: "Yami")).dig("result", "digest")
    File.binwrite(File.join(@inbox, "x.tar.gz"), tar_dir(src))
    r = finish(@dep.import_async("x.tar.gz", by: "Yami", as: "trial-1"))
    assert_equal ["trial-1", digest], r["result"].values_at("release_id", "digest")
  end

  def test_only_approved_directories
    outside = small_release(File.join(@root, "private", "rel"))
    approved = File.join(@root, "releases-to-import")
    small_release(File.join(approved, "good"))
    boot("local_sources" => [approved])
    File.symlink(outside, File.join(@inbox, "link"))
    File.symlink(File.dirname(outside), File.join(@inbox, "dirlink"))
    ["/etc/passwd", outside, "../../../private/rel", "dirlink/rel", ".", @inbox, "link", "", "a\0b"].each do |bad|
      assert_raises(YamiMUD::ValidationError, bad.inspect) { @dep.import_async(bad, by: "x") }
    end
    assert_match(/must be placed in/, assert_raises(YamiMUD::ValidationError) { @dep.import_async(outside, by: "x") }.message)
    assert_match(/no such file/, assert_raises(YamiMUD::ValidationError) { @dep.import_async("nothing.zip", by: "x") }.message)
    assert_equal "v1.2.0", finish(@dep.import_async("good", by: "x")).dig("result", "release_id"), "by name, from the approved directory"
    assert_equal "done", finish(@dep.import_async(File.join(approved, "good"), by: "x"))["state"], "or by path"
    assert_equal %w[good], @dep.local_releases.map { |r| r["name"] }, "links aren't offered"
    refute_includes @dep.instance_variable_get(:@operations).list(limit: 50).map { |o| o["state"] }, "running"
  end

  def test_what_is_no_release_and_links_in_a_folder
    boot
    FileUtils.mkdir_p(File.join(@inbox, "notes"))
    File.write(File.join(@inbox, "notes", "a.txt"), "x")
    assert_match(/not a YamiMUD release/, finish(@dep.import_async("notes", by: "x"))["error"])
    File.write(File.join(@inbox, "b.rar"), "x")
    assert_match(/neither a directory nor/, finish(@dep.import_async("b.rar", by: "x"))["error"])
    File.symlink("/etc", File.join(small_release(File.join(@inbox, "r")), "lib", "etc"))
    assert_match(/symlink/, finish(@dep.import_async("r", by: "x"))["error"])
    assert_empty Dir.children(@dep.layout.staging_dir), "nothing staged, nothing left"
  end

  def test_checksums
    boot
    bytes = zip_of(small_release)
    File.binwrite(File.join(@inbox, "r.zip"), bytes)
    sha = Digest::SHA256.hexdigest(bytes)
    assert_match(/checksum mismatch/, finish(@dep.import_async("r.zip", by: "x", expected_sha256: "0" * 64))["error"])
    assert_equal "done", finish(@dep.import_async("r.zip", by: "x", expected_sha256: sha.upcase))["state"]
    File.write(File.join(@inbox, "SHA256SUMS"), "#{'1' * 64}  other.zip\n#{'2' * 64}  r.zip\n")
    assert_match(/checksum mismatch/, finish(@dep.import_async("r.zip", by: "x"))["error"], "the list beside it counts")
    File.write(File.join(@inbox, "SHA256SUMS"), "#{sha}  r.zip\n")
    assert_equal "done", finish(@dep.import_async("r.zip", by: "x"))["state"]
  end

  def test_the_commands_and_who_may_use_them
    boot
    run = lambda do |line, role|
      c = YamiMUD::Character.new(id: "c-#{role}", name: role.capitalize, account_name: role)
      @engine.world.place_character(c, @engine.world.room("sanctum:hall"))
      s = Struct.new(:lines, :character, :role) do
        def send_line(l) = lines << YamiMUD::ANSI.strip(l.to_s)
        def account = (r = role; Struct.new(:name) { define_method(:allowed?) { |cap| YamiMUD::Permissions.allowed?(r, cap) }; define_method(:role) { r } }.new(role))
        def gmcp(*) = nil
      end.new([], c, role)
      @engine.dispatcher.dispatch(s, line)
      s.lines.join("\n")
    end
    assert_match(/Nothing to import.*inbox/m, run.("update import", "admin"))
    small_release(File.join(@inbox, "rel"))
    assert_match(/rel\s+directory/, run.("update import", "admin"))
    %w[player builder].each { |r| refute_match(/started|directory/, run.("update import rel", r), "#{r}s can't") }
    refute @dep.operations.busy?
    assert_match(/Import started/, run.("update import rel as test-1", "admin"))
    finish({ "id" => @dep.operations.list(limit: 1).first["id"] })
    assert_match(/test-1/, run.("update status", "admin"))
    assert_match(/this machine/, run.("update status", "admin"))
    run.("update check", "admin")
    op = finish({ "id" => @dep.operations.list(limit: 1).first["id"] })
    assert_match(/no GitHub repository is configured.*update import/, op["error"])
  end

  def test_the_setting_is_checked
    ["/tmp", ["/"], [3]].each do |bad|
      assert_raises(YamiMUD::ConfigError, bad.inspect) do
        YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root, "deployment" => { "local_sources" => bad }))
      end
    end
  end

  # What 'update import' reads must be readable inside the sandbox, and only that.
  def test_the_sandbox_may_read_the_approved_directories
    skip "Landlock is not available on this kernel" unless YamiMUD::Security::Landlock.available?

    src = small_release(File.join(tmpdir, "approved", "rel")) # (both outside the game's own folder)
    hidden = small_release(File.join(tmpdir, "private", "rel"))
    cfg = File.join(@root, "config.yml")
    File.write(cfg, YAML.dump(deployment_config(@root, "security" => { "landlock" => "on" }, "deployment" => { "local_sources" => [File.dirname(src)] })))
    script = <<~RUBY
      require "yamimud"
      cfg = YamiMUD::Config.load(#{cfg.inspect}, root: #{@root.inspect})
      YamiMUD::Security::Landlock.restrict!(YamiMUD::Security::Landlock.rules_for(cfg))
      puts File.read(#{File.join(src, 'bin/yamimud').inspect})
      File.read(#{File.join(hidden, 'bin/yamimud').inspect}) rescue puts \$!.class
      File.write(#{File.join(src, 'x').inspect}, "x") rescue puts \$!.class
    RUBY
    out = IO.popen([RbConfig.ruby, "-I#{File.join(YamiMUD::ROOT, 'lib')}", "-e", script], err: %i[child out], &:read)
    assert_equal ["#!ruby", "Errno::EACCES", "Errno::EACCES"], out.lines.map(&:chomp), out
  end
end
