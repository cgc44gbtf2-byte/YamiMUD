# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../../contrib/docs/output_dir"

# Where generated documentation may be written (1.0.32): the directory is
# emptied first, so a slip must cost nothing, and private pages must never
# land where public ones are published from.
#
# What must be refused is only ever given to DocsOutput.check, which reads
# and never deletes: a fault in the rules fails a test here and harms
# nothing. prepare!, which empties, is given this test's own temporary
# directories alone (see #prepare).
class TestDocsOutput < Minitest::Test
  include YamiMUD

  def setup
    super
    @dir = File.realpath(tmpdir)
    @tree = File.join(@dir, "tree")
    FileUtils.mkdir_p(File.join(@tree, "docs"))
    File.write(File.join(@tree, "docs", "GUIDE.md"), "# mine\n")
  end

  def own(*path) = File.join(@tree, "docs", "generated", *path)

  def prepare(out, kind = "public")
    raise "only below #{@dir}" unless File.expand_path(out).start_with?("#{@dir}/")

    DocsOutput.prepare!(out, kind: kind, root: @tree)
  end

  def assert_refused(out, about, kind = "public")
    err = assert_raises(DocsOutput::Refused, out) { DocsOutput.check(out, kind: kind, root: @tree) }
    assert_match about, err.message
  end

  def test_a_new_an_empty_and_an_earlier_directory
    prepare(own("site"))
    File.write(own("site", "index.html"), "old")
    prepare(own("site"))
    assert_equal [DocsOutput::MARKER], Dir.children(own("site")), "emptied, and marked"
    empty = File.join(@dir, "empty")
    Dir.mkdir(empty)
    assert_equal empty, prepare(empty)
    assert_equal File.join(@dir, "a", "b"), prepare(File.join(@dir, "a", "b"))
  end

  def test_what_is_refused
    photos = File.join(@dir, "photos")
    Dir.mkdir(photos)
    File.write(File.join(photos, "1.jpg"), "x")
    assert_refused photos, /not empty and wasn't made by this generator.*nothing was deleted/
    assert_refused @tree, /holds YamiMUD itself/
    assert_refused @dir, /holds YamiMUD itself/
    assert_refused "/", /holds YamiMUD itself/
    %w[docs lib data docs/generated].each { |d| assert_refused File.join(@tree, d), /inside the source tree/ }
    assert_refused own("..", "..", "docs"), /inside the source tree/
    assert_refused "", /no output directory/
    assert_refused File.join(photos, "1.jpg"), /not a directory/
    link = File.join(@dir, "link")
    File.symlink(photos, link)
    assert_refused link, /symbolic link/
    # a link higher up leads where it leads
    File.symlink(@tree, File.join(@dir, "tree2"))
    assert_refused File.join(@dir, "tree2", "docs"), /inside the source tree/
    assert_equal %w[1.jpg], Dir.children(photos)
  end

  def test_the_home_directory
    home = File.join(@dir, "home")
    FileUtils.mkdir_p(home)
    was = ENV["HOME"]
    ENV["HOME"] = home
    assert_refused home, /home directory/
  ensure
    ENV["HOME"] = was
  end

  # prepare! asks check before it touches anything.
  def test_a_refusal_deletes_nothing
    keep = File.join(@dir, "keep")
    Dir.mkdir(keep)
    File.write(File.join(keep, "a"), "x")
    assert_raises(DocsOutput::Refused) { prepare(keep) }
    assert_equal %w[a], Dir.children(keep)
  end

  def test_private_and_public_never_share
    prepare(own("site"))
    assert_refused own("site"), /has public documentation: private documentation goes somewhere else/, "private"
    prepare(own("private-site"), "private")
    assert_refused own("private-site"), /has private documentation/
  end

  # Made before there were markers, at the usual places only.
  def test_what_older_versions_made
    %w[site private other].each do |d|
      FileUtils.mkdir_p(own(d))
      File.write(own(d, "index.html"), "x")
    end
    assert_refused own("site"), /not empty/, "private"
    prepare(own("site"))
    prepare(own("private"), "private")
    assert_refused own("other"), /not empty/
  end

  # The command itself, into this test's temporary directories.
  def test_the_command_keeps_private_pages_apart
    skip "kramdown is not installed" unless OptionalGem.available?("kramdown")
    pub = File.join(@dir, "pub")
    priv = File.join(@dir, "priv")
    run = ->(private, dir) { system({ "PRIVATE" => private }, RbConfig.ruby, File.join(ROOT, "bin", "gen-docs-html"), dir, out: File::NULL, err: File::NULL) }
    assert run.(nil, pub)
    assert run.("0", pub), "0 is not private"
    assert run.("1", priv)
    refute File.exist?(File.join(pub, "reports"))
    assert File.file?(File.join(priv, "reports", "1.0.0-stable.html"))
    assert_includes File.read(File.join(priv, "index.html")), "Private: not for publishing"
    refute_includes File.read(File.join(pub, "index.html")), "Private: not for publishing"
    refute run.("1", pub), "not over the public pages"
    assert File.file?(File.join(pub, "index.html"))
  end
end
