# frozen_string_literal: true

require_relative "../test_helper"

# What the engine asks of other people's servers (1.0.30): GitHub, for
# updates, and the deployment webhook. These go through the real Net::HTTP
# code with WebMock answering; without the gem they are skipped (the other
# deployment tests give the client a transport of their own).
class TestExternalHTTP < Minitest::Test
  include YamiMUD

  HAVE = begin
    require "webmock"
    WebMock.disable! # (loading it switches it on for the whole process)
    true
  rescue LoadError
    false
  end
  REPO = "https://api.github.com/repos/someone/game"

  def setup
    super
    return unless HAVE

    extend WebMock::API
    WebMock.enable!
    WebMock.disable_net_connect!(allow_localhost: true)
  end

  def teardown
    if HAVE
      WebMock.reset!
      WebMock.disable!
    end
    super
  end

  def client(**more)
    skip "webmock is not installed (docs/DEVELOPMENT.md)" unless HAVE

    Deployment::GitHubClient.new(build_config(tmpdir, "deployment" => { "repository" => "someone/game" }.merge(more.transform_keys(&:to_s))))
  end

  def json(body, status: 200) = { status: status, body: JSON.generate(body), headers: { "Content-Type" => "application/json" } }

  # Needs no gem: the guard in test_helper.rb.
  def test_no_test_can_reach_the_internet
    WebMock.disable! if HAVE # (which would refuse first)
    err = assert_raises(LocalHTTPOnly::Blocked) { Net::HTTP.get(URI("http://example.com/")) }
    assert_match(/may not use the internet/, err.message)
    server = TCPServer.new("127.0.0.1", 0)
    t = Thread.new { s = server.accept; s.readpartial(500); s.write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"); s.close }
    assert_equal "ok", Net::HTTP.get(URI("http://127.0.0.1:#{server.addr[1]}/")), "this machine is allowed"
    t.join
  ensure
    server&.close
  end

  def test_releases_are_read
    c = client
    ask = stub_request(:get, %r{\A#{REPO}/releases}).to_return(json([{ "tag_name" => "v9.9.9", "name" => "Nine", "body" => "news", "assets" => [] }]))
    assert_equal ["v9.9.9"], c.list_releases.map { |r| r["tag"] || r["tag_name"] || r["ref"] }
    assert_requested ask
  end

  def test_a_time_out_is_an_error_of_ours
    c = client
    stub_request(:get, %r{\A#{REPO}/}).to_timeout
    err = assert_raises(Error) { c.list_releases }
    assert_match(/network|time/i, err.message)
  end

  def test_malformed_answers
    c = client
    stub_request(:get, %r{\A#{REPO}/}).to_return(status: 200, body: "<html>not json")
    assert_raises(Error) { c.list_releases }
  end

  def test_rate_limits_and_outages
    c = client
    stub_request(:get, %r{\A#{REPO}/}).to_return(json({ "message" => "API rate limit exceeded" }, status: 403))
    assert_match(/403.*rate limit/m, assert_raises(Error) { c.list_releases }.message)
    stub_request(:get, %r{\A#{REPO}/}).to_return(status: 503, body: "down")
    assert_match(/503/, assert_raises(Error) { c.list_releases }.message)
  end

  def test_downloads_follow_githubs_redirect_and_leave_nothing_behind_when_they_fail
    c = client
    dest = File.join(tmpdir, "r.tar.gz")
    stub_request(:get, "#{REPO}/tarball/abc").to_return(status: 302, headers: { "Location" => "https://codeload.github.com/x/abc" })
    stub_request(:get, "https://codeload.github.com/x/abc").to_return(status: 200, body: "archive bytes")
    got = c.download_archive(url: "#{REPO}/tarball/abc", dest_path: dest)
    assert_equal ["archive bytes", 13], [File.binread(dest), got["bytes"]]
    FileUtils.rm_f(dest)
    assert_raises(ValidationError) { c.download_archive(url: "#{REPO}/tarball/abc", dest_path: dest, expected_sha256: "0" * 64) }
    stub_request(:get, "https://codeload.github.com/x/abc").to_return(status: 302, headers: { "Location" => "https://evil.example/abc" })
    assert_raises(Error) { c.download_archive(url: "#{REPO}/tarball/abc", dest_path: dest) }
    assert_empty Dir.children(File.dirname(dest)), "no partial file"
  end

  # (A Discord or Slack relay is reached the same way: an approved host.)
  def test_the_webhook
    c = client(notify_url: "https://hooks.example.net/x", allowed_hosts: ["hooks.example.net"])
    hook = stub_request(:post, "https://hooks.example.net/x").with(body: { "event" => "deployed" }).to_return(status: 204)
    assert c.send_notification({ "event" => "deployed" })
    assert_requested hook
    stub_request(:post, "https://hooks.example.net/x").to_return(status: 500)
    refute c.send_notification({ "event" => "deployed" }), "a webhook that fails never stops a deployment"
    stub_request(:post, "https://hooks.example.net/x").to_timeout
    refute c.send_notification({ "event" => "deployed" })
  end
end
