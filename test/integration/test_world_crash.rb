# frozen_string_literal: true

require_relative "test_crash"

# World-building changes are durable when acknowledged: publishing a draft
# (area file + revision + draft removal in one transaction), draft edits,
# zones and environmental conditions all survive SIGKILL.
class TestWorldCrash < TestCrash
  # Reuse the server harness only, not TestCrash's own tests.
  TestCrash.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  def setup
    super
    stop_server
    cfg = YAML.load_file(@config)
    cfg["game"]["content_packs"] = %w[example worldkit]
    File.write(@config, YAML.dump(cfg))
    start_server
  end

  def owner_login(first: false)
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

  def test_acknowledged_world_building_survives_sigkill
    a = owner_login(first: true)
    a.cmd("draft start sanctum", "Draft of sanctum started")
    a.cmd("redit set name Crash Hall", "name = Crash Hall")
    a.cmd("redit set terrain forest", "terrain = forest")
    a.cmd("draft publish Before the crash", "Published sanctum as revision 2")
    a.cmd("draft start sanctum", "Draft of sanctum started")
    a.cmd("redit set name Pending Hall", "name = Pending Hall")
    a.cmd("zcreate universe verse - Verse", "Created universe 'verse'")
    a.cmd("envset condition area:sanctum foggy", "Condition foggy set")
    a.cmd("sedit bakery create", "Created shop bakery")
    stop_server("KILL") # no shutdown save: only what was acknowledged
    start_server
    b = owner_login
    b.cmd("draft stop", "live world")
    b.cmd("look", "Crash Hall")
    b.cmd("envinfo", /"terrain"=>"forest".*\n(.|\n)*foggy/)
    b.cmd("draft list", /sanctum\s+edit/)
    b.cmd("draft diff sanctum", /~ room sanctum:hall: name(.|\n)*\+ shop bakery/) # made in draft mode
    b.cmd("revision list sanctum", /1 .*baseline(.|\n)*2 .*publish.*Before the crash/)
    b.cmd("zlist", "verse universe")
    b.cmd("integrity", "World integrity OK")
  end

  # 0.9.0: interactive state is durable once acknowledged too: a mechanism's
  # state, a harvested resource, a limited shop's stock and money, and the
  # effects and history of a dialogue.
  def test_acknowledged_interactions_survive_sigkill
    a = owner_login(first: true)
    a.cmd("oedit lever create", "Created")
    a.cmd(%(oedit lever set mechanism {"states": ["up", "down"], "actions": {"pull": {"to": "down"}}}), "mechanism =")
    a.cmd("oedit ore create", "Created")
    a.cmd("oedit ore set value 6", "value = 6")
    a.cmd("oedit vein create", "Created")
    a.cmd(%(oedit vein set resource {"yields": "sanctum:ore", "quantity": 3, "max": 3}), "resource =")
    a.cmd("sedit stall create", "Created shop stall")
    a.cmd("sedit stall set room sanctum:hall", "room =")
    a.cmd("sedit stall set sells sanctum:ore", "sells =")
    a.cmd(%(sedit stall set stock {"sanctum:ore": 5}), "stock =")
    a.cmd("sedit stall set wallet 50", "wallet = 50")
    a.cmd("medit oracle create", "Created")
    a.cmd("medit oracle set keywords +oracle", "keywords")
    a.cmd("medit oracle set dialogue fate", "dialogue = fate")
    a.cmd("recedit dialogue fate in global create", "Created")
    a.cmd(%(recedit dialogue fate in global set nodes {"a": {"text": "Choose.", "choices": [{"text": "Yes", "to": "b"}]}, "b": {"text": "So be it.", "do": ["set_flag:chosen", "pay:7"], "end": true}}), "nodes =")
    %w[lever vein oracle].each { |o| a.cmd("spawn sanctum:#{o}", o) }
    a.cmd("drop lever", "You drop")
    a.cmd("drop vein", "You drop")
    a.cmd("pull lever", "It is now down")
    a.cmd("gather vein", "You gather ore")
    a.cmd("grant aria 100", "Aria now has 100 coins")
    a.cmd("buy ore 2", "You buy 2 x ore")
    a.cmd("talk oracle", "1. Yes")
    a.cmd("1", "So be it.")
    stop_server("KILL")
    start_server
    b = owner_login
    b.cmd("mech lever", '"state"=>"down"')
    b.cmd("mech vein", "resource: 2/3")
    b.cmd("shopstate stall", /wallet 62(.|\n)*sanctum:ore\s+3/)
    b.cmd("inventory", "ore")
    b.cmd("talk oracle", "1. Yes") # history and NPC are intact
    b.cmd("bye", "You end")
    b.cmd("balance", "You have 95 coins") # 100 - 2 x 6 + 7 from the dialogue
    b.cmd("integrity", "World integrity OK")
  end
end
