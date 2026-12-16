# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../deployment_support"

# Archive and download safety (docs/DEPLOYMENT.md#archives): bounded
# streaming extraction with limits enforced while it runs, refused entry
# types, cleanup after any failure, streaming downloads with a size limit,
# tags resolved to immutable commits, and the archive bound to that commit.
class TestDeploymentArchive < Minitest::Test
  include DeploymentSupport

  def setup
    super
    @root = tmpdir
    @cfg = YamiMUD::Config.load(nil, root: @root, overrides: deployment_config(@root))
  end

  def archive(files, **opts)
    path = File.join(@root, "a-#{SecureRandom.hex(3)}.tar.gz")
    File.binwrite(path, tar_gz(files, **opts))
    path
  end

  def extract(path, limits = {}, expect_commit: nil)
    dest = File.join(@root, "out-#{SecureRandom.hex(3)}")
    YamiMUD::Deployment::Archive.new(limits).extract!(path, dest, expect_commit: expect_commit)
    dest
  end

  def assert_refused(pattern, path, limits = {}, **kw)
    dests = Dir.glob(File.join(@root, "out-*"))
    err = assert_raises(YamiMUD::ValidationError) { extract(path, limits, **kw) }
    assert_match(pattern, err.message)
    assert_equal dests, Dir.glob(File.join(@root, "out-*")), "nothing is left behind after a refused archive"
    err
  end

  def test_good_archive_streams_into_place_without_the_wrapper
    dest = extract(archive({ "bin/yamimud" => { content: "#!ruby\n", mode: 0o755 }, "lib/a.rb" => "x = 1\n", "docs" => { dir: true } }))
    assert_equal "x = 1\n", File.read(File.join(dest, "lib/a.rb"))
    assert File.executable?(File.join(dest, "bin/yamimud"))
    refute File.exist?(File.join(dest, "acme-YamiMUD-abc1234"))
  end

  def test_unsafe_entries_are_refused
    assert_refused(/traversal/, archive({ "../evil.rb" => "1" }, wrapper: nil))
    assert_refused(/traversal/, archive({ "lib/../../evil.rb" => "1" }))
    assert_refused(/absolute/, archive({ "/etc/evil" => "1" }, wrapper: nil))
    assert_refused(/symlink/, archive({ "lib/a.rb" => "1", "lib/link" => { symlink: "/etc/passwd" } }))
    assert_refused(/duplicate/, archive({ "lib/a.rb" => "1" }).then do |p|
      # a second entry with the same name appended
      files = { "lib/a.rb" => "1" }
      io = StringIO.new
      Zlib::GzipWriter.wrap(io) do |gz|
        Gem::Package::TarWriter.new(gz) do |tar|
          2.times { files.each { |rel, c| tar.add_file_simple("w-abc1234/#{rel}", 0o644, c.bytesize) { |t| t.write(c) } } }
        end
      end
      File.binwrite(p, io.string)
      p
    end)
    hard = archive({ "lib/a.rb" => "1" })
    raw = Zlib::GzipReader.open(hard, &:read)
    tarbuf = raw.dup
    # turn the regular file entry into a hard link (typeflag '1')
    hdr = tarbuf.index("acme-YamiMUD-abc1234/lib/a.rb")
    tarbuf[hdr + 156] = "1"
    sum = tarbuf[hdr, 512].bytes.each_with_index.sum { |b, i| (148...156).cover?(i) ? 32 : b }
    tarbuf[hdr + 148, 8] = format("%06o\0 ", sum)
    File.binwrite(hard, Zlib.gzip(tarbuf))
    assert_refused(/hard link/, hard)
    fifo = archive({ "lib/a.rb" => "1", "lib/pipe" => "" })
    raw = Zlib::GzipReader.open(fifo, &:read)
    hdr = raw.index("acme-YamiMUD-abc1234/lib/pipe")
    raw[hdr + 156] = "6"
    sum = raw[hdr, 512].bytes.each_with_index.sum { |b, i| (148...156).cover?(i) ? 32 : b }
    raw[hdr + 148, 8] = format("%06o\0 ", sum)
    File.binwrite(fifo, Zlib.gzip(raw))
    assert_refused(/unsupported type/, fifo)
  end

  def test_limits_are_enforced_while_extracting
    big = archive({ "lib/a.rb" => "1", "lib/big.bin" => "x" * 5000 })
    assert_refused(/too large/, big, { "max_file_bytes" => 4096 })
    assert_refused(/too large uncompressed/, big, { "max_bytes" => 3000 })
    many = archive((1..30).to_h { |i| ["lib/f#{i}.rb", "#{i}"] })
    assert_refused(/too many files/, many, { "max_files" => 10 })
    deep = archive({ "#{(1..12).map { |i| "d#{i}" }.join('/')}/x.rb" => "1" })
    assert_refused(/nested too deeply/, deep, { "max_depth" => 8 })
    long = archive({ "#{'a' * 90}/#{'b' * 90}.rb" => "1" })
    assert_refused(/too long/, long, { "max_path" => 100 })
    assert_refused(/timed out/, archive({ "lib/a.rb" => "1" }), { "timeout" => -1 })
    bad = File.join(@root, "bad.tar.gz")
    File.binwrite(bad, "this is not gzip at all")
    assert_refused(/corrupt/, bad)
    trunc = archive((1..20).to_h { |i| ["lib/f#{i}.bin", Random.bytes(2000)] })
    File.binwrite(trunc, File.binread(trunc)[0, 20_000])
    assert_refused(/corrupt/, trunc)
    tail = archive({ "lib/a.rb" => "1" })
    File.binwrite(tail, File.binread(tail)[0..-5])
    assert_refused(/truncated|corrupt/, tail)
  end

  def test_the_archive_must_be_the_requested_commit
    p = archive({ "lib/a.rb" => "1" }, wrapper: "acme-YamiMUD-0badc0d")
    assert_refused(/not the requested commit/, p, expect_commit: "deadbee#{'0' * 33}")
    dest = extract(archive({ "lib/a.rb" => "1" }, wrapper: "acme-YamiMUD-deadbee"), expect_commit: "deadbee#{'0' * 33}")
    assert File.file?(File.join(dest, "lib/a.rb"))
  end

  def test_downloads_stream_with_a_size_limit_and_tags_resolve_to_commits
    calls = []
    tar = tar_gz({ "lib/a.rb" => "1" }, wrapper: "acme-YamiMUD-deadbee")
    client = YamiMUD::Deployment::GitHubClient.new(@cfg, transport: github_transport(tarball: tar, calls: calls))
    info = client.latest_update
    assert_equal "deadbee#{'0' * 33}", info["commit"], "the tag was resolved to the commit it names now"
    assert_match(%r{/tarball/deadbee0+\z}, info["tarball_url"], "the download is by commit, never by the movable tag")
    dest = File.join(@root, "dl.tar.gz")
    res = client.download_archive(url: info["tarball_url"], dest_path: dest)
    assert_equal Digest::SHA256.hexdigest(tar), res["sha256"]
    err = assert_raises(YamiMUD::ValidationError) do
      client.download_archive(url: info["tarball_url"], dest_path: File.join(@root, "dl2.tar.gz"), max_bytes: 10)
    end
    assert_match(/larger than 10 bytes/, err.message)
    refute File.exist?(File.join(@root, "dl2.tar.gz"))
    refute File.exist?(File.join(@root, "dl2.tar.gz.part")), "the partial download is removed"
    assert_raises(YamiMUD::ValidationError) { client.download_archive(url: info["tarball_url"], dest_path: File.join(@root, "dl3"), expected_sha256: "0" * 64) }
    refute File.exist?(File.join(@root, "dl3"))
  end
end
