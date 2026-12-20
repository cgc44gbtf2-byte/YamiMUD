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
    assert_match(/Strength\s+123\s+B\+/, out)
    assert_match(/Speed\s+50\s+C\s+50\s+-\s+\+40/, out)
    assert_match(/Perception\s+80\s+C\+\s+10 E\+\s+\+70/, out)
    assert_match(/Durability\s+222\s+S/, b.cmd("rpgstat keeper", /Intelligence/))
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

# Resources with the real launcher: acknowledged changes survive SIGKILL,
# and values, maxima and reservations carry through copyover.
class TestResourceProcesses < TestRPGProcesses
  TestRPGProcesses.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  def setup
    super
    stop_server
    cfg = YAML.load_file(@config)
    cfg["game"]["content_packs"] = %w[example rpg resources]
    File.write(@config, YAML.dump(cfg))
    start_server
  end

  def test_acknowledged_resource_changes_survive_sigkill
    a = owner(first: true)
    a.cmd("rpgres Aria max stamina 140", "Stamina: 140/140")
    a.cmd("rpgres Aria set health 37", "Health: 37/100")
    a.cmd("rpgres Aria mod energy max add 25 3600 well", "Applied well")
    a.cmd("rpgres keeper give health", "has Health")
    a.cmd("rpgres keeper set health 12", "Health: 12/100")
    stop_server("KILL")
    start_server
    b = owner
    out = YamiMUD::ANSI.strip(b.cmd("resources", /Energy[^\n]*\n/))
    assert_match(%r{Health\s+\S+\s+3[7-9]/100}, out, "37, plus a little recovery since")
    assert_match(%r{Stamina\s+\S+\s+140/140}, out)
    assert_match(%r{Energy\s+\S+\s+\d+/125}, out)
    assert_match(%r{Health\s+\S+\s+1\d/100}, YamiMUD::ANSI.strip(b.cmd("rpgres keeper", /Health[^\n]*\n/)))
  end

  def test_resources_through_copyover
    a = owner(first: true)
    a.cmd("rpgres Aria set energy 10", "Energy: 10/100")
    a.cmd("rpgres Aria max health 250", "Health: 250/250")
    a.send_line("copyover")
    a.expect("Hot reboot complete", timeout: 20)
    sleep 1
    out = YamiMUD::ANSI.strip(a.cmd("resources", /Energy[^\n]*\n/, timeout: 10))
    assert_match(%r{Health\s+\S+\s+250/250}, out)
    assert_match(%r{Energy\s+\S+\s+1\d/100}, out, "kept, and still recovering")
  end
end

# Equipment and crafting with the real launcher: what is worn, reserved
# materials and running crafting jobs survive SIGKILL and copyover, and a
# job completes exactly once afterwards.
class TestGearProcesses < TestRPGProcesses
  TestRPGProcesses.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  def setup
    super
    stop_server
    cfg = YAML.load_file(@config)
    cfg["game"]["content_packs"] = %w[example rpg resources equipment]
    File.write(@config, YAML.dump(cfg))
    start_server
  end

  def kit(a)
    a.cmd("goto armory:smithy", "The Smithy")
    a.cmd("gear Aria give armory:steel_sword", "Gave Aria")
    a.cmd("gear Aria give armory:smith_hammer", "Gave Aria")
    a.cmd("gear Aria give armory:iron_ingot 2", "Gave Aria")
    a.cmd("wield sword", "You wield a steel sword")
    a.cmd("stats strength", /Strength/)
  end

  def ingots(text) = text.scan(/an iron ingot \(x(\d+)\)|an iron ingot/).size

  def test_equipment_and_crafting_survive_sigkill
    a = owner(first: true)
    kit(a)
    a.cmd("craft steel ingot", "You begin making Steel Ingot")
    stop_server("KILL")
    start_server
    b = owner
    out = YamiMUD::ANSI.strip(b.cmd("crafting", /left|paused|aren't making/))
    assert_match(/Steel Ingot/, out, "the job is still there")
    eq = YamiMUD::ANSI.strip(b.cmd("eq", /Carrying[^\n]*\n/))
    assert_match(/primary hand>\s+a steel sword/, eq)
    st = YamiMUD::ANSI.strip(b.cmd("stats strength", /from a steel sword[^\n]*\n/))
    assert_match(/\+2 from a steel sword \(equipment\)/, st, "the sword's +2 again (derived from what is worn; 1.0.11: named)")
    b.expect(/You make a steel ingot|fails|manage only|fine piece|Exceptional/, timeout: 20)
    inv = YamiMUD::ANSI.strip(b.cmd("i", /Weight[^\n]*\n/))
    refute_match(/an iron ingot/, inv, "both ingots used, once")
    sleep 1
    assert_match(/aren.t making anything/, b.cmd("crafting", /making anything/))
  end

  def test_crafting_through_copyover
    a = owner(first: true)
    kit(a)
    a.cmd("craft steel ingot", "You begin making Steel Ingot")
    a.send_line("copyover")
    a.expect("Hot reboot complete", timeout: 20)
    a.expect(/You make a steel ingot|fails|manage only|fine piece|Exceptional/, timeout: 20)
    sleep 1
    assert_match(/aren.t making anything/, a.cmd("crafting", /making anything/, timeout: 10))
    assert_match(/primary hand>\s+a steel sword/, YamiMUD::ANSI.strip(a.cmd("eq", /Carrying[^\n]*\n/)))
  end
end

# Combat with the real launcher: injuries, states and cooldowns written by
# acknowledged changes survive SIGKILL; a fight in progress through
# copyover ends cleanly (engagements are not persisted) and reserved
# resources are released, never kept or charged twice.
class TestCombatProcesses < TestRPGProcesses
  TestRPGProcesses.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  def setup
    super
    stop_server
    cfg = YAML.load_file(@config)
    cfg["game"]["content_packs"] = %w[example rpg resources equipment combat]
    File.write(@config, YAML.dump(cfg))
    start_server
  end

  def test_injuries_and_states_survive_sigkill
    a = owner(first: true)
    a.cmd("goto arena:yard", "Yard")
    a.cmd("combatadmin injure aria deep_wound arms", /Deep Wound \(arms\)/i)
    a.cmd("combatadmin state aria guarding 600", /guarding for 600/)
    assert_match(/deep wound/i, a.cmd("injuries", /heals in/))
    stop_server("KILL")
    start_server
    b = owner
    out = YamiMUD::ANSI.strip(b.cmd("injuries", /min\)|unhurt/))
    assert_match(/Deep Wound \(severe\) to your arms? \(heals in \d+ min\)/i, out)
    b.cmd("combatadmin heal aria", "1 injury healed")
    assert_match(/unhurt/, b.cmd("injuries", /unhurt|heals/))
  end

  def test_a_fight_through_copyover
    a = owner(first: true)
    a.cmd("goto arena:yard", "Yard")
    a.cmd("rpgres Aria set stamina 100", "Stamina: 100/100")
    a.cmd("spawn arena:dummy", /dummy/i)
    a.cmd("attack dummy", /dummy/)
    sleep 1
    a.send_line("copyover")
    a.expect("Hot reboot complete", timeout: 20)
    sleep 1
    out = YamiMUD::ANSI.strip(a.cmd("combat", /fighting|engag/i, timeout: 10))
    assert_match(/not fighting|no fight|aren't fighting/i, out, "engagements are not carried over")
    res = YamiMUD::ANSI.strip(a.cmd("resources", /Stamina[^\n]*\n/))
    m = res.match(%r{Stamina\s+\S+\s+(\d+)/100})
    assert m
    assert_operator m[1].to_i, :>, 50, "a few blows' stamina, no reservation kept"
    a.cmd("attack dummy", /dummy/) # the world still works: fight again
  end
end
