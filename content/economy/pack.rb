# frozen_string_literal: true

# Universal Economy, Commerce and Logistics System: example definitions.
#
# Add "economy" to game.content_packs after "equipment" (physical coins
# are stackable items). Nothing here is built into the engine: a game
# renames, reconfigures or removes any of it in its own pack (listed after
# this one) or in the World Building Studio (Economy).
#
# Two currencies show the range: crowns, a medieval coinage of gold, silver
# and copper coins (physical: they weigh something, can be dropped, stolen
# and looted), and credits, a digital currency with two decimals that only
# exists in accounts. Stage 3 adds the market boards (fixed prices, auctions,
# buy orders), a global credit exchange, consignment at the pawnbroker,
# special orders at the grocer, and an empty shopfront where a player can
# found a business and hire the clerk. The seed area "market" has a square, a royal bank with
# a teller, a money changer, a grocer's stall with dynamic prices, a
# pawnbroker who keeps what he buys (and lets you buy it back), and a
# harbour with its own prices and an import duty.

help_topic :money, summary: "Money, banks and paying people.",
                   commands: [["wallet", "what you carry, and your accounts"], ["pay <someone> <amount>", "hand money over (or 'give <amount> to <someone>')"],
                              ["bank open", "open an account, at a bank"], ["deposit <amount>", "put money in"], ["withdraw <amount>", "take it out"],
                              ["bank transfer <amount> from <account> to <who>", "pay from an account"],
                              ["exchange <amount> for <currency>", "at a money changer"], ["transactions", "what happened to your money"]],
                   examples: [["pay Aria 3g2s", "3 gold crowns and 2 silver pennies"], ["deposit 320", "320 bits"], ["transactions", "where it went"]],
                   text: <<~TEXT
  Crowns are coins: a gold crown is 10 silver pennies, a penny 10 copper
  bits. Amounts can be written "3 gold 2 silver", "3g2s" or "320" (bits).
  See also: help currencies.
TEXT

item_category :currency, name: "Money", stackable: true, stack_limit: 100_000, order: 20

currency :crowns, name: "crown", plural: "crowns", representation: :physical, aliases: %w[crown],
                  unit: "copper bit", units: "copper bits", order: 1,
                  description: "The coinage of the realm, struck at the royal mint." do
  denomination :gold, name: "gold crown", plural: "gold crowns", value: 100, item: "market:gold_crown", symbol: "g"
  denomination :silver, name: "silver penny", plural: "silver pennies", value: 10, item: "market:silver_penny", symbol: "s"
  denomination :copper, name: "copper bit", plural: "copper bits", value: 1, item: "market:copper_bit", symbol: "c"
end

currency :credits, name: "credit", plural: "credits", decimals: 2, symbol: "₵", representation: :digital,
                   value: "1/4", order: 2, description: "Galactic credits: an account balance, never a coin."

tax_policy :market_tax, name: "Market tax", kind: :sales, rate: "5", treasury: "crown", currencies: %w[crowns]
tax_policy :harbor_duty, name: "Harbour duty", kind: :import, rate: "10", treasury: "harbor"

# The kingdom's townsfolk buy six loaves an hour from its shops: with few
# players about, stock and prices still move.
economic_region :kingdom, name: "The Kingdom", scale: :kingdom, areas: %w[market], currency: :crowns,
                          currencies: %w[crowns credits], taxes: %w[market_tax], treasury: "crown",
                          demand: { "market:loaf" => 6 }

# The harbour: fish is landed here (half price), and goods brought in from
# elsewhere pay the harbour duty when sold here.
economic_region :harbor, name: "The Harbour", scale: :settlement, parent: :kingdom, rooms: %w[market:harbor],
                         prices: { "market:fish" => "1/2" }, taxes: %w[harbor_duty], treasury: "harbor"

# Haggling: merchants with "haggle" give half their limit to anyone who
# asks. A game would use its own judgement here (a skill, reputation...).
economy_formula(:haggle) { |max, _shop, _actor| max / 2 }

bank :royal_bank, name: "The Royal Bank", rooms: %w[market:bank], keepers: %w[market:teller],
                  currencies: %w[crowns], interest: "2", withdraw_limit: { crowns: 100_000 },
                  exchange: true, spread: "2", kinds: %w[personal joint business], region: :kingdom

bank :credit_union, name: "Orbital Credit Union", remote: true, currencies: %w[credits], kinds: %w[personal joint business],
                    fee: { amount: 100, currency: "credits", every: 2_592_000 }

# Marketplaces: the square's boards (here only), and an exchange for credits
# that reaches everywhere (a futuristic market is the same thing, global).
marketplace :square, name: "The Market Boards", scope: :local, rooms: %w[market:square], currencies: %w[crowns],
                     listing_fee: "1", commission: "5", treasury: "crown"
marketplace :exchange, name: "Orbital Exchange", scope: :global, currencies: %w[credits], commission: "2",
                       kinds: %w[fixed auction buy private], deliver: :auto

# Businesses can be founded on premises (the empty shopfront); a clerk there
# can be hired. Founding costs 5 gold crowns; upkeep is 2 silver pennies a day.
economy_policy business: { create_cost: 500, create_currency: "crowns", upkeep: 20, treasury: "crown" }

# -- production and logistics (stage 4) --------------------------------------
#
# A farm grows wheat (no inputs: it draws on the kingdom's harvest, 60
# sheaves an hour at most) into the granary's stock; the mill grinds the
# granary's wheat into flour, paying 2 copper bits a run from the granary's
# till; the grocer bakes the flour into bread for the stall. A handcart
# brings fish up from the harbour. The harbour warehouse stores goods and
# is where freight starts; shipments can be insured (the crown insures).

craft_discipline :farming, name: "Farming"
craft_discipline :milling, name: "Milling"

recipe :grow_wheat do
  discipline :farming; duration 20
  output item: "market:wheat", qty: 5
end
recipe :mill_flour do
  discipline :milling; duration 15
  input item: "market:wheat", qty: 2
  output item: "market:flour"
end
recipe :bake_bread do
  discipline :cooking; duration 15
  input item: "market:flour", qty: 1
  output item: "market:loaf", qty: 3
end

configure_economic_region :kingdom, resources: { "market:wheat" => 60 }

production_facility :wheat_farm, name: "The wheat farm", room: "market:farm", operator: "market:farmer",
                                 recipes: %w[grow_wheat], every: 600, storage: 200, supplies: %w[market:granary]
production_facility :mill, name: "The mill", room: "market:mill", operator: "market:miller", recipes: %w[mill_flour],
                           every: 300, count: 2, storage: 100, sources: %w[market:granary], supplies: %w[market:granary],
                           cost: { amount: 2, currency: "crowns" }, payer: "shop:market:granary"
production_facility :bakery, name: "The grocer's oven", room: "market:stall", operator: "market:grocer", recipes: %w[bake_bread],
                             every: 900, storage: 60, sources: %w[market:granary], supplies: %w[market:stall], hours: "5-20"

trade_route :fish_cart, name: "The fish cart", from: "market:fish", to: "market:stall", goods: %w[market:fish],
                        every: 1800, travel: 600, capacity: 10, keep: 5, margin: "10", risk: "5", cost: 3, method: "handcart",
                        tolls: %w[harbor_lane]

# The lane down to the harbour is tolled (the harbour master's men stand at
# the top): 2 copper bits on foot or by cart, into the harbour's treasury.
# Couriers carry a pass.
toll :harbor_lane, name: "The harbour lane toll", exits: %w[market:square:down], amount: 2, currency: :crowns,
                   per: :both, treasury: "harbor", exempt: %w[flag:harbor_pass]

warehouse :harbor_warehouse, name: "The Harbour Warehouse", rooms: %w[market:warehouse], fee: 1, currency: "crowns",
                             capacity: 500, treasury: "harbor"

economy_policy logistics: { insurance: "5", insurer: "crown" }
