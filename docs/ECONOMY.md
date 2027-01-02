# Economy

Pack: `economy` (example definitions; the engine part is always loaded). Status: **0.21.0**, all four stages, plus banks run by players and tolls (0.21):
- stage 1: currencies, the ledger and its transaction engine, purses, physical coins, banks, exchange, issue limits, staff tools and audits;
- stage 2: merchants (item instances, buyback, capital, categories, wholesale, discounts, haggling), regions (prices, restrictions, shortages, demand), taxes into treasuries, dynamic prices, secure trading;
- stage 3: escrow and collections, marketplaces and auctions, consignment and special orders, player businesses, contracts, supply reporting;
- stage 4: production facilities, warehouses, freight and insurance, trade routes and caravans, the Studio's Economy tab, GMCP packages, admin investigation tools, and [benchmarks against 0.15.8](#performance).

## Design

**Nothing about money is built in.** A game defines its currencies, banks, regions and taxes in a content pack (or, from stage 4, in the Studio). A currency is coins or credits or both; it can be named anything, have denominations or decimals, and be worth something relative to the others. A game with no economy pack keeps working: an undefined currency id (the old `gold`, say) is an *implicit* currency, a plain counted amount named after its id.

**One ledger, double entry.** Every amount anywhere (a purse, a bank account, a shop's till, a crafting fee in escrow) is a balance in one ledger. Every change is a *transaction* whose movements sum to zero in each currency. Money comes into existence only by being drawn from the issuer account, `sys:issuer` (the only account that may go negative: minus its balance is everything ever issued), and leaves it only into `sys:sink`. So at any moment

    issued − destroyed = Σ balances of all other accounts

and `ledger audit` checks exactly that, plus no negative balance, holds consistent with balances, and coins in the world agreeing with the ledger.

- **Integers only.** Amounts are integers of the currency's smallest unit (a copper bit, a hundredth of a credit), at most 10^15. Rates, percentages and interest are exact rationals (`"1/4"`, `"2.5"`); a result is rounded down once, at the end, and interest carries its fraction forward so nothing is lost to rounding.
- **Atomic.** `economy.atomic { ... }` groups operations into a unit. If anything inside raises, all of these are put back:
  - every account touched, and every coin made or taken (change split off and spent in the same unit included);
  - every item moved into, out of or within escrow (including a part split off an escrowed stack, and goods handed to someone, which join their stacks only when the unit succeeds);
  - every record the unit changed: listings, contracts, shipments, businesses, with their history lines.
  Each savepoint guards records and vehicle ownership for itself: when a nested block guards a record the outer block already guarded, it takes its own copy, so its failure puts back exactly what it changed, at any depth. Coins split inside a savepoint from change made before it go back into those coins if it fails. Finishing a unit while another is being put back (a refund made by an undo) leaves the outer rollback's silence in place. Stacks set aside by an open unit (coins about to be spent, goods waiting to join a stack) are never merge targets (0.22.1). A nested block is a **savepoint**: if it fails, what it did is put back at once (money, coins, records, goods) and the events and messages it queued are dropped, while the outer unit's own work stands, still to succeed or fail as a whole. Code that rescues an inner failure (a trade refused inside a larger unit) carries on from where the inner block started. Part of a stack split off inside a unit (taken out of storage, say) joins no stack until the unit succeeds, so a failed unit can always put it back. A trade's vehicles and businesses change hands in the trade's unit too, so a transfer refused at the last moment (a business pledged since it was offered, say) moves nothing, money included. Vehicle events (`vehicle_owner_changed`, ...) and ownership audit lines raised inside a unit also wait for it. What the world hears waits for the outermost unit to succeed and is dropped if it fails: economy events (`economy_transaction`, `economy_market_*`, ...), messages about money and goods, and `Economy.Notice`. A quest or faction never reacts to a payment that was rolled back. Code can hook in with `economy.after_commit { }`, `economy.on_rollback { }` and `economy.guard(record)`. **Item events** (`transferred`, `entity_spawned`, `entity_destroying`, `entity_destroyed`) raised inside a unit reach content packs' hooks only once it succeeds, in the order they happened, and not at all if it fails (nor the moves that put things back). Engine subscribers (stacking, reservations, indexes) still hear them at once. Pack hooks are `transactional` subscriptions (`events.subscribe(..., transactional: true)`). A trade refused at the end is put back by its unit (money, items, vehicles, businesses): goods that would have joined the other side's stack join it only when the unit succeeds, so a refused trade returns every item, and packs hear nothing of it. A trade cancelled inside a unit (someone walked away during one) ends whatever the unit does: if the unit fails, the money it rolled back into the trade's escrow, and the holds, are returned at once.
- **Idempotent.** An operation can carry an id (`op:`); a second transaction with the same id does nothing, within a window of the last `idempotency_segments × history_segment` transactions. Combat loot, quest rewards and crafting fees use this, so a retry after a crash can't pay twice. Long-lived agreements don't depend on that window. Each step of a contract (every wage period, completion), shipment (delivery, failure) or auction (settlement) runs through `economy.settle_once(record, step)`. The record keeps the steps it has settled (`settled`), saved in the same snapshot as the money, so a step runs at most once however long the agreement lasts. Every transaction a step makes names it (`"settlement": "<record>:<step>"` in its meta), so an audit can match money to steps.
- **Durable.** The ledger is saved in the same snapshot transaction as the characters and items it concerns. A crash or SIGKILL therefore always rolls back consistently: coins are never in a player's file without the ledger knowing, or the reverse. With `storage.durable_ack` (on by default), nothing a player is told about money is lost. The reply ("You pay Bree...") is held until the snapshot holding the change is on disk, so a crash can only lose changes nobody was told about. This is tested on a real server: acknowledged payments and deposits survive a SIGKILL sent the moment the reply arrives, with no save in between, and the same test loses them all with `durable_ack` off. With it off, the server warns at start-up that up to `storage.snapshot_delay` of acknowledged payments can be lost.

### Accounts

| Id | What |
|---|---|
| `w:<entity>` | a character's or NPC's purse (account-held money) |
| `b:<bank>:<character>` | a personal bank account |
| `b:<bank>:<kind>-<id>` | a joint or business account |
| `bk:<bank>` | a bank's reserves (fees) |
| `m:<shop>` | a merchant's till |
| `t:<id>` | a treasury (taxes, from stage 2) |
| `e:craft:<job>` | money held in escrow by a job |
| `sys:issuer`, `sys:sink`, `sys:cash` | where money comes from, goes to, and the value of coins in the world |

Accounts have an owner, members with permissions (`view deposit withdraw manage`), optional *holds* (money reserved for a purpose: available = balance − held) and can be *frozen* by staff (no money out; money in is allowed unless frozen with `credits: false`, so refunds still land). Offline players get notes ("Bram sent you 2 gold crowns") shown at their next login.


Players act only on **bank accounts** (personal, joint and business accounts at a bank). Purses are spent by paying, and escrow (bids, buy orders, shipment fees, deposits, pledged collateral, collections), tills, treasuries and the system accounts are moved only by what holds them. Their owners can see them (`bank accounts`, `transactions`), but `bank transfer`, `withdraw`, `bank share` and `bank close` refuse them, and `bank transfer ... to <account>` only reaches bank accounts (or players).
### Representations

| Representation | Lives in | Lootable | Example |
|---|---|---|---|
| `counter` | the purse account | yes (combat loot) | a classic MUD's gold |
| `digital` | accounts only | no | credits, reputation-backed scrip |
| `physical` | coin items | yes: dropped, stolen, looted, destroyed | crowns |
| `hybrid` | either | coins only | a coinage with a bank-note side |

**Physical coins** are ordinary stackable items (category `currency`) whose prototype is named by a denomination. The ledger tracks them through `sys:cash`: each coin stack knows its worth, and coins that appear or vanish outside the economy (a builder spawns some, a fire destroys a stack) are recorded as `coins_appeared` / `coins_vanished` transactions before each snapshot, so the audit stays exact. Paying with coins takes the largest coins first without overpaying, then the smallest single coin that covers the rest, and gives exact change in the fewest coins; the coins are merged into existing stacks once the transaction commits.

### Legacy purses

Purses saved by 0.15 (`"wallet": {"gold": 120}` in a character or NPC) are migrated into the ledger the first time the entity is seen, once (`migrate:<id>`), and are no longer written. The `Purse` API (`balance`, `adjust_balance`, `wallet`) is kept and now reads and writes the ledger, so existing scripts, dialogue `pay`/`charge`, quest rewards, wages and shops work unchanged. Shop wallets in `economy.json` are migrated into `m:<shop>` accounts the same way.

## Content

```ruby
item_category :currency, name: "Money", stackable: true, stack_limit: 100_000

currency :crowns, name: "crown", plural: "crowns", representation: :physical,
                  unit: "copper bit", units: "copper bits" do
  denomination :gold,   name: "gold crown",   value: 100, item: "market:gold_crown", symbol: "g"
  denomination :silver, name: "silver penny", plural: "silver pennies", value: 10, item: "market:silver_penny", symbol: "s"
  denomination :copper, name: "copper bit",   value: 1,   item: "market:copper_bit", symbol: "c"
end

currency :credits, name: "credit", decimals: 2, symbol: "₵", representation: :digital, value: "1/4"

bank :royal_bank, name: "The Royal Bank", rooms: %w[market:bank], currencies: %w[crowns],
                  interest: "2", withdraw_limit: { crowns: 100_000 }, exchange: true, spread: "2"
bank :credit_union, name: "Orbital Credit Union", remote: true, currencies: %w[credits],
                    fee: { amount: 100, currency: "credits", every: 2_592_000 }

economic_region :kingdom, name: "The Kingdom", areas: %w[market], currency: :crowns
tax_policy :market_tax, kind: :sales, rate: "5", treasury: "crown"     # (applied from stage 2)

economy_policy issue_limits: { combat: { crowns: 50_000 } }, offline_transfers: true
economy_formula(:interest) { |rate, account, bank| rate }               # trusted pack code only
economy_requirement(:banker) { |actor| actor.name == "Bram" ? nil : "Only Bram." }
on_economy_event(:transaction) { |tx| ... }
```

- **currency**: `name plural symbol aliases decimals | denominations` (one or the other), `representation`, `value` (worth relative to the others), `min_transfer`, `max_balance`, `issue: { per_hour:, max_supply: }`, `fee: { percent:, flat:, to: }` on player transfers, `transfer: { players: false }`, `exchange: { other => rate }`, `regions`. A physical currency needs a value-1 coin.
- **bank**: `rooms` (or `remote: true` for anywhere), `keepers`, `currencies`, `kinds` (`personal joint business`), `interest` (percent a year, lazy, exact), `fee`, `deposit_fee` (percent), `withdraw_limit` (per currency per day), `exchange`, `spread`, `requires`.
- **economic_region**: `areas`, `parent` (no cycles), `scale`, `currency` (the default here), `currencies`, `values` (local worth), `taxes`, `treasury`.
- **economy_policy**: history and archive sizes, `idempotency_segments`, `player_transfers`, `offline_transfers`, `issue_limits` (per source and currency per hour), `aggregate` (transaction types merged per hour, e.g. wages), `remote_banking`, `exchange.spread`, `accounts_per_owner`.
- `configure_*` / `remove_*` and `enabled: false` work as for other definitions; a later pack overrides an earlier one.

The `economy` pack's seed area, **market**, has a square, the Royal Bank with a teller, a money changer and a grocer's stall with its own till. Add `economy` to `game.content_packs` after `equipment`.

## Merchants

A shop record is a merchant. It can be an NPC (`keeper`), a vending machine (`room`, no keeper), a travelling trader (`keeper`, no room: wherever it stands), a player's shop (`owner`: that player may manage its till), or an organisation's or government's (`treasury`: its takings go there).

| Field | |
|---|---|
| `sells`, `stock`, `max_stock`, `restock_every`, `restock_amount` | what it sells; finite stock and restocking (unchanged) |
| `buys`, `refuse` | what it buys: prototypes, `category:<c>`, flags, or `all`; `refuse` excludes |
| `requires` | classless requirements to trade there at all (`flag:guild`, `faction:merchants>=100`) |
| `wallet`, `budget`, `treasury`, `owner` | its money: own capital (it can't buy what it can't afford), spending per restock period, or a treasury's |
| `markup`, `markdown`, `faction` | price factors (unchanged) |
| `wholesale` | `{"10": "90", "25": "80"}`: percent of the price when buying at least that many |
| `discounts` | `[{"name": "guild", "requires": ["flag:guild"], "percent": "25"}]`: the best one a customer qualifies for |
| `haggle` | most percent off; the game's `economy_formula(:haggle)` decides what a customer gets (once per shop per 10 minutes, lasting as long) |
| `instances`, `max_instances` | keep what it buys as the actual items (quality, durability, enhancements, sockets, history) in its stockroom and sell them on, priced from their appraisal |
| `buyback` | seconds during which a customer may buy back what they sold, for exactly what they were paid |
| `pricing`, `price_min`, `price_max`, `sensitivity`, `max_move`, `target` | dynamic prices for this shop (below) |
| `tax_exempt` | no sales taxes here |

Stockrooms are real rooms in a `stockroom` area (one per shop, no exits), saved like any other, so the items in them survive restarts and crashes. Items bought from a shop remember the region (`org` in their gear data) for import and export taxes (crafted goods will, with production in stage 4).

**Prices** are calculated exactly, then rounded once (buying up, selling down; anything with a value costs at least 1):

    worth (value, or appraisal) -> currency conversion -> region factors -> dynamic factor
      -> markup x standing x wholesale x discount (buying) | markdown / standing (selling) -> economy_formula(:price | :sell_price)

**No buy-sell loop makes money**: what a shop pays for something is always strictly less than what buying it back costs the same customer (less `min_spread`), and never more than 90% of the lowest price the customer paid that shop for one within `loop_window` (an hour). Dynamic prices move only at intervals, never on a single trade. The test `test_no_buy_sell_loop_makes_money_anywhere` buys and sells everything at every shop, with discounts and haggling.

## Regions

`economic_region` ties economics to geography (rooms, areas or zones; `parent` for a hierarchy such as city, kingdom, continent):

- `currency`: what a bare amount means there; `currencies`, `exchange` / `values`: what is used and at what rate;
- `price`, `prices` (`{item | category:<c> | flag | "*": factor}`): identical goods cost differently in different places; factors multiply down the hierarchy;
- `restricted`: goods that can't be bought or sold there;
- `taxes`, `treasury`; `pricing`: dynamic-price settings for its shops;
- `demand` (`{item: units per hour}`): simulated customers buy from the region's shops with limited stock, so stock and prices move with few players (`economy_policy consumers: no` turns it off);
- shortages: `ledger shortage <region> <item|category:c|*> <factor> [hours]`, or `economy.prices.set_shortage` from a world event or script;
- `resources`, `production`, `imports`, `exports`: recorded now, used by production and logistics (stage 4).

## Dynamic prices

Off by default (`pricing: fixed`). A shop or region with `pricing: dynamic` keeps a factor per item, starting at 1. Every `interval` it moves by trade pressure (units bought minus units sold, damped by volume), stock pressure (stock against `target`) and, when nobody traded, reversion toward 1. Each move is at most `max_move` (5% by default), and the factor stays within `[min, max]` (1/2..2). So prices can't oscillate wildly, run away or go negative, and they drift back home when trade stops. State: `data/economy/prices.json`. The tests check bounded steps, staying in range, monotonic reversion without overshoot, non-growing swings under alternating pressure, rising prices on empty shelves, and survival across a restart.

## Taxes

`tax_policy` kinds: `sales` (customers buying), `import` / `export` (goods sold away from where they came from), `transaction` (payments and trades between players), `employment` (wages), `banking` (interest), `exchange`; `commission`, `business` and `toll` are defined for stages 3 and 4. `applies` narrows when; `rate` (exact percent), `flat`, `min`, `max`; `inclusive: yes` when the price already contains it (the merchant pays it out of the price); `currencies`, `categories`; `exempt` (classless requirements). Revenue goes to `treasury` (a ledger account `t:<id>`) or, with `destroy: yes`, out of the economy. A tax is collected in the same transaction as what it taxes.

Where taxes apply: the `economy_policy`'s `taxes` everywhere, plus each region's and its parents', plus any **policy source**: `economy.register_policy_source(:my_factions) { |region| { "taxes" => [...], "prices" => {...} } }`. That is the interface for factions, governments and territory to set economic policy; the engine defines none of them. *(1.0.0)* A block that takes more than the region is also given the room and the actor (`{ |region, room, actor| ... }`), for sources that govern rooms, and may return a list of policies, one per jurisdiction. A `"treasury"` in one receives its taxes that name none of their own (with `"override": true`, all of them). The same tax going to the same treasury is collected once; to different treasuries, once each. Territories' trade taxes use it ([TERRITORY.md](TERRITORY.md#money)).

## Secure trading

Between two players in the same room: `trade <player>` invites (they answer with `trade <you>`); `trade offer <item | n item | amount | vehicle <name>>`; `trade remove <number | amount>`; `trade` shows both sides (`trade look <n>` inspects theirs); `trade accept`; `trade cancel`.

- **Reserved while open**: offered items can't be dropped, sold, given, used or worn; account money is held in the ledger; coins wait in the trade's escrow account.
- **Changing either offer withdraws both acceptances.** When both accept the same offers, the money moves in one ledger transaction and then the items, each through the world's transfer rules (binding, no-trade, unique items, carrying capacity, vehicle transfer rights). If anything is refused, everything is put back and the trade stays open.
- **Policy** (`economy_policy trade:`): `timeout`, `invite_timeout`, `max_items`, `on_move` / `on_disconnect` / `on_death` (`cancel`, or `keep`: completing still needs both together), `fee` (`{percent:, flat:, treasury:}`, taken from money changing hands). Transaction taxes that apply to `trade` are taken the same way.
- **Crashes and copyovers**: trades live in memory. When a player comes back, their trade reservations, holds and escrow are released and returned.

## Escrow and collections

Everything a listing, an order or a contract holds is in escrow until it settles or is cancelled:
- **Items** go into the vault: a room of the `escrow` area with no way in, where they are reserved (`"rsv": "vt-<ref>"`). No player and no other system can move, use, sell or destroy them; only the vault releases them.
- **Money** goes into ledger escrow accounts: `e:bid:<listing>:<bidder>`, `e:lst:<listing>` (buy orders), `e:ord:<order>`, `e:ct:<contract>:pay|dep`.
- **Persistence**: the vault's records (`data/economy/vault.json`), the listings, businesses and contracts are saved in the same snapshot transaction as the items and the ledger, so escrow survives crashes and copyovers exactly.

**Collections** hold what is due to someone (proceeds, refunds, goods won or delivered): items in the vault and money in an account (`c:<place>:<character>`), per place.
- `collect` hands over what is waiting wherever that place can be reached: a marketplace's scope, a shop's room, a business's premises; contract deliveries can be collected anywhere.
- Places that deliver automatically (`deliver: auto`, and refunds of outbid bids) pay a player who is in the world at once.
- Players who are away are told at their next login; nothing waits on anyone being online.

`ledger orphans` reports escrowed items and money whose listing, order or contract no longer exists; the randomized tests check that this never happens.

## Marketplaces and auctions

`marketplace :id, name:, scope: local | regional | global, rooms: [...], region:, currencies: [...], kinds: [...], listing_fee: "1", listing_flat: 0, commission: "5", increment: "5", min_increment: 1, durations: { min:, max:, default: }, max_listings: 20, deliver: collect | auto, treasury:, requires: [...]`

A medieval market square and a system-wide exchange are the same thing with a different scope. Fees and commissions go to the marketplace's treasury, to the business that runs it, or out of the economy. Taxes of kind `commission` apply to sales on top.

| Listing | |
|---|---|
| fixed | goods at a price per unit; buyers take all or some (a sell order is a fixed listing of several units) |
| private | the same, for one named player only, and hidden from everyone else |
| auction | bids from a minimum, rising by `increment` (percent, at least `min_increment`); the highest bid is held in escrow, and the bidder it replaces is refunded at once. An optional buyout ends it at once. A late bid extends the end by `snipe_extend` seconds. A seller can't withdraw an auction that has bids (`cancel_with_bids`). |
| buy | a buy order: money held for so many units of an item at a price; sellers `fill` it; the goods go to the buyer's collection |
| consign | goods left with a shop that takes `consignment` (its commission, percent); they appear in its `list` and are bought with `buy`; the consignor collects at the shop |

Listings end and **settle automatically** (every `settle_interval` seconds): auctions go to the highest bidder, everything else unsold goes back to its seller's collection. `economy_policy markets:` sets the defaults: `settle_interval`, `durations`, `increment`, `min_increment`, `max_listings`, `deliver`, `cancel_with_bids`, `snipe_extend`, `history`, and `max_commission` (for player auction houses).

**Special orders**: a shop with `orders: yes` takes orders for what it sells but has run out of. The customer pays now (into escrow, taxes included); the order is filled first, oldest first, when the shop restocks enough. The goods are then collected at the shop. `order cancel <n>` refunds an order not yet filled.

## Businesses

No class or profession is needed: anyone may found a business, at premises.
- **Premises**: a room with the `premises` flag, or anywhere with `economy_policy business: { premises: "any" }`. `businesses.register_premises_check` lets a later housing or property system decide instead. One business per premises.
- **Founding** costs `create_cost` (to `treasury`, or out of the economy). A player may own `max_per_player`.
- **Kinds**: labels from `kinds` (store, smithy, tavern, dealership, garage, factory, warehouse, transport, bank, auction house); an `auction_house` can run a marketplace at its premises (`business auction on commission 5`).

A business has:
- owners with shares (`business share`, adding up to 100%; `business dividend` pays them by share);
- members with roles: `owner`, `manager`, `clerk`, `employee`, or any defined with `business role <name> <perms>`, from `view stock price sell deposit withdraw hire pay manage`;
- players join when invited (`business hire <player> <role> [wage]`, then `business join`);
- NPCs flagged `hireable` can be hired (`business hire npc <npc> [wage]`) and mind the shop;
- its own ledger account (`bz:<id>`), stock (a stockroom: the very items, with quality and history) and prices set per item;
- a **storefront** at its premises, bought from with the usual `list` and `buy` (sales taxes apply). It is open while someone who may sell or a hired NPC is there, or always with `business vending on`.

**Money**: every payroll period (`payroll_every`) the business pays each wage from its account (employment taxes withheld), its `upkeep`, and `business` taxes on the period's revenue. It never pays what it can't afford: the owners are told what went unpaid. `business statement [days]` (revenue and expenses by kind, from the ledger) and `business history` show the accounts.

**Selling.** A business changes hands whole: its account, stock, staff, prices and facilities go to the new owner.
- In a **secure trade**, face to face: `trade offer business <name>`, for whatever the buyer offers.
- By a **standing offer**: its sole owner puts it up with `business sell <price> [to <player>]` (`business sell off` withdraws it). `business forsale` lists what a player may buy; the buyer goes to the premises and types `business buy <name>`. The seller needn't be there: the price goes into their hands, or to their purse to become coins when they next arrive. A change of ownership withdraws the offer.
- As a **gift**: `business transfer <player>`.

**Closing.** `business close` shows what closing would do, and `business close confirm` does it. It needs an owner with at least `close_share` percent (51 by default) and no shipments the business is carrying. Closing is all or nothing: every movement of money and goods happens in one unit. If any step is refused (a frozen account, say), nothing has changed: no auction cancelled, no goods moved, no money paid, production still running. Production stops only after the rest has succeeded.
1. Any production stops, with its materials back in the stock.
2. The auctions and orders on its marketplace are cancelled, so goods go back to their sellers and bids to their bidders.
3. Storage owed at warehouses is paid from its account.
4. Its money is shared out among the owners by their shares (any remainder from rounding goes to whoever closes it).
5. Its stock goes to whoever closes it: into their hands if they are at the premises, otherwise to collect there. Its warehouse goods are collected at the warehouses.
6. Staff are let go, and the account and stockroom are removed.

With `economy_policy business: { close_unpaid: N }` a business also **closes by itself** after N payroll periods in a row without paying its upkeep or taxes (the owners are warned each period); its goods go to the largest owner. Events: `economy_business_offered`, `economy_business_transferred` (with `price` when sold by offer), `economy_business_closed`. A business has an `org` field for a future organisation system; the engine doesn't use it.

### Banks run by players

A business of the kind `bank` is a bank at its premises (`pb-<business id>`). It is open while someone who may sell for it, or its hired NPC, is there (or always, with `business vending on`). Customers use it like any bank: `bank open`, `deposit`, `withdraw`, `bank transfer`, `bank accounts`.
- **Terms**, set by an owner or manager with `business bank`: `interest <percent a year>`, `fee <amount> every <days>`, `deposit_fee <percent>`, `limit <amount>` (withdrawals a day), `currencies <a,b>`. `business bank` alone shows the terms, the accounts and what they hold, and the bank's own money.
- **Deposits stay the depositors'**, in their own accounts (`b:pb-<id>:<owner>`). The owners can't spend them (`business withdraw` only reaches the business's account), and they never count as the bank's money.
- **Fees** (maintenance and deposit fees) go to the business's account. **Interest** is paid from that account, never created, so a player bank adds no money to the economy (tested against the issued supply). What it can't pay is owed to the account and paid first next time.
- **Loans** come from the bank's own money, and every loan is **secured by collateral**: there are no unsecured loans.
  1. An owner or manager offers one: `business lend <player> <amount> [interest <percent of the loan>] [days <n>] [secured <value>]`. The pledge must be worth at least `collateral` percent of the loan (`economy_policy business: { collateral: "100" }`); `secured` may ask for more, never less. The offer stands an hour, and the lender is shown the borrower's record.
  2. The borrower takes it at the bank, pledging any mix of goods, money, vehicles and businesses: `bank borrow <loan> pledging <goods | money | vehicle <name> | business <name>>[, ...]` (for example `pledging sword, 3 gold, vehicle jeep, business Bram's Goods`). Each is valued in the loan's currency:
     - **goods** at what they are worth there (what a buyer would give, never a shop's asking price); bound and no-trade goods can't be pledged;
     - **money** at face value;
     - **a vehicle** at what a dealer would give for it (its price, the dealer factor and its condition). It must be the borrower's alone and at the bank;
     - **a business** at its money plus its stock, appraised. It must be wholly the borrower's, and not the lending bank.
     Each thing can be pledged once (the same business, vehicle or item listed twice is refused), and pledged money must be carried in total.
     Goods and money wait in escrow, where nobody can touch them. Vehicles and businesses stay with the borrower under a **lien**: they go on being used (driven, trading), but can't be sold, given, shared, traded, re-shared or closed until the lien is lifted. While the loan runs, the collateral is watched:
     - Goods and money in escrow keep their pledged worth; vehicles and businesses are valued as they are now (a destroyed vehicle counts nothing).
     - A pledged business can't pay out (`business withdraw`, `dividend`, `unstock`) anything that would take the loan's collateral below what it must be worth; what is above that line can go. Paying out other currencies doesn't count.
     - Each sweep checks every secured loan. Short of its `secured` worth (wages, upkeep, a lost vehicle), the borrower and the bank get a **margin call** (event `economy_loan_margin_call`). Still short after `margin_grace` hours (`economy_policy business:`, 24; `-1` only warns), the loan falls due. `bank loans` lists the borrower's loans with their collateral, and `bank accounts` shows pledged money.
  3. The borrower repays at the bank (`bank repay <loan> <amount>`), in the loan's currency (an amount in another currency is refused, never read as the loan's). Paid off, the pledge comes back (into their hands if they are there, else to collect there) and liens are lifted. A forgiven loan returns it too.
  4. When the loan falls due, what is owed is first taken from the borrower's accounts at that bank. If that covers it, the pledge goes back. If not, the loan is **foreclosed**:
     - the bank takes the pledged money (up to what is owed; the rest goes back) and the pledged goods (into its stock, to sell);
     - pledged vehicles and businesses pass to the bank's largest owner, as a vehicle a business builds does;
     - the loan is closed, and the foreclosure goes on the borrower's record, which every lender sees when lending.
     A vehicle destroyed while pledged is simply gone from the pledge. Staff can take a pledged vehicle out of a loan only with an explicit override (`vehicleadmin owner <id> <player|none> override`): audited, written into the vehicle's history, and recorded on the loan (`lost`), which then counts it no more. Pledging, lifting and seizing happen in the loan's settlement steps, so they are undone with them if a step fails: no lien is left behind, the vehicle's ownership and history are restored, and vehicle events wait for the step to succeed, and the audit reports a lien whose loan is over.
  5. **Managing the collateral while the loan runs:**
     - `bank pledge <loan> <goods | money | vehicle <name> | business <name>>[, ...]` adds collateral at the bank, to answer a margin call or get ahead of one.
     - `bank release <loan> <thing | amount>` takes some back, if what is left is still worth what the loan requires.
     - `business release <loan> <thing | amount>` lets the bank (an owner or manager) give back any of it.
     - A release checks first that what is given back is still held for that loan (the item still exists and sits in that loan's escrow; the money is in its escrow; the vehicle still carries its lien). If not, nothing is delivered, and only the bank can remove the stale entry.
     - **Basis:** what a loan must keep is its `secured` until it is repaid (basis `loan`), or that in proportion to what is still owed (basis `outstanding`: repaying half frees half). It is fixed when the loan is offered, from `economy_policy business: { collateral_basis: }` (`loan` by default) or the offer's own `business lend ... basis outstanding`. Margin calls, the stripping line and releases all use it.
  `business loans` lists a bank's loans with their collateral, and `business forgive <loan>` writes one off. A borrower has one loan at a time from each bank. Lending, release and the due date are settlement steps, so each happens once.
- **Selling** a bank keeps its depositors and loans. **Closing** it waits for active loans to be repaid or forgiven; it pays every depositor their balance (interest due first), closes their accounts, and withdraws its open offers. This all happens in the same all-or-nothing unit as the rest of the closure.
- Events: `economy_loan_taken` (with the collateral's worth), `economy_loan_pledged`, `economy_loan_released`, `economy_loan_repaid`, `economy_loan_foreclosed` (with what was seized), `economy_loan_defaulted` (loans made unsecured, below).

**Loans saved by older versions** are brought up to date once, when `businesses.json` (format 1) is loaded, and saved as format 2:
- **0.21.0** made unsecured loans. An open offer gets the collateral the policy asks today. An active loan stays unsecured (`legacy`), with nothing to pledge or watch; if it falls due unpaid, it is a **default** on the borrower's record, as it was when made, not a foreclosure, and it can still be repaid or forgiven. Such a loan takes no collateral (`bank pledge` is refused: repay it, or ask the bank to forgive it), and a default returns anything a loan from an earlier build still had pledged.
- **0.21.1-0.21.2** saved pledged goods without their value. Valued again where the bank is: they had counted as nothing, which would have made margin calls on fully secured loans.
- Every loan gets the basis `loan`. GMCP `Economy.Business` carries a bank's terms, account count and loans (with `view`).

## Contracts

`contract post <kind> <term: value; ...>`, `contract board`, `contract show <id>`, `contract accept <id>`, then `deliver`, `return`, `complete` or `cancel`.

| Kind | The contractor... | Completed when |
|---|---|---|
| delivery, procurement, manufacturing, commission | brings `goods` (to `here`, if set) | `contract deliver` with the goods |
| repair | is lent the client's `item`, bound to them while out (it can't be sold, listed or passed on) | `contract deliver` with it repaired to `condition`% |
| service | does what `service` says | the client confirms (`contract complete`) |
| employment | works for a `wage` every `every` hours, `periods` times | the last wage is paid |
| equipment_rental | rents the client's `item` for a `fee` | `contract return` (or it is taken back, wherever it is, at the deadline) |
| vehicle_rental | rents the client's `vehicle` for a `fee` | the time is up |

Terms: `pay` (held from the client when posting), `deposit` (held from the contractor when accepting: a guarantee, or a rental's), `hours`, `to` (one player only), `penalty` (percent).

What happens when a contract ends early:
- **Missed deadline**: the client is refunded and gets the contractor's deposit, and lent things come back.
- **The client cancels after acceptance**: the contractor gets `penalty`% of the pay.
- **The contractor cancels**: they forfeit the deposit.

`economy_policy contracts:` sets `max_open`, `max_hours`, `posting_fee`, `sweep_interval` and `deliver`. Contracts don't depend on quests. For quests and other systems there are events (`economy_contract_posted`, `_accepted`, `_completed`, `_failed`, `_cancelled`) and `contracts.register_condition(:kind) { |contract, actor| nil | "reason" }`, which can hold a contract open until something else is done.

## Production

A **production facility** is a room, an operator and something to make: crafting recipes (taken in turn) or a vehicle blueprint. There is no second crafting system: each run asks the gear system to plan and craft the recipe exactly as a player would (`plan`, then `craft` with the facility's storage as the inventory), and a blueprint starts an ordinary vehicle construction project. Finished items come back through the usual `item_crafted` and `vehicle_constructed` events.

```ruby
production_facility :mill, name: "The mill", room: "market:mill", operator: "market:miller", recipes: %w[mill_flour],
                           every: 300, count: 2, storage: 100, sources: %w[market:granary], supplies: %w[market:granary],
                           cost: { amount: 2, currency: "crowns" }, payer: "shop:market:granary"
configure_economic_region :kingdom, resources: { "market:wheat" => 60 }   # units an hour
```

- `room`, `operator` (an NPC prototype, who must be there), `recipes` or `blueprint`, `every` (seconds), `count`, `hours` (`"5-20"`), `storage` (units the stock room holds), `sources` (shops whose stock supplies missing inputs, bought from their stock), `supplies` (shops that take the output, up to their `max_stock`; the rest stays in storage), `cost` and `payer` (`shop:<key>`, `treasury:<id>`, or the business: no money, no run), `requires` (classless requirements, below), `enabled`.
- **Extraction and farming** are recipes without inputs. They draw on the region's `resources` (units per hour, at most an hour banked), so a farm or mine worked too hard pauses until it recovers.
- A run is skipped, with the reason shown by `facility`, when the operator is missing or unqualified, it is out of hours, storage is full, inputs can't be found, or the payer can't pay. Nothing is half-made: inputs, cost and output move in one atomic unit.
- **Player businesses** add facilities with `business facility add <recipe | blueprint:id> <every> <count>`: the business's stockroom is the storage, its hired NPC the operator, its account pays, and its stock gets the products. A vehicle built by a business facility belongs to the business.
- Policies (`economy_policy production:`): `tick` (30 s), `pay_costs`, `respect_storage`, `respect_materials`, `history`. `economy_formula(:production)` changes how many a run makes.
- Events: `economy_produced` (facility, recipe, items or vehicle).

The example pack runs a small chain: the wheat farm grows wheat into the granary, the mill turns it into flour (paid by the granary's till), and the grocer bakes bread from the granary's flour into the stall during the day.

## Warehouses and freight

A **warehouse** stores goods for a fee: `warehouse store <[n] item> [for <business>]`, `warehouse take <number> [n]`, `warehouse list`. Each owner (a player, or a business with the stock permission) has a space per warehouse; the goods are held in the vault, so nothing can reach them. The fee is per day started (at least one), charged when goods are taken out, into the warehouse's treasury.

```ruby
warehouse :harbor_warehouse, name: "The Harbour Warehouse", rooms: %w[market:warehouse], fee: 1, currency: "crowns",
                             capacity: 500, treasury: "harbor"
economy_policy logistics: { insurance: "5", insurer: "crown" }
```

A **shipment** carries goods from where they are (in hand, or in a warehouse space) to a room:
1. `shipment post <[n] item>[, ...] to <room> fee <amount> [deposit <amount>] [hours <n>] [insure <value>] [for <player>]`: the goods go into escrow, the fee into an escrow account, and an insurance premium (`insurance` percent of the insured value) to the insurer's treasury (or destroyed).
2. A carrier sees it on `freight board` and takes it with `freight accept <id> [for <business>]`, putting down the deposit.
3. `freight load <id> [into <vehicle>]`: the goods are released to the carrier, bound to them (they can't be sold, listed or traded), and put in the vehicle's cargo if one is named.
4. `freight deliver <id>` at the destination, with the goods: they go into the consignee's warehouse space there, or wait in their collection at that room. The carrier (or their business) is paid the fee and gets the deposit back.

If the carrier abandons the job, misses the deadline, or the goods are destroyed or taken from them, the shipment fails: goods still held go back to the shipper (or are kept by the carrier when `recover_goods` is false and they are gone), the fee is refunded, the deposit goes to the shipper (or back to the carrier when `on_late`/`on_lost` is `refund`), and the insured share of what was lost is paid into the shipper's collection at the origin, from the insurer's treasury (as much as it holds; never created unless `insure_from_nothing`). `shipment <id>` shows where the goods are. Policies (`economy_policy logistics:`): `tick` (60 s), `max_hours` (720), `insurance`, `insurer`, `insure_from_nothing`, `on_late`, `on_lost`, `recover_goods`, `max_items` (50), `history`. Events: `economy_shipment_posted`, `_accepted`, `_loaded`, `_delivered`, `_cancelled`, `_failed`.

## Trade routes and caravans

A **trade route** moves goods between two shops on its own, as an NPC caravan:

```ruby
trade_route :fish_cart, name: "The fish cart", from: "market:fish", to: "market:stall", goods: %w[market:fish],
                        every: 1800, travel: 600, capacity: 10, keep: 5, margin: "10", risk: "5", cost: 3, method: "handcart",
                        tolls: %w[harbor_lane]
```

Every `every` seconds a caravan takes up to `capacity` of the goods from the source's stock. It leaves the source at least `keep` of each and takes no more than the destination has room for. The destination's till pays:
- the source's till the unit price plus `margin` percent;
- the trip `cost` (destroyed);
- the `tolls` on the way (into their treasuries).

Departure is planned first and paid in one unit: a till that can't pay for all of it, or a trip with nothing to carry, costs nothing. After `travel` seconds the caravan arrives and the goods join the destination's stock, unless the trip is lost (`risk` percent, a deterministic roll per trip). No money or items are created. `freight routes` lists the routes and trips on the way. Events: `economy_caravan_departed` (with the tolls paid), `_arrived`, `_lost`. `economy_formula(:freight)` changes trip costs.

**Freight in prices (landed cost).** Each unit a caravan brings carries its landed cost: its price with the margin, plus its share of the trip's cost and tolls. The destination shop keeps the landed cost of its stock (a running average, weighted by quantity) and never asks less than that for the goods while it holds them; the price shows "carried here" when this applies. Markups, standing, wholesale and discounts apply on top. So a toll raised on a road, or a longer, costlier trip, shows in the shelf price at the far end. Turn it off with `economy_policy logistics: { landed_costs: false }`.

## Tolls

A **toll** is a fixed charge for entering rooms or passing exits:

```ruby
toll :harbor_lane, name: "The harbour lane toll", exits: %w[market:square:down], amount: 2, currency: :crowns,
                   per: :both, treasury: "harbor", exempt: %w[flag:harbor_pass]
toll :city_gate, rooms: %w[city:gate], amount: 5          # entering the room from outside it
```

- `exits` are `"area:room:direction"`, and `rooms` charge for entering from outside (not for moving about inside).
- `per`: `person` (walking), `vehicle` (the driver pays once for the vehicle; on a journey by `travel` the traveler pays; otherwise, on autopilot or remote control, the owner pays, if in the game), or `both`.
- Characters pay; NPCs only with `npcs: true`.
- `exempt` takes classless requirements (`flag:courier`, `role:builder`, or a pack's `economy_requirement` kinds): whoever meets them all passes free.
- The toll is paid at the gate, as the move starts, into the `treasury` (or out of the economy without one), and the payer is told. A move that doesn't stop at the gate (fleeing or pursuing a fight) is charged on arrival instead; whoever can't pay slips through unpaid, told so, and the game hears of it (`economy_toll_evaded`: guards, a fine).
- A mover who can't pay is turned back, with the reason ("The harbour lane toll charges 2 copper bits; you have nothing."). Tolls are checked after every other rule about the move, so a move refused anyway costs nothing.
- Trade routes list the tolls on their way (`tolls:`), and each caravan pays them (above).
- *(1.0.0)* Other systems add tolls of their own: `economy.tolls.register_toll_source(:name) { |actor, from, to, how| [toll, ...] }` (each answers `id`, `name` and `[]` for `amount`, `currency`, `treasury`, `per`, `npcs`; the source decides whom it spares). Territories charge their entry fees this way ([TERRITORY.md](TERRITORY.md#money)), paid at the gate with the rest.
- Event: `economy_toll_paid`. `economy_policy logistics: { tolls: false }` turns tolls off. Tolls are economy definitions like the others, edited in the Studio's Economy tab.

## Studio

The Studio's **Economy** tab (builders see it; admins edit and see live figures) has three panes:
- **Definitions**: every economy record (currencies, banks, regions, taxes, marketplaces, facilities, warehouses, routes, policies), edited as records with the usual validation, drafts, publishing and undo. Definitions are kept apart from balances: publishing or rolling back a definition never changes an account, a listing or a shipment (tested).
- **Preview**: a shop's quote (buy and sell price, taxes, factors) and how a currency formats and parses an amount, against the live definitions or against a draft before it is published.
- **Live** (admins): supply per currency, treasuries, counts (accounts, escrowed items, listings, businesses, contracts, shipments, trades), listings, businesses with their balances, facilities and their last runs, shipments, and any audit problems. Balances are shown here only, never in the definition records.

Endpoints: `GET /api/economy/defs`, `POST /api/economy/preview`, `GET /api/economy/live`. See [STUDIO.md](STUDIO.md).

## Integration interfaces

The economy does not implement factions, territory, housing, skills, quests or transformation. It gives them places to plug in:
- **Classless requirements.** Banks, facilities and warehouses take `requires: ["kind:value", ...]`. A pack can define any kind with `economy_requirement(:kind) { |actor, value, op, num, api| true | "reason" }` (a skill level, a faction standing, a form); kinds it doesn't define fall back to the world's conditions (flag, role, item, ...). Nothing checks a class.
- **Formulas**: `price`, `sell_price`, `interest`, `fee`, `tax`, `exchange`, `haggle`, `production`, `freight`, each a pack block given the default result and its context.
- **Premises and organisations**: `businesses.register_premises_check { |actor, room| nil | "reason" }` for housing and property; a business's `org` field for organisations.
- **Contracts**: `contracts.register_condition(:kind) { |contract, actor| nil | "reason" }` for quest or faction conditions.
- **Events**: every transaction and every market, business, contract, production, shipment and caravan step is published on the event bus (`on_economy_event` in packs).
- **Who was paid** *(1.0.0)*: `economy_money_moved` (from, to, currency, amount, type, source) follows every `pay` and `issue` that succeeds. A transaction's legs don't name the two sides when coins pass from hand to hand; this event does. The [achievements](ACHIEVEMENTS.md) system keeps "money earned" and "money spent" from it.

## Sources and sinks

Every amount that comes into existence is an issue from `sys:issuer` with a recorded source: rewards, wages, quests, combat, interest, consumers, admin grants, merchants' capital, coins that appeared. Every amount that leaves is a destruction into `sys:sink` with a recorded sink: repairs, refuelling, fees, listing fees, commissions, taxes with `destroy`, upkeep, registration, admin removal, coins destroyed. Transfers between holders are neither. `ledger supply <currency>` reports:
- issued, destroyed and circulating money;
- money in coins, money **stored** (bank, business, merchant and treasury accounts) and money **reserved** (holds and escrow);
- transactions and volume.

`ledger prices <shop>` shows price trends. The controls against unlimited money are issue limits per source per hour, a currency's `issue` caps (per hour and maximum supply), and no source that isn't recorded.

## Commands

| Command | |
|---|---|
| `wallet` (`balance`, `money`, `purse`) | what you carry, and your accounts |
| `currencies` | the currencies, their coins, and what they are worth here |
| `pay <someone> <amount>`, `give <amount> to <someone>` | hand money over (coins with change, or a transfer) |
| `deposit <amount> [into <account>]`, `withdraw <amount> [from <account>]` | at a bank |
| `bank [accounts \| open [joint\|business] [name] \| close \| share \| unshare \| transfer <amount> from <account> to <account\|player> \| loans \| borrow <loan> pledging <goods or money> \| repay <loan> <amount>]` | accounts, shared access, transfers (also to players who are away); secured loans from player banks |
| `exchange <amount> for <currency>` | at a bank or changer that exchanges, at the region's rate less the spread |
| `transactions [account] [count]` (`statement`) | history |
| `list`, `buy`, `sell`, `value` | shops: prices and taxes shown in the currency's own terms |
| `buyback [number]` | buy back what you sold here, for what you were paid |
| `haggle` | try for a better price (shops with `haggle`) |
| `trade ...` | secure trading (above); `trade offer business <name>` sells a business |
| `market ...` | `market [search words]`, `mine`, `show <id>`, `sell <[n] item> for <price> [to <player>] [hours <n>]`, `auction <[n] item> from <price> [buyout <price>] [hours <n>]`, `want <n> <item> at <price>`, `buy <id> [n]`, `bid <id> <amount>`, `fill <id> [n]`, `cancel <id>` |
| `collect` | what is waiting for you here |
| `consign <[n] item> for <price>` | leave goods with the shop here to sell |
| `order [<item> [n] \| cancel <n>]` | special orders at the shop here |
| `business ...` | found, staff, stock, price, account, statement, share, transfer, vending, auction, facility, `sell <price> [to <player>]`, `sell off`, `forsale`, `buy <name>`, `close [confirm]`; a bank: `bank [terms]`, `lend`, `loans`, `forgive` (above) |
| `contract ...` | post, take and keep contracts (above) |
| `warehouse [list \| store <[n] item> [for <business>] \| take <number> [n] [for <business>]]` | storage at a warehouse |
| `shipment [<id> \| post ... \| cancel <id>]` | send goods (above) |
| `freight [board \| accept <id> [for <business>] \| load <id> [into <vehicle>] \| deliver <id> \| abandon <id> \| routes]` | carry goods for pay; trade routes |
| `facility` (`facilities`) | facilities here, or your business's: what they make and why a run was skipped |
| `shop`, `offer`, `accept`, `cancel`, `bid`, `buyout`, `stock`, `price`, `payroll` | shortcuts: `shop` is `list`; `offer`/`accept`/`cancel` are `trade ...`; `bid`/`buyout` are `market ...`; `stock`, `price`, `payroll` are `business ...` |

Amounts: `3 gold 2 silver`, `3g2s`, `12.50 credits`, `₵12.50`, or a plain number in the local currency's smallest unit. `give 3 silver to Bree` gives the silver coins themselves when you carry them; if you carry nothing by that name it is a payment, with change.

**Staff** (`ledger`, admin): `supply [cur]`, `account <id|player>`, `tx <id>`, `history <id|player> [n]`, `audit`, `coins`, `orphans` (holds and escrow nothing claims), `issue|remove <player|account> <amount> [for <reason>]`, `freeze|unfreeze`, `correct <from> <to> <amount> <reason>`, `treasury [id]`, `prices <shop>` (prices, factors and recent trade), `shortage <region> <key> <factor> [hours]`, `stats`; and, for investigations, `escrow [player|ref]` (escrow accounts, escrowed items and holds), `anomalies [hours] [amount]` (unusually large transactions, staff issues and removals, corrections, pairs of accounts with 20 or more transfers between them), `duplicates` (an item id existing twice: in the world, in the files of players who are away, or missing from the world while escrowed), `reconcile` (ledger, coin, orphan and duplicate audits together), `market`, `facilities`, `shipments`. Every staff action is written to the audit log.

## Protocols

GMCP, each message to the character concerned only:

| Package | When | What |
|---|---|---|
| `Char.Wallet` | a wallet changes (batched every `economy.protocol_interval`, 0.5 s) | amounts per currency, formatted text, accounts |
| `Economy.Shop` | `list` / `shop` | the shop, keeper, currency, and each item's number, name, price (and as text) and stock |
| `Economy.Trade` | a trade opens, changes, is accepted or closes | both sides' offers and acceptance (to the two traders) |
| `Economy.Market` | `market` | listings here (private offers only to their buyer and seller), your bids |
| `Economy.Business` | `business` | the business; balances only with the `view` permission |
| `Economy.Shipment` | `shipment <id>`, and each step of a shipment | its state, goods, fee, deadline, carrier (to shipper, consignee and carrier) |
| `Economy.Notice` | sales, outbids, deliveries, contract and shipment news | `{text, at}` alongside the text message |

Bank details appear in `Char.Wallet`'s accounts. MSDP `MONEY`. A test checks that no package reaches a third player.

## Persistence

`data/economy/accounts/NN.json` (64 shards by crc32 of the account id; only changed shards are written), `data/economy/history/seg-NNNNNNNN.json` (sealed segments of `history_segment` transactions; the newest `history_segments` kept, older ones moved to `archive/` or dropped per `archive_segments`), `data/economy/ledger.json` (sequence, issue counters, recent operation ids). Stage 3 and 4 add `vault.json` (escrowed items and collections), `markets.json`, `businesses.json`, `contracts.json`, `production.json` (facility counters, banked resources, business facilities' state) and `logistics.json` (warehouse spaces, shipments, caravan trips); `prices.json` holds dynamic prices. All are written through the world's snapshot transaction, so items, balances and the records that hold them are always saved together. Sealed history segments are written with the same snapshot.

**Migration.** A world from 0.15.8 has none of these files and starts with empty ones. Purses and shop wallets from before the ledger are migrated once, as described under [Legacy purses](#legacy-purses), recorded as `migration` transactions so the books balance from the first audit.

## Tests

`test/unit/test_economy.rb` (21): formats and parsing, bad definitions, balanced books, refused overdrafts and bad amounts, idempotent retries, rollback of ledger and coins, holds, freezing, history for both sides of a coin hand-over, exact change and merged stacks, coins dropped/split/destroyed/spawned, digital money, bank deposit/withdraw/daily limit/permissions/currencies, exact compounding interest, remote-bank fees, transfers to other players with notes, exchange with spread, issue limits per hour, restart equivalence, migration once, and a **600-step randomized fuzz** (pays with and without repeated operation ids, issues, destroys, deposits, withdrawals, aborted atomic blocks, exchanges, coin hand-overs as items, time passing) that audits ledger and coins every 25 steps and then checks the restarted ledger is identical.

`test/integration/test_economy.rb` (2, real server in a child process): every money command over telnet, then 80 payments in flight both ways and **SIGKILL**: after the restart nothing is created or lost (purses + bank = what was issued), supply, ledger audit and coin audit agree, and payments carry on; and a **copyover** with coins, a bank account and digital credits, after which every balance is unchanged and the books still balance.

`test/unit/test_economy_commerce.rb` (21, stage 2), with a test pack of two regions and every tax kind:
- the example grocer's prices, taxes and treasury;
- inclusive, destroyed and exempt sales taxes, and discounts;
- transfer, wage, interest and exchange taxes;
- import and export duties following an item's origin;
- restricted goods and merchant capital;
- no buy-sell loop profits at any shop;
- shortages and regional prices;
- dynamic prices: bounded steps, range, reversion without overshoot, no growing swings, scarcity, simulated customers, restart;
- a pawnbroker keeping the very item (same id and gear data) through a restart, with buyback;
- haggling;
- trades: items, coins and credits at once less the fee; changed offers withdrawing acceptance; reservations; binding, no-trade and unique items (a refused trade moves nothing); cancellation by walking away, defeat, lost connection, logout and expiry; recovery after a crash; a vehicle sold through a trade (only its owner may offer it);
- an **800-step randomized commerce run** (buying, selling, buyback, payments, trades opened, changed, accepted, cancelled and broken by walking away, time passing), auditing ledger, coins, holds and reservations every 20 steps (40 seeds run clean; `FUZZ_SEED=n` for more).

`test/unit/test_economy_services.rb` (22, stage 3):
- **marketplaces**: fixed-price sales (escrow nobody can touch; fees, commission, collection), partial stacks and private offers, auctions (minimum and increment, outbid refunds, no withdrawal with bids, settlement both ways, buyout), buy orders (held money, partial fills, expiry refund), scopes and automatic delivery to a player who is away, escrow and listings surviving a restart and settling after it;
- **shops**: consignment through a shop's list, special orders filled at restock (and cancelled);
- **businesses**: premises and fees (and a property hook refusing), a storefront open only while staffed, with set prices and taxes; roles, payroll, upkeep, statements, shares and dividends; selling a business through a trade; an auction house;
- **contracts**: delivery (place, deposit, events), missed deadlines, repair (the lent item bound, not sellable or listable, needs repairing), service, employment wages, equipment rental returned or taken back, cancellation penalties, conditions from other systems;
- **supply**: reserved and stored money;
- a **500-step randomized services run** (listings, auctions, bids, buys, fills, cancels, buy orders, collections, contracts posted, accepted, delivered, confirmed and cancelled, special orders, restocks, time passing), auditing ledger, coins, escrow and the vault every 20 steps (30 seeds run clean).

`test/integration/test_economy.rb` adds, on a real server: the market boards (sell, buy, collect, auction, bid, buy order), consignment, a business with a hired clerk, stock and deposit, a contract posted and taken, then SIGKILL with all of that in escrow; after the restart the auction (with its bid), the contract, and the ledger, coin and orphan audits are all intact. A listing also survives a copyover. Earlier: list, buy, value, haggle, sell, buyback and treasury over telnet; a full trade (offered items can't be dropped); then a second trade left open and the server killed with SIGKILL, after which everything offered is back with its owner, and the ledger, coin and orphan audits are clean.

`test/unit/test_economy_logistics.rb` (15, stage 4; it also runs the stage 3 tests it inherits, 58 runs in all):
- **production**: the farm extracting within the region's harvest and pausing when it runs dry; the mill pulling wheat from the granary, paying its cost and making flour; no run without an operator, without money or with a full storeroom; a business running its own facility with a hired NPC; a vehicle built from a blueprint and owned by the business;
- **logistics**: warehouse storage and fees by the day; freight from a warehouse, loaded into a vehicle, delivered into a warehouse space at the destination; late shipments returned and destroyed ones insured; stolen goods lost unless `recover_goods`; a transport business paid into its account; the fish cart moving stock and money between shops;
- **protocols**: every GMCP package reaching only its own player;
- **staff tools**: anomalies, duplicates and reconcile finding what was planted;
- **definitions**: publishing and rolling back Studio definitions leaving balances, listings and shipments untouched;
- a **400-step randomized whole-economy run** with the production chain and caravans live (shipments posted, accepted, loaded, delivered, cancelled, stolen and destroyed; warehouse storage; collections; shopping for produced goods; payments; trades; time passing), auditing ledger, coins, escrow, holds and the vault throughout, then saving, restarting, and checking the restarted economy is identical (25 seeds run clean; `FUZZ_SEED=n` for more).

`test/integration/test_economy.rb` adds, on a real server with a Mudlet-like client: storing in the warehouse, posting and taking a shipment, GMCP `Economy.Shipment` and `Economy.Shop`, `facility`, `shop`, then **SIGKILL** with the shipment in transit; after the restart it is delivered and collected and `ledger reconcile` finds nothing.

**Audit (0.20.1).** `test/unit/test_economy_leaks.rb` runs whole economy rounds (payments, shops, market sales, auctions and buy orders, trades, contracts, warehouse storage, a shipment carried and delivered, collections, the players logging out) with the production chain running, and checks with the engine's leak checks (`test/leak_support.rb`, shared with `test_leaks.rb`) that nothing a round removed stays alive and that no collection grows with the rounds. What is bounded by design is filled first or named: storerooms, recent transactions per account, the open history segment, cached segments, finished shipments and contracts. `test/unit/test_economy_command_fuzz.rb` sends every economy command about 42,000 odd lines (empty, junk, zero, negative, huge and fractional amounts, unicode, half commands, other players' ids) in eight rooms, as a player and as staff: commands may refuse, nothing may raise, and the books must balance after. `test/unit/test_economy_regressions.rb` holds a test for each bug the audit found (listed below). The four randomized runs were also run over 60 further seeds each, all clean.

Bugs these found and fixed during development: nested atomic blocks rolling back the outer block; the ledger not reloading after a restart (a doubled path); the coin picker failing to pay 120 from five 100-coins; new coin stacks being merged by the spawn hook before their quantity was set (so change was short); a rolled-back payment leaving a split coin stack split; `give` splitting a stack twice; `ledger issue` misreading "5 gold for seed"; packs with non-ASCII text failing to load. Stage 2: a payment nested in another in the same unit (a tax on a purchase) taking coins the first had already set aside, a second time (coins the ledger didn't know about); selling a stack priced each unit at the whole stack's appraisal; a tax included in the price charged to the customer on top; reversion never applying to shops with a stock target; item origins dropped on load (an unknown gear key). Stage 3: buying part of a listed stack failed (an escrow reservation blocked the split: the vault splits its own stacks now); lent items could be sold to a shop where the game allows selling bound items (lent things are never sellable); marketplaces' event subscription removed at start-up; business wages folded into the hourly wage aggregate, so statements didn't show them (payroll is its own transaction type); an NPC flag dropped from prototypes (hiring uses the `hireable` flag). Stage 4: production listened for a `constructed` event that doesn't exist (vehicles publish `vehicle_constructed`), so blueprint facilities never finished; a failed shipment counted goods it had recovered as lost. Audit (0.20.1): shipping ignored item binding (a bound or no-trade item could go to another player, and loading replaced the binding); a number that wasn't on the list (`warehouse take 0`, `buyback x`, `order cancel 0`, ...) picked the last entry; very large numbers raised an error in `buy` and in counted targets (`999...9.sword`); a load cut short by a full hold couldn't be finished; a production run that failed while starting kept the resources drawn and the costs paid; issue-limit windows kept old hours and were copied in every transaction; finished shipments and contracts had no count limit; wallet updates kept closed connections; rollback scanned every remembered operation id.

## Performance

Measured with `bench/economy.rb` on the same 2-vCPU machine (Ruby 3.3.6), one run after another: 0.15.8 (no ledger: money is a counter on the character), 0.20.0 with the economy pack **off** (the ledger is always there; no economy definitions) and **on** (the example pack, with its production chain and caravans running, open marketplace listings, and a tenth of the trading done on the marketplaces). Every player trades every 2 seconds on average; the pulse is the 20 ms game loop with that trading spread over it. Files: `bench/results/economy-0.15-<size>.json`, `economy-0.20-<size>-off.json`, `economy-0.20-<size>-on.json` (large measured twice: `-run2`).

**Steady pulse** (20 s):

| Size | Players · history · listings | Version | P50 ms | P95 ms | P99 ms | max ms | CPU | RSS MB |
|---|---|---|---|---|---|---|---|---|
| small | 20 · 2,000 · 50 | 0.15.8 | 0.096 | 0.606 | 0.780 | 1.4 | 1.2% | 54 |
| | | 0.20.0 off | 0.089 | 1.138 | 1.427 | 5.0 | 1.5% | 60 |
| | | 0.20.0 on | 0.090 | 1.308 | 2.383 | 5.9 | 1.7% | 63 |
| medium | 200 · 20,000 · 500 | 0.15.8 | 0.689 | 1.114 | 1.705 | 8.2 | 3.6% | 57 |
| | | 0.20.0 off | 1.272 | 2.322 | 5.130 | 8.7 | 6.8% | 70 |
| | | 0.20.0 on | 1.397 | 3.944 | 6.154 | 9.5 | 8.0% | 74 |
| large | 2,000 · 200,000 · 5,000 | 0.15.8 | 6.059 / 5.276 | 10.6 / 8.3 | 23.0 / 15.7 | 37 / 31 | 32% / 27% | 94 / 93 |
| | | 0.20.0 off | 9.540 / 9.260 | 21.2 / 20.6 | 37.6 / 35.2 | 64 / 81 | 52% / 51% | 214 / 217 |
| | | 0.20.0 on | 13.889 / 14.829 | 26.0 / 27.7 | 49.4 / 49.6 | 78 / 77 | 71% / 74% | 239 / 238 |

(Large: first run / second run.) In 20 s the loop should pulse 1,000 times; at large it did 985/989 (0.15.8), 961/963 (off) and 931/917 (on): the rest were late pulses merged into the next.

**Throughput** (a tight loop, one player paying another, and one buy-and-sell at a shop):

| Size | 0.15.8 payments/s | 0.20.0 off | 0.20.0 on | 0.15.8 shop round trips/s | 0.20.0 off | 0.20.0 on |
|---|---|---|---|---|---|---|
| small | 301,890 | 14,078 | 16,360 | 7,637 | 2,257 | 1,968 |
| medium | 400,839 | 15,252 | 11,489 | 7,644 | 2,141 | 1,422 |
| large | 121,551 | 7,495 | 8,492 | 6,406 | 1,549 | 1,721 |

A full snapshot after the history: small 66 → 87 / 75 ms, medium 140 → 217 / 346 ms, large 1.1 → 1.2 / 2.1 s (0.15.8 → off / on). A complete ledger audit takes 0.1–7 ms.

**What this means.** For small and medium worlds the economy costs little: the median pulse is unchanged at small and under 1.5 ms at medium, and CPU stays under 10%. The large case is a stress test, not a typical server: 2,000 players all trading continuously, about 900 economic operations a second. There 0.20.0 is clearly slower than 0.15.8: the median pulse is about 1.6× (off) and 2.5× (on), P99 about 1.6–3×, CPU about double, and resident memory about 2.5× (214–239 MB against 94 MB).

The causes, measured with the sampling profiler (`bench/sampler.rb`):
- **A payment is a real transaction now.** 0.15.8 adds and subtracts two integers; 0.20.0 validates, checks limits and idempotency, snapshots the touched accounts for rollback, records both legs in history and publishes an event: 16–26× slower in a tight loop, 0.06–0.13 ms a payment. That is the price of balanced books, audits, rollback and crash safety, and is not going away.
- **Allocation and GC.** History records, undo snapshots and events are short-lived objects: 22–34 GC runs taking 1.3–1.5 s in 20 s at large, against 11 runs and 0.3 s on 0.15.8.
- **Memory** is mostly the 200,000-transaction history (kept in sealed segments until written with the snapshot) and the allocator keeping freed pages: about 57 MB of it is live; the rest is freed memory that Ruby's heap and malloc keep for reuse rather than return to the system (the live figure was measured once during this stage; long runs were not measured).
- **With the pack on**, market settlement, dynamic prices, the production chain and caravans add their own work on top (4–6 ms of median pulse at large).

Optimisations made in this stage, each measured: undo snapshots copy only what they change instead of using Marshal (payments 8k/s → 13–17k/s at small and medium); the shard index and paths are cached; pricing settings and stockroom keys are cached; a merchant's memory of recent purchases is capped; finding an online player by id is O(1) instead of a scan of everyone online; open listings per seller are counted incrementally; sealed history is serialized once (peak RSS at large 314 → 210 MB). Further gains would come from batching history and events per pulse; they were not attempted in this release.

## What is not done yet

- Large economies (thousands of players trading continuously) cost about twice the CPU of 0.15.8 and 2.5× the memory ([Performance](#performance)).
- Player banks lend only their own money (full reserve): deposits are never lent out. Collateral can't be a bank account (pledge the money itself) or a share of a business (only a wholly owned one).
- Landed costs come from caravans. Goods players carry and sell don't set them: a shop's price for those follows its usual pricing, and a pack can add more with `economy_formula(:price)`.
- Factions, territory, housing, skills, quests and transformation are not part of the economy; they connect through the [integration interfaces](#integration-interfaces). *(1.0.0)* Property ownership ([PROPERTY.md](PROPERTY.md)) pays through the ledger: prices, escrowed bids and deposits (`t:property_escrow`), rent, and taxes to territories' treasuries.
