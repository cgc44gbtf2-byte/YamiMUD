# frozen_string_literal: true

require_relative "support"

# 0.9.0 through real connections: dialogue, mechanisms, furniture,
# resources, limited-stock shops, NPC inspection, and an autonomous NPC
# acting on its own while the server runs.
class TestWorldV09Integration < Minitest::Test
  include IntegrationHelpers

  def setup
    @root = tmpdir
    FileUtils.cp_r(File.join(YamiMUD::ROOT, "content"), @root)
  end

  def config(extra = {})
    YamiMUD::Config.deep_merge({ "game" => { "content_packs" => %w[example worldkit], "start_room" => "sanctum:hall" },
                                 "ai" => { "tick" => 0.1, "min_busy_seconds" => 0.2 } }, extra)
  end

  def on_loop
    q = Queue.new
    @engine.completions.push(lambda {
      q << begin
        yield
      rescue StandardError => e
        e
      end
    })
    r = q.pop
    raise r if r.is_a?(StandardError)

    r
  end

  def owner = (@owner ||= new_player("Alice", "Aria"))

  def item_of(proto)
    on_loop do
      found = nil
      @engine.world.each_item { |i| found ||= i if i.proto_id == proto }
      found
    end
  end

  def test_dialogue_through_talk
    start_engine(@root, config)
    a = owner
    a.cmd("medit sage create", "Created npc prototype sanctum:sage")
    a.cmd("medit sage set name the sage", "name =")
    a.cmd("medit sage set keywords +sage", "keywords")
    a.cmd("medit sage set dialogue riddles", "dialogue = riddles")
    a.cmd("recedit dialogue riddles in global create", "Created dialogue riddles")
    a.cmd(%(recedit dialogue riddles in global set nodes {"hi": {"text": "Ask.", "choices": [{"text": "Who are you?", "to": "who"}, {"text": "Secret?", "to": "secret", "if": ["flag:worthy"]}, {"text": "Bye", "to": "end"}]}, "who": {"text": "A sage.", "do": ["set_flag:worthy"], "next": "hi"}, "secret": {"text": "There is none.", "end": true}}), "nodes =")
    a.cmd(%(recedit dialogue riddles in global set nodes {"hi": {"choices": [{"text": "x", "to": "gone"}]}}), "unknown node gone")
    a.cmd("recedit dialogue riddles in global set start hi", "start = hi")
    a.cmd("spawn sanctum:sage", "sage")
    a.cmd("talk sage", /Ask\.(.|\n)*1\. Who are you\?(.|\n)*2\. Bye/)
    a.cmd("1", /A sage\.(.|\n)*2\. Secret\?/)
    a.cmd("look", "Hall") # other commands still work mid-conversation
    a.cmd("2", "There is none.")
    a.cmd("1", "Huh?") # the conversation is over
    a.cmd("talk sage", "Ask.")
    a.cmd("bye", "You end the conversation.")
    assert_equal 2, on_loop { @engine.world.character("aria").conversations.dig("riddles", "n") }
  end

  def test_mechanisms_furniture_resources_and_limited_shops
    start_engine(@root, config)
    a = owner
    a.cmd("oedit lever create", "Created item prototype sanctum:lever")
    a.cmd("oedit lever set keywords +lever", "keywords")
    a.cmd(%(oedit lever set mechanism {"states": ["up", "down"], "actions": {"pull": {"from": ["up"], "to": "down", "message": "$n hauls on $o."}}, "effects": {"down": [{"message": "Something rumbles."}, {"condition": "here", "name": "rumbling", "seconds": 60}]}}), "mechanism =")
    a.cmd(%(oedit lever set mechanism {"states": ["up"], "initial": "down"}), "initial must be one of the states")
    a.cmd("oedit bench create", "Created")
    a.cmd("oedit bench set keywords +bench", "keywords")
    a.cmd(%(oedit bench set mechanism {"furniture": {"capacity": 1, "positions": ["sit", "rest"]}}), "mechanism =")
    a.cmd("oedit ore create", "Created")
    a.cmd("oedit ore set value 8", "value = 8")
    a.cmd("oedit vein create", "Created")
    a.cmd("oedit vein set keywords +vein", "keywords")
    a.cmd(%(oedit vein set resource {"yields": "sanctum:ore", "quantity": 2, "max": 2, "regen": {"amount": 1, "every": 3600}}), "resource =")
    %w[lever bench vein].each { |o| a.cmd("spawn sanctum:#{o}", o) }
    a.cmd("pull lever", "You pull lever. It is now down.")
    a.cmd("pull lever", "Nothing happens")
    a.cmd("envinfo", "rumbling")
    a.cmd("sit on bench", "You sit on bench.")
    a.cmd("stand", "You stand up.")
    a.cmd("gather vein", "You gather ore.")
    a.cmd("gather vein", "You gather ore.")
    a.cmd("gather vein", "nothing left")
    a.cmd("mech vein", "resource: 0/2 of sanctum:ore, +1 every 3600s")
    a.cmd("sedit forge create", "Created shop forge")
    a.cmd("sedit forge set room sanctum:hall", "room =")
    a.cmd("sedit forge set sells sanctum:ore", "sells =")
    a.cmd("sedit forge set buys sanctum:ore", "buys =")
    a.cmd(%(sedit forge set stock {"sanctum:ore": 1}), "stock =")
    a.cmd("sedit forge set wallet 4", "wallet = 4")
    a.cmd("list", /ore\s+8 coins\s+1/)
    a.cmd("sell ore", "You sell ore for 4 coins")
    a.cmd("sell ore", "can't afford it")
    a.cmd("shopstate forge", /wallet 0(.|\n)*sanctum:ore\s+2/)
    a.cmd("simstat", /interactions\s+.*resource_nodes=1/)
    # Everything above is saved.
    a.cmd("save", "Saved")
    stop_engine
    start_engine(@root, config)
    login("Alice", "Aria") # the spawned objects are in Aria's inventory
    lever = item_of("sanctum:lever")
    assert_equal "down", on_loop { @engine.interactions.state_of(lever) }
    vein = item_of("sanctum:vein")
    assert_equal 0, on_loop { @engine.interactions.quantity(vein) }
    assert_equal 1, on_loop { @engine.interactions.regenerating }
    shop = on_loop { @engine.gameplay.index.get("shop", "forge") }
    refute_nil shop
    assert_equal 2, on_loop { @engine.gameplay.economy.stock(shop, "sanctum:ore") }
  end

  def test_an_autonomous_npc_lives_on_its_own
    start_engine(@root, config("world" => { "time_scale" => 3600 }))
    a = owner
    a.cmd("medit tinker create", "Created npc prototype sanctum:tinker")
    a.cmd("medit tinker set speed 0.5", "speed = 0.5")
    a.cmd("medit tinker set keywords +tinker", "keywords")
    a.cmd(%(medit tinker set mind {"home": "sanctum:garden", "traits": {"curiosity": 1}, "activities": ["wander", "travel", "socialize"]}), "mind =")
    a.cmd(%(medit tinker set mind {"traits": {"curiosity": 7}}), "between 0 and 1")
    a.cmd("spawn sanctum:tinker", "tinker")
    a.cmd("mind tinker", /needs:.*energy(.|\n)*options:/)
    npc = on_loop { @engine.world.npcs.find { |n| n.proto_id == "sanctum:tinker" } }
    deadline = Time.now + 10
    sleep 0.2 until Time.now > deadline || on_loop { @engine.brain.decisions } >= 3
    assert_operator on_loop { @engine.brain.decisions }, :>=, 3
    assert on_loop { @engine.brain.mind(npc).act&.key?("id") }
    # It notices the player when it walks back into the hall (or chats).
    deadline = Time.now + 15
    sleep 0.2 until Time.now > deadline || on_loop { @engine.brain.mind(npc).recall.any? { |m| m["s"] == "c:aria" } }
    a.cmd("mind #{npc.id} memory", /(met|saw)\s+c:aria/)
    a.cmd("simstat", /ai\s+minds=1/)
  end
end
