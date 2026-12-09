# frozen_string_literal: true

require_relative "support"

class TestChargen < Minitest::Test
  include IntegrationHelpers

  def test_content_defined_creation_steps
    expect_swallowed(/charactercreation\): RuntimeError: bug/) # a creation step that raises (on purpose)
    @root = tmpdir
    FileUtils.mkdir_p(File.join(@root, "content", "steps"))
    File.write(File.join(@root, "content", "steps", "pack.rb"), <<~RUBY)
      chargen_step :origin, order: 1 do
        prompt { |_s, _c| "Where do you hail from? " }
        handle do |_s, char, input|
          next "Please name a place." if input.strip.empty?
          char[:origin] = input.strip
          true
        end
      end
      chargen_step :broken, order: 2 do
        prompt { |_s, _c| "Say anything: " }
        handle { |_s, _c, input| raise "bug" if input == "crash"; true }
      end
    RUBY
    start_engine(@root, "game" => { "content_packs" => ["steps"], "strict_content" => true })
    c = client
    c.expect("Account name:")
    c.cmd("Alice", "(y/n)")
    c.cmd("y", "Choose")
    c.cmd("secret123", "Repeat")
    c.cmd("secret123", "Choice:")
    c.cmd("new", "Character name:")
    c.cmd("Aria", "Where do you hail from?")
    c.cmd("", "Please name a place.")
    c.cmd("the north", "Say anything:")
    c.cmd("crash", /internal error.*Say anything:/m)
    c.cmd("fine", "> ")
    assert_equal "the north", JSON.parse(File.read(File.join(@root, "data", "players", "aria.json")))["props"]["origin"]
  end
end
