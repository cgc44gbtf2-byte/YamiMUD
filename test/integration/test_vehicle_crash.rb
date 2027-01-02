# frozen_string_literal: true

require_relative "test_crash"

# Vehicles with the real launcher in a child process, killed with SIGKILL
# while everything is in play: a carrier with a fighter docked in its bay,
# a jeep driving a route with a passenger aboard, a drone under remote
# control, and a mech being built from a blueprint with its materials
# reserved. After the restart nothing exists twice (vehicles, components,
# materials), occupants, interiors and docking agree, the route carries
# on, remote control has lapsed, and construction finishes exactly once.
class TestVehicleCrash < TestCrash
  # Reuse the server harness only, not TestCrash's own tests.
  TestCrash.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  def setup
    super
    stop_server
    cfg = YAML.load_file(@config)
    cfg["game"]["content_packs"] = %w[example worldkit rpg resources equipment combat vehicles]
    cfg["game"]["strict_content"] = true
    cfg["game"]["content_packs"] << "crashbp"
    FileUtils.mkdir_p(File.join(@root, "content", "crashbp"))
    File.write(File.join(@root, "content", "crashbp", "pack.rb"), <<~RUBY)
      vehicle_blueprint :crash_frame, name: "Crash frame", chassis: "motorpool:mech_frame", station: :workbench do
        component :mech_right_arm, "motorpool:autocannon"
        stage "Frame", seconds: 6, materials: { "armory:iron_ingot" => 2 }
        stage "Systems", seconds: 2
      end
      vehicle_blueprint :quick_frame, name: "Quick frame", chassis: "motorpool:mech_frame", station: :workbench do
        component :mech_head, "motorpool:sensor_pod"
        stage "Frame", seconds: 1, materials: { "armory:iron_ingot" => 1 }
      end
    RUBY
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

  # Every saved object (players, area states, vehicle interiors), by id,
  # with where it was found: nothing may be saved twice.
  def saved_objects
    found = Hash.new { |h, k| h[k] = [] }
    walk = lambda do |node, file|
      case node
      when Hash
        found[node["id"]] << [file, node["proto_id"]] if node["id"].is_a?(String) && node["proto_id"]
        node.each_value { |v| walk.(v, file) }
      when Array then node.each { |v| walk.(v, file) }
      end
    end
    Dir.glob(File.join(@root, "data", "{players,world/state}", "**", "*.json")).each do |f|
      walk.(JSON.parse(File.read(f)), File.basename(f))
    end
    found
  end

  def protos(objs, proto) = objs.select { |_, l| l.first[1] == proto }.keys

  # A vehicle's id, from the staff list.
  def vid(c, name)
    c.cmd("vehicleadmin list", /(v-[a-z0-9]+) [^\n]*#{name}/)[/(v-[a-z0-9]+) [^\n]*#{name}/, 1]
  end

  def test_vehicles_in_play_survive_sigkill
    a = owner(first: true)
    b = create("Bob", "Bree")
    a.cmd("transfer bree motorpool:garage", "> ")

    # A carrier with a fighter docked in its hangar.
    a.cmd("goto motorpool:runway", "> ")
    a.cmd("vehicleadmin spawn motorpool:corvette", "Spawned")
    a.cmd("vehicleadmin spawn motorpool:starfighter", "Spawned")
    ship = vid(a, "corvette")
    fighter = vid(a, "starfighter")
    a.cmd("vehicleadmin owner #{ship} aria", "owner")
    a.cmd("vehicleadmin owner #{fighter} aria", "owner")
    a.cmd("pilot starfighter", "> ")
    a.cmd("start", "> ")
    a.cmd("dock corvette", /dock/i)
    a.cmd("dismount", "> ")

    # A jeep driving a route, its driver aboard.
    a.cmd("goto motorpool:garage", "> ")
    a.cmd("vehicleadmin spawn motorpool:jeep", "Spawned")
    jeep = vid(a, "jeep")
    a.cmd("vehicleadmin owner #{jeep} aria", "owner")
    a.cmd("board jeep", /jeep/)
    a.cmd("vehicle share bree all", "Done.")
    a.cmd("dismount", /climb|get/)
    b.cmd("pilot jeep", /take the controls|get (in|on)/i)
    b.cmd("start", "> ")
    b.cmd("vehicle move offroad", "> ")
    b.cmd("navigate motorpool:field", /route|steps|autopilot/i)

    # A drone under remote control.
    a.cmd("goto motorpool:yard", "> ")
    a.cmd("vehicleadmin spawn motorpool:drone", "Spawned")
    drone = vid(a, "drone")
    a.cmd("vehicleadmin owner #{drone} aria", "owner")
    a.cmd("remote drone", "You take remote control")

    # A vehicle under construction, its materials reserved.
    a.cmd("goto motorpool:mechbay", "> ")
    3.times { a.cmd("spawn armory:iron_ingot", "> ") }
    a.cmd("construct crash_frame", /You work on Crash frame/)
    a.cmd("drop ingot", /You drop/) # the free one; the reserved two can't go

    a.cmd("saveall", "Saved") # (and then more happens before the crash)
    b.cmd("look", "> ")
    sleep 1.5 # the jeep is under way, the stage is running
    stop_server("KILL") # no shutdown save: only what was acknowledged

    objs = saved_objects
    assert_empty objs.select { |_, l| l.size > 1 }, "nothing saved twice"
    assert_equal 4, %w[corvette starfighter jeep drone].sum { |n| protos(objs, "motorpool:#{n}").size }
    assert_empty protos(objs, "motorpool:mech_frame"), "the mech isn't built before its stages are"
    assert_equal 2, protos(objs, "motorpool:laser_turret").size, "the corvette's components, once each"
    ingots = protos(objs, "armory:iron_ingot")
    refute_empty ingots

    start_server
    a = owner
    list = vlist(a)
    assert_match(/4 vehicles/, list)
    assert_match(/starfighter\s+vint_\w+:hangar/, list, "the fighter is still docked in the carrier's bay")
    assert_match(/You are building Crash frame|Crash frame: stage 1 of 2 \((working|ready)\)/, a.cmd("construct status", /stage \d.*\)/))
    inv = a.cmd("inventory", /ingot/)
    assert_match(/ingot/, inv)
    assert_match(/construction/, a.cmd("drop ingot", /construction|You drop/), "the materials are still reserved")
    drone_view = a.cmd("vehicleadmin show #{drone}", /Mobility/)
    refute_match(/Mode: remote/, drone_view, "remote control lapsed: the operator went down with the server")
    assert_match(/Mode: autonomous/, drone_view)
    a.cmd("remote drone", "You take remote control") # and it can be taken again
    a.cmd("remote release", /release|let go|You stop/i)

    # The jeep's autopilot carries on along its route. Its driver went down
    # with the server, which is a logout at that moment: a driver in an
    # outside seat steps off where they were saved, and the jeep's crew
    # list and the character's own link agree on it.
    wait_until(30) { vlist(a)[/jeep\s+(\S+)/, 1] == "motorpool:field" }
    b = login("Bob", "Bree")
    assert_match(/aren't aboard/, b.cmd("vehicle", /aboard|Mobility/))
    assert_match(/Garage/, b.cmd("look", /Exits/))
    refute_match(/Bree/, a.cmd("vehicleadmin show #{jeep}", /Mobility/), "and the jeep doesn't list her")

    # Construction finishes exactly once, with what was reserved.
    wait_until(20) { a.cmd("construct status", /building|stage \d.*\)/).include?("aren't building") }
    list = vlist(a)
    assert_match(/5 vehicles/, list)
    assert_equal 1, list.scan(/scout mech/).size
    a.cmd("saveall", "Saved")
    objs = saved_objects
    assert_empty objs.select { |_, l| l.size > 1 }, "nothing saved twice"
    assert_equal 1, protos(objs, "motorpool:mech_frame").size
    assert_equal 1, protos(objs, "armory:iron_ingot").size, "the two reserved ingots went into it; the free one is left"
    assert_match(/World integrity OK/, a.cmd("integrity", /World integrity \w+/))
  end

  # A live copyover (the new process takes over the connections): the same
  # world in play comes through whole, and what belongs to sessions that
  # carry on (a driver's seat and controls, remote control, a build) carries
  # on with them.
  def test_vehicles_in_play_survive_copyover
    a = owner(first: true)
    b = create("Bob", "Bree")
    a.cmd("transfer bree motorpool:garage", "> ")
    a.cmd("goto motorpool:runway", "> ")
    a.cmd("vehicleadmin spawn motorpool:corvette", "Spawned")
    a.cmd("vehicleadmin spawn motorpool:starfighter", "Spawned")
    ship = vid(a, "corvette")
    fighter = vid(a, "starfighter")
    a.cmd("vehicleadmin owner #{ship} aria", "owner")
    a.cmd("vehicleadmin owner #{fighter} aria", "owner")
    a.cmd("pilot starfighter", "> ")
    a.cmd("start", "> ")
    a.cmd("dock corvette", /dock/i)
    a.cmd("dismount", "> ")
    a.cmd("goto motorpool:garage", "> ")
    a.cmd("vehicleadmin spawn motorpool:jeep", "Spawned")
    jeep = vid(a, "jeep")
    a.cmd("vehicleadmin owner #{jeep} aria", "owner")
    a.cmd("spawn motorpool:apple", "> ")
    a.cmd("board jeep", /jeep/)
    a.cmd("vehicle share bree all", "Done.")
    a.cmd("cargo put apple", "Stowed.")
    a.cmd("dismount", /climb|get/)
    b.cmd("pilot jeep", /take the controls|get (in|on)/i)
    b.cmd("start", "> ")
    b.cmd("vehicle move offroad", "> ")
    b.cmd("navigate motorpool:field", /route|steps|autopilot/i)
    a.cmd("goto motorpool:yard", "> ")
    a.cmd("vehicleadmin spawn motorpool:drone", "Spawned")
    drone = vid(a, "drone")
    a.cmd("vehicleadmin owner #{drone} aria", "owner")
    a.cmd("remote drone", "You take remote control")
    a.cmd("goto motorpool:mechbay", "> ")
    3.times { a.cmd("spawn armory:iron_ingot", "> ") }
    a.cmd("construct crash_frame", /You work on Crash frame/)

    a.send_line("copyover")
    a.expect("Hot reboot complete", timeout: 30)
    b.expect("Hot reboot complete", timeout: 30)

    objs = saved_objects
    assert_empty objs.select { |_, l| l.size > 1 }, "nothing saved twice"
    list = vlist(a)
    assert_match(/4 vehicles/, list)
    assert_match(/starfighter\s+vint_\w+:hangar/, list, "still docked")
    # Remote control: the operator's session carried on, and so does it.
    mine = a.cmd("vehicle", /not aboard|Mobility/)
    assert_match(/patrol drone/, mine)
    assert_match(/Mode: remote/, mine)
    # The driver is still aboard, at the controls, and the route carries on.
    jv = b.cmd("vehicle", /position\.|Mobility/)
    assert_match(/Aboard: Driver: Bree/, jv)
    assert_match(/Cargo: 1 item/, jv)
    wait_until(30) { vlist(a)[/jeep\s+(\S+)/, 1] == "motorpool:field" }
    assert_match(/Open Fields/, b.cmd("look", /Open Fields/), "she went with it")
    # The build carries on and finishes once.
    assert_match(/ingot/, a.cmd("inventory", /ingot/))
    wait_until(20) { a.cmd("construct status", /building|stage \d.*\)/).include?("aren't building") }
    list = vlist(a)
    assert_match(/5 vehicles/, list)
    assert_equal 1, list.scan(/scout mech/).size
    a.cmd("saveall", "Saved")
    objs = saved_objects
    assert_empty objs.select { |_, l| l.size > 1 }
    assert_equal 1, protos(objs, "armory:iron_ingot").size
    assert_equal 1, protos(objs, "motorpool:apple").size
    assert_match(/World integrity OK/, a.cmd("integrity", /World integrity \w+/))
  end

  # Killed the moment a build finishes: the vehicle and the project being
  # done are saved together, so it is neither lost nor built again, and
  # its materials are neither returned nor kept reserved.
  def test_a_finished_build_is_neither_lost_nor_repeated_by_sigkill
    a = owner(first: true)
    a.cmd("goto motorpool:mechbay", "> ")
    2.times { a.cmd("spawn armory:iron_ingot", "> ") }
    a.cmd("construct quick_frame", /You work on Quick frame/)
    a.expect("is finished!", timeout: 10)
    stop_server("KILL")
    objs = saved_objects
    assert_empty objs.select { |_, l| l.size > 1 }
    assert_equal 1, protos(objs, "motorpool:mech_frame").size
    assert_equal 1, protos(objs, "motorpool:sensor_pod").size
    assert_equal 1, protos(objs, "armory:iron_ingot").size
    start_server
    a = owner
    sleep 2 # (anything that would build it again has had its chance)
    list = vlist(a)
    assert_match(/\b1 vehicle\b/, list)
    assert_match(/aren't building/, a.cmd("construct status", /building|stage \d.*\)/))
    a.cmd("drop ingot", "You drop") # the one left over is free
    assert_match(/World integrity OK/, a.cmd("integrity", /World integrity \w+/))
  end

  # The whole staff list (up to the prompt after it).
  # (other news, such as a construction finishing, may arrive between the list and the prompt)
  def vlist(c) = c.cmd("vehicleadmin list", /\d+ vehicles?\s*\n(?:\s+v-[^\n]*\n)+(?:[^\n]*\n)*?\s*<HP/)

  def wait_until(seconds)
    deadline = Time.now + seconds
    until yield
      flunk "timed out" if Time.now > deadline
      sleep 0.5
    end
  end
end
