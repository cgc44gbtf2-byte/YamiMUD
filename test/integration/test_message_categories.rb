# frozen_string_literal: true

require_relative "webui_support"

# What a line is about (Presentation::Categories): told to the web client and
# to GMCP clients that ask, and to nobody else; the text is the same for all.
class TestMessageCategories < Minitest::Test
  include WebUIHelpers

  def about(client, text, since: 0) = client.tagged(since).find { |_, t| t.include?(text) }&.first

  # Runs in the game's own loop, as everything there does.
  def in_game(&blk)
    q = Queue.new
    @engine.scheduler.after(0) { q << begin
      [blk.call, nil]
    rescue StandardError => e
      [nil, e]
    end }
    v, e = Timeout.timeout(10) { q.pop }
    raise e if e

    v
  end

  C = YamiMUD::Presentation::Categories

  def test_the_web_client_is_told
    boot
    me = web.create("mira", "Mira")
    from = me.mark
    char = @engine.world.players.first
    in_game do
      C.about("quest") { char.send_text("A new page in your journal.") }
      char.send_text("Just a line.")
      @engine.environment.send(:broadcast_weather, nil) rescue nil # rubocop:disable Style/RescueModifier
      @engine.companions.tell(char, "Your hound barks.")
      @engine.economy.tell_char(char, "Your offer has been taken.")
      @engine.warfare.tell(char, "War is declared.")
      @engine.api.about("survival") { @engine.api.tell(char, "Your mouth is dry.") }
      C.about("nonsense") { char.send_text("Still a line.") }
    end
    me.settle
    { "A new page" => { "c" => "quest" }, "Just a line." => nil, "Your hound" => { "c" => "companion" }, "Your offer" => { "c" => "economy" },
      "War is declared" => { "c" => "faction" }, "Your mouth" => { "c" => "survival" }, "Still a line" => nil }.each do |text, tag|
      tag.nil? ? assert_nil(about(me, text, since: from), text) : assert_equal(tag, about(me, text, since: from), text)
    end
  end

  def test_an_answer_says_that_it_is_one
    boot
    me = web.create("mira", "Mira")
    from = me.mark
    me.cmd("quest", /quest/i)
    me.settle
    tags = me.tagged(from).map(&:first).compact.reject { |t| t["c"] == "prompt" }
    assert_includes tags, { "c" => "quest", "r" => true }
  end

  def test_triggers_say_it_too
    boot
    me = web.create("mira", "Mira")
    from = me.mark
    in_game do
      hall = @engine.world.room("sanctum:hall")
      recs = (hall.area.records["trigger"] ||= {})
      recs["a"] = YamiMUD::Records.check("trigger", { "on" => "examine", "target" => "area", "do" => ["message The lamps flicker.", { "do" => "tell", "text" => "You have learned something.", "about" => "quest" }] })
      @engine.world_definitions_changed
      @engine.events.publish(:examined, actor: @engine.world.players.first, target: hall, room: hall)
    end
    me.settle
    assert_equal({ "c" => "environment" }, about(me, "The lamps", since: from))
    assert_equal({ "c" => "quest" }, about(me, "You have learned", since: from))
  end

  def test_mudlet_gets_them_when_it_asks_and_telnet_reads_as_before
    boot
    asks = client(mudlet: true, supports: ["Char 1", "Yami.Line 1"])
    silent = client(mudlet: true)
    plain = client
    lines = { asks => "Askaa", silent => "Silenta", plain => "Plaina" }
    lines.each { |c, name| join_as(c, name) }
    in_game do
      @engine.world.players.each do |c|
        C.about("quest") { c.send_text("A new page in your journal.") }
        c.send_text("Just a line.")
        @engine.companions.tell(c, "Your hound barks.")
      end
    end
    got = lines.keys.map { |c| c.expect(/Your hound barks\./) }
    got.each do |text|
      assert_match(/A new page in your journal\.\s+Just a line\.\s+Your hound barks\./m, text, "the same text in the same order")
    end
    sent = asks.gmcp.select { |p, _| p == "Yami.Line" }.map(&:last)
    assert_includes sent, { "category" => "quest" }
    assert_includes sent, { "category" => "companion" }
    assert_includes sent, { "category" => "" }, "and that a line is about nothing in particular"
    assert_empty silent.gmcp.select { |p, _| p == "Yami.Line" }
    assert_includes @engine.gmcp_packages.supported, "Yami.Line 1"
  end

  def join_as(c, name)
    c.expect(/Account name/i)
    c.send_line(name.downcase)
    c.expect(%r{\(y/n\)}i)
    c.send_line("y")
    2.times { c.expect(/password/i) && c.send_line("secret123") }
    c.expect(/Choice|new/i)
    c.send_line("new")
    c.expect(/Character name/i)
    c.send_line(name)
    c.expect(/Exits/i)
  end
end
