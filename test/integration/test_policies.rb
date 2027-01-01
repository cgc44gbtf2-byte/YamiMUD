# frozen_string_literal: true

require_relative "support"

# (1.1.5) The policies and terms of service: in the game, and before there is
# an account.
class TestPolicies < Minitest::Test
  include IntegrationHelpers

  SECTIONS = ["Community Conduct", "Accounts and Characters", "Fair Play", "Automation and Clients", "PvP and Faction Warfare", "Roleplay", "Character Progression", "Staff Conduct",
              "Development and Testing", "Persistence and Character Wipes", "Privacy and Player Data", "Monetization", "Intellectual Property", "Disciplinary Actions", "Appeals", "Policy Amendments"].freeze

  def boot(server = {})
    @root ||= tmpdir.tap { |d| FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), d) }
    start_engine(@root, { "server" => server, "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall", "strict_content" => true } })
  end

  def policies = @engine.presentation.policies

  def test_every_word_of_the_document_can_be_read_in_the_game
    boot("policy_contact" => "privacy@example.org", "policy_retention" => "Logs are kept for 30 days.")
    assert_equal SECTIONS, policies.document[:sections].map(&:title)
    f = YamiMUD::Presentation::Format.plain(width: 72)
    all = YamiMUD::ANSI.strip(policies.text(f, "all"))
    assert(all.lines.all? { |l| l.chomp.size <= 72 }, "as wide as asked for")
    words = ->(t) { t.gsub(/[^\p{L}\p{N}]+/, " ").split }
    text = File.read(File.join(YamiMUD::ROOT, "docs/POLICIES.md"), encoding: "UTF-8")
    text = text.sub("[Official contact information]", "privacy@example.org").sub(/\[Publish the applicable[^\]]*\]/, "Logs are kept for 30 days.")
    assert_empty words.(text).tally.reject { |w, n| words.(all).count(w) >= n }, "nothing is left out"
    refute_match(/\[|\]/, all, "no blank is left")
  end

  def test_the_command
    boot
    a = new_player("Alice", "Aria")
    text = a.cmd("policies", /'policies all'\s+all of them/)
    assert_match(/YamiMUD.*Official Policies & Terms of Service/, text)
    assert_match(/ 1  Community Conduct.*16  Policy Amendments/m, text)
    assert_match(/Founder & Copyright Holder: LaWaylon Battles \(Yami\)/, text)
    assert_match(/3\. Fair Play.*Exploiting bugs.*'policies 4' is the next one/m, a.cmd("policies 3", /next one/))
    assert_match(/15\. Appeals/, a.cmd("rules appeals", /'rules 16' is the next one/))
    # what only the owner can say is said to be missing, not shown as a blank
    assert_match(/Privacy contact: not published yet/, a.cmd("policies 11", /next one/))
    a.cmd("policies 17", "There is no such section. 'policies' lists them.")
    a.cmd("policies pirates", "There is no such section")
    a.cmd("help policies", /before you have an account/)
    assert_match(/1\. Community Conduct.*16\. Policy Amendments/m, a.cmd("policies all", /Independently Developed\.\s*>/))
  end

  def test_before_there_is_an_account
    boot
    c = client
    assert_match(/Type 'policies' to read the policies/, c.expect("Account name:"))
    assert_match(/ 3  Fair Play/, c.cmd("policies", /all of\s+them.*Account name:/m))
    assert_match(/2\. Accounts and Characters/, c.cmd("Policies 2", /next one.*Account name:/m))
    c.cmd("Newton", /Create a new account named 'Newton'/)
    c.cmd("y", /'policies' shows them once you are in it.*Choose a password:/m)
  end

  # An account of that name from before is still somebody's.
  def test_an_account_called_policies_can_sign_in
    boot
    @engine.accounts.create("Policies", "secret123")
    c = client
    c.expect("Account name:")
    c.cmd("policies", "Password:")
  end

  def test_a_game_with_its_own_name_has_its_own_policies_or_none
    boot("name" => "Emberfall")
    c = client
    refute_match(/policies/, c.expect("Account name:"))
    a = new_player("Alice", "Aria")
    a.cmd("policies", "This game has published no policies.")
    file = File.join(@root, "ours.md")
    File.write(file, "# House rules\n\nBe {red}kind{x}.\n\n## Swords\n\n- Put them away indoors.\n\n## 2. Dragons\n\nAsk first.\n")
    @engine.config["server"]["policy_file"] = file
    text = a.cmd("policies", /all of\s+them/)
    assert_match(/Emberfall.*House rules.*Be \{red\}kind\{x\}\..* 1  Swords\n.* 2  Dragons/m, text)
    refute_match(/YamiMUD|LaWaylon/, text)
    File.write(file, "## Only one\n\nNow.\n")
    assert_match(/Now\./, a.cmd("policies only", /next one/), "a changed file is read again")
  end

  # A game that had a command of one of these names keeps it.
  def test_a_pack_s_own_command_of_the_name_wins
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    FileUtils.mkdir_p(File.join(@root, "content/ours"))
    File.write(File.join(@root, "content/ours/pack.rb"), %w[rules wizlist policies].map { |n| "command(#{n.inspect}, help: \"Ours.\") { |ctx| ctx.reply(\"our #{n}\") }\n" }.join)
    start_engine(@root, { "game" => { "content_packs" => %w[example ours], "start_room" => "sanctum:hall", "strict_content" => true } })
    a = new_player("Alice", "Aria")
    %w[rules wizlist policies].each { |n| a.cmd(n, "our #{n}") }
  end
end
