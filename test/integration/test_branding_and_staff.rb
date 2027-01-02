# frozen_string_literal: true

require_relative "support"

# (1.1.5) The logo in the greeting and at the head of `who`, and `wizlist`:
# whoever has a role now, without anybody keeping a list.
class TestBrandingAndStaff < Minitest::Test
  include IntegrationHelpers

  def boot(server = {}) # (server: the settings of that section)
    @root ||= tmpdir.tap { |d| FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), d) }
    start_engine(@root, { "server" => server, "websocket" => { "enabled" => true, "port" => 0 }, "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall", "strict_content" => true } })
  end

  LOGO = %r{/_//____\\\\_\\   \\ \\ / /_ _ _ __ ___ \(_\)}
  GEM = %r{/_//____\\\\_\\$}

  def test_the_greeting_has_the_logo_while_the_game_has_the_engine_s_name
    boot
    c = client
    text = c.expect("Account name:")
    assert_match LOGO, text
    assert_match(/Version #{Regexp.escape(YamiMUD::VERSION)}  -  No one is online yet/, text)
    assert text.lines.all? { |l| l.chomp.size <= 64 }, "fits narrow windows: #{text.lines.map(&:size).max}"
    assert text.ascii_only?, "what the client can show is not known yet"
    a = new_player("Alice", "Aria")
    assert_match(/1 player online/, client.expect("Account name:"))
    # a browser has its own sign-in page with the logo
    page = WSClient.new(@engine.server.port("websocket"), protocols: %w[gmcp.mudstandards.org]).expect("Account name:")
    refute_match LOGO, page
    assert_match(/YamiMUD  powered by YamiMUD/, page)
    a.close
  end

  def test_a_longer_name_a_name_of_its_own_a_file_and_none
    logo = ->(name) { YamiMUD::Presentation::Brand.logo(name) }
    assert_equal ["full", "full", "mark", nil, nil, nil], [logo.("YamiMUD"), logo.(" yamimud "), logo.("YamiMUD II"), logo.("Emberfall"), logo.("YamiMUDdle"), logo.(nil)]
    boot("name" => "YamiMUD II")
    text = client.expect("Account name:")
    assert_match GEM, text
    assert_match(/YamiMUD II$/, text)
    @engine.config["server"]["name"] = "Emberfall" # (read anew for each connection)
    text = client.expect("Account name:")
    refute_match GEM, text
    assert_match(/^Emberfall  powered by YamiMUD #{Regexp.escape(YamiMUD::VERSION)}/, text)
    @engine.config["server"].merge!("name" => "YamiMUD", "banner_art" => false)
    refute_match GEM, client.expect("Account name:")
    file = File.join(@root, "hello.txt")
    File.write(file, "%{logo}\nWelcome to %{name} %{version}. %{online}.\n")
    @engine.config["server"]["banner_file"] = file
    text = client.expect("Account name:")
    assert_match LOGO, text
    assert_match(/Welcome to YamiMUD #{Regexp.escape(YamiMUD::VERSION)}\. No one is online yet\./, text)
  end

  def test_who_is_headed_by_the_game_s_name
    boot
    a = new_player("Alice", "Aria")
    b = new_player("Bobby", "Brom")
    text = a.cmd("who", /online, 1 of them staff \('wizlist'\)\./)
    assert_match(/YamiMUD.*Who is online/, text)
    assert_match(/Aria \[owner\]/, text)
    assert_match(/2 players online/, text)
    @engine.config["server"]["name"] = "Emberfall"
    text = b.cmd("who", /2 players online/)
    assert_match(/Emberfall/, text)
    refute_match(/YamiMUD/, text)
  end

  def test_wizlist_follows_the_roles
    boot
    a = new_player("Alice", "Aria")
    b = new_player("Bobby", "Brom")
    text = staff(b)
    assert_match(/YamiMUD.*Staff/, text)
    assert_equal [%w[Aria Owner]], rows(text), "name and position, nothing else; no name one signs in with"
    # promoted: there at once; offline: still there
    a.cmd("setrole Bobby builder", "Bobby is now builder")
    assert_equal [%w[Aria Owner], %w[Brom Builder]], rows(staff(b))
    b.close
    wait_until(5) { @engine.sessions.size == 1 }
    assert_equal [%w[Aria Owner], %w[Brom Builder]], rows(staff(a)), "the same for the owner"
    a.cmd("setrole Bobby admin", "Bobby is now admin")
    assert_equal [%w[Aria Owner], %w[Brom Administrator]], rows(staff(a, "wiz"))
    # demoted, or barred: gone at once
    a.cmd("setrole Bobby player", "Bobby is now player")
    assert_equal [%w[Aria Owner]], rows(staff(a))
    # after a restart the same, from the accounts
    a.cmd("setrole Bobby builder", "Bobby is now builder")
    a.close
    stop_engine
    boot
    c = login("Alice", "Aria")
    assert_equal [%w[Aria Owner], %w[Brom Builder]], rows(staff(c))
    @engine.accounts.find("Bobby").tap { |x| x.banned = true; @engine.accounts.save(x) }
    assert_equal [%w[Aria Owner]], rows(staff(c))
  end

  # What `wizlist` shows, up to the prompt after it.
  def staff(client, command = "wizlist")
    client.cmd(command, /Staff\s*\n(?:  \S.*\n)+\s*>/)
  end

  def rows(text)
    text[/Staff\s*\n(.*)/m, 1].lines.map(&:strip).take_while { |l| l.match?(/\A\S+\s+(Owner|Administrator|Builder)\z/) }.map(&:split)
  end

  # (the rule for names was given as the reason, and the name keeps it)
  def test_a_reserved_name_is_called_reserved
    boot
    c = client
    c.expect("Account name:")
    c.cmd("Yami", /The name 'Yami' is reserved\. Choose another account name\./)
    c.cmd("7x", /Account names are 3-20 letters or digits/)
    c.cmd("Yamiko", "(y/n)")
  end

  def test_the_supervisor_s_help_starts_nothing
    @root = tmpdir
    FileUtils.cp_r(%w[bin lib config VERSION].map { |f| File.join(YamiMUD::ROOT, f) }, @root)
    out = IO.popen([RbConfig.ruby, File.join(@root, "bin/yamimud-supervisor"), "--help"], err: %i[child out], &:read)
    assert_predicate $?, :success?
    assert_match(/--clear-intervention/, out)
    assert_equal %w[VERSION bin config lib], Dir.children(@root).sort
  end

  # The first look reads every account: in slices, and nobody promoted
  # meanwhile is missed.
  def test_many_accounts_are_read_beside_the_game
    @root = tmpdir
    engine = YamiMUD::Engine.new(build_config(@root, "game" => { "content_packs" => [] }))
    engine.boot! # (and does not run: the jobs are run here)
    accounts = engine.accounts
    300.times { |i| accounts.save(accounts.build("Player#{i}", "x", role: i == 200 ? "builder" : "player")) }
    refute accounts.staff_known?
    list = nil
    jobs = YamiMUD::Jobs.new(slice_ms: 0.5)
    jobs.start("test", work: -> { accounts.staff }, done: ->(l, _e) { list = l })
    jobs.run
    assert_nil list, "not all of it in one slice"
    first = accounts.find("Player0") # (looked at already)
    first.role = "admin"
    accounts.save(first)
    50_000.times { list ? break : jobs.run }
    assert_equal %w[Player0 Player200], list.map(&:name)
  ensure
    engine&.shutdown!
  end
end
