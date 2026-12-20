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

  def run_client(messages)
    skip "Node.js is not installed" unless NODE
    out, err, st = Open3.capture3(NODE, File.join(YamiMUD::ROOT, "test/webclient_harness.js"), JSON.generate(messages))
    assert st.success?, err
    JSON.parse(out)
  end

  def test_the_combat_hud_draws_what_gmcp_says
    r = run_client([
                     ["Char.Combat", { "engaged" => true, "target" => { "name" => "Ashmaw", "health" => 40 },
                                       "boss" => { "name" => "Ashmaw", "label" => "WORLD BOSS", "health" => 40, "phase" => 2, "phase_label" => "Enraged",
                                                   "target" => "Kael", "notes" => ["Stronger: night"] },
                                       "effects" => [{ "name" => "Fortified", "kind" => "buff", "left" => 12 },
                                                     { "name" => "Deep cut", "kind" => "bleeding", "stacks" => 2 }],
                                       "cooldowns" => { "ad_riving_cut" => 4 }, "cooldown_names" => { "ad_riving_cut" => "Riving Cut" } }],
                     ["Party.Members", { "members" => [{ "name" => "Vex", "online" => true, "here" => true, "fighting" => true,
                                                         "resources" => [{ "id" => "health", "value" => 42, "max" => 60 }] }] }],
                     ["Companion.List", { "companions" => [{ "id" => "n-1", "name" => "a bulwark hound" }] }],
                     ["Companion.Status", { "companions" => [{ "id" => "n-1", "health" => 80 }] }]
                   ])
    assert_empty r["errors"]
    t = r["combat_text"]
    assert_includes t, "WORLD BOSS: Ashmaw 40% · Phase II — Enraged · Target Kael · Stronger: night"
    assert_includes r["combat"], 'style="width:40%"', "the boss bar"
    assert_includes t, "Fortified 12s"
    assert_includes t, "Deep cut ×2"
    assert_includes t, "Riving Cut 4s", "cooldowns by name, not id"
    refute_includes t, "ad_riving_cut"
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
end
