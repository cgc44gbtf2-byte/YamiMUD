# frozen_string_literal: true

require_relative "../triggers_support"

# Conditions, triggers, timers and content files as somebody would write
# them who means no good, or has a cat on the keyboard: refused in words,
# never an error of the engine's, never slow, and nothing left behind.
class TestTriggerHostile < Minitest::Test
  include TriggersSupport

  WORDS = %w[and or not ( ) ! | , : >= <= = != player item:t:card flag:x skill:smithing>=5 condition:a condition:b chance:50 stat:strength>=3
             resource:health>=50% time:night pass:x quest:nothing room:t:b] + ["\u0000", "\e[31m", "{red}", "\u202e", "é", "💥", "'", '"', "\\", "#{1}", "`id`", "$(id)", "../..", "%s%n", "nil", "{\"all\":[", "]}", "99999999999999999999", "-1", "1e309", "NaN"].freeze

  def slow?(limit = 1.0)
    t = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    took = Process.clock_gettime(Process::CLOCK_MONOTONIC) - t
    assert_operator took, :<, limit, "took #{took.round(2)} s"
  end

  def test_conditions_of_any_kind_are_read_or_refused
    boot
    ann = player
    rng = Random.new(1_300)
    3000.times do
      text = Array.new(rng.rand(1..14)) { WORDS.sample(random: rng) }.join([" ", "", "  "].sample(random: rng))
      begin
        c = Conditions.compile(text)
        @cond.ask(c, actor: ann)
        again = Conditions.compile(c.to_s)
        assert_equal c.to_s, again.to_s, text
      rescue ValidationError
        nil
      end
    end
  end

  def test_what_is_long_or_deep_is_refused_at_once
    boot
    ["(" * 5000, "not " * 5000 + "player", (["player"] * 5000).join(" and "), "a" * 200_000, "item:#{'a:' * 50_000}", "#{'(' * 60}player#{')' * 60}",
     "player #{' ' * 100_000}", "skill:#{'x' * 100_000}>=1"].each do |text|
      slow?(0.5) { assert_raises(ValidationError, text[0, 30]) { Conditions.compile(text) } }
    end
    deep = 200.times.inject("player") { |x, _| { "all" => [x] } }
    slow? { assert_raises(ValidationError) { Conditions.compile(deep) } }
  end

  def test_a_staff_members_cat
    boot
    root = player("Root", @a, role: "owner")
    rng = Random.new(77)
    verbs = { "trigger" => %w[list show create set add drop delete on off test reset trace log events actions], "timer" => %w[list show create set add drop delete start stop pause resume orphans],
              "condition" => %w[list show create set delete test kinds], "sysdiag" => %w[memory compare snapshot tables history], "netdiag" => %w[slow trouble 1],
              "export" => %w[t area:t zone:x records:quest], "import" => %w[apply x.json nothing.yml] }
    targets = %w[room:t:b exit:t:a/east item:t:card world area:t npc:t:rat here x global zone:x] + ["", "room:", "exit:/", ":::", "room:../../x"]
    fields = %w[target on match if require deny do priority chance cooldown limit per who every after times jitter downtime when message owner]
    actions = ["message x", "give t:card 1", "run x", "signal a b", "passage t:a/up t:b 5", "state self on", "start x", "{\"do\":\"message\"}", "{\"do\":", "charge -5", "pay 1e99", "spawn t:rat 9999999", "| | |"]
    before = @engine.world.rooms.size
    2500.times do |i|
      verb = verbs.keys.sample(random: rng)
      rest = [verbs[verb].sample(random: rng), *Array.new(rng.rand(0..5)) { [targets, fields, actions, WORDS, %w[after_enter talk bell every 60 b c d]].sample(random: rng).sample(random: rng) }]
      line = "#{verb} #{rest.join(' ')}".scrub
      out = type(root, line)
      refute_match(/incident|went wrong|undefined method|NoMethodError|backtrace/i, out, line)
      later(1) if (i % 100).zero?
    end
    assert_equal before, @engine.world.rooms.size
    assert_empty Dir[File.join(@root, "*.{json,yml}")] + Dir[File.join(@root, "data", "*.yml")], "files go to data/exports only"
    ann = player
    type(ann, "east")
    type(ann, "west")
    assert_same @a, ann.room, "the game goes on"
  end

  def test_records_of_any_shape
    boot
    junk = [nil, 1, -1, 1.5, true, "", "x" * 5000, [], [[]], [nil], {}, { "a" => { "b" => [] } }, "room:t:b", "after_enter", ["message hi"], "message hi", 10**30, "\u0000", Float::INFINITY]
    rng = Random.new(5)
    %w[trigger timer condition].each do |type|
      fields = { "trigger" => %w[target on match who if require deny do priority chance cooldown limit per enabled], "timer" => %w[target every after times jitter start if do downtime catch_up enabled],
                 "condition" => %w[when message hidden] }[type]
      1200.times do
        data = fields.sample(rng.rand(1..fields.size), random: rng).to_h { |f| [f, junk.sample(random: rng)] }
        begin
          data = Records.check(type, data)
          case type
          when "trigger" then Triggers.check(data, area: "t")
          when "timer" then Timers.check(data, area: "t")
          else Conditions.compile(data["when"].to_s)
          end
        rescue ValidationError
          nil
        end
      end
    end
  end

  def test_content_files_of_any_shape
    boot
    pt = Building::Portable.new(@engine)
    good = JSON.parse(Building::Portable.write(pt.export(["area:t"])))
    rng = Random.new(9)
    junk = [nil, 1, "x", [], {}, [nil], [[1]], { "a" => nil }, "../../etc/passwd", "t", true, -1, "\u0000"]
    spoil = lambda do |v, depth|
      case v
      when Hash
        return junk.sample(random: rng) if depth > 1 && rng.rand < 0.05

        out = v.to_h { |k, x| [rng.rand < 0.01 ? "odd" : k, spoil.(x, depth + 1)] }
        out.delete(out.keys.sample(random: rng)) if rng.rand < 0.1
        out
      when Array then rng.rand < 0.03 ? junk.sample(random: rng) : v.map { |x| spoil.(x, depth + 1) }
      else rng.rand < 0.06 ? junk.sample(random: rng) : v
      end
    end
    before = JSON.generate(@area.to_h.except("revision"))
    250.times do
      doc = spoil.(good, 0)
      doc["content"] = good["content"] if doc.is_a?(Hash) && rng.rand < 0.1
      doc["checksum"] = Building::Portable.checksum(doc["content"]) if doc.is_a?(Hash) && doc["content"].is_a?(Hash)
      begin
        plan = pt.plan(Building::Portable.read(JSON.generate(doc)), mode: %w[new skip].sample(random: rng))
        assert_kind_of Array, plan.errors
      rescue ValidationError
        nil
      end
    end
    assert_equal before, JSON.generate(@area.to_h.except("revision")), "looking changed nothing"
    ["--- !ruby/object:OpenStruct\na: 1\n", "a: &a [1]\nb: [*a,*a]\n", "{" * 10_000, "[" * 10_000, "\xff\xfe", "--- |\n" + ("x" * 100)].each { |t| assert_raises(ValidationError, t[0, 20]) { Building::Portable.read(t) } }
  end
end
