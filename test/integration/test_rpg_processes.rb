# frozen_string_literal: true

require_relative "test_crash"

# Statistics with the real launcher in a child process: acknowledged changes
# survive SIGKILL (journal and crash recovery), and modifiers follow their
# persistence policies through copyover (exec) and a cold restart.
class TestRPGProcesses < TestCrash
  # Reuse the server harness only, not TestCrash's own tests.
  TestCrash.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  def setup
    super
    stop_server
    cfg = YAML.load_file(@config)
    cfg["game"]["content_packs"] = %w[example rpg]
    File.write(@config, YAML.dump(cfg))
    start_server
  end

  def owner(first: false)
    c = connect
    c.expect("Account name:")
    if first
      c.cmd("Alice", "(y/n)")
      c.cmd("y", "Choose a password:")
      c.cmd("secret123", "Repeat the password:")
      c.cmd("secret123", "Choice:")
      c.cmd("new", "Character name:")
      c.cmd("Aria", "> ")
    else
      c.cmd("Alice", "Password:")
      c.cmd("secret123", "Choice:")
      c.cmd("1", "> ")
    end
    c
  end

  def test_acknowledged_changes_survive_sigkill
    a = owner(first: true)
    a.cmd("rpgstat Aria base strength 123", "Strength: natural 123")
    a.cmd("rpgstat Aria progress speed 40", "Speed: natural 50")
    a.cmd("rpgstat Aria mod perception add 70 3600 vigil", "Applied vigil")
    a.cmd("rpgstat keeper base durability 222", "Durability: natural 222")
    stop_server("KILL") # no shutdown save: only what was acknowledged
    start_server
    b = owner
    out = b.cmd("stats", /Intelligence/)
    assert_match(/Strength\s+123 B\+/, out)
    assert_match(/Speed\s+50 C\s+progression \+40/, out)
    assert_match(/Perception\s+80 C\+\s+natural 10 E\+ 1 modifier/, out)
    assert_match(/Durability\s+222 S/, b.cmd("rpgstat keeper", /Intelligence/))
  end

  def test_modifier_persistence_through_copyover_and_restart
    a = owner(first: true)
    a.cmd("rpgstat Aria mod reflexes add 1 permanent p", "Applied p")
    a.cmd("rpgstat Aria mod reflexes add 10 session s", "Applied s")
    a.cmd("rpgstat Aria mod reflexes add 100 transient t", "Applied t")
    assert_match(/Reflexes\s+121/, a.cmd("stats", /Intelligence/))
    a.send_line("copyover")
    a.expect("Hot reboot complete", timeout: 20)
    sleep 1
    assert_match(/Reflexes\s+21\s/, a.cmd("stats", /Intelligence/, timeout: 10), "copyover keeps session modifiers, drops transient ones")
    a.close
    stop_server
    start_server
    b = owner
    assert_match(/Reflexes\s+11\s/, b.cmd("stats", /Intelligence/), "a cold start drops session modifiers")
  end
end
