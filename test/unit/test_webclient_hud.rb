# frozen_string_literal: true

require_relative "../test_helper"
require "open3"
require "json"

# (1.0.12) The web client's combat HUD (public/webclient.html), run under
# Node (test/webclient_harness.js) with the GMCP a server sends: a boss's
# bar, phase, target and notes; effects with time left and stacks;
# cooldowns by name; the party's vitals and companions' health; text size
# kept in the browser. Everything comes from structured GMCP, never from
# narration.
class TestWebclientHud < Minitest::Test
  NODE = ENV["NODE"] || %w[node nodejs].find { |n| system("command -v #{n} > /dev/null 2>&1") }

  def run_client(messages, wait = 0)
    skip "Node.js is not installed" unless NODE
    out, err, st = Open3.capture3(NODE, File.join(YamiMUD::ROOT, "test/webclient_harness.js"), JSON.generate(messages), wait.to_s)
    assert st.success?, err
    JSON.parse(out)
  end

  def test_the_combat_hud_draws_what_gmcp_says
    r = run_client([
                     ["Char.Combat", { "engaged" => true, "target" => { "name" => "Grimjaw", "health" => 40 },
                                       "boss" => { "name" => "Grimjaw", "label" => "WORLD BOSS", "health" => 40, "phase" => 2, "phase_label" => "Enraged",
                                                   "target" => "Kael", "notes" => ["Stronger: night"] },
                                       "effects" => [{ "name" => "Fortified", "kind" => "buff", "left" => 12 },
                                                     { "name" => "Deep cut", "kind" => "bleeding", "stacks" => 2 }],
                                       "cooldowns" => { "crescent_strike" => 4 }, "cooldown_names" => { "crescent_strike" => "Crescent Strike" } }],
                     ["Party.Members", { "members" => [{ "name" => "Vex", "online" => true, "here" => true, "fighting" => true,
                                                         "resources" => [{ "id" => "health", "value" => 42, "max" => 60 }] }] }],
                     ["Companion.List", { "companions" => [{ "id" => "n-1", "name" => "a bulwark hound" }] }],
                     ["Companion.Status", { "companions" => [{ "id" => "n-1", "health" => 80 }] }]
                   ])
    assert_empty r["errors"]
    t = r["combat_text"]
    assert_includes t, "WORLD BOSS: Grimjaw 40% · Phase II — Enraged · Target Kael · Stronger: night"
    assert_includes r["combat"], 'style="width:40%"', "the boss bar"
    assert_includes t, "Fortified 12s"
    assert_includes t, "Deep cut ×2"
    assert_includes t, "Crescent Strike 4s", "cooldowns by name, not id"
    refute_includes t, "crescent_strike"
    assert_equal "Vex 70% ⚔ a bulwark hound 80%", r["party_text"]
    assert_equal "16px", r["font"], "text size: one step up, kept in the browser"
    assert_equal "16", r["stored"]["yami.font"]
  end

  # Out of combat the HUD is empty; an ordinary foe has a condition word
  # and no bar, as the server sends it.
  def test_an_ordinary_foe_and_peace
    r = run_client([["Char.Combat", { "engaged" => true, "target" => { "name" => "a sand jackal", "condition" => "wounded", "distance" => "melee" } }]])
    assert_includes r["combat_text"], "Target a sand jackal (wounded, melee)"
    refute_includes r["combat"], "boss"
    r = run_client([["Char.Combat", { "engaged" => true, "target" => { "name" => "a sand jackal" } }], ["Char.Combat", { "engaged" => false }]])
    assert_equal "", r["combat"]
  end

  # (1.0.16) Techniques: the automatic techniques' switch and statuses, a
  # button per shortcut; every button sends an ordinary command.
  def test_the_techniques_row
    r = run_client([
                     ["Char.Autotech", { "on" => true, "profile" => "Boss", "entries" => [
                       { "name" => "Regenerative Surge", "priority" => 1, "enabled" => true, "status" => "conditions", "status_text" => "Conditions not met" },
                       { "name" => "Twin Fang", "priority" => 2, "enabled" => true, "status" => "ready", "status_text" => "Ready" }
                     ] }],
                     ["Char.Techniques", { "techniques" => [{ "name" => "Twin Fang", "aliases" => ["tf"], "ready" => true, "cooldown" => 0 },
                                                            { "name" => "<b>Crescent</b> Strike", "aliases" => ["rc"], "ready" => false, "cooldown" => 4 }] }]
                   ])
    assert_empty r["errors"]
    assert_equal "Auto on | 1. Regenerative Surge: Conditions not met | 2. Twin Fang: Ready | TF | RC", r["techs_text"]
    assert_includes r["techs_titles"], "<b>Crescent</b> Strike (4s)", "names are text, never markup"
    assert_equal ["autotech off\n"], r["clicked"], "the switch sends the command a text client types"
    r = run_client([])
    assert_equal "", r["techs_text"], "nothing until the game sends techniques"
  end

  # (1.0.18) A cooldown counts down in the client between messages; a
  # technique that can't be used for another reason stays dimmed.
  def test_technique_buttons_count_down
    list = [["Char.Techniques", { "techniques" => [
      { "name" => "Crescent Strike", "aliases" => ["rc"], "usable" => true, "ready" => false, "cooldown" => 4 },
      { "name" => "Blade Dance", "aliases" => ["bd"], "usable" => false, "ready" => false, "cooldown" => 0 }
    ] }]]
    r = run_client(list)
    assert_equal ["Crescent Strike (4s)", "Blade Dance"], r["techs_titles"]
    assert_equal %w[cd cd], r["techs_classes"]
    r = run_client(list, 2)
    assert_empty r["errors"]
    assert_equal "Crescent Strike (2s)", r["techs_titles"].first, "two seconds later"
    r = run_client(list, 5)
    assert_equal ["Crescent Strike", "Blade Dance"], r["techs_titles"]
    # (1.0.20) a tick that comes long after the cooldown (a background tab) still clears it
    r = run_client(list, 90)
    assert_equal ["Crescent Strike", "Blade Dance"], r["techs_titles"], "a late tick still redraws"
    assert_equal ["", "cd"], r["techs_classes"], "ready once it is over; the other still not usable"
  end

  # (1.0.28) the server's list of its packages means nothing to the page:
  # nothing is drawn, answered or broken
  def test_the_servers_list_of_packages_is_ignored
    combat = ["Char.Combat", { "engaged" => false }]
    quiet = run_client([combat])
    told = run_client([["Core.Supports.Set", ["Char.Combat 1", "Room.Info 1"]], combat])
    assert_empty told["errors"]
    assert_equal quiet, told
  end
end
