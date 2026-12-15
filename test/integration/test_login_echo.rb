# frozen_string_literal: true

require_relative "support"

# (1.0.0) A retried password stays hidden over telnet. After a wrong
# password the login hands echo back (WONT ECHO) and takes it again (WILL
# ECHO) for the next attempt, before the client has answered the WONT.
# That second offer used to be dropped, so the client echoed the retried
# password on screen. The same held for "Passwords did not match" when
# creating an account.
class TestLoginEcho < Minitest::Test
  include IntegrationHelpers

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def boot
    start_engine(@root, { "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall" } }) do |e|
      e.accounts.create("kael", "preview1")
    end
  end

  def echo_offers(c) = c.options_seen.count { |verb, opt| verb == 251 && opt == YamiMUD::Telnet::ECHO }

  def test_a_retried_password_is_hidden_again
    boot
    c = TestClient.new(@engine.server.port("telnet"), mudlet: true)
    c.expect(/Account name/)
    c.send_line("kael")
    c.expect(/Password/)
    c.wait_for(3, -> { "echo taken for the password" }) { echo_offers(c) == 1 }
    c.send_line("not-it")
    c.expect(/Incorrect password.*Password/m)
    c.wait_for(3, -> { "echo taken again for the retry (#{c.options_seen.inspect})" }) { echo_offers(c) == 2 }
    c.send_line("preview1")
    c.expect(/Account kael/)
  ensure
    c&.close
  end

  def test_passwords_that_did_not_match_are_hidden_again
    boot
    c = TestClient.new(@engine.server.port("telnet"), mudlet: true)
    c.expect(/Account name/)
    c.send_line("newcomer")
    c.expect(/\(y\/n\)|create|new/i)
    c.send_line("y")
    c.wait_for(3, -> { "echo taken for the new password" }) { echo_offers(c) == 1 }
    c.send_line("first-pass1")
    c.send_line("other-pass1")
    c.expect(/did not match/)
    c.wait_for(3, -> { "echo taken again (#{c.options_seen.inspect})" }) { echo_offers(c) == 2 }
  ensure
    c&.close
  end
end
