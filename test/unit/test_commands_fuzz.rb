# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../bundled_support"

# (1.1.2) Every command of the engine and its packs, as a player and as an
# owner, with nothing, nonsense, names, huge and broken numbers, markup and
# control characters: no command may fail inside, and none may say something
# half-made ("There is no contract .", "a anvil", "1 members").
class TestCommandsFuzz < Minitest::Test
  include BundledSupport

  # (these end the session or the server, or work on the server's own files)
  SKIP = %w[quit shutdown reboot copyover hotboot restart password delete bootstrap purge update backup].freeze
  ARGS = ["", "xyzzy", "me", "bree", "sword", "all", "-1", "99999999999999999999", "list", "show", "info xyzzy", "bree 99999999999999999999",
          "show 99999999999999999999", "99999999999999999999.sword", "{red}x{x} %{y} \#{z}", "é'\"\\ ;|&", "create x y z", "1e999", "a " * 200].freeze
  LINT = { "an empty name" => /[a-z] [,.;](\s|$)/, "an object's insides" => /#<[A-Z]|undefined method|NoMethodError/, "a vowel after 'a'" => /\ba (anvil|item|area|event|entry|enemy|ally|estate|outpost)\b/,
           "one of many" => /\b1 (members|rooms|entries|vehicles|items)\b/, "an unfilled place" => /%\{(?!y)/ }.freeze

  # What a real session answers that the tests' stand-in doesn't.
  module Session
    attr_accessor :draft_area, :draft_geo

    def color(*) = nil
    def protocols = nil
    def respond_to_missing?(*) = true
    def method_missing(*) = nil
  end

  # Failures logged while a test asks for them (whatever else listens to the log).
  module Listen
    class << self; attr_accessor :to; end
    def exception(e, *a, **k)
      Listen.to&.call(e)
      super
    end
  end
  YamiMUD::Log.singleton_class.prepend(Listen)

  def test_no_command_breaks
    full_setup
    own_pack!
    full_boot(%w[bundledtest])
    me = full_char("Yami", "market:square")
    prepare!(me)
    [me, full_char("Bree", "market:square")].each { |c| c.session.extend(Session) }
    failures = []
    said = {}
    line = nil
    Listen.to = ->(e) { failures << "#{line[0, 60]}: #{e.class}: #{e.message[0, 120]} (#{e.backtrace&.first})" }
    names = (@engine.commands.respond_to?(:all) ? @engine.commands.all : @engine.commands.entries.values).map(&:name).uniq - SKIP
    assert_operator names.size, :>, 250
    %w[player owner].each do |role|
      names.each do |name|
        ARGS.each do |arg|
          line = "#{name} #{arg}".strip
          sess = AdvancementSupport::FakeSession.new(me, role).extend(Session)
          @engine.dispatcher.dispatch(sess, line)
          out = ANSI.strip(sess.lines.join("\n"))
          LINT.each { |what, re| said[what + ": " + out[re, 0].to_s] ||= "#{role}: #{line[0, 60]} -> #{out[/.{0,60}#{re.source}/]}" if out.match?(re) && !arg.include?("%{") }
          @world.place_character(me, @world.room("market:square")) unless me.room
        end
      end
    end
    assert_empty failures.uniq.first(10)
    assert_empty said.values.first(10)
  ensure
    Listen.to = nil
  end

  def test_a_name_that_is_missing_is_asked_for
    w = YamiMUD::Commands::Dispatcher.method(:whole)
    assert_equal "Which contract?", w.call("There is no contract .")
    assert_equal "Which business?", w.call("There is no business called .")
    assert_equal "Who?", w.call("There is no one called .")
    assert_equal "Which item?", w.call("You aren't carrying .")
    assert_equal "There is no contract c7.", w.call("There is no contract c7.")
  end
end
