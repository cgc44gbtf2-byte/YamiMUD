# frozen_string_literal: true

require_relative "../triggers_support"

# The documents on conditions, triggers and timers (docs/CONDITIONS.md,
# TRIGGERS.md, TIMERS.md) name everything there is, and their examples work
# as they are written.
class TestTriggerDocs < Minitest::Test
  include TriggersSupport

  def doc(name) = File.read(File.join(ROOT, "docs", "#{name}.md"), encoding: "UTF-8")
  def blocks(name, lang) = doc(name).scan(/^```(\w*)\n(.*?)^```/m).filter_map { |l, text| text if l == lang }

  def build!
    boot
    { "town" => %w[vault bridge], "farm" => %w[field], "bunker" => %w[gate] }.each do |key, rooms|
      area = @world.create_area(key, key.capitalize)
      rooms.each { |r| @world.create_room(area, r, r.capitalize) }
    end
    @world.link(@world.room("bunker:gate"), "north", @a)
    @world.link(@world.room("town:bridge"), "east", @a)
    { "town:red_card" => "item", "town:guard" => "npc", "farm:wheat" => "item", "farm:sprinkler" => "item", "bunker:card" => "item" }.each do |id, kind|
      area, key = id.split(":")
      @world.create_prototype(@world.areas[area], key, kind, "name" => key.tr("_", " "), "keywords" => [key])
    end
    @anna = player("Anna", @world.room("town:vault"), role: "owner")
  end

  # Where a line's subject lives: the area it names.
  def stand_in(line)
    key = line[/\b(town|farm|bunker):/, 1] or return
    @world.place_character(@anna, @world.areas[key].rooms.values.first) unless @anna.room.area.key == key
  end

  def test_every_kind_event_and_action_is_named
    Conditions::Kinds::LIST.each { |k| assert_includes doc("CONDITIONS"), k.usage.gsub("|", "\\|"), k.id }
    Triggers::Events::LIST.each_key { |id| assert_includes doc("TRIGGERS"), "| `#{id}` |", id }
    Triggers::Actions::LIST.each_value { |a| assert_includes doc("TRIGGERS"), a.usage, a.id }
    Timers::DOWNTIME.each_key { |id| assert_includes doc("TIMERS"), "| `#{id}` |", id }
    Triggers::TARGETS.each { |t| assert_match(/`#{t}(:|`)/, doc("TRIGGERS"), t) }
  end

  def test_the_examples_to_type_work
    build!
    last = {}
    %w[CONDITIONS TRIGGERS TIMERS].each do |name|
      blocks(name, "").flat_map(&:lines).map(&:strip).grep(/\A(?:trigger|timer|condition) /).each do |line|
        stand_in(line) if line.include?(" create ")
        out = type(@anna, line)
        refute_match(/Usage:|Huh\?|already exists|There is no|no such/i, out, line)
        what, verb, id = line.split
        last["#{what} #{id}"] = out if %w[create set add].include?(verb)
      end
    end
    assert_operator last.size, :>=, 6
    last.each { |what, out| assert_match(/It is complete/, out, what) }
  end

  def test_the_conditions_written_there_are_conditions
    blocks("CONDITIONS", "").first.lines.map(&:strip).reject(&:empty?).each { |l| assert Conditions.compile(l), l }
  end
end
