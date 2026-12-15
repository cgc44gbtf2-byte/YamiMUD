# frozen_string_literal: true

require_relative "support"

# (1.0.0) The account menu fits an 80-column terminal: its hint used to be
# one 82-column line, which a terminal broke mid-word ("qui" / "t'").
class TestAccountMenu < Minitest::Test
  include IntegrationHelpers

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    start_engine(@root, { "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall" } }) do |e|
      a = e.accounts.create("kael", "preview1")
      a.characters << "Kael"
      e.accounts.create("empty", "preview1")
    end
  end

  def menu(name)
    c = TestClient.new(@engine.server.port("telnet"))
    c.expect(/Account name/)
    c.send_line(name)
    c.expect(/Password/)
    c.send_line("preview1")
    c.expect(/Choice:/)
    YamiMUD::ANSI.strip(c.log).split(/\r?\n/).drop_while { |l| !l.include?("Account #{name}") }
  ensure
    c&.close
  end

  def test_the_menu_fits_eighty_columns_with_or_without_characters
    with = menu("kael")
    assert_includes with, "  1) Kael"
    assert(with.any? { |l| l.include?("'new'") && l.include?("'password'") && l.include?("'quit'") }, "every choice still named")
    assert(with.any? { |l| l.include?("number or name to play") })
    without = menu("empty")
    assert_includes without, "You have no characters yet."
    refute(without.any? { |l| l.include?("number or name") }, "nothing to pick by number yet")
    assert(without.any? { |l| l.include?("'new' to create one") })
    (with + without).each { |l| assert_operator l.sub(/Choice:.*/, "").length, :<=, 72, "too wide: #{l.inspect}" }
  end
end
