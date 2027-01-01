# frozen_string_literal: true

require_relative "../test_helper"
require "ashen_dominion_support"

# (1.2.0) Ashen Dominion in the engine's web client (lib/web.rb): its name
# and words, a look that can be read, buttons for its own things, and a
# resource that builds up is not called low.
class TestADWeb < Minitest::Test
  include AshenDominionSupport

  def setup
    super
    ad_boot({ "server" => { "name" => "Ashen Dominion" } })
    @theme = @engine.content.get(:web_theme, :ashen)
  end

  def light(hex) = hex.delete("#").scan(/../).map { |x| (v = x.hex / 255.0) <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055)**2.4 }.then { |r, g, b| (0.2126 * r) + (0.7152 * g) + (0.0722 * b) }

  def contrast(a, b)
    hi, lo = [light(a), light(b)].minmax.reverse
    (hi + 0.05) / (lo + 0.05)
  end

  def test_the_games_name_words_and_look
    w = YamiMUD::WebUI::StateView.new(@engine).welcome
    assert_equal ["Ashen Dominion", "AD"], w.values_at("game", "emblem")
    assert_nil w["logo"], "the game has its own name, not the engine's logo"
    assert_equal "ashen", w["theme"].to_s
    assert_equal "Drams", w["terms"]["wallet"]
    assert_match(/no classes/, w["welcome"])
  end

  # WCAG's 4.5:1 for everything that is read, on everything it is read on.
  def test_everything_can_be_read
    c = @theme[:colors]
    %w[terminal_text text].each { |k| assert_operator contrast(c[k], c["terminal"]), :>=, 7, k }
    %w[text muted accent link good warn bad info].each do |k|
      %w[background surface panel].each { |on| assert_operator contrast(c[k], c[on]), :>=, 4.5, "#{k} on #{on}" }
    end
    assert_operator contrast(c["accent_text"], c["accent"]), :>=, 4.5
    (@theme[:text].reject { |k, _| k == "black" }.to_a + @theme[:combat].to_a).each { |k, v| assert_operator contrast(v, c["terminal"]), :>=, 4.5, k }
    # a white number with a dark edge stands on each bar
    @theme[:resources].each { |k, v| assert_operator contrast("#ffffff", v), :>=, 3, k }
  end

  def test_every_resource_has_its_colour
    assert_empty @rpg.defs.resources.keys.map(&:to_s) - %w[oxygen] - @theme[:resources].keys
  end

  def test_what_is_carried_offers_what_it_is_for
    c = ad_char("Carrier")
    acts = lambda do |id|
      i = @world.spawn(id, into: c)
      list = [["Inspect", "inspect x"]]
      @engine.events.publish(:web_actions, actor: c, entity: i, ref: "@1", actions: list)
      list.to_h
    end
    assert_equal({ "Inspect" => "inspect x", "Drink" => "drink @1", "Fill" => "fill @1" }, acts.call("ad_catalog:canteen"))
    assert_equal %w[Inspect Drink], acts.call("ad_catalog:water_cell").keys, "a sealed cell is not filled again"
    assert_includes acts.call("ad_catalog:trail_ration"), "Eat"
    assert_equal "shelter", acts.call("ad_catalog:shelter_kit")["Pitch"]
    # every one of them is a command of the game
    %w[drink fill eat shelter heirloom].each { |x| assert @engine.commands.lookup_exact(x, "player"), x }
  end

  # Aether exposure and heat start at nothing: low is how they should be.
  def test_what_builds_up_is_marked_as_a_load
    rows = @rpg.resources_payload(ad_char("Calm"))["resources"].to_h { |r| [r["id"], r] }
    assert_equal true, rows["aether_exposure"]["load"]
    %w[health stamina energy hydration].each { |k| refute rows[k].key?("load"), k }
  end
end
