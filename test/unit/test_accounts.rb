# frozen_string_literal: true

require_relative "../test_helper"

class TestPassword < Minitest::Test
  P = YamiMUD::Password

  def test_hash_and_verify
    h = P.create("correct horse", iterations: 1000)
    assert h.start_with?("pbkdf2-sha256$1000$")
    assert P.verify("correct horse", h)
    refute P.verify("wrong", h)
    refute_equal h, P.create("correct horse", iterations: 1000), "salted"
  end

  def test_malformed_hash_is_rejected
    refute P.verify("x", "garbage")
    refute P.verify("x", "pbkdf2-sha256$0$aa$bb")
    refute P.verify("x", nil)
  end
end

class TestAccountManager < Minitest::Test
  def setup
    @root = tmpdir
    @config = build_config(@root)
    @mgr = YamiMUD::AccountManager.new(store: YamiMUD::Store.new(File.join(@root, "data"), fsync: false), config: @config)
  end

  def test_looking_up_a_missing_name_does_not_reserve_it
    assert_nil @mgr.find("Newcomer")
    refute @mgr.exists?("Newcomer")
    assert @mgr.create("Newcomer", "secret123")
    assert_equal "Newcomer", @mgr.find("newcomer").name
  end

  def test_first_account_is_owner_then_players
    a = @mgr.create("Alice", "secret123")
    b = @mgr.create("Bob", "secret456")
    assert_equal "owner", a.role
    assert_equal "player", b.role
  end

  def test_validation
    assert_raises(YamiMUD::ValidationError) { @mgr.create("x", "secret123") }
    assert_raises(YamiMUD::ValidationError) { @mgr.create("quit", "secret123") }
    assert_raises(YamiMUD::ValidationError) { @mgr.create("Carol", "123") }
    assert_raises(YamiMUD::ValidationError) { @mgr.create("Carol1", "carol1") }
    @mgr.create("Carol", "secret123")
    assert_raises(YamiMUD::ValidationError) { @mgr.create("CAROL", "secret123") }
  end

  def test_authenticate_and_persistence
    @mgr.create("Dave", "hunter22")
    fresh = YamiMUD::AccountManager.new(store: YamiMUD::Store.new(File.join(@root, "data")), config: @config)
    assert_equal "Dave", fresh.authenticate("dave", "hunter22")&.name
    assert_nil fresh.authenticate("dave", "nope")
    assert_nil fresh.authenticate("nobodyhere", "hunter22")
    refute_includes File.read(File.join(@root, "data", "accounts", "dave.json")), "hunter22"
  end
end
