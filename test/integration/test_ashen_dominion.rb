# frozen_string_literal: true

require_relative "../test_helper"
require_relative "support"
require "fileutils"

# Ashen Dominion over a real Telnet connection (docs/games/ASHEN_DOMINION.md):
# character creation through the engine's own creation handler, the first
# login's setup, game commands, and the character after a restart.
class TestAshenDominionTelnet < Minitest::Test
  include IntegrationHelpers

  PACKS = %w[example worldkit rpg resources equipment combat vehicles economy advancement appearance effects ranks skills skill_combat
             ascension companions parties notes extraction territory property warfare construction achievements ashen_dominion].freeze

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(-> { q << (begin; yield; rescue StandardError => e; e; end) })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def overrides = { "game" => { "content_packs" => PACKS, "start_room" => "ad_meridian:hab_ring", "strict_content" => true },
                    "world" => { "currency" => "drams" } }

  def test_creating_a_character_and_playing_over_telnet
    start_engine(@root, overrides)
    c = client
    c.expect("Account name:")
    c.cmd("nadia", "(y/n)")
    c.cmd("y", "Choose a password:")
    c.cmd("secret123", "Repeat the password:")
    c.cmd("secret123", "Choice:")
    c.cmd("new", "Character name:")
    c.cmd("Nadia", /Choose 1-3/)
    c.cmd("2", %r{0/4})
    # (1.0.12) four proficiencies, chosen one at a time here
    c.cmd("telekinesis", %r{1/4})
    c.cmd("info healing", /Introductory abilities/)
    c.cmd("healing, mining", %r{3/4})
    c.cmd("hacking", /Your spread/)
    c.cmd("energy_control 6 ability_output 6 perception 4 durability 4", /Choose 1-6/)
    c.cmd("1", /Choose 1-6/)
    c.cmd("ember", /Type 'yes'.*to begin/)
    c.cmd("yes", /You wake in Hollowmere/, timeout: 15)
    out = c.cmd("origin", /left, or until you attack one/)
    assert_match(/Nadia of the Veiled Covenant/, out)
    assert_match(/Telekinesis, Healing, Mining, Hacking/, out)
    assert_match(/Passives/, out)
    assert_match(/Under the capitals' protection/, out)
    assert_match(/Lineage\s+not yet begun/, c.cmd("heirloom", /Legacy/))
    assert_match(/Hydration/, c.cmd("survival", /Protection/))
    assert_match(/Telekinesis/, c.cmd("skills", /Telekinesis/))
    assert_match(/condense/, c.cmd("help ashen_survival", /Related: The Ashen Dominion, Ashen equipment/))

    nadia = @engine.world.character("Nadia")
    assert_equal 16, @engine.rpg.block(nadia).base(:energy_control), "10 + the 6 she spent (a rolled passive may add to the value, not the base)"
    assert_equal "ad_hollowmere:hall_of_whispers", nadia.room.id
    assert_equal 150, nadia.balance("drams")
    assert_equal 1, @engine.companions.companions_of(nadia).size
    abilities = nadia["ad"]["abilities"]
    # (1.0.12) the introductory abilities of her four proficiencies that her statistics allow (up to eight)
    assert_includes 4..8, abilities.size
    pd = YAML.safe_load_file(File.join(YamiMUD::ROOT, "content", "ashen_dominion", "data", "proficiencies.yml"))
    starters = %w[telekinesis healing mining hacking].flat_map { |pr| pd.values.find { |g| g.is_a?(Hash) && g[pr] }[pr]["abilities"].select { |a| a["starter"] } }
    starters.each do |a|
      met = Hash(a["requires"]).all? { |st, min| @engine.rpg.value(nadia, st).to_f >= min }
      assert_equal met, abilities.include?(a["id"]), "#{a['id']}: hers exactly when her statistics meet it"
    end
    # her homestead, and the way there from her handbook, walked over Telnet
    home = @engine.construction.owned_by("c:#{nadia.id}").find { |s| s["blueprint"] == "ad_homestead" }
    assert home, "a homestead outside Hollowmere"
    out = c.cmd("read handbook 15", /walking directions in order: [a-z, ]+\)/)
    assert_match(/Settlement:\s+Nadia's Homestead/, out)
    out[/walking directions in order: ([a-z, ]+)\)/, 1].split(", ").each { |d| c.cmd(d, /./) }
    wait_until { nadia.room&.id == home["room_keys"]["yard"] }
    wait_until { nadia["ad"]["settlement_territory"] } # (her claim is registered when she arrives)
    assert_match(/From now on you wake in A Dug-Out Shelter/, c.cmd("respawn settlement", /From now on you wake in .*\./))
    # (1.0.26) the newcomers' guide, over the wire
    assert_match(/Chapter \d: .*?(?:score stats|survival)/m, c.cmd("guide", /guide chapters/))
    assert_match(/Did you mean 'equipment'/, c.cmd("equpiment", /\?/))
    c.cmd("equipment", /Inspect what you start with: done/)
    assert_equal "beginner", nadia["ad_assist"]["level"]
    c.cmd("assistance standard", /set to standard/)
    on_loop { @engine.world.move_actor(nadia, @engine.world.room("ad_hollowmere:hall_of_whispers"), silent: true) }
    c.cmd("talk ilyra", /type a number/)
    assert_match(/What you attend to grows/, c.cmd("1", /type a number/))
    c.cmd("bye", /./)
    assert_match(/Resonance Choir/, c.cmd("guide route training", /Way:.*/))
    done = nadia["ad_guide"]
    c.cmd("quit", /./)
    stop_engine

    # a restart: everything she was given is still hers, and nothing again
    start_engine(@root, overrides)
    c = login("nadia", "Nadia")
    nadia = @engine.world.character("Nadia")
    wait_until { nadia.room }
    assert_equal abilities, nadia["ad"]["abilities"]
    assert_equal "standard", nadia["ad_assist"]["level"]
    assert_empty done["done"].keys - nadia["ad_guide"]["done"].keys, "what she has done is kept"
    abilities.each { |t| assert @engine.rpg.technique_known?(nadia, t), t }
    assert_equal 150, nadia.balance("drams")
    assert_equal 1, @engine.companions.companions_of(nadia).size
    assert_equal 1, nadia.items.count { |i| i.props&.dig("ad_heirloom") }
    assert_match(/Nadia of the Veiled Covenant/, c.cmd("origin", /Standing/))
    assert_equal [home["id"]], @engine.construction.owned_by("c:#{nadia.id}").select { |s| s["blueprint"] == "ad_homestead" }.map { |s| s["id"] }
    assert_equal 1, nadia.items.count { |i| i.props&.dig("ad_handbook") }
    assert_equal home["room_keys"]["shelter"], nadia["home"]
  end
end
