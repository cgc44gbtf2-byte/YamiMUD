# frozen_string_literal: true

require_relative "support"

# (1.0.14) Output nobody typed for shares one prompt (server.prompt_quiet,
# server.prompt_hold); the reply to a command is prompted at once.
class TestPromptRuns < Minitest::Test
  include IntegrationHelpers

  def boot(server = {})
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
    start_engine(@root, { "game" => { "content_packs" => ["example"], "start_room" => "sanctum:hall", "strict_content" => true },
                          "server" => server })
  end

  def prompts(text) = text.scan(/> /).size

  def test_a_run_of_tells_shares_one_prompt
    boot
    a = new_player("Alice", "Aria")
    b = new_player("Bobby", "Brom")
    a.drain(1.5)
    5.times { |i| b.send_line("tell aria line #{i}") }
    b.drain(0.5)
    out = a.expect("line 4")
    out += a.drain(1.5)
    assert_equal 1, prompts(out), "one prompt after the run: #{out.inspect}"
    assert_match(/line 4.*\n.*> \z/m, out.rstrip + " ", "the prompt follows the run")
    refute_match(/\n\s*\n/, out, "no blank lines inside the run")

    # a reply is prompted at once, with the display gap
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    a.cmd("look", "> ", timeout: 2)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - t, :<, 0.6
  end

  def test_a_long_run_still_gets_a_prompt_and_zero_restores_the_old_way
    boot("prompt_quiet" => 0.8, "prompt_hold" => 1.0)
    a = new_player("Alice", "Aria")
    b = new_player("Bobby", "Brom")
    a.drain(1.5)
    # a tell every 0.4 s for 3 s: never quiet for 0.8 s, so the hold decides
    8.times do |i|
      b.send_line("tell aria tick #{i}")
      sleep 0.4
    end
    out = a.drain(1.5)
    assert_operator prompts(out), :>=, 2, "a prompt at least every second: #{out.inspect}"
    assert_operator prompts(out), :<=, 5
  end

  # (1.0.34) The banner is output nobody typed for, but no run follows it.
  # With a quiet time of 5 s, only a prompt that doesn't wait comes in 2.
  def test_the_login_prompt_does_not_wait
    boot("prompt_quiet" => 5, "prompt_hold" => 5)
    s = TCPSocket.new("127.0.0.1", @engine.server.port)
    got = +""
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    until got.include?("Account name:") || Process.clock_gettime(Process::CLOCK_MONOTONIC) - t > 2
      got << s.read_nonblock(4096, exception: false).then { |d| d.is_a?(String) ? d.b.scrub("") : "" } if s.wait_readable(0.05)
    end
    assert_includes got, "Account name:"
  ensure
    s&.close
  end

  def test_zero_prompts_after_every_line
    boot("prompt_quiet" => 0)
    a = new_player("Alice", "Aria")
    b = new_player("Bobby", "Brom")
    a.drain(1.5)
    3.times do |i|
      b.send_line("tell aria line #{i}")
      sleep 0.3
    end
    out = a.drain(1.0)
    assert_equal 3, prompts(out), out.inspect
  end
end
