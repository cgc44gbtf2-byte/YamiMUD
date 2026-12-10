# frozen_string_literal: true

require_relative "test_crash"

# The economy with the real launcher in a child process: money commands
# over telnet, a burst of payments cut short by SIGKILL, and a copyover.
# Whatever was in flight when the process died, money is neither created
# nor lost: the ledger and the coins in players' saved files agree, and
# the total in circulation is what was issued.
class TestEconomyCrash < TestCrash
  TestCrash.public_instance_methods(false).grep(/\Atest_/).each { |m| undef_method(m) }

  def setup
    super
    stop_server
    cfg = YAML.load_file(@config)
    cfg["game"]["content_packs"] = %w[example rpg resources equipment combat economy]
    cfg["game"]["strict_content"] = true
    File.write(@config, YAML.dump(cfg))
    start_server
  end

  # Clients that speak GMCP (like Mudlet) when a test asks for them.
  def connect
    c = TestClient.new(@port, mudlet: @mudlet_clients == true)
    @clients << c
    c
  end

  def owner(first: false)
    c = connect
    c.expect("Account name:")
    if first
      c.cmd("Alice", "(y/n)")
      c.cmd("y", "Choose a password:")
      c.cmd("secret123", "Repeat the password:")
      c.cmd("secret123", "Choice:")
      c.cmd("new", "Character name:")
      c.cmd("Aria", "> ")
    else
      c.cmd("Alice", "Password:")
      c.cmd("secret123", "Choice:")
      c.cmd("1", "> ")
    end
    c
  end

  WORTH = { "gold crown" => 100, "silver penn" => 10, "copper bit" => 1 }.freeze

  # "3 gold crowns, 2 silver pennies, 5 copper bits" => 325
  def worth(text)
    text.to_s.scan(/(\d+) (gold crown|silver penn|copper bit)/).sum { |n, k| n.to_i * WORTH.fetch(k) }
  end

  def carried(c)
    c.drain
    worth(c.cmd("wallet", /You have (?!been)[^\n]*\n/)[/You have (?!been)([^\n]*)/, 1])
  end

  def banked(c)
    c.drain
    line = c.cmd("bank accounts", /Your accounts:\n[^\n]*\n|no accounts/i)[/Your accounts:\n([^\n]*)/, 1]
    worth(line)
  end

  def sound!(c)
    assert_match(/Ledger sound/, c.cmd("ledger audit", /Ledger sound|problem/))
  end

  def test_money_commands_and_a_sigkill_mid_burst_conserve_every_coin
    a = owner(first: true)
    b = create("Bob", "Bree")
    a.cmd("goto market:bank", "> ")
    a.cmd("transfer bree market:bank", "> ")
    a.cmd("ledger issue aria 5 gold for seed money", "Issued 5 gold crowns (seed money).")
    assert_equal 500, carried(a)
    assert_match(/gold crown = 100 copper bits[\s\S]*credit\s+digital/, a.cmd("currencies", /credit\s+digital[^\n]*\n/))
    a.cmd("pay bree 1 gold 5 silver", "You pay Bree 1 gold crown, 5 silver pennies.")
    b.expect(/Aria pays you/)
    a.cmd("give 3 silver to Bree", "You give a silver penny (x3) to Bree.") # (coins are items)
    a.cmd("give 4 copper to Bree", "You give 4 copper bits to Bree.") # (none carried: a payment, with change)
    a.cmd("pay 4 copper to Bree", "You pay Bree 4 copper bits.")
    assert_equal 312, carried(a)
    assert_equal 188, carried(b)
    a.cmd("bank open", "You open")
    a.cmd("deposit 2 gold", "You deposit 2 gold crowns")
    assert_equal 200, banked(a)
    a.cmd("withdraw 5 silver", "You withdraw 5 silver pennies")
    assert_equal 162, carried(a)
    a.drain
    assert_match(/withdrawal[\s\S]*deposit/, a.cmd("transactions", /deposit[^\n]*\n/)) # (newest first)
    sound!(a)
    a.cmd("saveall", "Saved")

    # A burst of payments both ways, and the process dies mid-way.
    40.times do |i|
      a.send_line("pay bree #{1 + (i % 7)} copper")
      b.send_line("pay aria #{1 + (i % 5)} copper")
    end
    sleep 0.15
    stop_server("KILL")
    start_server
    a = owner
    b = login("Bob", "Bree")
    total = carried(a) + carried(b) + banked(a)
    assert_equal 500, total, "nothing created or lost"
    row = a.cmd("ledger supply crowns", /\ncrowns?\s[^\n]*\n/)[/\ncrowns?\s([^\n]*)/, 1]
    assert_equal 2, row.scan("5 gold crowns").size, "issued and circulating: #{row}"
    sound!(a)
    a.drain
    assert_match(/Coins in the world agree/, a.cmd("ledger coins", /Coins in the world agree|crowns: coins/))
    # and it carries on working
    a.cmd("pay bree 1 copper", "You pay Bree 1 copper bit.")
    sound!(a)
  end

  def test_money_survives_a_copyover
    a = owner(first: true)
    b = create("Bob", "Bree")
    a.cmd("goto market:bank", "> ")
    a.cmd("transfer bree market:bank", "> ")
    a.cmd("ledger issue aria 3 gold 7 silver for seed", "Issued")
    a.cmd("ledger issue bree 1250 credits for stipend", "Issued")
    a.cmd("bank open", "You open")
    a.cmd("deposit 1 gold", "You deposit")
    a.cmd("pay bree 2 silver 4 copper", "You pay Bree")
    a.cmd("goto market:square", "> ")
    a.cmd("spawn armory:iron_ingot", "> ")
    lid = a.cmd("market sell ingot for 1 gold", /\((ls\w+), fee/)[/\((ls\w+), fee/, 1]
    a.cmd("goto market:bank", "> ")
    before = [carried(a), banked(a), carried(b), b.cmd("wallet", /credits/)[/[\d.,]+ credits|₵\s*[\d.,]+/]]

    a.send_line("copyover")
    a.expect("Hot reboot complete", timeout: 30)
    b.expect("Hot reboot complete", timeout: 30)

    assert_equal before, [carried(a), banked(a), carried(b), b.cmd("wallet", /credits/)[/[\d.,]+ credits|₵\s*[\d.,]+/]]
    sound!(a)
    assert_match(/#{lid}\s+fixed\s+an iron ingot/, a.cmd("market mine", /#{lid}[^\n]*\n/), "the listing and its escrow survive")
    b.cmd("pay aria 1 silver", "You pay Aria 1 silver penny.")
    a.cmd("withdraw 1 gold", "You withdraw 1 gold crown")
    sound!(a)
  end

  # Stage 2: shops and trading over telnet, and a trade cut short by
  # SIGKILL: after the restart everything offered is back with its owner.
  def test_shops_and_a_trade_over_telnet_and_through_sigkill
    a = owner(first: true)
    b = create("Bob", "Bree")
    a.cmd("goto market:stall", "> ")
    a.cmd("transfer bree market:stall", "> ")
    a.cmd("ledger issue aria 5 gold for seed", "Issued")
    a.cmd("ledger issue bree 1 gold for seed", "Issued")
    list = a.cmd("list", /Prices are before[^\n]*\n/)
    assert_match(/a loaf of bread\s+2 silver pennies, 5 copper bits/, list)
    assert_match(/Market tax/, list)
    a.cmd("buy 2 bread", "You buy 2 x a loaf of bread for 5 silver pennies, 2 copper bits.")
    assert_match(/would pay 2 silver pennies, 4 copper bits/, a.cmd("value bread", /would pay[^\n]*\n/))
    a.cmd("haggle", "agrees to 5.0% off")
    a.cmd("sell bread", "You sell a loaf of bread (x2) for 2 silver pennies, 4 copper bits.")
    a.cmd("goto market:pawnshop", "> ")
    a.cmd("spawn armory:iron_ingot", "> ")
    a.cmd("sell ingot", "You sell an iron ingot")
    assert_match(/^1\s+an iron ingot/, a.cmd("buyback", /buyback <number>/))
    a.cmd("buyback 1", "You buy an iron ingot")
    a.cmd("ledger treasury crown", /t:crown: \d/)
    # A trade: the ingot and 3 silver for Bree's 20 silver... and a gold crown.
    a.cmd("goto market:square", "> ")
    a.cmd("transfer bree market:square", "> ")
    a.cmd("trade bree", "You offer to trade with Bree.")
    b.expect(/Aria would like to trade/)
    b.cmd("trade aria", "You are now trading with Aria.")
    a.cmd("trade offer ingot", "You offer an iron ingot.")
    a.cmd("trade offer 3 silver", "You offer 3 silver pennies.")
    b.cmd("trade offer 1 gold", "You offer 1 gold crown.")
    assert_match(/You offer:\s+1\. 1 gold crown[\s\S]*Aria offers:\s+1\. an iron ingot\s+2\. 3 silver pennies/, b.cmd("trade", /accept' when/))
    a.cmd("drop ingot", /being used|can't|reserved/i)
    a.cmd("trade accept", "You accept; waiting for Bree.")
    b.cmd("trade accept", "The trade is done.")
    assert_match(/an iron ingot/, b.cmd("inventory", /Weight[^\n]*\n|ingot/))
    assert_match(/Ledger sound/, a.cmd("ledger audit", /Ledger sound|problem/))
    a.drain
    assert_match(/Coins in the world agree/, a.cmd("ledger coins", /Coins in the world agree|crowns: coins/))
    a.cmd("saveall", "Saved")

    # Another trade, left open, and the server dies.
    b.cmd("trade aria", "You offer to trade with Aria.")
    a.cmd("trade bree", "You are now trading with Bree.")
    b.cmd("trade offer ingot", "You offer an iron ingot.")
    b.cmd("trade offer 2 silver", "You offer 2 silver pennies.")
    b.cmd("saveall", /Saved|Huh|not allowed|can't/i)
    a.cmd("saveall", "Saved")
    stop_server("KILL")
    start_server
    a = owner
    b = login("Bob", "Bree")
    refute_match(/being used/, b.cmd("drop ingot", /You drop|being used|aren't carrying/))
    b.cmd("get ingot", /You get|pick/)
    assert_match(/Ledger sound/, a.cmd("ledger audit", /Ledger sound|problem/))
    a.drain
    assert_match(/Coins in the world agree/, a.cmd("ledger coins", /Coins in the world agree|crowns: coins/))
    a.drain
    assert_match(/No orphaned holds/, a.cmd("ledger orphans", /No orphaned holds or escrow\.|\(gone\)|ended/))
  end

  # Stage 3 over telnet: the market boards, consignment, a business with
  # a hired clerk, and contracts; then SIGKILL with an auction (and a bid
  # held), a buy order and an active contract in escrow. After the restart
  # all of it is still there, settles, and can be collected.
  def test_markets_businesses_and_contracts_through_sigkill
    a = owner(first: true)
    b = create("Bob", "Bree")
    a.cmd("goto market:square", "> ")
    a.cmd("transfer bree market:square", "> ")
    a.cmd("ledger issue aria 50 gold for seed", "Issued")
    a.cmd("ledger issue bree 50 gold for seed", "Issued")
    2.times { a.cmd("spawn armory:iron_ingot", "> ") }
    a.cmd("market sell 1 ingot for 2 gold", /Listed an iron ingot for 2 gold crowns \((ls\w+), fee 2 copper bits\)/)
    lid = a.cmd("market mine", /ls\w+/)[/ls\w+/]
    assert_match(/#{lid}\s+fixed\s+an iron ingot/, b.cmd("market", /#{lid}[^\n]*\n/))
    b.cmd("market buy #{lid}", "You buy an iron ingot")
    a.cmd("collect", "From The Market Boards: 1 gold crown, 9 silver pennies.")
    a.cmd("market auction ingot from 1 gold buyout 9 gold", /is up for auction from 1 gold crown/)
    au = a.cmd("market mine", /ls\w+\s+auction/)[/(ls\w+)\s+auction/, 1]
    b.cmd("market bid #{au} 3 gold", "You bid 3 gold crowns")
    b.cmd("market want 4 fish at 3 silver", /Buy order ls\w+: 4 x a salted fish/)
    # consignment at the pawnbroker
    a.cmd("goto market:pawnshop", "> ")
    a.cmd("spawn armory:iron_ingot", "> ")
    a.cmd("consign ingot for 1 gold", /will sell an iron ingot for 1 gold crown, less 10%/)
    assert_match(/an iron ingot/, a.cmd("list", /buys things/))
    # a business with a hired clerk
    a.cmd("goto market:shopfront", "> ")
    a.cmd("business found Aria's Goods", "You found Aria's Goods")
    a.cmd("business hire npc clerk wage 1 silver", "a shop clerk now works for Aria's Goods.")
    a.cmd("spawn armory:iron_ingot", "> ")
    a.cmd("business stock ingot price 3 gold", "an iron ingot is in Aria's Goods's stock at 3 gold crowns.")
    a.cmd("business deposit 5 gold", "You put 5 gold crowns into Aria's Goods's account.")
    assert_match(/Aria's Goods.*store/m, a.cmd("business info", /Account:[^\n]*\n/))
    a.cmd("goto market:square", "> ")
    b.cmd("goto market:shopfront", /Huh|not|> /)
    # a contract
    ct = a.cmd("contract post delivery goods: 2 salted fish; pay: 4 silver; deposit: 1 silver; hours: 5", /Contract (ct\w+) posted/)[/Contract (ct\w+) posted/, 1]
    b.cmd("contract board", /#{ct}/)
    b.cmd("contract accept #{ct}", "You take contract #{ct}")
    assert_match(/Ledger sound/, a.cmd("ledger audit", /Ledger sound|problem/))
    a.cmd("saveall", "Saved")
    stop_server("KILL")
    start_server
    a = owner
    b = login("Bob", "Bree")
    assert_match(/#{au}\s+auction[^\n]*bid 3 gold crowns/, a.cmd("market mine", /#{au}[^\n]*\n/))
    assert_match(/#{ct}\s+active/, b.cmd("contract", /#{ct}[^\n]*\n/))
    a.drain
    assert_match(/Ledger sound/, a.cmd("ledger audit", /Ledger sound|problem/))
    a.drain
    assert_match(/Coins in the world agree/, a.cmd("ledger coins", /Coins in the world agree|crowns: coins/))
    a.drain
    assert_match(/No orphaned holds or escrow\./, a.cmd("ledger orphans", /No orphaned holds or escrow\.|\(gone\)|gone|ended/))
    b.cmd("contract cancel #{ct}", "Contract #{ct} cancelled.")
    a.cmd("market cancel #{au}", /bid on it/)
  end

  # Stage 4 over telnet: a warehouse, a shipment carried by another player
  # (with GMCP for both), production and shop information; SIGKILL while the
  # goods are on the road. After the restart the shipment is still under
  # way, bound to its carrier, and is delivered, paid and collected.
  def test_freight_through_sigkill_with_gmcp
    @mudlet_clients = true
    a = owner(first: true)
    b = create("Bob", "Bree")
    a.cmd("goto market:warehouse", "> ")
    a.cmd("transfer bree market:warehouse", "> ")
    a.cmd("ledger issue aria 20 gold for seed", "Issued")
    a.cmd("ledger issue bree 20 gold for seed", "Issued")
    a.cmd("spawn armory:steel_sword", "> ")
    a.cmd("warehouse store sword", "You store a steel sword at The Harbour Warehouse.")
    assert_match(/1\s+a steel sword/, a.cmd("warehouse", /steel sword[^\n]*\n/))
    out = a.cmd("shipment post sword to market:square fee 3 silver deposit 1 silver hours 2 insure 1 gold", /Shipment (sh\w+) posted[^\n]*\n/)
    sh = out[/Shipment (sh\w+)/, 1]
    assert_match(/insurance 5 copper bits/, out)
    assert_match(/#{sh}/, b.cmd("freight board", /#{sh}[^\n]*\n/))
    b.cmd("freight accept #{sh}", "You will carry #{sh} to Market Square.")
    b.cmd("freight load #{sh}", "You load shipment #{sh}.")
    a.drain(0.3)
    data = a.gmcp_message("Economy.Shipment")[1]
    assert_equal "transit", data["state"]
    assert_match(/with Bree/, data["where"])
    b.cmd("give sword to Aria", /bound|cannot|can't/i)
    assert_match(/#{sh} \(transit\)[^\n]*with Bree/, a.cmd("shipment", /#{sh}[^\n]*\n/))
    # information commands
    a.cmd("goto market:farm", "> ")
    assert_match(/The wheat farm: makes grow_wheat/, a.cmd("facility", /wheat farm[^\n]*\n/))
    a.cmd("goto market:stall", "> ")
    assert_match(/The Grocer's Stall[\s\S]*Taxes: Market tax/, a.cmd("shop", /Taxes:[^\n]*\n/))
    a.cmd("list", /buys things/)
    assert_equal "The Grocer's Stall", a.gmcp_message("Economy.Shop")[1]["name"]
    a.cmd("saveall", "Saved")
    stop_server("KILL")
    start_server
    a = owner
    b = login("Bob", "Bree")
    assert_match(/#{sh} \(transit\)/, b.cmd("shipment", /#{sh}[^\n]*\n/))
    a.drain(0.3)
    b.drain(0.3)
    a.send_line("transfer bree market:square")
    b.expect("You have been transferred by Aria.", timeout: 10)
    b.expect("> ")
    b.cmd("freight deliver #{sh}", "Shipment #{sh} delivered; you are paid 3 silver pennies.")
    a.cmd("goto market:square", "> ")
    assert_match(/a steel sword/, a.cmd("collect", /From Market Square:[^\n]*\n/))
    a.drain
    assert_match(/Everything agrees/, a.cmd("ledger reconcile", /Everything agrees|problem/))
  end
  # What a player was told happened is on disk: every acknowledged payment,
  # deposit and withdrawal survives a SIGKILL sent the moment the reply
  # arrives, with no save in between (storage.durable_ack, on by default,
  # holds the reply until the snapshot holding the ledger change is written).
  def test_acknowledged_money_survives_an_immediate_sigkill
    a = owner(first: true)
    b = create("Bob", "Bree")
    a.cmd("goto market:bank", "> ")
    a.cmd("transfer bree market:bank", "> ")
    a.cmd("ledger issue aria 5 gold for seed", "Issued 5 gold crowns (seed).")
    a.cmd("bank open", "You open")
    expected_a = 500
    expected_b = 0
    banked_a = 0
    3.times do |round|
      5.times do
        a.cmd("pay bree 3 copper", "You pay Bree 3 copper bits.")
        expected_a -= 3
        expected_b += 3
      end
      a.cmd("deposit 1 silver", "You deposit 1 silver penny")
      expected_a -= 10
      banked_a += 10
      stop_server("KILL") # (at once: no saveall, no pause)
      start_server
      a = owner
      b = login("Bob", "Bree")
      assert_equal expected_a, carried(a), "round #{round}: Aria"
      assert_equal expected_b, carried(b), "round #{round}: Bree"
      assert_equal banked_a, banked(a), "round #{round}: the bank"
      sound!(a)
    end
  end
  # A bank run by a player, over telnet: terms, a deposit, a loan taken,
  # and the server killed (no save) with all of it open; then the harbour
  # lane toll on foot.
  def test_a_player_bank_and_a_toll_through_sigkill
    a = owner(first: true)
    b = create("Bob", "Bree")
    a.cmd("goto market:shopfront", "> ")
    a.cmd("transfer bree market:shopfront", "> ")
    a.cmd("ledger issue aria 50 gold for seed", "Issued")
    a.cmd("ledger issue bree 20 gold for seed", "Issued")
    a.cmd("business found Aria's Bank bank", "You found Aria's Bank, a bank")
    a.cmd("business hire npc clerk", "a shop clerk now works for Aria's Bank.")
    a.cmd("business deposit 30 gold", "You put 30 gold crowns into Aria's Bank's account.")
    assert_match(/Interest: 5% a year/, a.cmd("business bank interest 5", /Its own money[^\n]*\n/))
    b.cmd("bank open", "You open")
    b.cmd("deposit 6 gold", "You deposit 6 gold crowns")
    out = a.cmd("business lend Bree 10 gold interest 10 days 3", /loan (ln\w+)/)
    lid = out[/loan (ln\w+)/, 1]
    b.drain
    b.cmd("bank borrow #{lid}", "Loans are secured")
    b.cmd("bank borrow #{lid} pledging 10 gold", "You pledge 10 gold crowns (10 gold crowns) and borrow 10 gold crowns from Aria's Bank")
    b.cmd("bank repay #{lid} 2 gold", "You repay 2 gold crowns")
    stop_server("KILL") # (no save: what was acknowledged is on disk)
    start_server
    a = owner
    b = login("Bob", "Bree")
    assert_match(/Aria's Bank personal account \(Bree\): 6 gold crowns/, b.cmd("bank accounts", /Bree\)[^\n]*\n/))
    b.drain
    assert_match(/#{lid}\s+Aria's Bank\s+10 gold crowns\s+2 gold crowns of 11 gold crowns\s+active.*10 gold crowns \(10 gold crowns\)/,
                 b.cmd("bank loans", /#{lid}[^\n]*\n/))
    assert_equal 20 * 100 - 600 - 1_000 + 1_000 - 200, carried(b)
    assert_match(/Accounts: 1, holding 6 gold crowns/, a.cmd("business bank", /Its own money[^\n]*\n/))
    sound!(a)
    # the toll
    a.cmd("transfer bree market:square", "> ")
    b.drain
    b.cmd("down", "You pay 2 copper bits at The harbour lane toll.")
    assert_equal 20 * 100 - 600 - 1_000 + 1_000 - 200 - 2, carried(b)
    # repaid at the bank, the pledge comes back
    a.cmd("transfer bree market:shopfront", "> ")
    b.drain
    b.cmd("bank repay #{lid} 9 gold", "the loan is paid off")
    assert_equal 20 * 100 - 600 - 200 - 2 - 900 + 1_000, carried(b)
    sound!(a)
    sound!(a)
  end
end
