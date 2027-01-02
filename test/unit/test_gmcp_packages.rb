# frozen_string_literal: true

require_relative "../test_helper"
require "yamimud/api_surface"

# (1.0.28) The registry of the GMCP packages the server supports
# (docs/PROTOCOLS.md#what-the-server-supports).
class TestGmcpPackages < Minitest::Test
  include YamiMUD

  def registry(cfg = {}) = Protocols::GmcpPackages.new(cfg)

  def boot(overrides = {}, packs: %w[example])
    @root ||= tmpdir.tap { |d| FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), d) }
    cfg = Config.load(nil, root: @root, overrides: Config.deep_merge(
      { "game" => { "content_packs" => packs, "strict_content" => true }, "network" => { "host" => "127.0.0.1", "port" => 0 },
        "storage" => { "fsync" => false }, "logging" => { "enabled" => false }, "security" => { "landlock" => "off" } }, overrides
    ))
    @engine = Engine.new(cfg).boot!
  end

  def teardown
    @engine&.shutdown!
    super
  end

  def names(engine = @engine) = engine.gmcp_packages.supported.map { |l| l.split.first }

  def test_versions_owners_and_order
    r = registry
    r.register("Room.Info")
    r.register("Char.Vitals", version: 2, owner: :rpg)
    r.register("char.vitals", version: 1, owner: "pack:x")
    assert_equal ["Char.Vitals 2", "Room.Info 1"], r.supported, "sorted, one line a package, the highest version"
    r.enable("Char.Vitals", false, owner: :rpg)
    assert_equal ["char.vitals 1", "Room.Info 1"], r.supported
    r.unregister_owner("pack:x")
    assert_equal ["Room.Info 1"], r.supported
    r.register("Room.Info", version: 3)
    assert_equal ["Room.Info 3"], r.supported, "registered again: replaced"
    refute r.enable("No.Such", true)
  end

  def test_what_is_switched_off_is_not_listed
    r = registry("a.url" => "http://x", "b.on" => true, "c.on" => false, "d.url" => "", "e" => nil)
    r.register("Off", enabled: false)
    r.register("One", requires: "a.url")
    r.register("Two", requires: %w[a.url b.on])
    r.register("Three", requires: %w[b.on c.on])
    r.register("Four", requires: "d.url")
    r.register("Five", requires: "e")
    r.register("Six") { false }
    r.register("Seven") { raise "broken" }
    r.register("Eight") { |client| client != :telnet }
    assert_equal ["Eight 1", "One 1", "Two 1"], r.supported
    assert_equal ["One 1", "Two 1"], r.supported(:telnet)
  end

  def test_names_and_versions_are_checked
    ["", "1Char", "Char Vitals", "Char.", ".Char", "Char..Vitals", "Char\n", "x" * 65, "Char\"]"].each do |n|
      assert_raises(ContentError, n.inspect) { registry.register(n) }
    end
    [0, -1, 1.5, "1", nil, 1000].each { |v| assert_raises(ContentError, v.inspect) { registry.register("Char.X", version: v) } }
  end

  # Everything the code sends (and the documentation promises) is
  # registered, so a new package can't be forgotten; and nothing is listed
  # that isn't there.
  def test_the_engines_own_list_is_complete_and_true
    sent = APISurface.gmcp.reject { |n| n.start_with?("Core.") }
    boot
    known = @engine.gmcp_packages.all.reject { |e| e.owner.to_s.start_with?("pack") }.map(&:name)
    covers = ->(pkg, msg) { msg == pkg || msg.start_with?("#{pkg}.") }
    assert_empty sent.reject { |m| known.any? { |k| covers.(k, m) } }, "sent, not registered"
    assert_empty known.reject { |k| sent.any? { |m| covers.(k, m) } }, "registered, not sent"
    assert_empty known.grep(/\ACore/)
  end

  def test_systems_without_content_or_switched_off_are_not_listed
    boot
    assert_includes names, "Room.Info"
    assert_includes names, "Char.Login"
    %w[Char.Vitals Char.Skills Client.GUI Client.Map Client.Media External.Discord].each { |n| refute_includes names, n }
    @engine.shutdown!

    all = %w[example worldkit rpg resources equipment combat vehicles economy advancement appearance effects ranks skills
             skill_combat ascension companions parties notes extraction territory property warfare construction achievements environments aquatic aviation space]
    boot({}, packs: all)
    full = names
    %w[Char.Vitals Char.Skills Char.Combat Char.Equipment Char.Vehicle War.Status Achievements.Titles Economy.Trade].each { |n| assert_includes full, n }
    doc = File.read(File.join(ROOT, "docs", "PROTOCOLS.md"))[/^### Packages listed$.*?^## /m]
    listed = doc.lines.grep(/\A\| [A-Z]/).drop(1).flat_map { |l| l.scan(/`([A-Z][\w.]+)`/).flatten }
    assert_equal full.sort, listed.sort, "docs/PROTOCOLS.md lists exactly these"
    assert_includes doc, "#{full.size}:"
    assert(@engine.gmcp_packages.supported.all? { |l| l.end_with?(" 1") })
    @engine.shutdown!

    boot({ "combat" => { "enabled" => false }, "vehicles" => { "gmcp" => false }, "rpg" => { "gmcp" => false },
           "mudlet" => { "gmcp_login" => false, "media_url" => "https://example.org/media/", "discord_status" => true } }, packs: all)
    off = names
    assert_equal %w[Char.Autotech Char.Combat Char.Login Char.Resources Char.Skills Char.Stats Char.Techniques Char.Vehicle Char.Vitals], (full - off).sort
    assert_equal %w[Client.Media External.Discord], (off - full).sort
  end

  def test_packs_register_theirs_and_take_them_along_when_unloaded
    @root = tmpdir
    FileUtils.cp_r(File.join(ROOT, "content"), @root)
    dir = File.join(@root, "content", "desert")
    FileUtils.mkdir_p(dir)
    file = File.join(dir, "pack.rb")
    File.write(file, <<~RUBY)
      gmcp_package "Desert.Weather", version: 2
      gmcp_package "Desert.Hidden", enabled: false
      gmcp_package "Desert.Map", requires: "mudlet.map_url"
      gmcp_package("Desert.Web") { |client| client.nil? || !client.telnet? }
      gmcp_package "Client.Media"
    RUBY
    boot({}, packs: %w[example desert])
    list = @engine.gmcp_packages.supported
    ["Desert.Weather 2", "Desert.Web 1", "Client.Media 1"].each { |l| assert_includes list, l }
    refute_match(/Hidden|Desert\.Map/, list.join)

    File.write(file, "gmcp_package \"Desert.Weather\", version: 3\n")
    @engine.loader.reload("desert")
    assert_equal ["Desert.Weather 3"], @engine.gmcp_packages.supported.grep(/Desert|Media/)
    File.write(file, "gmcp_package \"Desert Weather\"\n")
    err = assert_raises(StandardError) { @engine.loader.reload("desert") }
    assert_match(/desert: invalid GMCP package/, err.message)
    assert_equal ["Desert.Weather 3"], @engine.gmcp_packages.supported.grep(/Desert/), "a pack refused changes nothing"
    @engine.loader.unload("desert")
    assert_empty @engine.gmcp_packages.supported.grep(/Desert/)
  end
end
