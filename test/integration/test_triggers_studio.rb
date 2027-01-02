# frozen_string_literal: true

require_relative "support"
require_relative "studio_front_helpers"

# Triggers, timers, conditions, diagnostics and content files in the Studio:
# the API with its permissions, and the pages themselves.
class TestTriggersStudio < Minitest::Test
  include IntegrationHelpers
  include StudioFrontHelpers

  def setup
    super
    boot_studio
    login("Owner")
    @hall = "sanctum:hall"
    create("trigger", "lamps", { "on" => "after_enter", "target" => "room:hall", "do" => ["message The lamps flicker."] })
    create("timer", "drip", { "target" => "room:hall", "every" => 600, "do" => ["message Drip."] })
    create("condition", "sworn", { "when" => "flag:sworn or faction:guild>=10" })
    publish
  end

  def create(type, id, data, where: "sanctum") = ok(http(:post, "/api/record/create", { "type" => type, "id" => id, "where" => where, "data" => data }))
  def publish(key = "sanctum") = ok(http(:post, "/api/draft/publish", { "key" => key, "area" => key }))

  def test_a_trigger_from_record_to_running_and_back
    t = ok(http(:get, "/api/triggers"))["items"].find { |x| x["id"] == "sanctum:lamps" }
    assert_equal %w[on after_enter room:sanctum:hall], t.values_at("state", "on", "target")
    assert_equal({ "where" => "sanctum", "id" => "lamps" }, t["record"])
    rec = ok(http(:get, "/api/record?type=trigger&id=lamps&where=sanctum"))
    f = field(rec["fields"], "do")
    assert_equal ["list_text", ["message The lamps flicker."]], f.values_at("kind", "json")
    assert_includes field(rec["fields"], "on")["options"], "after_enter"
    ok(http(:post, "/api/record/set", { "type" => "trigger", "id" => "lamps", "where" => "sanctum", "field" => "do", "value" => "message The lamps flare. | condition lit 60" }))
    assert_equal ["message The lamps flare.", "condition lit 60"], ok(http(:get, "/api/record?type=trigger&id=lamps&where=sanctum"))["data"]["do"]
    code, body = http(:post, "/api/record/set", { "type" => "trigger", "id" => "lamps", "where" => "sanctum", "field" => "do", "value" => "explode" })
    assert_equal 400, code / 1 if code == 400
    assert_match(/no action 'explode'/, body["error"])
    pv = ok(http(:post, "/api/trigger/preview", { "id" => "sanctum:lamps" }))
    assert_includes pv["lines"].join("\n"), "Nothing was changed."
    assert_equal "off", ok(http(:post, "/api/trigger/switch", { "id" => "sanctum:lamps", "on" => false }))["state"]
    assert_equal "on", ok(http(:post, "/api/trigger/switch", { "id" => "sanctum:lamps", "on" => true }))["state"]
    assert_equal 0, ok(http(:post, "/api/trigger/reset", { "id" => "sanctum:lamps" }))["forgotten"]
    w = ok(http(:get, "/api/trigger/words"))
    assert_includes w["events"].map { |e| e["id"] }, "after_enter"
  end

  # Combined conditions are read part by part wherever the Studio looks into them.
  def test_combined_conditions_in_exits_quests_and_dialogue
    dir = ok(http(:get, "/api/room?id=#{@hall}"))["exits"].first["dir"]
    both = "(flag:clerk and player) or role:builder"
    r = ok(http(:post, "/api/exit/set", { "room" => @hall, "dir" => dir, "field" => "requires", "value" => both }))
    shown = field(r["exits"].find { |x| x["dir"] == dir }["fields"], "requires")
    assert_includes shown.to_s, both
    publish # (the checker took "builder" and what follows it for the name of a role)
    assert_equal [both], @engine.world.room(@hall).get_exit(dir).requires
    create("quest", "first", { "name" => "First", "objectives" => ["flag:x"] })
    create("quest", "second", { "name" => "Second", "objectives" => ["flag:x"], "requires" => ["quest:sanctum:first or flag:known"] })
    create("quest", "third", { "name" => "Third", "objectives" => ["flag:x"], "requires" => ["quest:sanctum:nowhere or flag:known"] })
    said = ok(http(:get, "/api/quests/check"))["problems"].select { |x| x["problem"].include?("unknown quest") }
    assert_equal [["sanctum:third", "asks for unknown quest sanctum:nowhere"]], said.map { |x| x.values_at("quest", "problem") }
    nodes = { "hi" => { "text" => "Well?", "choices" => [{ "text" => "a", "to" => "end", "if" => ["flag:a and not quest:sanctum:first"] },
                                                         { "text" => "b", "to" => "end", "if" => ["item:sanctum:no_such_thing or flag:b"] }] } }
    create("dialogue", "talk", { "start" => "hi", "nodes" => nodes })
    said = ok(http(:get, "/api/dialogue/check?id=talk&where=sanctum"))["problems"].map { |x| x["problem"] }
    assert_equal ["item:sanctum:no_such_thing: no such prototype"], said
  end

  def test_timers_conditions_and_watching
    t = ok(http(:get, "/api/timers"))["items"].find { |x| x["id"] == "sanctum:drip" }
    assert_equal 1, t["count"]
    assert_in_delta 600, t["on"][0]["in"], 10
    assert ok(http(:post, "/api/timer/run", { "id" => "sanctum:drip", "verb" => "pause" }))["done"]
    assert ok(http(:get, "/api/timers"))["items"].find { |x| x["id"] == "sanctum:drip" }["on"][0]["held"]
    assert ok(http(:post, "/api/timer/run", { "id" => "sanctum:drip", "verb" => "resume" }))["done"]
    c = ok(http(:post, "/api/condition/preview", { "when" => "flag:a and flag:b or flag:c" }))
    assert_equal "(flag:a and flag:b) or flag:c", c["text"]
    assert_match(/missing/, http(:post, "/api/condition/preview", { "when" => "(flag:a" })[1]["error"])
    assert ok(http(:post, "/api/trigger/trace", { "trigger" => "sanctum:lamps" }))["watching"]
    new_player("mira", "Mira")
    lines = wait_lines
    assert_match(/sanctum:lamps \(after_enter\) at sanctum:hall by Mira: ran/, lines)
    refute ok(http(:post, "/api/trigger/trace", { "stop" => true }))["watching"]
  end

  def wait_lines
    50.times do
      l = ok(http(:get, "/api/trigger/trace"))["lines"].map { |x| x["text"] }.join("\n")
      return l unless l.empty?

      sleep 0.1
    end
    ""
  end

  def test_who_may
    login("Bob")
    assert_empty ok(http(:get, "/api/triggers"))["items"], "a builder of no area sees none"
    assert_empty ok(http(:get, "/api/timers"))["items"]
    { "/api/trigger/preview" => { "id" => "sanctum:lamps" }, "/api/trigger/switch" => { "id" => "sanctum:lamps", "on" => false }, "/api/trigger/reset" => { "id" => "sanctum:lamps" },
      "/api/timer/run" => { "id" => "sanctum:drip", "verb" => "stop" }, "/api/trigger/trace" => {}, "/api/condition/preview" => { "when" => "flag:a", "player" => "Mira" },
      "/api/import/plan" => { "text" => "{}" }, "/api/import/apply" => { "text" => "{}" }, "/api/diagnostics/leaks" => {}, "/api/diagnostics/snapshot" => {} }.each do |path, body|
      assert_equal 403, http(:post, path, body)[0], path
    end
    %w[/api/diagnostics /api/diagnostics/connections /api/diagnostics/compare?from=x /api/export?what=area:sanctum].each { |p| assert_equal 403, http(:get, p)[0], p }
    @cookie = @csrf = nil
    %w[/api/triggers /api/diagnostics /api/export?what=area:sanctum].each { |p| assert_equal 401, http(:get, p)[0], p }
  end

  def test_diagnostics
    d = ok(http(:get, "/api/diagnostics"))
    %w[memory garbage entities activity tasks listeners packs saving network].each { |k| assert_kind_of Hash, d[k], k }
    name = ok(http(:post, "/api/diagnostics/snapshot"))["name"]
    new_player("mira", "Mira")
    rows = ok(http(:get, "/api/diagnostics/compare?from=#{name}"))["rows"]
    assert(rows.any? { |k, *_| k == "entities.characters" }, rows.inspect)
    assert_equal "Mira", ok(http(:get, "/api/diagnostics/connections"))["items"][0]["who"]
    refute_match(/mira@|127\.0\.0\.1|secret123/, JSON.generate(ok(http(:get, "/api/diagnostics/connections"))))
    r = ok(http(:post, "/api/diagnostics/leaks"))
    assert_kind_of Array, r["found"]
    assert_match(/again in \d+ seconds/, http(:post, "/api/diagnostics/leaks")[1]["error"])
  end

  def test_content_as_a_file
    r = ok(http(:get, "/api/export?what=area:sanctum&format=yaml"))
    assert_equal "area-sanctum.yml", r["name"]
    pl = ok(http(:post, "/api/import/plan", { "text" => r["text"], "rename" => { "sanctum" => "chapel" } }))
    assert pl["ok"], pl["errors"].inspect
    done = ok(http(:post, "/api/import/apply", { "text" => r["text"], "rename" => { "sanctum" => "chapel" } }))
    assert_equal 1, done["areas"]["chapel"]
    assert_includes ok(http(:get, "/api/triggers"))["items"].map { |x| x["id"] }, "chapel:lamps"
    assert_match(/cannot be read|no content document|valid/, http(:post, "/api/import/plan", { "text" => "--- !ruby/object:Object {}" })[1]["error"])
  end

  def test_the_pages
    r = front([{ "name" => "triggers", "code" => "await showTab('triggers');", "wait" => 700 },
               { "name" => "one", "code" => "const l = await get('/api/triggers'); inspectTrigger(l.items.find((x) => x.id === 'sanctum:lamps'));" },
               { "name" => "timer", "code" => "const l = await get('/api/timers'); inspectTimer(l.items.find((x) => x.id === 'sanctum:drip'));" },
               { "name" => "words", "code" => "await wordsDialog();" }, { "name" => "try", "code" => "conditionDialog();" },
               { "name" => "edit", "code" => "await editRecord('trigger', 'lamps', 'sanctum');" },
               { "name" => "diagnostics", "code" => "await showTab('diagnostics');", "wait" => 700 },
               { "name" => "files", "code" => "await showTab('files');", "wait" => 300 }])
    v = step(r, "triggers")["view"]
    ["sanctum:lamps", "after_enter", "room:sanctum:hall", "sanctum:drip", "every 600 s"].each { |w| assert_includes v, w }
    assert_includes step(r, "one")["inspector"], "What would happen"
    assert_includes step(r, "timer")["inspector"], "room:sanctum:hall"
    assert_includes step(r, "words")["modal"], "someone has come in"
    assert_includes step(r, "edit")["inspector"], "before_pass"
    ["Memory", "Entities", "Connections", "Look for leaks"].each { |w| assert_includes step(r, "diagnostics")["view"], w }
    ["Export", "See what it would change"].each { |w| assert_includes step(r, "files")["view"], w }
  end
end
